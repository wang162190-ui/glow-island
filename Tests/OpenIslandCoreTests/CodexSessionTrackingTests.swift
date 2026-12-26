import Foundation
import Testing
@testable import OpenIslandCore

struct CodexSessionTrackingTests {
    @Test func unreadRolloutsRecoverOnlyRequestedDesktopTurnsWithoutCreatingLiveSessions() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID().uuidString, other = UUID().uuidString, link = UUID().uuidString
        let header = sessionMetaLine(sessionID: id, timestamp: "2026-04-02T04:03:44.000Z",
                                     cwd: root.path, originator: "Codex Desktop")
        let first = root.appendingPathComponent("rollout-\(id).jsonl")
        let rotated = root.appendingPathComponent("rollout-\(id)_\(UUID().uuidString).jsonl")
        let prompt = #"{"type":"response_item","payload":{"type":"function_call_output","id":"fco_1","namespace":"codex_app","name":"create_thread","output":"<codex_delegation><source_thread_id>aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa</source_thread_id><input>首轮问题</input></codex_delegation>"}}"#
        let early = #"{"type":"event_msg","payload":{"type":"task_complete","turn_id":"old","last_agent_message":"第一轮"}}"#
        let latest = #"{"type":"event_msg","payload":{"type":"task_complete","turn_id":"new","last_agent_message":"第二轮"}}"#
        let noise = #"{"type":"response_item","payload":{"type":"function_call_output","turn_id":"other","last_agent_message":"private"}}"#
        let padding = String(repeating: " ", count: 300_000)
        try [header, prompt, early, padding, ""].joined(separator: "\n").write(to: first, atomically: true, encoding: .utf8)
        try [header, noise, latest, ""].joined(separator: "\n").write(to: rotated, atomically: true, encoding: .utf8)
        try FileManager.default.copyItem(at: first, to: root.appendingPathComponent("rollout-\(other).jsonl"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("rollout-\(link).jsonl"), withDestinationURL: first)
        let discovery = CodexRolloutDiscovery(rootURL: root, maxFiles: 0)
        let sources = discovery.unreadSources(for: [id, other, link])
        #expect(sources.count == 1)
        let source = try #require(sources[id])
        #expect(source.title == "首轮问题")
        #expect(source.replies(for: ["new", "old"], expanded: false) == ["new": "第二轮"])
        #expect(source.replies(for: ["new", "old", "other"], expanded: true) == ["new": "第二轮", "old": "第一轮"])
        #expect(source.replies(for: ["other"], expanded: true).isEmpty)
        let replacement = header.replacingOccurrences(of: id, with: other) + "\n" + latest + "\n"
        try replacement.write(to: rotated, atomically: true, encoding: .utf8)
        #expect(source.replies(for: ["new"], expanded: true).isEmpty)
        #expect(discovery.discoverRecentSessions().isEmpty)
    }

