import SwiftUI
@preconcurrency import MarkdownUI
import OpenIslandCore

private struct NotificationContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct ContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Auto-height container: renders content directly (auto-sizing).
/// When content exceeds maxHeight, wraps in ScrollView at fixed maxHeight.
private struct AutoHeightScrollView<Content: View>: View {
    let maxHeight: CGFloat
    @ViewBuilder let content: () -> Content
    @State private var contentHeight: CGFloat = 0

    private var isScrollable: Bool { contentHeight > maxHeight }

    var body: some View {
        // Always use ScrollView so the content gets unconstrained vertical
        // space for measurement.  Without this, a tight parent window can
        // cap the GeometryReader measurement, making long content appear
        // truncated instead of scrollable.
        ScrollView(.vertical) {
            content()
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: ContentHeightKey.self, value: geo.size.height)
                    }
                )
                .onPreferenceChange(ContentHeightKey.self) { height in
                    if height > 0 { contentHeight = height }
                }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(isScrollable ? .automatic : .hidden)
        .frame(height: contentHeight > 0 ? min(contentHeight, maxHeight) : nil)
    }
}

// MARK: - Row Height Estimation

extension AgentSession {
    /// Estimated row height matching `IslandSessionRow` layout for viewport sizing.
    func estimatedIslandRowHeight(at date: Date) -> CGFloat {
        let presence = islandPresence(at: date)
        // v8 list rows are full-width scan rows, not rounded cards.
        // Base: vertical padding (22) + headline (~17) + divider rounding.
        var height: CGFloat = 40
        guard presence != .inactive else { return height }
        if spotlightPromptLineText != nil { height += 17 }
        if spotlightActivityLineText != nil { height += 20 }
        if let subagents = claudeMetadata?.activeSubagents, !subagents.isEmpty {
            height += 18
            height += CGFloat(subagents.count) * 18  // each subagent row (spacing 4 + text 14)
        }
        if let tasks = claudeMetadata?.activeTasks, !tasks.isEmpty {
            height += 17
            height += CGFloat(tasks.count) * 16  // each task row (spacing 3 + text 13)
        }
        return height
    }
}

// MARK: - Animations

private let openAnimation = Animation.spring(response: 0.42, dampingFraction: 0.8, blendDuration: 0)
private let closeAnimation = Animation.smooth(duration: 0.3)
private let popAnimation = Animation.spring(response: 0.3, dampingFraction: 0.5)
private let openedSurfaceUnmountDelay: TimeInterval = 0.36

private struct ConditionalDrawingGroup: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.drawingGroup()
        } else {
            content
        }
    }
}

// MARK: - Main island view

struct IslandPanelView: View {
    @State private var antigravityQuotaCache = AntigravityQuotaCache()
    private static let headerControlButtonSize: CGFloat = 22
    private static let headerControlSpacing: CGFloat = 8
    private static let headerHorizontalPadding: CGFloat = 18
    private static let headerTopPadding: CGFloat = 2
    private static let notchHeaderHorizontalPadding: CGFloat = 46
    private static let notchLaneSafetyInset: CGFloat = 12
    private static let minimumRightUsageLaneWidth: CGFloat = 58

    var model: AppModel
    private var lang: LanguageManager { model.lang }

    @State private var isHovering = false
    @AppStorage("glow.hideContent") private var hideContent = false
    @State private var extraControls = false
    @State private var showingQuitConfirmation = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var openedForFinish = false
    @State private var keepsOpenedSurfaceMounted = false
    @State private var openedSurfaceMountGeneration: UInt64 = 0

    private var isOpened: Bool {
        model.notchStatus == .opened
    }

    private var usesOpenedVisualState: Bool {
        isOpened
    }

    private var shouldRenderOpenedSurface: Bool {
        usesOpenedVisualState || keepsOpenedSurfaceMounted
    }

    private var isPopping: Bool {
        model.notchStatus == .popping
    }

    /// Single animation selection based on the current notch status.
    private var notchTransitionAnimation: Animation {
        if finishing || (model.notchStatus == .closed && openedForFinish) {
            return reduceMotion ? .linear(duration: 0) : .timingCurve(0.2, 0.93, 0.25, 1.08, duration: 0.52)
        }
        switch model.notchStatus {
        case .opened:  return openAnimation
        case .closed:  return closeAnimation
        case .popping: return popAnimation
        }
    }

    private var targetOverlayScreen: NSScreen? {
        if let targetScreenID = model.overlayPlacementDiagnostics?.targetScreenID,
           let screen = NSScreen.screens.first(where: { OverlayDisplayResolver.screenID(for: $0) == targetScreenID }) {
            return screen
        }

        return NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main
    }

    private var usesNotchAwareOpenedHeader: Bool {
        model.overlayPlacementDiagnostics?.mode == .notch
            || targetOverlayScreen?.safeAreaInsets.top ?? 0 > 0
    }

    /// True when the closed island sits on an external (non-notched) display.
    /// The central black rectangle is otherwise aligned with the physical
    /// notch, so center content is only useful here.
    private var isExternalDisplayPlacement: Bool {
        if let mode = model.overlayPlacementDiagnostics?.mode {
            return mode == .topBar
        }
        // Fallback when diagnostics haven't been populated yet.
        return (targetOverlayScreen?.safeAreaInsets.top ?? 0) == 0
    }

    private var openedHeaderButtonsWidth: CGFloat {
        (Self.headerControlButtonSize * 4) + (Self.headerControlSpacing * 3)
    }

    private var openedHeaderHorizontalPadding: CGFloat {
        usesNotchAwareOpenedHeader ? Self.notchHeaderHorizontalPadding : Self.headerHorizontalPadding
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .top) {
                Color.clear

                notchContent(availableSize: geometry.size)
                    .frame(maxWidth: .infinity, alignment: .top)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .alert(model.lang.t("island.quit.confirmTitle"), isPresented: $showingQuitConfirmation) {
            Button(model.lang.t("island.quit.confirmAction"), role: .destructive) {
                model.quitApplication()
            }
            Button(model.lang.t("settings.general.cancel"), role: .cancel) {}
        } message: {
            Text(model.lang.t("island.quit.confirmMessage"))
        }
        .onAppear {
            syncOpenedSurfaceMount(with: model.notchStatus, immediate: true)
        }
        .onChange(of: finishing) { _, active in
            if isOpened { openedForFinish = active }
        }
        .task {
            while !Task.isCancelled {
                if model.islandUsageDisplay == .compact {
                    let reading = await Task.detached(priority: .utility) { AntigravityUsageAccessibility.read() }.value
                    guard !Task.isCancelled else { return }
                    antigravityQuotaCache.record(reading)
                } else {
                    antigravityQuotaCache = AntigravityQuotaCache()
                }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
        .onChange(of: model.notchStatus) { _, status in
            if status == .closed {
                model.glowHistory = false
                model.glowPicker = false
                model.glowReading = nil
                extraControls = false
            }
            syncOpenedSurfaceMount(with: status)
        }
    }

    @ViewBuilder
    private func notchContent(availableSize: CGSize) -> some View {
        // Window is always at opened size — use opened insets unconditionally.
        let panelShadowHorizontalInset = IslandChromeMetrics.openedShadowHorizontalInset
        let panelShadowBottomInset = IslandChromeMetrics.openedShadowBottomInset
        let layoutWidth = max(0, availableSize.width - (panelShadowHorizontalInset * 2))
        let layoutHeight = max(0, availableSize.height - panelShadowBottomInset)

        let outerHorizontalPadding: CGFloat = 0
        let outerBottomPadding: CGFloat = 0
        let openedWidth = max(0, layoutWidth - outerHorizontalPadding)
        let openedHeight = max(closedNotchHeight, layoutHeight - outerBottomPadding)
        let resolvedClosedPill = closedPill

        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                transitioningSurface(
                    openedWidth: openedWidth,
                    openedHeight: openedHeight,
                    closedPill: resolvedClosedPill
                )

                if shouldRenderOpenedSurface {
                    openedSurfaceContent(width: openedWidth, height: openedHeight)
                        .frame(
                            width: usesOpenedVisualState ? openedWidth : resolvedClosedPill.resolvedWidth,
                            height: usesOpenedVisualState ? openedHeight : closedNotchHeight,
                            alignment: .top
                        )
                        .clipShape(transitionSurfaceShape)
                        .opacity(usesOpenedVisualState ? 1 : 0)
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .offset(y: finishing && !reduceMotion ? -8 : 0))
                                .animation(reduceMotion ? nil : .easeOut(duration: finishing ? 0.42 : 0.18).delay(finishing ? 0.15 : 0.12)),
                            removal: .opacity.animation(.easeOut(duration: 0.12))
                        ))
                        .allowsHitTesting(usesOpenedVisualState)
                }

