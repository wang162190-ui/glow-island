import Dispatch
import Foundation

public struct CodexModelSettings: Equatable, Codable, Sendable {
    public let name: String
    public let effort: String?
}

public struct CodexSubagent: Equatable, Codable, Sendable {
    public let parentID: String
    public let nickname: String?
    public let role: String?

    init?(sessionID: String, metadata: [String: Any]) {
        let source = metadata["source"] as? [String: Any]
        let subagent = source?["subagent"] as? [String: Any]
        let spawn = subagent?["thread_spawn"] as? [String: Any]
        let parent = metadata["parent_thread_id"] as? String ?? spawn?["parent_thread_id"] as? String
        guard let parent, let uuid = UUID(uuidString: parent),
              uuid.uuidString.lowercased() != sessionID.lowercased() else { return nil }
        parentID = uuid.uuidString.lowercased()
        nickname = (metadata["agent_nickname"] as? String ?? spawn?["agent_nickname"] as? String)
            .map { String($0.prefix(48)) }
        role = (spawn?["agent_role"] as? String).map { String($0.prefix(48)) }
    }
}

public struct CodexSessionMetadata: Equatable, Codable, Sendable {
    public var transcriptPath: String?
    public var initialUserPrompt: String?
    public var lastUserPrompt: String?
    public var lastAssistantMessage: String?
    public var currentTool: String?
    public var currentCommandPreview: String?
    public var modelSettings: CodexModelSettings?
    public var subagent: CodexSubagent?
    // Derived from the completion event only. Do not persist or relay reply excerpts.
    package var finalExcerpt: String?

    private enum CodingKeys: String, CodingKey {
        case transcriptPath, initialUserPrompt, lastUserPrompt, lastAssistantMessage
        case currentTool, currentCommandPreview, modelSettings, subagent
    }

    public init(
        transcriptPath: String? = nil,
        initialUserPrompt: String? = nil,
        lastUserPrompt: String? = nil,
        lastAssistantMessage: String? = nil,
        currentTool: String? = nil,
        currentCommandPreview: String? = nil,
        modelSettings: CodexModelSettings? = nil,
        subagent: CodexSubagent? = nil
    ) {
        self.transcriptPath = transcriptPath
        self.initialUserPrompt = initialUserPrompt
        self.lastUserPrompt = lastUserPrompt
        self.lastAssistantMessage = lastAssistantMessage
        self.currentTool = currentTool
        self.currentCommandPreview = currentCommandPreview
        self.modelSettings = modelSettings
        self.subagent = subagent
    }

    public var isEmpty: Bool {
        transcriptPath == nil
            && initialUserPrompt == nil
            && lastUserPrompt == nil
            && lastAssistantMessage == nil
            && currentTool == nil
            && currentCommandPreview == nil
            && modelSettings == nil
            && subagent == nil
            && finalExcerpt == nil
    }

    package var sanitizedPrompts: Self {
        var metadata = self
        metadata.initialUserPrompt = initialUserPrompt.flatMap(CodexRolloutReducer.userVisiblePromptSegment)
        metadata.lastUserPrompt = lastUserPrompt.flatMap(CodexRolloutReducer.userVisiblePromptSegment)
        return metadata
    }
}

public struct CodexTrackedSessionRecord: Equatable, Codable, Sendable {
    public var sessionID: String
    public var title: String
    public var origin: SessionOrigin?
    public var attachmentState: SessionAttachmentState
    public var summary: String
    public var phase: SessionPhase
    public var updatedAt: Date
    public var jumpTarget: JumpTarget?
    public var codexMetadata: CodexSessionMetadata?

    public init(
        sessionID: String,
        title: String,
        origin: SessionOrigin? = nil,
        attachmentState: SessionAttachmentState = .stale,
        summary: String,
        phase: SessionPhase,
        updatedAt: Date,
        jumpTarget: JumpTarget? = nil,
        codexMetadata: CodexSessionMetadata? = nil
    ) {
        self.sessionID = sessionID
        self.title = title
        self.origin = origin
        self.attachmentState = attachmentState
        self.summary = summary
        self.phase = phase
        self.updatedAt = updatedAt
        self.jumpTarget = jumpTarget
        self.codexMetadata = codexMetadata
    }

    public init(session: AgentSession) {
        self.init(
            sessionID: session.id,
            title: session.title,
            origin: session.origin,
            attachmentState: session.attachmentState,
            summary: session.summary,
            phase: session.phase,
            updatedAt: session.updatedAt,
            jumpTarget: session.jumpTarget,
            codexMetadata: session.codexMetadata
        )
    }

    public var session: AgentSession {
        var session = AgentSession(
            id: sessionID,
            title: title,
            tool: .codex,
            origin: origin,
            attachmentState: attachmentState,
            phase: phase,
            summary: summary,
            updatedAt: updatedAt,
            jumpTarget: jumpTarget,
            codexMetadata: codexMetadata?.sanitizedPrompts
        )
        // Re-derive the Codex.app flag from the persisted terminalApp so
        // restarted sessions continue to use app-level liveness rather than
        // falling back to CLI subprocess matching (which would kill them).
        session.isCodexAppSession = jumpTarget?.terminalApp == "Codex.app"
        return session
    }

    private enum CodingKeys: String, CodingKey {
        case sessionID
        case title
        case origin
        case attachmentState
        case summary
        case phase
        case updatedAt
        case jumpTarget
        case codexMetadata
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decode(String.self, forKey: .sessionID)
        title = try container.decode(String.self, forKey: .title)
        origin = try container.decodeIfPresent(SessionOrigin.self, forKey: .origin)
        attachmentState = try container.decodeIfPresent(SessionAttachmentState.self, forKey: .attachmentState) ?? .stale
        summary = try container.decode(String.self, forKey: .summary)
        phase = try container.decode(SessionPhase.self, forKey: .phase)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        jumpTarget = try container.decodeIfPresent(JumpTarget.self, forKey: .jumpTarget)
        codexMetadata = try container.decodeIfPresent(CodexSessionMetadata.self, forKey: .codexMetadata)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sessionID, forKey: .sessionID)
        try container.encode(title, forKey: .title)
        try container.encodeIfPresent(origin, forKey: .origin)
        try container.encode(attachmentState, forKey: .attachmentState)
        try container.encode(summary, forKey: .summary)
        try container.encode(phase, forKey: .phase)
        try container.encode(updatedAt, forKey: .updatedAt)
        try container.encodeIfPresent(jumpTarget, forKey: .jumpTarget)
        try container.encodeIfPresent(codexMetadata, forKey: .codexMetadata)
    }
}

public extension CodexTrackedSessionRecord {
    var restorableSession: AgentSession {
        var session = session
        session.attachmentState = .stale
        return session
    }

    var shouldRestoreToLiveState: Bool {
        origin != .demo && !LegacyMockSessionIDs.all.contains(sessionID)
            && !CodexInternalSessionFilter.shouldSkipSession(transcriptPath: codexMetadata?.transcriptPath)
    }
}

private enum LegacyMockSessionIDs {
    static let all: Set<String> = [
        "claude-fix-auth-bug",
        "codex-backend-server",
        "gemini-optimize-queries",
        "session-running",
        "session-recent",
        "session-claude-research",
        "session-personal",
        "session-open-agent-sdk",
        "session-voice-input",
        "session-agents",
        "session-claude",
        "session-hooks",
        "session-approval",
        "session-question",
        "session-completion",
        "session-completion-long",
    ]
}

public final class CodexSessionStore: @unchecked Sendable {
    public let fileURL: URL
    private let fileManager: FileManager

    public static var defaultDirectoryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/open-island", isDirectory: true)
    }

    public static var defaultFileURL: URL {
        defaultDirectoryURL.appendingPathComponent("session-terminals.json")
    }

    public init(
        fileURL: URL = CodexSessionStore.defaultFileURL,
        fileManager: FileManager = .default
    ) {
        self.fileURL = fileURL
        self.fileManager = fileManager
    }

    public func load() throws -> [CodexTrackedSessionRecord] {
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return []
        }

        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([CodexTrackedSessionRecord].self, from: data)
    }

    public func save(_ records: [CodexTrackedSessionRecord]) throws {
        let directoryURL = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        let data = try encoder.encode(records)
        try data.write(to: fileURL, options: .atomic)
    }
}

public enum CodexArchivedSessionIndex: Sendable {
    public static var defaultDirectoryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/archived_sessions", isDirectory: true)
    }

    /// Session IDs whose rollout files Codex moved into `archived_sessions/`.
    public static func archivedSessionIDs(
        fileManager: FileManager = .default,
        directoryURL: URL = defaultDirectoryURL
    ) -> Set<String> {
        guard let names = try? fileManager.contentsOfDirectory(atPath: directoryURL.path) else {
            return []
        }

        var ids = Set<String>()
        for name in names where name.hasPrefix("rollout-") && name.hasSuffix(".jsonl") {
            guard let sessionID = sessionID(fromArchivedRolloutFilename: name) else {
                continue
            }
            ids.insert(sessionID)
        }
        return ids
    }

    static func sessionID(fromArchivedRolloutFilename filename: String) -> String? {
        guard let range = filename.range(
            of: #"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.jsonl$"#,
            options: [.regularExpression, .caseInsensitive]
        ) else {
            return nil
        }
        let match = String(filename[range])
        return match.replacingOccurrences(of: ".jsonl", with: "")
    }
}