    @Test func delegatedPromptIsVisibleOnceAndCompletionStaysCompleted() {
        let output = """
        <codex_delegation>
          <source_thread_id>aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa</source_thread_id>
          <input># Files mentioned by the user:
        document.txt
        ## My request:
        核对 A &amp; B
        的数据</input>
        </codex_delegation>
        """
        var item: [String: Any] = ["type": "function_call_output", "name": "send_message_to_thread",
            "namespace": "codex_app", "id": "fco_1", "output": output]
        let time = "2026-04-02T04:03:44.000Z"
        let direct = rolloutLine(timestamp: time, type: "response_item", payload: item)
        let created = direct.replacingOccurrences(of: "send_message_to_thread", with: "create_thread")
        item["padding"] = String(repeating: "x", count: 70_000)
        let large = rolloutLine(timestamp: time, type: "response_item", payload: item)
        item["padding"] = nil
        item["kind"] = "delegation"
        item["type"] = "FunctionCallOutput"
        let mirror = rolloutLine(timestamp: time, type: "event_msg", payload: ["type": "item_completed", "item": item])
        for lines in [[direct], [created], [mirror], [direct, mirror], [large]] {
            var state = CodexRolloutReducer.snapshot(for: lines)
            #expect(state.initialUserPrompt == "核对 A & B 的数据")
            #expect(state.lastUserPrompt == state.initialUserPrompt)
            #expect(state.metadata.finalExcerpt == nil)
            CodexRolloutReducer.apply(line: #"{"type":"event_msg","payload":{"type":"task_complete","turn_id":"t1","last_agent_message":"已核对"}}"#, to: &state)
            let completed = state
            CodexRolloutReducer.apply(line: mirror, to: &state)
            #expect(state.isCompleted)
            #expect(state.metadata.finalExcerpt == "已核对")
            #expect(CodexRolloutReducer.events(from: completed, to: state, sessionID: "side", transcriptPath: "test").isEmpty)
        }
    }

    @Test func ordinaryToolOutputsAndMalformedDelegationsCannotBecomeTitles() {
        let output = "<codex_delegation><source_thread_id>aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa</source_thread_id><input>private</input></codex_delegation>"
        let item: [String: Any] = ["type": "function_call_output", "name": "send_message_to_thread",
                                  "namespace": "codex_app", "id": "fco_1", "output": output]
        let changes: [[String: Any]] = [
            ["namespace": "other"], ["name": "exec_command"], ["call_id": "sender-call"],
            ["type": "custom_tool_call_output"], ["output": "log: " + output],
            ["output": output.replacingOccurrences(of: "private", with: "<environment_context>secret")],
            ["output": output.replacingOccurrences(of: "aaaaaaaa-", with: "")],
            ["output": String(output.dropLast())], ["output": output + output]
        ]
        for change in changes {
            let line = rolloutLine(timestamp: "2026-04-02T04:03:44.000Z", type: "response_item",
                                   payload: item.merging(change) { _, new in new })
            let snapshot = CodexRolloutReducer.snapshot(for: [line])
            #expect(snapshot.initialUserPrompt == nil)
            #expect(snapshot.lastUserPrompt == nil)
        }
    }

    @Test func delegatedPromptSurvivesPartialStopHookMetadata() {
        var state = SessionState()
        let metadata = CodexSessionMetadata(transcriptPath: "/side.jsonl", initialUserPrompt: "问题", lastUserPrompt: "追问")
        state.apply(.sessionStarted(SessionStarted(sessionID: "side", title: "Codex", tool: .codex,
            summary: "Running", timestamp: .now, codexMetadata: metadata)))
        state.apply(.sessionMetadataUpdated(.init(sessionID: "side",
            codexMetadata: .init(transcriptPath: "/side.jsonl", lastAssistantMessage: "回复"), timestamp: .now)))
        #expect(state.session(id: "side")?.initialUserPromptText == "问题")
        #expect(state.session(id: "side")?.latestUserPromptText == "追问")
        #expect(state.session(id: "side")?.codexMetadata?.lastAssistantMessage == "回复")
    }

    @Test func missingCompletionTextUsesOnlyAnExplicitFinalAnswerForThatTurn() {
        let start = #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"t1"}}"#
        let final = #"{"type":"response_item","payload":{"type":"message","role":"assistant","phase":"final_answer","content":[{"type":"output_text","text":"真实结论"}],"internal_chat_message_metadata_passthrough":{"turn_id":"t1"}}}"#
        let mirror = #"{"type":"event_msg","payload":{"type":"item_completed","turn_id":"t1","item":{"type":"AgentMessage","phase":"final_answer","content":[{"type":"Text","text":"真实结论"}]}}}"#
        let done = #"{"type":"event_msg","payload":{"type":"task_complete","turn_id":"t1","last_agent_message":"  "}}"#
        for answer in [final, mirror] {
            let before = CodexRolloutReducer.snapshot(for: [start, answer])
            #expect(before.metadata.finalExcerpt == nil)
            var after = before
            CodexRolloutReducer.apply(line: done, to: &after)
            #expect(after.metadata.finalExcerpt == "真实结论")
            let events = CodexRolloutReducer.events(from: before, to: after, sessionID: "test", transcriptPath: "test")
            guard case let .sessionCompleted(result) = events.last else { Issue.record("missing completion"); return }
            #expect(result.finalExcerpt == "真实结论")
            #expect(result.resultTurnID == "t1")
            #expect(CodexRolloutReducer.snapshot(for: [start, done, answer]).metadata.finalExcerpt == "真实结论")
            #expect(CodexRolloutReducer.snapshot(for: [start, answer, done.replacingOccurrences(of: "  ", with: "权威结果")]).metadata.finalExcerpt == "权威结果")
        }
        for lines in [[final, start, done], [final, done.replacingOccurrences(of: "t1", with: "t2")],
                      [final.replacingOccurrences(of: "final_answer", with: "commentary"), done],
                      [final, #"{"type":"event_msg","payload":{"type":"turn_aborted"}}"#]] {
            #expect(CodexRolloutReducer.snapshot(for: lines).metadata.finalExcerpt == nil)
        }
    }

    @Test func subagentSkipsForkedTurnsAndKeepsOnlyItsFinalReplyInMemory() throws {
        let inherited = [
            #"{"type":"session_meta","payload":{"id":"aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa","parent_thread_id":"bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb","subagent_history_start_ordinal":3}}"#,
            #"{"type":"session_meta","payload":{"id":"bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"}}"#,
            #"{"type":"turn_context","payload":{"model":"parent","effort":"high"}}"#,
            #"{"type":"event_msg","payload":{"type":"task_complete","last_agent_message":"parent reply"}}"#
        ]
        var snapshot = CodexRolloutReducer.snapshot(for: inherited)
        #expect(snapshot.modelSettings == nil)
        #expect(!snapshot.isCompleted)
        #expect(snapshot.metadata.finalExcerpt == nil)
        CodexRolloutReducer.apply(line: #"{"type":"turn_context","payload":{"model":"child","effort":"ultra"}}"#, to: &snapshot)
        CodexRolloutReducer.apply(line: #"{"type":"event_msg","payload":{"type":"agent_message","message":"intermediate"}}"#, to: &snapshot)
        #expect(snapshot.metadata.finalExcerpt == nil)
        let previous = snapshot
        CodexRolloutReducer.apply(line: #"{"type":"event_msg","payload":{"type":"task_complete","last_agent_message":"child reply"}}"#, to: &snapshot)
        #expect(snapshot.modelSettings?.name == "child")
        #expect(snapshot.modelSettings?.effort == "ultra")
        #expect(snapshot.metadata.finalExcerpt == "child reply")
        let events = CodexRolloutReducer.events(from: previous, to: snapshot, sessionID: "child", transcriptPath: "child.jsonl")
        guard case .sessionMetadataUpdated(let update) = events.first else { Issue.record("missing metadata"); return }
        #expect(update.codexMetadata.finalExcerpt == "child reply")
        var metadata = snapshot.metadata
        metadata.lastAssistantMessage = nil
        let data = try JSONEncoder().encode(metadata)
        #expect(!String(decoding: data, as: UTF8.self).contains("child reply"))
        CodexRolloutReducer.apply(line: #"{"type":"event_msg","payload":{"type":"task_started"}}"#, to: &snapshot)
        #expect(snapshot.metadata.finalExcerpt == nil)
        #expect(snapshot.modelSettings == nil)
        CodexRolloutReducer.apply(line: #"{"type":"turn_context","payload":{"model":"child","effort":"low"}}"#, to: &snapshot)
        CodexRolloutReducer.apply(line: #"{"type":"event_msg","payload":{"type":"turn_aborted"}}"#, to: &snapshot)
        #expect(snapshot.metadata.finalExcerpt == nil)
    }

    @Test func liveChildResumesAtOwnBoundaryWithoutReplayingParentCompletion() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("rollout-child.jsonl")
        let id = UUID().uuidString
        let header = rolloutLine(timestamp: "2026-04-02T04:03:44.000Z", type: "session_meta", payload: [
            "id": id, "cwd": root.path, "parent_thread_id": UUID().uuidString,
            "subagent_history_start_ordinal": 2, "originator": "Codex Desktop"
        ])
        let fork = [header,
            #"{"type":"turn_context","payload":{"model":"parent","effort":"high"}}"#,
            #"{"type":"event_msg","payload":{"type":"task_complete","last_agent_message":"parent result"}}"#
        ].joined(separator: "\n") + "\n"
        try Data(fork.utf8).write(to: file)
        let discovery = CodexRolloutDiscovery(rootURL: root)
        let child = try #require(discovery.discoverRecentSessions().first)
        #expect(child.codexMetadata?.modelSettings == nil)
        #expect(child.codexMetadata?.finalExcerpt == nil)
        let recorder = EventRecorder()
        let watcher = CodexRolloutWatcher(pollInterval: 0.02, initialReadLimit: 160, discovery: discovery)
        defer { watcher.stop() }
        watcher.eventHandler = { event in Task { await recorder.append(event) } }
        watcher.sync(targets: [CodexRolloutWatchTarget(sessionID: child.sessionID, transcriptPath: file.path)])
        try appendRolloutLine(#"{"type":"turn_context","payload":{"model":"child","reasoning_effort":"low"}}"#, to: file)
        try appendRolloutLine(#"{"type":"event_msg","payload":{"type":"task_complete","last_agent_message":"child result"}}"#, to: file)
        try await Task.sleep(for: .milliseconds(200))
        let events = await recorder.snapshot()
        #expect(events.compactMap { $0.trackedSessionCompletion?.finalExcerpt } == ["child result"])
        let result = events.compactMap(\.trackedMetadataUpdate).first { $0.codexMetadata.finalExcerpt != nil }
        #expect(result?.codexMetadata.modelSettings?.effort == "low")
    }

    @Test func modelSettingsFollowLatestTurnWithoutInheritingEffort() throws {
        let previous = CodexRolloutReducer.snapshot(for: [
            #"{"type":"turn_context","payload":{"model":"example-a","effort":"xhigh"}}"#
        ])
        var next = previous
        CodexRolloutReducer.apply(
            line: #"{"type":"turn_context","payload":{"model":"example-b"}}"#, to: &next
        )
        #expect(previous.metadata.modelSettings?.effort == "xhigh")
        #expect(next.metadata.modelSettings?.name == "example-b")
        #expect(next.metadata.modelSettings?.effort == nil)
        let archived = try JSONEncoder().encode(next.metadata)
        let restored = try JSONDecoder().decode(CodexSessionMetadata.self, from: archived)
        #expect(restored.modelSettings == next.metadata.modelSettings)
        let older = try JSONDecoder().decode(CodexSessionMetadata.self, from: Data("{}".utf8))
        #expect(older.modelSettings == nil)
    }

    @Test
    func largeToolBodiesPreservePhaseAndTimestamp() {
        for kind in ["reasoning", "function_call_output", "custom_tool_call_output", "tool_search_output"] {
            func event(_ body: String) -> String {
                rolloutLine(timestamp: "2026-04-02T04:03:46.500Z", type: "response_item",
                            payload: ["type": kind, "output": body])
            }
            let small = CodexRolloutReducer.snapshot(for: [event("ok")])
            let large = CodexRolloutReducer.snapshot(for: [event(String(repeating: "微光", count: 50_000))])
            #expect(small == large)
            #expect(large.updatedAt != nil)
        }
    }

    @Test
    func desktopContextDoesNotReplaceRealPromptsAndQuestionRepliesRemainReadable() {
        let context = #"<external_codex_apps_open_page>{"page_id":null}</external_codex_apps_open_page>"#
        let reply = #"<send_user_message_question_reply>[{"questionItemId":"private-id","question":"Which view?","answer":"Board view"}]</send_user_message_question_reply>"#
        let snapshot = CodexRolloutReducer.snapshot(for: [
            rolloutLine(timestamp: "2026-11-02T01:00:00Z", type: "response_item", payload: [
                "type": "message", "role": "user", "content": [["type": "input_text", "text": context], ["type": "input_text", "text": "Build a task board"]]
            ]),
            rolloutLine(timestamp: "2026-11-02T01:00:01Z", type: "event_msg", payload: ["type": "user_message", "message": context]),
            rolloutLine(timestamp: "2026-11-02T01:00:02Z", type: "event_msg", payload: ["type": "user_message", "message": reply]),
        ])
        #expect(snapshot.initialUserPrompt == "Build a task board")
        #expect(snapshot.lastUserPrompt == "Board view")
        #expect(CodexRolloutReducer.userVisiblePromptSegment(from: context + "\nPlease fix jumping") == "Please fix jumping")
        let browserContext = #"<in-app-browser-context source="ambient-ui-state">Current tab metadata</in-app-browser-context>"#
        #expect(CodexRolloutReducer.userVisiblePromptSegment(from: browserContext) == nil)
        #expect(CodexRolloutReducer.userVisiblePromptSegment(from: browserContext + "\nRead this page") == "Read this page")
        let attachmentPrompt = "# Files mentioned by the user:\nScreenshot.png\n## My request:\nFix this session title"
        #expect(CodexRolloutReducer.userVisiblePromptSegment(from: attachmentPrompt) == "Fix this session title")
        #expect(CodexRolloutReducer.userVisiblePromptSegment(from: "<send_user_message_question_reply>truncated") == nil)
        #expect(CodexRolloutReducer.userVisiblePromptSegment(from: "Explain <external_codex_apps_open_page> in this example") != nil)

        let cached = CodexTrackedSessionRecord(sessionID: "cached", title: "Codex · project", summary: "Thinking", phase: .running, updatedAt: .now, codexMetadata: .init(initialUserPrompt: context, lastUserPrompt: reply))
        #expect(cached.restorableSession.initialUserPromptText == nil)
        #expect(cached.restorableSession.latestUserPromptText == "Board view")
    }

    @Test
    func codexSessionStoreRoundTripsTrackedSessions() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-tracking-\(UUID().uuidString)", isDirectory: true)
        let fileURL = rootURL.appendingPathComponent("session-terminals.json")
        let store = CodexSessionStore(fileURL: fileURL)

        defer {
            try? FileManager.default.removeItem(at: rootURL)
        }

        let records = [
            CodexTrackedSessionRecord(
                sessionID: "codex-session-1",
                title: "Codex · open-island",
                origin: .live,
                attachmentState: .attached,
                summary: "Inspecting rollout watcher.",
                phase: .running,
                updatedAt: Date(timeIntervalSince1970: 1_000),
                jumpTarget: JumpTarget(
                    terminalApp: "Ghostty",
                    workspaceName: "open-island",
                    paneTitle: "codex ~/Personal/open-island"
                ),
                codexMetadata: CodexSessionMetadata(
                    transcriptPath: "/tmp/rollout.jsonl",
                    initialUserPrompt: "Start by checking the rollout watcher.",
                    lastUserPrompt: "Check the rollout watcher state.",
                    lastAssistantMessage: "Inspecting rollout watcher.",
                    currentTool: "exec_command",
                    currentCommandPreview: "git status -sb"
                )
            )
        ]

        try store.save(records)
        let reloaded = try store.load()

        #expect(reloaded == records)
        #expect(reloaded.first?.session.codexMetadata?.transcriptPath == "/tmp/rollout.jsonl")
        #expect(reloaded.first?.session.codexMetadata?.initialUserPrompt == "Start by checking the rollout watcher.")
        #expect(reloaded.first?.session.codexMetadata?.lastUserPrompt == "Check the rollout watcher state.")
        #expect(reloaded.first?.session.origin == .live)
        #expect(reloaded.first?.session.attachmentState == .attached)
    }

    @Test
    func codexTrackedSessionRecordRejectsDemoAndLegacyMockSessions() {
        let liveRecord = CodexTrackedSessionRecord(
            sessionID: "codex-live-1",
            title: "Codex · live",
            origin: .live,
            attachmentState: .attached,
            summary: "Working",
            phase: .running,
            updatedAt: .now
        )
        let demoRecord = CodexTrackedSessionRecord(
            sessionID: "codex-demo-1",
            title: "Codex · demo",
            origin: .demo,
            attachmentState: .attached,
            summary: "Working",
            phase: .running,
            updatedAt: .now
        )
        let legacyMockRecord = CodexTrackedSessionRecord(
            sessionID: "codex-backend-server",
            title: "backend server",
            summary: "REST endpoints built. Tests are green.",
            phase: .completed,
            updatedAt: .now
        )
        let debugScenarioRecord = CodexTrackedSessionRecord(
            sessionID: "session-approval",
            title: "Codex · open-island",
            origin: .live,
            attachmentState: .attached,
            summary: "Approval needed",
            phase: .waitingForApproval,
            updatedAt: .now
        )

        #expect(liveRecord.shouldRestoreToLiveState)
        #expect(!demoRecord.shouldRestoreToLiveState)
        #expect(!legacyMockRecord.shouldRestoreToLiveState)
        #expect(!debugScenarioRecord.shouldRestoreToLiveState)
    }

    @Test
    func codexRestorableSessionAlwaysStartsStale() {
        let record = CodexTrackedSessionRecord(
            sessionID: "codex-live-1",
            title: "Codex · open-island",
            origin: .live,
            attachmentState: .attached,
            summary: "Working",
            phase: .running,
            updatedAt: .now
        )

        #expect(record.session.attachmentState == .attached)
        #expect(record.restorableSession.attachmentState == .stale)
    }

    @Test
    func codexSessionStoreLoadsLegacyRecordsWithoutAttachmentState() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-legacy-tracking-\(UUID().uuidString)", isDirectory: true)
        let fileURL = rootURL.appendingPathComponent("session-terminals.json")
        let store = CodexSessionStore(fileURL: fileURL)

        defer {
            try? FileManager.default.removeItem(at: rootURL)
        }

        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let legacyJSON = """
        [
          {
            "codexMetadata" : {
              "currentTool" : "exec_command",
              "lastAssistantMessage" : "Inspecting rollout watcher.",
              "transcriptPath" : "/tmp/rollout.jsonl"
            },
            "origin" : "live",
            "phase" : "running",
            "sessionID" : "codex-session-legacy",
            "summary" : "Inspecting rollout watcher.",
            "title" : "Codex · open-island",
            "updatedAt" : "1970-01-01T00:16:40Z"
          }
        ]
        """
        try legacyJSON.write(to: fileURL, atomically: true, encoding: .utf8)

        let records = try store.load()

        #expect(records.count == 1)
        #expect(records.first?.attachmentState == .stale)
        #expect(records.first?.session.attachmentState == .stale)
    }

    @Test
    func codexRolloutReducerTracksPromptCommandAndCompletion() {
        let initialLines = [
            rolloutLine(
                timestamp: "2026-04-02T04:03:44.500Z",
                type: "event_msg",
                payload: [
                    "type": "user_message",
                    "message": "Check the rollout watcher status.",
                ]
            ),
            rolloutLine(
                timestamp: "2026-04-02T04:03:44.894Z",
                type: "response_item",
                payload: [
                    "type": "function_call",
                    "name": "exec_command",
                    "arguments": "{\"cmd\":\"git status -sb\"}",
                ]
            ),
        ]
        let initialSnapshot = CodexRolloutReducer.snapshot(for: initialLines)
        let initialEvents = CodexRolloutReducer.events(
            from: nil,
            to: initialSnapshot,
            sessionID: "codex-session-1",
            transcriptPath: "/tmp/rollout.jsonl"
        )

        #expect(initialSnapshot.initialUserPrompt == "Check the rollout watcher status.")
        #expect(initialSnapshot.lastUserPrompt == "Check the rollout watcher status.")
        #expect(initialSnapshot.currentTool == "exec_command")
        #expect(initialSnapshot.currentCommandPreview == "git status -sb")
        #expect(initialEvents.contains(where: { $0.trackedMetadataUpdate?.codexMetadata.initialUserPrompt == "Check the rollout watcher status." }))
        #expect(initialEvents.contains(where: { $0.trackedMetadataUpdate?.codexMetadata.lastUserPrompt == "Check the rollout watcher status." }))
        #expect(initialEvents.contains(where: { $0.trackedMetadataUpdate?.codexMetadata.currentCommandPreview == "git status -sb" }))
        #expect(initialEvents.contains(where: { $0.trackedActivityUpdate?.summary == "Running command." }))

        let finalSnapshot = CodexRolloutReducer.snapshot(
            for: initialLines + [
                rolloutLine(
                    timestamp: "2026-04-02T04:03:45.000Z",
                    type: "event_msg",
                    payload: [
                        "type": "agent_message",
                        "message": "Inspecting README and current hooks config.",
                    ]
                ),
                rolloutLine(
                    timestamp: "2026-04-02T04:03:46.000Z",
                    type: "event_msg",
                    payload: [
                        "type": "task_complete",
                        "last_agent_message": "Rollout watcher is wired and verified.",
                    ]
                ),
            ]
        )
        let finalEvents = CodexRolloutReducer.events(
            from: initialSnapshot,
            to: finalSnapshot,
            sessionID: "codex-session-1",
            transcriptPath: "/tmp/rollout.jsonl"
        )

        #expect(finalSnapshot.phase == .completed)
        #expect(finalSnapshot.currentTool == nil)
        #expect(finalSnapshot.currentCommandPreview == nil)
        #expect(finalEvents.contains(where: { $0.trackedSessionCompletion?.summary == "Rollout watcher is wired and verified." }))
        #expect(finalEvents.contains(where: { $0.trackedSessionCompletion?.isInterrupt != true }))
        #expect(finalEvents.contains(where: { $0.trackedMetadataUpdate?.codexMetadata.currentTool == nil }))
        #expect(finalEvents.contains(where: { $0.trackedMetadataUpdate?.codexMetadata.currentCommandPreview == nil }))
    }

    @Test
    func codexRolloutReducerAlignsCodexResponseItemStatuses() {
        var snapshot = CodexRolloutSnapshot()

        CodexRolloutReducer.apply(
            line: rolloutLine(
                timestamp: "2026-04-02T04:03:44.500Z",
                type: "event_msg",
                payload: [
                    "type": "user_message",
                    "message": "Check the Codex statuses.",
                ]
            ),
            to: &snapshot
        )
        CodexRolloutReducer.apply(
            line: rolloutLine(
                timestamp: "2026-04-02T04:03:45.000Z",
                type: "response_item",
                payload: [
                    "type": "reasoning",
                    "summary": [],
                ]
            ),
            to: &snapshot
        )

        #expect(snapshot.currentTool == nil)
        #expect(snapshot.currentCommandPreview == nil)
        #expect(snapshot.summary == "Thinking.")

        CodexRolloutReducer.apply(
            line: rolloutLine(
                timestamp: "2026-04-02T04:03:46.000Z",
                type: "response_item",
                payload: [
                    "type": "web_search_call",
                    "status": "completed",
                    "action": [
                        "type": "search",
                        "query": "Codex rollout ResponseItem",
                    ],
                ]
            ),
            to: &snapshot
        )

        #expect(snapshot.currentTool == "web_search")
        #expect(snapshot.currentCommandPreview == "Codex rollout ResponseItem")
        #expect(snapshot.summary == "Running web search.")

        CodexRolloutReducer.apply(
            line: rolloutLine(
                timestamp: "2026-04-02T04:03:47.000Z",
                type: "response_item",
                payload: [
                    "type": "function_call_output",
                    "call_id": "call-1",
                    "output": "done",
                ]
            ),
            to: &snapshot
        )

        #expect(snapshot.currentTool == nil)
        #expect(snapshot.currentCommandPreview == nil)
        #expect(snapshot.summary == "Thinking.")

        CodexRolloutReducer.apply(
            line: rolloutLine(
                timestamp: "2026-04-02T04:03:48.000Z",
                type: "response_item",
                payload: [
                    "type": "image_generation_call",
                    "id": "ig-1",
                    "status": "completed",
                    "revised_prompt": "A status diagram",
                    "result": "base64",
                ]
            ),
            to: &snapshot
        )

        #expect(snapshot.currentTool == "image_generation")
        #expect(snapshot.currentCommandPreview == "A status diagram")
        #expect(snapshot.summary == "Running image generation.")

        CodexRolloutReducer.apply(
            line: rolloutLine(
                timestamp: "2026-04-02T04:03:49.000Z",
                type: "response_item",
                payload: [
                    "type": "local_shell_call",
                    "status": "in_progress",
                    "action": [
                        "type": "exec",
                        "command": ["zsh", "-lc", "swift test --filter CodexSessionTrackingTests"],
                    ],
                ]
            ),
            to: &snapshot
        )

        #expect(snapshot.currentTool == "exec_command")
        #expect(snapshot.currentCommandPreview == "swift test --filter CodexSessionTrackingTests")
        #expect(snapshot.summary == "Running command.")

        CodexRolloutReducer.apply(
            line: rolloutLine(
                timestamp: "2026-04-02T04:03:50.000Z",
                type: "response_item",
                payload: [
                    "type": "tool_search_call",
                    "execution": "search docs",
                    "arguments": [
                        "query": "Codex EventMsg",
                    ],
                ]
            ),
            to: &snapshot
        )

        #expect(snapshot.currentTool == "tool_search")
        #expect(snapshot.currentCommandPreview == "search docs")
        #expect(snapshot.summary == "Running tool search.")
    }

    @Test
    func codexRolloutReducerAlignsCodexEventMessageStatuses() {
        var snapshot = CodexRolloutSnapshot()

        CodexRolloutReducer.apply(
            line: rolloutLine(
                timestamp: "2026-04-02T04:03:44.500Z",
                type: "event_msg",
                payload: [
                    "type": "exec_command_begin",
                    "command": ["zsh", "-lc", "git status -sb"],
                ]
            ),
            to: &snapshot
        )

        #expect(snapshot.currentTool == "exec_command")
        #expect(snapshot.currentCommandPreview == "git status -sb")
        #expect(snapshot.summary == "Running command.")

        CodexRolloutReducer.apply(
            line: rolloutLine(
                timestamp: "2026-04-02T04:03:45.000Z",
                type: "event_msg",
                payload: [
                    "type": "exec_command_end",
                    "command": ["zsh", "-lc", "git status -sb"],
                    "stdout": "",
                    "stderr": "",
                    "exit_code": 0,
                    "status": "completed",
                ]
            ),
            to: &snapshot
        )

        #expect(snapshot.currentTool == nil)
        #expect(snapshot.currentCommandPreview == nil)
        #expect(snapshot.summary == "Thinking.")

        CodexRolloutReducer.apply(
            line: rolloutLine(
                timestamp: "2026-04-02T04:03:46.000Z",
                type: "event_msg",
                payload: [
                    "type": "terminal_interaction",
                    "stdin": "y\n",
                ]
            ),
            to: &snapshot
        )

        #expect(snapshot.currentTool == "write_stdin")
        #expect(snapshot.currentCommandPreview == "y")
        #expect(snapshot.summary == "Running input.")

        CodexRolloutReducer.apply(
            line: rolloutLine(
                timestamp: "2026-04-02T04:03:47.000Z",
                type: "event_msg",
                payload: [
                    "type": "patch_apply_begin",
                    "changes": [
                        "Sources/OpenIslandCore/CodexSessionTracking.swift": [:],
                    ],
                ]
            ),
            to: &snapshot
        )

        #expect(snapshot.currentTool == "apply_patch")
        #expect(snapshot.currentCommandPreview == "CodexSessionTracking.swift")
        #expect(snapshot.summary == "Running patch.")

        CodexRolloutReducer.apply(
            line: rolloutLine(
                timestamp: "2026-04-02T04:03:48.000Z",
                type: "event_msg",
                payload: [
                    "type": "patch_apply_end",
                    "success": true,
                    "changes": [
                        "Sources/OpenIslandCore/CodexSessionTracking.swift": [:],
                    ],
                    "status": "completed",
                ]
            ),
            to: &snapshot
        )

        #expect(snapshot.currentTool == nil)
        #expect(snapshot.summary == "Thinking.")

        CodexRolloutReducer.apply(
            line: rolloutLine(
                timestamp: "2026-04-02T04:03:49.000Z",
                type: "event_msg",
                payload: [
                    "type": "web_search_end",
                    "query": "Codex statuses",
                    "action": [
                        "type": "find_in_page",
                        "pattern": "ResponseItem",
                        "url": "https://github.com/openai/codex",
                    ],
                ]
            ),
            to: &snapshot
        )

        #expect(snapshot.currentTool == "web_search")
        #expect(snapshot.currentCommandPreview == "'ResponseItem' in https://github.com/openai/codex")
        #expect(snapshot.summary == "Running web search.")
    }

    @Test
    func codexRolloutReducerKeepsCompletionAfterTrailingToolEvents() {
        let snapshot = CodexRolloutReducer.snapshot(for: [
            rolloutLine(
                timestamp: "2026-04-02T04:03:44.500Z",
                type: "event_msg",
                payload: [
                    "type": "user_message",
                    "message": "Finish this turn.",
                ]
            ),
            rolloutLine(
                timestamp: "2026-04-02T04:03:45.000Z",
                type: "event_msg",
                payload: [
                    "type": "task_complete",
                    "last_agent_message": "Final answer stays visible.",
                ]
            ),
            rolloutLine(
                timestamp: "2026-04-02T04:03:46.000Z",
                type: "event_msg",
                payload: [
                    "type": "exec_command_end",
                    "command": ["zsh", "-lc", "git status -sb"],
                    "stdout": "",
                    "stderr": "",
                    "exit_code": 0,
                    "status": "completed",
                ]
            ),
            rolloutLine(
                timestamp: "2026-04-02T04:03:47.000Z",
                type: "response_item",
                payload: [
                    "type": "function_call_output",
                    "call_id": "call-1",
                    "output": "done",
                ]
            ),
            rolloutLine(
                timestamp: "2026-04-02T04:03:48.000Z",
                type: "event_msg",
                payload: [
                    "type": "patch_apply_end",
                    "success": true,
                    "changes": [:],
                    "status": "completed",
                ]
            ),
        ])

        #expect(snapshot.phase == .completed)
        #expect(snapshot.isCompleted)
        #expect(!snapshot.isInterrupted)
        #expect(snapshot.currentTool == nil)
        #expect(snapshot.currentCommandPreview == nil)
        #expect(snapshot.summary == "Final answer stays visible.")
        #expect(snapshot.updatedAt == Date(timeIntervalSince1970: 1_775_102_628))
    }

    @Test
    func codexRolloutReducerMarksTurnAbortedAsInterruptedCompletion() {
        let initialSnapshot = CodexRolloutReducer.snapshot(for: [
            rolloutLine(
                timestamp: "2026-04-02T04:03:44.500Z",
                type: "event_msg",
                payload: [
                    "type": "user_message",
                    "message": "Inspect the completion notification behavior.",
                ]
            ),
        ])
        let interruptedSnapshot = CodexRolloutReducer.snapshot(for: [
            rolloutLine(
                timestamp: "2026-04-02T04:03:44.500Z",
                type: "event_msg",
                payload: [
                    "type": "user_message",
                    "message": "Inspect the completion notification behavior.",
                ]
            ),
            rolloutLine(
                timestamp: "2026-04-02T04:03:45.000Z",
                type: "event_msg",
                payload: [
                    "type": "turn_aborted",
                    "reason": "interrupted",
                ]
            ),
        ])
        let events = CodexRolloutReducer.events(
            from: initialSnapshot,
            to: interruptedSnapshot,
            sessionID: "codex-session-1",
            transcriptPath: "/tmp/rollout.jsonl"
        )

        #expect(interruptedSnapshot.phase == .completed)
        #expect(interruptedSnapshot.isInterrupted)
        #expect(events.contains(where: {
            $0.trackedSessionCompletion?.summary == "Codex turn was interrupted."
                && $0.trackedSessionCompletion?.isInterrupt == true
        }))
    }

    @Test
    func codexRolloutReducerMarksUsageLimitMessageAsCompleted() {
        let initialSnapshot = CodexRolloutReducer.snapshot(for: [
            rolloutLine(
                timestamp: "2026-04-02T04:03:44.500Z",
                type: "event_msg",
                payload: [
                    "type": "agent_reasoning",
                ]
            ),
        ])
        let quotaSnapshot = CodexRolloutReducer.snapshot(for: [
            rolloutLine(
                timestamp: "2026-04-02T04:03:44.500Z",
                type: "event_msg",
                payload: [
                    "type": "agent_reasoning",
                ]
            ),
            rolloutLine(
                timestamp: "2026-04-02T04:03:45.000Z",
                type: "event_msg",
                payload: [
                    "type": "agent_message",
                    "message": "你已达到使用上限。升级套餐或充值额度以继续，或在 15:25 后重试。",
                ]
            ),
        ])
        let events = CodexRolloutReducer.events(
            from: initialSnapshot,
            to: quotaSnapshot,
            sessionID: "codex-session-quota",
            transcriptPath: "/tmp/rollout.jsonl"
        )

        #expect(quotaSnapshot.phase == .completed)
        #expect(quotaSnapshot.isCompleted)
        #expect(!quotaSnapshot.isInterrupted)
        #expect(events.contains(where: {
            $0.trackedSessionCompletion?.summary.contains("你已达到使用上限") == true
        }))
    }

    @Test
    func codexRolloutReducerDetectsEnglishUsageLimitMessages() {
        #expect(CodexRolloutReducer.isTerminalFailureMessage(
            "You've reached your usage limit. Try again later."
        ))
        #expect(!CodexRolloutReducer.isTerminalFailureMessage(
            "I'll inspect the Grafana panel next."
        ))
    }

    @Test
    func codexArchivedSessionIndexParsesRolloutFilenames() {
        let sessionID = CodexArchivedSessionIndex.sessionID(
            fromArchivedRolloutFilename: "rollout-2026-06-23T14-37-26-019ef332-b281-7292-874f-4cf8787fb4b8.jsonl"
        )
        #expect(sessionID == "019ef332-b281-7292-874f-4cf8787fb4b8")

        let futureSessionID = CodexArchivedSessionIndex.sessionID(
            fromArchivedRolloutFilename: "rollout-2026-08-15T12-00-00-01af0000-b281-7292-874f-4cf8787fb4b8.jsonl"
        )
        #expect(futureSessionID == "01af0000-b281-7292-874f-4cf8787fb4b8")
    }

    @Test
    func codexAppSessionReconcilerIgnoresRunningSessionsWithoutTranscriptPath() {
        let events = CodexAppSessionReconciler.stalledRunningEvents(for: [
            AgentSession(
                id: "codex-session-bootstrapping",
                title: "Codex · demo",
                tool: .codex,
                origin: .live,
                attachmentState: .attached,
                phase: .running,
                summary: "Thinking",
                updatedAt: .now,
                jumpTarget: JumpTarget(
                    terminalApp: "Codex.app",
                    workspaceName: "demo",
                    paneTitle: "Codex",
                    workingDirectory: "/tmp/demo",
                    codexThreadID: "codex-session-bootstrapping"
                )
            ),
        ])

        #expect(events.isEmpty)
    }

    @Test
    func codexAppSessionReconcilerEndsArchivedSessions() {
        let events = CodexAppSessionReconciler.reconciliationEvents(
            for: [
                AgentSession(
                    id: "019ef332-b281-7292-874f-4cf8787fb4b8",
                    title: "Codex · hacking-activity",
                    tool: .codex,
                    origin: .live,
                    attachmentState: .attached,
                    phase: .completed,
                    summary: "Turn stalled.",
                    updatedAt: .now,
                    jumpTarget: JumpTarget(
                        terminalApp: "Codex.app",
                        workspaceName: "hacking-activity",
                        paneTitle: "Codex",
                        workingDirectory: "/Users/admin/GoCode/hacking-activity",
                        codexThreadID: "019ef332-b281-7292-874f-4cf8787fb4b8"
                    )
                ),
            ],
            archivedSessionIDs: ["019ef332-b281-7292-874f-4cf8787fb4b8"]
        )

        #expect(events.count == 1)
        #expect(events.first?.trackedSessionCompletion?.isSessionEnd == true)
        #expect(events.first?.trackedSessionCompletion?.summary == "Codex thread archived.")
    }

    @Test
    func codexRolloutReducerMarksPrimaryRateLimitWhileAwaitingAgentResponse() {
        let initialSnapshot = CodexRolloutReducer.snapshot(for: [
            rolloutLine(
                timestamp: "2026-04-02T04:03:44.500Z",
                type: "event_msg",
                payload: [
                    "type": "user_message",
                    "message": "Inspect the Grafana panel.",
                ]
            ),
        ])
        let limitedSnapshot = CodexRolloutReducer.snapshot(for: [
            rolloutLine(
                timestamp: "2026-04-02T04:03:44.500Z",
                type: "event_msg",
                payload: [
                    "type": "user_message",
                    "message": "Inspect the Grafana panel.",
                ]
            ),
            rolloutLine(
                timestamp: "2026-04-02T04:03:45.000Z",
                type: "event_msg",
                payload: [
                    "type": "token_count",
                    "info": [
                        "rate_limits": [
                            "primary": [
                                "used_percent": 100.0,
                                "window_minutes": 300,
                            ],
                        ],
                    ],
                ]
            ),
        ])

        #expect(limitedSnapshot.phase == .completed)
        #expect(limitedSnapshot.summary == "Rate limit reached.")
        #expect(CodexAppSessionReconciler.stalledRunningEvents(for: [
            AgentSession(
                id: "codex-session-stalled",
                title: "Codex · demo",
                tool: .codex,
                origin: .live,
                attachmentState: .attached,
                phase: .running,
                summary: "Prompt: blocked turn",
                updatedAt: .now,
                jumpTarget: JumpTarget(
                    terminalApp: "Codex.app",
                    workspaceName: "demo",
                    paneTitle: "Codex",
                    workingDirectory: "/tmp/demo",
                    codexThreadID: "codex-session-stalled"
                ),
                codexMetadata: CodexSessionMetadata(
                    transcriptPath: "/tmp/missing-rollout.jsonl"
                )
            ),
        ], fileManager: MissingTranscriptFileManager()).count == 1)
    }

    @Test
    func codexRolloutReducerPreservesInitialPromptAcrossLaterPrompts() {
        let snapshot = CodexRolloutReducer.snapshot(for: [
            rolloutLine(
                timestamp: "2026-04-02T04:03:44.500Z",
                type: "event_msg",
                payload: [
                    "type": "user_message",
                    "message": "Start with the island hover behavior.",
                ]
            ),
            rolloutLine(
                timestamp: "2026-04-02T04:05:10.000Z",
                type: "event_msg",
                payload: [
                    "type": "user_message",
                    "message": "Now make the overlay height fit the content.",
                ]
            ),
        ])

        #expect(snapshot.initialUserPrompt == "Start with the island hover behavior.")
        #expect(snapshot.lastUserPrompt == "Now make the overlay height fit the content.")
    }

    @Test
    func codexRolloutReducerTracksMessageResponsePromptsWithoutInjectedBlocks() {
        let snapshot = CodexRolloutReducer.snapshot(for: [
            rolloutLine(
                timestamp: "2026-04-02T14:37:27.780Z",
                type: "response_item",
                payload: [
                    "type": "message",
                    "role": "user",
                    "content": [
                        [
                            "type": "input_text",
                            "text": "<recommended_plugins>\nHere is a list of plugins that are available but not installed.\n</recommended_plugins>",
                        ],
                        [
                            "type": "input_text",
                            "text": "# AGENTS.md instructions\n\n<INSTRUCTIONS>\nRepository guide\n</INSTRUCTIONS>",
                        ],
                        [
                            "type": "input_text",
                            "text": "<environment_context>\n  <cwd>/tmp/repo</cwd>\n</environment_context>",
                        ],
                    ],
                ]
            ),
            rolloutLine(
                timestamp: "2026-04-02T14:37:28.346Z",
                type: "response_item",
                payload: [
                    "type": "message",
                    "role": "user",
                    "content": [
                        [
                            "type": "input_text",
                            "text": "# Chrome tabs:\n- Current URL: https://arxiv.org/html/2603.28052v1\n\n## My request for Codex:\n读一下这篇论文 https://arxiv.org/html/2603.28052v1，然后对比一下 autoresearch 的实现。",
                        ],
                        [
                            "type": "input_text",
                            "text": "<image name=[Image #1] path=\"/tmp/paper.png\">",
                        ],
                        [
                            "type": "input_text",
                            "text": "</image>",
                        ],
                    ],
                ]
            ),
            rolloutLine(
                timestamp: "2026-04-02T14:37:28.500Z",
                type: "event_msg",
                payload: [
                    "type": "user_message",
                    "message": "# Files mentioned by the user:\n\n## paper.png: /tmp/paper.png\n\n## My request for Codex:\n读一下这篇论文 https://arxiv.org/html/2603.28052v1，然后对比一下 autoresearch 的实现。",
                ]
            ),
            rolloutLine(
                timestamp: "2026-04-02T14:37:34.441Z",
                type: "response_item",
                payload: [
                    "type": "message",
                    "role": "assistant",
                    "content": [
                        [
                            "type": "output_text",
                            "text": "我先读论文内容并在仓库里定位 autoresearch 相关实现，再把两边的机制做一版对照。",
                        ],
                    ],
                ]
            ),
        ])

        #expect(snapshot.initialUserPrompt == "读一下这篇论文 https://arxiv.org/html/2603.28052v1，然后对比一下 autoresearch 的实现。")
        #expect(snapshot.lastUserPrompt == "读一下这篇论文 https://arxiv.org/html/2603.28052v1，然后对比一下 autoresearch 的实现。")
        #expect(snapshot.lastAssistantMessage == "我先读论文内容并在仓库里定位 autoresearch 相关实现，再把两边的机制做一版对照。")
        #expect(snapshot.summary == "我先读论文内容并在仓库里定位 autoresearch 相关实现，再把两边的机制做一版对照。")
    }

    @Test
    func codexRolloutWatcherTracksAppendedLines() async throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-rollout-\(UUID().uuidString)", isDirectory: true)
        let rolloutURL = rootURL.appendingPathComponent("rollout.jsonl")
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        try Data().write(to: rolloutURL)

        defer {
            try? FileManager.default.removeItem(at: rootURL)
        }

        let recorder = EventRecorder()
        let watcher = CodexRolloutWatcher(pollInterval: 0.05)
        watcher.eventHandler = { event in
            Task {
                await recorder.append(event)
            }
        }
        watcher.sync(targets: [
            CodexRolloutWatchTarget(
                sessionID: "codex-session-1",
                transcriptPath: rolloutURL.path
            )
        ])

        try appendRolloutLine(
            rolloutLine(
                timestamp: "2026-04-02T04:03:44.894Z",
                type: "event_msg",
                payload: [
                    "type": "user_message",
                    "message": "Inspect the README.",
                ]
            ),
            to: rolloutURL
        )
        try appendRolloutLine(
            rolloutLine(
                timestamp: "2026-04-02T04:03:45.000Z",
                type: "event_msg",
                payload: [
                    "type": "task_started",
                ]
            ),
            to: rolloutURL
        )
        try appendRolloutLine(
            rolloutLine(
                timestamp: "2026-04-02T04:03:45.200Z",
                type: "response_item",
                payload: [
                    "type": "function_call",
                    "name": "exec_command",
                    "arguments": "{\"cmd\":\"git status -sb\"}",
                ]
            ),
            to: rolloutURL
        )

        try await Task.sleep(for: .milliseconds(200))

        try appendRolloutLine(
            rolloutLine(
                timestamp: "2026-04-02T04:03:46.000Z",
                type: "event_msg",
                payload: [
                    "type": "task_complete",
                    "last_agent_message": "Finished the rollout tracking slice.",
                ]
            ),
            to: rolloutURL
        )

        try await Task.sleep(for: .milliseconds(200))
        watcher.stop()

        let events = await recorder.snapshot()
        #expect(events.contains(where: { $0.trackedMetadataUpdate?.codexMetadata.lastUserPrompt == "Inspect the README." }))
        #expect(events.contains(where: { $0.trackedMetadataUpdate?.codexMetadata.currentTool == "exec_command" }))
        #expect(events.contains(where: { $0.trackedMetadataUpdate?.codexMetadata.currentCommandPreview == "git status -sb" }))
        #expect(events.contains(where: { $0.trackedSessionCompletion?.summary == "Finished the rollout tracking slice." }))
    }

    @Test
    func codexRolloutWatcherBootstrapsPromptMetadataFromHeadWhenTailMissesIt() async throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-rollout-head-bootstrap-\(UUID().uuidString)", isDirectory: true)
        let rolloutURL = rootURL.appendingPathComponent("rollout.jsonl")
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)

        defer {
            try? FileManager.default.removeItem(at: rootURL)
        }

        let fillerBeforeLatePrompt = (0..<8).map { index in
            rolloutLine(
                timestamp: String(format: "2026-04-02T14:37:%02d.000Z", 29 + index),
                type: "event_msg",
                payload: [
                    "type": "agent_message",
                    "message": "Filler analysis \(index): \(String(repeating: "segment-", count: 16))",
                ]
            )
        }
        let fillerAfterLatePrompt = (0..<8).map { index in
            rolloutLine(
                timestamp: String(format: "2026-04-02T14:38:%02d.000Z", 10 + index),
                type: "event_msg",
                payload: [
                    "type": "agent_message",
                    "message": "Post-user filler \(index): \(String(repeating: "segment-", count: 16))",
                ]
            )
        }

        let lines = [
            rolloutLine(
                timestamp: "2026-04-02T14:37:27.780Z",
                type: "response_item",
                payload: [
                    "type": "message",
                    "role": "user",
                    "content": [
                        [
                            "type": "input_text",
                            "text": "# AGENTS.md instructions for /tmp/repo\n\n<INSTRUCTIONS>\nRepository guide\n</INSTRUCTIONS>",
                        ],
                        [
                            "type": "input_text",
                            "text": "<environment_context>\n  <cwd>/tmp/repo</cwd>\n</environment_context>",
                        ],
                    ],
                ]
            ),
            rolloutLine(
                timestamp: "2026-04-02T14:37:28.346Z",
                type: "response_item",
                payload: [
                    "type": "message",
                    "role": "user",
                    "content": [
                        [
                            "type": "input_text",
                            "text": "读一下这篇论文 https://arxiv.org/html/2603.28052v1，然后对比一下 autoresearch 的实现。",
                        ],
                    ],
                ]
            ),
        ] + fillerBeforeLatePrompt + [
            rolloutLine(
                timestamp: "2026-04-02T14:38:05.000Z",
                type: "response_item",
                payload: [
                    "type": "message",
                    "role": "user",
                    "content": [
                        [
                            "type": "input_text",
                            "text": "时间你看图对比吧 我说的不对",
                        ],
                    ],
                ]
            ),
        ] + fillerAfterLatePrompt + [
            rolloutLine(
                timestamp: "2026-04-02T14:38:30.000Z",
                type: "response_item",
                payload: [
                    "type": "message",
                    "role": "assistant",
                    "content": [
                        [
                            "type": "output_text",
                            "text": "我先读论文内容并在仓库里定位 autoresearch 相关实现，再把两边的机制做一版对照。",
                        ],
                    ],
                ]
            ),
        ]

        try lines.joined(separator: "\n").appending("\n").write(to: rolloutURL, atomically: true, encoding: .utf8)

        let recorder = EventRecorder()
        let watcher = CodexRolloutWatcher(
            pollInterval: 0.05,
            initialReadLimit: 512,
            initialPromptBootstrapLimit: 4_096
        )
        watcher.eventHandler = { event in
            Task {
                await recorder.append(event)
            }
        }
        watcher.sync(targets: [
            CodexRolloutWatchTarget(
                sessionID: "codex-session-head-bootstrap",
                transcriptPath: rolloutURL.path
            )
        ])

        try await Task.sleep(for: .milliseconds(200))
        watcher.stop()

        let events = await recorder.snapshot()
        #expect(events.contains(where: {
            $0.trackedMetadataUpdate?.codexMetadata.initialUserPrompt == "读一下这篇论文 https://arxiv.org/html/2603.28052v1，然后对比一下 autoresearch 的实现。"
        }))
        #expect(events.contains(where: {
            $0.trackedMetadataUpdate?.codexMetadata.lastUserPrompt == "时间你看图对比吧 我说的不对"
        }))
        #expect(events.contains(where: {
            $0.trackedActivityUpdate?.summary == "我先读论文内容并在仓库里定位 autoresearch 相关实现，再把两边的机制做一版对照。"
        }))
    }

    @Test
    func codexRolloutWatcherBootstrapsFromBoundedTailWindow() async throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-rollout-tail-\(UUID().uuidString)", isDirectory: true)
        let rolloutURL = rootURL.appendingPathComponent("rollout.jsonl")
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)

        defer {
            try? FileManager.default.removeItem(at: rootURL)
        }

        let oldMessage = String(repeating: "old-", count: 120)
        let oldLine = rolloutLine(
            timestamp: "2026-04-02T04:03:40.000Z",
            type: "event_msg",
            payload: [
                "type": "agent_message",
                "message": oldMessage,
            ]
        )
        let recentLine = rolloutLine(
            timestamp: "2026-04-02T04:03:45.000Z",
            type: "event_msg",
            payload: [
                "type": "agent_message",
                "message": "Tail bootstrap kept the watcher responsive.",
            ]
        )

        try [oldLine, recentLine]
            .joined(separator: "\n")
            .appending("\n")
            .write(to: rolloutURL, atomically: true, encoding: .utf8)

        let recorder = EventRecorder()
        let watcher = CodexRolloutWatcher(pollInterval: 0.05, initialReadLimit: 160)
        watcher.eventHandler = { event in
            Task {
                await recorder.append(event)
            }
        }
        watcher.sync(targets: [
            CodexRolloutWatchTarget(
                sessionID: "codex-session-tail",
                transcriptPath: rolloutURL.path
            )
        ])

        try await Task.sleep(for: .milliseconds(200))
        watcher.stop()

        let events = await recorder.snapshot()
        #expect(events.contains(where: { $0.trackedActivityUpdate?.summary == "Tail bootstrap kept the watcher responsive." }))
        #expect(!events.contains(where: { $0.trackedActivityUpdate?.summary == oldMessage }))
    }

    @Test
    func codexRolloutDiscoveryFindsRecentSessionsFromLocalRollouts() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-discovery-\(UUID().uuidString)", isDirectory: true)
        let recentDirectoryURL = rootURL.appendingPathComponent("2026/04/02", isDirectory: true)
        let staleDirectoryURL = rootURL.appendingPathComponent("2026/03/30", isDirectory: true)
        let recentRolloutURL = recentDirectoryURL.appendingPathComponent("rollout-recent.jsonl")
        let staleRolloutURL = staleDirectoryURL.appendingPathComponent("rollout-stale.jsonl")
        let now = Date(timeIntervalSince1970: 1_743_555_200)

        try FileManager.default.createDirectory(at: recentDirectoryURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: staleDirectoryURL, withIntermediateDirectories: true)

        defer {
            try? FileManager.default.removeItem(at: rootURL)
        }

        let recentLines = [
            sessionMetaLine(
                sessionID: "codex-session-1",
                timestamp: "2026-04-02T04:03:44.000Z",
                cwd: "/Users/demo/Personal/open-island"
            ),
            rolloutLine(
                timestamp: "2026-04-02T04:03:45.000Z",
                type: "response_item",
                payload: [
                    "type": "function_call",
                    "name": "exec_command",
                    "arguments": "{\"cmd\":\"git status -sb\"}",
                ]
            ),
            rolloutLine(
                timestamp: "2026-04-02T04:03:45.500Z",
                type: "event_msg",
                payload: [
                    "type": "user_message",
                    "message": "Inspect the local rollout files.",
                ]
            ),
            rolloutLine(
                timestamp: "2026-04-02T04:03:46.000Z",
                type: "event_msg",
                payload: [
                    "type": "agent_message",
                    "message": "Inspecting the local rollout files.",
                ]
            ),
        ]
        let staleLines = [
            sessionMetaLine(
                sessionID: "codex-session-stale",
                timestamp: "2026-03-30T04:03:44.000Z",
                cwd: "/Users/demo/Personal/old-repo"
            ),
        ]

        try recentLines.joined(separator: "\n").appending("\n").write(to: recentRolloutURL, atomically: true, encoding: .utf8)
        try staleLines.joined(separator: "\n").appending("\n").write(to: staleRolloutURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: recentRolloutURL.path)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-172_800)], ofItemAtPath: staleRolloutURL.path)

        let discovery = CodexRolloutDiscovery(
            rootURL: rootURL,
            fileManager: .default,
            maxAge: 86_400,
            maxFiles: 10
        )

        let records = discovery.discoverRecentSessions(now: now)

        #expect(records.count == 1)
        #expect(records.first?.sessionID == "codex-session-1")
        #expect(records.first?.title == "Codex · open-island")
        #expect(records.first?.summary == "Inspecting the local rollout files.")
        #expect(records.first?.phase == .running)
        #expect(
            records.first?.codexMetadata?.transcriptPath.map {
                URL(fileURLWithPath: $0).resolvingSymlinksInPath().path
            } == recentRolloutURL.resolvingSymlinksInPath().path
        )
        #expect(records.first?.codexMetadata?.lastAssistantMessage == "Inspecting the local rollout files.")
        #expect(records.first?.codexMetadata?.lastUserPrompt == "Inspect the local rollout files.")
        #expect(records.first?.codexMetadata?.currentTool == nil)
        #expect(records.first?.codexMetadata?.currentCommandPreview == nil)
        #expect(records.first?.origin == .live)
        #expect(records.first?.attachmentState == .stale)
    }

    @Test
    func codexRolloutDiscoveryIdentifiesDesktopOriginatorWithoutMisclassifyingCLI() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-desktop-origin-\(UUID().uuidString)", isDirectory: true)
        let rolloutDirectoryURL = rootURL.appendingPathComponent("2026/04/02", isDirectory: true)
        let desktopURL = rolloutDirectoryURL.appendingPathComponent("rollout-desktop.jsonl")
        let cliURL = rolloutDirectoryURL.appendingPathComponent("rollout-cli.jsonl")
        let now = Date(timeIntervalSince1970: 1_743_555_200)

        try FileManager.default.createDirectory(at: rolloutDirectoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }

        try sessionMetaLine(
            sessionID: "desktop-session",
            timestamp: "2026-04-02T04:03:44.000Z",
            cwd: "/Users/u/desktop-project",
            originator: "Codex Desktop",
            source: "vscode"
        ).appending("\n").write(to: desktopURL, atomically: true, encoding: .utf8)
        try sessionMetaLine(
            sessionID: "cli-session",
            timestamp: "2026-04-02T04:03:45.000Z",
            cwd: "/Users/u/cli-project"
        ).appending("\n").write(to: cliURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: desktopURL.path)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: cliURL.path)

        let records = CodexRolloutDiscovery(
            rootURL: rootURL,
            fileManager: .default,
            maxAge: 86_400,
            maxFiles: 10
        ).discoverRecentSessions(now: now)

        let desktop = records.first { $0.sessionID == "desktop-session" }
        let cli = records.first { $0.sessionID == "cli-session" }
        #expect(desktop?.jumpTarget?.terminalApp == "Codex.app")
        #expect(desktop?.jumpTarget?.codexThreadID == "desktop-session")
        #expect(desktop?.session.isCodexAppSession == true)
        #expect(cli?.jumpTarget == nil)
        #expect(cli?.session.isCodexAppSession == false)
    }

    @Test
    func codexRolloutDiscoveryStreamsRolloutsLargerThanReadChunk() throws {
        // Pins streaming behavior across read-chunk boundaries. The
        // discovery path used to slurp the whole rollout via
        // `String(contentsOf:)`, which on multi-MB files allocated
        // 2–3× file size every 10s and pushed the app toward swap.
        // The streamed reader must reassemble lines correctly when
        // the meaningful events sit beyond the first 64 KB chunk.
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-discovery-stream-\(UUID().uuidString)", isDirectory: true)
        let rolloutDirectoryURL = rootURL.appendingPathComponent("2026/04/02", isDirectory: true)
        let rolloutURL = rolloutDirectoryURL.appendingPathComponent("rollout-large.jsonl")
        let now = Date(timeIntervalSince1970: 1_743_555_200)

        try FileManager.default.createDirectory(at: rolloutDirectoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }

        var lines: [String] = [
            sessionMetaLine(
                sessionID: "codex-session-large",
                timestamp: "2026-04-02T04:03:44.000Z",
                cwd: "/Users/demo/Personal/open-island"
            )
        ]
        // A single line spanning chunks must survive UTF-8 splits as well.
        lines.append(rolloutLine(
            timestamp: "2026-04-02T04:03:44.500Z",
            type: "event_msg",
            payload: ["type": "agent_message", "message": String(repeating: "微光", count: 40_000)]
        ))
        lines.append("")
        // Pad with enough no-op `agent_message` lines to push the
        // meaningful events past the 64 KB read-chunk boundary so
        // the streaming loop must span at least two chunks.
        let padding = String(repeating: "x", count: 256)
        for index in 0..<800 {
            lines.append(rolloutLine(
                timestamp: "2026-04-02T04:03:45.000Z",
                type: "event_msg",
                payload: [
                    "type": "agent_message",
                    "message": "padding \(index) \(padding)",
                ]
            ))
        }
        lines.append(rolloutLine(
            timestamp: "2026-04-02T04:03:46.000Z",
            type: "event_msg",
            payload: [
                "type": "user_message",
                "message": "Inspect the large rollout.",
            ]
        ))
        lines.append(rolloutLine(
            timestamp: "2026-04-02T04:03:46.500Z",
            type: "event_msg",
            payload: [
                "type": "agent_message",
                "message": "Streamed the large rollout end-to-end.",
            ]
        ))

        let body = lines.joined(separator: "\n").appending("\n")
        try body.write(to: rolloutURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: rolloutURL.path)

        // Sanity-check the fixture genuinely exceeds the streaming
        // chunk size, otherwise this test wouldn't prove anything.
        let fileSize = (try FileManager.default.attributesOfItem(atPath: rolloutURL.path)[.size] as? Int) ?? 0
        #expect(fileSize > 64 * 1_024)

        let discovery = CodexRolloutDiscovery(
            rootURL: rootURL,
            fileManager: .default,
            maxAge: 86_400,
            maxFiles: 10
        )

        let records = discovery.discoverRecentSessions(now: now)

        #expect(records.count == 1)
        #expect(records.first?.sessionID == "codex-session-large")
        #expect(records.first?.summary == "Streamed the large rollout end-to-end.")
        #expect(records.first?.codexMetadata?.lastUserPrompt == "Inspect the large rollout.")
        #expect(records.first?.codexMetadata?.lastAssistantMessage == "Streamed the large rollout end-to-end.")
    }

    @Test
    func codexRolloutDiscoveryHandlesTrailingLineWithoutNewline() throws {
        // A rollout written by Codex while the process is mid-flush
        // can land on disk without a trailing newline. The streamed
        // reader must still surface the final line's content rather
        // than dropping it.
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-discovery-trailing-\(UUID().uuidString)", isDirectory: true)
        let rolloutDirectoryURL = rootURL.appendingPathComponent("2026/04/02", isDirectory: true)
        let rolloutURL = rolloutDirectoryURL.appendingPathComponent("rollout-trailing.jsonl")
        let now = Date(timeIntervalSince1970: 1_743_555_200)

        try FileManager.default.createDirectory(at: rolloutDirectoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }

        let lines = [
            sessionMetaLine(
                sessionID: "codex-session-trailing",
                timestamp: "2026-04-02T04:03:44.000Z",
                cwd: "/Users/demo/Personal/open-island"
            ),
            rolloutLine(
                timestamp: "2026-04-02T04:03:45.000Z",
                type: "event_msg",
                payload: [
                    "type": "agent_message",
                    "message": "Final line without newline.",
                ]
            ),
        ]

        // Deliberately omit the trailing "\n".
        try lines.joined(separator: "\n").write(to: rolloutURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: rolloutURL.path)

        let discovery = CodexRolloutDiscovery(
            rootURL: rootURL,
            fileManager: .default,
            maxAge: 86_400,
            maxFiles: 10
        )

        let records = discovery.discoverRecentSessions(now: now)

        #expect(records.count == 1)
        #expect(records.first?.sessionID == "codex-session-trailing")
        #expect(records.first?.codexMetadata?.lastAssistantMessage == "Final line without newline.")
    }

    @Test
    func codexRolloutDiscoveryFoldsAppendedLinesIncrementally() throws {
        // Pins the incremental re-scan path: a second discovery pass over a
        // grown rollout must only fold the appended bytes, and a trailing
        // partial line from the first pass must fold exactly once when a
        // later append completes it. If the cached offset drifted into the
        // partial line, the completed line would be parsed from mid-line
        // garbage and the final assistant message would be lost.
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-discovery-incr-\(UUID().uuidString)", isDirectory: true)
        let rolloutDirectoryURL = rootURL.appendingPathComponent("2026/04/02", isDirectory: true)
        let rolloutURL = rolloutDirectoryURL.appendingPathComponent("rollout-incremental.jsonl")
        let now = Date(timeIntervalSince1970: 1_743_555_200)

        try FileManager.default.createDirectory(at: rolloutDirectoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }

        let completedLine = rolloutLine(
            timestamp: "2026-04-02T04:03:46.000Z",
            type: "event_msg",
            payload: [
                "type": "agent_message",
                "message": "Message completed across two scans.",
            ]
        )
        let splitIndex = completedLine.index(completedLine.startIndex, offsetBy: completedLine.count / 2)

        let firstChunk = [
            sessionMetaLine(
                sessionID: "codex-session-incremental",
                timestamp: "2026-04-02T04:03:44.000Z",
                cwd: "/Users/demo/Personal/open-island"
            ),
            rolloutLine(
                timestamp: "2026-04-02T04:03:45.000Z",
                type: "event_msg",
                payload: [
                    "type": "user_message",
                    "message": "Start the incremental scan.",
                ]
            ),
        ].joined(separator: "\n").appending("\n").appending(String(completedLine[..<splitIndex]))

        try firstChunk.write(to: rolloutURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: rolloutURL.path)

        let discovery = CodexRolloutDiscovery(
            rootURL: rootURL,
            fileManager: .default,
            maxAge: 86_400,
            maxFiles: 10
        )

        let firstPass = discovery.discoverRecentSessions(now: now)
        #expect(firstPass.count == 1)
        #expect(firstPass.first?.codexMetadata?.lastUserPrompt == "Start the incremental scan.")

        let secondChunk = String(completedLine[splitIndex...]).appending("\n").appending(
            rolloutLine(
                timestamp: "2026-04-02T04:03:47.000Z",
                type: "event_msg",
                payload: [
                    "type": "user_message",
                    "message": "Appended after the first scan.",
                ]
            )
        ).appending("\n")

        let appendHandle = try FileHandle(forWritingTo: rolloutURL)
        try appendHandle.seekToEnd()
        try appendHandle.write(contentsOf: Data(secondChunk.utf8))
        try appendHandle.close()
        let later = now.addingTimeInterval(30)
        try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: rolloutURL.path)

        let secondPass = discovery.discoverRecentSessions(now: later)
        let freshPass = CodexRolloutDiscovery(
            rootURL: rootURL,
            fileManager: .default,
            maxAge: 86_400,
            maxFiles: 10
        ).discoverRecentSessions(now: later)

        #expect(secondPass.count == 1)
        #expect(secondPass.first?.sessionID == "codex-session-incremental")
        #expect(secondPass.first?.codexMetadata?.lastAssistantMessage == "Message completed across two scans.")
        #expect(secondPass.first?.codexMetadata?.lastUserPrompt == "Appended after the first scan.")
        #expect(secondPass.first == freshPass.first)
    }

    @Test
    func codexRolloutDiscoveryReparsesTruncatedRollouts() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-discovery-trunc-\(UUID().uuidString)", isDirectory: true)
        let rolloutDirectoryURL = rootURL.appendingPathComponent("2026/04/02", isDirectory: true)
        let rolloutURL = rolloutDirectoryURL.appendingPathComponent("rollout-truncated.jsonl")
        let now = Date(timeIntervalSince1970: 1_743_555_200)

        try FileManager.default.createDirectory(at: rolloutDirectoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }

        let longLines = [
            sessionMetaLine(
                sessionID: "codex-session-truncated",
                timestamp: "2026-04-02T04:03:44.000Z",
                cwd: "/Users/demo/Personal/open-island"
            ),
            rolloutLine(
                timestamp: "2026-04-02T04:03:45.000Z",
                type: "event_msg",
                payload: [
                    "type": "agent_message",
                    "message": "Original content before truncation, padded to outsize the rewrite. \(String(repeating: "x", count: 512))",
                ]
            ),
        ]
        try longLines.joined(separator: "\n").appending("\n").write(to: rolloutURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: rolloutURL.path)

        let discovery = CodexRolloutDiscovery(
            rootURL: rootURL,
            fileManager: .default,
            maxAge: 86_400,
            maxFiles: 10
        )
        _ = discovery.discoverRecentSessions(now: now)

        let rewrittenLines = [
            sessionMetaLine(
                sessionID: "codex-session-truncated",
                timestamp: "2026-04-02T04:03:44.000Z",
                cwd: "/Users/demo/Personal/open-island"
            ),
            rolloutLine(
                timestamp: "2026-04-02T04:03:48.000Z",
                type: "event_msg",
                payload: [
                    "type": "agent_message",
                    "message": "Rewritten after truncation.",
                ]
            ),
        ]
        try rewrittenLines.joined(separator: "\n").appending("\n").write(to: rolloutURL, atomically: true, encoding: .utf8)
        let later = now.addingTimeInterval(30)
        try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: rolloutURL.path)

        let records = discovery.discoverRecentSessions(now: later)

        #expect(records.count == 1)
        #expect(records.first?.codexMetadata?.lastAssistantMessage == "Rewritten after truncation.")
    }

    @Test
    func codexRolloutDiscoveryReparsesSameSizeRewrites() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-discovery-rewrite-\(UUID().uuidString)", isDirectory: true)
        let rolloutDirectoryURL = rootURL.appendingPathComponent("2026/04/02", isDirectory: true)
        let rolloutURL = rolloutDirectoryURL.appendingPathComponent("rollout-rewritten.jsonl")
        let now = Date(timeIntervalSince1970: 1_743_555_200)

        try FileManager.default.createDirectory(at: rolloutDirectoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }

        let originalBody = [
            sessionMetaLine(
                sessionID: "codex-session-rewritten",
                timestamp: "2026-04-02T04:03:44.000Z",
                cwd: "/Users/demo/Personal/open-island"
            ),
            rolloutLine(
                timestamp: "2026-04-02T04:03:45.000Z",
                type: "event_msg",
                payload: [
                    "type": "agent_message",
                    "message": "Original same-size content.",
                ]
            ),
        ].joined(separator: "\n").appending("\n")
        let replacementBody = originalBody.replacingOccurrences(
            of: "Original same-size content.",
            with: "Replaced same-size content."
        )
        #expect(originalBody.utf8.count == replacementBody.utf8.count)

        try originalBody.write(to: rolloutURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: rolloutURL.path)

        let discovery = CodexRolloutDiscovery(
            rootURL: rootURL,
            fileManager: .default,
            maxAge: 86_400,
            maxFiles: 10
        )
        let originalRecords = discovery.discoverRecentSessions(now: now)
        #expect(originalRecords.first?.codexMetadata?.lastAssistantMessage == "Original same-size content.")

        try replacementBody.write(to: rolloutURL, atomically: true, encoding: .utf8)
        let later = now.addingTimeInterval(30)
        try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: rolloutURL.path)

        let rewrittenRecords = discovery.discoverRecentSessions(now: later)

        #expect(rewrittenRecords.count == 1)
        #expect(rewrittenRecords.first?.codexMetadata?.lastAssistantMessage == "Replaced same-size content.")
    }

    @Test
    func codexRolloutDiscoveryReadsOnlyAppendedBytesAfterWarmup() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-discovery-read-volume-\(UUID().uuidString)", isDirectory: true)
        let rolloutDirectoryURL = rootURL.appendingPathComponent("2026/04/02", isDirectory: true)
        let rolloutURL = rolloutDirectoryURL.appendingPathComponent("rollout-read-volume.jsonl")
        let now = Date(timeIntervalSince1970: 1_743_555_200)

        try FileManager.default.createDirectory(at: rolloutDirectoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }

        var initialLines = [
            sessionMetaLine(
                sessionID: "codex-session-read-volume",
                timestamp: "2026-04-02T04:03:44.000Z",
                cwd: "/Users/demo/Personal/open-island"
            ),
        ]
        let padding = String(repeating: "x", count: 512)
        for index in 0..<200 {
            initialLines.append(rolloutLine(
                timestamp: "2026-04-02T04:03:45.000Z",
                type: "event_msg",
                payload: [
                    "type": "agent_message",
                    "message": "padding \(index) \(padding)",
                ]
            ))
        }
        let initialBody = initialLines.joined(separator: "\n").appending("\n")
        try initialBody.write(to: rolloutURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: rolloutURL.path)

        let discovery = CodexRolloutDiscovery(
            rootURL: rootURL,
            fileManager: .default,
            maxAge: 86_400,
            maxFiles: 10
        )

        _ = discovery.discoverRecentSessions(now: now)
        #expect(discovery.lastScanDiagnostics.bytesRead == initialBody.utf8.count)
        #expect(discovery.lastScanDiagnostics.parsedFileCount == 1)
        #expect(discovery.lastScanDiagnostics.cacheHitCount == 0)

        _ = discovery.discoverRecentSessions(now: now)
        #expect(discovery.lastScanDiagnostics.bytesRead == 0)
        #expect(discovery.lastScanDiagnostics.parsedFileCount == 0)
        #expect(discovery.lastScanDiagnostics.cacheHitCount == 1)

        let appendedLine = rolloutLine(
            timestamp: "2026-04-02T04:03:46.000Z",
            type: "event_msg",
            payload: [
                "type": "user_message",
                "message": "Only this appended line should be read.",
            ]
        ).appending("\n")
        let appendHandle = try FileHandle(forWritingTo: rolloutURL)
        try appendHandle.seekToEnd()
        try appendHandle.write(contentsOf: Data(appendedLine.utf8))
        try appendHandle.close()
        let later = now.addingTimeInterval(30)
        try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: rolloutURL.path)

        let appendedRecords = discovery.discoverRecentSessions(now: later)

        #expect(discovery.lastScanDiagnostics.bytesRead == appendedLine.utf8.count)
        #expect(discovery.lastScanDiagnostics.parsedFileCount == 1)
        #expect(discovery.lastScanDiagnostics.cacheHitCount == 0)
        #expect(appendedRecords.first?.codexMetadata?.lastUserPrompt == "Only this appended line should be read.")
    }
}

