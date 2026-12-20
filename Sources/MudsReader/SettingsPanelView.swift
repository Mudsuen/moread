import AppKit
import MudsUI
import Observation
import ReaderCore
import SwiftUI

@MainActor
@Observable
final class ReaderSettingsModel {
    var section: Int = 0
    var tab: Int = 0
    var isStealth: Bool = false
    var readingMode: ReadingMode = .paged
    var theme: String = "system"
    var fontName: String = "serif"
    var stealthFontName: String = "system"
    var fontSize: Double = 20
    var stealthFontSize: Double = 11
    var lineHeight: Double = 1.35
    var stealthLineHeight: Double = 1.15
    var paragraphSpacing: Double = 4
    var stealthParagraphSpacing: Double = 0
    var margin: Double = 48
    var brightness: Double = 1
    var opacity: Double = 0.92
    var textOpacity: Double = 1
    var adaptiveText: Bool = true
    var floating: Bool = true
    var contrastStatus: BackgroundContrast.Status = .idle
    var arrowVisibilityEnabled: Bool = true
    var doubleClickVisibilityEnabled: Bool = true
    var revealHighlightEnabled: Bool = true
    var accessibilityTrusted: Bool = true

    var onSectionChanged: ((Int) -> Void)?
    var onTabChanged: ((Int) -> Void)?
    var onFontSelected: ((String) -> Void)?
    var onTypographyValueChanged: ((Int, Double) -> Void)?
    var onAppearanceValueChanged: ((Int, Double) -> Void)?
    var onThemeChanged: ((String) -> Void)?
    var onToggleReadingMode: (() -> Void)?
    var onToggleStealth: (() -> Void)?
    var onToggleFloating: ((Bool) -> Void)?
    var onToggleAdaptive: ((Bool) -> Void)?
    var onRequestScreenPermission: (() -> Void)?
    var onRequestAccessibilityPermission: (() -> Void)?
    var onClearTextPreset: (() -> Void)?
    var onInteractionOptionChanged: ((String, Bool) -> Void)?

    var headerTitle: String {
        if section == 0 {
            return tab == 1 ? "摸鱼小窗排版" : "正常阅读排版"
        }
        switch section {
        case 1: return "外观"
        case 2: return "摸鱼小窗"
        default: return "操作"
        }
    }

    var activeFontName: String {
        tab == 1 ? stealthFontName : fontName
    }

    var previewFontName: String {
        isStealth ? stealthFontName : fontName
    }

    func previewIsDark(systemDark: Bool) -> Bool {
        theme == "dark" || (theme == "system" && systemDark)
    }

    var previewTextAlpha: Double {
        isStealth ? ContrastMath.textAlpha(brightness: brightness, opacity: textOpacity) : 1.0
    }

    var previewDimmingAlpha: Double {
        isStealth ? 0.0 : (1.0 - ContrastMath.exposure(brightness))
    }

    func sync(from app: ReaderApp) {
        let p = app.state.preferences
        if section != app.settingsSection { section = app.settingsSection }
        if tab != app.settingsTab { tab = app.settingsTab }
        if isStealth != app.isStealth { isStealth = app.isStealth }
        if readingMode != p.readingMode { readingMode = p.readingMode }
        if theme != p.theme { theme = p.theme }
        if fontName != p.fontName { fontName = p.fontName }
        if stealthFontName != p.stealthFontName { stealthFontName = p.stealthFontName }
        if fontSize != p.fontSize { fontSize = p.fontSize }
        if stealthFontSize != p.stealthFontSize { stealthFontSize = p.stealthFontSize }
        if lineHeight != p.lineHeight { lineHeight = p.lineHeight }
        if stealthLineHeight != p.stealthLineHeight { stealthLineHeight = p.stealthLineHeight }
        if paragraphSpacing != p.paragraphSpacing { paragraphSpacing = p.paragraphSpacing }
        if stealthParagraphSpacing != p.stealthParagraphSpacing { stealthParagraphSpacing = p.stealthParagraphSpacing }
        if margin != p.margin { margin = p.margin }
        if brightness != p.brightness { brightness = p.brightness }
        if opacity != p.opacity { opacity = p.opacity }
        if textOpacity != p.textOpacity { textOpacity = p.textOpacity }
        if adaptiveText != p.adaptiveText { adaptiveText = p.adaptiveText }
        if floating != p.floating { floating = p.floating }
        if contrastStatus != app.contrast.status { contrastStatus = app.contrast.status }

        let arrow = app.interactionOption("ArrowVisibilityEnabled")
        if arrowVisibilityEnabled != arrow { arrowVisibilityEnabled = arrow }
        let dbl = app.interactionOption("DoubleClickVisibilityEnabled")
        if doubleClickVisibilityEnabled != dbl { doubleClickVisibilityEnabled = dbl }
        let highlight = app.interactionOption("RevealHighlightEnabled")
        if revealHighlightEnabled != highlight { revealHighlightEnabled = highlight }
        let axTrusted = app.accessibilityTrustedProvider()
        if accessibilityTrusted != axTrusted { accessibilityTrusted = axTrusted }
    }
}