public enum CodexAppSessionReconciler {
    public static func reconciliationEvents(
        for sessions: [AgentSession],
        archivedSessionIDs: Set<String>,
        fileManager: FileManager = .default,
        now: Date = .now
    ) -> [AgentEvent] {
        sessions.compactMap { event(for: $0, archivedSessionIDs: archivedSessionIDs, fileManager: fileManager, now: now) }
    }

    /// Emits completion updates for Codex.app sessions stuck in `.running`
    /// when their rollout transcript is missing — a common outcome when Codex
    /// blocks on quota before writing `turn_complete`.
    public static func stalledRunningEvents(
        for sessions: [AgentSession],
        fileManager: FileManager = .default,
        now: Date = .now
    ) -> [AgentEvent] {
        reconciliationEvents(
            for: sessions,
            archivedSessionIDs: [],
            fileManager: fileManager,
            now: now
        )
    }

    private static func event(
        for session: AgentSession,
        archivedSessionIDs: Set<String>,
        fileManager: FileManager,
        now: Date
    ) -> AgentEvent? {
        guard session.tool == .codex,
              !session.isSessionEnded,
              session.isCodexAppSession || session.jumpTarget?.terminalApp == "Codex.app" else {
            return nil
        }

        if archivedSessionIDs.contains(session.id)
            || isArchivedTranscriptPath(session.codexMetadata?.transcriptPath) {
            return .sessionCompleted(
                SessionCompleted(
                    sessionID: session.id,
                    summary: "Codex thread archived.",
                    timestamp: now,
                    isSessionEnd: true
                )
            )
        }

        guard session.phase == .running else {
            return nil
        }

        let transcriptPath = session.codexMetadata?.transcriptPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !transcriptPath.isEmpty else {
            return nil
        }
        guard fileManager.fileExists(atPath: transcriptPath) else {
            return .activityUpdated(
                SessionActivityUpdated(
                    sessionID: session.id,
                    summary: "Turn stalled.",
                    phase: .completed,
                    timestamp: now
                )
            )
        }

        return nil
    }

    private static func isArchivedTranscriptPath(_ transcriptPath: String?) -> Bool {
        guard let transcriptPath = transcriptPath?.trimmingCharacters(in: .whitespacesAndNewlines),
              !transcriptPath.isEmpty else {
            return false
        }

        return transcriptPath.contains("/.codex/archived_sessions/")
    }
}

struct CodexRolloutDiscoveryDiagnostics: Equatable, Sendable {
    var bytesRead = 0
    var parsedFileCount = 0
    var cacheHitCount = 0
}

public final class CodexRolloutDiscovery: @unchecked Sendable {
    private struct Candidate {
        var fileURL: URL
        var modifiedAt: Date
        var fileSize: Int
    }

    /// Per-file incremental parse state. `snapshot`/`sessionMeta` only
    /// reflect bytes up to `consumedOffset` — always the end of the last
    /// complete line — so a partial trailing line is never folded in twice
    /// when a later append completes it.
    private struct ParseState {
        var consumedOffset: Int
        var snapshot: CodexRolloutSnapshot
        var sessionMeta: SessionMeta?
        var fileSize: Int
        var modifiedAt: Date
        var record: CodexTrackedSessionRecord?
    }

    private struct SessionMeta {
        var sessionID: String
        var cwd: String
        var timestamp: Date?
        var isInternalReview: Bool
        var originator: String?
        var subagent: CodexSubagent?

        var isCodexDesktop: Bool {
            guard let originator else { return false }
            return ["codex desktop", "codex_work_desktop"].contains(originator.lowercased())
        }

        var workspaceName: String {
            let workspace = URL(fileURLWithPath: cwd).lastPathComponent
            return workspace.isEmpty ? "Workspace" : workspace
        }

        var sessionTitle: String {
            "Codex · \(workspaceName)"
        }

        var defaultSummary: String {
            "Started Codex session in \(workspaceName)."
        }
    }

