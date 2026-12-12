import Cocoa

/// 小米遥控器可视化示意图中参与标注的 6 个核心按键（按自上而下排布顺序）
enum XiaomiRemoteDiagramKey: CaseIterable, Equatable {
    case power
    case voice
    case back
    case home
    case menu
    case tv

    var label: String {
        switch self {
        case .power: return "电源键"
        case .voice: return "语音键"
        case .back: return "返回键"
        case .home: return "主页键"
        case .menu: return "菜单键"
        case .tv: return "TV 键"
        }
    }

    var isCustomizable: Bool {
        self != .voice
    }

    var accentColor: NSColor {
        switch self {
        case .power: return .systemRed
        case .voice: return .systemBlue
        case .back: return .systemOrange
        case .home: return .systemTeal
        case .menu: return .systemPurple
        case .tv: return .systemIndigo
        }
    }
}

/// 轻量鼠标悬停感知容器，用于联动高亮遥控器示意图上的对应按键
private final class XiaomiCalloutRowView: NSView {
    let key: XiaomiRemoteDiagramKey
    var onHoverChanged: ((XiaomiRemoteDiagramKey, Bool) -> Void)?
    private var trackingAreaRef: NSTrackingArea?
    private let dotView = NSView()
    private let titleLabel: NSTextField

    init(key: XiaomiRemoteDiagramKey, control: NSView) {
        self.key = key
        self.titleLabel = NSTextField(labelWithString: key.label)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        dotView.translatesAutoresizingMaskIntoConstraints = false
        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 3.5
        dotView.layer?.backgroundColor = key.accentColor.cgColor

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
        rowStack.spacing = 6
        rowStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rowStack)

        NSLayoutConstraint.activate([
            dotView.widthAnchor.constraint(equalToConstant: 7),
            dotView.heightAnchor.constraint(equalToConstant: 7),
            titleLabel.widthAnchor.constraint(equalToConstant: 46),
            rowStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            rowStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            rowStack.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            rowStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 28)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setDimmed(_ dimmed: Bool) {
        let targetAlpha: CGFloat = dimmed ? 0.55 : 1.0
        titleLabel.alphaValue = targetAlpha
        dotView.alphaValue = dimmed ? 0.45 : 1.0
    }

    override func updateLayer() {
        super.updateLayer()
        dotView.layer?.backgroundColor = key.accentColor.cgColor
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

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHoverChanged?(key, true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHoverChanged?(key, false)
    }
}

/// 左侧小米蓝牙语音遥控器 (RC003 / 11 键) 矢量示意图 + 动态对齐引导线 + 右侧按键映射面板
/// 100% 原生 CoreGraphics 矢量绘制，自动适配浅色/深色模式与 Retina 显示，无外部图片依赖。
final class XiaomiRemoteDiagramView: NSView {
    override var isFlipped: Bool { true }

    private let diagramColumnWidth: CGFloat = 152
    private let remoteBodyRect = CGRect(x: 8, y: 6, width: 88, height: 226)

    private var rowViewsByKey: [XiaomiRemoteDiagramKey: XiaomiCalloutRowView] = [:]
    private let rightStack = NSStackView()

    var highlightedKey: XiaomiRemoteDiagramKey? {
        didSet {
            if oldValue != highlightedKey {
                needsDisplay = true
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

    init(
        powerPopup: NSPopUpButton,
        backPopup: NSPopUpButton,
        homePopup: NSPopUpButton,
        menuPopup: NSPopUpButton,
        tvPopup: NSPopUpButton
    ) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        rightStack.orientation = .vertical
        rightStack.alignment = .leading
        rightStack.distribution = .fill
        rightStack.spacing = 6
        rightStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rightStack)

        let voiceBadge = makeFixedVoiceBadge()

        let entries: [(XiaomiRemoteDiagramKey, NSView)] = [
            (.power, powerPopup),
            (.voice, voiceBadge),
            (.back, backPopup),
            (.home, homePopup),
            (.menu, menuPopup),
            (.tv, tvPopup)
        ]

        for (key, control) in entries {
            let row = XiaomiCalloutRowView(key: key, control: control)
            row.onHoverChanged = { [weak self] hoveredKey, isInside in
                guard let self else { return }
                if isInside {
                    self.highlightedKey = hoveredKey
                } else if self.highlightedKey == hoveredKey {
                    self.highlightedKey = nil
                }
            }
            rightStack.addArrangedSubview(row)
            row.trailingAnchor.constraint(equalTo: rightStack.trailingAnchor).isActive = true
            rowViewsByKey[key] = row
        }

        let preferredHeight = heightAnchor.constraint(equalToConstant: 238)
        preferredHeight.priority = .defaultLow

        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 238),
            preferredHeight,
            rightStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: diagramColumnWidth),
            rightStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            rightStack.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            rightStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -6)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func flashHighlight(for key: XiaomiRemoteDiagramKey) {
        highlightedKey = key
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            if self?.highlightedKey == key {
                self?.highlightedKey = nil
            }
        }
    }

