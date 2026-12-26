import Foundation

/// The cleanup prompt, and the check that keeps a small model honest. A reply is only accepted
/// when it has the original words in the original order, apart from dropped hesitations and (in
/// English) stuttered function words. So a cleaned line can differ in punctuation and capitals,
/// but never in what was said.
public enum TranscriptCleanup {
    /// The examples matter: without them small models mostly skipped the punctuation.
    public static let instructions = """
        You clean up one line of a speech transcript.
        - Add the missing punctuation: commas, periods, and question marks after questions. The line must end with a punctuation mark.
        - Capitalize the first word of each sentence and the names of people and places.
        - Remove hesitations such as "um" and "uh" and stuttered repeats such as "I I".
        Keep every other word exactly as it is, in the same order and the same language. Do not translate, rephrase, correct, summarize, or answer the line. Reply with only the cleaned line.

        Line: um hi maria did you did you call the the plumber in boston
        Cleaned: Hi Maria, did you did you call the plumber in Boston?
        Line: yes i called he is coming on monday uh at nine
        Cleaned: Yes, I called. He is coming on Monday at nine.
        """

    /// The cleaned line, or nil when `reply` changed the wording and must not be shown.
    public static func accept(original: String, reply: String, english: Bool) -> String? {
        var cleaned = reply
            .replacing(thinkBlock, with: "")
            .replacing(whitespace, with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.count > 1, quotes.contains(cleaned.first!),
           !quotes.contains(original.trimmingCharacters(in: .whitespacesAndNewlines).first ?? " ") {
            cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: String(quotes)))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if cleaned.isEmpty { return nil }
        if matches(markup, in: cleaned).contains(where: { !original.contains($0) }) { return nil }

        let before = words(original), after = words(cleaned)
        if after.isEmpty { return nil }
        let hesitations = english ? englishHesitations : commonHesitations
        var next = 0
        var lastSpoken: String?
        for (i, word) in before.enumerated() {
            if next < after.count, after[next] == word {
                next += 1
            } else if hesitations.contains(word), i + 1 >= before.count || before[i + 1] != "huh" {
                continue  // "uh huh" is a yes, not a hesitation
            } else if english, stutters.contains(word), word == lastSpoken {
                // A dropped repeat.
            } else {
                return nil
            }
            lastSpoken = word
        }
        return next == after.count ? cleaned : nil
    }

    private static func words(_ text: String) -> [String] {
        matches(word, in: text.replacingOccurrences(of: "’", with: "'")).map { $0.lowercased() }
    }

    private static func matches(_ regex: NSRegularExpression, in text: String) -> [String] {
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }

    /// Words keep their inner punctuation ("3.5", "don't", "10:30"), and signs that carry meaning
    /// ("$", "%", a leading minus) count as words, so losing one is noticed.
    private static let word = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{M}\p{N}])[-−](?=\p{N})|"#
            + #"[\p{L}\p{M}\p{N}]+(?:['.,:/-][\p{L}\p{M}\p{N}]+)*|"#
            + #"[\p{Sc}%+#@&=°]"#)
    private static let markup = try! NSRegularExpression(pattern: #"[*_`<>{}|~\[\]\p{So}]"#)
    private static var thinkBlock: Regex<Substring> { /(?s)<think>.*?<\/think>/ }
    private static var whitespace: Regex<Substring> { /\s+/ }
    private static let quotes: [Character] = ["\"", "“", "”"]

    /// Not words in any supported language. "um" isn't here: it means "at" in German, "a" in Portuguese.
    private static let commonHesitations: Set = ["uh", "uhh", "uhm", "umm"]
    private static let englishHesitations = commonHesitations.union(["um", "ummm", "er", "erm"])
    /// Repeats that are never meaningful, unlike "very very", "no no" or the digits of a number.
    private static let stutters: Set = ["i", "a", "an", "the", "and", "to", "of", "we", "it", "my", "but", "they"]
}