    public static var defaultRootURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/sessions", isDirectory: true)
    }

    private let rootURL: URL
    private let fileManager: FileManager
    private let maxAge: TimeInterval
    private let maxFiles: Int

    private let stateLock = NSLock()
    private var parseStates: [String: ParseState] = [:]
    private var scanInProgress = false
    private var _lastScanDiagnostics = CodexRolloutDiscoveryDiagnostics()

    var lastScanDiagnostics: CodexRolloutDiscoveryDiagnostics {
        stateLock.withLock { _lastScanDiagnostics }
    }

    // A tail can start in a copied parent turn. Resume discovery's child snapshot
    // even if a hook used another spelling of the same path (e.g. /var and /private/var).
    fileprivate func subagentBaseline(for target: CodexRolloutWatchTarget) -> (Int, CodexRolloutSnapshot)? {
        let match = stateLock.withLock {
            parseStates.first { $0.value.sessionMeta?.sessionID == target.sessionID && $0.value.sessionMeta?.subagent != nil }
        }
        guard let (path, state) = match,
              path == target.transcriptPath ||
              URL(fileURLWithPath: path).resolvingSymlinksInPath() == URL(fileURLWithPath: target.transcriptPath).resolvingSymlinksInPath()
        else { return nil }
        return (state.consumedOffset, state.snapshot)
    }

    public init(
        rootURL: URL = CodexRolloutDiscovery.defaultRootURL,
        fileManager: FileManager = .default,
        maxAge: TimeInterval = 86_400,
        maxFiles: Int = 40
    ) {
        self.rootURL = rootURL
        self.fileManager = fileManager
        self.maxAge = maxAge
        self.maxFiles = maxFiles
    }

    // Older unread rows are navigation targets, not live sessions. Resolve only
    // their desktop rollouts, without extending the live scan or event stream.
    package struct UnreadSource: Sendable {
        fileprivate let sessionID: String
        fileprivate var files: [URL] = []
        package fileprivate(set) var title: String?

        package func replies(for turnIDs: Set<String>, expanded: Bool) -> [String: String] {
            var result: [String: String] = [:]
            for url in files.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }) {
                guard !Task.isCancelled, result.count < turnIDs.count else { break }
                guard let file = try? FileHandle(forReadingFrom: url) else { continue }
                defer { try? file.close() }
                try? readReplies(file, turnIDs: turnIDs, expanded: expanded, into: &result)
            }
            return result
        }

        private func readReplies(_ file: FileHandle, turnIDs: Set<String>, expanded: Bool,
                                 into result: inout [String: String]) throws {
            let size = 256 * 1024
            // The file may have been rotated or replaced since startup.
            guard let head = try file.read(upToCount: size), let newline = head.firstIndex(of: 10),
                  let header = CodexRolloutDiscovery.parseSessionMeta(fromLine: head[..<newline]),
                  header.sessionID == sessionID, header.isCodexDesktop,
                  !header.isInternalReview, header.subagent == nil else { return }
            let marker = Data(#""last_agent_message""#.utf8)
            let end = try file.seekToEnd()
            let start = !expanded && end > size ? end - UInt64(size) : 0
            try file.seek(toOffset: start)
            var pending = Data()
            var skipFirst = start > 0
            while !Task.isCancelled, result.count < turnIDs.count, let data = try file.read(upToCount: size), !data.isEmpty {
                consumeRolloutLines(data, pending: &pending) { line in
                    if skipFirst { skipFirst = false; return }
                    guard line.range(of: marker) != nil,
                          let object = codexRolloutJSONObject(for: line), object["type"] as? String == "event_msg",
                          let payload = object["payload"] as? [String: Any],
                          let type = payload["type"] as? String, type == "task_complete" || type == "turn_complete",
                          let turn = payload["turn_id"] as? String, turnIDs.contains(turn), result[turn] == nil,
                          let message = payload["last_agent_message"] as? String, !message.isEmpty else { return }
                    result[turn] = String(message.prefix(256))
                }
                // Discard oversized partial lines such as embedded screenshots.
                if pending.count > size { pending.removeAll(); skipFirst = true }
            }
        }
    }

    package func unreadSources(for sessionIDs: Set<String>) -> [String: UnreadSource] {
        guard !sessionIDs.isEmpty, let files = fileManager.enumerator(at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) else { return [:] }
        var sources: [String: UnreadSource] = [:]
        for case let url as URL in files {
            guard url.pathExtension == "jsonl", url.lastPathComponent.hasPrefix("rollout-") else { continue }
            // Rotated files append "_<segment UUID>" to the original rollout name.
            let stem = url.deletingPathExtension().lastPathComponent.prefix(while: { $0 != "_" })
            let id = String(stem.suffix(36))
            guard sessionIDs.contains(id), UUID(uuidString: id) != nil,
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink == false,
                  let file = try? FileHandle(forReadingFrom: url) else { continue }
            defer { try? file.close() }
            guard let data = try? file.read(upToCount: 256 * 1024), let newline = data.firstIndex(of: 10),
                  let header = Self.parseSessionMeta(fromLine: data[..<newline]), header.sessionID == id,
                  header.isCodexDesktop, !header.isInternalReview, header.subagent == nil else { continue }
            var snapshot = CodexRolloutSnapshot()
            var pending = Data()
            consumeRolloutLines(data, pending: &pending) { line in
                if snapshot.initialUserPrompt == nil { CodexRolloutReducer.apply(bytes: line, to: &snapshot) }
            }
            guard !snapshot.awaitingSideTurn else { continue }
            var source = sources[id] ?? UnreadSource(sessionID: id)
            if source.title == nil || !url.lastPathComponent.contains("_") {
                source.title = snapshot.initialUserPrompt ?? source.title
            }
            source.files.append(url)
            sources[id] = source
        }
        return sources
    }

    public func discoverRecentSessions(now: Date = .now, paceStartup: Bool = false) -> [CodexTrackedSessionRecord] {
        // Re-entrancy guard: with a large active rollout a scan can outlast
        // the caller's 10s rediscover throttle, and overlapping scans parse
        // the same files on multiple threads at once.
        stateLock.lock()
        if scanInProgress {
            stateLock.unlock()
            return []
        }
        scanInProgress = true
        stateLock.unlock()
        var diagnostics = CodexRolloutDiscoveryDiagnostics()
        defer {
            stateLock.withLock {
                _lastScanDiagnostics = diagnostics
                scanInProgress = false
            }
        }

        guard fileManager.fileExists(atPath: rootURL.path),
              let enumerator = fileManager.enumerator(
                at: rootURL,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
              ) else {
            return []
        }

        let cutoff = now.addingTimeInterval(-maxAge)
        var candidates: [Candidate] = []

        for case let fileURL as URL in enumerator {
            guard fileURL.lastPathComponent.hasPrefix("rollout-"),
                  fileURL.pathExtension == "jsonl" else {
                continue
            }

            guard let resourceValues = try? fileURL.resourceValues(
                forKeys: [.contentModificationDateKey, .isRegularFileKey, .fileSizeKey]
            ),
            resourceValues.isRegularFile == true else {
                continue
            }

            let modifiedAt = resourceValues.contentModificationDate ?? .distantPast
            guard modifiedAt >= cutoff else {
                continue
            }

            candidates.append(Candidate(
                fileURL: fileURL,
                modifiedAt: modifiedAt,
                fileSize: resourceValues.fileSize ?? 0
            ))
        }

        let recentCandidates = candidates
            .sorted { lhs, rhs in
                if lhs.modifiedAt == rhs.modifiedAt {
                    return lhs.fileURL.lastPathComponent.localizedStandardCompare(rhs.fileURL.lastPathComponent) == .orderedDescending
                }

                return lhs.modifiedAt > rhs.modifiedAt
            }
            .prefix(maxFiles)

        // Drop parse state for files that fell out of the scan window so
        // the cache stays bounded by `maxFiles`.
        let candidatePaths = Set(recentCandidates.map { $0.fileURL.path })
        stateLock.lock()
        parseStates = parseStates.filter { candidatePaths.contains($0.key) }
        stateLock.unlock()

        var recordsByID: [String: CodexTrackedSessionRecord] = [:]
        // Yield between batches only on the background startup scan.
        var deadline = paceStartup ? ProcessInfo.processInfo.systemUptime + 0.012 : nil
        for candidate in recentCandidates {
            guard let record = discoverRecord(
                fileURL: candidate.fileURL,
                modifiedAt: candidate.modifiedAt,
                fileSize: candidate.fileSize,
                deadline: &deadline,
                diagnostics: &diagnostics
            ) else {
                continue
            }

            if let existing = recordsByID[record.sessionID], existing.updatedAt >= record.updatedAt {
                continue
            }

            recordsByID[record.sessionID] = record
        }

        return recordsByID.values.sorted { lhs, rhs in
            if lhs.updatedAt == rhs.updatedAt {
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }

            return lhs.updatedAt > rhs.updatedAt
        }
    }

    private func discoverRecord(
        fileURL: URL,
        modifiedAt: Date,
        fileSize: Int,
        deadline: inout TimeInterval?,
        diagnostics: inout CodexRolloutDiscoveryDiagnostics
    ) -> CodexTrackedSessionRecord? {
        // Rollouts are append-only folds, so parse them incrementally:
        // cache the accumulated snapshot per file and only reduce bytes
        // past `consumedOffset`. Re-reducing every recent rollout from
        // byte 0 on each 10s rediscover pass pinned a core for hours once
        // an active session's file grew past a few tens of MB (a single
        // 80 MB rollout takes ~the whole 10s window to fold), and the
        // resulting overlap stacked concurrent full parses on top.
        let path = fileURL.path

        stateLock.lock()
        var state = parseStates[path]
        stateLock.unlock()

        if let cached = state, cached.fileSize == fileSize, cached.modifiedAt == modifiedAt {
            diagnostics.cacheHitCount += 1
            return cached.record
        }
        if let cached = state,
           fileSize < cached.consumedOffset
               || (fileSize == cached.fileSize && modifiedAt != cached.modifiedAt) {
            // Truncated or rewritten in place — the cached fold no longer
            // matches the bytes on disk. A same-size rewrite has no appended
            // suffix to parse, so its changed modification date must also
            // invalidate the snapshot.
            state = nil
        }

        guard let fileHandle = try? FileHandle(forReadingFrom: fileURL) else {
            return nil
        }
        defer { try? fileHandle.close() }
        diagnostics.parsedFileCount += 1

        var snapshot = state?.snapshot ?? CodexRolloutSnapshot()
        var sessionMeta = state?.sessionMeta
        var startOffset = state?.consumedOffset ?? 0

        if startOffset > 0 {
            do {
                try fileHandle.seek(toOffset: UInt64(startOffset))
            } catch {
                snapshot = CodexRolloutSnapshot()
                sessionMeta = nil
                startOffset = 0
            }
        }

        var buffer = Data()
        var bytesRead = 0

        while let chunk = try? fileHandle.read(upToCount: Self.streamingChunkSize),
              !chunk.isEmpty {
            if let limit = deadline, ProcessInfo.processInfo.systemUptime >= limit {
                Thread.sleep(forTimeInterval: 0.006)
                deadline = ProcessInfo.processInfo.systemUptime + 0.012
            }
            bytesRead += chunk.count
            diagnostics.bytesRead += chunk.count
            consumeRolloutLines(chunk, pending: &buffer) { line in
                CodexRolloutReducer.apply(bytes: line, to: &snapshot)
                if sessionMeta == nil {
                    sessionMeta = Self.parseSessionMeta(fromLine: line)
                }
            }
        }

        // Cache only the fold over complete lines; the leftover partial
        // line is folded into a throwaway copy below so it can't be
        // applied twice once a later append completes it.
        let consumedOffset = startOffset + bytesRead - buffer.count

        var recordSnapshot = snapshot
        var recordMeta = sessionMeta

        // A trailing line without a final newline should still count.
        if !buffer.isEmpty {
            CodexRolloutReducer.apply(bytes: buffer, to: &recordSnapshot)
            if recordMeta == nil {
                recordMeta = Self.parseSessionMeta(fromLine: buffer)
            }
        }

        let record = makeRecord(
            fileURL: fileURL,
            modifiedAt: modifiedAt,
            snapshot: recordSnapshot,
            sessionMeta: recordMeta
        )

        stateLock.lock()
        parseStates[path] = ParseState(
            consumedOffset: consumedOffset,
            snapshot: snapshot,
            sessionMeta: sessionMeta,
            fileSize: fileSize,
            modifiedAt: modifiedAt,
            record: record
        )
        stateLock.unlock()

        return record
    }

    private func makeRecord(
        fileURL: URL,
        modifiedAt: Date,
        snapshot: CodexRolloutSnapshot,
        sessionMeta: SessionMeta?
    ) -> CodexTrackedSessionRecord? {
        guard let sessionMeta, !sessionMeta.isInternalReview, !snapshot.awaitingSideTurn else { return nil }

        let summary = snapshot.summary ?? sessionMeta.defaultSummary
        let updatedAt = snapshot.updatedAt ?? sessionMeta.timestamp ?? modifiedAt
        var metadata = snapshot.metadata
        metadata.transcriptPath = fileURL.path
        metadata.subagent = sessionMeta.subagent
        let jumpTarget = sessionMeta.isCodexDesktop
            ? JumpTarget(
                terminalApp: "Codex.app",
                workspaceName: sessionMeta.workspaceName,
                paneTitle: sessionMeta.sessionTitle,
                workingDirectory: sessionMeta.cwd,
                codexThreadID: sessionMeta.sessionID
            )
            : nil

        return CodexTrackedSessionRecord(
            sessionID: sessionMeta.sessionID,
            title: sessionMeta.sessionTitle,
            origin: .live,
            attachmentState: .stale,
            summary: summary,
            phase: snapshot.phase,
            updatedAt: updatedAt,
            jumpTarget: jumpTarget,
            codexMetadata: metadata
        )
    }

    private static let streamingChunkSize = 64 * 1_024

    private static func parseSessionMeta(fromLine line: Data) -> SessionMeta? {
        guard let object = codexRolloutJSONObject(for: line),
              object["type"] as? String == "session_meta" else {
            return nil
        }

        let payload = object["payload"] as? [String: Any] ?? [:]
        guard let sessionID = payload["id"] as? String,
              !sessionID.isEmpty,
              let cwd = payload["cwd"] as? String,
              !cwd.isEmpty else {
            return nil
        }

        return SessionMeta(
            sessionID: sessionID,
            cwd: cwd,
            timestamp: codexRolloutParseTimestamp(
                (payload["timestamp"] as? String) ?? (object["timestamp"] as? String)
            ),
            isInternalReview: CodexInternalSessionFilter.isInternalReview(metadata: payload),
            originator: payload["originator"] as? String,
            subagent: CodexSubagent(sessionID: sessionID, metadata: payload)
        )
    }
}

