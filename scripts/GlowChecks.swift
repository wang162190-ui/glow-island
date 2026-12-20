import OpenIslandCore

@main
struct GlowChecks {
    static func main() {
        let phases: [SessionPhase] = [.running, .running, .waitingForAnswer, .waitingForApproval, .completed]
        precondition(GlowLayout.count(phases) == 2)
        precondition(GlowLayout.count([.completed]) == 0)
        precondition(GlowLayout.count([]) == 0)
        precondition(phases.filter { GlowLayout.visible($0, expanded: false) } == Array(phases.prefix(4)))
        precondition(phases.allSatisfy { GlowLayout.visible($0, expanded: true) })
        precondition(!GlowLayout.visible(.completed, expanded: false))
        let sample = "测试项目 · 整理文献。附加说明"
        precondition(GlowLayout.header(sample, id: "demo1234", hidden: true) == "任务 · 1234")
        precondition(GlowLayout.header(sample, id: "demo1234", hidden: false) == "测试项目 · 整理文献")
        precondition(GlowLayout.header("", id: "demo1234", hidden: false) == "任务 · 1234")
        precondition(GlowLayout.elapsed(-1) == "00:00")
        precondition(GlowLayout.elapsed(252.8) == "04:12")
        precondition(GlowLayout.elapsed(3600) == "60:00")
        var results = GlowResults()
        results.finish("a", time: 1, remaining: 0)
        precondition(!results.gold && results.pending["a"] == 1)
        results.finish("a", time: 2, remaining: 1)
        precondition(!results.gold)
        results.finish("b", time: 3, remaining: 0)
        precondition(results.gold && results.pending.count == 2)
        results = GlowResults(results.pending)
        results.viewed("a", time: 1)
        precondition(results.pending.count == 2)
        results.viewed("a", time: 2)
        precondition(results.pending == ["b": 3])
        results.viewed("b", time: 3)
        precondition(results.pending.isEmpty)
        precondition(GlowLayout.duration(9) == "9 秒")
        precondition(GlowLayout.duration(252) == "4 分 12 秒")
        print("Glow logic checks passed: 20 (visual review required separately)")
    }
}
