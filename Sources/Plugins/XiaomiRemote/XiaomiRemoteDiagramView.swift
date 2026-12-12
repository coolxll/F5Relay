import Cocoa

/// 小米遥控器 2 Pro (RC003) 示意图中参与标注的 6 个核心按键
/// 按自上而下的无交叉引导线顺序排布：电源 -> 语音 -> 返回 -> 主页 -> TV -> 菜单
enum XiaomiRemoteDiagramKey: CaseIterable, Equatable {
    case power
    case voice
    case back
    case home
    case tv
    case menu

    var label: String {
        switch self {
        case .power: return "电源键"
        case .voice: return "语音键"
        case .back:  return "返回键"
        case .home:  return "主页键"
        case .tv:    return "TV 键"
        case .menu:  return "菜单键"
        }
    }

    var isCustomizable: Bool {
        self != .voice
    }
}

/// 轻量鼠标悬停感知与克制高亮行容器，与左侧遥控器物理按键双向联动
private final class XiaomiCalloutRowView: NSView {
    let key: XiaomiRemoteDiagramKey
    var onHoverChanged: ((XiaomiRemoteDiagramKey, Bool) -> Void)?
    var onClick: ((XiaomiRemoteDiagramKey) -> Void)?

    private var trackingAreaRef: NSTrackingArea?
    private weak var interactivePopup: NSPopUpButton?
    private let dotView = NSView()
    private let titleLabel: NSTextField
    private var isDimmedState = false
    private var isHighlightedState = false

    init(key: XiaomiRemoteDiagramKey, control: NSView) {
        self.key = key
        self.interactivePopup = control as? NSPopUpButton
        self.titleLabel = NSTextField(labelWithString: key.label)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true

        dotView.translatesAutoresizingMaskIntoConstraints = false
        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 2.5

        titleLabel.font = NSFont.systemFont(ofSize: 12, weight: key == .voice ? .medium : .regular)
        titleLabel.textColor = .labelColor
        titleLabel.alignment = .left
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        control.translatesAutoresizingMaskIntoConstraints = false
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        if control is NSPopUpButton || control is NSTextField {
            control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }

        let rowStack = NSStackView(views: [dotView, titleLabel, control])
        rowStack.orientation = .horizontal
        rowStack.distribution = .fill
        rowStack.alignment = .centerY
        rowStack.spacing = 7
        rowStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rowStack)