    override func layout() {
        super.layout()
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
    }

    private func makeFixedVoiceBadge() -> NSView {
        let box = NSBox()
        box.boxType = .custom
        box.cornerRadius = 5
        box.borderWidth = 1
        box.borderColor = NSColor.systemBlue.withAlphaComponent(0.30)
        box.fillColor = NSColor.systemBlue.withAlphaComponent(0.08)
        box.contentViewMargins = .zero
        box.translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(labelWithString: "按住说话（蓝牙直连 · 固定）")
        label.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        label.textColor = .systemBlue
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)

        if let content = box.contentView {
            content.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8),
                label.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -8),
                label.topAnchor.constraint(equalTo: content.topAnchor, constant: 4),
                label.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -4)
            ])
        }
        return box
    }

    // MARK: - CoreGraphics Vector Drawing

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.drawRemoteBody(in: ctx)
            self.drawDecorativeControls(in: ctx)
            self.drawAnnotatedButtons(in: ctx)
            self.drawLeaderLines(in: ctx)
        }
    }

    private var isDarkMode: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private func drawRemoteBody(in ctx: CGContext) {
        let bodyPath = CGPath(roundedRect: remoteBodyRect, cornerWidth: 24, cornerHeight: 24, transform: nil)

        // Subtle drop shadow
        ctx.saveGState()
        let shadowColor = NSColor.black.withAlphaComponent(isDarkMode ? 0.35 : 0.16).cgColor
        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 5, color: shadowColor)
        let fillTop = isDarkMode
            ? NSColor(calibratedWhite: 0.22, alpha: 1.0)
            : NSColor(calibratedWhite: 0.20, alpha: 1.0)
        ctx.setFillColor(fillTop.cgColor)
        ctx.addPath(bodyPath)
        ctx.fillPath()
        ctx.restoreGState()

        // Vertical sheen gradient on matte graphite shell
        ctx.saveGState()
        ctx.addPath(bodyPath)
        ctx.clip()
        let topCol = NSColor(calibratedWhite: isDarkMode ? 0.25 : 0.24, alpha: 1.0).cgColor
        let botCol = NSColor(calibratedWhite: isDarkMode ? 0.15 : 0.14, alpha: 1.0).cgColor
        if let grad = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [topCol, botCol] as CFArray,
            locations: [0.0, 1.0]
        ) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: remoteBodyRect.minX, y: remoteBodyRect.minY),
                end: CGPoint(x: remoteBodyRect.maxX, y: remoteBodyRect.maxY),
                options: []
            )
        }
        ctx.restoreGState()

        // Outer rim highlight
        ctx.saveGState()
        ctx.addPath(bodyPath)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(isDarkMode ? 0.18 : 0.22).cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()
        ctx.restoreGState()

        // Tiny top status LED pinhole
        let ledRect = CGRect(x: remoteBodyRect.midX - 1.5, y: remoteBodyRect.minY + 8, width: 3, height: 3)
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.25).cgColor)
        ctx.fillEllipse(in: ledRect)
    }

    private func drawDecorativeControls(in ctx: CGContext) {
        let cx = remoteBodyRect.midX

        // Circular D-Pad + OK ring (center)
        let dpadCenter = CGPoint(x: cx, y: 102)
        let outerRadius: CGFloat = 25
        let innerRadius: CGFloat = 10.5

        let outerRect = CGRect(
            x: dpadCenter.x - outerRadius,
            y: dpadCenter.y - outerRadius,
            width: outerRadius * 2,
            height: outerRadius * 2
        )
        ctx.setFillColor(NSColor(calibratedWhite: 0.13, alpha: 1.0).cgColor)
        ctx.fillEllipse(in: outerRect)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.16).cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokeEllipse(in: outerRect)

        // Subtle directional dots on D-Pad
        let dotOffsets: [(CGFloat, CGFloat)] = [(0, -17.5), (0, 17.5), (-17.5, 0), (17.5, 0)]
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.28).cgColor)
        for (dx, dy) in dotOffsets {
            ctx.fillEllipse(in: CGRect(x: dpadCenter.x + dx - 1.2, y: dpadCenter.y + dy - 1.2, width: 2.4, height: 2.4))
        }

        let innerRect = CGRect(
            x: dpadCenter.x - innerRadius,
            y: dpadCenter.y - innerRadius,
            width: innerRadius * 2,
            height: innerRadius * 2
        )
        ctx.setFillColor(NSColor(calibratedWhite: 0.21, alpha: 1.0).cgColor)
        ctx.fillEllipse(in: innerRect)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.18).cgColor)
        ctx.setLineWidth(0.8)
        ctx.strokeEllipse(in: innerRect)

        // Volume rocker pill at bottom (visual cue)
        let volRect = CGRect(x: cx - 22, y: 199, width: 44, height: 18)
        let volPath = CGPath(roundedRect: volRect, cornerWidth: 9, cornerHeight: 9, transform: nil)
        ctx.setFillColor(NSColor(calibratedWhite: 0.15, alpha: 1.0).cgColor)
        ctx.addPath(volPath)
        ctx.fillPath()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.13).cgColor)
        ctx.setLineWidth(0.8)
        ctx.addPath(volPath)
        ctx.strokePath()

        // Minus & Plus marks on volume rocker
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.38).cgColor)
        ctx.setLineWidth(1.1)
        // Minus (left)
        ctx.move(to: CGPoint(x: volRect.minX + 9, y: volRect.midY))
        ctx.addLine(to: CGPoint(x: volRect.minX + 15, y: volRect.midY))
        // Plus (right)
        ctx.move(to: CGPoint(x: volRect.maxX - 15, y: volRect.midY))
        ctx.addLine(to: CGPoint(x: volRect.maxX - 9, y: volRect.midY))
        ctx.move(to: CGPoint(x: volRect.maxX - 12, y: volRect.midY - 3))
        ctx.addLine(to: CGPoint(x: volRect.maxX - 12, y: volRect.midY + 3))
        ctx.strokePath()
    }

    private func buttonCenter(for key: XiaomiRemoteDiagramKey) -> CGPoint {
        let cx = remoteBodyRect.midX
        switch key {
        case .power: return CGPoint(x: remoteBodyRect.minX + 24, y: 30)
        case .voice: return CGPoint(x: cx, y: 55)
        case .back:  return CGPoint(x: cx - 24, y: 147)
        case .home:  return CGPoint(x: cx, y: 147)
        case .menu:  return CGPoint(x: cx + 24, y: 147)
        case .tv:    return CGPoint(x: cx, y: 175)
        }
    }

    private func isKeyActive(_ key: XiaomiRemoteDiagramKey) -> Bool {
        if !isSectionEnabled { return false }
        return key.isCustomizable ? isKeyMappingEnabled : true
    }

    private func drawAnnotatedButtons(in ctx: CGContext) {
        for key in XiaomiRemoteDiagramKey.allCases {
            let center = buttonCenter(for: key)
            let highlighted = (highlightedKey == key)
            let active = isKeyActive(key)
            let accent = key.accentColor

            ctx.saveGState()

            if key == .tv {
                let rect = CGRect(x: center.x - 14, y: center.y - 7.5, width: 28, height: 15)
                let path = CGPath(roundedRect: rect, cornerWidth: 7.5, cornerHeight: 7.5, transform: nil)
                let bg = highlighted
                    ? accent.withAlphaComponent(0.35)
                    : NSColor(calibratedWhite: 0.14, alpha: 1.0)
                ctx.setFillColor(bg.cgColor)
                ctx.addPath(path)
                ctx.fillPath()

                let ringAlpha: CGFloat = highlighted ? 1.0 : (active ? 0.72 : 0.25)
                ctx.setStrokeColor(accent.withAlphaComponent(ringAlpha).cgColor)
                ctx.setLineWidth(highlighted ? 1.8 : 1.1)
                ctx.addPath(path)
                ctx.strokePath()

                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 7.5, weight: .semibold),
                    .foregroundColor: NSColor.white.withAlphaComponent(active ? 0.92 : 0.40)
                ]
                let str = NSAttributedString(string: "TV", attributes: attrs)
                let sz = str.size()
                str.draw(at: CGPoint(x: center.x - sz.width / 2, y: center.y - sz.height / 2))
            } else {
                let r: CGFloat = (key == .voice) ? 10.5 : 8.5
                let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)

                let bg = highlighted
                    ? accent.withAlphaComponent(0.36)
                    : (key == .voice
                        ? accent.withAlphaComponent(active ? 0.18 : 0.08)
                        : NSColor(calibratedWhite: 0.14, alpha: 1.0))
                ctx.setFillColor(bg.cgColor)
                ctx.fillEllipse(in: rect)

                let ringAlpha: CGFloat = highlighted ? 1.0 : (active ? 0.78 : 0.25)
                ctx.setStrokeColor(accent.withAlphaComponent(ringAlpha).cgColor)
                ctx.setLineWidth(highlighted ? 1.8 : (key == .voice ? 1.3 : 1.1))
                ctx.strokeEllipse(in: rect)

                drawButtonGlyph(for: key, center: center, active: active, highlighted: highlighted, in: ctx)
            }

            ctx.restoreGState()
        }
    }

    private func drawButtonGlyph(
        for key: XiaomiRemoteDiagramKey,
        center: CGPoint,
        active: Bool,
        highlighted: Bool,
        in ctx: CGContext
    ) {
        let glyphColor = NSColor.white.withAlphaComponent(highlighted ? 1.0 : (active ? 0.88 : 0.38))
        ctx.setStrokeColor(glyphColor.cgColor)
        ctx.setFillColor(glyphColor.cgColor)
        ctx.setLineWidth(1.15)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        switch key {
        case .power:
            // Power arc + top stem
            ctx.addArc(
                center: CGPoint(x: center.x, y: center.y + 0.5),
                radius: 3.4,
                startAngle: -.pi * 0.25,
                endAngle: .pi * 1.25,
                clockwise: false
            )
            ctx.strokePath()
            ctx.move(to: CGPoint(x: center.x, y: center.y - 4.0))
            ctx.addLine(to: CGPoint(x: center.x, y: center.y - 0.5))
            ctx.strokePath()

        case .voice:
            // Mic capsule + stand
            let cap = CGRect(x: center.x - 2.0, y: center.y - 4.8, width: 4.0, height: 6.2)
            let capPath = CGPath(roundedRect: cap, cornerWidth: 2.0, cornerHeight: 2.0, transform: nil)
            ctx.addPath(capPath)
            ctx.fillPath()
            ctx.addArc(
                center: CGPoint(x: center.x, y: center.y + 0.3),
                radius: 3.6,
                startAngle: 0,
                endAngle: .pi,
                clockwise: false
            )
            ctx.strokePath()
            ctx.move(to: CGPoint(x: center.x, y: center.y + 3.9))
            ctx.addLine(to: CGPoint(x: center.x, y: center.y + 5.6))
            ctx.strokePath()

        case .back:
            // Left arrow
            ctx.move(to: CGPoint(x: center.x + 3.2, y: center.y))
            ctx.addLine(to: CGPoint(x: center.x - 3.0, y: center.y))
            ctx.move(to: CGPoint(x: center.x - 0.6, y: center.y - 2.6))
            ctx.addLine(to: CGPoint(x: center.x - 3.2, y: center.y))
            ctx.addLine(to: CGPoint(x: center.x - 0.6, y: center.y + 2.6))
            ctx.strokePath()

        case .home:
            // Minimal Xiaomi Home circle
            ctx.strokeEllipse(in: CGRect(x: center.x - 3.1, y: center.y - 3.1, width: 6.2, height: 6.2))

        case .menu:
            // 3 horizontal lines
            for dy in [-2.6, 0.0, 2.6] as [CGFloat] {
                ctx.move(to: CGPoint(x: center.x - 3.0, y: center.y + dy))
                ctx.addLine(to: CGPoint(x: center.x + 3.0, y: center.y + dy))
            }
            ctx.strokePath()

        case .tv:
            break
        }
    }

    private func drawLeaderLines(in ctx: CGContext) {
        let targetX = diagramColumnWidth - 6

        for key in XiaomiRemoteDiagramKey.allCases {
            guard let rowView = rowViewsByKey[key] else { continue }
            let targetPointInSelf = rowView.convert(CGPoint(x: 0, y: rowView.bounds.midY), to: self)
            let targetY = targetPointInSelf.y

            let highlighted = (highlightedKey == key)
            let active = isKeyActive(key)
            let lineAlpha: CGFloat = highlighted ? 0.95 : (active ? 0.45 : 0.18)
            let lineWidth: CGFloat = highlighted ? 1.6 : 1.0

            let c = buttonCenter(for: key)
            let path = CGMutablePath()

            switch key {
            case .power:
                let start = CGPoint(x: c.x + 9.5, y: c.y)
                let midX: CGFloat = 108
                path.move(to: start)
                path.addLine(to: CGPoint(x: midX, y: start.y))
                path.addCurve(
                    to: CGPoint(x: targetX, y: targetY),
                    control1: CGPoint(x: midX + 16, y: start.y),
                    control2: CGPoint(x: targetX - 18, y: targetY)
                )

            case .voice:
                let start = CGPoint(x: c.x + 11.5, y: c.y)
                let midX: CGFloat = 108
                path.move(to: start)
                path.addLine(to: CGPoint(x: midX, y: start.y))
                path.addCurve(
                    to: CGPoint(x: targetX, y: targetY),
                    control1: CGPoint(x: midX + 16, y: start.y),
                    control2: CGPoint(x: targetX - 18, y: targetY)
                )

            case .back:
                // Exit upward into the open gap between D-pad (127) and 3-key row (138) so it never crosses Home/Menu
                let start = CGPoint(x: c.x, y: c.y - 9.5)
                let corridorY: CGFloat = 132.5
                let turnX: CGFloat = 108
                path.move(to: start)
                path.addLine(to: CGPoint(x: start.x, y: corridorY))
                path.addLine(to: CGPoint(x: turnX, y: corridorY))
                path.addCurve(
                    to: CGPoint(x: targetX, y: targetY),
                    control1: CGPoint(x: turnX + 14, y: corridorY),
                    control2: CGPoint(x: targetX - 18, y: targetY)
                )

            case .home:
                // Exit slightly upward below Back's corridor, smoothly reaching Row 3 without crossing Back or Menu
                let start = CGPoint(x: c.x, y: c.y - 9.5)
                let corridorY: CGFloat = 136.0
                let turnX: CGFloat = 118
                path.move(to: start)
                path.addLine(to: CGPoint(x: start.x, y: corridorY))
                path.addLine(to: CGPoint(x: turnX, y: corridorY))
                path.addCurve(
                    to: CGPoint(x: targetX, y: targetY),
                    control1: CGPoint(x: turnX + 12, y: corridorY),
                    control2: CGPoint(x: targetX - 14, y: targetY)
                )

            case .menu:
                // Exit directly rightward from Menu to Row 4
                let start = CGPoint(x: c.x + 9.5, y: c.y)
                let turnX: CGFloat = 114
                path.move(to: start)
                path.addLine(to: CGPoint(x: turnX, y: start.y))
                path.addCurve(
                    to: CGPoint(x: targetX, y: targetY),
                    control1: CGPoint(x: turnX + 14, y: start.y),
                    control2: CGPoint(x: targetX - 16, y: targetY)
                )

            case .tv:
                // Exit rightward from TV pill to Row 5
                let start = CGPoint(x: c.x + 15.0, y: c.y)
                let turnX: CGFloat = 112
                path.move(to: start)
                path.addLine(to: CGPoint(x: turnX, y: start.y))
                path.addCurve(
                    to: CGPoint(x: targetX, y: targetY),
                    control1: CGPoint(x: turnX + 14, y: start.y),
                    control2: CGPoint(x: targetX - 16, y: targetY)
                )
            }

            ctx.saveGState()
            ctx.setStrokeColor(key.accentColor.withAlphaComponent(lineAlpha).cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            if !highlighted && !active {
                ctx.setLineDash(phase: 0, lengths: [2.5, 2.5])
            }
            ctx.addPath(path)
            ctx.strokePath()
            ctx.restoreGState()
        }
    }
}
