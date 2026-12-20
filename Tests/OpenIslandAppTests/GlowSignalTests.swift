import Testing
import OpenIslandCore
@testable import OpenIslandApp

@MainActor
struct GlowSignalTests {
    @Test func filteredCountKeepsGlobalAttention() {
        let model = AppModel()
        func session(_ id: String, _ phase: SessionPhase) -> AgentSession {
            AgentSession(id: id, title: id, tool: .codex, origin: .demo,
                         attachmentState: .attached, phase: phase, summary: "", updatedAt: .now,
                         jumpTarget: JumpTarget(terminalApp: "Codex.app", workspaceName: id,
                                                paneTitle: "", workingDirectory: "/demo/" + id))
        }
        model.state = SessionState(sessions: [
            session("one", .running), session("two", .running),
            session("three", .waitingForApproval), session("four", .waitingForAnswer)
        ])
        model.glowFilter = "/demo/one"
        #expect(model.glowSignal(filtered: true).running == 1)
        #expect(model.glowSignal().running == 2)
        model.glowFilter = "/demo/three"
        #expect(model.glowSignal(filtered: true).running == 0)
        #expect(model.glowSignal(filtered: true).waiting == 2)
    }

    @Test func slotsDoNotJumpAtTenOrReserveAnEmptyRing() {
        let empty = GlowSignal(running: 0, unread: false, waiting: 0)
        #expect(empty.isEmpty && empty.width == 0)
        for n in [0, 1, 2, 9, 10, 12, 99, 100] {
            let signal = GlowSignal(running: n, unread: true, waiting: 1)
            #expect(signal.width == (n == 0 ? 5 : n < 100 ? 35 : 42))
            let pill = V6ClosedPill(mode: .waiting, label: nil, rightSlot: .signal(signal),
                                    layout: .macbook, height: 34, physicalNotchWidth: 180, minWidth: 70)
            #expect(pill.resolvedWidth >= 180 + 2 * (17 + signal.width))
        }
    }
}
