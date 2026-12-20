import Foundation
import OpenIslandCore

enum GlowLayout {
    static func visible(_ phase: SessionPhase, expanded: Bool) -> Bool {
        expanded || phase != .completed
    }

    static func count(_ phases: [SessionPhase]) -> Int {
        phases.filter { $0 == .running }.count
    }

    static func duration(_ seconds: Int) -> String {
        seconds < 60 ? "\(seconds) 秒" : "\(seconds / 60) 分 \(seconds % 60) 秒"
    }

    static func elapsed(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    static func header(_ text: String, id: String, hidden: Bool) -> String {
        if hidden { return "任务 · " + id.suffix(4) }
        let title = text.components(separatedBy: " · ").prefix(2).map {
            $0.prefix(while: { !"。！？；\n".contains($0) }).prefix(14)
        }.filter { !$0.isEmpty }.joined(separator: " · ")
        return title.isEmpty ? "任务 · " + id.suffix(4) : title
    }
}

struct GlowResults {
    private(set) var pending: [String: Double]
    init(_ pending: [String: Double] = [:]) { self.pending = pending }
    private(set) var concurrent = false
    private(set) var gold = false
    private(set) var goldID: String?

    mutating func finish(_ id: String, time: Double, remaining: Int, interrupted: Bool = false) {
        pending[id] = time
        gold = concurrent && remaining == 0 && !interrupted
        if gold { goldID = id } else if goldID == id { goldID = nil }
        concurrent = remaining > 0
    }

    mutating func sync(_ key: String, time: Double?) {
        pending[key] = time
    }

    mutating func viewed(_ id: String, time: Double) {
        if pending[id] == time { pending.removeValue(forKey: id) }
    }
}

struct GlowSignal: Hashable {
    let running: Int
    let unread: Bool
    let waiting: Int

    var hasDots: Bool { unread || waiting > 0 }
    var isEmpty: Bool { !hasDots && running == 0 }
    var ringWidth: CGFloat { running == 0 ? 0 : 22 + CGFloat(max(0, String(running).count - 2)) * 7 }
    var width: CGFloat { ringWidth + (hasDots ? (running > 0 ? 13 : 5) : 0) }

    var label: String {
        var parts = ["运行中 \(running) 项"]
        if unread { parts.append("有未读结果") }
        if waiting > 0 { parts.append("\(waiting) 项待确认或回答") }
        return parts.joined(separator: "，")
    }
}
