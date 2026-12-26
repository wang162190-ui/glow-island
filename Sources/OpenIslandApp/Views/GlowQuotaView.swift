import AppKit
import OpenIslandCore
import OSLog
import SwiftUI

struct GlowFiveHourQuota: Equatable, Sendable {
    let percent: Int?
    let reset: Date?
    var group: String?
    var unavailable: String?

    static func codex(now: Date = .now) -> Self? {
        guard let usage = try? CodexUsageLoader.load() else { return nil }
        guard let window = usage.windows.first(where: { $0.windowMinutes == 300 }) else {
            return Self(percent: nil, reset: nil, unavailable: "未提供此时段额度")
        }
        if let reset = window.resetsAt, reset <= now {
            return Self(percent: nil, reset: nil, unavailable: "等待额度更新")
        }
        guard window.leftPercentage.isFinite else { return nil }
        return Self(percent: Int(min(100, max(0, window.leftPercentage)).rounded()), reset: window.resetsAt)
    }

    static func antigravity(text: String, group: String, now: Date) -> Self? {
        guard text.hasPrefix("Five Hour Limit Remaining") || text.hasPrefix("5 小时剩余限额") else { return nil }
        if text.contains("5-hour limit does not currently apply") || text.contains("不适用") {
            return Self(percent: nil, reset: nil, group: group, unavailable: "5 小时额度不适用")
        }
        guard let match = text.firstMatch(of: /\b([0-9]{1,3})%/),
              let percent = Int(match.1), (0...100).contains(percent) else { return nil }
        let reset = text.firstMatch(of: /(?:refresh(?:es)? in |将在\s*)([^.。]+)/).flatMap { match -> Date? in
            guard !match.1.contains("天"), !match.1.contains("day") else { return nil }
            let parts = match.1.matches(of: /([0-9]+)\s*(hour|minute|second|小时|分钟|秒)s?/)
            var duration = 0
            for part in parts {
                guard let value = Int(part.1), value <= 18_000 else { return nil }
                switch part.2 {
                case "hour", "小时": duration += value * 3600
                case "minute", "分钟": duration += value * 60
                default: duration += value
                }
            }
            guard !parts.isEmpty, duration <= 18_000 else { return nil }
            return now.addingTimeInterval(Double(duration))
        }
        return Self(percent: percent, reset: reset, group: group)
    }
}

/// Reads only the desktop app's Usage settings and model menu with existing AX access.
enum AntigravityUsageAccessibility {
    struct Reading: Sendable {
        var rows: [String: String] = [:]
        var selectedGroup: String?
        var processID: pid_t?
        var unavailable: String?
    }

    static func modelGroup(_ name: String) -> String? {
        let model = name.lowercased()
        if model.contains("claude") || model.contains("gpt") { return "Claude/GPT" }
        return model.contains("gemini") ? "Gemini" : nil
    }

    static func settingsRows(_ labels: [String]) -> [String: String] {
        var result: [String: String] = [:]
        var group: String?
        var collecting = false
        for line in labels {
            switch line {
            case "Gemini Models", "Gemini 模型":
                group = "Gemini"
                collecting = false
            case "Claude and GPT models", "Claude 和 GPT 模型":
                group = "Claude/GPT"
                collecting = false
            default:
                guard let group else { continue }
                if line.hasPrefix("Five Hour Limit Remaining") || line.hasPrefix("5 小时剩余限额") {
                    result[group] = line
                    collecting = true
                } else if line.hasPrefix("Weekly Limit Remaining") || line.hasPrefix("每周剩余限额") {
                    collecting = false
                } else if collecting, line.localizedCaseInsensitiveContains("5-hour limit")
                            || line.contains("5 小时限额") || line.wholeMatch(of: /[0-9]{1,3}%/) != nil {
                    result[group, default: ""] += " " + line
                }
            }
        }
        return result
    }

    static func inlineRows(_ labels: [String]) -> [String: String] {
        var result: [String: String] = [:]
        let text = labels.joined(separator: " ")
            .replacingOccurrences(of: "Gemini 模型", with: "Gemini Models")
            .replacingOccurrences(of: "Claude 和 GPT 模型", with: "Claude and GPT models")
            .replacingOccurrences(of: "5 小时限额", with: "5h limit")
            .replacingOccurrences(of: "每周限额", with: "Weekly limit")
        let groups = [("Gemini Models", "Gemini"), ("Claude and GPT models", "Claude/GPT")]
        for (index, group) in groups.enumerated() {
            guard let start = text.range(of: group.0) else { continue }
            let rest = text[start.upperBound...]
            let end = index + 1 < groups.count ? rest.range(of: groups[index + 1].0)?.lowerBound : nil
            let section = rest[..<(end ?? rest.endIndex)]
            guard let quota = section.firstMatch(of: /5h limit\s+(?:([0-9]{1,3})% left|剩余\s*([0-9]{1,3})%)/),
                  let percent = quota.1 ?? quota.2 else { continue }
            var row = "Five Hour Limit Remaining \(percent)%"
            let after = section[quota.range.upperBound...]
            if let reset = after.prefixMatch(of: /\s*Resets in\s+(?:([0-9]+)h)?\s*(?:([0-9]+)m)?/) {
                let hours = reset.1.flatMap { Int($0) } ?? 0
                let minutes = reset.2.flatMap { Int($0) } ?? 0
                if (0...5).contains(hours), (0...59).contains(minutes), hours + minutes > 0 {
                    row += " refresh in \(hours) hours, \(minutes) minutes."
                }
            }
            if row.hasSuffix("%"), section.firstMatch(of: /Weekly limit\s+(?:0% left|剩余\s*0%)/) != nil {
                row = "Five Hour Limit Remaining: 5-hour limit does not currently apply"
            }
            result[group.1] = row
        }
        return result
    }