                if !usesOpenedVisualState {
                    v6ClosedSurface(resolvedClosedPill).transition(.opacity)
                }
                if usesOpenedVisualState && !finishing {
                    GlowEdge(shape: transitionSurfaceShape, mode: model.islandClosedMode, finished: false,
                             showIdle: model.glowCompact && !isNotificationMode)
                        .frame(width: openedWidth, height: openedHeight)
                }
            }
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .scaleEffect(usesOpenedVisualState ? 1 : (isHovering ? IslandChromeMetrics.closedHoverScale : 1), anchor: .top)
        .padding(.horizontal, panelShadowHorizontalInset)
        .padding(.bottom, panelShadowBottomInset)
        .animation(notchTransitionAnimation, value: model.notchStatus)
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.spring(response: 0.38, dampingFraction: 0.8)) {
                isHovering = hovering
            }
        }
        .onTapGesture {
            if model.notchStatus != .opened {
                model.notchOpen(reason: .click)
            }
        }
    }

    private func syncOpenedSurfaceMount(with status: NotchStatus, immediate: Bool = false) {
        openedSurfaceMountGeneration &+= 1
        let generation = openedSurfaceMountGeneration

        switch status {
        case .opened:
            keepsOpenedSurfaceMounted = true
        case .closed, .popping:
            guard !immediate else {
                keepsOpenedSurfaceMounted = false
                return
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + openedSurfaceUnmountDelay) {
                guard openedSurfaceMountGeneration == generation,
                      model.notchStatus != .opened else {
                    return
                }
                keepsOpenedSurfaceMounted = false
            }
        }
    }

    // MARK: - v6 closed surface

    /// Closed island per v6 spec. Renders the flat-top pill with the
    /// UnifiedBars glyph, respecting the user's right-slot / center-label
    /// preferences. AppModel is @Observable so any change to sessions /
    /// preferences re-renders this automatically; UnifiedBars runs its own
    /// TimelineView internally for bar animation.
    private var closedPill: V6ClosedPill {
        let layout: V6ClosedLayout = isExternalDisplayPlacement ? .external : .macbook
        let physicalNotchWidth: CGFloat = targetOverlayScreen?.notchSize.width ?? 180
        return V6ClosedPill(
            mode: model.islandClosedMode,
            label: layout == .external && !hideContent ? model.islandClosedLabel() : nil,
            rightSlot: model.islandClosedRightSlotContent(),
            layout: layout,
            height: closedNotchHeight,
            physicalNotchWidth: layout == .macbook ? physicalNotchWidth : 0,
            minWidth: 70,
            background: .black
        )
    }

    @ViewBuilder
    private func v6ClosedSurface(_ pill: V6ClosedPill) -> some View {
        pill
        .overlay {
            if !usesOpenedVisualState {
                GlowEdge(shape: V6ClosedPillShape(), mode: model.islandClosedMode, finished: false)
                V6ClosedPillShape().stroke(Color(red: 1, green: 0.48, blue: 0.42), lineWidth: 2)
                    .keyframeAnimator(initialValue: 0.0, trigger: model.glowInterruption) { view, opacity in
                        view.opacity(opacity)
                    } keyframes: { _ in
                        LinearKeyframe(0.95, duration: 0.2)
                        LinearKeyframe(0.0, duration: 1.2)
                    }
                    .allowsHitTesting(false)
            }
        }
        .scaleEffect(isPopping ? 1.04 : 1, anchor: .top)
        .animation(popAnimation, value: isPopping)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("展开微光岛，" + model.glowSignal().label)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.notchOpen(reason: .click) }
    }

    // MARK: - Opened surface

    @ViewBuilder
    private func transitioningSurface(
        openedWidth: CGFloat,
        openedHeight: CGFloat,
        closedPill: V6ClosedPill
    ) -> some View {
        let shape = transitionSurfaceShape
        let animateWidth = !reduceMotion && (finishing || (!isOpened && openedForFinish))
        shape
            .fill(LinearGradient(colors: [.black, finishing ? .black : model.islandBackgroundStyle.color], startPoint: .top, endPoint: .bottom))
            .overlay {
                if finishing {
                    shape.fill(EllipticalGradient(colors: [model.finishTint.opacity(0.12), .clear],
                                                  center: UnitPoint(x: 0.14, y: 1), startRadiusFraction: 0, endRadiusFraction: 0.82))
                    GlowEdge(shape: shape, mode: model.islandClosedMode, finished: true,
                             finishTint: model.finishTint, sweepTint: model.sweepTint)
                        .id(actionableSessionID)
                } else {
                    shape.stroke(
                        Color.white.opacity(usesOpenedVisualState ? model.islandBackgroundStyle.openedEdgeStrokeOpacity : 0),
                        lineWidth: 1
                    )
                }
            }
            .clipShape(shape)
            .frame(height: usesOpenedVisualState ? openedHeight : closedNotchHeight)
            .animation(notchTransitionAnimation, value: usesOpenedVisualState)
            .frame(width: usesOpenedVisualState ? openedWidth : closedPill.resolvedWidth)
            .animation(animateWidth ? .timingCurve(0.22, 1, 0.29, 1.09, duration: 0.55) : notchTransitionAnimation,
                       value: usesOpenedVisualState)
            .animation(
                .timingCurve(0.4, 0, 0.2, 1, duration: 0.45),
                value: closedPill.resolvedWidth
            )
    }

    private var transitionSurfaceShape: OpenedIslandSurfaceShape {
        OpenedIslandSurfaceShape(
            topProfile: usesNotchAwareOpenedHeader ? .notch : .topBar,
            topCornerRadius: usesOpenedVisualState ? NotchShape.openedTopRadius : 0,
            bottomCornerRadius: usesOpenedVisualState ? (finishing ? 27 : NotchShape.openedBottomRadius) : closedNotchHeight / 2
        )
    }

    @ViewBuilder
    private func openedSurfaceContent(width openedWidth: CGFloat, height openedHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            Group {
                if finishing {
                    HStack {
                        HStack(spacing: 3) {
                            ForEach(0..<5) { i in Capsule().frame(width: 2, height: i == 1 ? 10 : 4) }
                        }
                        Spacer()
                        let signal = model.glowSignal()
                        if model.surfacedSessions.count > 1 {
                            Button {
                                model.expandNotificationToSessionList(clearExpansion: true)
                            } label: {
                                Group {
                                    if signal.isEmpty { Image(systemName: "list.bullet").font(.system(size: 12)) }
                                    else { GlowSignalView(signal: signal) }
                                }
                                .frame(minWidth: 22, minHeight: 22, alignment: .trailing)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(signal.label + "，显示全部会话")
                        } else if !signal.isEmpty { GlowSignalView(signal: signal) }
                    }
                    .foregroundStyle(model.finishTint)
                    .padding(.horizontal, 32)
                } else { openedHeaderContent }
            }
            .frame(height: closedNotchHeight)

            openedContent
                .frame(width: openedWidth)
                .frame(maxHeight: max(0, openedHeight - closedNotchHeight), alignment: .top)
                .clipped()
        }
        .frame(width: openedWidth, height: openedHeight, alignment: .top)
    }

    // MARK: - Closed state

    private var closedNotchWidth: CGFloat {
        (targetOverlayScreen ?? NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }))?.notchSize.width ?? NSScreen.externalDisplayNotchWidth
    }

    private var closedNotchHeight: CGFloat {
        (targetOverlayScreen ?? NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }))?.islandClosedHeight ?? 24
    }

    @ViewBuilder
    private var openedHeaderContent: some View {
        if model.glowCompact {
            HStack {
                if model.islandUsageDisplay == .compact {
                    let activeModel = model.glowClientSessions
                        .filter { $0.phase == .running }
                        .max { $0.updatedAt < $1.updatedAt }?.antigravityMetadata?.modelName
                    GlowQuotaView(client: model.glowClient, currentModel: activeModel, antigravityCache: antigravityQuotaCache)
                } else {
                    UnifiedBars(mode: model.islandClosedMode, tint: Color(red: 0.66, green: 0.8, blue: 1))
                }
                Spacer()
                let signal = model.glowSignal(filtered: !isNotificationMode)
                if !signal.isEmpty { GlowSignalView(signal: signal) }
            }
            .padding(.horizontal, 37)
        } else if usesNotchAwareOpenedHeader {
            GeometryReader { geometry in
                let providers = openedUsageProviders
                let providerGroups = splitUsageProviders(providers)
                let metrics = openedHeaderMetrics(for: geometry.size.width)

                HStack(spacing: 0) {
                    usageLaneView(providerGroups.left, alignment: .leading)
                        .frame(width: metrics.leftUsageWidth, alignment: .leading)

                    Color.clear
                        .frame(width: metrics.centerGapWidth)

                    HStack(spacing: Self.headerControlSpacing) {
                        if metrics.rightUsageWidth > 0, !providerGroups.right.isEmpty {
                            usageLaneView(providerGroups.right, alignment: .trailing)
                                .frame(width: metrics.rightUsageWidth, alignment: .trailing)
                        }
                        openedHeaderButtons
                    }
                    .frame(width: metrics.rightLaneWidth, alignment: .trailing)
                }
                .padding(.horizontal, openedHeaderHorizontalPadding)
                .padding(.top, Self.headerTopPadding)
            }
        } else {
            HStack(spacing: 12) {
                openedUsageSummary
                    .frame(maxWidth: .infinity, alignment: .leading)

                openedHeaderButtons
            }
            .padding(.leading, openedHeaderHorizontalPadding)
            .padding(.trailing, openedHeaderHorizontalPadding)
            .padding(.top, Self.headerTopPadding)
        }
    }

    private var openedHeaderButtons: some View {
        HStack(spacing: Self.headerControlSpacing) {
            headerIconButton(systemName: hideContent ? "eye.slash" : "eye",
                             tint: .white.opacity(0.72), accessibilityLabel: hideContent ? "显示会话内容" : "隐藏会话内容") {
                hideContent.toggle()
            }
            headerIconButton(
                systemName: model.isSoundMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                tint: model.isSoundMuted ? .orange.opacity(0.92) : .white.opacity(0.62)
            ) {
                model.toggleSoundMuted()
            }

            headerIconButton(systemName: "gearshape.fill", tint: .white.opacity(0.62)) {
                model.showSettings()
            }

            headerIconButton(
                systemName: "power",
                tint: .white.opacity(0.62),
                accessibilityLabel: model.lang.t("island.quit.confirmTitle")
            ) {
                showingQuitConfirmation = true
            }
        }
    }

    private func headerIconButton(
        systemName: String,
        tint: Color,
        accessibilityLabel: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: Self.headerControlButtonSize, height: Self.headerControlButtonSize)
                .background(.white.opacity(0.08), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel ?? systemName)
    }

    private var openedContent: some View {
        VStack(spacing: 8) {
            if !model.hasAnyInstalledAgent {
                installHooksHint
                    .padding(.horizontal, 18)
                    .padding(.top, 8)
            }

            if model.shouldShowSessionBootstrapPlaceholder {
                sessionBootstrapPlaceholder
                    .padding(.horizontal, 18)
                    .padding(.top, 8)
            } else if model.surfacedSessions.isEmpty {
                emptyState
                    .padding(.horizontal, 18)
                    .padding(.top, 8)
            } else {
                sessionList
            }
        }
        .padding(.bottom, 0)
    }

    /// Persistent hint at the top of the expanded island while no agent
    /// hooks are installed. Decoupled from session presence — process
    /// discovery routinely surfaces sessions even on a freshly cleaned
    /// install, so the empty-state branch alone never reaches users who
    /// already run an agent.
    private var installHooksHint: some View {
        Button {
            model.showOnboarding()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text(model.lang.t("island.hint.installHooks"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.4))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.accentColor.opacity(0.14))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color.accentColor.opacity(0.35), lineWidth: 0.5)
                    )
            )
        }
        .buttonStyle(.plain)
    }

    private var sessionBootstrapPlaceholder: some View {
        VStack(spacing: 12) {
            Spacer()
            ProgressView()
                .progressViewStyle(.circular)
                .tint(.white.opacity(0.7))
                .scaleEffect(0.8)
            Text(model.lang.t("island.checkingTerminals"))
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white.opacity(0.58))
            Text(model.lang.t("island.terminalOwnership"))
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.28))
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            Text(model.lang.t("island.noTerminals"))
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white.opacity(0.4))
            Text(model.recentSessions.isEmpty
                ? model.lang.t("island.startAgent")
                : model.lang.t("island.recentSessions"))
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.25))
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var actionableSessionID: String? {
        model.islandSurface.sessionID
    }

    /// Whether the panel was opened by a notification (show only actionable session + footer).
    private var finishing: Bool {
        isNotificationMode && model.activeIslandCardSession?.phase == .completed && model.glowCompact
    }

    private var isNotificationMode: Bool {
        model.notchOpenReason == .notification && actionableSessionID != nil
    }

    private static let maxSessionListHeight: CGFloat = 560

    private var sessionListSideInset: CGFloat {
        usesNotchAwareOpenedHeader ? 37 : 20
    }

    private var sessionList: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let referenceDate = context.date

            if isNotificationMode {
                // Notification mode: NO ScrollView — content sizes naturally
                sessionListContent(referenceDate: referenceDate)
                    .padding(.vertical, 2)
                    .onHover { hovering in
                        if hovering {
                            model.notePointerInsideIslandSurface()
                        } else {
                            model.handlePointerExitedIslandSurface()
                        }
                    }
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(
                                key: NotificationContentHeightKey.self,
                                value: geo.size.height
                            )
                        }
                    )
                    .onPreferenceChange(NotificationContentHeightKey.self) { height in
                        if height > 0 {
                            model.measuredNotificationContentHeight = height
                        }
                    }
            } else {
                VStack(spacing: 0) {
                    if model.glowCompact { clientTabs }
                    sessionPanelHeader(referenceDate: referenceDate)

                    ScrollView(.vertical) {
                        if model.glowCompact && model.islandListSessions.isEmpty {
                            Text("此项目暂无运行中或待查看的任务")
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity).padding(.vertical, 14)
                        }
                        sessionRowsContent(referenceDate: referenceDate)
                    }
                    .id(model.glowClient.rawValue + ":" + (model.glowSelected ?? ""))
                    .scrollIndicators(.hidden)
                    .scrollBounceBehavior(.basedOnSize)

                    if model.glowCompact && model.glowHistoryCount > 0 {
                        Button {
                            model.glowHistory.toggle()
                        } label: {
                            HStack(spacing: 7) {
                                Text(model.glowHistory ? "收起历史" :
                                     (model.glowShowsRecent ? "更早记录" : "最近完成") + " · \(model.glowHistoryCount)")
                                Image(systemName: model.glowHistory ? "chevron.up" : "chevron.down")
                            }
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.72))
                            .frame(maxWidth: .infinity).frame(height: 42)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .overlay(alignment: .top) { Divider().padding(.horizontal, sessionListSideInset) }
                    } else { sessionPanelFooter }
                    if let id = model.completionBanner, let turn = model.inbox.rows[id]?.first,
                       let target = model.surfacedSessions.first(where: { $0.id == id }) {
                        HStack(spacing: 12) {
                            GlowFinish(tint: model.finishTint, rays: model.glowRemaining > 0, listRow: true)
                            VStack(alignment: .leading, spacing: 4) {
                                let prompt = hideContent ? nil : target.glowCompletionPrompt
                                let status = model.glowResults.gold ? " · 全部已完成" : " · 已完成"
                                Text(verbatim: target.tool.displayName + status + (prompt.map { " · " + $0 } ?? ""))
                                    .font(.system(size: 13, weight: .medium)).foregroundStyle(model.finishTint).lineLimit(1)
                                if !hideContent {
                                    Text(verbatim: turn.excerpt ?? target.spotlightWorkspaceName)
                                        .font(.system(size: 12)).lineLimit(2)
                                }
                            }
                            Spacer()
                        }
                        .padding(14).background(.black, in: RoundedRectangle(cornerRadius: 18))
                        .overlay(RoundedRectangle(cornerRadius: 18).stroke(model.finishTint.opacity(0.35)))
                        .padding(.horizontal, sessionListSideInset).padding(.bottom, 6)
                        .contentShape(Rectangle()).onTapGesture { model.jumpToSession(target) }.id(turn.id)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                .animation(.easeInOut(duration: 0.25), value: model.completionBanner)
                .overlay(alignment: .topLeading) {
                    if model.glowCompact && model.glowPicker {
                        ZStack(alignment: .topLeading) {
                            Color.clear.contentShape(Rectangle()).onTapGesture { model.glowPicker = false }
                            glowProjectPicker.padding(.leading, sessionListSideInset - 7).padding(.top, 78)
                        }
                    }
                }
                .onChange(of: hideContent) { _, hidden in
                    if hidden { model.glowReading = nil }
                }
                .padding(.vertical, 2)
            }
        }
    }

    @ViewBuilder
    private func sessionListContent(referenceDate: Date) -> some View {
        VStack(spacing: 0) {
            if !isNotificationMode {
                sessionPanelHeader(referenceDate: referenceDate)
            }

            if isNotificationMode, let session = model.activeIslandCardSession {
                IslandSessionRow(model: model,
                    session: session,
                    referenceDate: referenceDate,
                    stateIndicator: model.islandSessionStateIndicator,
                    completedStaleThreshold: model.completedStaleThreshold.seconds,
                    isActionable: true,
                    observedSince: model.observedRunningSince[session.id],
                    useDrawingGroup: model.notchStatus == .opened,
                    isInteractive: model.notchStatus == .opened,
                    presentation: .notification,
                    sideInset: sessionListSideInset,
                    lang: model.lang,
                    onApprove: { model.approvePermission(for: session.id, action: $0) },
                    onAnswer: { model.answerQuestion(for: session.id, answer: $0) },
                    onReply: TerminalTextSender.canReply(to: session, enabled: model.completionReplyEnabled)
                        ? { model.replyToSession(session, text: $0) } : nil,
                    onJump: { model.jumpToSession(session) }
                )
                .id(notificationCardIdentity(for: session))

                if model.allSessions.count > 1 && !finishing {
                    Button {
                        let isCompletion = session.phase == .completed
                        model.expandNotificationToSessionList(clearExpansion: isCompletion)
                    } label: {
                        Text(model.lang.t("island.showAll", model.allSessions.count))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.36))
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.horizontal, sessionListSideInset)
                            .padding(.top, 6)
                            .padding(.bottom, 2)
                    }
                    .buttonStyle(.plain)
                }
            } else {
                ForEach(model.islandSessionSections) { section in
                    VStack(alignment: .leading, spacing: 0) {
                        if model.islandSessionGroup != .none {
                            sessionSectionHeader(section)
                        }

                        ForEach(section.sessions) { session in
                            IslandSessionRow(model: model,
                                session: session,
                                referenceDate: referenceDate,
                                stateIndicator: model.islandSessionStateIndicator,
                                completedStaleThreshold: model.completedStaleThreshold.seconds,
                                isActionable: session.phase.requiresAttention || session.id == actionableSessionID,
                                observedSince: model.observedRunningSince[session.id],
                                useDrawingGroup: model.notchStatus == .opened,
                                isInteractive: model.notchStatus == .opened,
                                sideInset: sessionListSideInset,
                                lang: model.lang,
                                onApprove: { model.approvePermission(for: session.id, action: $0) },
                                onAnswer: { model.answerQuestion(for: session.id, answer: $0) },
                                onReply: TerminalTextSender.canReply(to: session, enabled: model.completionReplyEnabled)
                                    ? { model.replyToSession(session, text: $0) } : nil,
                                onJump: { model.jumpToSession(session) },
                                onDismiss: session.isRemote ? { model.dismissSession(session.id) } : nil
                            )
                        }
                    }
                }
            }

            if !isNotificationMode {
                sessionPanelFooter
            }
        }
    }

    private func notificationCardIdentity(for session: AgentSession) -> String {
        switch session.phase {
        case .waitingForApproval:
            return "\(session.id)|approval|\(session.permissionRequest?.id.uuidString ?? "none")"
        case .waitingForAnswer:
            return "\(session.id)|question|\(session.questionPrompt?.id.uuidString ?? "none")"
        case .completed:
            return "\(session.id)|completed|\(session.updatedAt.timeIntervalSinceReferenceDate)"
        case .running:
            return "\(session.id)|running"
        }
    }

    private func subagentCard(parent: String, children: [AgentSession]) -> some View {
        let expanded = model.expandedSubagentParent == parent
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                model.expandedSubagentParent = expanded ? nil : parent
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                    Text("子 Agent")
                    Text(children.count.formatted())
                        .monospacedDigit()
                        .padding(.horizontal, 6)
                        .background(.white.opacity(0.10), in: Capsule())
                    Spacer()
                    Text(expanded ? "最近活动优先" : "查看分工").foregroundStyle(.secondary)
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color(red: 0.78, green: 0.88, blue: 1))
                .padding(.horizontal, 12)
                .frame(height: 34)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "已展开" : "已收起")

            if expanded {
                ForEach(Array(children.enumerated()), id: \.element.id) { index, child in
                    let identity = child.codexMetadata?.subagent
                    let name = hideContent ? "子 Agent \(index + 1)" : (identity?.nickname ?? "子 Agent \(index + 1)")
                    let title = !hideContent && identity?.role?.isEmpty == false
                        ? "\(name) · \(identity?.role ?? "")" : name
                    let completed = child.phase == .completed
                    VStack(alignment: .leading, spacing: 0) {
                        Rectangle().fill(.white.opacity(0.07)).frame(height: 1)
                        HStack(spacing: 10) {
                            Image(systemName: completed ? "checkmark.circle" : "circle.dotted")
                                .foregroundStyle(completed ? .mint : .blue.opacity(0.9))
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 7) {
                                    Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                                        .foregroundStyle(.white.opacity(0.94))
                                    if !hideContent { RecordedModelBadge(session: child).layoutPriority(1) }
                                }
                                HStack(spacing: 7) {
                                    Text(child.phase == .completed ? "已完成" : child.phase == .running ? "进行中" : "待处理")
                                        .fixedSize()
                                    if completed, !hideContent, let excerpt = GlowInbox.excerpt(child.codexMetadata?.finalExcerpt) {
                                        Text(verbatim: "· " + excerpt)
                                            .lineLimit(1).truncationMode(.tail)
                                            .help(Text(verbatim: excerpt))
                                    }
                                }
                                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.68))
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 53)
                    }
                }
            }
        }
        .background(.white.opacity(0.025), in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.11)) }
        .padding(.leading, sessionListSideInset + 36)
        .padding(.trailing, sessionListSideInset)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private func sessionRowsContent(referenceDate: Date) -> some View {
        let sections = model.islandSessionSections
        let subagents = model.glowCompact ? model.codexSubagents : [:]
        let recent = Set(sections.flatMap(\.sessions).filter { $0.phase == .completed }
            .sorted { $0.updatedAt > $1.updatedAt }.prefix(3).map(\.id))
        ForEach(sections) { section in
            VStack(alignment: .leading, spacing: 0) {
                if model.islandSessionGroup != .none {
                    sessionSectionHeader(section)
                } else if model.glowCompact && !section.title.isEmpty {
                    Text(section.title).font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.74))
                        .padding(.horizontal, sessionListSideInset)
                        .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                        .overlay(alignment: .top) { Divider().padding(.horizontal, sessionListSideInset) }
                }

                ForEach(section.sessions) { session in
                    IslandSessionRow(model: model,
                        session: session,
                        referenceDate: referenceDate,
                        olderHistory: section.id == "history" && !recent.contains(session.id),
                        stateIndicator: model.islandSessionStateIndicator,
                        completedStaleThreshold: model.completedStaleThreshold.seconds,
                        isActionable: session.phase.requiresAttention || session.id == actionableSessionID,
                        observedSince: model.observedRunningSince[session.id],
                        useDrawingGroup: model.notchStatus == .opened,
                        isInteractive: model.notchStatus == .opened,
                        sideInset: sessionListSideInset,
                        lang: model.lang,
                        onApprove: { model.approvePermission(for: session.id, action: $0) },
                        onAnswer: { model.answerQuestion(for: session.id, answer: $0) },
                        onReply: TerminalTextSender.canReply(to: session, enabled: model.completionReplyEnabled)
                            ? { model.replyToSession(session, text: $0) } : nil,
                        onJump: { model.jumpToSession(session) },
                        onDismiss: session.isRemote ? { model.dismissSession(session.id) } : nil
                    )
                    if let children = subagents[session.id.lowercased()], !children.isEmpty {
                        subagentCard(parent: session.id, children: children)
                    }
                }
            }
        }
    }

    private var glowProjectPicker: some View {
        let keys: [String?] = [nil] + model.glowProjects.map { Optional($0) }
        let labels = keys.map { $0.map { model.glowProjectLabel($0, hidden: hideContent) } ?? "全部项目" }
        let font = NSFont.systemFont(ofSize: 13, weight: .medium)
        let widest = labels.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let rows = VStack(spacing: 0) {
            ForEach(keys, id: \.self) { key in
                let selected = key == model.glowSelected
                let sessions = model.glowClientSessions.filter { key == nil || model.glowProject($0) == key }
                let unread = key != nil && sessions.contains { model.glowResults.pending[$0.id] != nil }
                Button {
                    model.glowPicker = false
                    model.glowFilter = key
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: "checkmark").opacity(selected ? 1 : 0)
                        let label = key.map { model.glowProjectLabel($0, hidden: hideContent) } ?? "全部项目"
                        Text(label)
                            .lineLimit(2).truncationMode(.middle).help(label)
                        Spacer()
                        if unread { GlowDot(size: 5) }
                        Text(String(sessions.count)).monospacedDigit().fixedSize().foregroundStyle(.secondary)
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(selected ? Color(red: 0.72, green: 0.85, blue: 1) : .white.opacity(0.9))
                    .padding(.horizontal, 10).frame(height: 36)
                    .background(.blue.opacity(selected ? 0.17 : 0), in: RoundedRectangle(cornerRadius: 10))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        return Group {
            if keys.count > 5 {
                ScrollView(.vertical, showsIndicators: false) { rows }
            } else {
                rows
            }
        }
        .frame(width: min(360, max(220, ceil(widest) + 116)), height: CGFloat(min(keys.count, 5) * 36))
        .padding(6)
        .background(Color(red: 0.10, green: 0.10, blue: 0.13), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.12)))
        .shadow(color: .black.opacity(0.6), radius: 12, y: 6)
    }

    private var clientTabs: some View {
        HStack(spacing: 12) {
            ForEach([AgentTool.codex, .antigravity], id: \.self) { client in
                let active = model.glowClient == client
                let sessions = model.surfacedSessions.filter { $0.tool == client }
                let tint = client == .codex ? Color(red: 0.65, green: 0.83, blue: 1) : Color(red: 0.79, green: 0.68, blue: 1)
                Button {
                    if !active { withAnimation(.easeInOut(duration: 0.18)) { model.glowClient = client } }
                } label: {
                    HStack(spacing: 7) {
                        Circle().fill(tint).frame(width: 5, height: 5).shadow(color: tint, radius: 5)
                        Text(client == .codex ? "Codex" : "Antigravity").font(.system(size: 14, weight: .medium))
                        VStack(spacing: 4) {
                            if sessions.contains(where: { model.glowResults.pending[$0.id] != nil }) { GlowDot() }
                            if sessions.contains(where: { $0.phase.requiresAttention }) {
                                Circle().fill(.orange).frame(width: 5, height: 5)
                            }
                        }
                    }
                    .foregroundStyle(Color.white.opacity(active ? 1 : 0.62))
                    .frame(maxWidth: .infinity, minHeight: 38).contentShape(Rectangle())
                    .overlay(alignment: .bottom) {
                        LinearGradient(colors: [.clear, tint, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(height: 1).opacity(active ? 1 : 0)
                    }
                }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
            }
        }.padding(.horizontal, sessionListSideInset)
    }

    @ViewBuilder
    private func sessionPanelHeader(referenceDate: Date) -> some View {
        if model.glowCompact {
            HStack(spacing: 9) {
                Circle().fill(Color(red: 0.66, green: 0.8, blue: 1)).frame(width: 6, height: 6)
                    .shadow(color: .blue, radius: 5)
                Button {
                    model.glowPicker.toggle()
                } label: {
                    HStack(spacing: 7) {
                        if model.glowSelected == nil { Text("全部项目").font(.system(size: 14, weight: .medium)) }
                        if let key = model.glowSelected {
                            Text(model.glowProjectLabel(key, hidden: hideContent))
                                .font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                                .foregroundStyle(Color(red: 0.68, green: 0.82, blue: 1))
                        }
                        Image(systemName: "chevron.down").font(.system(size: 11, weight: .medium))
                            .rotationEffect(.degrees(model.glowPicker ? 180 : 0))
                    }.frame(minHeight: 30).contentShape(Rectangle())
                }.buttonStyle(.plain)
                Spacer()
                if model.glowCompact {
                    if extraControls {
                        openedHeaderButtons
                    } else {
                        headerIconButton(systemName: hideContent ? "eye.slash" : "eye",
                                         tint: .white.opacity(0.78),
                                         accessibilityLabel: hideContent ? "显示会话内容" : "隐藏会话内容") { hideContent.toggle() }
                    }
                    headerIconButton(systemName: extraControls ? "chevron.right" : "ellipsis",
                                     tint: .white.opacity(0.65),
                                     accessibilityLabel: extraControls ? "收起控制" : "更多控制") {
                        withAnimation(.easeOut(duration: 0.16)) { extraControls.toggle() }
                    }
                }
            }
            .padding(.horizontal, sessionListSideInset)
            .frame(height: 43)
        } else {
            fullPanelHeader(referenceDate: referenceDate)
        }
    }

    private func fullPanelHeader(referenceDate: Date) -> some View {
        let overview = sessionOverviewItems(referenceDate: referenceDate)

        return HStack(spacing: 8) {
            Text(lang.t("island.sessionList.title").uppercased())
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .tracking(1.4)
                .foregroundStyle(V6Palette.paper.opacity(0.55))

            ViewThatFits(in: .horizontal) {
                sessionOverviewView(overview, compact: false)
                sessionOverviewView(overview, compact: true)
            }

            Spacer(minLength: 0)
        }
        .padding(.leading, sessionListSideInset)
        .padding(.trailing, sessionListSideInset)
        .frame(height: 36)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(.white.opacity(0.055))
                .frame(height: 1)
        }
    }

    private var sessionPanelFooter: some View {
        Color.clear
            .frame(height: 10)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(.white.opacity(0.055))
                .frame(height: 1)
        }
    }

    private func sessionOverviewItems(referenceDate: Date) -> [SessionOverviewItem] {
        let sessions = model.islandListSessions
        guard !sessions.isEmpty else { return [] }

        let threshold = model.completedStaleThreshold.seconds
        let waiting = sessions.filter(\.phase.requiresAttention).count
        let running = sessions.filter { $0.phase == .running }.count
        let done = sessions.filter {
            $0.phase == .completed
                && !isIdleSessionOverviewItem($0, referenceDate: referenceDate, threshold: threshold)
        }.count
        let idle = sessions.filter {
            isIdleSessionOverviewItem($0, referenceDate: referenceDate, threshold: threshold)
        }.count

        return [
            SessionOverviewItem(id: "total", title: lang.t("island.sessionOverview.total"), compactTitle: "", count: sessions.count, tint: nil),
            SessionOverviewItem(id: "waiting", title: lang.t("island.sessionOverview.waiting"), compactTitle: lang.t("island.sessionOverview.waitingCompact"), count: waiting, tint: IslandDesignPalette.Status.waitingAggregate),
            SessionOverviewItem(id: "running", title: lang.t("island.sessionOverview.running"), compactTitle: lang.t("island.sessionOverview.runningCompact"), count: running, tint: IslandDesignPalette.Status.running),
            SessionOverviewItem(id: "done", title: lang.t("island.sessionOverview.done"), compactTitle: lang.t("island.sessionOverview.done"), count: done, tint: IslandDesignPalette.Status.completed),
            SessionOverviewItem(id: "idle", title: lang.t("island.sessionOverview.idle"), compactTitle: lang.t("island.sessionOverview.idle"), count: idle, tint: IslandDesignPalette.Status.idle),
        ].filter { $0.id == "total" || $0.count > 0 }
    }

    private func isIdleSessionOverviewItem(
        _ session: AgentSession,
        referenceDate: Date,
        threshold: TimeInterval
    ) -> Bool {
        guard session.phase == .completed else { return false }
        return session.isStaleCompletedForIsland(at: referenceDate, threshold: threshold)
            || session.islandPresence(at: referenceDate) == .inactive
    }

    private func sessionOverviewView(_ items: [SessionOverviewItem], compact: Bool) -> some View {
        HStack(spacing: compact ? 7 : 9) {
            ForEach(items) { item in
                sessionOverviewMetric(item, compact: compact)
            }
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func sessionOverviewMetric(_ item: SessionOverviewItem, compact: Bool) -> some View {
        HStack(spacing: 4) {
            if let tint = item.tint {
                Circle()
                    .fill(tint)
                    .frame(width: 5.5, height: 5.5)
            }

            Text(sessionOverviewMetricTitle(item, compact: compact))
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(item.tint == nil ? V6Palette.paper.opacity(0.34) : V6Palette.paper.opacity(0.48))
        }
    }

    private func sessionOverviewMetricTitle(_ item: SessionOverviewItem, compact: Bool) -> String {
        if item.id == "total" {
            return compact ? "\(item.count)" : "\(item.count) \(item.title)"
        }

        return "\(item.count) \(compact ? item.compactTitle : item.title)"
    }

    private func sessionSectionHeader(_ section: IslandSessionSection) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(sectionTint(for: section))
                .frame(width: 7, height: 7)
            Text(sessionSectionTitle(for: section).uppercased())
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .tracking(0.4)
                .foregroundStyle(sectionLabelColor(for: section))
            Text("\(section.sessions.count)")
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(V6Palette.paper.opacity(0.4))
            Spacer(minLength: 0)
        }
        .padding(.leading, sessionListSideInset)
        .padding(.trailing, sessionListSideInset)
        .padding(.top, 10)
        .padding(.bottom, 7)
        .background(Color.white.opacity(0.008))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(.white.opacity(0.055))
                .frame(height: 1)
        }
    }

    private func sectionTint(for section: IslandSessionSection) -> Color {
        guard let first = section.sessions.first else { return IslandDesignPalette.Status.idle }
        if section.id == "state-idle" { return IslandDesignPalette.Status.idle }
        return IslandDesignPalette.Status.tint(for: first.phase)
    }

    private func sessionSectionTitle(for section: IslandSessionSection) -> String {
        if section.title.hasPrefix("island.") {
            return lang.t(section.title)
        }
        return section.title
    }

    private func sectionLabelColor(for section: IslandSessionSection) -> Color {
        switch section.id {
        case "state-approval":
            return IslandDesignPalette.Status.waitingForApproval.opacity(0.86)
        case "state-answer":
            return IslandDesignPalette.Status.waitingForAnswer.opacity(0.86)
        default:
            return V6Palette.paper.opacity(0.7)
        }
    }

    // MARK: - Helpers

    @ViewBuilder
    private var openedUsageSummary: some View {
        let providers = openedUsageProviders

        if providers.isEmpty == false {
            adaptiveUsageSummaryView(providers)
        } else {
            Color.clear
        }
    }

    /// Renders the usage chips at the richest layout that fits the available
    /// width, shedding detail one step at a time: reset countdowns first, then
    /// the secondary windows, with the provider title abbreviated at each step
    /// before anything is dropped.
    @ViewBuilder
    private func adaptiveUsageSummaryView(
        _ providers: [UsageProviderPresentation]
    ) -> some View {
        // Re-render on a slow cadence so the reset countdowns stay honest
        // while the panel is held open.
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            usageSummaryLadder(providers)
        }
    }

    @ViewBuilder
    private func usageSummaryLadder(
        _ providers: [UsageProviderPresentation]
    ) -> some View {
        ViewThatFits(in: .horizontal) {
            compactUsageSummaryView(providers, layout: .init(usesShortTitle: false, showsAllWindows: true, showsRemaining: true))
            compactUsageSummaryView(providers, layout: .init(usesShortTitle: true, showsAllWindows: true, showsRemaining: true))
            compactUsageSummaryView(providers, layout: .init(usesShortTitle: false, showsAllWindows: true, showsRemaining: false))
            compactUsageSummaryView(providers, layout: .init(usesShortTitle: true, showsAllWindows: true, showsRemaining: false))
            compactUsageSummaryView(providers, layout: .init(usesShortTitle: false, showsAllWindows: false, showsRemaining: false))
            compactUsageSummaryView(providers, layout: .init(usesShortTitle: true, showsAllWindows: false, showsRemaining: false))
        }
    }

    private var openedUsageProviders: [UsageProviderPresentation] {
        guard model.islandUsageDisplay == .compact else {
            return []
        }

        var providers: [UsageProviderPresentation] = []

        if let snapshot = model.claudeUsageSnapshot,
           snapshot.isEmpty == false {
            var windows: [UsageWindowPresentation] = []

            if let fiveHour = snapshot.fiveHour {
                windows.append(
                    UsageWindowPresentation(
                        id: "claude-5h",
                        label: "5h",
                        usedPercentage: fiveHour.usedPercentage,
                        resetsAt: fiveHour.resetsAt
                    )
                )
            }

            if let sevenDay = snapshot.sevenDay {
                windows.append(
                    UsageWindowPresentation(
                        id: "claude-7d",
                        label: "7d",
                        usedPercentage: sevenDay.usedPercentage,
                        resetsAt: sevenDay.resetsAt
                    )
                )
            }

            if windows.isEmpty == false {
                providers.append(
                    UsageProviderPresentation(
                        id: "claude",
                        title: "Claude",
                        windows: windows
                    )
                )
            }
        }

        if model.showCodexUsage,
           let snapshot = model.codexUsageSnapshot,
           snapshot.isEmpty == false {
            let windows = snapshot.windows.map { window in
                UsageWindowPresentation(
                    id: "codex-\(window.key)",
                    label: window.label,
                    usedPercentage: window.usedPercentage,
                    resetsAt: window.resetsAt
                )
            }

            if windows.isEmpty == false {
                providers.append(
                    UsageProviderPresentation(
                        id: "codex",
                        title: "Codex",
                        windows: windows
                    )
                )
            }
        }

        return providers
    }

    private func splitUsageProviders(
        _ providers: [UsageProviderPresentation]
    ) -> (left: [UsageProviderPresentation], right: [UsageProviderPresentation]) {
        switch providers.count {
        case 0:
            return ([], [])
        case 1:
            return ([providers[0]], [])
        case 2:
            return ([providers[0]], [providers[1]])
        default:
            let splitIndex = Int(ceil(Double(providers.count) / 2.0))
            return (
                Array(providers.prefix(splitIndex)),
                Array(providers.dropFirst(splitIndex))
            )
        }
    }

    @ViewBuilder
    private func usageLaneView(
        _ providers: [UsageProviderPresentation],
        alignment: Alignment
    ) -> some View {
        if providers.isEmpty {
            Color.clear
                .frame(maxWidth: .infinity)
        } else {
            adaptiveUsageSummaryView(providers)
                .frame(maxWidth: .infinity, alignment: alignment)
        }
    }

    private func openedHeaderMetrics(for totalWidth: CGFloat) -> OpenedHeaderMetrics {
        let horizontalPadding = openedHeaderHorizontalPadding
        let contentWidth = max(0, totalWidth - (horizontalPadding * 2))
        guard usesNotchAwareOpenedHeader,
              let screen = targetOverlayScreen else {
            let rightLaneWidth = min(contentWidth, openedHeaderButtonsWidth + (contentWidth / 2))
            let leftUsageWidth = max(0, contentWidth - rightLaneWidth)
            return OpenedHeaderMetrics(
                leftUsageWidth: leftUsageWidth,
                centerGapWidth: 0,
                rightUsageWidth: max(0, rightLaneWidth - openedHeaderButtonsWidth - Self.headerControlSpacing),
                rightLaneWidth: rightLaneWidth
            )
        }

        let panelMinX = screen.frame.midX - (totalWidth / 2)
        let panelMaxX = panelMinX + totalWidth
        let contentMinX = panelMinX + horizontalPadding
        let contentMaxX = panelMaxX - horizontalPadding

        let fallbackNotchHalfWidth = screen.notchSize.width / 2
        let notchLeftEdge = screen.frame.midX - fallbackNotchHalfWidth
        let notchRightEdge = screen.frame.midX + fallbackNotchHalfWidth
        let leftVisibleMaxX = screen.auxiliaryTopLeftArea?.maxX ?? notchLeftEdge
        let rightVisibleMinX = screen.auxiliaryTopRightArea?.minX ?? notchRightEdge

        let rawLeftWidth = max(0, min(contentMaxX, leftVisibleMaxX) - contentMinX)
        let rawRightWidth = max(0, contentMaxX - max(contentMinX, rightVisibleMinX))

        let leftUsageWidth = max(0, rawLeftWidth - Self.notchLaneSafetyInset)
        let rightAvailableWidth = max(0, rawRightWidth - Self.notchLaneSafetyInset)
        let proposedRightUsageWidth = max(
            0,
            rightAvailableWidth - openedHeaderButtonsWidth - Self.headerControlSpacing
        )
        let rightUsageWidth = proposedRightUsageWidth >= Self.minimumRightUsageLaneWidth
            ? proposedRightUsageWidth
            : 0
        let rightLaneWidth = min(
            contentWidth,
            openedHeaderButtonsWidth
                + (rightUsageWidth > 0 ? Self.headerControlSpacing + rightUsageWidth : 0)
        )
        let centerGapWidth = max(0, contentWidth - leftUsageWidth - rightLaneWidth)

        return OpenedHeaderMetrics(
            leftUsageWidth: leftUsageWidth,
            centerGapWidth: centerGapWidth,
            rightUsageWidth: rightUsageWidth,
            rightLaneWidth: rightLaneWidth
        )
    }

    private func compactUsageSummaryView(
        _ providers: [UsageProviderPresentation],
        layout: UsageChipLayout
    ) -> some View {
        HStack(spacing: 7) {
            ForEach(providers) { provider in
                compactUsageChip(provider, layout: layout)
            }
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func compactUsageChip(
        _ provider: UsageProviderPresentation,
        layout: UsageChipLayout
    ) -> some View {
        let windows = layout.showsAllWindows
            ? provider.windows
            : (provider.peakWindow.map { [$0] } ?? [])

        return HStack(spacing: 6) {
            Text(layout.usesShortTitle ? provider.shortTitle : provider.title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.74))

            ForEach(windows) { window in
                HStack(spacing: 4) {
                    Text(window.label)
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.42))

                    Text("\(window.roundedUsedPercentage)%")
                        .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(usageColor(for: window.usedPercentage))

                    if layout.showsRemaining,
                       let resetsAt = window.resetsAt,
                       let remaining = remainingDurationString(until: resetsAt) {
                        Text("· \(remaining)")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.34))
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.white.opacity(0.055), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(.white.opacity(0.06), lineWidth: 1)
        )
        .help(usageHelpText(for: provider))
    }

    private func usageHelpText(for provider: UsageProviderPresentation) -> String {
        provider.windows.map { window in
            var parts = ["\(window.label) \(window.roundedUsedPercentage)%"]
            if let resetsAt = window.resetsAt,
               let remaining = remainingDurationString(until: resetsAt) {
                parts.append(remaining)
            }
            return parts.joined(separator: " ")
        }
        .joined(separator: " · ")
    }

    private func headerPill(_ title: String, tint: Color) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.white.opacity(0.08), in: Capsule())
    }

    private func usageColor(for percentage: Double) -> Color {
        switch percentage {
        case 90...:
            .red.opacity(0.95)
        case 70..<90:
            .orange.opacity(0.95)
        default:
            .green.opacity(0.95)
        }
    }

    private func remainingDurationString(until date: Date) -> String? {
        let interval = date.timeIntervalSinceNow
        guard interval > 0 else {
            return nil
        }

        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .abbreviated

        if interval >= 86_400 {
            formatter.allowedUnits = [.day]
            formatter.maximumUnitCount = 1
        } else if interval >= 3_600 {
            formatter.allowedUnits = [.hour, .minute]
            formatter.maximumUnitCount = 2
        } else {
            formatter.allowedUnits = [.minute]
            formatter.maximumUnitCount = 1
        }

        return formatter.string(from: interval)
    }
}

