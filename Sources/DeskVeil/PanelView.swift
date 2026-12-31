import AppKit
import SwiftUI
import VeilCore

// WHY: `@State` needs the macro plugin that ships only with full Xcode. This alias reaches the same property
// wrapper through SwiftUICore, which builds with the Command Line Tools alone.
typealias ViewState<Value> = SwiftUICore.State<Value>

struct PanelView: View {
    @ObservedObject var model: PanelModel
    @ViewState private var recordingShortcut = false

    static let width: CGFloat = 324

    init(model: PanelModel) {
        self.model = model
    }

    private var state: PanelState { model.state }

    var body: some View {
        Group {
            if state.needsInstallation {
                installRequiredView
            } else if model.showingSettings {
                settingsView
            } else {
                controlView
            }
        }
        .padding(14)
        .frame(width: Self.width, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor))
        .animation(.easeOut(duration: 0.16), value: model.showingSettings)
        .onChange(of: model.showingSettings) { _, shown in
            if shown { model.settingsShown() } else { recordingShortcut = false }
        }
        .onChange(of: state.isVeiled) { _, veiled in
            // The shortcut cannot change during a veil, so a recorder left open would take keys for nothing.
            if veiled { recordingShortcut = false }
        }
    }

    // MARK: - Main Control View

    private var controlView: some View {
        VStack(alignment: .leading, spacing: 11) {
            controlHeader
            contextualBanner
            heroButton
            autoVeilQuickCard
            displaysCard
            controlFooter
        }
    }

    private var statusColor: Color {
        switch state.phase {
        case .idle: .secondary
        case .active: .green
        case .degraded: .orange
        case .reconciling: .blue
        }
    }

    private var controlHeader: some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(state.isVeiled ? Color.green.opacity(0.15) : Color.primary.opacity(0.07))
                Image(systemName: state.isVeiled ? "eye.slash.fill" : "eye.slash")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(state.isVeiled ? Color.green : Color.primary)
            }
            .frame(width: 26, height: 26)
            .accessibilityHidden(true)

            Text("DeskVeil")
                .font(.system(size: 14, weight: .semibold))

            Spacer()

            // Compact semantic status capsule
            HStack(spacing: 5) {
                if state.phase == .reconciling {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 9, weight: .bold))
                        .accessibilityHidden(true)
                } else {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                }
                Text(state.title)
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(statusColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(
                Capsule(style: .continuous)
                    .fill(state.phase == .idle ? Color.primary.opacity(0.055) : statusColor.opacity(0.14))
            )

            Button {
                model.showingSettings = true
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                    if state.hasSettingsAttention {
                        Circle()
                            .fill(state.updateReadyVersion != nil ? Color.accentColor : Color.orange)
                            .frame(width: 6, height: 6)
                            .offset(x: -3, y: 3)
                    }
                }
            }
            .buttonStyle(GhostIconButtonStyle())
            .help(UIStrings.t("Settings", "设置"))
            .accessibilityLabel(UIStrings.t("Settings", "设置"))
        }
    }

    @ViewBuilder
    private var contextualBanner: some View {
        if let ready = state.updateReadyVersion {
            compactActionStrip(
                symbol: "arrow.down.circle.fill",
                tint: Color.accentColor,
                text: UIStrings.t("Update \(ready) ready to install", "新版本 \(ready) 已就绪"),
                buttonTitle: UIStrings.t("Restart", "立即重启"),
                prominentButton: true,
                disabled: state.isVeiled,
                action: { model.installUpdateNow() }
            )
        } else if state.isVeiled, state.phase == .degraded || !state.accessibilityGranted {
            compactActionStrip(
                symbol: "exclamationmark.triangle.fill",
                tint: .orange,
                text: UIStrings.t("Physical input not blocked", "未授权辅助功能，物理键鼠未屏蔽"),
                buttonTitle: UIStrings.t("Grant", "去授权"),
                prominentButton: false,
                disabled: false,
                action: { model.openAccessibilitySettings() }
            )
        } else if !state.accessibilityGranted {
            compactActionStrip(
                symbol: "hand.raised.fill",
                tint: Color.accentColor,
                text: UIStrings.t("Block desk input (Accessibility)", "授权辅助功能，屏蔽物理键鼠误触"),
                buttonTitle: UIStrings.t("Allow", "去授权"),
                prominentButton: false,
                disabled: false,
                action: { model.openAccessibilitySettings() }
            )
        } else if let notice = state.notice {
            HStack(alignment: .center, spacing: 7) {
                Image(systemName: "info.circle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(notice)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
    }

    private func compactActionStrip(
        symbol: String,
        tint: Color,
        text: String,
        buttonTitle: String,
        prominentButton: Bool,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(buttonTitle, action: action)
                .buttonStyle(CompactPillButtonStyle(
                    tint: prominentButton ? tint : nil,
                    softTint: prominentButton ? nil : tint
                ))
                .disabled(disabled)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(tint.opacity(0.20), lineWidth: 0.5)
        )
    }

    private var heroButton: some View {
        let disabled = state.rows.isEmpty && !state.isVeiled
        let labelColor: Color = disabled
            ? Color.secondary.opacity(0.70)
            : (state.isVeiled ? Color.primary : Color.white)
        let keycapTextColor: Color = disabled
            ? Color.secondary.opacity(0.65)
            : (state.isVeiled ? Color.primary.opacity(0.85) : Color.white.opacity(0.95))
        let keycapFillColor: Color = disabled
            ? Color.primary.opacity(0.055)
            : (state.isVeiled ? Color.primary.opacity(0.08) : Color.white.opacity(0.20))

        return Button(action: { model.toggleVeil() }) {
            HStack(spacing: 8) {
                Image(systemName: state.isVeiled ? "sun.max.fill" : "moon.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .accessibilityHidden(true)
                Text(state.isVeiled
                     ? UIStrings.t("Reveal Displays", "恢复屏幕")
                     : UIStrings.t("Veil Displays", "立即黑屏"))
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                if let keycap = state.heroKeycap {
                    Text(keycap)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(keycapTextColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                .fill(keycapFillColor)
                        )
                }
            }
            .foregroundStyle(labelColor)
            .padding(.horizontal, 13)
            .frame(maxWidth: .infinity)
            .frame(height: 40)
        }
        .buttonStyle(HeroActionButtonStyle(isVeiled: state.isVeiled, isDisabled: disabled))
        .disabled(disabled)
    }

    private var autoVeilQuickCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "timer")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(state.idleVeilTimeout == .off ? Color.secondary : Color.accentColor)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text(UIStrings.t("Auto-Veil", "无操作自动黑屏"))
                    .font(.system(size: 12.5, weight: .medium))
                Spacer(minLength: 8)
                Picker(UIStrings.t("Auto-Veil", "无操作自动黑屏"), selection: Binding(
                    get: { state.idleVeilTimeout },
                    set: { model.setIdleVeilTimeout($0) }
                )) {
                    ForEach(IdleVeilTimeout.allCases, id: \.self) { preset in
                        Text(UIStrings.timeoutLabel(preset)).tag(preset)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .frame(width: 92)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8.5)

            if state.idleVeilTimeout != .off {
                if let mins = state.idleVeilConflictMinutes {
                    sleepConflictRow(minutes: mins, recommended: state.idleVeilRecommendedTimeout)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 8)
                } else if let holder = state.idleVeilMediaHolder {
                    cardDivider(inset: 11)
                    HStack(spacing: 6) {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(UIStrings.mediaPausedNotice(holder: holder, limit: state.idleVeilMediaPauseLimit))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                }
            }
        }
        .modifier(InsetCardModifier())
    }

    private func sleepConflictRow(minutes: Int, recommended: IdleVeilTimeout?) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(UIStrings.sleepConflictWarning(minutes: minutes, hasRecommendation: recommended != nil))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            if let recommended {
                Spacer(minLength: 4)
                Button(UIStrings.useShorterTimeoutLabel(recommended)) {
                    model.setIdleVeilTimeout(recommended)
                }
                .buttonStyle(CompactPillButtonStyle(tint: nil))
                .fixedSize()
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.22), lineWidth: 0.5)
        )
    }

    private var displaysCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(UIStrings.t("Displays", "显示器"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if !state.rows.isEmpty {
                    Text("\(state.rows.count)")
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 3)

            VStack(alignment: .leading, spacing: 0) {
                if state.rows.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "display.trianglebadge.exclamationmark")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(UIStrings.t(
                            "No displays detected. Connect or wake one, then reopen.",
                            "未检测到显示器，连接或唤醒后重新打开。"
                        ))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 12)
                } else {
                    ForEach(Array(state.rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 { cardDivider(inset: 40) }
                        displayRow(row)
                    }
                }
            }
            .modifier(InsetCardModifier())
        }
    }

    private func displayRow(_ row: PanelState.Row) -> some View {
        HStack(alignment: .center, spacing: 9) {
            Image(systemName: row.symbol)
                .font(.system(size: 14, weight: .regular))
                .frame(width: 20)
                .foregroundStyle(row.isProtected ? Color.primary : Color.secondary)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1.5) {
                Text(row.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                Text(row.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            Text(row.status)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(
                    row.isWarning ? Color.orange
                        : (row.isProtected ? Color.green : Color.secondary)
                )
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(
                    Capsule(style: .continuous)
                        .fill(
                            row.isWarning ? Color.orange.opacity(0.14)
                                : (row.isProtected ? Color.green.opacity(0.14) : Color.primary.opacity(0.06))
                        )
                )
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8.5)
        .accessibilityElement(children: .combine)
    }

    private var controlFooter: some View {
        HStack(spacing: 8) {
            Text(state.footerHint)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary.opacity(0.85))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            Button(UIStrings.t("Quit", "退出")) { model.quit() }
                .buttonStyle(GhostTextButtonStyle())
        }
        .padding(.horizontal, 2)
        .padding(.top, 1)
    }

    // MARK: - Settings Subview

    private var settingsView: some View {
        VStack(alignment: .leading, spacing: 11) {
            settingsHeader
            // Tall with several monitors, so it scrolls instead of running off a small screen.
            ScrollView(.vertical) { settingsGroups }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: Self.settingsHeightLimit)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private static var settingsHeightLimit: CGFloat {
        // The panel can open on any screen, so the shortest one sets the limit.
        max(320, (NSScreen.screens.map(\.visibleFrame.height).min() ?? 800) - 90)
    }

    private var settingsGroups: some View {
        VStack(alignment: .leading, spacing: 11) {
            // Group 1: Protection & Auto-Veil
            settingsSection(UIStrings.t("Protection", "护屏与自动黑屏")) {
                settingsRow(UIStrings.t("Auto-Veil After", "无操作自动黑屏")) {
                    Picker(UIStrings.t("Auto-Veil After", "无操作自动黑屏"), selection: Binding(
                        get: { state.idleVeilTimeout },
                        set: { model.setIdleVeilTimeout($0) }
                    )) {
                        ForEach(IdleVeilTimeout.allCases, id: \.self) { preset in
                            Text(UIStrings.timeoutLabel(preset)).tag(preset)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .frame(width: 92)
                }

                if state.idleVeilTimeout != .off {
                    if let mins = state.idleVeilConflictMinutes {
                        sleepConflictRow(minutes: mins, recommended: state.idleVeilRecommendedTimeout)
                            .padding(.horizontal, 8)
                            .padding(.bottom, 8)
                    }
                    cardDivider(inset: 11)
                    settingsToggleRow(
                        title: UIStrings.t("Pause during videos & calls", "视频或通话时暂停"),
                        subtitle: nil,
                        isOn: Binding(get: { state.idleVeilPauseDuringMedia }, set: { model.setIdleVeilPauseDuringMedia($0) })
                    )
                    if state.idleVeilPauseDuringMedia {
                        cardDivider(inset: 11)
                        settingsRow(UIStrings.t("Pause at most", "最长暂停")) {
                            Picker(UIStrings.t("Pause at most", "最长暂停"), selection: Binding(
                                get: { state.idleVeilMediaPauseLimit },
                                set: { model.setMediaPauseLimit($0) }
                            )) {
                                ForEach(MediaPauseLimit.allCases, id: \.self) { limit in
                                    Text(UIStrings.mediaLimitLabel(limit)).tag(limit)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .controlSize(.small)
                            .frame(width: 92)
                        }
                    }
                }

                cardDivider(inset: 11)
                settingsToggleRow(
                    title: UIStrings.t("Dim external LCD backlight", "外接 LCD 自动降背光"),
                    subtitle: UIStrings.t("Uses DDC minimum brightness; restores on reveal.", "通过 DDC 降至最低亮度，恢复时自动还原。"),
                    isOn: Binding(get: { state.dimExternalLCD }, set: { model.setDimExternalLCD($0) })
                )

                if !state.kindChoices.isEmpty {
                    cardDivider(inset: 11)
                    settingsToggleRow(
                        title: UIStrings.t("Rest external displays (experimental)", "外接屏延时待机（实验）"),
                        subtitle: UIStrings.t("DDC standby after 5 min veiled; wakes on reveal.", "黑屏 5 分钟后用 DDC 待机，恢复时唤醒。"),
                        isOn: Binding(get: { state.restExternalDisplays }, set: { model.setRestExternalDisplays($0) }),
                        disabled: state.isVeiled
                    )
                }

                ForEach(state.kindChoices) { choice in
                    cardDivider(inset: 11)
                    kindRow(choice)
                }

                cardDivider(inset: 11)
                settingsToggleRow(
                    title: UIStrings.t("Remote status badge", "黑屏时显示远程状态标"),
                    subtitle: UIStrings.t("Small dot in the menu bar, remote only. Click for settings, drag to move.", "仅远程可见，菜单栏里的小圆点；点击开设置，拖动可移位。"),
                    isOn: Binding(get: { state.showVeilIndicator }, set: { model.setShowVeilIndicator($0) })
                )
            }

            // Group 2: Unlock & Permissions
            settingsSection(UIStrings.t("Unlock & Shortcut", "解锁与权限")) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(UIStrings.t("Shortcut", "黑屏快捷键"))
                            .font(.system(size: 12.5))
                        Spacer()
                        if recordingShortcut {
                            ShortcutRecorder(placeholder: UIStrings.t("Press keys, Esc cancels", "按快捷键，Esc 取消")) { hotkey in
                                if let hotkey { model.setHotkey(hotkey) }
                                recordingShortcut = false
                            }
                            .frame(width: 144, height: 22)
                        } else {
                            Text(state.hotkey)
                                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(Color.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                            Button(UIStrings.t("Change", "修改")) { recordingShortcut = true }
                                .buttonStyle(CompactPillButtonStyle(tint: nil))
                                .disabled(state.isVeiled)
                        }
                    }
                    if !state.hotkeyRegistered {
                        Text(state.hotkeyIsHeldByAnotherApp
                            ? UIStrings.t(
                                "Another app uses \(state.hotkey). Choose a different shortcut.",
                                "快捷键 \(state.hotkey) 已被其他应用占用，请更换。"
                            )
                            : UIStrings.t(
                                "\(state.hotkey) could not be set up. Choose a different shortcut.",
                                "快捷键 \(state.hotkey) 设置失败，请更换。"
                            ))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                    } else if state.hotkeyIsMacOSShortcut {
                        Text(UIStrings.t(
                            "macOS also uses \(state.hotkey). One of the two may not work.",
                            "macOS 也在用快捷键 \(state.hotkey)，两者可能有一个不起作用。"
                        ))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8.5)

                cardDivider(inset: 11)
                settingsToggleRow(
                    title: UIStrings.t("Require Touch ID to unlock", "恢复需触控 ID / 密码"),
                    subtitle: !state.ownerAuthAvailable
                        ? UIStrings.t("No Touch ID or login password configured.", "当前 Mac 未配置触控 ID 或密码。")
                        : (state.isVeiled && state.sessionRequiresAuth != state.requireAuth
                           ? UIStrings.t("Applies from the next veil session.", "将在下次黑屏时生效。")
                           : nil),
                    isOn: Binding(get: { state.requireAuth }, set: { model.setRequireAuth($0) }),
                    disabled: !state.ownerAuthAvailable || state.isVeiled
                )

                cardDivider(inset: 11)
                settingsRow(UIStrings.t("Accessibility", "辅助功能权限")) {
                    if state.accessibilityGranted {
                        statusChip(UIStrings.t("Granted", "已授权"), color: .green)
                    } else {
                        HStack(spacing: 6) {
                            statusChip(UIStrings.t("Not set", "未授权"), color: .orange)
                            Button(UIStrings.t("Open", "设置")) { model.openAccessibilitySettings() }
                                .buttonStyle(CompactPillButtonStyle(tint: nil))
                        }
                    }
                }
            }

            // Group 3: System & Updates
            settingsSection(UIStrings.t("System & Updates", "系统与更新")) {
                settingsRow(UIStrings.t("Language", "界面语言")) {
                    Picker(UIStrings.t("Language", "界面语言"), selection: Binding(
                        get: { state.uiLanguage },
                        set: { model.setUILanguage($0) }
                    )) {
                        ForEach(UILanguage.allCases, id: \.self) { language in
                            Text(UIStrings.languageLabel(language)).tag(language)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .frame(width: 96)
                }
                cardDivider(inset: 11)

                if state.launchAtLoginAvailable {
                    settingsToggleRow(
                        title: UIStrings.t("Start at Login", "开机自启"),
                        subtitle: nil,
                        isOn: Binding(get: { state.launchAtLogin }, set: { model.setLaunchAtLogin($0) })
                    )
                    cardDivider(inset: 11)
                }

                if state.commandLineInstallAvailable {
                    settingsRow(UIStrings.t("CLI (desk-veil)", "命令行工具 (desk-veil)")) {
                        if state.commandLineInstalled {
                            statusChip(UIStrings.t("Installed", "已安装"), color: .green)
                        } else {
                            Button(UIStrings.t("Install", "安装")) { model.installCommandLine() }
                                .buttonStyle(CompactPillButtonStyle(tint: nil))
                        }
                    }
                    cardDivider(inset: 11)
                }

                settingsUpdatesRows
            }

            HStack {
                Spacer()
                Button(UIStrings.t("Quit DeskVeil", "退出 DeskVeil")) { model.quit() }
                    .buttonStyle(GhostTextButtonStyle())
            }
            .padding(.top, 1)
        }
    }

    private func kindRow(_ choice: PanelState.KindChoice) -> some View {
        settingsRow(
            choice.name,
            subtitle: choice.chosen == nil
                ? UIStrings.t("Detected as \(PanelState.kindLabel(choice.current))", "自动识别为 \(PanelState.kindLabel(choice.current))")
                : UIStrings.t("Panel type set by you", "面板类型由你指定")
        ) {
            Picker(choice.name, selection: Binding(
                get: { choice.chosen },
                set: { model.setDisplayKind(choice.id, $0) }
            )) {
                Text(UIStrings.t("Automatic", "自动")).tag(DisplayKind?.none)
                Text("OLED").tag(DisplayKind?.some(.oled))
                Text("LCD").tag(DisplayKind?.some(.lcd))
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .frame(width: 92)
            .disabled(state.isVeiled)
        }
    }

    private var settingsHeader: some View {
        ZStack {
            Text(UIStrings.t("Settings", "设置"))
                .font(.system(size: 13.5, weight: .semibold))

            HStack(spacing: 6) {
                Button {
                    recordingShortcut = false
                    model.showingSettings = false
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                        Text(UIStrings.t("Back", "返回"))
                            .font(.system(size: 12, weight: .medium))
                    }
                }
                .buttonStyle(GhostTextButtonStyle())

                Spacer()

                Text("v\(state.appVersion)")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Color.primary.opacity(0.055), in: Capsule(style: .continuous))
            }
        }
    }

    @ViewBuilder
    private var settingsUpdatesRows: some View {
        if let ready = state.updateReadyVersion {
            settingsRow(UIStrings.t("Update \(ready) ready", "新版本 \(ready) 已就绪")) {
                Button(UIStrings.t("Restart", "立即重启")) { model.installUpdateNow() }
                    .buttonStyle(CompactPillButtonStyle(tint: Color.accentColor))
                    .disabled(state.isVeiled)
            }
        } else if state.updateChannel == .release {
            settingsToggleRow(
                title: UIStrings.t("Automatic Updates", "自动检查更新"),
                subtitle: state.updateAvailableVersion.map {
                    UIStrings.t("Version \($0) is available.", "发现新版本 \($0)。")
                },
                isOn: Binding(get: { state.automaticUpdates }, set: { model.setAutomaticUpdates($0) })
            )
            cardDivider(inset: 11)
            settingsRow(UIStrings.t("Software Update", "检查新版本")) {
                Button(state.updateAvailableVersion != nil
                       ? UIStrings.t("Update Now", "立即更新")
                       : UIStrings.t("Check Now", "检查更新")) {
                    model.checkForUpdates()
                }
                .buttonStyle(CompactPillButtonStyle(tint: state.updateAvailableVersion != nil ? Color.accentColor : nil))
                .disabled(!state.canCheckForUpdates || state.isVeiled)
            }
        } else {
            settingsRow(
                UIStrings.t("Updates", "自动更新"),
                subtitle: state.updateChannel == .invalid
                    ? UIStrings.t("Reinstall a signed release to enable.", "请重装签名发行版以启用自动更新。")
                    : UIStrings.t("Source build; install DMG for auto-updates.", "源码构建；安装发行版 DMG 后可自动更新。")
            ) {
                Button(UIStrings.t("Releases", "发布页")) { model.openReleases() }
                    .buttonStyle(CompactPillButtonStyle(tint: nil))
            }
        }
    }

    // MARK: - Installation Notice View

    private var installRequiredView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.app.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(.orange)
                Text(UIStrings.t("Move DeskVeil to Applications", "请将 DeskVeil 移入「应用程序」"))
                    .font(.system(size: 13.5, weight: .semibold))
            }
            Text(UIStrings.t(
                "DeskVeil is running from a disk image or Downloads. Move it to /Applications so permissions and updates persist.",
                "当前正从磁盘映像或下载目录运行，系统权限与自动更新无法持久保存。请拖入「应用程序」后再打开。"
            ))
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(UIStrings.t("Quit", "退出")) { model.quit() }
                    .buttonStyle(CompactPillButtonStyle(tint: nil))
            }
        }
    }

    // MARK: - Reusable Primitives

    private func settingsSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 3)
            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .modifier(InsetCardModifier())
        }
    }

    private func settingsRow<Trailing: View>(
        _ title: String,
        subtitle: String? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1.5) {
                Text(title).font(.system(size: 12.5))
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 6)
            trailing()
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
    }

    private func settingsToggleRow(
        title: String,
        subtitle: String?,
        isOn: Binding<Bool>,
        disabled: Bool = false
    ) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 1.5) {
                Text(title).font(.system(size: 12.5))
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .disabled(disabled)
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
    }

    private func statusChip(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(color.opacity(0.14), in: Capsule(style: .continuous))
    }

    private func cardDivider(inset: CGFloat) -> some View {
        Rectangle()
            .fill(Color.primary.opacity(0.075))
            .frame(height: 0.5)
            .padding(.leading, inset)
    }
}

