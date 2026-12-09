import IamdeeCore
import Foundation
import WebKit

/// Installs `RemoteContent.blockingRules` on a web view, so the page loads
/// nothing from the network until the window allows remote images.
@MainActor
enum RemoteContentBlocker {
    /// Compiled once per launch and shared by every window.
    private static var compiled: Task<WKContentRuleList?, Never>?

    /// Adds the blocking rules to `controller`. Await it before the page
    /// loads, or its first images could slip through.
    static func install(on controller: WKUserContentController) async {
        if let list = await ruleList() { controller.add(list) }
    }

    /// Lets everything load again in the web view that `controller` belongs to.
    static func uninstall(from controller: WKUserContentController) {
        controller.removeAllContentRuleLists()
    }

    private static func ruleList() async -> WKContentRuleList? {
        let task = compiled ?? Task {
            do {
                return try await WKContentRuleListStore.default().compileContentRuleList(
                    forIdentifier: RemoteContent.ruleListIdentifier,
                    encodedContentRuleList: RemoteContent.blockingRules
                )
            } catch {
                // The page itself still never creates remote images, so a
                // failure here leaves only content it builds some other way.
                NSLog("iamdee: could not compile the remote content rules: %@", String(describing: error))
                return nil
            }
        }
        compiled = task
        return await task.value
    }
}
