import Foundation
import Testing
@testable import OpenIslandApp

struct GlowInboxTests {
    @Test func lateAcknowledgementDoesNotConsumeNewResults() {
        var inbox = GlowInbox(legacy: [:])
        for n in 1...3 {
            let addedRound = inbox.add("A", id: String(n), time: Double(n), message: "example")
            #expect(addedRound)
        }
        let captured = Set(inbox.rows["A", default: []].map(\.id))
        let addedNewRound = inbox.add("A", id: "4", time: 4, message: "new")
        #expect(addedNewRound)
        let addedOtherClientRound = inbox.add("antigravity:A", id: "1", time: 4, message: "other")
        #expect(addedOtherClientRound)
        inbox.clear("A", ids: captured)
        inbox.clear("A", ids: captured)
        let addedDuplicate = inbox.add("A", id: "2", time: 5, message: "duplicate")
        #expect(!addedDuplicate)
        #expect(inbox.rows["A"]?.map(\.id) == ["4"])
        #expect(inbox.rows["antigravity:A"]?.count == 1)
    }

    @Test func metadataSurvivesWithoutReply() throws {
        var inbox = GlowInbox(legacy: ["old": 1])
        let addedPrivateReply = inbox.add("A", id: "2", time: 2, message: "PRIVATE_MARKER")
        #expect(addedPrivateReply)
        let addedEmptyReply = inbox.add("A", id: "3", time: 3, message: nil)
        #expect(addedEmptyReply)
        inbox.fill("A", id: "3", message: "  First\n result  ")
        #expect(inbox.rows["A"]?.first?.excerpt == "First result")
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .xml
        let data = try encoder.encode(inbox)
        #expect(!String(decoding: data, as: UTF8.self).contains("PRIVATE_MARKER"))
        var restored = try PropertyListDecoder().decode(GlowInbox.self, from: data)
        #expect(restored.rows["old"]?.count == 1)
        #expect(restored.rows["A"]?.count == 2)
        #expect(restored.rows["A"]?.first?.excerpt == nil)
        restored.clear("A", ids: ["2"])
        #expect(restored.rows["A"]?.map(\.id) == ["3"])
    }
}