// MARK: - Surface & Button Styles

private struct InsetCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.042), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
    }
}

private struct HeroActionButtonStyle: ButtonStyle {
    var isVeiled: Bool
    var isDisabled: Bool
    @ViewState private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let baseFill: Color = isDisabled
            ? Color.primary.opacity(0.06)
            : (isVeiled
               ? Color.primary.opacity(configuration.isPressed ? 0.14 : (hovered ? 0.11 : 0.08))
               : Color.accentColor.opacity(configuration.isPressed ? 0.84 : (hovered ? 0.93 : 1.0)))
        let borderColor: Color = isDisabled
            ? Color.primary.opacity(0.09)
            : (isVeiled ? Color.primary.opacity(0.14) : Color.white.opacity(0.14))

        return configuration.label
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(baseFill))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 0.5)
            )
            .scaleEffect(configuration.isPressed && !isDisabled ? 0.99 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .onHover { hovered = $0 }
    }
}

private struct CompactPillButtonStyle: ButtonStyle {
    var tint: Color?
    var softTint: Color? = nil
    @ViewState private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let bg: Color
        let fg: Color
        if let tint {
            bg = tint.opacity(configuration.isPressed ? 0.80 : (hovered ? 0.92 : 1.0))
            fg = .white
        } else if let softTint {
            bg = softTint.opacity(configuration.isPressed ? 0.24 : (hovered ? 0.20 : 0.14))
            fg = softTint
        } else {
            bg = Color.primary.opacity(configuration.isPressed ? 0.14 : (hovered ? 0.10 : 0.065))
            fg = .primary
        }
        return configuration.label
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(fg)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(bg))
            .onHover { hovered = $0 }
    }
}

