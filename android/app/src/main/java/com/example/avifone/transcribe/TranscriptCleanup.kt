package com.example.avifone.transcribe

import java.util.Locale

/** Rewrites one transcript line with a model on this phone; the reply is unchecked. */
interface TranscriptCleaner {
    suspend fun clean(text: String): String
}

/**
 * The cleanup prompt, and the check that keeps a small model honest. A reply is only
 * accepted when it has the original words in the original order, apart from dropped
 * hesitations and (in English) stuttered function words. So a cleaned line can differ in
 * punctuation and capitals, but never in what was said.
 */
object TranscriptCleanup {

    /** The examples matter: without them Gemini Nano mostly skipped the punctuation. */
    val INSTRUCTIONS = """
        You clean up one line of a speech transcript.
        - Add the missing punctuation: commas, periods, and question marks after questions. The line must end with a punctuation mark.
        - Capitalize the first word of each sentence and the names of people and places.
        - Remove hesitations such as "um" and "uh" and stuttered repeats such as "I I".
        Keep every other word exactly as it is, in the same order and the same language. Do not translate, rephrase, correct, summarize, or answer the line. Reply with only the cleaned line.

        Line: um hi maria did you did you call the the plumber in boston
        Cleaned: Hi Maria, did you did you call the plumber in Boston?
        Line: yes i called he is coming on monday uh at nine
        Cleaned: Yes, I called. He is coming on Monday at nine.
    """.trimIndent()

    fun prompt(text: String): String = "$INSTRUCTIONS\n\nLine: $text\nCleaned:"

    /** The cleaned line, or null when [reply] changed the wording and must not be shown. */
    fun accept(original: String, reply: String, english: Boolean): String? {
        val cleaned = reply
            .replace(THINK_BLOCK, "")
            .replace(WHITESPACE, " ")
            .trim()
            .let { if (it.length > 1 && it.first() in QUOTES && original.trim().first() !in QUOTES) it.trim(*QUOTES) else it }
            .trim()
        if (cleaned.isEmpty()) return null
        if (MARKUP.findAll(cleaned).any { it.value !in original }) return null

        val before = words(original)
        val after = words(cleaned)
        if (after.isEmpty()) return null
        val hesitations = if (english) ENGLISH_HESITATIONS else HESITATIONS
        var next = 0
        var lastSpoken: String? = null
        for ((i, word) in before.withIndex()) {
            when {
                next < after.size && after[next] == word -> next++
                // "uh huh" is a yes, not a hesitation.
                word in hesitations && before.getOrNull(i + 1) != "huh" -> continue
                english && word in STUTTERS && word == lastSpoken -> Unit
                else -> return null
            }
            lastSpoken = word
        }
        return cleaned.takeIf { next == after.size }
    }

    private fun words(text: String): List<String> =
        WORD.findAll(text.replace('’', '\'')).map { it.value.lowercase(Locale.ROOT) }.toList()

    /**
     * Words keep their inner punctuation ("3.5", "don't", "10:30"), and signs that carry
     * meaning ("$", "%", a leading minus) count as words, so losing one is noticed.
     */
    private val WORD = Regex(
        "(?<![\\p{L}\\p{M}\\p{N}])[-−](?=\\p{N})|" +
            "[\\p{L}\\p{M}\\p{N}]+(?:['.,:/-][\\p{L}\\p{M}\\p{N}]+)*|" +
            "[\\p{Sc}%+#@&=°]"
    )

    /** Not words in any supported language. "um" isn't here: it means "at" in German, "a" in Portuguese. */
    private val HESITATIONS = setOf("uh", "uhh", "uhm", "umm")
    private val ENGLISH_HESITATIONS = HESITATIONS + setOf("um", "ummm", "er", "erm")
    /** Repeats that are never meaningful, unlike "very very", "no no" or the digits of a number. */
    private val STUTTERS = setOf("i", "a", "an", "the", "and", "to", "of", "we", "it", "my", "but", "they")

    private val THINK_BLOCK = Regex("<think>.*?</think>", RegexOption.DOT_MATCHES_ALL)
    private val WHITESPACE = Regex("\\s+")
    private val QUOTES = charArrayOf('"', '“', '”')
    private val MARKUP = Regex("[*_`<>{}|~\\[\\]\\p{So}]")
}