/// One rung of the usage-chip detail ladder. `adaptiveUsageSummaryView` walks
/// these from richest to sparsest and renders the first that fits the lane.
private struct UsageChipLayout {
    let usesShortTitle: Bool
    let showsAllWindows: Bool
    let showsRemaining: Bool
}

private struct UsageProviderPresentation: Identifiable {
    let id: String
    let title: String
    let windows: [UsageWindowPresentation]

    var peakWindow: UsageWindowPresentation? {
        windows.max { lhs, rhs in
            lhs.usedPercentage < rhs.usedPercentage
        }
    }

    var peakWindowLabel: String {
        peakWindow?.label ?? ""
    }

    var peakUsedPercentage: Double {
        peakWindow?.usedPercentage ?? 0
    }

    var peakUsagePercentage: Int {
        peakWindow?.roundedUsedPercentage ?? 0
    }

    var shortTitle: String {
        switch id {
        case "claude":
            "Cl"
        case "codex":
            "Cx"
        default:
            String(title.prefix(2))
        }
    }
}

private struct UsageWindowPresentation: Identifiable {
    let id: String
    let label: String
    let usedPercentage: Double
    let resetsAt: Date?

    var roundedUsedPercentage: Int {
        Int(usedPercentage.rounded())
    }
}

private struct OpenedHeaderMetrics {
    let leftUsageWidth: CGFloat
    let centerGapWidth: CGFloat
    let rightUsageWidth: CGFloat
    let rightLaneWidth: CGFloat
}