private struct GhostIconButtonStyle: ButtonStyle {
    @ViewState private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.11 : (hovered ? 0.07 : 0)))
            )
            .onHover { hovered = $0 }
    }
}

private struct GhostTextButtonStyle: ButtonStyle {
    @ViewState private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(hovered ? Color.primary : Color.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.10 : (hovered ? 0.06 : 0)))
            )
            .onHover { hovered = $0 }
    }
}

/// Captures the next key combination. Esc cancels.
struct ShortcutRecorder: NSViewRepresentable {
    var placeholder: String = "Press shortcut, Esc cancels"
    var onFinish: (Hotkey?) -> Void

    func makeNSView(context: Context) -> RecorderField {
        let field = RecorderField(placeholder: placeholder)
        field.onFinish = onFinish
        return field
    }

    func updateNSView(_ nsView: RecorderField, context: Context) {
        nsView.onFinish = onFinish
    }

    final class RecorderField: NSView {
        var onFinish: ((Hotkey?) -> Void)?
        private let label: NSTextField

        init(placeholder: String) {
            self.label = NSTextField(labelWithString: placeholder)
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = 5
            layer?.borderWidth = 1
            layer?.borderColor = NSColor.controlAccentColor.cgColor
            label.font = .systemFont(ofSize: 11)
            label.textColor = .secondaryLabelColor
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: centerXAnchor),
                label.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override var acceptsFirstResponder: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.makeFirstResponder(self)
        }

        override func keyDown(with event: NSEvent) {
            if event.keyCode == InputPolicy.escapeKeyCode {
                onFinish?(nil)
                return
            }
            var modifiers: Hotkey.Modifiers = []
            if event.modifierFlags.contains(.control) { modifiers.insert(.control) }
            if event.modifierFlags.contains(.option) { modifiers.insert(.option) }
            if event.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
            if event.modifierFlags.contains(.command) { modifiers.insert(.command) }
            let label = (event.charactersIgnoringModifiers ?? "").uppercased()
            let hotkey = Hotkey(keyCode: event.keyCode, modifiers: modifiers, keyLabel: label)
            // A combination without Control, Option or Command would fire during normal typing.
            guard hotkey.isUsable, label.count == 1, label.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value < 0xF700 }) else {
                NSSound.beep()
                return
            }
            onFinish?(hotkey)
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            // Command combinations arrive here first and would otherwise trigger menu items.
            guard window?.firstResponder === self, event.type == .keyDown else { return false }
            keyDown(with: event)
            return true
        }
    }
}
