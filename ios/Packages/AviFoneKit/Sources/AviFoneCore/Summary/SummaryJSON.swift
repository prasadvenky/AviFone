import Foundation

/// Lenient reader for a model's summary answer. Small on-device models may wrap it in code
/// fences, think tags or prose, or ignore the format entirely. This never throws: at worst the
/// text's lines become the key points.
public enum SummaryJSON {
    public static func parse(_ raw: String, now: Date) -> ConversationSummary {
        let text = raw
            .replacing(/(?s)<think>.*?<\/think>/, with: "")
            .replacing(/<\/?think>/, with: "")
            .replacing(/```[A-Za-z]*/, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let object = extractObject(text) {
            return ConversationSummary(
                topic: (object["topic"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                points: strings(object, "points", "keyPoints", "key_points"),
                actionItems: strings(object, "actionItems", "action_items", "actions"),
                updatedAt: now)
        }
        let points = text.split(whereSeparator: \.isNewline)
            .map { line in
                String(line.trimmingCharacters(in: .whitespaces).drop { "-•*☐".contains($0) })
                    .replacing(/^\d+[.)]\s*/, with: "")
                    .trimmingCharacters(in: .whitespaces)
            }
            .filter { !$0.isEmpty }
        return ConversationSummary(topic: "", points: points, actionItems: [], updatedAt: now)
    }

    private static func extractObject(_ text: String) -> [String: Any]? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8)) as? [String: Any]
    }

    /// The first of `keys` that holds an array; items may be strings or objects with a text field.
    private static func strings(_ object: [String: Any], _ keys: String...) -> [String] {
        guard let array = keys.lazy.compactMap({ object[$0] as? [Any] }).first else { return [] }
        return array.compactMap { item -> String? in
            switch item {
            case let text as String: text
            case let nested as [String: Any]: nested["text"] as? String ?? nested["point"] as? String
            case is NSNull: nil
            default: "\(item)"
            }
        }
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
    }
}