public struct CodexRolloutWatchTarget: Equatable, Sendable {
    public var sessionID: String
    public var transcriptPath: String

    public init(sessionID: String, transcriptPath: String) {
        self.sessionID = sessionID
        self.transcriptPath = transcriptPath
    }
}

public struct CodexRolloutSnapshot: Equatable, Sendable {
    fileprivate var inheritedLinesRemaining = 0
    fileprivate var awaitingSideTurn = false
    fileprivate var delegationID: String?
    fileprivate struct FinalAnswer: Equatable, Sendable {
        let turnID: String
        let text: String
    }
    fileprivate var pendingAnswer: FinalAnswer?
    var resultTurnID: String?
    var finalExcerpt: String?
    public var summary: String?
    public var phase: SessionPhase
    public var updatedAt: Date?
    public var initialUserPrompt: String?
    public var lastUserPrompt: String?
    public var lastAssistantMessage: String?
    public var currentTool: String?
    public var currentCommandPreview: String?
    public var modelSettings: CodexModelSettings?
    public var isCompleted: Bool
    public var isInterrupted: Bool

    public init(
        summary: String? = nil,
        phase: SessionPhase = .running,
        updatedAt: Date? = nil,
        initialUserPrompt: String? = nil,
        lastUserPrompt: String? = nil,
        lastAssistantMessage: String? = nil,
        currentTool: String? = nil,
        currentCommandPreview: String? = nil,
        isCompleted: Bool = false,
        isInterrupted: Bool = false,
        modelSettings: CodexModelSettings? = nil
    ) {
        self.summary = summary
        self.phase = phase
        self.updatedAt = updatedAt
        self.initialUserPrompt = initialUserPrompt
        self.lastUserPrompt = lastUserPrompt
        self.lastAssistantMessage = lastAssistantMessage
        self.currentTool = currentTool
        self.currentCommandPreview = currentCommandPreview
        self.modelSettings = modelSettings
        self.isCompleted = isCompleted
        self.isInterrupted = isInterrupted
    }

    public var metadata: CodexSessionMetadata {
        var result = CodexSessionMetadata(
            initialUserPrompt: initialUserPrompt,
            lastUserPrompt: lastUserPrompt,
            lastAssistantMessage: lastAssistantMessage,
            currentTool: currentTool,
            currentCommandPreview: currentCommandPreview,
            modelSettings: modelSettings
        )
        result.finalExcerpt = isCompleted && !isInterrupted ? finalExcerpt : nil
        return result
    }
}

public enum CodexRolloutReducer {
    static func hasSideTurn(in records: Data) -> Bool {
        var snapshot = CodexRolloutSnapshot()
        snapshot.awaitingSideTurn = true
        for line in records.split(separator: 10) {
            apply(bytes: line, to: &snapshot)
            if !snapshot.awaitingSideTurn { return true }
        }
        return false
    }

    public static func snapshot(for lines: [String]) -> CodexRolloutSnapshot {
        var snapshot = CodexRolloutSnapshot()
        lines.forEach { apply(line: $0, to: &snapshot) }
        return snapshot
    }

    public static func apply(line: String, to snapshot: inout CodexRolloutSnapshot) {
        apply(bytes: Data(line.utf8), to: &snapshot)
    }

