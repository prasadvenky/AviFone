/// The summary instructions shared by every `LocalTextModel`.
public enum SummaryPrompt {
    /// Budget (in UTF-16 units) for transcript text sent to the small on-device models.
    public static let maxLength = 6000
    /// Budget for a second attempt when the model rejected the first one.
    public static let retryLength = 2500
    public static let omittedMarker = "(earlier part omitted)"

    public static let instructions = """
        Below is the transcript of the last (up to) 15 minutes of a conversation, one line
        per utterance as "[time] speaker: text". It was produced by on-device speech
        recognition, so expect some misheard words; infer the intended meaning.
        Summarize it for someone who just joined.
        - topic: one short line saying what the conversation is about.
        - points: up to 6 concise key points, naming who said what where it matters.
        - actionItems: decisions, open questions or to-dos; empty if there are none.
        Write in the language of the conversation.
        """

    /// For models without a structured-output mode, the format is spelled out.
    public static let jsonInstruction =
        "Respond with only a JSON object of the form "
        + #"{"topic": string, "points": [string], "actionItems": [string]} "#
        + "and nothing else: no markdown, no explanation."

    /// Keeps the most recent whole lines that fit in `maxLength`. When anything was dropped the
    /// result starts with `omittedMarker`. A single line longer than the budget is cut to its tail.
    public static func truncate(_ transcript: String, maxLength: Int = maxLength) -> String {
        if transcript.utf16.count <= maxLength { return transcript }
        let budget = max(0, maxLength - omittedMarker.utf16.count - 1)
        let lines = transcript.split(separator: "\n", omittingEmptySubsequences: false)
        var kept: [Substring] = []
        var used = 0
        for line in lines.reversed() {
            let cost = line.utf16.count + (kept.isEmpty ? 0 : 1)
            if used + cost > budget { break }
            kept.append(line)
            used += cost
        }
        if kept.isEmpty, let last = lines.last {
            kept.append(tail(of: last, length: budget))
        }
        return omittedMarker + "\n" + kept.reversed().joined(separator: "\n")
    }

    private static func tail(of line: Substring, length: Int) -> Substring {
        var start = line.endIndex
        var used = 0
        while start > line.startIndex {
            let previous = line.index(before: start)
            used += line[previous].utf16.count
            if used > length { break }
            start = previous
        }
        return line[start...]
    }
}