        NSLayoutConstraint.activate([
            dotView.widthAnchor.constraint(equalToConstant: 5.0),
            dotView.heightAnchor.constraint(equalToConstant: 5.0),
            titleLabel.widthAnchor.constraint(equalToConstant: 44),
            rowStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            rowStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            rowStack.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            rowStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 32)
        ])

        refreshAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setDimmed(_ dimmed: Bool) {
        guard isDimmedState != dimmed else { return }
        isDimmedState = dimmed
        refreshAppearance()
    }

    func setHighlighted(_ highlighted: Bool) {
        guard isHighlightedState != highlighted else { return }
        isHighlightedState = highlighted
        refreshAppearance()
    }

    private func refreshAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let accent = NSColor.controlAccentColor
            if isHighlightedState {
                layer?.backgroundColor = accent.withAlphaComponent(0.09).cgColor
                dotView.layer?.backgroundColor = accent.cgColor
                dotView.alphaValue = 1.0
                titleLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
                titleLabel.textColor = .labelColor
                titleLabel.alphaValue = 1.0
            } else {
                layer?.backgroundColor = NSColor.clear.cgColor
                dotView.layer?.backgroundColor = NSColor.tertiaryLabelColor.withAlphaComponent(isDimmedState ? 0.28 : 0.52).cgColor
                dotView.alphaValue = 1.0
                titleLabel.font = NSFont.systemFont(ofSize: 12, weight: key == .voice ? .medium : .regular)
                titleLabel.textColor = .labelColor
                titleLabel.alphaValue = isDimmedState ? 0.50 : 1.0
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    override func updateLayer() {
        super.updateLayer()
        refreshAppearance()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if let popup = interactivePopup, hit === popup || hit.isDescendant(of: popup) {
            return hit
        }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        onClick?(key)
        super.mouseDown(with: event)
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHoverChanged?(key, true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHoverChanged?(key, false)
    }
}

/// 左侧小米蓝牙语音遥控器 2 Pro (RC003) 工业设计级 CoreGraphics 矢量示意图 + 无交叉引导线 + 右侧按键映射面板
/// 100% 原生 CoreGraphics 矢量绘制，自动适配浅色/深色模式与 Retina 显示，无外部图片依赖。
final class XiaomiRemoteDiagramView: NSView {
    override var isFlipped: Bool { true }

    // MARK: - Studio Stage & 1:1 RC003 Geometry

    private let viewPreferredHeight: CGFloat = 344
    private let studioStageRect = CGRect(x: 0, y: 2, width: 118, height: 340)
    /// 严格按 RC003 真实长宽比 1 : 4.13 (74 × 306pt) 居中置于左侧摄影棚台面内
    private let remoteBodyRect = CGRect(x: 22, y: 18, width: 74, height: 306)
    private let diagramColumnWidth: CGFloat = 172

    // MARK: - Subviews & State

    private var rowViewsByKey: [XiaomiRemoteDiagramKey: XiaomiCalloutRowView] = [:]
    private var popupsByKey: [XiaomiRemoteDiagramKey: NSPopUpButton] = [:]
    private let rightContainer = NSStackView()
    private let voiceBadgeBox = NSBox()
    private let voiceBadgeLabel = NSTextField(labelWithString: "按住说话 · 蓝牙直连")
    private var remoteTrackingArea: NSTrackingArea?

    private var rowHoveredKey: XiaomiRemoteDiagramKey?
    private var remoteHoveredKey: XiaomiRemoteDiagramKey?
    private var flashedKey: XiaomiRemoteDiagramKey?
    private var flashGeneration: UInt64 = 0
    private var explicitHighlightedKey: XiaomiRemoteDiagramKey?
    private var isShowingPointingHandCursor = false

    var highlightedKey: XiaomiRemoteDiagramKey? {
        get {
            explicitHighlightedKey ?? flashedKey ?? remoteHoveredKey ?? rowHoveredKey
        }
        set {
            let oldResolved = highlightedKey
            explicitHighlightedKey = newValue
            if newValue == nil {
                remoteHoveredKey = nil
                rowHoveredKey = nil
                flashedKey = nil
            }
            if oldResolved != highlightedKey {
                syncHighlightState()
            }
        }
    }

    var isKeyMappingEnabled: Bool = true {
        didSet {
            if oldValue != isKeyMappingEnabled {
                updateDimming()
                needsDisplay = true
            }
        }
    }

    var isSectionEnabled: Bool = true {
        didSet {
            if oldValue != isSectionEnabled {
                updateDimming()
                needsDisplay = true
            }
        }
    }

    // MARK: - Initialization

    init(
        powerPopup: NSPopUpButton,
        backPopup: NSPopUpButton,
        homePopup: NSPopUpButton,
        menuPopup: NSPopUpButton,
        tvPopup: NSPopUpButton
    ) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        popupsByKey = [
            .power: powerPopup,
            .back: backPopup,
            .home: homePopup,
            .tv: tvPopup,
            .menu: menuPopup
        ]

        rightContainer.orientation = .vertical
        rightContainer.alignment = .leading
        rightContainer.distribution = .fill
        rightContainer.spacing = 0
        rightContainer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rightContainer)

        let sectionHeader = NSTextField(labelWithString: "按键功能映射")
        sectionHeader.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        sectionHeader.textColor = .secondaryLabelColor
        sectionHeader.translatesAutoresizingMaskIntoConstraints = false

        let headerWrapper = NSView()
        headerWrapper.translatesAutoresizingMaskIntoConstraints = false
        headerWrapper.addSubview(sectionHeader)
        NSLayoutConstraint.activate([
            sectionHeader.leadingAnchor.constraint(equalTo: headerWrapper.leadingAnchor, constant: 8),
            sectionHeader.trailingAnchor.constraint(lessThanOrEqualTo: headerWrapper.trailingAnchor),
            sectionHeader.topAnchor.constraint(equalTo: headerWrapper.topAnchor),
            sectionHeader.bottomAnchor.constraint(equalTo: headerWrapper.bottomAnchor, constant: -8)
        ])
        rightContainer.addArrangedSubview(headerWrapper)
        headerWrapper.trailingAnchor.constraint(equalTo: rightContainer.trailingAnchor).isActive = true

        let rowsStack = NSStackView()
        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.distribution = .fill
        rowsStack.spacing = 10
        rowsStack.translatesAutoresizingMaskIntoConstraints = false

        let voiceBadge = configureVoiceBadge()

        let entries: [(XiaomiRemoteDiagramKey, NSView)] = [
            (.power, powerPopup),
            (.voice, voiceBadge),
            (.back, backPopup),
            (.home, homePopup),
            (.tv, tvPopup),
            (.menu, menuPopup)
        ]

        for (key, control) in entries {
            let row = XiaomiCalloutRowView(key: key, control: control)
            row.onHoverChanged = { [weak self] hoveredKey, isInside in
                guard let self else { return }
                let previous = self.highlightedKey
                self.explicitHighlightedKey = nil
                if isInside {
                    self.rowHoveredKey = hoveredKey
                } else if self.rowHoveredKey == hoveredKey {
                    self.rowHoveredKey = nil
                }
                if previous != self.highlightedKey {
                    self.syncHighlightState()
                }
            }
            row.onClick = { [weak self] clickedKey in
                self?.flashHighlight(for: clickedKey)
            }
            rowsStack.addArrangedSubview(row)
            row.trailingAnchor.constraint(equalTo: rowsStack.trailingAnchor).isActive = true
            rowViewsByKey[key] = row
        }

        rightContainer.addArrangedSubview(rowsStack)
        rowsStack.trailingAnchor.constraint(equalTo: rightContainer.trailingAnchor).isActive = true

        let footerHint = NSTextField(labelWithString: "悬停或点击遥控器按键可定位映射")
        footerHint.font = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        footerHint.textColor = .tertiaryLabelColor
        footerHint.lineBreakMode = .byTruncatingTail
        footerHint.maximumNumberOfLines = 1
        footerHint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        footerHint.translatesAutoresizingMaskIntoConstraints = false

        let footerWrapper = NSView()
        footerWrapper.translatesAutoresizingMaskIntoConstraints = false
        footerWrapper.addSubview(footerHint)
        NSLayoutConstraint.activate([
            footerHint.leadingAnchor.constraint(equalTo: footerWrapper.leadingAnchor, constant: 8),
            footerHint.trailingAnchor.constraint(lessThanOrEqualTo: footerWrapper.trailingAnchor),
            footerHint.topAnchor.constraint(equalTo: footerWrapper.topAnchor, constant: 10),
            footerHint.bottomAnchor.constraint(equalTo: footerWrapper.bottomAnchor)
        ])
        rightContainer.addArrangedSubview(footerWrapper)
        footerWrapper.trailingAnchor.constraint(equalTo: rightContainer.trailingAnchor).isActive = true

        let preferredHeight = heightAnchor.constraint(equalToConstant: viewPreferredHeight)
        preferredHeight.priority = .defaultLow

        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: viewPreferredHeight),
            preferredHeight,
            rightContainer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: diagramColumnWidth),
            rightContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            rightContainer.centerYAnchor.constraint(equalTo: centerYAnchor),
            rightContainer.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 6),
            rightContainer.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -6)
        ])

        refreshVoiceBadgeAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func flashHighlight(for key: XiaomiRemoteDiagramKey) {
        let previous = highlightedKey
        explicitHighlightedKey = nil
        flashedKey = key
        flashGeneration &+= 1
        let expectedGen = flashGeneration
        if previous != highlightedKey {
            syncHighlightState()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            guard let self, self.flashGeneration == expectedGen else { return }
            let before = self.highlightedKey
            self.flashedKey = nil
            if before != self.highlightedKey {
                self.syncHighlightState()
            }
        }
    }

    override func layout() {
        super.layout()
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshVoiceBadgeAppearance()
        needsDisplay = true
    }

    // MARK: - Bidirectional Mouse Interaction on Remote Hardware

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = remoteTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: studioStageRect,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        remoteTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let pt = convert(event.locationInWindow, from: nil)
        updateRemoteHover(at: pt)
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        let pt = convert(event.locationInWindow, from: nil)
        updateRemoteHover(at: pt)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if remoteHoveredKey != nil {
            let previous = highlightedKey
            remoteHoveredKey = nil
            if previous != highlightedKey {
                syncHighlightState()
            }
        }
        if isShowingPointingHandCursor {
            isShowingPointingHandCursor = false
            NSCursor.arrow.set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        guard let hitKey = hitTestRemoteButton(at: pt) else {
            super.mouseDown(with: event)
            return
        }

        flashHighlight(for: hitKey)
        if hitKey.isCustomizable,
           isKeyActive(hitKey),
           let popup = popupsByKey[hitKey],
           popup.isEnabled {
            window?.makeFirstResponder(popup)
            popup.performClick(nil)
        }
    }

    private func updateRemoteHover(at point: CGPoint) {
        let hit = hitTestRemoteButton(at: point)
        if hit != remoteHoveredKey {
            let previous = highlightedKey
            explicitHighlightedKey = nil
            remoteHoveredKey = hit
            if previous != highlightedKey {
                syncHighlightState()
            }
        }
        let shouldPoint = (hit != nil && hit!.isCustomizable && isKeyActive(hit!))
        if shouldPoint != isShowingPointingHandCursor {
            isShowingPointingHandCursor = shouldPoint
            (shouldPoint ? NSCursor.pointingHand : NSCursor.arrow).set()
        }
    }

    private func hitTestRemoteButton(at point: CGPoint) -> XiaomiRemoteDiagramKey? {
        guard studioStageRect.contains(point) else { return nil }
        for key in XiaomiRemoteDiagramKey.allCases {
            let center = buttonCenter(for: key)
            let radius = buttonRadius(for: key) + 3.0
            let dx = point.x - center.x
            let dy = point.y - center.y
            if dx * dx + dy * dy <= radius * radius {
                return key
            }
        }
        return nil
    }

    private func syncHighlightState() {
        let current = highlightedKey
        for (key, row) in rowViewsByKey {
            row.setHighlighted(current == key)
        }
        needsDisplay = true
    }

    private func updateDimming() {
        for (key, row) in rowViewsByKey {
            if key.isCustomizable {
                row.setDimmed(!(isSectionEnabled && isKeyMappingEnabled))
            } else {
                row.setDimmed(!isSectionEnabled)
            }
        }
        refreshVoiceBadgeAppearance()
    }

    private func configureVoiceBadge() -> NSView {
        voiceBadgeBox.boxType = .custom
        voiceBadgeBox.cornerRadius = 5.5
        voiceBadgeBox.borderWidth = 0.75
        voiceBadgeBox.contentViewMargins = .zero
        voiceBadgeBox.translatesAutoresizingMaskIntoConstraints = false

        voiceBadgeLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        voiceBadgeLabel.lineBreakMode = .byTruncatingTail
        voiceBadgeLabel.maximumNumberOfLines = 1
        voiceBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        voiceBadgeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        voiceBadgeLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        if let content = voiceBadgeBox.contentView {
            content.addSubview(voiceBadgeLabel)
            NSLayoutConstraint.activate([
                voiceBadgeLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 9),
                voiceBadgeLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -9),
                voiceBadgeLabel.topAnchor.constraint(equalTo: content.topAnchor, constant: 4.5),
                voiceBadgeLabel.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -4.5)
            ])
        }
        return voiceBadgeBox
    }

    private func refreshVoiceBadgeAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let tint = NSColor.systemBlue
            let active = isSectionEnabled
            let fillAlpha: CGFloat = isDarkMode ? (active ? 0.14 : 0.06) : (active ? 0.085 : 0.04)
            let borderAlpha: CGFloat = isDarkMode ? (active ? 0.40 : 0.18) : (active ? 0.28 : 0.14)
            voiceBadgeBox.fillColor = tint.withAlphaComponent(fillAlpha)
            voiceBadgeBox.borderColor = tint.withAlphaComponent(borderAlpha)
            voiceBadgeLabel.textColor = active
                ? (isDarkMode ? NSColor(srgbRed: 0.38, green: 0.70, blue: 1.0, alpha: 1.0) : tint)
                : NSColor.secondaryLabelColor.withAlphaComponent(0.6)
        }
    }

    // MARK: - Normalized RC003 Hardware Coordinates

    private func bodyPoint(_ nx: CGFloat, _ ny: CGFloat) -> CGPoint {
        CGPoint(
            x: remoteBodyRect.minX + nx * remoteBodyRect.width,
            y: remoteBodyRect.minY + ny * remoteBodyRect.height
        )
    }

    private func buttonCenter(for key: XiaomiRemoteDiagramKey) -> CGPoint {
        switch key {
        case .power: return bodyPoint(0.236, 0.058)
        case .voice: return bodyPoint(0.763, 0.058)
        case .back:  return bodyPoint(0.287, 0.359)
        case .home:  return bodyPoint(0.287, 0.452)
        case .tv:    return bodyPoint(0.707, 0.547)
        case .menu:  return bodyPoint(0.287, 0.546)
        }
    }

    private func buttonRadius(for key: XiaomiRemoteDiagramKey) -> CGFloat {
        let w = remoteBodyRect.width
        switch key {
        case .power: return (0.227 * w) * 0.5
        case .voice: return (0.228 * w) * 0.5
        case .back:  return (0.331 * w) * 0.5
        case .home:  return (0.331 * w) * 0.5
        case .menu:  return (0.331 * w) * 0.5
        case .tv:    return (0.335 * w) * 0.5
        }
    }

    private func isKeyActive(_ key: XiaomiRemoteDiagramKey) -> Bool {
        if !isSectionEnabled { return false }
        return key.isCustomizable ? isKeyMappingEnabled : true
    }

    private var isDarkMode: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private func srgb(_ hex: UInt32, alpha: CGFloat = 1.0) -> CGColor {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha).cgColor
    }

    // MARK: - CoreGraphics Vector Studio Render

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.drawStudioPlinth(in: ctx)
            self.drawRemoteAluminumBody(in: ctx)
            self.drawTopUtilityPair(in: ctx)
            self.drawSculpturalDPad(in: ctx)
            self.drawControlGrid(in: ctx)
            self.drawButtonStateOverlays(in: ctx)
            self.drawLeaderLines(in: ctx)
        }
    }

    // MARK: 1. Studio Plinth / Stage

    private func drawStudioPlinth(in ctx: CGContext) {
        let stageRadius: CGFloat = 9.0
        let stagePath = CGPath(
            roundedRect: studioStageRect,
            cornerWidth: stageRadius,
            cornerHeight: stageRadius,
            transform: nil
        )

        ctx.saveGState()
        let baseFill = isDarkMode
            ? NSColor.white.withAlphaComponent(0.04)
            : NSColor.labelColor.withAlphaComponent(0.034)
        ctx.setFillColor(baseFill.cgColor)
        ctx.addPath(stagePath)
        ctx.fillPath()

        // Soft top-down radial studio spotlight behind the aluminum wand
        ctx.addPath(stagePath)
        ctx.clip()
        let spotCenter = CGPoint(x: studioStageRect.midX, y: studioStageRect.minY + 95)
        let spotColors: [CGColor] = isDarkMode
            ? [NSColor.white.withAlphaComponent(0.045).cgColor, NSColor.white.withAlphaComponent(0.0).cgColor]
            : [NSColor.white.withAlphaComponent(0.45).cgColor, NSColor.white.withAlphaComponent(0.0).cgColor]
        if let spotGrad = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: spotColors as CFArray,
            locations: [0.0, 1.0]
        ) {
            ctx.drawRadialGradient(
                spotGrad,
                startCenter: spotCenter,
                startRadius: 6,
                endCenter: spotCenter,
                endRadius: 125,
                options: [.drawsAfterEndLocation]
            )
        }
        ctx.restoreGState()

        // Crisp 0.5pt hairline stage border
        ctx.saveGState()
        let borderRect = studioStageRect.insetBy(dx: 0.25, dy: 0.25)
        let borderPath = CGPath(
            roundedRect: borderRect,
            cornerWidth: stageRadius - 0.25,
            cornerHeight: stageRadius - 0.25,
            transform: nil
        )
        ctx.addPath(borderPath)
        ctx.setStrokeColor(NSColor.separatorColor.withAlphaComponent(0.45).cgColor)
        ctx.setLineWidth(0.5)
        ctx.strokePath()
        ctx.restoreGState()

        // Whisper-quiet hardware model stamp tucked cleanly below the wand
        let captionAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 8.5, weight: .medium),
            .foregroundColor: NSColor.tertiaryLabelColor.withAlphaComponent(0.85),
            .kern: 1.15
        ]
        let caption = NSAttributedString(string: "RC003", attributes: captionAttrs)
        let captionSize = caption.size()
        let captionOrigin = CGPoint(
            x: studioStageRect.midX - captionSize.width * 0.5,
            y: studioStageRect.maxY - captionSize.height - 4.0
        )
        caption.draw(at: captionOrigin)
    }

    // MARK: 2. Brushed Satin-Matte Champagne-Silver Anodized Aluminum Body

    private func drawRemoteAluminumBody(in ctx: CGContext) {
        let cornerR = 0.055 * remoteBodyRect.width
        let bodyPath = CGPath(
            roundedRect: remoteBodyRect,
            cornerWidth: cornerR,
            cornerHeight: cornerR,
            transform: nil
        )

        // Two-layer physical studio drop shadow (broad ambient + tight contact shadow)
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -5.5),
            blur: 13.0,
            color: NSColor.black.withAlphaComponent(isDarkMode ? 0.44 : 0.16).cgColor
        )
        ctx.setFillColor(srgb(0xB4B1A8))
        ctx.addPath(bodyPath)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -1.8),
            blur: 3.2,
            color: NSColor.black.withAlphaComponent(isDarkMode ? 0.50 : 0.19).cgColor
        )
        ctx.setFillColor(srgb(0xB4B1A8))
        ctx.addPath(bodyPath)
        ctx.fillPath()
        ctx.restoreGState()

        // Multi-stop horizontal cylindrical metallic anodized gradient
        ctx.saveGState()
        ctx.addPath(bodyPath)
        ctx.clip()

        let metalColors: [CGColor] = [
            srgb(0x7D7973), // 0.00 left dark chamfered rim
            srgb(0xE2E0DA), // 0.07 left specular roll-off
            srgb(0xBCB9B0), // 0.22 warm satin aluminum
            srgb(0xB1AEA5), // 0.50 flat satin face
            srgb(0xB9B6AD), // 0.78 warm satin aluminum
            srgb(0xDFDDD7), // 0.93 right specular roll-off
            srgb(0x79756F)  // 1.00 right dark chamfered rim
        ]
        let metalLocations: [CGFloat] = [0.00, 0.07, 0.22, 0.50, 0.78, 0.93, 1.00]
        if let metalGrad = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: metalColors as CFArray,
            locations: metalLocations
        ) {
            ctx.drawLinearGradient(
                metalGrad,
                start: CGPoint(x: remoteBodyRect.minX, y: remoteBodyRect.midY),
                end: CGPoint(x: remoteBodyRect.maxX, y: remoteBodyRect.midY),
                options: []
            )
        }

        // Subtle vertical top-to-bottom ambient studio light gradient
        let ambientColors: [CGColor] = [
            NSColor.white.withAlphaComponent(0.12).cgColor,
            NSColor.white.withAlphaComponent(0.02).cgColor,
            NSColor.black.withAlphaComponent(0.02).cgColor,
            NSColor.black.withAlphaComponent(0.08).cgColor
        ]
        if let ambientGrad = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: ambientColors as CFArray,
            locations: [0.00, 0.35, 0.72, 1.00]
        ) {
            ctx.drawLinearGradient(
                ambientGrad,
                start: CGPoint(x: remoteBodyRect.midX, y: remoteBodyRect.minY),
                end: CGPoint(x: remoteBodyRect.midX, y: remoteBodyRect.maxY),
                options: []
            )
        }

        // Ultra-fine deterministic brushed vertical micro-grain sheen
        ctx.setLineWidth(0.5)
        let grainStartX = remoteBodyRect.minX + 4.5
        let grainEndX = remoteBodyRect.maxX - 4.5
        var gx = grainStartX
        var idx = 0
        while gx < grainEndX {
            let alpha: CGFloat = (idx % 3 == 0) ? 0.028 : 0.016
            let color = (idx % 2 == 0)
                ? NSColor.white.withAlphaComponent(alpha).cgColor
                : NSColor.black.withAlphaComponent(alpha * 0.8).cgColor
            ctx.setStrokeColor(color)
            ctx.move(to: CGPoint(x: gx, y: remoteBodyRect.minY + 1))
            ctx.addLine(to: CGPoint(x: gx, y: remoteBodyRect.maxY - 1))
            ctx.strokePath()
            gx += 2.2
            idx += 1
        }

        // Top bezel horizontal catchlight + bottom chamfer depth edge
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.36).cgColor)
        ctx.setLineWidth(0.85)
        ctx.move(to: CGPoint(x: remoteBodyRect.minX + cornerR * 0.7, y: remoteBodyRect.minY + 0.65))
        ctx.addLine(to: CGPoint(x: remoteBodyRect.maxX - cornerR * 0.7, y: remoteBodyRect.minY + 0.65))
        ctx.strokePath()

        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.24).cgColor)
        ctx.setLineWidth(0.85)
        ctx.move(to: CGPoint(x: remoteBodyRect.minX + cornerR * 0.7, y: remoteBodyRect.maxY - 0.65))
        ctx.addLine(to: CGPoint(x: remoteBodyRect.maxX - cornerR * 0.7, y: remoteBodyRect.maxY - 0.65))
        ctx.strokePath()

        ctx.restoreGState()

        // Crisp 0.5pt inner chamfer highlight rim
        ctx.saveGState()
        let innerRimRect = remoteBodyRect.insetBy(dx: 0.75, dy: 0.75)
        let innerRimPath = CGPath(
            roundedRect: innerRimRect,
            cornerWidth: max(1.0, cornerR - 0.75),
            cornerHeight: max(1.0, cornerR - 0.75),
            transform: nil
        )
        ctx.addPath(innerRimPath)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.26).cgColor)
        ctx.setLineWidth(0.5)
        ctx.strokePath()
        ctx.restoreGState()

        // Precision outer aluminum edge contour
        ctx.saveGState()
        ctx.addPath(bodyPath)
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(isDarkMode ? 0.42 : 0.22).cgColor)
        ctx.setLineWidth(0.5)
        ctx.strokePath()
        ctx.restoreGState()
    }

    // MARK: 3. Row 1 — Body-Colored Satin Metallic Utility Pair (Power & Voice)

    private func drawTopUtilityPair(in ctx: CGContext) {
        drawMetallicUtilityButton(for: .power, in: ctx)
        drawMetallicUtilityButton(for: .voice, in: ctx)
    }

    private func drawMetallicUtilityButton(for key: XiaomiRemoteDiagramKey, in ctx: CGContext) {
        let center = buttonCenter(for: key)
        let r = buttonRadius(for: key)
        let active = isKeyActive(key)
        let highlighted = (highlightedKey == key)

        // Recessed machined dark perimeter groove (~1.0pt)
        ctx.saveGState()
        let grooveRect = CGRect(x: center.x - r - 0.95, y: center.y - r - 0.95, width: (r + 0.95) * 2, height: (r + 0.95) * 2)
        ctx.setFillColor(srgb(0x4B4843, alpha: 0.88))
        ctx.fillEllipse(in: grooveRect)

        // Subtle lower-right aluminum seat highlight lip
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.32).cgColor)
        ctx.setLineWidth(0.55)
        ctx.addArc(
            center: center,
            radius: r + 1.0,
            startAngle: 0.15 * .pi,
            endAngle: 0.85 * .pi,
            clockwise: false
        )
        ctx.strokePath()
        ctx.restoreGState()

        // Body-colored satin champagne-silver circular cap
        let capRect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
        let capPath = CGPath(ellipseIn: capRect, transform: nil)

        ctx.saveGState()
        ctx.addPath(capPath)
        ctx.clip()
        let capColors: [CGColor] = [
            srgb(0xD3D0C8),
            srgb(0xBDBAB1),
            srgb(0xABA89F)
        ]
        if let capGrad = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: capColors as CFArray,
            locations: [0.0, 0.55, 1.0]
        ) {
            ctx.drawLinearGradient(
                capGrad,
                start: CGPoint(x: capRect.minX, y: capRect.minY),
                end: CGPoint(x: capRect.maxX, y: capRect.maxY),
                options: []
            )
        }
        ctx.restoreGState()

        // Fine top-arc specular rim on metallic cap
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.45).cgColor)
        ctx.setLineWidth(0.55)
        ctx.addArc(
            center: center,
            radius: r - 0.35,
            startAngle: 1.15 * .pi,
            endAngle: 1.85 * .pi,
            clockwise: false
        )
        ctx.strokePath()
        ctx.restoreGState()

        // Matte-charcoal #161618 precision icon
        let glyphAlpha: CGFloat = highlighted ? 1.0 : (active ? 0.92 : 0.42)
        let glyphColor = srgb(0x161618, alpha: glyphAlpha)
        ctx.saveGState()
        ctx.setStrokeColor(glyphColor)
        ctx.setFillColor(glyphColor)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        if key == .power {
            ctx.setLineWidth(1.05)
            // Open-top power arc (gap centered at 12 o'clock = -pi/2)
            ctx.addArc(
                center: CGPoint(x: center.x, y: center.y + 0.55),
                radius: 3.45,
                startAngle: -.pi * 0.5 + 0.62,
                endAngle: 1.5 * .pi - 0.62,
                clockwise: false
            )
            ctx.strokePath()
            // Vertical stem protruding slightly through top gap
            ctx.move(to: CGPoint(x: center.x, y: center.y - 4.15))
            ctx.addLine(to: CGPoint(x: center.x, y: center.y - 0.45))
            ctx.strokePath()
        } else {
            // XiaoAi voice icon: thin circular speech-bubble ring with small tail at ~4:30
            // enclosing a crisp oval mic capsule inside a U-cradle
            let bubbleR: CGFloat = 4.95
            let tailAngle: CGFloat = .pi * 0.25 // 4:30 in flipped coords
            let gapHalf: CGFloat = 0.26
            let tailTip = CGPoint(
                x: center.x + (bubbleR + 1.15) * cos(tailAngle + 0.06),
                y: center.y + (bubbleR + 1.15) * sin(tailAngle + 0.06)
            )
            let pStart = CGPoint(
                x: center.x + bubbleR * cos(tailAngle - gapHalf),
                y: center.y + bubbleR * sin(tailAngle - gapHalf)
            )
            let pEnd = CGPoint(
                x: center.x + bubbleR * cos(tailAngle + gapHalf),
                y: center.y + bubbleR * sin(tailAngle + gapHalf)
            )

            ctx.setLineWidth(0.82)
            ctx.move(to: tailTip)
            ctx.addLine(to: pEnd)
            ctx.addArc(
                center: center,
                radius: bubbleR,
                startAngle: tailAngle + gapHalf,
                endAngle: tailAngle + 2.0 * .pi - gapHalf,
                clockwise: false
            )
            ctx.addLine(to: pStart)
            ctx.closePath()
            ctx.strokePath()

            // Oval mic capsule
            let capW: CGFloat = 2.1
            let capH: CGFloat = 3.35
            let micRect = CGRect(
                x: center.x - capW * 0.5,
                y: center.y - 2.35,
                width: capW,
                height: capH
            )
            let micPath = CGPath(roundedRect: micRect, cornerWidth: capW * 0.5, cornerHeight: capW * 0.5, transform: nil)
            ctx.addPath(micPath)
            ctx.fillPath()

            // U-cradle + tiny stand stem
            ctx.setLineWidth(0.78)
            ctx.addArc(
                center: CGPoint(x: center.x, y: center.y - 0.35),
                radius: 2.15,
                startAngle: 0.14,
                endAngle: .pi - 0.14,
                clockwise: false
            )
            ctx.strokePath()
            ctx.move(to: CGPoint(x: center.x, y: center.y + 1.85))
            ctx.addLine(to: CGPoint(x: center.x, y: center.y + 2.95))
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    // MARK: 4. Row 2 — Sculptural Unmarked 5-Way D-Pad + OK

    private func drawSculpturalDPad(in ctx: CGContext) {
        let center = bodyPoint(0.500, 0.209)
        let outerR = (0.840 * remoteBodyRect.width) * 0.5
        let innerR = (0.431 * remoteBodyRect.width) * 0.5

        // Crisp machined outer seat recess + lower aluminum bevel highlight
        ctx.saveGState()
        let seatRect = CGRect(x: center.x - outerR - 1.1, y: center.y - outerR - 1.1, width: (outerR + 1.1) * 2, height: (outerR + 1.1) * 2)
        ctx.setFillColor(srgb(0x2B2926, alpha: 0.72))
        ctx.fillEllipse(in: seatRect)

        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.32).cgColor)
        ctx.setLineWidth(0.65)
        ctx.addArc(
            center: center,
            radius: outerR + 1.15,
            startAngle: 0.12 * .pi,
            endAngle: 0.88 * .pi,
            clockwise: false
        )
        ctx.strokePath()
        ctx.restoreGState()

        // Outer D-Pad ring — completely unmarked matte dark charcoal (#252528 -> #1A1A1C)
        let outerRect = CGRect(x: center.x - outerR, y: center.y - outerR, width: outerR * 2, height: outerR * 2)
        let outerPath = CGPath(ellipseIn: outerRect, transform: nil)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -0.9), blur: 1.6, color: NSColor.black.withAlphaComponent(0.38).cgColor)
        ctx.setFillColor(srgb(0x1E1E21))
        ctx.addPath(outerPath)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(outerPath)
        ctx.clip()
        let dpadColors: [CGColor] = [
            srgb(0x28282C),
            srgb(0x212124),
            srgb(0x19191B)
        ]
        if let dpadGrad = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: dpadColors as CFArray,
            locations: [0.0, 0.52, 1.0]
        ) {
            ctx.drawLinearGradient(
                dpadGrad,
                start: CGPoint(x: outerRect.minX + 6, y: outerRect.minY + 4),
                end: CGPoint(x: outerRect.maxX - 6, y: outerRect.maxY - 4),
                options: []
            )
        }
        ctx.restoreGState()

        // Fine outer rim specular highlight on top-left arc
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.16).cgColor)
        ctx.setLineWidth(0.65)
        ctx.addArc(
            center: center,
            radius: outerR - 0.4,
            startAngle: 1.08 * .pi,
            endAngle: 1.92 * .pi,
            clockwise: false
        )
        ctx.strokePath()
        ctx.restoreGState()

        // Crisp recessed circular trench separating outer ring & OK disc (~1.2pt dark groove #0B0B0D)
        ctx.saveGState()
        let trenchR = innerR + 0.65
        ctx.setStrokeColor(srgb(0x0B0B0D, alpha: 0.96))
        ctx.setLineWidth(1.3)
        ctx.addArc(center: center, radius: trenchR, startAngle: 0, endAngle: 2.0 * .pi, clockwise: false)
        ctx.strokePath()

        // Subtle outer wall highlight on lower half of trench
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.08).cgColor)
        ctx.setLineWidth(0.5)
        ctx.addArc(center: center, radius: trenchR + 0.75, startAngle: 0.15 * .pi, endAngle: 0.85 * .pi, clockwise: false)
        ctx.strokePath()
        ctx.restoreGState()

        // Inner OK disc — completely unmarked matte dark charcoal tactile dome
        let innerRect = CGRect(x: center.x - innerR, y: center.y - innerR, width: innerR * 2, height: innerR * 2)
        let innerPath = CGPath(ellipseIn: innerRect, transform: nil)

        ctx.saveGState()
        ctx.addPath(innerPath)
        ctx.clip()
        let okColors: [CGColor] = [
            srgb(0x2A2A2E),
            srgb(0x212124),
            srgb(0x1A1A1D)
        ]
        if let okGrad = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: okColors as CFArray,
            locations: [0.0, 0.55, 1.0]
        ) {
            ctx.drawLinearGradient(
                okGrad,
                start: CGPoint(x: innerRect.midX, y: innerRect.minY),
                end: CGPoint(x: innerRect.midX, y: innerRect.maxY),
                options: []
            )
        }
        ctx.restoreGState()

        // Subtle inner top-arc highlight on OK disc
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.14).cgColor)
        ctx.setLineWidth(0.6)
        ctx.addArc(
            center: center,
            radius: innerR - 0.35,
            startAngle: 1.14 * .pi,
            endAngle: 1.86 * .pi,
            clockwise: false
        )
        ctx.strokePath()
        ctx.restoreGState()
    }

    // MARK: 5. Rows 3–5 — Two-Column Matte-Black Tactile Control Grid

    private func drawControlGrid(in ctx: CGContext) {
        // Left column circular buttons: Back, Home, Menu
        for key in [XiaomiRemoteDiagramKey.back, .home, .menu] {
            let center = buttonCenter(for: key)
            let r = buttonRadius(for: key)
            let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
            drawMatteBlackCircleCap(in: rect, in: ctx)
            drawGridIcon(for: key, center: center, in: ctx)
        }

        // Right column Rows 3–4: Continuous Vertical Stadium Volume Rocker (+ / -)
        drawVolumeRocker(in: ctx)

        // Right column Row 5: TV circular button
        let tvCenter = buttonCenter(for: .tv)
        let tvR = buttonRadius(for: .tv)
        let tvRect = CGRect(x: tvCenter.x - tvR, y: tvCenter.y - tvR, width: tvR * 2, height: tvR * 2)
        drawMatteBlackCircleCap(in: tvRect, in: ctx)
        drawGridIcon(for: .tv, center: tvCenter, in: ctx)
    }

    private func drawMatteBlackCircleCap(in rect: CGRect, in ctx: CGContext) {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let r = rect.width * 0.5
        let capPath = CGPath(ellipseIn: rect, transform: nil)

        // Recessed dark perimeter socket + lower aluminum catchlight
        ctx.saveGState()
        let socketRect = rect.insetBy(dx: -0.75, dy: -0.75)
        ctx.setFillColor(srgb(0x363430, alpha: 0.78))
        ctx.fillEllipse(in: socketRect)

        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.28).cgColor)
        ctx.setLineWidth(0.55)
        ctx.addArc(center: center, radius: r + 0.85, startAngle: 0.16 * .pi, endAngle: 0.84 * .pi, clockwise: false)
        ctx.strokePath()
        ctx.restoreGState()

        // Soft 0.8pt lower contact shadow
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -0.8), blur: 1.4, color: NSColor.black.withAlphaComponent(0.38).cgColor)
        ctx.setFillColor(srgb(0x1E1E21))
        ctx.addPath(capPath)
        ctx.fillPath()
        ctx.restoreGState()

        // Raised matte dark-charcoal rubberized vertical micro-gradient (#2B2B2E -> #1B1B1E)
        ctx.saveGState()
        ctx.addPath(capPath)
        ctx.clip()
        let capColors: [CGColor] = [
            srgb(0x2B2B2E),
            srgb(0x212124),
            srgb(0x1B1B1E)
        ]
        if let grad = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: capColors as CFArray,
            locations: [0.0, 0.55, 1.0]
        ) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: rect.midX, y: rect.minY),
                end: CGPoint(x: rect.midX, y: rect.maxY),
                options: []
            )
        }
        ctx.restoreGState()

        // Subtle 0.6pt top-arc specular rim (white @ 14%)
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.14).cgColor)
        ctx.setLineWidth(0.6)
        ctx.addArc(
            center: center,
            radius: r - 0.35,
            startAngle: 1.14 * .pi,
            endAngle: 1.86 * .pi,
            clockwise: false
        )
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawVolumeRocker(in ctx: CGContext) {
        let center = bodyPoint(0.708, 0.406)
        let w = 0.333 * remoteBodyRect.width
        let h = 0.175 * remoteBodyRect.height
        let rect = CGRect(x: center.x - w * 0.5, y: center.y - h * 0.5, width: w, height: h)
        let r = w * 0.5
        let pillPath = CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)

        // Recessed dark perimeter socket
        ctx.saveGState()
        let socketRect = rect.insetBy(dx: -0.75, dy: -0.75)
        let socketPath = CGPath(roundedRect: socketRect, cornerWidth: r + 0.75, cornerHeight: r + 0.75, transform: nil)
        ctx.setFillColor(srgb(0x363430, alpha: 0.78))
        ctx.addPath(socketPath)
        ctx.fillPath()
        ctx.restoreGState()

        // Soft 0.8pt lower contact shadow
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -0.8), blur: 1.4, color: NSColor.black.withAlphaComponent(0.38).cgColor)
        ctx.setFillColor(srgb(0x1E1E21))
        ctx.addPath(pillPath)
        ctx.fillPath()
        ctx.restoreGState()

        // Continuous matte-black stadium pill with subtle concave waist shading near y = 0.406 (zero seam)
        ctx.saveGState()
        ctx.addPath(pillPath)
        ctx.clip()
        let rockerColors: [CGColor] = [
            srgb(0x2C2C30), // top + dome highlight
            srgb(0x222225), // upper transition
            srgb(0x18181B), // subtle concave waist at midY
            srgb(0x222225), // lower - dome rise
            srgb(0x1B1B1E)  // bottom edge roll-off
        ]
        if let grad = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: rockerColors as CFArray,
            locations: [0.00, 0.28, 0.50, 0.74, 1.00]
        ) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: rect.midX, y: rect.minY),
                end: CGPoint(x: rect.midX, y: rect.maxY),
                options: []
            )
        }
        ctx.restoreGState()

        // Subtle 0.6pt top-arc specular rim on upper semicircular cap
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.14).cgColor)
        ctx.setLineWidth(0.6)
        ctx.addArc(
            center: CGPoint(x: rect.midX, y: rect.minY + r),
            radius: r - 0.35,
            startAngle: 1.12 * .pi,
            endAngle: 1.88 * .pi,
            clockwise: false
        )
        ctx.strokePath()
        ctx.restoreGState()

        // Crisp pure-white #F2F2F2 '+' and '-' icons
        let plusCenter = bodyPoint(0.708, 0.359)
        let minusCenter = bodyPoint(0.708, 0.453)
        let arm: CGFloat = 3.55

        ctx.saveGState()
        ctx.setStrokeColor(srgb(0xF2F2F2, alpha: isSectionEnabled ? 0.90 : 0.45))
        ctx.setLineWidth(1.1)
        ctx.setLineCap(.round)

        // Plus (+)
        ctx.move(to: CGPoint(x: plusCenter.x - arm, y: plusCenter.y))
        ctx.addLine(to: CGPoint(x: plusCenter.x + arm, y: plusCenter.y))
        ctx.move(to: CGPoint(x: plusCenter.x, y: plusCenter.y - arm))
        ctx.addLine(to: CGPoint(x: plusCenter.x, y: plusCenter.y + arm))

        // Minus (-)
        ctx.move(to: CGPoint(x: minusCenter.x - arm, y: minusCenter.y))
        ctx.addLine(to: CGPoint(x: minusCenter.x + arm, y: minusCenter.y))
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawGridIcon(for key: XiaomiRemoteDiagramKey, center: CGPoint, in ctx: CGContext) {
        let active = isKeyActive(key)
        let highlighted = (highlightedKey == key)
        let alpha: CGFloat = highlighted ? 1.0 : (active ? 0.94 : 0.40)
        let strokeColor = srgb(0xF2F2F2, alpha: alpha)

        ctx.saveGState()
        ctx.setStrokeColor(strokeColor)
        ctx.setLineWidth(1.1)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        switch key {
        case .back:
            // Crisp left chevron '<'
            let dx: CGFloat = 2.0
            let dy: CGFloat = 3.65
            ctx.move(to: CGPoint(x: center.x + dx - 0.35, y: center.y - dy))
            ctx.addLine(to: CGPoint(x: center.x - dx - 0.35, y: center.y))
            ctx.addLine(to: CGPoint(x: center.x + dx - 0.35, y: center.y + dy))
            ctx.strokePath()

        case .home:
            // Hollow pitched-roof house outline (pentagon roof + vertical walls + flat base, no door/chimney)
            let halfW: CGFloat = 4.1
            let topY = center.y - 4.0
            let eaveY = center.y - 0.65
            let baseY = center.y + 3.65
            ctx.move(to: CGPoint(x: center.x, y: topY))
            ctx.addLine(to: CGPoint(x: center.x + halfW, y: eaveY))
            ctx.addLine(to: CGPoint(x: center.x + halfW, y: baseY))
            ctx.addLine(to: CGPoint(x: center.x - halfW, y: baseY))
            ctx.addLine(to: CGPoint(x: center.x - halfW, y: eaveY))
            ctx.closePath()
            ctx.strokePath()

        case .menu:
            // 3 equal crisp horizontal bars (≡)
            let halfW: CGFloat = 4.2
            for dy in [-2.95, 0.0, 2.95] as [CGFloat] {
                ctx.move(to: CGPoint(x: center.x - halfW, y: center.y + dy))
                ctx.addLine(to: CGPoint(x: center.x + halfW, y: center.y + dy))
            }
            ctx.strokePath()

        case .tv:
            // Crisp rounded-rectangle frame enclosing clean uppercase "TV"
            let frameW: CGFloat = 13.4
            let frameH: CGFloat = 9.4
            let frameRect = CGRect(
                x: center.x - frameW * 0.5,
                y: center.y - frameH * 0.5,
                width: frameW,
                height: frameH
            )
            let framePath = CGPath(roundedRect: frameRect, cornerWidth: 1.9, cornerHeight: 1.9, transform: nil)
            ctx.setLineWidth(0.92)
            ctx.addPath(framePath)
            ctx.strokePath()

            let textColor = NSColor(srgbRed: 0.949, green: 0.949, blue: 0.949, alpha: alpha)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 5.7, weight: .semibold),
                .foregroundColor: textColor,
                .kern: 0.25
            ]
            let label = NSAttributedString(string: "TV", attributes: attrs)
            let sz = label.size()
            label.draw(at: CGPoint(x: center.x - sz.width * 0.5, y: center.y - sz.height * 0.5 + 0.15))

        case .power, .voice:
            break
        }
        ctx.restoreGState()
    }

    // MARK: 6. Quiet Voice Indicator & Active Hover Radial Illumination

    private func drawButtonStateOverlays(in ctx: CGContext) {
        let accent = NSColor.controlAccentColor
        let currentHighlighted = highlightedKey

        // Quiet resting ring on Voice key only so the main mic trigger stands out calmly
        if currentHighlighted != .voice && isSectionEnabled {
            let center = buttonCenter(for: .voice)
            let r = buttonRadius(for: .voice) + 1.25
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.systemBlue.withAlphaComponent(0.55).cgColor)
            ctx.setLineWidth(1.1)
            ctx.strokeEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
            ctx.restoreGState()
        }

        // Luminous active hover ring + soft radial glow on the highlighted button
        if let activeKey = currentHighlighted {
            let center = buttonCenter(for: activeKey)
            let r = buttonRadius(for: activeKey)

            ctx.saveGState()
            let glowColors: [CGColor] = [
                accent.withAlphaComponent(0.36).cgColor,
                accent.withAlphaComponent(0.12).cgColor,
                accent.withAlphaComponent(0.0).cgColor
            ]
            if let glow = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: glowColors as CFArray,
                locations: [0.0, 0.55, 1.0]
            ) {
                ctx.drawRadialGradient(
                    glow,
                    startCenter: center,
                    startRadius: r * 0.35,
                    endCenter: center,
                    endRadius: r + 8.5,
                    options: []
                )
            }

            let ringR = r + 1.1
            ctx.setStrokeColor(accent.withAlphaComponent(0.96).cgColor)
            ctx.setLineWidth(1.6)
            ctx.strokeEllipse(in: CGRect(x: center.x - ringR, y: center.y - ringR, width: ringR * 2, height: ringR * 2))
            ctx.restoreGState()
        }
    }

    // MARK: 7. Zero-Crossing Precision Callout Leader Lines

    private func drawLeaderLines(in ctx: CGContext) {
        let currentHighlighted = highlightedKey
        let hasActiveHover = (currentHighlighted != nil)
        let accent = NSColor.controlAccentColor

        let curveStartX: CGFloat = 104.0
        let targetX: CGFloat = diagramColumnWidth - 4.0

        // Draw non-highlighted lines first, then highlighted line on top for crisp visual hierarchy
        let orderedKeys = XiaomiRemoteDiagramKey.allCases.sorted { lhs, rhs in
            if lhs == currentHighlighted { return false }
            if rhs == currentHighlighted { return true }
            return false
        }

        for key in orderedKeys {
            guard let rowView = rowViewsByKey[key] else { continue }
            let targetY = rowView.convert(CGPoint(x: 0, y: rowView.bounds.midY), to: self).y
            let isHighlighted = (currentHighlighted == key)
            let active = isKeyActive(key)

            let (anchorPoint, linePath) = leaderGeometry(
                for: key,
                curveStartX: curveStartX,
                targetX: targetX,
                targetY: targetY
            )

            // Determine restrained line styling (vivid accent belongs exclusively to active hover/flash)
            let strokeColor: NSColor
            let lineWidth: CGFloat
            if isHighlighted {
                strokeColor = accent.withAlphaComponent(0.95)
                lineWidth = 1.5
            } else if hasActiveHover {
                strokeColor = NSColor.secondaryLabelColor.withAlphaComponent(0.14)
                lineWidth = 0.85
            } else if active {
                strokeColor = NSColor.secondaryLabelColor.withAlphaComponent(isDarkMode ? 0.34 : 0.42)
                lineWidth = 0.9
            } else {
                strokeColor = NSColor.secondaryLabelColor.withAlphaComponent(0.18)
                lineWidth = 0.85
            }

            ctx.saveGState()
            ctx.setStrokeColor(strokeColor.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            if !isHighlighted && !active {
                ctx.setLineDash(phase: 0, lengths: [2.5, 2.5])
            }
            ctx.addPath(linePath)
            ctx.strokePath()
            ctx.restoreGState()

            // Crisp 2.2pt pinpoint anchor dot with subtle contrast halo on the remote button
            drawAnchorDot(
                at: anchorPoint,
                for: key,
                highlighted: isHighlighted,
                receded: hasActiveHover && !isHighlighted,
                active: active,
                in: ctx
            )
        }
    }

    private func leaderGeometry(
        for key: XiaomiRemoteDiagramKey,
        curveStartX: CGFloat,
        targetX: CGFloat,
        targetY: CGFloat
    ) -> (anchor: CGPoint, path: CGPath) {
        let c = buttonCenter(for: key)
        let r = buttonRadius(for: key)
        let path = CGMutablePath()
        let dxCurve = targetX - curveStartX
        let c1Offset = dxCurve * 0.48
        let c2Offset = dxCurve * 0.48

        let anchor: CGPoint
        let exitY: CGFloat

        switch key {
        case .power:
            // Exits cleanly upward over top aluminum bezel with generous breathing room below top plinth border -> Row 1
            anchor = CGPoint(x: c.x, y: c.y - r - 0.4)
            exitY = studioStageRect.minY + 9.0 // y = 11.0 (9pt below stage top 2, 7pt above bezel top 18)
            let elbowR: CGFloat = 4.5
            path.move(to: anchor)
            path.addLine(to: CGPoint(x: anchor.x, y: exitY + elbowR))
            path.addQuadCurve(
                to: CGPoint(x: anchor.x + elbowR, y: exitY),
                control: CGPoint(x: anchor.x, y: exitY)
            )
            path.addLine(to: CGPoint(x: curveStartX, y: exitY))

        case .voice:
            // Exits directly right -> Row 2
            anchor = CGPoint(x: c.x + r + 0.4, y: c.y)
            exitY = anchor.y
            path.move(to: anchor)
            path.addLine(to: CGPoint(x: curveStartX, y: exitY))

        case .back:
            // Exits upper-right of Back through the open silver channel between D-Pad & Volume '+' (zero button crossing) -> Row 3
            let angle: CGFloat = -0.88
            anchor = CGPoint(x: c.x + (r + 0.4) * cos(angle), y: c.y + (r + 0.4) * sin(angle))
            exitY = bodyPoint(0.5, 0.3092).y // y ≈ 112.6, centered cleanly in the 6.5pt pure silver gap above Vol '+'
            let bridgeEndX = remoteBodyRect.minX + 0.76 * remoteBodyRect.width // x ≈ 78.2, past Vol '+' crest
            path.move(to: anchor)
            path.addCurve(
                to: CGPoint(x: bridgeEndX, y: exitY),
                control1: CGPoint(x: anchor.x + 6.2, y: anchor.y - 1.6),
                control2: CGPoint(x: bridgeEndX - 11.5, y: exitY)
            )
            path.addLine(to: CGPoint(x: curveStartX, y: exitY))

        case .home:
            // Exits lower-right of Home through the open silver channel between Volume '-' & TV (zero button crossing) -> Row 4
            let angle: CGFloat = 1.05
            anchor = CGPoint(x: c.x + (r + 0.4) * cos(angle), y: c.y + (r + 0.4) * sin(angle))
            exitY = bodyPoint(0.5, 0.500).y // y = 171.0, exact midpoint of the pure silver channel between Vol '-' and TV
            let bridgeEndX = remoteBodyRect.minX + 0.50 * remoteBodyRect.width // x = 59.0, smoothly leveled before Vol '-' / TV gap
            path.move(to: anchor)
            path.addCurve(
                to: CGPoint(x: bridgeEndX, y: exitY),
                control1: CGPoint(x: anchor.x + 2.5, y: exitY),
                control2: CGPoint(x: bridgeEndX - 4.0, y: exitY)
            )
            path.addLine(to: CGPoint(x: curveStartX, y: exitY))

        case .tv:
            // Exits directly right from TV right edge -> Row 5
            anchor = CGPoint(x: c.x + r + 0.4, y: c.y)
            exitY = anchor.y
            path.move(to: anchor)
            path.addLine(to: CGPoint(x: curveStartX, y: exitY))

        case .menu:
            // Exits cleanly downward into uninterrupted silver aluminum handle -> rounded elbow right -> Row 6
            anchor = CGPoint(x: c.x, y: c.y + r + 0.4)
            exitY = anchor.y + 22.0 // comfortably in pure silver lower deck (~y = 219.7)
            let elbowR: CGFloat = 5.5
            path.move(to: anchor)
            path.addLine(to: CGPoint(x: anchor.x, y: exitY - elbowR))
            path.addQuadCurve(
                to: CGPoint(x: anchor.x + elbowR, y: exitY),
                control: CGPoint(x: anchor.x, y: exitY)
            )
            path.addLine(to: CGPoint(x: curveStartX, y: exitY))
        }

        // Identical X-parameterization cubic Bezier guarantees zero crossing for strictly monotonic (exitY, targetY)
        path.addCurve(
            to: CGPoint(x: targetX, y: targetY),
            control1: CGPoint(x: curveStartX + c1Offset, y: exitY),
            control2: CGPoint(x: targetX - c2Offset, y: targetY)
        )

        return (anchor, path)
    }

    private func drawAnchorDot(
        at point: CGPoint,
        for key: XiaomiRemoteDiagramKey,
        highlighted: Bool,
        receded: Bool,
        active: Bool,
        in ctx: CGContext
    ) {
        let dotDiameter: CGFloat = highlighted ? 3.4 : 2.3
        let dotR = dotDiameter * 0.5
        let haloR = dotR + 0.9

        let haloAlpha: CGFloat = highlighted ? 0.85 : (receded ? 0.16 : 0.50)
        let haloColor: CGColor = NSColor.white.withAlphaComponent(haloAlpha * 0.78).cgColor

        let dotColor: NSColor
        if highlighted {
            dotColor = .controlAccentColor
        } else if receded {
            dotColor = NSColor.secondaryLabelColor.withAlphaComponent(0.22)
        } else if active {
            dotColor = NSColor.secondaryLabelColor.withAlphaComponent(isDarkMode ? 0.66 : 0.70)
        } else {
            dotColor = NSColor.secondaryLabelColor.withAlphaComponent(0.28)
        }

        ctx.saveGState()
        ctx.setFillColor(haloColor)
        ctx.fillEllipse(in: CGRect(x: point.x - haloR, y: point.y - haloR, width: haloR * 2, height: haloR * 2))

        ctx.setFillColor(dotColor.cgColor)
        ctx.fillEllipse(in: CGRect(x: point.x - dotR, y: point.y - dotR, width: dotR * 2, height: dotR * 2))
        ctx.restoreGState()
    }
}