private struct SessionOverviewItem: Identifiable {
    let id: String
    let title: String
    let compactTitle: String
    let count: Int
    let tint: Color?
}

// MARK: - Session row (opened state)

private enum IslandSessionRowPresentation {
    case list
    case notification
}

private struct IslandSessionRow: View {
    let model: AppModel
    let session: AgentSession
    let referenceDate: Date
    var olderHistory = false
    private var completedRow: Bool {
        presentation == .list && session.phase == .completed && model.glowCompact
    }
    private var readRow: Bool { completedRow && model.glowResults.pending[session.id] == nil }

    var stateIndicator: IslandSessionStateIndicator = .animatedDot
    var completedStaleThreshold: TimeInterval = AgentSession.staleCompletedDisplayThreshold
    var isActionable: Bool = false
    var observedSince: Date?
    var useDrawingGroup: Bool = true
    var isInteractive: Bool = true
    var presentation: IslandSessionRowPresentation = .list
    var sideInset: CGFloat = 16
    var lang: LanguageManager = .shared
    var onApprove: ((ApprovalAction) -> Void)?
    var onAnswer: ((QuestionPromptResponse) -> Void)?
    var onReply: ((String) -> Void)?
    let onJump: () -> Void
    var onDismiss: (() -> Void)?

    @State private var isHighlighted = false
    @AppStorage("glow.hideContent") private var hideContent = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var remainingVisible = false
    @State private var hoveringResult = false
    @State private var detailOverride: Bool?
    @State private var replyText: String = ""