struct SettingsPanelView: View {
    static let panelWidth: CGFloat = 356

    @Bindable var model: ReaderSettingsModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerRow
            sectionSwitcher
            sectionBody
        }
        .padding(14)
        .frame(width: Self.panelWidth, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(DS.bg)
    }

    // MARK: - Header & Section Switcher

    private var headerRow: some View {
        HStack(spacing: 6) {
            Text(model.headerTitle)
                .muText(.title)
                .lineLimit(1)
            Spacer(minLength: 8)
            ThemeQuickMenu(theme: model.theme) { next in
                model.onThemeChanged?(next)
            }
            Button {
                model.onToggleReadingMode?()
            } label: {
                Image(systemName: model.readingMode == .paged ? "book.pages" : "scroll")
            }
            .buttonStyle(MUIconButtonStyle(size: 28))
            .help("翻页 / 滚动 ⇧⌘P")
            .accessibilityLabel("切换翻页或滚动")

            Button {
                model.onToggleStealth?()
            } label: {
                Image(systemName: model.isStealth ? "rectangle.expand.vertical" : "rectangle.compress.vertical")
            }
            .buttonStyle(MUIconButtonStyle(size: 28))
            .help("正常 / 摸鱼 ⇧⌘M")
            .accessibilityLabel("切换摸鱼模式")
        }
    }

    private var sectionSwitcher: some View {
        HStack {
            Spacer(minLength: 0)
            MUSegmented(
                selection: Binding(
                    get: { model.section },
                    set: { next in
                        model.section = next
                        model.onSectionChanged?(next)
                    }
                ),
                options: [(0, "排版"), (1, "外观"), (2, "小窗"), (3, "操作")],
                compact: true
            )
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var sectionBody: some View {
        switch model.section {
        case 0: typographySection
        case 1: appearanceSection
        case 2: stealthSection
        default: controlsSection
        }
    }

    // MARK: - Section 0: Typography

    private var typographySection: some View {
        let stealth = model.tab == 1
        return MUCard(density: .compact) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Text("目标").muText(.secondary)
                    Spacer(minLength: 8)
                    MUSegmented(
                        selection: Binding(
                            get: { model.tab },
                            set: { next in
                                model.tab = next
                                model.onTabChanged?(next)
                            }
                        ),
                        options: [(0, "正常阅读"), (1, "摸鱼小窗")],
                        compact: true
                    )
                }

                fontPickerWell

                MUElasticSlider(
                    value: Binding(
                        get: { stealth ? model.stealthFontSize : model.fontSize },
                        set: { val in
                            if stealth { model.stealthFontSize = val } else { model.fontSize = val }
                            model.onTypographyValueChanged?(stealth ? 1 : 0, val)
                        }
                    ),
                    in: stealth ? 8...20 : 14...32,
                    step: 1,
                    label: "字号"
                ) { "\(Int($0.rounded())) pt" }

                MUElasticSlider(
                    value: Binding(
                        get: { stealth ? model.stealthLineHeight : model.lineHeight },
                        set: { val in
                            if stealth { model.stealthLineHeight = val } else { model.lineHeight = val }
                            model.onTypographyValueChanged?(stealth ? 5 : 4, val)
                        }
                    ),
                    in: stealth ? 1.0...2.0 : 1.0...2.2,
                    step: 0.05,
                    label: "行高"
                ) { String(format: "%.2f×", $0) }

                MUElasticSlider(
                    value: Binding(
                        get: { stealth ? model.stealthParagraphSpacing : model.paragraphSpacing },
                        set: { val in
                            if stealth { model.stealthParagraphSpacing = val } else { model.paragraphSpacing = val }
                            model.onTypographyValueChanged?(stealth ? 7 : 6, val)
                        }
                    ),
                    in: 0...20,
                    step: 1,
                    label: "段距"
                ) { "\(Int($0.rounded())) pt" }

                if !stealth {
                    MUElasticSlider(
                        value: Binding(
                            get: { model.margin },
                            set: { val in
                                model.margin = val
                                model.onTypographyValueChanged?(8, val)
                            }
                        ),
                        in: 16...90,
                        step: 2,
                        label: "留白"
                    ) { "\(Int($0.rounded())) pt" }
                }
            }
        }
    }

    private var fontPickerWell: some View {
        let options: [(key: String, label: String, font: Font)] = [
            ("serif", "宋体", .custom("Songti SC", size: 20)),
            ("system", "系统", .system(size: 20, weight: .regular)),
            ("kai", "楷体", .custom("Kaiti SC", size: 20)),
            ("mono", "等宽", .system(size: 19, weight: .regular, design: .monospaced)),
        ]
        return MUWell(padding: 4, radius: DS.radiusInput) {
            HStack(spacing: 4) {
                ForEach(options, id: \.key) { item in
                    FontSwatchTile(
                        title: item.label,
                        sampleFont: item.font,
                        selected: model.activeFontName == item.key
                    ) {
                        if model.tab == 1 { model.stealthFontName = item.key } else { model.fontName = item.key }
                        model.onFontSelected?(item.key)
                    }
                }
            }
        }
    }

    // MARK: - Section 1: Appearance

    private var appearanceSection: some View {
        let previewDark = model.previewIsDark(systemDark: colorScheme == .dark)
        let previewCanvas = Color(nsColor: ReaderPalette.canvas(dark: previewDark))
        let previewInk = Color(nsColor: ReaderPalette.ink(dark: previewDark))
        let shape = RoundedRectangle(cornerRadius: DS.radiusInput, style: .continuous)

        return MUCard(density: .compact) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Text("主题").muText(.secondary)
                    Spacer(minLength: 8)
                    MUSegmented(
                        selection: Binding(
                            get: { model.theme },
                            set: { next in
                                model.theme = next
                                model.onThemeChanged?(next)
                            }
                        ),
                        options: [("system", "自动"), ("light", "亮色"), ("dark", "暗色")],
                        compact: true
                    )
                }

                ZStack {
                    shape.fill(previewCanvas)
                    Text("山静日长，读一页书。")
                        .font(previewFont)
                        .foregroundStyle(previewInk.opacity(model.previewTextAlpha))
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .center)
                    if model.previewDimmingAlpha > 0 {
                        shape.fill(Color.black.opacity(model.previewDimmingAlpha))
                            .allowsHitTesting(false)
                    }
                }
                .overlay(shape.strokeBorder(DS.edge, lineWidth: 1))
                .fixedSize(horizontal: false, vertical: true)

                MUElasticSlider(
                    value: Binding(
                        get: { model.brightness },
                        set: { val in
                            model.brightness = val
                            model.onAppearanceValueChanged?(2, val)
                        }
                    ),
                    in: 0...1,
                    step: 0.05,
                    label: "亮度"
                ) { "\(Int(($0 * 100).rounded()))%" }
            }
        }
    }

    private var previewFont: Font {
        switch model.previewFontName {
        case "serif": return .custom("Songti SC", size: 20)
        case "kai": return .custom("Kaiti SC", size: 20)
        case "mono": return .system(size: 18, weight: .regular, design: .monospaced)
        default: return .system(size: 19, weight: .regular)
        }
    }

    // MARK: - Section 2: Stealth Window

    private var stealthSection: some View {
        MUCard(density: .compact) {
            VStack(alignment: .leading, spacing: 14) {
                MUElasticSlider(
                    value: Binding(
                        get: { 1 - model.opacity },
                        set: { val in
                            model.opacity = 1 - val
                            model.onAppearanceValueChanged?(3, val)
                        }
                    ),
                    in: 0...1,
                    step: 0.05,
                    label: "背景透明"
                ) { "\(Int(($0 * 100).rounded()))%" }

                MUElasticSlider(
                    value: Binding(
                        get: { 1 - model.textOpacity },
                        set: { val in
                            model.textOpacity = 1 - val
                            model.onAppearanceValueChanged?(9, val)
                        }
                    ),
                    in: 0...1,
                    step: 0.05,
                    label: "文字透明"
                ) { "\(Int(($0 * 100).rounded()))%" }

                Toggle(isOn: Binding(
                    get: { model.adaptiveText },
                    set: { val in
                        model.adaptiveText = val
                        model.onToggleAdaptive?(val)
                    }
                )) {
                    Text("自动文字对比度").muText(.body)
                }
                .toggleStyle(MULiquidToggleStyle(compact: true))
                .accessibilityValue(model.adaptiveText ? "已开启" : "已关闭")

                if model.adaptiveText {
                    HStack(spacing: 8) {
                        contrastStatusPill
                        Spacer(minLength: 6)
                        if model.contrastStatus == .needsPermission || model.contrastStatus == .unavailable {
                            Button("授权…") {
                                model.onRequestScreenPermission?()
                            }
                            .buttonStyle(MUButtonStyle(kind: .secondary, compact: true))
                        }
                    }
                }

                Toggle(isOn: Binding(
                    get: { model.floating },
                    set: { val in
                        model.floating = val
                        model.onToggleFloating?(val)
                    }
                )) {
                    Text("窗口置顶").muText(.body)
                }
                .toggleStyle(MULiquidToggleStyle(compact: true))
                .accessibilityValue(model.floating ? "已开启" : "已关闭")

                Button("纯文字预设") {
                    model.onClearTextPreset?()
                }
                .buttonStyle(MUButtonStyle(kind: .secondary, compact: true, fullWidth: true))
            }
        }
    }

    private var contrastStatusPill: some View {
        switch model.contrastStatus {
        case .active:
            return MUStatusPill("自适应生效中", tone: .ok)
        case .needsPermission:
            return MUStatusPill("需屏幕读取权限", tone: .warning)
        case .unavailable:
            return MUStatusPill("暂不可用", tone: .muted)
        case .idle:
            return MUStatusPill("透明小窗待机", tone: .muted)
        }
    }

    // MARK: - Section 3: Interactions & Compact Shortcuts

    private var controlsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            MUCard(density: .compact) {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle(isOn: Binding(
                        get: { model.arrowVisibilityEnabled },
                        set: { val in
                            model.arrowVisibilityEnabled = val
                            model.onInteractionOptionChanged?("ArrowVisibilityEnabled", val)
                        }
                    )) {
                        HStack(spacing: 6) {
                            Text("切换显隐").muText(.body)
                            MUKbd("←+→")
                        }
                    }
                    .toggleStyle(MULiquidToggleStyle(compact: true))
                    .accessibilityLabel("切换显隐 ←+→")
                    .accessibilityValue(model.arrowVisibilityEnabled ? "已开启" : "已关闭")

                    if model.arrowVisibilityEnabled {
                        HStack(spacing: 8) {
                            if model.accessibilityTrusted {
                                MUStatusPill("跨应用已授权", tone: .ok)
                            } else {
                                MUStatusPill("跨应用需辅助功能权限", tone: .warning)
                            }
                            Spacer(minLength: 6)
                            if !model.accessibilityTrusted {
                                Button("授权…") {
                                    model.onRequestAccessibilityPermission?()
                                }
                                .buttonStyle(MUButtonStyle(kind: .secondary, compact: true))
                            }
                        }
                    }

                    Toggle(isOn: Binding(
                        get: { model.doubleClickVisibilityEnabled },
                        set: { val in
                            model.doubleClickVisibilityEnabled = val
                            model.onInteractionOptionChanged?("DoubleClickVisibilityEnabled", val)
                        }
                    )) {
                        Text("双击小窗视觉隐藏").muText(.body)
                    }
                    .toggleStyle(MULiquidToggleStyle(compact: true))
                    .accessibilityValue(model.doubleClickVisibilityEnabled ? "已开启" : "已关闭")

                    Toggle(isOn: Binding(
                        get: { model.revealHighlightEnabled },
                        set: { val in
                            model.revealHighlightEnabled = val
                            model.onInteractionOptionChanged?("RevealHighlightEnabled", val)
                        }
                    )) {
                        Text("唤起高亮定位").muText(.body)
                    }
                    .toggleStyle(MULiquidToggleStyle(compact: true))
                    .accessibilityValue(model.revealHighlightEnabled ? "已开启" : "已关闭")
                }
            }

            MUCard(density: .compact) {
                VStack(alignment: .leading, spacing: 8) {
                    MUCaption(title: "快捷键", icon: "keyboard")
                    MUWell(padding: 10, radius: DS.radiusCompact) {
                        VStack(spacing: 7) {
                            shortcutRow("翻页", keys: ["←", "→", "Space"])
                            shortcutRow("切章", keys: ["⌘[", "⌘]"])
                            shortcutRow("目录 / 设置", keys: ["⌘F", "⌘,"])
                            shortcutRow("字号", keys: ["⌘+", "⌘−"])
                            shortcutRow("亮度 / 透明", keys: ["⌥⌘↑↓", "⌥⌘←→"])
                            shortcutRow("翻页 / 摸鱼", keys: ["⇧⌘P", "⇧⌘M"])
                            shortcutRow("隐藏", keys: ["Esc"])
                        }
                    }
                }
            }
        }
    }

    private func shortcutRow(_ label: String, keys: [String]) -> some View {
        HStack(spacing: 6) {
            Text(label).muText(.secondary)
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                ForEach(keys, id: \.self) { key in
                    MUKbd(key)
                }
            }
        }
    }
}

