import Foundation

/// An agent that edits files, as the page names it.
public struct AgentAuthor: Equatable, Sendable {
    /// Stable for one agent session (and one subagent within it).
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// What an agent's tool hook says it is about to edit, or has just edited.
///
/// Read from the JSON a Claude Code or Codex hook receives on stdin. Agents
/// are told apart by session, and named after the harness and the folder
/// they run in unless `IAMDEE_AGENT_NAME` gives a name.
public struct AgentEditReport: Equatable, Sendable {
    public enum Phase: String, Sendable {
        /// The tool is about to run (PreToolUse), perhaps after a permission prompt.
        case before
        /// The tool has run (PostToolUse).
        case after
    }

    public var author: AgentAuthor
    public var phase: Phase
    /// Absolute paths of the files the tool writes.
    public var paths: [String]

    public init(author: AgentAuthor, phase: Phase, paths: [String]) {
        self.author = author
        self.phase = phase
        self.paths = paths
    }

    /// The report in a hook payload, or nil if it names no file or no session.
    public init?(payload: Data, environment: [String: String] = [:]) {
        guard let json = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let session = json["session_id"] as? String, !session.isEmpty else { return nil }
        let cwd = (json["cwd"] as? String).map { URL(filePath: $0, directoryHint: .isDirectory) }
        let paths = Self.paths(in: json["tool_input"]).map { path in
            URL(filePath: path, relativeTo: path.hasPrefix("/") ? nil : cwd).standardizedFileURL.path
        }
        guard !paths.isEmpty else { return nil }

        var id = session
        var name: String
        if let given = [environment["IAMDEE_AGENT_NAME"], environment["EDITMD_AGENT_NAME"]]
            .compactMap({ $0 }).first(where: { !$0.isEmpty }) {
            name = given
        } else {
            let transcript = json["transcript_path"] as? String ?? ""
            name = transcript.contains("/.codex/") ? "Codex" : "Claude"
            if let cwd { name += " · \(cwd.lastPathComponent)" }
        }
        if let agent = json["agent_id"] as? String, !agent.isEmpty {
            id += "/\(agent)"
            name += " · \(json["agent_type"] as? String ?? "subagent")"
        }
        self.init(
            author: AgentAuthor(id: id, name: name),
            phase: json["hook_event_name"] as? String == "PostToolUse" ? .after : .before,
            paths: Array(NSOrderedSet(array: paths)) as! [String]
        )
    }

    /// File paths in a tool's input: the fields edit tools name their file
    /// with, and the file headers of an `apply_patch` patch.
    private static func paths(in input: Any?) -> [String] {
        var found: [String] = []
        func visit(_ value: Any?, key: String?) {
            switch value {
            case let dictionary as [String: Any]:
                for (key, value) in dictionary.sorted(by: { $0.key < $1.key }) { visit(value, key: key) }
            case let array as [Any]:
                array.forEach { visit($0, key: key) }
            case let string as String:
                if let key, ["file_path", "notebook_path", "path"].contains(key) {
                    found.append(string)
                } else {
                    found += patchedFiles(string)
                }
            default:
                break
            }
        }
        visit(input, key: nil)
        return found.filter { !$0.isEmpty }
    }

    private static let patchHeaders = ["*** Add File: ", "*** Update File: ", "*** Move to: "]

    private static func patchedFiles(_ text: String) -> [String] {
        guard text.contains("*** Begin Patch") else { return [] }
        return text.split(whereSeparator: \.isNewline).compactMap { line in
            patchHeaders.first(where: line.hasPrefix).map { line.dropFirst($0.count).trimmingCharacters(in: .whitespaces) }
        }
    }
}

/// Which agent changed a file, going by the reports agents send.
///
/// An agent reports before it writes and again after. The first report
/// claims the file for as long as the tool may wait on a permission prompt;
/// the second shortens the claim to the moment the file change takes to be
/// noticed. A change is the most recent claimant's. Changes with no live
/// claim belong to nobody known.
public struct AgentEditClaims: Sendable {
    public struct Policy: Equatable, Sendable {
        /// How long a claim made before writing lasts.
        public var waiting: TimeInterval = 600
        /// How long a claim lasts once the agent says it has written.
        public var settle: TimeInterval = 3