    var body: some View {
        rowBody(referenceDate: referenceDate)
    }

    private func rowBody(referenceDate: Date) -> some View {
        let rawPresence = session.islandPresence(at: referenceDate)
        let isStaleCompleted = session.isStaleCompletedForIsland(
            at: referenceDate,
            threshold: completedStaleThreshold
        )
        let defaultShowsDetail = !isStaleCompleted && session.phase.requiresAttention
        let showsDetail = !hideContent && (detailOverride ?? (defaultShowsDetail || readingResult))
        let presence = isStaleCompleted
            ? .inactive
            : ((showsDetail && rawPresence == .inactive) ? .active : rawPresence)
        return VStack(alignment: .leading, spacing: 0) {
            if finishCard {
                finishSummary(showsDetail: showsDetail)
            } else {
                rowSummary(presence: presence, showsDetail: showsDetail)
            }

            if model.glowCompact && presentation == .list && !hideContent && !rounds.isEmpty && (readingResult || model.glowHover == session.id) {
                roundDetails
                    .task(id: readingResult) { await model.fillUnreadExcerpts(session.id, expanded: readingResult) }
            } else if showsDetail && !(model.glowCompact && session.phase == .completed) {
                rowAuxiliaryDetails(presence: presence)

                if shouldShowEmbeddedDetailBody {
                    embeddedDetailBody
                        .padding(.leading, detailLeadingInset)
                        .padding(.trailing, sideInset)
                        .padding(.bottom, 13)
                }
            }
        }
        .background(rowFillColor(for: presence))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(.white.opacity(finishCard ? 0 : 0.045))
                .frame(height: 1)
        }
        .overlay(alignment: .leading) {
            if showsLeadingStatusBar {
                RoundedRectangle(cornerRadius: 999, style: .continuous)
                    .fill(statusTint(for: presence))
                    .frame(width: 3)
                    .padding(.vertical, showsDetail ? 10 : 8)
                    .padding(.leading, 14)
            }
        }
        .opacity(completedRow ? (olderHistory && !isHighlighted && !showsDetail ? 0.80 : 1) : (isStaleCompleted ? 0.7 : 1))
        .modifier(ConditionalDrawingGroup(enabled: useDrawingGroup && !isActionable && !showsDetail && !model.glowCompact))
        .contentShape(Rectangle())
        .animation(.easeInOut(duration: 0.15), value: isHighlighted)
        .onTapGesture(perform: handlePrimaryTap)
        .task(id: isHighlighted && !hideContent && presentation == .list && !rounds.isEmpty) {
            guard isHighlighted, !hideContent, presentation == .list, !rounds.isEmpty else {
                if model.glowHover == session.id { model.glowHover = nil }
                return
            }
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            withAnimation(.easeInOut(duration: 0.18)) { model.glowHover = session.id }
        }
        .onDisappear { if model.glowHover == session.id { model.glowHover = nil } }
        .contextMenu {
            if rounds.count == 1, let first = rounds.first {
                Button("标记为已读") { model.markViewed(session.id, ids: [first.id]) }
            }
        }
        .onHover { hovering in
            guard isInteractive, allowsRowHoverHighlight || !rounds.isEmpty else { return }
            isHighlighted = hovering
        }
        .onChange(of: isInteractive) { _, interactive in
            if !interactive {
                detailOverride = nil
            }
        }
    }

    private var rounds: [GlowTurn] { model.inbox.rows[session.id] ?? [] }

    private var roundDetails: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(rounds.prefix(readingResult ? rounds.count : 1))) { turn in
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    if readingResult {
                        Text(Date(timeIntervalSince1970: turn.time), style: .time)
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                    Text(verbatim: turn.excerpt ?? "仅标题").lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.8))
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
                .contentShape(Rectangle())
                .contextMenu { Button("标记为已读") { model.markViewed(session.id, ids: [turn.id]) } }
            }
        }.padding(.leading, detailLeadingInset).padding(.trailing, sideInset).padding(.bottom, 10)
    }

    private var finishCard: Bool {
        presentation == .notification && session.phase == .completed && model.glowCompact
    }

    private func finishSummary(showsDetail: Bool) -> some View {
        let remaining = model.glowRemaining
        let title = hideContent ? GlowLayout.header("", id: session.id, hidden: true) : summaryHeadlineText
        let status = model.glowResults.gold && remaining == 0 ? "全部已完成" : "已完成"
        let duration = model.glowDuration[session.id].map { "　·　用时 " + GlowLayout.duration($0) } ?? ""
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 14) {
                GlowFinish(tint: model.finishTint, rays: remaining > 0)
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).help(title)
                    if !hideContent, let excerpt = rounds.first?.excerpt {
                        Text(verbatim: excerpt).lineLimit(2).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.82))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(status + duration).font(.system(size: 12)).foregroundStyle(Color(red: 184/255, green: 185/255, blue: 194/255))
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                if !hideContent { Image(systemName: "chevron.right").foregroundStyle(.secondary) }
            }
            if remaining > 0 {
                Button {
                    model.expandNotificationToSessionList(clearExpansion: true)
                } label: {
                    if let next = model.surfacedSessions.first(where: { $0.phase != .completed }) {
                        let name = hideContent ? GlowLayout.header("", id: next.id, hidden: true) : next.spotlightWorkspaceName
                        let signal = model.glowSignal()
                        let progress = [signal.running > 0 ? "\(signal.running) 项运行中" : nil,
                                        signal.waiting > 0 ? "\(signal.waiting) 项待处理" : nil]
                            .compactMap { $0 }.joined(separator: " · ")
                        Text("\(progress)　·　\(name)")
                            .font(.system(size: 12)).foregroundStyle(Color(red: 193/255, green: 191/255, blue: 210/255))
                            .lineLimit(1).padding(.leading, 5).padding(.vertical, 3)
                    }
                }
                .buttonStyle(.plain)
                .opacity(remainingVisible || reduceMotion ? 1 : 0)
                .offset(y: remainingVisible || reduceMotion ? 0 : -8)
                .task {
                    guard !reduceMotion else { return }
                    do { try await Task.sleep(for: .milliseconds(360)) } catch { return }
                    withAnimation(.easeOut(duration: 0.5)) { remainingVisible = true }
                }
            }
        }
        .padding(.horizontal, 35)
        .padding(.top, 6)
        .padding(.bottom, 12)
    }

    private func rowSummary(presence: IslandSessionPresence, showsDetail: Bool) -> some View {
        HStack(alignment: .center, spacing: 12) {
            if showsLeadingStatusIndicator {
                statusIndicator(for: presence)
                    .frame(width: 38, alignment: .center)
            }

            VStack(alignment: .leading, spacing: 3) {
                let title = presentation == .notification || hideContent
                    ? GlowLayout.header(summaryHeadlineText, id: session.id, hidden: hideContent)
                    : summaryHeadlineText
                Text(title)
                    .help(title)
                    .font(summaryTitleFont)
                    .foregroundStyle(readRow ? Color.white.opacity(isHighlighted ? 1 : 0.85) : titleColor(for: presence))
                    .lineLimit(1)
                    .truncationMode(.tail)

                if !showsDetail || model.glowCompact {
                    HStack(spacing: 7) {
                        Text(compactState)
                            .font(.system(size: 11.5))
                            .foregroundStyle(readRow ? Color(red: 0.88, green: 0.92, blue: 1).opacity(0.55) : .white.opacity(0.63))
                            .fixedSize()
                        if !hideContent { RecordedModelBadge(session: session) }
                    }
                } else if !model.glowCompact, let promptLine = summaryPromptLineText {
                    Text(promptLine)
                        .font(.system(size: 11.2, weight: .medium))
                        .foregroundStyle(summaryPromptColor(for: presence))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: 10)

            HStack(spacing: 6) {
                if !model.glowCompact && presentation != .notification && model.glowResults.pending[session.id] != nil { GlowDot() }
                if rounds.count > 1 { Text("\(rounds.count) 轮").font(.system(size: 11)).foregroundStyle(.mint) }
                if !model.glowCompact && (session.tool != .codex || session.isRemote) { agentBadge }
                if session.isRemote {
                    sideBadge("SSH")
                }
                if !model.glowCompact, session.tool != .codex, presentation != .notification, let terminalBadge = session.spotlightTerminalBadge, !["Codex.app", "ChatGPT.app"].contains(terminalBadge) {
                    sideBadge(terminalBadge)
                }
                Group {
                    if let observedSince, session.phase == .running {
                        TimelineView(.periodic(from: .now, by: 1)) { tick in
                            Text(GlowLayout.elapsed(tick.date.timeIntervalSince(observedSince)))
                        }
                        .help("本次连续监测到的运行时长")
                    } else {
                        Text(session.spotlightAgeBadge == "<1m" ? "刚刚" : session.spotlightAgeBadge)
                    }
                }
                    .font(.system(size: 12, weight: .regular)).monospacedDigit()
                    .foregroundStyle(Color.white.opacity(readRow ? 0.60 : 0.73))
                    .frame(minWidth: 30, alignment: .trailing)
                if !hideContent && (!completedRow || !rounds.isEmpty) {
                    detailToggleButton(isOpen: showsDetail)
                } else if completedRow && !hideContent {
                    Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if let onDismiss {
                    DismissButton(action: onDismiss)
                }
            }
        }
        .padding(.leading, rowLeadingInset)
        .padding(.trailing, sideInset)
        .padding(.top, 15)
        .padding(.bottom, showsDetail ? 8 : 15)
    }

    @ViewBuilder
    private func rowAuxiliaryDetails(presence: IslandSessionPresence) -> some View {
        if !shouldShowEmbeddedDetailBody,
           let activityLine = session.spotlightActivityLineText ?? expandedActivityLineText {
            Text(activityLine)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(activityColor(for: presence).opacity(0.94))
                .lineLimit(2)
                .padding(.leading, detailLeadingInset)
                .padding(.trailing, sideInset)
                .padding(.bottom, 10)
        }

        if let subagents = session.claudeMetadata?.activeSubagents,
           !subagents.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 9, weight: .medium))
                    Text(lang.t("subagents.title", subagents.count))
                        .font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(.cyan.opacity(0.8))

                ForEach(subagents, id: \.agentID) { sub in
                    HStack(spacing: 6) {
                        Circle()
                            .fill(sub.summary != nil
                                ? IslandDesignPalette.Status.completed
                                : IslandDesignPalette.Status.running)
                            .frame(width: 6, height: 6)
                        Text(sub.agentType ?? sub.agentID)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.8))
                            .lineLimit(1)
                        if let desc = sub.taskDescription {
                            Text("(\(desc))")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.white.opacity(0.5))
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if sub.summary != nil {
                            Text(lang.t("subagents.completed"))
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.white.opacity(0.4))
                        } else if let started = sub.startedAt {
                            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                                Text(subagentElapsed(since: started, at: timeline.date))
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.4))
                            }
                        }
                    }
                }
            }
            .padding(.leading, detailLeadingInset)
            .padding(.trailing, sideInset)
            .padding(.bottom, 10)
        }

        if let tasks = session.claudeMetadata?.activeTasks,
           !tasks.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text(taskSummary(tasks))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.45))
                ForEach(tasks) { task in
                    HStack(spacing: 5) {
                        taskStatusIcon(task.status)
                        Text(task.title)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(task.status == .completed
                                ? .white.opacity(0.4)
                                : .white.opacity(0.7))
                            .strikethrough(task.status == .completed)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.leading, detailLeadingInset)
            .padding(.trailing, sideInset)
            .padding(.bottom, 10)
        }
    }

    private var agentBadge: some View {
        let tint = Color(hex: session.tool.brandColorHex) ?? V6Palette.paper
        return Text(agentBadgeTitle)
            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(tint.opacity(notificationChromeOpacity))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tint.opacity(notificationBadgeFillOpacity), in: Capsule())
            .overlay(Capsule().stroke(tint.opacity(notificationBadgeStrokeOpacity), lineWidth: 1))
    }

    private func sideBadge(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
            .foregroundStyle(V6Palette.paper.opacity(presentation == .notification ? 0.52 : 0.7))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.white.opacity(presentation == .notification ? 0.045 : 0.06), in: Capsule())
    }

    private var summaryPromptLineText: String? {
        if presentation == .notification {
            if session.phase == .completed {
                return notificationCompletedPromptLineText
            }
            return session.notificationHeaderPromptLineText
        }

        return session.spotlightPromptLineText ?? expandedPromptLineText
    }

    private var compactState: String {
        switch session.phase {
        case .running:
            switch session.currentToolName?.lowercased() {
            case "js", "exec", "exec_command": return "正在执行"
            case "apply_patch": return "正在编辑"
            default: return session.currentToolName.map { "正在使用 " + $0 } ?? "正在思考"
            }
        case .waitingForApproval: return "等待授权"
        case .waitingForAnswer: return "等待回复"
        case .completed:
            if presentation == .notification {
                if model.glowRemaining > 0 { return "已完成 · 还有 \(model.glowRemaining) 项未完成" }
                return model.glowResults.gold ? "全部任务已完成" : "任务已完成"
            }
            if let stopped = model.stoppedLabels[session.id] { return stopped }
            if model.glowCompact { return model.glowResults.pending[session.id] == nil ? "已查看" : "已完成" }
            if model.glowResults.pending[session.id] != nil { return "已完成 · 待查看" }
            return session.isStaleCompletedForIsland(at: referenceDate, threshold: completedStaleThreshold) ? "空闲" : "已完成"
        }
    }

    private var summaryHeadlineText: String {
        if hideContent { return session.tool.displayName + " · " + String(session.id.suffix(4)) }
        if session.tool == .antigravity {
            let fallback = session.firstSeenAt.formatted(date: .omitted, time: .shortened)
            return session.spotlightWorkspaceName + " · " + (model.desktopTitles[session.id] ?? fallback)
        }
        if presentation == .notification, session.phase == .completed {
            if model.glowCompact, let prompt = session.glowCompletionPrompt {
                let workspace = session.spotlightWorkspaceName
                if workspace == "/" || workspace.isEmpty { return prompt }
                let label = workspace.count > 12 ? String(workspace.prefix(12)) + "…" : workspace
                return label + " · " + prompt
            }
            return notificationWorkspaceHeadlineText
        }

        if presentation != .notification, model.glowCompact, model.glowSelected != nil,
           let prompt = session.spotlightHeadlinePromptText, !prompt.isEmpty { return prompt }
        return session.spotlightHeadlineText
    }

    private var notificationWorkspaceHeadlineText: String {
        let workspace = session.spotlightWorkspaceName.trimmedForNotificationCard
        let title = workspace.isEmpty ? session.tool.displayName : workspace
        guard let branch = session.spotlightWorktreeBranch?.trimmedForNotificationCard,
              !branch.isEmpty else {
            return title
        }

        return "\(title) (\(branch))"
    }

    private var notificationCompletedPromptLineText: String? {
        if let prompt = session.latestUserPromptText?.trimmedForNotificationCard, !prompt.isEmpty {
            return "You: \(prompt)"
        }

        if let prompt = session.initialUserPromptText?.trimmedForNotificationCard, !prompt.isEmpty {
            return "You: \(prompt)"
        }

        return nil
    }

    private var agentBadgeTitle: String {
        switch session.tool {
        case .claudeCode:
            "claude"
        case .geminiCLI:
            "gemini"
        case .qwenCode:
            "qwen"
        case .kimiCLI:
            "kimi"
        default:
            session.tool.shortName.lowercased()
        }
    }

    private var rowLeadingInset: CGFloat {
        if presentation == .notification {
            return sideInset
        }

        return switch stateIndicator {
        case .bar:
            max(28, sideInset)
        case .tint:
            sideInset
        case .animatedDot, .glyph:
            sideInset
        }
    }

    private var detailLeadingInset: CGFloat {
        if presentation == .notification {
            return sideInset
        }

        return switch stateIndicator {
        case .bar:
            max(28, sideInset)
        case .tint:
            sideInset
        case .animatedDot, .glyph:
            sideInset + 30
        }
    }

    private var showsLeadingStatusIndicator: Bool {
        presentation == .list && stateIndicator != .tint && stateIndicator != .bar
    }

    private var showsLeadingStatusBar: Bool {
        presentation == .list && stateIndicator == .bar
    }

    private var summaryTitleFont: Font {
        .system(size: 14, weight: .medium)
    }

    private func summaryPromptColor(for presence: IslandSessionPresence) -> Color {
        if presentation == .notification {
            return V6Palette.paper.opacity(session.phase == .completed ? 0.38 : 0.46)
        }

        return V6Palette.paper.opacity(presence == .inactive ? 0.34 : 0.52)
    }

    private var notificationChromeOpacity: Double {
        presentation == .notification ? 0.82 : 1
    }

    private var notificationBadgeFillOpacity: Double {
        presentation == .notification ? 0.08 : 0.13
    }

    private var notificationBadgeStrokeOpacity: Double {
        presentation == .notification ? 0.24 : 0.35
    }

    private func titleColor(for presence: IslandSessionPresence) -> Color {
        if stateIndicator == .tint && presence != .inactive {
            return statusTint(for: presence)
        }

        if presentation == .notification, session.phase == .completed {
            return .white.opacity(0.78)
        }

        return headlineColor(for: presence)
    }

    private var actionableBorderColor: Color {
        if isActionable {
            return actionableStatusTint.opacity(isHighlighted ? 0.45 : 0.28)
        }
        return isHighlighted ? .white.opacity(0.24) : .white.opacity(0.04)
    }

    private var actionableStatusTint: Color {
        IslandDesignPalette.Status.tint(for: session.phase)
    }

    @ViewBuilder
    private var actionableBody: some View {
        switch session.phase {
        case .waitingForApproval:
            approvalActionBody
        case .waitingForAnswer:
            questionActionBody
        case .completed:
            completionActionBody
        case .running:
            EmptyView()
        }
    }

    private var readingResult: Bool {
        presentation != .notification && model.glowReading == session.id
    }

    private var shouldShowEmbeddedDetailBody: Bool {
        if session.phase.requiresAttention {
            return true
        }
        if session.phase == .completed {
            return (isActionable || readingResult || (session.tool == .codex && detailOverride == true)) && completionHasExpandedBody
        }
        return session.phase == .running && runningDetailText != nil
    }

    private var completionHasExpandedBody: Bool {
        !completionMessageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || onReply != nil
    }

    @ViewBuilder
    private var embeddedDetailBody: some View {
        switch session.phase {
        case .waitingForApproval, .waitingForAnswer, .completed:
            actionableBody
        case .running:
            runningDetailBody
        }
    }

    private var runningDetailBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let runningDetailText {
                Text(runningDetailText)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.82))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.white.opacity(0.045))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(.white.opacity(0.06))
                    )
            }
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Approval action area

    private var approvalActionBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(lang.t("approval.toolPermissionRequested"))
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(V6Palette.paper.opacity(0.86))

            VStack(alignment: .leading, spacing: 8) {
                Text(commandPreviewText)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(V6Palette.paper.opacity(0.78))
                    .fixedSize(horizontal: false, vertical: true)

                if let path = session.permissionRequest?.affectedPath.trimmedForNotificationCard,
                   !path.isEmpty {
                    Text(path)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(V6Palette.paper.opacity(0.42))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.white.opacity(0.045))
            )

            HStack(spacing: 8) {
                Button(session.permissionRequest?.secondaryActionTitle ?? lang.t("approval.deny")) { onApprove?(.deny) }
                    .buttonStyle(IslandActionButtonStyle(kind: .secondary, expands: true))
                Button(session.permissionRequest?.primaryActionTitle ?? lang.t("approval.allowOnce")) { onApprove?(.allowOnce) }
                    .buttonStyle(IslandActionButtonStyle(kind: .warning, expands: true))
                if let toolName = session.permissionRequest?.toolName {
                    Button(lang.t("approval.alwaysAllow", toolName)) {
                        let rule = ClaudePermissionRuleValue(toolName: toolName)
                        let update = ClaudePermissionUpdate.addRules(
                            destination: .session,
                            rules: [rule],
                            behavior: .allow
                        )
                        onApprove?(.allowWithUpdates([update]))
                    }
                    .buttonStyle(IslandActionButtonStyle(kind: .primary, expands: true))
                }
            }
        }
    }

    // MARK: - Question action area

    @ViewBuilder
    private var questionActionBody: some View {
        if session.tool == .antigravity {
            readOnlyQuestionActionBody
        } else {
            StructuredQuestionPromptView(
                prompt: session.questionPrompt,
                lang: lang,
                onAnswer: { onAnswer?($0) }
            )
        }
    }

    private var readOnlyQuestionActionBody: some View {
        let title = session.questionPrompt?.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let heading = (title?.isEmpty == false ? title : nil) ?? session.summary
        let extraQuestions = (session.questionPrompt?.questions ?? [])
            .map { $0.question.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != heading }
        let targetApp = session.jumpTarget?.terminalApp ?? AntigravityRuntime.desktopAppName

        return VStack(alignment: .leading, spacing: 8) {
            Text(heading)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(IslandDesignPalette.Status.waitingForAnswer)
                .fixedSize(horizontal: false, vertical: true)

            ForEach(extraQuestions, id: \.self) { question in
                Text(question)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(V6Palette.paper.opacity(0.78))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button(lang.t("question.openInApp", targetApp)) {
                onJump()
            }
            .buttonStyle(IslandActionButtonStyle(kind: .primary, expands: true))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(.white.opacity(0.05))
        )
    }

    // MARK: - Completion action area

    private var completionActionBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.glowCompact && presentation != .notification && onReply == nil {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: completionMessageText.isEmpty ? "暂无回复摘要" : completionMessageText)
                        .font(.system(size: 13)).foregroundStyle(.white.opacity(0.88))
                        .lineLimit(4).fixedSize(horizontal: false, vertical: true)
                    if let seconds = model.glowDuration[session.id] {
                        Text("本轮用时 " + GlowLayout.duration(seconds))
                            .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.62))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14).padding(.vertical, 10)
            } else if !completionMessageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                AutoHeightScrollView(maxHeight: 160) {
                    Markdown(completionMessageText)
                        .markdownTheme(.completionCard)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                }
            } else {
                completionEmptyState
            }

            if onReply != nil {
                Rectangle()
                    .fill(.white.opacity(completionDividerOpacity))
                    .frame(height: 1)

                completionReplyInput
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(completionCardFillOpacity))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(.white.opacity(completionCardStrokeOpacity))
        )
    }

    private var completionDoneOpacity: Double {
        presentation == .notification ? 0.82 : 0.96
    }

    private var completionDividerOpacity: Double {
        presentation == .notification ? 0.035 : 0.04
    }

    private var completionCardFillOpacity: Double {
        presentation == .notification ? 0.035 : 0.045
    }

    private var completionCardStrokeOpacity: Double {
        presentation == .notification ? 0.06 : 0.08
    }

    private var completionEmptyState: some View {
        HStack {
            Text(lang.t("completion.done"))
                .font(.system(size: 11.5, weight: .bold))
                .foregroundStyle(IslandDesignPalette.Status.completed.opacity(completionDoneOpacity))

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var completionReplyInput: some View {
        HStack(spacing: 8) {
            ReplyTextField(
                placeholder: lang.t("completion.replyPlaceholder", session.completionReplyRecipientName),
                text: $replyText,
                onSubmit: { submitReply() }
            )
            .frame(height: 32)

            Button {
                submitReply()
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 24))
                    .foregroundColor(replyText.trimmingCharacters(in: .whitespaces).isEmpty
                        ? .white.opacity(0.2) : .white.opacity(0.9))
            }
            .buttonStyle(.plain)
            .disabled(replyText.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func submitReply() {
        let text = replyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        replyText = ""
        onReply?(text)
    }

    // MARK: - Actionable helpers

    private var completionMessageText: String {
        if let text = session.completionAssistantMessageText?.trimmedForNotificationCard, !text.isEmpty {
            return text
        }
        let summary = session.summary.trimmedForNotificationCard
        return summary == SessionPhase.completed.displayName ? "" : summary
    }

    private var commandLabel: String {
        switch session.currentToolName {
        case "exec_command", "Bash": return "Bash"
        case "AskUserQuestion": return "Question"
        case "ExitPlanMode": return "Plan"
        case "apply_patch": return "Patch"
        case "write_stdin": return "Input"
        case let value?: return AgentSession.currentToolDisplayName(for: value)
        case nil: return "Command"
        }
    }

    private var commandPreviewText: String {
        let preview = session.currentCommandPreviewText?.trimmedForNotificationCard
        if let preview, !preview.isEmpty {
            return "$ \(preview)"
        }
        return session.permissionRequest?.summary.trimmedForNotificationCard ?? session.summary.trimmedForNotificationCard
    }

    private var runningDetailText: String? {
        if let preview = session.currentCommandPreviewText?.trimmedForNotificationCard,
           !preview.isEmpty {
            return "$ \(preview)"
        }

        if let activity = session.spotlightActivityLineText?.trimmedForNotificationCard,
           !activity.isEmpty {
            return activity
        }

        let summary = session.summary.trimmedForNotificationCard
        return summary.isEmpty ? nil : summary
    }

    private func subagentElapsed(since start: Date, at now: Date) -> String {
        let seconds = Int(now.timeIntervalSince(start))
        if seconds < 60 { return "\(seconds)s" }
        let minutes = seconds / 60
        let secs = seconds % 60
        return "\(minutes)m \(secs)s"
    }

    private func taskSummary(_ tasks: [ClaudeTaskInfo]) -> String {
        let done = tasks.filter { $0.status == .completed }.count
        let prog = tasks.filter { $0.status == .inProgress }.count
        let pend = tasks.filter { $0.status == .pending }.count
        return lang.t("tasks.summary", done, prog, pend)
    }

    @ViewBuilder
    private func taskStatusIcon(_ status: ClaudeTaskInfo.Status) -> some View {
        switch status {
        case .completed:
            Image(systemName: "checkmark.square.fill")
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.35))
        case .inProgress:
            Circle()
                .fill(IslandDesignPalette.Status.running)
                .frame(width: 6, height: 6)
        case .pending:
            Circle()
                .strokeBorder(.white.opacity(0.3), lineWidth: 1)
                .frame(width: 6, height: 6)
        }
    }

    @ViewBuilder
    private func statusIndicator(for presence: IslandSessionPresence) -> some View {
        let tint = statusTint(for: presence)
        switch stateIndicator {
        case .animatedDot:
            if model.glowCompact && presentation != .notification && session.phase == .completed {
                let tint = model.glowResults.goldID == session.id
                    ? Color(red: 1, green: 0.894, blue: 0.698) : Color(red: 0.53, green: 0.96, blue: 0.81)
                let silver = Color(red: 0.68, green: 0.79, blue: 0.91)
                GlowFinish(tint: readRow ? silver : tint, rays: false, listRow: true)
                    .shadow(color: readRow && isHighlighted ? silver.opacity(0.52) : .clear, radius: 5)
                    .scaleEffect(0.73).frame(width: 38, height: 38)
            } else if presence == .running {
                GlowOrbit(violet: session.id.utf8.last.map { $0 % 2 == 1 } ?? false)
            } else if let interval = stateIndicator.timelineInterval(presence: presence, isActionable: isActionable) {
                TimelineView(.periodic(from: .now, by: interval)) { context in
                    let pulse = (sin(context.date.timeIntervalSinceReferenceDate * 3.2) + 1) / 2
                    statusDot(tint: tint, presence: presence, pulse: pulse)
                }
                .frame(width: 10, height: 24, alignment: .top)
            } else {
                statusDot(tint: tint, presence: presence, pulse: 0)
                    .frame(width: 10, height: 24, alignment: .top)
            }
        case .bar:
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(tint)
                .frame(width: 4, height: isActionable ? 34 : 28)
                .padding(.top, 2)
        case .glyph:
            Image(systemName: statusGlyphName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 14, height: 20)
                .padding(.top, 1)
        case .tint:
            Circle()
                .fill(tint.opacity(presence == .inactive ? 0.54 : 0.92))
                .frame(width: 8, height: 8)
                .padding(.top, 6)
        }
    }

    private func statusDot(tint: Color, presence: IslandSessionPresence, pulse: Double) -> some View {
        Circle()
            .fill(tint)
            .frame(width: 9, height: 9)
            .scaleEffect(1 + (pulse * 0.18))
            .shadow(color: tint.opacity(presence == .inactive ? 0 : 0.36 + (pulse * 0.26)), radius: 4 + (pulse * 3))
            .padding(.top, 6)
    }

    private func rowFillColor(for presence: IslandSessionPresence) -> Color {
        if presentation == .notification {
            return Color.clear
        }

        let base = isHighlighted ? Color.white.opacity(isActionable ? 0.06 : 0.04) : Color.clear
        guard stateIndicator == .tint else { return base }

        let tintOpacity: Double
        if isHighlighted {
            tintOpacity = isActionable ? 0.16 : 0.11
        } else {
            tintOpacity = presence == .inactive ? 0.035 : 0.075
        }
        return statusTint(for: presence).opacity(tintOpacity)
    }

    private var statusGlyphName: String {
        switch session.phase {
        case .waitingForApproval:
            "exclamationmark.triangle.fill"
        case .waitingForAnswer:
            "questionmark.circle.fill"
        case .running:
            "circle.dashed"
        case .completed:
            "checkmark.circle.fill"
        }
    }

    private var allowsRowHoverHighlight: Bool {
        presentation != .notification
    }

    /// Prompt line for manually expanded inactive rows (bypasses time-based filter).
    private var expandedPromptLineText: String? {
        guard detailOverride == true, let prompt = session.spotlightPromptText else { return nil }
        return "You: \(prompt)"
    }

    /// Activity line for manually expanded inactive rows (bypasses time-based filter).
    private var expandedActivityLineText: String? {
        guard detailOverride == true else { return nil }
        let trimmed = session.lastAssistantMessageText?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let assistantMessage = trimmed, !assistantMessage.isEmpty {
            return assistantMessage
        }
        return session.jumpTarget != nil ? "Ready" : "Completed"
    }

    private func handlePrimaryTap() {
        guard isInteractive else { return }
        onJump()
    }

    private func detailToggleButton(isOpen: Bool) -> some View {
        Button {
            guard isInteractive else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                detailOverride = model.glowCompact && !rounds.isEmpty ? nil : !isOpen
                if model.glowCompact && presentation != .notification {
                    if isOpen && model.glowReading == session.id { model.glowReading = nil }
                    if !isOpen && model.glowResults.pending[session.id] != nil { model.glowReading = session.id }
                }

            }
        } label: {
            if finishCard {
                let active = isOpen || hoveringResult
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(active ? model.finishTint : Color.white.opacity(0.62))
                    .rotationEffect(.degrees(isOpen ? 180 : 0))
                    .frame(width: 26, height: 26)
                    .background(active ? model.finishTint.opacity(0.12) : Color.white.opacity(0.055), in: Circle())
                    // Preserve the former pill's hit area without moving the icon between states.
                    .frame(width: model.glowRemaining > 0 ? 77 : 53, height: 40, alignment: .trailing)
                    .contentShape(Rectangle())
                    .onHover { hoveringResult = $0 }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: hoveringResult)
                    .help(isOpen ? "收起结果" : "查看结果")
            } else {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isOpen || isHighlighted ? .white.opacity(0.68) : .white.opacity(readRow ? 0.35 : 0.42))
                    .frame(width: 18, height: 28)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isOpen ? "Collapse session detail" : "Expand session detail")
    }

    private func compactBadge(
        _ title: String,
        presence: IslandSessionPresence,
        icon: String? = nil
    ) -> some View {
        HStack(spacing: 3) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 7.5, weight: .semibold))
            }
            Text(title)
                .font(.system(size: 9, weight: .semibold))
        }
        .foregroundStyle(badgeTextColor(for: presence))
        .padding(.horizontal, 7)
        .padding(.vertical, 3.5)
        .background(Color(red: 0.14, green: 0.14, blue: 0.15), in: Capsule())
    }

    private func headlineColor(for presence: IslandSessionPresence) -> Color {
        presence == .inactive ? .white.opacity(0.78) : .white
    }

    private func badgeTextColor(for presence: IslandSessionPresence) -> Color {
        presence == .inactive ? .white.opacity(0.42) : .white.opacity(0.56)
    }

    private func statusTint(for presence: IslandSessionPresence) -> Color {
        IslandDesignPalette.Status.tint(for: session.phase, presence: presence)
    }

    private func activityColor(for presence: IslandSessionPresence) -> Color {
        switch session.spotlightActivityTone {
        case .attention:
            IslandDesignPalette.Status.tint(for: session.phase)
        case .live:
            statusTint(for: presence)
        case .idle:
            .white.opacity(0.46)
        case .ready:
            presence == .inactive ? .white.opacity(0.46) : statusTint(for: presence)
        }
    }
}

