import Foundation
import CoreServices

/// Spotlight metadata piggybacking (SPEC 5.2): read `kMDItemTextContent` and
/// `kMDItemWhereFroms` before any expensive extraction. When Spotlight has already
/// indexed the file its text content is free; where-froms feed files.source_url.
/// Everything degrades silently — missing metadata is normal, never an error.
public struct SpotlightMetadata: Sendable {
    public let textContent: String?
    public let whereFroms: [String]
    public let sourceApplication: String?

    public init(textContent: String?, whereFroms: [String], sourceApplication: String?) {
        self.textContent = textContent
        self.whereFroms = whereFroms
        self.sourceApplication = sourceApplication
    }

    public static func read(url: URL) -> SpotlightMetadata {
        guard let item = MDItemCreateWithURL(nil, url as CFURL) else {
            return SpotlightMetadata(textContent: nil, whereFroms: [], sourceApplication: nil)
        }
        let text = MDItemCopyAttribute(item, kMDItemTextContent) as? String
        let whereFroms = (MDItemCopyAttribute(item, kMDItemWhereFroms) as? [String]) ?? []
        return SpotlightMetadata(textContent: text, whereFroms: whereFroms, sourceApplication: nil)
    }
}
