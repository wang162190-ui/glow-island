import Foundation
import Testing
@testable import OpenIslandCore

struct GlowDesktopTests {
    @Test func desktopFinalOnly() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let id = UUID().uuidString.lowercased()
        let file = home.appendingPathComponent(".gemini/antigravity/brain/\(id)/.system_generated/logs/transcript.jsonl")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let socket = BridgeSocketLocation.uniqueTestURL()
        let server = BridgeServer(socketURL: socket, desktopOnly: true, antigravityHomeDirectory: home)
        try server.start()
        defer { server.stop() }
        let client = BridgeCommandClient(socketURL: socket)
        func make(_ name: String, root: String, path: String, idle: Bool = false) throws -> AntigravityHookPayload? {
            let input: [String: Any] = ["hookEventName": name, "conversationId": id, "rootConversationId": root,
                "lastUserInput":"PRIVATE_PROMPT", "transcriptPath":path, "executionNum":1,
                "fullyIdle":idle, "initialNumSteps":2, "terminationReason":"NO_TOOL_CALL"]
            return try AntigravityHookPayload.decode(from: JSONSerialization.data(withJSONObject: input),
                desktopOnly: true, homeDirectory: home)
        }
        for badPath in ["/tmp/unknown", file.path.replacingOccurrences(of: "/antigravity/", with: "/antigravity-ide/"),
                        file.path.replacingOccurrences(of: "/antigravity/", with: "/antigravity-cli/")] {
            let result = try make("Stop", root: id, path: badPath)
            #expect(result == nil)
        }
        let child = try make("Stop", root: UUID().uuidString, path: file.path)
        #expect(child == nil)
        func send(_ name: String, idle: Bool = false) throws -> AgentSession? {
            guard let payload = try make(name, root: id, path: file.path, idle: idle) else { return nil }
            #expect(payload.metadata?.lastUserPrompt == nil)
            _ = try client.send(.processAntigravityHook(payload), timeout: 2)
            return server.sessionStateSnapshotForTests().session(id: payload.sessionID)
        }
        let running = try send("PreInvocation")
        #expect(running?.phase == .running)
        let background = try send("Stop")
        #expect(background?.phase == .running)
        let stamp = ISO8601DateFormatter().string(from: Date.now.addingTimeInterval(1))
        let line = """
        {"type":"USER_INPUT","content":"PRIVATE_PROMPT"}
        {"type":"PLANNER_RESPONSE","source":"MODEL","status":"DONE","created_at":"\(stamp)","step_index":3,"content":"FINAL_TOKEN"}
        """
        try line.write(to: file, atomically: true, encoding: .utf8)
        let missingPath = try make("PreInvocation", root: id, path: "")
        #expect(missingPath?.transcriptPath == file.path)
        let unrelatedPath = try make("PreInvocation", root: id, path: "/tmp/unknown")
        #expect(unrelatedPath?.transcriptPath == file.path)
        let done = try send("Stop", idle: true)
        #expect(done?.phase == .completed)
        #expect(done?.antigravityMetadata?.lastAssistantMessage == "FINAL_TOKEN")
        try (line + "\n{\"type\":\"TOOL_RESULT\",\"content\":\"ignore\"}").write(to:file,atomically:true,encoding:.utf8)
        let rejected = AntigravityReplyReader.read(homeDirectory: home, surface: .desktop,
            conversationID: id, suppliedTranscriptPath: file.path, expectedPrompt: nil, startedAt: .distantPast, finalOnly: true)
        #expect(rejected == .empty)
    }
}