private struct StructuredQuestionPromptView: View {
    let prompt: QuestionPrompt?
    var lang: LanguageManager = .shared
    let onAnswer: (QuestionPromptResponse) -> Void

    @State private var selections: [String: Set<String>] = [:]
    @State private var freeformTexts: [String: String] = [:]
    @State private var typedReply: String = ""
    @State private var hoveredOptionKey: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsPromptTitle {
                Text(promptTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(IslandDesignPalette.Status.waitingForAnswer)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if structuredQuestions.isEmpty {
                freeformAnswerBody
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(structuredQuestions, id: \.question) { question in
                        questionRow(question)
                    }
                }

                quickReplyField

                Button(submitButtonTitle) {
                    submitAnswer()
                }
                .buttonStyle(IslandActionButtonStyle(kind: canSubmit ? .primary : .secondary, expands: true))
                .disabled(!canSubmit)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(.white.opacity(0.05))
        )
    }

    // MARK: - Per-question row

    /// Renders a single question with its header, text, and vertical option list.
    @ViewBuilder
    private func questionRow(_ question: QuestionPromptItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if structuredQuestions.count > 1 {
                Text(question.header)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.5))
            }

            Text(question.question)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(question.options.enumerated()), id: \.element.id) { index, option in
                    optionRow(option, optionIndex: index, question: question)
                }
            }
        }
    }

    // MARK: - Option row (vertical, CLI-style)

    @ViewBuilder
    private func optionRow(
        _ option: QuestionOption,
        optionIndex: Int,
        question: QuestionPromptItem
    ) -> some View {
        let isSelected = selectedLabels(for: question).contains(option.label)
        let key = optionKey(for: question, option: option)
        let isHovered = hoveredOptionKey == key
        let showsFreeform = option.allowsFreeform && isSelected
        VStack(alignment: .leading, spacing: 0) {
            Button {
                toggle(option: option.label, for: question)
            } label: {
                HStack(spacing: 10) {
                    Text("\(optionIndex + 1)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(isSelected ? .black.opacity(0.82) : V6Palette.paper.opacity(0.42))
                        .frame(width: 22, height: 20)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(isSelected ? V6Palette.paper.opacity(0.88) : Color.white.opacity(0.045))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(.white.opacity(isSelected ? 0 : 0.08))
                        )

                    VStack(alignment: .leading, spacing: 1) {
                        Text(option.label)
                            .font(.system(size: 12.2, weight: .medium))
                            .foregroundStyle(.white.opacity(isSelected ? 1 : 0.78))

                        if !option.description.isEmpty {
                            Text(option.description)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.white.opacity(isHovered || isSelected ? 0.48 : 0.38))
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 0)

                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(IslandDesignPalette.Status.completed)
                    }
                }
                .contentShape(Rectangle())
                .padding(.vertical, 5)
                .padding(.horizontal, 11)
            }
            .buttonStyle(.plain)

            if showsFreeform {
                Divider()
                    .overlay(Color.white.opacity(0.08))
                freeformField(for: option, question: question)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(optionFillColor(isSelected: isSelected, isHovered: isHovered))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(optionStrokeColor(isSelected: isSelected, isHovered: isHovered))
        )
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.12)) {
                hoveredOptionKey = hovering ? key : (hoveredOptionKey == key ? nil : hoveredOptionKey)
            }
        }
    }

    @ViewBuilder
    private func freeformField(for option: QuestionOption, question: QuestionPromptItem) -> some View {
        let key = freeformKey(for: question, option: option)
        ReplyTextField(
            placeholder: lang.t("question.otherPlaceholder"),
            text: Binding(
                get: { freeformTexts[key] ?? "" },
                set: { freeformTexts[key] = $0 }
            ),
            onSubmit: {
                if hasCompleteSelection {
                    onAnswer(QuestionPromptResponse(answers: answerMap))
                }
            }
        )
        .frame(height: 22)
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
    }

    private var freeformAnswerBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            quickReplyField

            Button(lang.t("question.submit")) {
                submitAnswer()
            }
            .buttonStyle(IslandActionButtonStyle(kind: canSubmit ? .primary : .secondary, expands: true))
            .disabled(!canSubmit)
        }
    }

    @ViewBuilder
    private var quickReplyField: some View {
        if showsGlobalReplyField {
            HStack(spacing: 6) {
                ReplyTextField(
                    placeholder: lang.t("question.otherPlaceholder"),
                    text: $typedReply,
                    onSubmit: {
                        if canSubmit {
                            submitAnswer()
                        }
                    }
                )
                .frame(height: 30)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(0.035))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(.white.opacity(0.055))
            )
        }
    }

    // MARK: - Helpers

    private var structuredQuestions: [QuestionPromptItem] {
        if let questions = prompt?.questions, !questions.isEmpty {
            return questions
        }

        guard let prompt, !prompt.options.isEmpty else {
            return []
        }

        return [
            QuestionPromptItem(
                question: prompt.title,
                header: lang.t("question.answerNeeded"),
                options: prompt.options.map { QuestionOption(label: $0) }
            ),
        ]
    }

    private var promptTitle: String {
        prompt?.title.trimmedForNotificationCard ?? lang.t("question.answerNeeded")
    }

    private var showsPromptTitle: Bool {
        guard !promptTitle.isEmpty else {
            return false
        }

        guard structuredQuestions.count == 1,
              let questionTitle = structuredQuestions.first?.question.trimmedForNotificationCard else {
            return true
        }

        return questionTitle.caseInsensitiveCompare(promptTitle) != .orderedSame
    }

    private var answerMap: [String: String] {
        Dictionary(uniqueKeysWithValues: structuredQuestions.compactMap { question in
            let values = resolvedAnswers(for: question)
            guard !values.isEmpty else {
                return nil
            }
            return (question.question, values.joined(separator: ", "))
        })
    }

    private var trimmedReply: String {
        typedReply.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var showsGlobalReplyField: Bool {
        structuredQuestions.isEmpty || !structuredQuestions.contains { question in
            question.options.contains { $0.allowsFreeform }
        }
    }

    private var primarySelectedAnswer: String? {
        guard structuredQuestions.count == 1,
              let question = structuredQuestions.first else {
            return nil
        }

        let values = resolvedAnswers(for: question)
        guard !values.isEmpty else {
            return nil
        }

        return values.joined(separator: ", ")
    }

    private var canSubmit: Bool {
        !trimmedReply.isEmpty || (!structuredQuestions.isEmpty && hasCompleteSelection)
    }

    private var submitButtonTitle: String {
        if !trimmedReply.isEmpty {
            return lang.t("question.sendReply")
        }

        if let primarySelectedAnswer, !primarySelectedAnswer.isEmpty {
            return lang.t("question.sendAnswer")
        }

        return lang.t("question.submit")
    }

    private func submitAnswer() {
        if !trimmedReply.isEmpty {
            onAnswer(QuestionPromptResponse(answer: trimmedReply))
            return
        }

        onAnswer(
            QuestionPromptResponse(
                rawAnswer: primarySelectedAnswer,
                answers: answerMap
            )
        )
    }

    private var hasCompleteSelection: Bool {
        structuredQuestions.allSatisfy { question in
            let selected = selectedLabels(for: question)
            guard !selected.isEmpty else {
                return false
            }
            // When a freeform option is selected, require non-empty text.
            for option in question.options where option.allowsFreeform && selected.contains(option.label) {
                if trimmedFreeform(for: question, option: option).isEmpty {
                    return false
                }
            }
            return true
        }
    }

    private func selectedLabels(for question: QuestionPromptItem) -> Set<String> {
        selections[question.question] ?? []
    }

    private func resolvedAnswers(for question: QuestionPromptItem) -> [String] {
        let selected = selectedLabels(for: question)
        guard !selected.isEmpty else { return [] }

        let optionOrder = question.options
        var answers: [String] = []
        for option in optionOrder where selected.contains(option.label) {
            if option.allowsFreeform {
                let text = trimmedFreeform(for: question, option: option)
                answers.append(text.isEmpty ? option.label : text)
            } else {
                answers.append(option.label)
            }
        }
        return answers
    }

    private func freeformKey(for question: QuestionPromptItem, option: QuestionOption) -> String {
        "\(question.question)|\(option.label)"
    }

    private func optionKey(for question: QuestionPromptItem, option: QuestionOption) -> String {
        "\(question.question)|\(option.label)"
    }

    private func optionFillColor(isSelected: Bool, isHovered: Bool) -> Color {
        if isSelected {
            return V6Palette.paper.opacity(0.10)
        }
        if isHovered {
            return Color.white.opacity(0.065)
        }
        return Color.white.opacity(0.028)
    }

    private func optionStrokeColor(isSelected: Bool, isHovered: Bool) -> Color {
        if isSelected {
            return V6Palette.paper.opacity(0.36)
        }
        if isHovered {
            return .white.opacity(0.13)
        }
        return .white.opacity(0.045)
    }

    private func trimmedFreeform(for question: QuestionPromptItem, option: QuestionOption) -> String {
        (freeformTexts[freeformKey(for: question, option: option)] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func toggle(option: String, for question: QuestionPromptItem) {
        var selected = selections[question.question] ?? []

        if question.multiSelect {
            if selected.contains(option) {
                selected.remove(option)
            } else {
                selected.insert(option)
            }
        } else {
            if selected.contains(option) {
                selected.removeAll()
            } else {
                selected = [option]
            }
        }

        typedReply = ""
        selections[question.question] = selected
    }
}

// MARK: - Reply TextField (NSTextField wrapper for IME-safe Enter handling)

/// NSTextField wrapper that fires `onSubmit` only when the IME composition
/// is finished — pressing Enter during Chinese/Japanese IME composition
/// confirms the candidate instead of submitting.
private struct ReplyTextField: NSViewRepresentable {
    var placeholder: String
    @Binding var text: String
    var onSubmit: () -> Void

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.textColor = .white
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .foregroundColor: NSColor.white.withAlphaComponent(0.35),
                .font: NSFont.systemFont(ofSize: 13),
            ]
        )
        field.delegate = context.coordinator
        field.cell?.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        context.coordinator.onSubmit = onSubmit
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onSubmit: onSubmit)
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        var onSubmit: () -> Void

        init(text: Binding<String>, onSubmit: @escaping () -> Void) {
            self.text = text
            self.onSubmit = onSubmit
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            text.wrappedValue = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                // Let AppKit handle Enter during IME composition (e.g. confirming
                // a Chinese/Japanese candidate). Only submit when no marked text.
                guard !textView.hasMarkedText() else { return false }
                onSubmit()
                return true
            }
            return false
        }
    }
}

