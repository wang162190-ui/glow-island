import Foundation
import Testing
@testable import OpenIslandApp

struct GlowQuotaTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func settingsAndMenuAgreeInChineseAndEnglish() {
        let settings = AntigravityUsageAccessibility.settingsRows([
            "Gemini 模型", "每周剩余限额", "84%", "5 小时剩余限额",
            "您已使用部分 5 小时限额，该限额将在 3 小时 7 分钟后完全刷新。", "95%",
            "Claude 和 GPT 模型", "每周剩余限额 50%", "5 小时剩余限额 100%"
        ])
        let menu = AntigravityUsageAccessibility.inlineRows([
            "Gemini Models Weekly limit 剩余 84%", "Resets in 3d 10h 5h limit 剩余 95%", "Resets in 3h 7m",
            "Claude and GPT models Weekly limit 剩余 50%", "Resets in 3d 12h 5h limit 剩余 100%"
        ])
        let english = AntigravityUsageAccessibility.settingsRows([
            "Gemini Models", "Five Hour Limit Remaining", "95%",
            "You have used some of your 5-hour limit, it will fully refresh in 3 hours, 7 minutes.",
            "Weekly Limit Remaining", "84%", "Claude and GPT models", "Five Hour Limit Remaining", "100%"
        ])
        let englishMenu = AntigravityUsageAccessibility.inlineRows([
            "Gemini Models Weekly limit 84% left Resets in 3d 10h 5h limit 95% left Resets in 3h 7m",
            "Claude and GPT models Weekly limit 50% left Resets in 3d 12h 5h limit 100% left"
        ])
        for rows in [settings, menu, english, englishMenu] {
            var cache = AntigravityQuotaCache()
            cache.record(.init(rows: rows), at: now)
            let gemini = cache.snapshot(for: "Gemini", at: now)
            #expect(gemini.quota?.percent == 95)
            #expect(gemini.quota?.reset == now.addingTimeInterval(11220))
            #expect(!gemini.cached)
            let claude = cache.snapshot(for: "Claude/GPT", at: now)
            #expect(claude.quota?.percent == 100)
            #expect(claude.quota?.reset == nil)
        }
    }

    @Test func noWeeklyFallbackOrStaleQuotaAcrossGroupsAndRestarts() {
        let rows = AntigravityUsageAccessibility.inlineRows([
            "Gemini Models Weekly limit 剩余 84% Resets in 2h 12m",
            "Claude and GPT models Weekly limit 剩余 50% Resets in 3d 12h 5h limit 剩余 24% Resets in 4m"
        ])
        #expect(rows["Gemini"] == nil)
        var cache = AntigravityQuotaCache()
        cache.record(.init(rows: rows, selectedGroup: "Claude/GPT", processID: 12), at: now)
        let group = cache.group(for: "Gemini Neon")
        #expect(group == "Claude/GPT")
        cache.record(.init(rows: rows, processID: 12), at: now.addingTimeInterval(5))
        cache.record(.init(selectedGroup: "Gemini", processID: 12), at: now.addingTimeInterval(10))
        #expect(cache.snapshot(for: cache.group(for: nil), at: now).quota == nil)
        let closed = cache.snapshot(for: group, at: now.addingTimeInterval(20))
        #expect(closed.cached && closed.quota?.percent == 24)
        #expect(closed.quota?.reset == now.addingTimeInterval(240))
        #expect(cache.snapshot(for: group, at: now.addingTimeInterval(240)).quota == nil)
        cache.record(.init(processID: 13), at: now.addingTimeInterval(30))
        #expect(cache.snapshot(for: group, at: now.addingTimeInterval(31)).quota == nil)
    }

    @Test func incompleteReadsDoNotRenewTheCache() {
        var cache = AntigravityQuotaCache()
        cache.record(.init(rows: ["Gemini": "5 小时剩余限额 100%"]), at: now)
        cache.record(.init(rows: ["Gemini": "5 小时剩余限额"]), at: now.addingTimeInterval(600))
        #expect(cache.snapshot(for: "Gemini", at: now.addingTimeInterval(601)).cached)
        #expect(cache.snapshot(for: "Gemini", at: now.addingTimeInterval(900)).quota == nil)
        #expect(AntigravityUsageAccessibility.modelGroup("选择模型，当前：Claude Opus") == "Claude/GPT")
        #expect(AntigravityUsageAccessibility.modelGroup("选择模型，当前：Gemini Neon 极高") == "Gemini")
    }
}