private final class MissingTranscriptFileManager: FileManager, @unchecked Sendable {
    override func fileExists(atPath path: String) -> Bool {
        false
    }
}

private actor EventRecorder {
    private var events: [AgentEvent] = []

    func append(_ event: AgentEvent) {
        events.append(event)
    }

    func snapshot() -> [AgentEvent] {
        events
    }
}

private func appendRolloutLine(_ line: String, to fileURL: URL) throws {
    guard let data = "\(line)\n".data(using: .utf8) else {
        return
    }

    let handle = try FileHandle(forWritingTo: fileURL)
    defer {
        try? handle.close()
    }

    try handle.seekToEnd()
    try handle.write(contentsOf: data)
}

private func rolloutLine(
    timestamp: String,
    type: String,
    payload: [String: Any]
) -> String {
    let object: [String: Any] = [
        "timestamp": timestamp,
        "type": type,
        "payload": payload,
    ]
    let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    return String(decoding: data, as: UTF8.self)
}

private func sessionMetaLine(
    sessionID: String,
    timestamp: String,
    cwd: String,
    originator: String = "codex-tui",
    source: String = "cli"
) -> String {
    rolloutLine(
        timestamp: timestamp,
        type: "session_meta",
        payload: [
            "id": sessionID,
            "timestamp": timestamp,
            "cwd": cwd,
            "originator": originator,
            "source": source,
        ]
    )
}

private extension AgentEvent {
    var trackedActivityUpdate: SessionActivityUpdated? {
        if case let .activityUpdated(payload) = self {
            payload
        } else {
            nil
        }
    }

    var trackedSessionCompletion: SessionCompleted? {
        if case let .sessionCompleted(payload) = self {
            payload
        } else {
            nil
        }
    }

    var trackedMetadataUpdate: SessionMetadataUpdated? {
        if case let .sessionMetadataUpdated(payload) = self {
            payload
        } else {
            nil
        }
    }
}