private extension String {
    var trimmedForNotificationCard: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Compact button style

private struct IslandCompactButtonStyle: ButtonStyle {
    var tint: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(tint == .secondary ? .white.opacity(0.7) : tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                (tint == .secondary ? Color.white.opacity(0.08) : tint.opacity(0.15)),
                in: Capsule()
            )
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

private struct IslandActionButtonStyle: ButtonStyle {
    enum Kind {
        case primary
        case secondary
        case warning
    }

    let kind: Kind
    var expands = false

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.8, weight: .semibold))
            .foregroundStyle(foregroundColor)
            .lineLimit(1)
            .frame(maxWidth: expands ? .infinity : nil)
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .background(backgroundColor(configuration.isPressed), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(strokeColor, lineWidth: 1)
            )
            .opacity(configuration.isPressed ? 0.82 : 1)
    }

    private var foregroundColor: Color {
        guard isEnabled else {
            return V6Palette.paper.opacity(0.42)
        }

        switch kind {
        case .primary:
            return .black.opacity(0.88)
        case .warning:
            return .white
        case .secondary:
            return V6Palette.paper.opacity(0.78)
        }
    }

    private var strokeColor: Color {
        guard isEnabled else {
            return .white.opacity(0.07)
        }

        switch kind {
        case .primary:
            return V6Palette.paper.opacity(0.86)
        case .warning:
            return Color(red: 0.85, green: 0.55, blue: 0.15).opacity(0.42)
        case .secondary:
            return .white.opacity(0.07)
        }
    }

    private func backgroundColor(_ isPressed: Bool) -> Color {
        guard isEnabled else {
            return Color.white.opacity(0.055)
        }

        let pressedFactor: Double = isPressed ? 0.78 : 1
        switch kind {
        case .primary:
            return V6Palette.paper.opacity(pressedFactor)
        case .warning:
            return Color(red: 0.85, green: 0.55, blue: 0.15).opacity(pressedFactor)
        case .secondary:
            return Color.white.opacity(isPressed ? 0.11 : 0.065)
        }
    }
}

