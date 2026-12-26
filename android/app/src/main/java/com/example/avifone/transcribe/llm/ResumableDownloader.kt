package com.example.avifone.transcribe.llm

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.net.ConnectException
import java.net.HttpURLConnection
import java.net.URI
import java.net.UnknownHostException
import java.security.MessageDigest

/**
 * Downloads one large file with plain [HttpURLConnection], resuming a partial `.part` file
 * through an HTTP `Range` request. Cancelling the coroutine keeps the part for next time.
 * A connection that breaks (say, moving from Wi-Fi to mobile data) is resumed after each of
 * [retryDelaysMs] in turn; the count starts over whenever more bytes arrive.
 */
class ResumableDownloader(
    private val connectTimeoutMs: Int = 15_000,
    private val readTimeoutMs: Int = 20_000,
    private val retryDelaysMs: List<Long> = DEFAULT_RETRY_DELAYS_MS,
) {

    /**
     * Fetches [url] into [dest] via [part]. [onProgress] gets (bytes so far, total or null)
     * a few times per second. When [expectedBytes] is given, a different final size fails.
     * With [expectedSha256] (lower-case hex) the part is also hashed, after [onVerify] is
     * called, and only a matching file is ever moved to [dest]. Without a network at the start
     * it gives up after a few seconds, unless [patient]: then it uses every retry, as it does
     * once bytes have arrived.
     */
    suspend fun download(
        url: String,
        dest: File,
        part: File,
        expectedBytes: Long?,
        expectedSha256: String? = null,
        patient: Boolean = false,
        onVerify: () -> Unit = {},
        onProgress: (bytes: Long, total: Long?) -> Unit,
    ) = withContext(Dispatchers.IO) {
        part.parentFile?.mkdirs()
        var restarted = false
        var received = false
        var retries = 0
        while (true) {
            val have = part.length()
            val conn = (URI(url).toURL().openConnection() as HttpURLConnection).apply {
                connectTimeout = connectTimeoutMs
                readTimeout = readTimeoutMs
                instanceFollowRedirects = true
                if (have > 0) setRequestProperty("Range", "bytes=$have-")
                // Don't let a retry pick up a pooled connection that has already died.
                if (retries > 0) setRequestProperty("Connection", "close")
            }
            try {
                val code = conn.responseCode
                val append: Boolean
                val total: Long?
                when {
                    code == HttpURLConnection.HTTP_PARTIAL && have > 0 -> {
                        append = true
                        total = contentRangeTotal(conn.getHeaderField("Content-Range")) ?: expectedBytes
                    }
                    code == HttpURLConnection.HTTP_OK -> {
                        // The server ignored the range (or there was none): start over.
                        append = false
                        total = conn.contentLengthLong.takeIf { it > 0 } ?: expectedBytes
                    }
                    code == 416 && !restarted -> {
                        // Our part is longer than the file: throw it away and retry once.
                        part.delete()
                        restarted = true
                        continue
                    }
                    else -> throw PermanentException("HTTP $code while downloading ${dest.name}")
                }
                var done = if (append) have else 0L
                var lastReport = 0L
                onProgress(done, total)
                FileOutputStream(part, append).use { out ->
                    conn.inputStream.use { input ->
                        val buffer = ByteArray(256 * 1024)
                        while (true) {
                            ensureActive()
                            val n = input.read(buffer)
                            if (n < 0) break
                            try {
                                out.write(buffer, 0, n)
                            } catch (e: IOException) {
                                throw PermanentException("Couldn't save ${dest.name}: ${e.message}", e)
                            }
                            done += n
                            received = true
                            retries = 0
                            val now = System.currentTimeMillis()
                            if (now - lastReport >= 250) {
                                lastReport = now
                                onProgress(done, total)
                            }
                        }
                    }
                }
                onProgress(done, total)
                break
            } catch (e: IOException) {
                // Someone who starts a download offline should hear about it soon. But a lookup can
                // also fail for a moment on a working network, so never give up on the first error.
                val offline = !received && !patient && (e is UnknownHostException || e is ConnectException)
                val allowed = if (offline) minOf(OFFLINE_RETRIES, retryDelaysMs.size) else retryDelaysMs.size
                if (e is PermanentException || retries >= allowed) throw e
                delay(retryDelaysMs[retries++])
            } finally {
                conn.disconnect()
            }
        }
        val size = part.length()
        if (expectedBytes != null && size != expectedBytes) {
            part.delete()
            throw IOException("Downloaded $size bytes, expected $expectedBytes")
        }
        if (expectedSha256 != null) {
            onVerify()
            if (sha256(part) != expectedSha256) {
                part.delete()
                throw IOException("${dest.name} didn't match its checksum; try again")
            }
        }
        if (dest.exists()) dest.delete()
        if (!part.renameTo(dest)) throw IOException("Couldn't move ${dest.name} into place")
    }

    /** A failure that trying again won't fix. */
    private class PermanentException(message: String, cause: Throwable? = null) : IOException(message, cause)

    companion object {
        private const val OFFLINE_RETRIES = 2

        /**
         * About ten minutes of waiting without a single byte. Bad Wi-Fi was seen to stall
         * for minutes at a time (Pixel 11 Pro, 5-24 % packet loss) and then recover.
         */
        private val DEFAULT_RETRY_DELAYS_MS = listOf<Long>(1_000, 3_000, 10_000, 20_000) + List(10) { 60_000L }

        /** "bytes 100-999/1000" -> 1000; null when the total is unknown ("*") or malformed. */
        fun contentRangeTotal(header: String?): Long? =
            header?.substringAfter('/', "")?.trim()?.toLongOrNull()

        fun sha256(file: File): String {
            val digest = MessageDigest.getInstance("SHA-256")
            file.inputStream().use { input ->
                val buffer = ByteArray(1024 * 1024)
                while (true) {
                    val n = input.read(buffer)
                    if (n < 0) break
                    digest.update(buffer, 0, n)
                }
            }
            return digest.digest().joinToString("") { "%02x".format(it) }
        }
    }
}
