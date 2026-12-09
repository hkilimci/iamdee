import Foundation

/// What the editor page may load. Like Mail, a window fetches nothing from
/// the network until the user asks, so an image in a document can't report
/// that it was opened. Only the page's own scheme and inline data load.
public enum RemoteContent {
    /// Schemes that never touch the network: the bundled page and local
    /// files (`iamdee:`), and content the page already holds.
    public static let localSchemes = ["iamdee", "data", "blob"]

    /// A WebKit content rule list that blocks every load except those in
    /// `localSchemes`. Rules apply in order, so the first blocks everything
    /// and the rest exempt each local scheme. (Content rule regexes have no
    /// alternation, hence one rule per scheme.)
    public static let blockingRules: String = {
        let block: [String: Any] = ["trigger": ["url-filter": ".*"], "action": ["type": "block"]]
        let exempt = localSchemes.map { scheme -> [String: Any] in
            ["trigger": ["url-filter": "^\(scheme):"], "action": ["type": "ignore-previous-rules"]]
        }
        let data = try! JSONSerialization.data(withJSONObject: [block] + exempt, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }()

    /// The identifier the compiled rule list is stored under.
    public static let ruleListIdentifier = "iamdee.block-remote"
}