    static func read() -> Reading {
        guard let process = NSRunningApplication.runningApplications(
            withBundleIdentifier: AntigravityRuntime.desktopBundleIdentifier
        ).first else { return Reading(unavailable: "请打开 Antigravity") }
        guard AXIsProcessTrusted() else { return Reading(unavailable: "需开启辅助功能权限") }
        var reading = Reading(processID: process.processIdentifier)
        let app = AXUIElementCreateApplication(process.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.12)

        func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
            var result: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success ? result : nil
        }

        func children(_ element: AXUIElement) -> [AXUIElement] {
            value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }

        var pending = value(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            if let window = value(app, attribute), CFGetTypeID(window) == AXUIElementGetTypeID() {
                pending.append(unsafeDowncast(window, to: AXUIElement.self))
            }
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.75
        var usage: AXUIElement?
        var desktopPage: AXUIElement?
        while let node = pending.popLast(), ProcessInfo.processInfo.systemUptime < deadline {
            if value(node, kAXRoleAttribute) as? String == "AXWebArea" {
                if let url = value(node, kAXURLAttribute) as? URL,
                   url.host == "127.0.0.1" || url.host == "localhost" {
                    if URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                        .contains(where: { $0.name == "settingsScreen" && $0.value == "Usage" }) == true {
                        usage = node
                        break
                    }
                    desktopPage = desktopPage ?? node
                }
                continue
            }
            pending.append(contentsOf: children(node))
        }
        func labels(in root: AXUIElement, limit: Int, until deadline: TimeInterval) -> [String] {
            var nodes = [root]
            var labels: [String] = []
            var visited = 0
            while let node = nodes.popLast(), visited < limit, ProcessInfo.processInfo.systemUptime < deadline {
                visited += 1
                if value(node, kAXRoleAttribute) as? String == "AXStaticText",
                   let text = value(node, kAXValueAttribute) as? String, !text.isEmpty {
                    labels.append(text)
                } else {
                    nodes.append(contentsOf: children(node).reversed())
                }
            }
            return labels
        }

        if let usage {
            reading.rows = settingsRows(labels(in: usage, limit: 260, until: deadline))
            return reading
        }
        guard let desktopPage else { return reading }
        // Search breadth-first: a large open document can otherwise consume the
        // entire traversal budget before we reach the composer's model menu.
        var nodes = [desktopPage]
        var index = 0
        let menuDeadline = ProcessInfo.processInfo.systemUptime + 0.55
        while index < nodes.count, index < 1600, ProcessInfo.processInfo.systemUptime < menuDeadline {
            let node = nodes[index]
            index += 1
            let role = value(node, kAXRoleAttribute) as? String
            if role == "AXMenu" || role == "AXMenuItem" || role == "AXPopUpButton" {
                let names = [kAXTitleAttribute, kAXDescriptionAttribute].compactMap { value(node, $0) as? String }
                if names.contains("View Usage") || names.contains("查看用量") {
                    var menu = node
                    // Current Electron builds expose the popup as a sibling AXGroup.
                    if role == "AXMenuItem", let parent = value(node, kAXParentAttribute),
                       CFGetTypeID(parent) == AXUIElementGetTypeID(),
                       let popup = children(unsafeDowncast(parent, to: AXUIElement.self)).first(where: {
                           value($0, kAXRoleAttribute) as? String == "AXGroup" &&
                           ["View Usage", "查看用量"].contains(value($0, kAXTitleAttribute) as? String ?? "")
                       }) {
                        menu = popup
                    }
                    reading.rows = inlineRows(labels(in: menu, limit: 80, until: menuDeadline))
                    if reading.rows.isEmpty && role == "AXMenuItem" { continue }
                    break
                }
                if role == "AXPopUpButton", let name = names.first(where: {
                    $0.hasPrefix("选择模型") || $0.localizedCaseInsensitiveContains("select model")
                }) {
                    reading.selectedGroup = modelGroup(name)
                }
            }
            if role == "AXWebArea" || role == "AXGroup" || role == "AXMenu" || role == "AXPopUpButton" || role == "AXMenuItem" {
                nodes.append(contentsOf: children(node).prefix(1600 - nodes.count))
            }
        }
        return reading
    }
}

struct AntigravityQuotaCache {
    private var rows: [String: String] = [:]
    private var references: [String: Date] = [:]
    private var checkedAt: [String: Date] = [:]
    private var visibleGroups: Set<String> = []
    private var processID: pid_t?
    private var selectedGroup: String?
    private(set) var unavailable: String?