private struct ThemeQuickMenu: View {
    let theme: String
    let onSelect: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hover = false

    private var icon: String {
        theme == "system" ? "circle.lefthalf.filled" : (theme == "dark" ? "moon.fill" : "sun.max.fill")
    }

    var body: some View {
        Menu {
            ForEach([("system", "跟随系统", "circle.lefthalf.filled"), ("light", "亮色", "sun.max"), ("dark", "暗色", "moon")], id: \.0) { item in
                Button {
                    onSelect(item.0)
                } label: {
                    if theme == item.0 {
                        Label(item.1, systemImage: "checkmark")
                    } else {
                        Label(item.1, systemImage: item.2)
                    }
                }
            }
        } label: {
            Image(systemName: icon)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(hover ? DS.ink : DS.ink3)
                .frame(width: 28, height: 28)
                .background(hover ? DS.wash : Color.clear, in: Circle())
                .contentShape(Circle())
                .onHover { hover = $0 }
                .animation(reduceMotion ? nil : DS.ease, value: hover)
        }
        .menuStyle(.button)
        .buttonStyle(.muPlain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("外观主题")
        .accessibilityLabel("外观主题")
    }
}

private struct FontSwatchTile: View {
    let title: String
    let sampleFont: Font
    let selected: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Text("阅")
                    .font(sampleFont)
                    .foregroundStyle(selected ? DS.ink : (hover ? DS.ink2 : DS.ink3))
                Text(title)
                    .muText(selected ? .controlActive : .controlInactive)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 54)
            .background(
                selected ? DS.raised : (hover ? DS.wash2 : Color.clear),
                in: RoundedRectangle(cornerRadius: DS.radiusCompact, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.radiusCompact, style: .continuous)
                    .strokeBorder(selected ? DS.edgeStrong : Color.clear, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: DS.radiusCompact, style: .continuous))
        }
        .buttonStyle(.muPlain)
        .onHover { hover = $0 }
        .animation(reduceMotion ? nil : DS.ease, value: hover)
        .animation(reduceMotion ? nil : DS.ease, value: selected)
        .accessibilityLabel("\(title)字体")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
