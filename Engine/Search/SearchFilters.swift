import Foundation

/// Parses filter tokens out of Command Bar queries: `kind:pdf`, `in:Downloads`,
/// date phrases ("last week", "today"). The remainder is the free-text query.
/// Filters compile to SQL fragments — never string-interpolated user input.
public struct ParsedQuery: Sendable, Equatable {
    public var freeText: String
    public var kindFilter: String?
    public var folderFilter: String?
    public var modifiedAfter: TimeInterval?
    public var modifiedBefore: TimeInterval?

    public var isEmptySearch: Bool {
        freeText.trimmingCharacters(in: .whitespaces).isEmpty
    }
}

public enum QueryFilterParser {
    /// Prefix operators first, then date phrases anywhere. Unknown `word:` tokens stay
    /// as free text rather than silently vanishing.
    public static func parse(_ query: String, now: Date = Date()) -> ParsedQuery {
        var result = ParsedQuery(freeText: "")
        var remaining: [String] = []
        let tokens = query.split(separator: " ").map(String.init)
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            if token.hasPrefix("kind:"), token.count > 5 {
                result.kindFilter = String(token.dropFirst(5)).lowercased()
            } else if token.hasPrefix("in:"), token.count > 3 {
                result.folderFilter = String(token.dropFirst(3))
            } else {
                remaining.append(token)
            }
            index += 1
        }
        // Date phrases span multiple tokens, so they match on the rejoined text.
        var freeText = remaining.joined(separator: " ")
        let lowered = freeText.lowercased()
        let calendar = Calendar.current
        if let range = lowered.range(of: "last week") {
            freeText.removeSubrange(range)
            result.modifiedAfter = calendar.date(byAdding: .weekOfYear, value: -1, to: now)?.timeIntervalSince1970
        } else if let range = lowered.range(of: "last month") {
            freeText.removeSubrange(range)
            result.modifiedAfter = calendar.date(byAdding: .month, value: -1, to: now)?.timeIntervalSince1970
        } else if let range = lowered.range(of: "today") {
            freeText.removeSubrange(range)
            result.modifiedAfter = calendar.startOfDay(for: now).timeIntervalSince1970
        } else if let range = lowered.range(of: "yesterday") {
            freeText.removeSubrange(range)
            let startToday = calendar.startOfDay(for: now).timeIntervalSince1970
            result.modifiedAfter = startToday - 86_400
            result.modifiedBefore = startToday
        }
        result.freeText = freeText.trimmingCharacters(in: .whitespaces)
        return result
    }
}