    mutating func record(_ reading: AntigravityUsageAccessibility.Reading, at time: Date = .now) {
        if processID != reading.processID || reading.unavailable != nil {
            self = Self()
            processID = reading.processID
        }
        unavailable = reading.unavailable
        if let group = reading.selectedGroup { selectedGroup = group }
        let result = reading.rows.filter {
            GlowFiveHourQuota.antigravity(text: $0.value, group: $0.key, now: time) != nil
        }
        if visibleGroups != Set(result.keys) {
            let groups = result.keys.sorted().joined(separator: ",")
            Logger(subsystem: "app.openisland.OpenIsland", category: "AntigravityQuota")
                .notice("Quota source groups: \(groups, privacy: .public)")
        }
        visibleGroups = Set(result.keys)
        for (group, row) in result {
            if rows[group] != row {
                rows[group] = row
                references[group] = time
            }
            checkedAt[group] = time
        }
    }

    func group(for model: String?) -> String {
        selectedGroup ?? model.flatMap(AntigravityUsageAccessibility.modelGroup) ?? "Gemini"
    }

    func snapshot(for group: String, at now: Date) -> (quota: GlowFiveHourQuota?, cached: Bool) {
        guard let checked = checkedAt[group], now.timeIntervalSince(checked) < 900,
              let row = rows[group], let reference = references[group] else { return (nil, false) }
        let quota = GlowFiveHourQuota.antigravity(text: row, group: group, now: reference)
        if let reset = quota?.reset, reset <= now { return (nil, false) }
        return (quota, !visibleGroups.contains(group) || now.timeIntervalSince(checked) >= 10)
    }
}

struct GlowQuotaView: View {
    let client: AgentTool
    let currentModel: String?
    @State private var quota: GlowFiveHourQuota?
    @State private var loadedKey: String?
    private var lookupKey: String { "\(client.rawValue):\(currentModel ?? "")" }
    private var visibleQuota: GlowFiveHourQuota? { loadedKey == lookupKey ? quota : nil }
    let antigravityCache: AntigravityQuotaCache
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { timeline in
            let group = antigravityCache.group(for: currentModel)
            let snapshot = antigravityCache.snapshot(for: group, at: timeline.date)
            let quota = client == .antigravity ? snapshot.quota : visibleQuota
            let cached = client == .antigravity && snapshot.cached
            let reset = quota?.reset
            let expired = reset.map { $0 <= timeline.date } == true
            let percent = expired ? nil : quota?.percent
            HStack(spacing: 5) {
                ZStack {
                    Circle().stroke(.white.opacity(0.10), lineWidth: 1.3)
                    if let percent {
                        Circle().trim(from: 0, to: Double(percent) / 100)
                            .stroke(AngularGradient(colors: [.cyan, Color(red: 0.57, green: 0.49, blue: 1), .cyan],
                                                    center: .center),
                                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .shadow(color: .blue.opacity(0.4), radius: 2)
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: percent)
                    }
                    Text(percent.map { "\($0)%" } ?? "—")
                        .font(.system(size: 7, weight: .semibold, design: .monospaced))
                }
                .frame(width: 21, height: 21)

                VStack(alignment: .leading, spacing: 0) {
                    Text((quota?.group ?? client.displayName) + " · 5 小时")
                        .font(.system(size: 9, weight: .semibold))
                    Text(expired ? "等待额度更新" : resetText(quota, cached: cached, now: timeline.date))
                        .font(.system(size: 8))
                        .foregroundStyle(.white.opacity(0.60))
                }
                .lineLimit(1)
            }
            .foregroundStyle(.white)
            .fixedSize()
            .padding(.leading, 2)
            .padding(.trailing, 5)
            .padding(.vertical, 1)

            .accessibilityElement(children: .combine)
            .help(client == .antigravity ? "来自 Antigravity「设置 → 用量」或模型菜单「查看用量」。按页面倒计时估算重置时间，关闭后标记「上次」，最多保留 15 分钟。" : "数据来自最近的 Codex 用量记录。")
        }
        .task(id: lookupKey) {
            quota = nil
            loadedKey = lookupKey
            guard client == .codex else { return }
            while !Task.isCancelled {
                let value = await Task.detached(priority: .utility) { GlowFiveHourQuota.codex() }.value
                guard !Task.isCancelled else { return }
                quota = value
                do { try await Task.sleep(for: .seconds(20)) } catch { return }
            }
        }
    }

    private func resetText(_ quota: GlowFiveHourQuota?, cached: Bool, now: Date) -> String {
        let prefix = cached ? "上次 · " : ""
        guard let date = quota?.reset else {
            if client == .antigravity {
                if quota == nil { return antigravityCache.unavailable ?? "打开「查看用量」更新" }
                if quota?.percent == 100 { return prefix + "额度已满" }
            }
            return prefix + (quota?.unavailable ?? "重置时间暂无")
        }
        let day = Calendar.current.isDate(date, inSameDayAs: now)
            ? "今天 " : date.formatted(.dateTime.month().day()) + " "
        return prefix + day + date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)) + " 重置"
    }
}