    fileprivate static func apply(bytes: Data, to snapshot: inout CodexRolloutSnapshot) {
        if snapshot.inheritedLinesRemaining > 0 {
            snapshot.inheritedLinesRemaining -= 1
            return
        }
        guard let object = codexRolloutJSONObject(for: bytes) else {
            return
        }

        let timestamp = parseTimestamp(object["timestamp"] as? String)
        let payload = object["payload"] as? [String: Any] ?? [:]

        switch object["type"] as? String {
        case "session_meta":
            if payload["attached_thread"] as? Bool == true {
                snapshot.awaitingSideTurn = true
            }
            // Codex counts the inherited JSONL records after the child's own header.
            if let count = payload["subagent_history_start_ordinal"] as? Int, count > 0,
               let id = payload["id"] as? String, CodexSubagent(sessionID: id, metadata: payload) != nil {
                snapshot.inheritedLinesRemaining = count
            }
        case "turn_context":
            if let name = (payload["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !name.isEmpty {
                let effort = (payload["effort"] as? String ?? payload["reasoning_effort"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let known = ["none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"]
                snapshot.modelSettings = CodexModelSettings(
                    name: String(name.prefix(100)), effort: effort.flatMap { known.contains($0) ? $0 : nil }
                )
            }
        case "event_msg":
            applyEventMessage(payload, timestamp: timestamp, to: &snapshot)
        case "response_item":
            applyResponseItem(payload, timestamp: timestamp, to: &snapshot)
        default:
            break
        }
    }

    public static func events(
        from oldSnapshot: CodexRolloutSnapshot?,
        to newSnapshot: CodexRolloutSnapshot,
        sessionID: String,
        transcriptPath: String
    ) -> [AgentEvent] {
        guard !newSnapshot.awaitingSideTurn else { return [] }
        var events: [AgentEvent] = []
        let timestamp = newSnapshot.updatedAt ?? .now
        var oldMetadata = oldSnapshot?.metadata
        oldMetadata?.transcriptPath = transcriptPath
        var newMetadata = newSnapshot.metadata
        newMetadata.transcriptPath = transcriptPath

        if oldMetadata != newMetadata {
            events.append(
                .sessionMetadataUpdated(
                    SessionMetadataUpdated(
                        sessionID: sessionID,
                        codexMetadata: newMetadata,
                        timestamp: timestamp
                    )
                )
            )
        }

        let oldSummary = oldSnapshot?.summary
        let oldPhase = oldSnapshot?.phase
        let oldCompleted = oldSnapshot?.isCompleted ?? false
        let oldInterrupted = oldSnapshot?.isInterrupted ?? false
        let newSummary = newSnapshot.summary ?? oldSummary ?? "Codex updated the current turn."

        if newSnapshot.isCompleted {
            if !oldCompleted || oldSnapshot?.resultTurnID != newSnapshot.resultTurnID || oldSummary != newSummary
                || oldInterrupted != newSnapshot.isInterrupted || oldSnapshot?.finalExcerpt != newSnapshot.finalExcerpt {
                var result = SessionCompleted(sessionID: sessionID, summary: newSummary,
                    timestamp: timestamp, isInterrupt: newSnapshot.isInterrupted)
                result.failed = newSummary == "Rate limit reached." && newSnapshot.finalExcerpt == nil
                if !newSnapshot.isInterrupted {
                    result.resultTurnID = newSnapshot.resultTurnID
                    result.finalExcerpt = newSnapshot.finalExcerpt
                }
                events.append(.sessionCompleted(result))
            }
        } else if oldSummary != newSummary || oldPhase != newSnapshot.phase {
            events.append(
                .activityUpdated(
                    SessionActivityUpdated(
                        sessionID: sessionID,
                        summary: newSummary,
                        phase: newSnapshot.phase,
                        timestamp: timestamp
                    )
                )
            )
        }

        return events
    }

    private static func applyEventMessage(
        _ payload: [String: Any],
        timestamp: Date?,
        to snapshot: inout CodexRolloutSnapshot
    ) {
        switch payload["type"] as? String {
        case "task_started", "turn_started":
            snapshot.awaitingSideTurn = false
            snapshot.pendingAnswer = nil
            snapshot.resultTurnID = nil
            snapshot.finalExcerpt = nil
            snapshot.modelSettings = nil
            snapshot.phase = .running
            snapshot.isCompleted = false
            snapshot.isInterrupted = false
            snapshot.summary = snapshot.summary ?? "Codex started a new turn."
        case "item_completed":
            guard let item = payload["item"] as? [String: Any] else { break }
            if item["type"] as? String == "FunctionCallOutput", item["kind"] as? String == "delegation" {
                applyDelegation(item, timestamp: timestamp, to: &snapshot)
            } else if item["type"] as? String == "AgentMessage", item["phase"] as? String == "final_answer",
                      let text = responseMessageText(from: item, textType: "Text", skipsInjectedBlocks: false) {
                captureFinalAnswer(text, turnID: payload["turn_id"] as? String, to: &snapshot)
            }
        case "user_message":
            guard let message = userPromptText(from: payload["message"] as? String), !message.isEmpty else {
                break
            }

            applyUserMessage(message, timestamp: timestamp, to: &snapshot)
            return
        case "agent_message":
            guard let message = clipped(payload["message"] as? String), !message.isEmpty else {
                break
            }

            if payload["phase"] as? String == "final_answer" {
                captureFinalAnswer(message, turnID: payload["turn_id"] as? String, to: &snapshot)
            }
            applyAssistantMessage(message, timestamp: timestamp, to: &snapshot)
            return
        case "task_complete", "turn_complete":
            let turnID = payload["turn_id"] as? String
            let message = (payload["last_agent_message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallback = snapshot.pendingAnswer.flatMap { $0.turnID == turnID ? $0.text : nil }
            let answer = message?.isEmpty == false ? message : fallback
            snapshot.pendingAnswer = nil
            snapshot.resultTurnID = turnID
            snapshot.finalExcerpt = answer.map { String($0.prefix(256)) }
            snapshot.currentTool = nil
            snapshot.currentCommandPreview = nil
            snapshot.phase = .completed
            snapshot.isCompleted = true
            snapshot.isInterrupted = false

            if let answer {
                snapshot.lastAssistantMessage = answer
                snapshot.summary = answer
            } else {
                snapshot.summary = snapshot.summary ?? "Codex completed the turn."
            }
        case "turn_aborted":
            snapshot.pendingAnswer = nil
            snapshot.finalExcerpt = nil
            snapshot.resultTurnID = nil
            snapshot.currentTool = nil
            snapshot.currentCommandPreview = nil
            snapshot.phase = .completed
            snapshot.isCompleted = true
            snapshot.isInterrupted = true
            snapshot.summary = "Codex turn was interrupted."
        case "agent_reasoning", "agent_reasoning_raw_content", "agent_reasoning_section_break":
            applyThinking(to: &snapshot)
        case "exec_command_begin":
            applyToolActivity(
                "exec_command",
                preview: commandPreview(fromCommandValue: payload["command"]),
                to: &snapshot
            )
        case "terminal_interaction":
            applyToolActivity(
                "write_stdin",
                preview: clipped(payload["stdin"] as? String),
                to: &snapshot
            )
        case "exec_command_end":
            applyThinking(to: &snapshot)
        case "patch_apply_begin", "patch_apply_updated":
            applyToolActivity(
                "apply_patch",
                preview: changesPreview(from: payload),
                to: &snapshot
            )
        case "patch_apply_end":
            applyThinking(to: &snapshot)
        case "mcp_tool_call_begin":
            if let toolName = mcpToolName(from: payload) {
                applyToolActivity(
                    toolName,
                    preview: mcpToolPreview(from: payload),
                    to: &snapshot
                )
            }
        case "mcp_tool_call_end", "dynamic_tool_call_response":
            applyThinking(to: &snapshot)
        case "dynamic_tool_call_request":
            if let toolName = clipped(payload["tool"] as? String) {
                applyToolActivity(
                    toolName,
                    preview: jsonPreview(from: payload["arguments"]),
                    to: &snapshot
                )
            }
        case "web_search_begin":
            applyToolActivity("web_search", preview: nil, to: &snapshot)
        case "web_search_end":
            applyToolActivity(
                "web_search",
                preview: webSearchPreview(from: payload),
                to: &snapshot
            )
        case "image_generation_begin":
            applyToolActivity("image_generation", preview: nil, to: &snapshot)
        case "image_generation_end":
            applyToolActivity(
                "image_generation",
                preview: clipped(payload["revised_prompt"] as? String),
                to: &snapshot
            )
        case "view_image_tool_call":
            applyToolActivity(
                "view_image",
                preview: clipped(payload["path"] as? String),
                to: &snapshot
            )
        case "plan_update":
            applyToolActivity("update_plan", preview: nil, to: &snapshot)
        case "request_user_input", "elicitation_request":
            applyQuestionRequest(
                summary: clipped(payload["prompt"] as? String)
                    ?? clipped(payload["message"] as? String),
                to: &snapshot
            )
        case "exec_approval_request", "apply_patch_approval_request", "request_permissions":
            applyApprovalRequest(
                summary: clipped(payload["reason"] as? String)
                    ?? clipped(payload["message"] as? String),
                to: &snapshot
            )
        case "context_compacted":
            applyThinking(to: &snapshot)
        case "token_count":
            applyRateLimitSignal(payload, to: &snapshot)
        default:
            break
        }

        if let timestamp {
            snapshot.updatedAt = timestamp
        }
    }

    private static func applyRateLimitSignal(
        _ payload: [String: Any],
        to snapshot: inout CodexRolloutSnapshot
    ) {
        guard !snapshot.isCompleted else {
            return
        }

        let rateLimits = (payload["info"] as? [String: Any])?["rate_limits"] as? [String: Any]
            ?? payload["rate_limits"] as? [String: Any]
        guard let rateLimits else {
            return
        }

        if let reachedType = rateLimits["rate_limit_reached_type"] as? String,
           !reachedType.isEmpty {
            markRateLimitReached(on: &snapshot)
            return
        }

        guard let primary = rateLimits["primary"] as? [String: Any],
              let usedPercent = number(from: primary["used_percent"]),
              usedPercent >= 100,
              turnAwaitingAgentResponse(snapshot) else {
            return
        }

        markRateLimitReached(on: &snapshot)
    }

    private static func turnAwaitingAgentResponse(_ snapshot: CodexRolloutSnapshot) -> Bool {
        guard let summary = snapshot.summary?.trimmingCharacters(in: .whitespacesAndNewlines),
              !summary.isEmpty else {
            return true
        }

        if summary.hasPrefix("Prompt:") {
            return true
        }

        return summary == "Thinking."
            || summary == "Codex started a new turn."
    }

    private static func markRateLimitReached(on snapshot: inout CodexRolloutSnapshot) {
        snapshot.pendingAnswer = nil
        snapshot.currentTool = nil
        snapshot.currentCommandPreview = nil
        snapshot.phase = .completed
        snapshot.isCompleted = true
        snapshot.isInterrupted = false
        snapshot.resultTurnID = nil
        snapshot.finalExcerpt = nil
        snapshot.summary = "Rate limit reached."
    }

    private static func number(from value: Any?) -> Double? {
        switch value {
        case let number as Double:
            number
        case let number as Int:
            Double(number)
        case let number as NSNumber:
            number.doubleValue
        default:
            nil
        }
    }

    private static func applyResponseItem(
        _ payload: [String: Any],
        timestamp: Date?,
        to snapshot: inout CodexRolloutSnapshot
    ) {
        switch payload["type"] as? String {
        case "message":
            guard let role = payload["role"] as? String else {
                return
            }

            switch role {
            case "user":
                // Codex writes the inherited-history boundary as an automatic user
                // message, sometimes immediately after a parent turn_aborted.
                if let meta = payload["internal_chat_message_metadata_passthrough"] as? [String: Any],
                   (meta["turn_id"] as? String)?.hasPrefix("auto-compact-") == true,
                   let content = payload["content"] as? [[String: Any]], content.count == 1,
                   (content.first?["text"] as? String)?.hasPrefix("Side conversation boundary.") == true {
                    return
                }
                guard let message = responseMessageText(from: payload, textType: "input_text", skipsInjectedBlocks: true) else {
                    return
                }

                applyUserMessage(message, timestamp: timestamp, to: &snapshot)
            case "assistant":
                guard let message = responseMessageText(from: payload, textType: "output_text", skipsInjectedBlocks: false) else {
                    return
                }

                if payload["phase"] as? String == "final_answer" {
                    let meta = payload["internal_chat_message_metadata_passthrough"] as? [String: Any]
                    captureFinalAnswer(message, turnID: meta?["turn_id"] as? String, to: &snapshot)
                }
                applyAssistantMessage(message, timestamp: timestamp, to: &snapshot)
            default:
                return
            }

            return
        case "reasoning":
            applyThinking(to: &snapshot)
        case "function_call", "custom_tool_call":
            guard let toolName = payload["name"] as? String, !toolName.isEmpty else {
                return
            }

            applyToolActivity(
                toolName,
                preview: commandPreview(for: toolName, payload: payload),
                to: &snapshot
            )
        case "local_shell_call":
            applyToolActivity(
                "exec_command",
                preview: localShellCommandPreview(from: payload),
                to: &snapshot
            )
        case "tool_search_call":
            applyToolActivity(
                "tool_search",
                preview: toolSearchPreview(from: payload),
                to: &snapshot
            )
        case "web_search_call":
            applyToolActivity(
                "web_search",
                preview: webSearchPreview(from: payload),
                to: &snapshot
            )
        case "image_generation_call":
            applyToolActivity(
                "image_generation",
                preview: clipped(payload["revised_prompt"] as? String),
                to: &snapshot
            )
        case "compaction", "compaction_summary", "context_compaction":
            applyToolActivity("context_compaction", preview: nil, to: &snapshot)
        case "function_call_output" where isCodexDelegation(payload["namespace"] as? String, payload["name"] as? String)
            && payload["call_id"] == nil:
            applyDelegation(payload, timestamp: timestamp, to: &snapshot)
            return
        case "function_call_output", "custom_tool_call_output", "tool_search_output":
            applyThinking(to: &snapshot)
        default:
            return
        }

        if let timestamp {
            snapshot.updatedAt = timestamp
        }
    }

    private static func applyToolActivity(
        _ toolName: String,
        preview: String?,
        to snapshot: inout CodexRolloutSnapshot
    ) {
        // After task_complete, trailing tool lifecycle records can still be
        // flushed into the JSONL. They may refresh updatedAt, but must not
        // reopen the completed turn or replace the final assistant summary.
        guard !snapshot.isCompleted else {
            return
        }

        snapshot.currentTool = toolName
        snapshot.currentCommandPreview = preview
        snapshot.phase = .running
        snapshot.isCompleted = false
        snapshot.isInterrupted = false
        snapshot.summary = "Running \(displayName(for: toolName))."
    }

    private static func applyThinking(to snapshot: inout CodexRolloutSnapshot) {
        guard !snapshot.isCompleted else {
            return
        }

        snapshot.currentTool = nil
        snapshot.currentCommandPreview = nil
        snapshot.phase = .running
        snapshot.isCompleted = false
        snapshot.isInterrupted = false
        snapshot.summary = "Thinking."
    }

    private static func applyApprovalRequest(summary: String?, to snapshot: inout CodexRolloutSnapshot) {
        guard !snapshot.isCompleted else {
            return
        }

        snapshot.currentTool = nil
        snapshot.currentCommandPreview = nil
        snapshot.phase = .waitingForApproval
        snapshot.isCompleted = false
        snapshot.isInterrupted = false
        snapshot.summary = summary ?? "Approval needed."
    }

    private static func applyQuestionRequest(summary: String?, to snapshot: inout CodexRolloutSnapshot) {
        guard !snapshot.isCompleted else {
            return
        }

        snapshot.currentTool = nil
        snapshot.currentCommandPreview = nil
        snapshot.phase = .waitingForAnswer
        snapshot.isCompleted = false
        snapshot.isInterrupted = false
        snapshot.summary = summary ?? "Answer needed."
    }

    // A received cross-chat prompt appears as a tool result and as a mirrored
    // item_completed. Never extract prompts from the sender's tool response.
    private static func applyDelegation(
        _ item: [String: Any], timestamp: Date?, to snapshot: inout CodexRolloutSnapshot
    ) {
        guard !snapshot.isCompleted, isCodexDelegation(item["namespace"] as? String, item["name"] as? String),
              item["call_id"] == nil,
              let id = item["id"] as? String, !id.isEmpty, id != snapshot.delegationID,
              let output = item["output"] as? String, output.utf8.count <= 256 * 1024,
              let envelope = output.wholeMatch(of: #/<codex_delegation>\s*<source_thread_id>([a-fA-F0-9-]{36})</source_thread_id>\s*<input>(.+)</input>\s*</codex_delegation>/#.dotMatchesNewlines()),
              UUID(uuidString: String(envelope.1)) != nil,
              !envelope.2.contains("</input>"), !envelope.2.contains("<codex_delegation>") else { return }
        let input = envelope.2.replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
        guard let prompt = userPromptText(from: input) else { return }
        snapshot.delegationID = id
        applyUserMessage(prompt, timestamp: timestamp, to: &snapshot)
    }

    private static func captureFinalAnswer(
        _ message: String, turnID: String?, to snapshot: inout CodexRolloutSnapshot
    ) {
        guard let turnID, !turnID.isEmpty, !snapshot.isInterrupted else { return }
        if !snapshot.isCompleted {
            snapshot.pendingAnswer = .init(turnID: turnID, text: message)
        } else if snapshot.resultTurnID == turnID, snapshot.finalExcerpt == nil {
            snapshot.finalExcerpt = message
        }
    }

    private static func applyUserMessage(
        _ message: String,
        timestamp: Date?,
        to snapshot: inout CodexRolloutSnapshot
    ) {
        snapshot.awaitingSideTurn = false
        snapshot.pendingAnswer = nil
        snapshot.resultTurnID = nil
        snapshot.finalExcerpt = nil
        snapshot.initialUserPrompt = snapshot.initialUserPrompt ?? message
        snapshot.lastUserPrompt = message
        snapshot.currentTool = nil
        snapshot.currentCommandPreview = nil
        snapshot.phase = .running
        snapshot.isCompleted = false
        snapshot.isInterrupted = false
        snapshot.summary = "Prompt: \(message)"

        if let timestamp {
            snapshot.updatedAt = timestamp
        }
    }

    private static func applyAssistantMessage(
        _ message: String,
        timestamp: Date?,
        to snapshot: inout CodexRolloutSnapshot
    ) {
        snapshot.lastAssistantMessage = message
        snapshot.summary = message

        if !snapshot.isCompleted, isTerminalFailureMessage(message) {
            snapshot.currentTool = nil
            snapshot.currentCommandPreview = nil
            snapshot.phase = .completed
            snapshot.isCompleted = true
            snapshot.isInterrupted = false
        } else if !snapshot.isCompleted {
            // After task_complete, the JSONL may still contain trailing
            // response_item entries (the final assistant message). These should
            // update content but NOT reset the completion state — only a new
            // user prompt (applyUserMessage) starts a fresh turn.
            snapshot.currentTool = nil
            snapshot.currentCommandPreview = nil
            snapshot.phase = .running
            snapshot.isInterrupted = false
        }

        if let timestamp {
            snapshot.updatedAt = timestamp
        }
    }

    /// Detects assistant messages that terminate the current turn without a
    /// trailing `turn_complete`, such as Codex quota-limit errors.
    static func isTerminalFailureMessage(_ message: String) -> Bool {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return false
        }

        if trimmed.contains("你已达到使用上限") || trimmed.contains("使用上限") {
            return true
        }

        let normalized = trimmed.lowercased()
        let englishPatterns = [
            "usage limit",
            "rate limit",
            "quota exceeded",
            "you've reached your",
            "you have reached your",
        ]
        return englishPatterns.contains { normalized.contains($0) }
    }

    private static func displayName(for toolName: String) -> String {
        switch toolName {
        case "exec_command":
            "command"
        case "apply_patch":
            "patch"
        case "write_stdin":
            "input"
        case "web_search":
            "web search"
        case "tool_search":
            "tool search"
        case "image_generation":
            "image generation"
        case "context_compaction":
            "context compaction"
        case "view_image":
            "image"
        case "update_plan":
            "plan"
        case "request_user_input":
            "question"
        default:
            readableToolName(toolName)
        }
    }

    private static func commandPreview(for toolName: String, payload: [String: Any]) -> String? {
        guard let object = decodedArguments(from: payload) else {
            return nil
        }

        switch toolName {
        case "exec_command":
            return clipped(object["cmd"] as? String)
        case "write_stdin":
            return clipped(object["chars"] as? String)
        case "view_image":
            return clipped(object["path"] as? String)
        default:
            return nil
        }
    }

    private static func decodedArguments(from payload: [String: Any]) -> [String: Any]? {
        if let object = payload["arguments"] as? [String: Any] {
            return object
        }

        guard let arguments = payload["arguments"] as? String,
              let data = arguments.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        return object
    }

    private static func localShellCommandPreview(from payload: [String: Any]) -> String? {
        if let action = payload["action"] as? [String: Any] {
            return commandPreview(fromCommandValue: action["command"])
        }

        return commandPreview(fromCommandValue: payload["command"])
    }

    private static func commandPreview(fromCommandValue value: Any?) -> String? {
        if let command = value as? String {
            return clipped(command)
        }

        if let command = value as? [String] {
            if command.count >= 3, command[1] == "-lc" {
                return clipped(command[2])
            }
            return clipped(command.joined(separator: " "))
        }

        if let command = value as? [Any] {
            let pieces = command.compactMap { $0 as? String }
            guard !pieces.isEmpty else {
                return nil
            }
            if pieces.count >= 3, pieces[1] == "-lc" {
                return clipped(pieces[2])
            }
            return clipped(pieces.joined(separator: " "))
        }

        return nil
    }

    private static func toolSearchPreview(from payload: [String: Any]) -> String? {
        clipped(payload["execution"] as? String)
            ?? jsonPreview(from: payload["arguments"])
    }

    private static func mcpToolName(from payload: [String: Any]) -> String? {
        guard let invocation = payload["invocation"] as? [String: Any] else {
            return nil
        }

        return clipped(invocation["tool"] as? String)
    }

    private static func mcpToolPreview(from payload: [String: Any]) -> String? {
        guard let invocation = payload["invocation"] as? [String: Any] else {
            return nil
        }

        return jsonPreview(from: invocation["arguments"])
    }

    private static func webSearchPreview(from payload: [String: Any]) -> String? {
        if let action = payload["action"] as? [String: Any],
           let detail = webSearchActionDetail(from: action) {
            return detail
        }

        return clipped(payload["query"] as? String)
    }

    private static func webSearchActionDetail(from action: [String: Any]) -> String? {
        switch action["type"] as? String {
        case "search":
            if let query = clipped(action["query"] as? String) {
                return query
            }

            guard let queries = action["queries"] as? [String],
                  let firstQuery = clipped(queries.first) else {
                return nil
            }

            return queries.count > 1 ? "\(firstQuery) ..." : firstQuery
        case "open_page", "openPage":
            return clipped(action["url"] as? String)
        case "find_in_page", "findInPage":
            let pattern = clipped(action["pattern"] as? String)
            let url = clipped(action["url"] as? String)

            switch (pattern, url) {
            case let (pattern?, url?):
                return "'\(pattern)' in \(url)"
            case let (pattern?, nil):
                return pattern
            case let (nil, url?):
                return url
            case (nil, nil):
                return nil
            }
        default:
            return nil
        }
    }

    private static func changesPreview(from payload: [String: Any]) -> String? {
        guard let changes = payload["changes"] as? [String: Any],
              !changes.isEmpty else {
            return nil
        }

        let visibleNames = changes.keys.sorted().prefix(3).map { path in
            let lastPathComponent = URL(fileURLWithPath: path).lastPathComponent
            return lastPathComponent.isEmpty ? path : lastPathComponent
        }
        let suffix = changes.count > visibleNames.count ? " ..." : ""
        return clipped("\(visibleNames.joined(separator: ", "))\(suffix)")
    }

    private static func jsonPreview(from value: Any?) -> String? {
        guard let value else {
            return nil
        }

        if let string = value as? String {
            return clipped(string)
        }

        if let number = value as? NSNumber {
            return clipped(number.stringValue)
        }

        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
              let string = String(data: data, encoding: .utf8) else {
            return nil
        }

        return clipped(string)
    }

    private static func readableToolName(_ toolName: String) -> String {
        let trimmed = toolName.trimmingCharacters(in: .whitespacesAndNewlines)
        let withoutPrivatePrefix = String(trimmed.drop(while: { $0 == "_" }))
        let readable = withoutPrivatePrefix.replacingOccurrences(of: "_", with: " ")
        return readable.isEmpty ? toolName : readable
    }

    private static func responseMessageText(
        from payload: [String: Any],
        textType: String,
        skipsInjectedBlocks: Bool
    ) -> String? {
        guard let content = payload["content"] as? [[String: Any]] else {
            return nil
        }

        let segments = content.compactMap { item -> String? in
            guard item["type"] as? String == textType,
                  let text = item["text"] as? String else {
                return nil
            }

            if skipsInjectedBlocks {
                return userVisiblePromptSegment(from: text)
            }

            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        guard !segments.isEmpty else {
            return nil
        }

        return clipped(segments.joined(separator: " "))
    }

    private static func userPromptText(from text: String?) -> String? {
        guard let text,
              let segment = userVisiblePromptSegment(from: text) else {
            return nil
        }

        return clipped(segment)
    }

    package static func userVisiblePromptSegment(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }

        let requestRange = ["## My request for Codex:", "## My request:"]
            .compactMap { trimmed.range(of: $0, options: .backwards) }
            .max { $0.lowerBound < $1.lowerBound }
        if let markerRange = requestRange {
            let request = trimmed[markerRange.upperBound...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return request.isEmpty ? nil : request
        }

        // Desktop context messages are transport metadata. If a context block
        // and a real prompt share one text item, retain the prompt after it.
        if trimmed.hasPrefix("<external_codex_apps_") || trimmed.hasPrefix("<in-app-browser-context"),
           let openingEnd = trimmed.firstIndex(of: ">") {
            let tag = trimmed[trimmed.index(after: trimmed.startIndex)..<openingEnd]
                .split(whereSeparator: { $0.isWhitespace }).first ?? ""
            if let end = trimmed.range(of: "</\(tag)>") {
                return userVisiblePromptSegment(from: String(trimmed[end.upperBound...]))
            }
        }

        let replyTag = "send_user_message_question_reply"
        if trimmed.hasPrefix("<\(replyTag)>"),
           let end = trimmed.range(of: "</\(replyTag)>") {
            let start = trimmed.index(trimmed.startIndex, offsetBy: replyTag.count + 2)
            let body = String(trimmed[start..<end.lowerBound])
            if let replies = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [[String: Any]] {
                let answers = replies.compactMap { $0["answer"] as? String }
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                return answers.isEmpty ? nil : answers.joined(separator: "; ")
            }
        }

        return isInjectedPromptBlock(trimmed) ? nil : trimmed
    }

    package static func isInjectedPromptBlock(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("<recommended_plugins>")
            || trimmed.hasPrefix("<external_codex_apps_")
            || trimmed.hasPrefix("<in-app-browser-context")
            || trimmed.hasPrefix("<send_user_message_question_reply>")
            || trimmed.hasPrefix("# AGENTS.md instructions")
            || trimmed.hasPrefix("# Files mentioned by the user:")
            || trimmed.hasPrefix("# Chrome tabs:")
            || trimmed.hasPrefix("## Referenced chats with Codex:")
            || trimmed.hasPrefix("<image name=")
            || trimmed == "</image>"
            || trimmed.hasPrefix("<environment_context>")
            || trimmed.hasPrefix("<permissions instructions>")
            || trimmed.hasPrefix("<collaboration_mode>")
            || trimmed.hasPrefix("<skills_instructions>")
    }

    private static func clipped(_ value: String?, limit: Int = 110) -> String? {
        guard let value else {
            return nil
        }

        let collapsed = value
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .split(separator: " ", omittingEmptySubsequences: true)
            .joined(separator: " ")

        guard !collapsed.isEmpty else {
            return nil
        }

        guard collapsed.count > limit else {
            return collapsed
        }

        let endIndex = collapsed.index(collapsed.startIndex, offsetBy: limit - 1)
        return "\(collapsed[..<endIndex])…"
    }

    private static func parseTimestamp(_ string: String?) -> Date? {
        codexRolloutParseTimestamp(string)
    }
}

public final class CodexRolloutWatcher: @unchecked Sendable {
    private struct Observation {
        var target: CodexRolloutWatchTarget
        var offset: UInt64 = 0
        var pendingBuffer = Data()
        var snapshot = CodexRolloutSnapshot()
        var shouldTrimLeadingPartialLine = false
    }

    public var eventHandler: (@Sendable (AgentEvent) -> Void)?

    private let pollInterval: TimeInterval
    private let initialReadLimit: UInt64
    private let initialPromptBootstrapLimit: UInt64
    private let discovery: CodexRolloutDiscovery?
    private let queue = DispatchQueue(label: "app.openisland.codex.rollout-watcher")
    private var timer: DispatchSourceTimer?
    private var observations: [String: Observation] = [:]

    public init(
        pollInterval: TimeInterval = 3.0,
        initialReadLimit: UInt64 = 128 * 1_024,
        initialPromptBootstrapLimit: UInt64 = 4 * 1_024 * 1_024,
        discovery: CodexRolloutDiscovery? = nil
    ) {
        self.pollInterval = pollInterval
        self.initialReadLimit = initialReadLimit
        self.initialPromptBootstrapLimit = initialPromptBootstrapLimit
        self.discovery = discovery
    }

    deinit {
        stop()
    }

    public func sync(targets: [CodexRolloutWatchTarget]) {
        queue.sync {
            syncLocked(targets: targets)
        }
    }

    public func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
            observations.removeAll()
        }
    }

    private func syncLocked(targets: [CodexRolloutWatchTarget]) {
        let targetMap = Dictionary(uniqueKeysWithValues: targets.map { ($0.sessionID, $0) })

        observations = observations.reduce(into: [:]) { partialResult, pair in
            guard let updatedTarget = targetMap[pair.key] else {
                return
            }

            if pair.value.target == updatedTarget {
                partialResult[pair.key] = pair.value
            } else {
                partialResult[pair.key] = makeObservation(for: updatedTarget)
            }
        }

        for target in targets where observations[target.sessionID] == nil {
            observations[target.sessionID] = makeObservation(for: target)
        }

        if observations.isEmpty {
            timer?.cancel()
            timer = nil
            return
        }

        if timer == nil {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + pollInterval, repeating: pollInterval)
            timer.setEventHandler { [weak self] in
                self?.pollLocked()
            }
            self.timer = timer
            timer.resume()
        }

        pollLocked()
    }

    private func pollLocked() {
        let sessionIDs = Array(observations.keys)

        for sessionID in sessionIDs {
            guard var observation = observations[sessionID] else {
                continue
            }

            let events = refresh(observation: &observation)
            observations[sessionID] = observation
            events.forEach { eventHandler?($0) }
        }
    }

    private func refresh(observation: inout Observation) -> [AgentEvent] {
        let fileURL = URL(fileURLWithPath: observation.target.transcriptPath)
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let fileHandle = try? FileHandle(forReadingFrom: fileURL) else {
            return []
        }

        defer {
            try? fileHandle.close()
        }

        let fileSize = (try? fileHandle.seekToEnd()) ?? 0
        if fileSize < observation.offset {
            observation.offset = 0
            observation.pendingBuffer.removeAll(keepingCapacity: false)
            observation.snapshot = CodexRolloutSnapshot()
        }

        do {
            try fileHandle.seek(toOffset: observation.offset)
            var data = try fileHandle.readToEnd() ?? Data()
            guard !data.isEmpty else { return [] }

            observation.offset += UInt64(data.count)
            if observation.shouldTrimLeadingPartialLine {
                trimLeadingPartialLine(from: &data)
                observation.shouldTrimLeadingPartialLine = false
            }

            let oldSnapshot = observation.snapshot
            var snapshot = oldSnapshot
            var receivedLine = false
            consumeRolloutLines(data, pending: &observation.pendingBuffer) { line in
                receivedLine = true
                CodexRolloutReducer.apply(bytes: line, to: &snapshot)
            }
            guard receivedLine else { return [] }
            observation.snapshot = snapshot

            return CodexRolloutReducer.events(
                from: oldSnapshot,
                to: observation.snapshot,
                sessionID: observation.target.sessionID,
                transcriptPath: observation.target.transcriptPath
            )
        } catch {
            return []
        }
    }

    private func makeObservation(for target: CodexRolloutWatchTarget) -> Observation {
        if let (offset, snapshot) = discovery?.subagentBaseline(for: target) {
            return Observation(target: target, offset: UInt64(offset), snapshot: snapshot)
        }
        let fileURL = URL(fileURLWithPath: target.transcriptPath)
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let fileHandle = try? FileHandle(forReadingFrom: fileURL) else {
            return Observation(target: target)
        }

        defer {
            try? fileHandle.close()
        }

        let fileSize = (try? fileHandle.seekToEnd()) ?? 0
        guard fileSize > initialReadLimit else {
            return Observation(target: target)
        }

        let bootstrapSnapshot = bootstrapPromptSnapshot(
            fileHandle: fileHandle,
            fileSize: fileSize
        )

        return Observation(
            target: target,
            offset: fileSize - initialReadLimit,
            pendingBuffer: Data(),
            snapshot: bootstrapSnapshot,
            shouldTrimLeadingPartialLine: true
        )
    }

    private func bootstrapPromptSnapshot(
        fileHandle: FileHandle,
        fileSize: UInt64
    ) -> CodexRolloutSnapshot {
        let readLimit = min(fileSize, initialPromptBootstrapLimit)
        guard readLimit > 0 else {
            return CodexRolloutSnapshot()
        }

        let initialPrompt = bootstrapInitialPrompt(
            fileHandle: fileHandle,
            readLimit: readLimit
        )
        let tail = bootstrapTail(
            fileHandle: fileHandle,
            fileSize: fileSize,
            readLimit: readLimit
        )
        return CodexRolloutSnapshot(
            initialUserPrompt: initialPrompt,
            lastUserPrompt: tail?.lastUserPrompt ?? initialPrompt,
            modelSettings: tail?.modelSettings
        )
    }

    private func bootstrapInitialPrompt(
        fileHandle: FileHandle,
        readLimit: UInt64
    ) -> String? {
        do {
            try fileHandle.seek(toOffset: 0)
            var buffer = Data()
            var snapshot = CodexRolloutSnapshot()
            var bytesRemaining = readLimit

            while bytesRemaining > 0, snapshot.initialUserPrompt == nil {
                let chunkSize = Int(min(bytesRemaining, 64 * 1_024))
                guard let data = try fileHandle.read(upToCount: chunkSize), !data.isEmpty else {
                    break
                }

                bytesRemaining -= UInt64(data.count)
                consumeRolloutLines(data, pending: &buffer) { line in
                    CodexRolloutReducer.apply(bytes: line, to: &snapshot)
                }
            }

            return snapshot.initialUserPrompt
        } catch {
            return nil
        }
    }

    private func bootstrapTail(
        fileHandle: FileHandle,
        fileSize: UInt64,
        readLimit: UInt64
    ) -> CodexRolloutSnapshot? {
        do {
            let startOffset = fileSize > readLimit ? fileSize - readLimit : 0
            try fileHandle.seek(toOffset: startOffset)
            var buffer = try fileHandle.readToEnd() ?? Data()
            guard !buffer.isEmpty else {
                return nil
            }

            if startOffset > 0 {
                trimLeadingPartialLine(from: &buffer)
            }

            var tailSnapshot = CodexRolloutSnapshot()
            var partial = Data()
            consumeRolloutLines(buffer, pending: &partial) { line in
                CodexRolloutReducer.apply(bytes: line, to: &tailSnapshot)
            }
            return tailSnapshot
        } catch {
            return nil
        }
    }

    private func trimLeadingPartialLine(from buffer: inout Data) {
        let newline = UInt8(ascii: "\n")

        guard let newlineIndex = buffer.firstIndex(of: newline) else {
            buffer.removeAll(keepingCapacity: false)
            return
        }

        buffer.removeSubrange(...newlineIndex)
    }
}

// Scan only new bytes. Decode after the newline so UTF-8 may span chunks.
private func consumeRolloutLines(_ chunk: Data, pending: inout Data, consume: (Data) -> Void) {
    chunk.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
        guard let base = bytes.baseAddress else { return }
        var start = 0
        while let newline = memchr(base + start, 10, bytes.count - start) {
            let end = base.distance(to: newline)
            let line: Data
            if pending.isEmpty {
                line = chunk[(chunk.startIndex + start)..<(chunk.startIndex + end)]
            } else {
                pending.append(contentsOf: bytes[start..<end])
                line = pending
                pending = Data()
            }
            start = end + 1
            if !line.isEmpty {
                autoreleasepool { consume(line) }
            }
        }
        pending.append(contentsOf: bytes[start...])
    }
}

private func isCodexDelegation(_ namespace: String?, _ name: String?) -> Bool {
    namespace == "codex_app" && (name == "send_message_to_thread" || name == "create_thread")
}

// Tool output and reasoning bodies can contain multi-megabyte images.
// Only the bounded, named cross-chat result needs a body in this fast path.
private struct RolloutHeader: Decodable {
    struct Payload: Decodable {
        let type: String
        let name: String?
        let namespace: String?
    }
    let type: String
    let timestamp: String?
    let payload: Payload
}

private func codexRolloutJSONObject(for data: Data) -> [String: Any]? {
    if data.count >= 65536,
       let header = try? JSONDecoder().decode(RolloutHeader.self, from: data),
       header.type == "response_item",
       ["reasoning", "function_call_output", "custom_tool_call_output", "tool_search_output"].contains(header.payload.type),
       !(data.count <= 256 * 1024 && header.payload.type == "function_call_output"
         && isCodexDelegation(header.payload.namespace, header.payload.name)) {
        var result: [String: Any] = ["type": header.type, "payload": ["type": header.payload.type]]
        result["timestamp"] = header.timestamp
        return result
    }
    if let object = try? JSONSerialization.jsonObject(with: data) {
        return object as? [String: Any]
    }
    // Preserve lossy UTF-8 recovery for a partially written last event.
    guard String(data: data, encoding: .utf8) == nil else { return nil }
    let repaired = String(decoding: data, as: UTF8.self)
    return (try? JSONSerialization.jsonObject(with: Data(repaired.utf8))) as? [String: Any]
}

private func codexRolloutParseTimestamp(_ string: String?) -> Date? {
    guard let string else {
        return nil
    }

    // Discovery and live tracking can run concurrently on different threads.
    let key = "OpenIsland.CodexRolloutTimestamp"
    let cache = Thread.current.threadDictionary
    if let formatter = cache[key] as? ISO8601DateFormatter {
        return formatter.date(from: string)
    }
    let formatter = ISO8601DateFormatter()
    cache[key] = formatter
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.date(from: string)
}