        public init(waiting: TimeInterval = 600, settle: TimeInterval = 3) {
            self.waiting = waiting
            self.settle = settle
        }
    }

    private struct Claim {
        var author: AgentAuthor
        var reported: TimeInterval
        var expires: TimeInterval
    }

    public let policy: Policy
    /// By path, then by author id.
    private var claims: [String: [String: Claim]] = [:]

    public init(policy: Policy = Policy()) {
        self.policy = policy
    }

    /// The form both sides compare paths in: `/tmp/x` and `/private/tmp/x`,
    /// or a path through a symlinked folder, name the same file.
    /// A file that does not exist yet goes by its folder's real path.
    public static func key(for path: String) -> String {
        let url = URL(filePath: path).standardizedFileURL
        if let real = realPath(url.path) { return real }
        guard let folder = realPath(url.deletingLastPathComponent().path) else { return url.path }
        return URL(filePath: folder, directoryHint: .isDirectory).appending(path: url.lastPathComponent).path
    }

    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    public mutating func report(_ report: AgentEditReport, at now: TimeInterval) {
        let lasts = report.phase == .before ? policy.waiting : policy.settle
        for path in report.paths {
            claims[path, default: [:]][report.author.id] = Claim(author: report.author, reported: now, expires: now + lasts)
        }
        prune(at: now)
    }

    /// The agent that changed the file at `path`, if any has claimed it.
    public mutating func author(ofChangeTo path: String, at now: TimeInterval) -> AgentAuthor? {
        prune(at: now)
        return claims[path]?.values.max { $0.reported < $1.reported }?.author
    }

    private mutating func prune(at now: TimeInterval) {
        claims = claims.compactMapValues { byAuthor in
            let live = byAuthor.filter { $0.value.expires >= now }
            return live.isEmpty ? nil : live
        }
    }
}

/// A running process that may be a coding agent.
public struct AgentProcess: Equatable, Sendable {
    public var pid: Int32
    /// When it started, so a reused pid is a different agent.
    public var started: UInt64
    /// The executable's name, as `ps -o comm=` shows it.
    public var command: String
    /// Its working directory.
    public var directory: String

    public init(pid: Int32, started: UInt64, command: String, directory: String) {
        self.pid = pid
        self.started = started
        self.command = command
        self.directory = directory
    }

    /// The display names of the agents iamdee recognizes, by executable name.
    public static let known: [String: String] = [
        "claude": "Claude", "codex": "Codex", "gemini": "Gemini", "aider": "Aider",
        "opencode": "OpenCode", "amp": "Amp", "goose": "Goose", "cursor-agent": "Cursor",
    ]

    /// The agent behind a change to the file at `path` when no agent reported
    /// it: the one working in the deepest folder that holds the file. Nobody,
    /// if no agent works above the file, or two work in that same folder.
    public static func author(ofChangeTo path: String, among processes: [AgentProcess]) -> AgentAuthor? {
        let candidates = processes.filter { process in
            known[process.command] != nil && (path.hasPrefix(process.directory.hasSuffix("/") ? process.directory : process.directory + "/"))
        }
        guard let deepest = candidates.map(\.directory.count).max() else { return nil }
        let closest = candidates.filter { $0.directory.count == deepest }
        guard closest.count == 1, let process = closest.first else { return nil }
        let folder = URL(filePath: process.directory).lastPathComponent
        return AgentAuthor(
            id: "process:\(process.pid):\(process.started)",
            name: "\(known[process.command]!) · \(folder.isEmpty ? "/" : folder)"
        )
    }
}
