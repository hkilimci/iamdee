import AppKit
import Darwin
import IamdeeCore

/// Which agent changed which file, and what the user calls each agent.
///
/// Agents whose tool hooks run `iamdee --report-edit` before and after each
/// edit say so themselves: the command posts the report as a distributed
/// notification, and the running app collects them here. Otherwise the
/// change goes to the one agent process working in a folder above the file.
@MainActor
final class AgentEdits: NSObject {
    static let shared = AgentEdits()

    private nonisolated static let notification = Notification.Name("com.hkilimci.iamdee.agentEdit")

    private var claims = AgentEditClaims()
    /// Names the user gave agents, by id, for the app's lifetime.
    private var names: [String: String] = [:]

    private override init() {
        super.init()
        // Delivered while the app is in the background too: that is when agents edit.
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(received(_:)), name: Self.notification, object: nil, suspensionBehavior: .deliverImmediately
        )
    }

    /// The agent that changed the file at `url` just now, if it said so or
    /// can be told from the agents running.
    func author(ofChangeTo url: URL) -> AgentAuthor? {
        let path = AgentEditClaims.key(for: url.path)
        let reported = claims.author(ofChangeTo: path, at: ProcessInfo.processInfo.systemUptime)
        guard var author = reported ?? AgentProcess.author(ofChangeTo: path, among: Self.runningAgents()) else { return nil }
        if let name = names[author.id] { author.name = name }
        return author
    }

    /// The user renamed an agent in one window: use the name in all of them.
    func rename(id: String, to name: String) {
        names[id] = name
        for case let document as Document in NSDocumentController.shared.documents {
            document.agentRenamed(id: id, name: name)
        }
    }

    /// This user's processes running a recognized agent, with their working directories.
    private static func runningAgents() -> [AgentProcess] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) * 2)
        let found = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        let uid = getuid()
        return pids.prefix(Int(max(found, 0))).compactMap { pid in
            var bsd = proc_bsdinfo()
            guard pid > 0,
                  proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, Int32(MemoryLayout<proc_bsdinfo>.size)) == MemoryLayout<proc_bsdinfo>.size,
                  bsd.pbi_uid == uid else { return nil }
            let command = withUnsafeBytes(of: bsd.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            guard AgentProcess.known[command] != nil else { return nil }
            var paths = proc_vnodepathinfo()
            guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &paths, Int32(MemoryLayout<proc_vnodepathinfo>.size)) == MemoryLayout<proc_vnodepathinfo>.size else { return nil }
            let directory = withUnsafeBytes(of: paths.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            return AgentProcess(pid: pid, started: bsd.pbi_start_tvsec, command: command, directory: directory)
        }
    }

    @objc private func received(_ notification: Notification) {
        guard let info = notification.userInfo,
              let id = info["id"] as? String, let name = info["name"] as? String,
              let phase = (info["phase"] as? String).flatMap(AgentEditReport.Phase.init(rawValue:)),
              let paths = info["paths"] as? [String] else { return }
        let report = AgentEditReport(author: AgentAuthor(id: id, name: name), phase: phase, paths: paths)
        claims.report(report, at: ProcessInfo.processInfo.systemUptime)
    }

    /// `iamdee --report-edit`: read a hook's JSON payload from stdin and pass
    /// it to the app. It prints nothing and always succeeds, so a hook never
    /// gets in an agent's way, whether or not the app is running.
    nonisolated static func reportFromHook() -> Never {
        let payload = FileHandle.standardInput.readDataToEndOfFile()
        if let report = AgentEditReport(payload: payload, environment: ProcessInfo.processInfo.environment) {
            DistributedNotificationCenter.default().postNotificationName(
                notification,
                object: nil,
                userInfo: [
                    "id": report.author.id,
                    "name": report.author.name,
                    "phase": report.phase.rawValue,
                    "paths": report.paths.map(AgentEditClaims.key(for:)),
                ],
                deliverImmediately: true
            )
        }
        exit(0)
    }
}
