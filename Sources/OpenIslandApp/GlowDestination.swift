import AppKit
import OpenIslandCore

/// Opening a URL only acknowledges dispatch. Never request extra AX permissions.
struct GlowDestination: Sendable {
    let bundle: String
    let thread: UUID

    init?(id: String, thread: String?, action: String) {
        if action == TerminalJumpService.focusedCodexThread, let thread, let target = UUID(uuidString: thread) {
            bundle = "com.openai.codex"
            self.thread = target
        } else if action == "Activated Antigravity.app.", id.hasPrefix("antigravity:"),
                  let target = UUID(uuidString: String(id.dropFirst("antigravity:".count))) {
            bundle = AntigravityRuntime.desktopBundleIdentifier
            self.thread = target
        } else { return nil }
    }

    func confirm() async -> Bool {
        guard AXIsProcessTrusted() else { return false }
        var pressed = false
        for _ in 0..<6 {
            do { try await Task.sleep(for: .milliseconds(220)) } catch { return false }
            guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == bundle else { continue }
            let ax = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(ax, 0.15)
            func value(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
                var result: CFTypeRef?
                AXUIElementCopyAttributeValue(node, key as CFString, &result)
                return result
            }
            guard let window = value(ax, kAXFocusedWindowAttribute),
                  CFGetTypeID(window) == AXUIElementGetTypeID() else { continue }
            var stack = [window as! AXUIElement]
            let deadline = ProcessInfo.processInfo.systemUptime + 0.16
            var link: AXUIElement?
            while let node = stack.popLast(), !Task.isCancelled, ProcessInfo.processInfo.systemUptime < deadline {
                let role = value(node, kAXRoleAttribute) as? String
                if role == "AXWebArea" || role == "AXLink" {
                    if let url = value(node, kAXURLAttribute) as? URL,
                       UUID(uuidString: url.lastPathComponent) == thread {
                        if role == "AXWebArea" { return true }
                        if bundle == AntigravityRuntime.desktopBundleIdentifier, url.host == "127.0.0.1",
                           url.path.lowercased() == "/c/" + thread.uuidString.lowercased() { link = node }
                    }
                    if role == "AXLink" || bundle == "com.openai.codex" { continue }
                }
                if let children = value(node, kAXChildrenAttribute) as? [AXUIElement] {
                    stack.append(contentsOf: children.prefix(100).reversed())
                }
            }
            if !pressed, let link, !Task.isCancelled, app.isActive {
                pressed = true
                AXUIElementPerformAction(link, kAXPressAction as CFString)
            }
        }
        return false
    }
}