// MARK: - Menu bar content (unchanged)

// MARK: - MarkdownUI Theme

extension MarkdownUI.Theme {
    @MainActor static let completionCard = Theme()
        .text {
            ForegroundColor(.white.opacity(0.88))
            FontSize(13.5)
            FontWeight(.medium)
        }
        .link {
            ForegroundColor(.blue)
        }
        .strong {
            FontWeight(.bold)
        }
        .code {
            FontFamilyVariant(.monospaced)
            FontSize(12.5)
            ForegroundColor(.white.opacity(0.88))
            BackgroundColor(.white.opacity(0.08))
        }
        .codeBlock { configuration in
            configuration.label
                .markdownTextStyle {
                    FontFamilyVariant(.monospaced)
                    FontSize(12.5)
                    ForegroundColor(.white.opacity(0.88))
                }
                .padding(10)
                .background(Color.white.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .heading1 { configuration in
            configuration.label
                .markdownTextStyle {
                    FontSize(16)
                    FontWeight(.bold)
                    ForegroundColor(.white.opacity(0.88))
                }
                .markdownMargin(top: 8, bottom: 4)
        }
        .heading2 { configuration in
            configuration.label
                .markdownTextStyle {
                    FontSize(15)
                    FontWeight(.bold)
                    ForegroundColor(.white.opacity(0.88))
                }
                .markdownMargin(top: 8, bottom: 4)
        }
        .heading3 { configuration in
            configuration.label
                .markdownTextStyle {
                    FontSize(14)
                    FontWeight(.semibold)
                    ForegroundColor(.white.opacity(0.88))
                }
                .markdownMargin(top: 6, bottom: 2)
        }
        .blockquote { configuration in
            configuration.label
                .markdownTextStyle {
                    ForegroundColor(.white.opacity(0.6))
                    FontSize(13.5)
                }
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(Color.white.opacity(0.2))
                        .frame(width: 3)
                }
        }
        .listItem { configuration in
            configuration.label
                .markdownMargin(top: 2, bottom: 2)
        }
        .table { configuration in
            configuration.label
                .fixedSize(horizontal: false, vertical: true)
                .markdownTableBorderStyle(.init(.allBorders, color: .white.opacity(0.15), strokeStyle: .init(lineWidth: 1)))
                .markdownTableBackgroundStyle(
                    .alternatingRows(Color.white.opacity(0.04), Color.white.opacity(0.08))
                )
                .markdownMargin(top: 4, bottom: 8)
        }
        .tableCell { configuration in
            configuration.label
                .markdownTextStyle {
                    if configuration.row == 0 {
                        FontWeight(.semibold)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 6)
                .padding(.horizontal, 12)
                .relativeLineSpacing(.em(0.25))
        }
}

private struct DismissButton: View {
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(isHovered ? 0.8 : 0.4))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

private struct RecordedModelBadge: View {
    let session: AgentSession
    private static let levels = ["none": "关闭", "minimal": "最低", "low": "低", "medium": "中",
                                 "high": "高", "xhigh": "超高", "max": "最高", "ultra": "Ultra"]

    var body: some View {
        let settings = session.codexMetadata?.modelSettings
        if let name = settings?.name ?? session.antigravityMetadata?.modelName {
            let level = settings?.effort.flatMap { Self.levels[$0] }
            HStack(spacing: 3) {
                Text(verbatim: name).lineLimit(1).truncationMode(.middle)
                if let level { Text(verbatim: "· " + level).fixedSize() }
            }
            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
            .foregroundStyle(Color(red: 0.78, green: 0.88, blue: 1))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(.white.opacity(0.075), in: RoundedRectangle(cornerRadius: 4))
            .help(Text(verbatim: name + (level.map { " · " + $0 } ?? "")))
        }
    }
}
