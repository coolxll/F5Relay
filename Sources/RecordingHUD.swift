import Cocoa
import QuartzCore

enum HUDToastStyle {
    case success
    case warning
    case error
    case info
}

private final class NonActivatingHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class HUDWaveformView: NSView {
    private let barCount = 7
    private let barWeights: [CGFloat] = [0.46, 0.72, 0.94, 1.0, 0.90, 0.70, 0.44]
    private var barLayers: [CALayer] = []
    private var levelHistory: [CGFloat] = Array(repeating: 0.08, count: 7)
    private var phase: Double = 0

    override var intrinsicContentSize: NSSize {
        NSSize(width: 44, height: 22)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setupBars()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        setupBars()
    }

    private func setupBars() {
        guard let root = layer else { return }
        for _ in 0..<barCount {
            let bar = CALayer()
            bar.cornerRadius = 1.5
            bar.backgroundColor = NSColor.labelColor.withAlphaComponent(0.92).cgColor
            root.addSublayer(bar)
            barLayers.append(bar)
        }
        updateBarFrames(animated: false)
    }

    override func layout() {
        super.layout()
        updateBarFrames(animated: false)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        let color = NSColor.labelColor.withAlphaComponent(0.92).cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for bar in barLayers {
            bar.backgroundColor = color
        }
        CATransaction.commit()
    }

    func reset() {
        levelHistory = Array(repeating: 0.08, count: barCount)
        phase = 0
        updateBarFrames(animated: false)
    }

    func update(level: Float) {
        let clamped = CGFloat(min(max(level, 0), 1))
        phase += 0.55

        // 从中间向两侧轻微错峰，呈现自然流动感
        levelHistory.removeFirst()
        levelHistory.append(clamped)
        updateBarFrames(animated: true)
    }

    private func updateBarFrames(animated: Bool) {
        let barWidth: CGFloat = 3.0
        let spacing: CGFloat = 3.5
        let totalWidth = CGFloat(barCount) * barWidth + CGFloat(barCount - 1) * spacing
        let startX = (bounds.width - totalWidth) / 2.0
        let midY = bounds.height / 2.0
        let minHeight: CGFloat = 3.5
        let maxHeight: CGFloat = max(bounds.height - 2.0, 18.0)

        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(0.08)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        } else {
            CATransaction.setDisableActions(true)
        }

        let currentLevel = levelHistory.last ?? 0.08
        for i in 0..<barCount {
            let histIdx = max(0, min(levelHistory.count - 1, barCount - 1 - abs(i - 3)))
            let blended = currentLevel * 0.65 + levelHistory[histIdx] * 0.35
            let ripple = CGFloat(0.06 * sin(phase + Double(i) * 0.95))
            let energy = min(max((blended + ripple) * barWeights[i], 0.0), 1.0)
            let h = minHeight + energy * (maxHeight - minHeight)
            let x = startX + CGFloat(i) * (barWidth + spacing)
            barLayers[i].frame = CGRect(x: x, y: midY - h / 2.0, width: barWidth, height: h)
        }

        CATransaction.commit()
    }
}

final class RecordingHUD {
    static let shared = RecordingHUD()

    private let panel: NonActivatingHUDPanel
    private let effectView: NSVisualEffectView
    private let containerStackView: NSStackView
    private let headerStackView: NSStackView
    private let headerHeightConstraint: NSLayoutConstraint

    private let dotView: NSView
    private let spinner: NSProgressIndicator
    private let iconView: NSImageView
    private let waveformView: HUDWaveformView
    private let timerLabel: NSTextField
    private let primaryLabel: NSTextField
    private let secondaryLabel: NSTextField
    private let liveTranscriptLabel: NSTextField

    private var elapsedTimer: Timer?
    private var recordingStartDate: Date?
    private var autoHideWorkItem: DispatchWorkItem?
    private var visibilityGeneration: UInt64 = 0
    private var sessionMaxLiveWidth: CGFloat = 0
    private var currentHandsFree: Bool = false
    private var currentLiveProviderLabel: String? = nil
    private var currentSourceBadge: String? = nil

    private let pillHeight: CGFloat = 42
    private let minPillWidth: CGFloat = 190
    private let maxPillWidth: CGFloat = 520
    private let maxLivePillWidth: CGFloat = 560
    private let maxLiveContentWidth: CGFloat = 528
    private let horizontalPadding: CGFloat = 16
    private let liveTranscriptFont = NSFont.systemFont(ofSize: 13.5, weight: .medium)

    private init() {
        panel = NonActivatingHUDPanel(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: pillHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        panel.alphaValue = 0

        effectView = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 280, height: pillHeight))
        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = pillHeight / 2.0
        effectView.layer?.masksToBounds = true
        effectView.layer?.borderWidth = 1.0
        effectView.layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
        panel.contentView = effectView

        // 录音声点
        dotView = NSView(frame: NSRect(x: 0, y: 0, width: 9, height: 9))
        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 4.5
        dotView.layer?.backgroundColor = NSColor.systemRed.cgColor
        dotView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dotView.widthAnchor.constraint(equalToConstant: 9),
            dotView.heightAnchor.constraint(equalToConstant: 9)
        ])

        // 识别中旋转指示器
        spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            spinner.widthAnchor.constraint(equalToConstant: 16),
            spinner.heightAnchor.constraint(equalToConstant: 16)
        ])

        // 提示图标
        iconView = NSImageView()
        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16)
        ])

        // 7 柱实时波形
        waveformView = HUDWaveformView(frame: NSRect(x: 0, y: 0, width: 44, height: 22))
        waveformView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            waveformView.widthAnchor.constraint(equalToConstant: 44),
            waveformView.heightAnchor.constraint(equalToConstant: 22)
        ])

        // 计时标签
        timerLabel = NSTextField(labelWithString: "0:00")
        timerLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
        timerLabel.textColor = .labelColor
        timerLabel.lineBreakMode = .byClipping
        timerLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        // 主文案
        primaryLabel = NSTextField(labelWithString: "")
        primaryLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        primaryLabel.textColor = .labelColor
        primaryLabel.lineBreakMode = .byTruncatingTail
        primaryLabel.maximumNumberOfLines = 1
        primaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        // 副文案
        secondaryLabel = NSTextField(labelWithString: "")
        secondaryLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        secondaryLabel.textColor = .secondaryLabelColor
        secondaryLabel.lineBreakMode = .byTruncatingTail
        secondaryLabel.maximumNumberOfLines = 1
        secondaryLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        headerStackView = NSStackView(views: [
            dotView,
            spinner,
            iconView,
            waveformView,
            timerLabel,
            primaryLabel,
            secondaryLabel
        ])
        headerStackView.orientation = .horizontal
        headerStackView.alignment = .centerY
        headerStackView.spacing = 9
        headerStackView.edgeInsets = NSEdgeInsetsZero
        headerStackView.detachesHiddenViews = true
        headerStackView.translatesAutoresizingMaskIntoConstraints = false

        // 实时流式字幕行（最多显示最新 3 行，无字幕时隐藏保持单行胶囊）
        liveTranscriptLabel = NSTextField(wrappingLabelWithString: "")
        liveTranscriptLabel.font = liveTranscriptFont
        liveTranscriptLabel.textColor = .labelColor
        liveTranscriptLabel.lineBreakMode = .byWordWrapping
        liveTranscriptLabel.maximumNumberOfLines = 3
        liveTranscriptLabel.preferredMaxLayoutWidth = maxLiveContentWidth
        liveTranscriptLabel.isHidden = true
        liveTranscriptLabel.translatesAutoresizingMaskIntoConstraints = false
        liveTranscriptLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        containerStackView = NSStackView(views: [headerStackView, liveTranscriptLabel])
        containerStackView.orientation = .vertical
        containerStackView.alignment = .leading
        containerStackView.spacing = 6
        containerStackView.edgeInsets = NSEdgeInsets(top: 0, left: horizontalPadding, bottom: 0, right: horizontalPadding)
        containerStackView.detachesHiddenViews = true
        containerStackView.translatesAutoresizingMaskIntoConstraints = false

        headerHeightConstraint = headerStackView.heightAnchor.constraint(equalToConstant: pillHeight)

        effectView.addSubview(containerStackView)
        NSLayoutConstraint.activate([
            containerStackView.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            containerStackView.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            containerStackView.topAnchor.constraint(equalTo: effectView.topAnchor),
            containerStackView.bottomAnchor.constraint(equalTo: effectView.bottomAnchor),
            headerHeightConstraint,
            headerStackView.widthAnchor.constraint(lessThanOrEqualTo: containerStackView.widthAnchor, constant: -horizontalPadding * 2.0),
            liveTranscriptLabel.widthAnchor.constraint(lessThanOrEqualTo: containerStackView.widthAnchor, constant: -horizontalPadding * 2.0)
        ])
    }

    /// 保留文本尾部最新内容，使 `text`（超出时前缀 `"…"`）在给定字体和最大宽度内恰好不超过 `maxLines` 行（纯静态函数，便于单元测试）
    static func fitTailText(
        _ text: String,
        font: NSFont,
        maxWidth: CGFloat,
        maxLines: Int = 3
    ) -> String {
        let normalized = normalizeSingleParagraph(text)
        guard !normalized.isEmpty else { return "" }
        guard maxWidth > 0, maxLines > 0 else { return normalized }

        // 长文本先预裁至尾部 400 字窗口再做 TextKit 二分，避免超长口述在主线程反复全量排布
        let preSliced = normalized.count > 400
        let workingText = preSliced ? String(normalized.suffix(400)) : normalized
        let initialCandidate = preSliced
            ? ("…" + String(workingText.drop(while: { $0 == " " })))
            : workingText

        if textMetrics(for: initialCandidate, font: font, maxWidth: maxWidth).lines <= maxLines {
            return initialCandidate
        }

        let chars = Array(workingText)
        var low = preSliced ? 0 : 1
        var high = chars.count
        var best = chars.count

        while low <= high {
            let mid = (low + high) / 2
            let candidate = "…" + String(chars[mid...])
            if textMetrics(for: candidate, font: font, maxWidth: maxWidth).lines <= maxLines {
                best = mid
                high = mid - 1
            } else {
                low = mid + 1
            }
        }

        if best >= chars.count {
            return "…"
        }
        let tail = String(chars[best...]).drop(while: { $0 == " " })
        return "…" + String(tail)
    }

    private static func normalizeSingleParagraph(_ text: String) -> String {
        let replaced = text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
        let collapsed = replaced
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        return collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func textMetrics(for text: String, font: NSFont, maxWidth: CGFloat) -> (lines: Int, height: CGFloat) {
        guard !text.isEmpty else { return (0, 0) }

        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineBreakMode = .byWordWrapping

        let storage = NSTextStorage(string: text, attributes: [
            .font: font,
            .paragraphStyle: paragraphStyle
        ])
        let container = NSTextContainer(size: NSSize(width: maxWidth, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.lineBreakMode = .byWordWrapping

        let layoutManager = NSLayoutManager()
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)

        var lineCount = 0
        var glyphIndex = 0
        let totalGlyphs = layoutManager.numberOfGlyphs
        while glyphIndex < totalGlyphs {
            var lineRange = NSRange(location: 0, length: 0)
            layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: &lineRange)
            lineCount += 1
            let nextIndex = NSMaxRange(lineRange)
            if nextIndex <= glyphIndex { break }
            glyphIndex = nextIndex
        }

        let usedHeight = layoutManager.usedRect(for: container).height
        return (lineCount, usedHeight)
    }

    func showRecording(handsFree: Bool, startDate: Date, sourceBadge: String? = nil) {
        cancelAutoHide()
        visibilityGeneration &+= 1

        let isNewSession = (recordingStartDate != startDate)
        currentHandsFree = handsFree
        currentSourceBadge = Self.normalizedSourceBadge(sourceBadge)

        spinner.stopAnimation(nil)
        spinner.isHidden = true
        iconView.isHidden = true

        dotView.isHidden = false
        dotView.layer?.backgroundColor = NSColor.systemRed.cgColor
        startDotPulse()

        waveformView.isHidden = false
        if isNewSession {
            waveformView.reset()
            sessionMaxLiveWidth = 0
            currentLiveProviderLabel = nil
            liveTranscriptLabel.stringValue = ""
            liveTranscriptLabel.isHidden = true
        }

        recordingStartDate = startDate
        timerLabel.isHidden = false
        updateElapsedLabel()
        startElapsedTimer()

        primaryLabel.isHidden = false
        primaryLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        primaryLabel.textColor = .secondaryLabelColor
        primaryLabel.stringValue = Self.makeRecordingHint(
            sourceBadge: currentSourceBadge,
            providerLabel: currentLiveProviderLabel,
            handsFree: handsFree,
            hasLiveTranscript: !liveTranscriptLabel.isHidden
        )

        secondaryLabel.isHidden = true
        secondaryLabel.stringValue = ""

        presentPanel()
    }

    /// 切换按住/免提提示文案，绝不清空当前正在显示的实时字幕
    func updateRecordingMode(handsFree: Bool) {
        currentHandsFree = handsFree
        primaryLabel.isHidden = false
        primaryLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        primaryLabel.textColor = .secondaryLabelColor
        primaryLabel.stringValue = Self.makeRecordingHint(
            sourceBadge: currentSourceBadge,
            providerLabel: currentLiveProviderLabel,
            handsFree: handsFree,
            hasLiveTranscript: !liveTranscriptLabel.isHidden
        )
        presentPanel()
    }

    /// 更新浮层实时流式识别字幕（最多显示最新 3 行，向上平滑扩展且不抖动）
    func updateLiveTranscript(_ text: String, providerLabel: String?, handsFree: Bool) {
        let fitted = Self.fitTailText(
            text,
            font: liveTranscriptFont,
            maxWidth: maxLiveContentWidth - 4.0,
            maxLines: 3
        )
        guard !fitted.isEmpty else { return }

        currentHandsFree = handsFree
        if let provider = providerLabel, !provider.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            currentLiveProviderLabel = provider
        }

        primaryLabel.isHidden = false
        primaryLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        primaryLabel.textColor = .secondaryLabelColor
        primaryLabel.stringValue = Self.makeRecordingHint(
            sourceBadge: currentSourceBadge,
            providerLabel: currentLiveProviderLabel ?? providerLabel,
            handsFree: handsFree,
            hasLiveTranscript: true
        )

        liveTranscriptLabel.stringValue = fitted
        liveTranscriptLabel.isHidden = false

        presentPanel()
    }

    func updateAudioLevel(_ level: Float) {
        guard !waveformView.isHidden else { return }
        waveformView.update(level: level)
    }

    func updateLevel(_ level: Float) {
        updateAudioLevel(level)
    }

    func showTranscribing(providerLabel: String, polish: Bool, previewText: String? = nil) {
        let message = polish ? "识别中 (\(providerLabel)) · 润色..." : "识别中 (\(providerLabel))..."
        showSpinnerStatus(message, previewText: previewText)
    }

    func showPolishing(modelLabel: String, previewText: String? = nil) {
        showSpinnerStatus("LLM 润色中 (\(modelLabel))...", previewText: previewText)
    }

    private func showSpinnerStatus(_ message: String, previewText: String? = nil) {
        cancelAutoHide()
        stopElapsedTimer()
        stopDotPulse()
        visibilityGeneration &+= 1

        dotView.isHidden = true
        iconView.isHidden = true
        waveformView.isHidden = true
        timerLabel.isHidden = true

        spinner.isHidden = false
        spinner.startAnimation(nil)

        primaryLabel.isHidden = false
        primaryLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        primaryLabel.textColor = .labelColor
        primaryLabel.stringValue = message

        secondaryLabel.isHidden = true
        secondaryLabel.stringValue = ""

        if let rawPreview = previewText {
            let fitted = Self.fitTailText(
                rawPreview,
                font: liveTranscriptFont,
                maxWidth: maxLiveContentWidth - 4.0,
                maxLines: 3
            )
            if !fitted.isEmpty {
                liveTranscriptLabel.stringValue = fitted
                liveTranscriptLabel.isHidden = false
            } else {
                liveTranscriptLabel.stringValue = ""
                liveTranscriptLabel.isHidden = true
            }
        } else {
            liveTranscriptLabel.stringValue = ""
            liveTranscriptLabel.isHidden = true
        }

        presentPanel()
    }

    func showToast(style: HUDToastStyle, title: String, subtitle: String? = nil, duration: TimeInterval) {
        cancelAutoHide()
        stopElapsedTimer()
        stopDotPulse()
        visibilityGeneration &+= 1
        let gen = visibilityGeneration

        sessionMaxLiveWidth = 0
        currentLiveProviderLabel = nil
        currentSourceBadge = nil
        liveTranscriptLabel.stringValue = ""
        liveTranscriptLabel.isHidden = true

        dotView.isHidden = true
        spinner.stopAnimation(nil)
        spinner.isHidden = true
        waveformView.isHidden = true
        timerLabel.isHidden = true

        iconView.isHidden = false
        configureToastIcon(style: style)

        primaryLabel.isHidden = false
        primaryLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        primaryLabel.textColor = .labelColor
        primaryLabel.stringValue = title

        if let sub = subtitle, !sub.isEmpty {
            secondaryLabel.isHidden = false
            secondaryLabel.stringValue = sub
        } else {
            secondaryLabel.isHidden = true
            secondaryLabel.stringValue = ""
        }

        presentPanel()

        let workItem = DispatchWorkItem { [weak self] in
            self?.fadeOut(expectedGeneration: gen)
        }
        autoHideWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: workItem)
    }

    func hideImmediately() {
        cancelAutoHide()
        stopElapsedTimer()
        stopDotPulse()
        visibilityGeneration &+= 1
        sessionMaxLiveWidth = 0
        currentLiveProviderLabel = nil
        currentSourceBadge = nil
        liveTranscriptLabel.stringValue = ""
        liveTranscriptLabel.isHidden = true
        spinner.stopAnimation(nil)
        panel.alphaValue = 0
        panel.orderOut(nil)
    }

    private static func normalizedSourceBadge(_ badge: String?) -> String? {
        guard let raw = badge?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return raw
    }

    /// 生成录音阶段 HUD 提示文案（纯静态方法，便于单元测试；键盘听写时 `sourceBadge == nil` 保持原样）
    static func makeRecordingHint(
        sourceBadge: String?,
        providerLabel: String?,
        handsFree: Bool,
        hasLiveTranscript: Bool
    ) -> String {
        let badge = normalizedSourceBadge(sourceBadge)
        let provider = providerLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasProvider = (provider?.isEmpty == false)

        if let badge = badge {
            if hasLiveTranscript {
                let modeText = handsFree ? "免提中 · Esc" : "松开上屏 · Esc"
                if hasProvider, let p = provider {
                    return "\(badge) · \(p) · \(modeText)"
                }
                return "\(badge) · \(modeText)"
            } else {
                let modeText = handsFree ? "免提中 · Esc 取消" : "松开上屏 · Esc 取消"
                return "\(badge) · \(modeText)"
            }
        }

        if hasLiveTranscript {
            let modeText = handsFree ? "免提中 · Esc" : "松开结束 · Esc"
            if hasProvider, let p = provider {
                return "\(p) · \(modeText)"
            }
            return modeText
        }
        return handsFree ? "免提中 · 再按结束 · Esc 取消" : "松开结束 · Esc 取消"
    }

    private func configureToastIcon(style: HUDToastStyle) {
        let symbolName: String
        let tint: NSColor

        switch style {
        case .success:
            symbolName = "checkmark.circle.fill"
            tint = .systemGreen
        case .warning:
            symbolName = "exclamationmark.circle.fill"
            tint = .systemOrange
        case .error:
            symbolName = "xmark.circle.fill"
            tint = .systemRed
        case .info:
            symbolName = "minus.circle.fill"
            tint = .secondaryLabelColor
        }

        if let baseImage = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) {
            let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
            let configured = baseImage.withSymbolConfiguration(config) ?? baseImage
            configured.isTemplate = true
            iconView.image = configured
            iconView.contentTintColor = tint
        } else {
            iconView.image = nil
        }
    }

    private func startDotPulse() {
        guard let layer = dotView.layer else { return }
        if layer.animation(forKey: "f5relay.pulse") != nil { return }
        let anim = CABasicAnimation(keyPath: "opacity")
        anim.fromValue = 1.0
        anim.toValue = 0.30
        anim.duration = 0.65
        anim.autoreverses = true
        anim.repeatCount = .infinity
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(anim, forKey: "f5relay.pulse")
    }

    private func stopDotPulse() {
        dotView.layer?.removeAnimation(forKey: "f5relay.pulse")
        dotView.layer?.opacity = 1.0
    }

    private func startElapsedTimer() {
        if elapsedTimer != nil { return }
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            self?.updateElapsedLabel()
        }
        RunLoop.main.add(timer, forMode: .common)
        elapsedTimer = timer
    }

    private func stopElapsedTimer() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        recordingStartDate = nil
    }

    private func updateElapsedLabel() {
        guard let start = recordingStartDate else { return }
        let elapsed = max(0, Int(Date().timeIntervalSince(start)))
        let mins = elapsed / 60
        let secs = elapsed % 60
        timerLabel.stringValue = String(format: "%d:%02d", mins, secs)
    }

    private func cancelAutoHide() {
        autoHideWorkItem?.cancel()
        autoHideWorkItem = nil
    }

    private func presentPanel() {
        let isExpanded = !liveTranscriptLabel.isHidden && !liveTranscriptLabel.stringValue.isEmpty
        let targetWidth: CGFloat
        let targetHeight: CGFloat

        if isExpanded {
            headerHeightConstraint.constant = 22
            containerStackView.edgeInsets = NSEdgeInsets(
                top: 10,
                left: horizontalPadding,
                bottom: 11,
                right: horizontalPadding
            )
            containerStackView.layoutSubtreeIfNeeded()

            let headerWidth = ceil(headerStackView.fittingSize.width)
            let singleLineTextWidth = ceil(
                (liveTranscriptLabel.stringValue as NSString).size(withAttributes: [.font: liveTranscriptFont]).width
            ) + 4.0
            let desiredWidth = min(
                max(max(headerWidth, singleLineTextWidth) + horizontalPadding * 2.0, minPillWidth),
                maxLivePillWidth
            )
            sessionMaxLiveWidth = min(max(sessionMaxLiveWidth, desiredWidth), maxLivePillWidth)
            targetWidth = sessionMaxLiveWidth

            let contentWidth = max(targetWidth - horizontalPadding * 2.0, 60.0)
            liveTranscriptLabel.preferredMaxLayoutWidth = contentWidth
            let metrics = Self.textMetrics(
                for: liveTranscriptLabel.stringValue,
                font: liveTranscriptFont,
                maxWidth: max(contentWidth - 4.0, 40.0)
            )
            let cellHeight = liveTranscriptLabel.cell?.cellSize(
                forBounds: NSRect(x: 0, y: 0, width: contentWidth, height: .greatestFiniteMagnitude)
            ).height ?? metrics.height
            let measuredTextHeight = max(ceil(max(metrics.height, cellHeight)), 18.0)
            let manualHeight = ceil(10.0 + 22.0 + 6.0 + measuredTextHeight + 11.0)
            effectView.frame.size.width = targetWidth
            containerStackView.layoutSubtreeIfNeeded()
            targetHeight = max(manualHeight, ceil(containerStackView.fittingSize.height))
        } else {
            headerHeightConstraint.constant = pillHeight
            containerStackView.edgeInsets = NSEdgeInsets(
                top: 0,
                left: horizontalPadding,
                bottom: 0,
                right: horizontalPadding
            )
            containerStackView.layoutSubtreeIfNeeded()

            let fittedWidth = ceil(headerStackView.fittingSize.width) + horizontalPadding * 2.0
            targetWidth = min(max(fittedWidth, minPillWidth), maxPillWidth)
            targetHeight = pillHeight
        }

        let screen = targetScreenForMouse()
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x = round(visibleFrame.midX - targetWidth / 2.0)
        let y = round(visibleFrame.minY + 84.0)
        let frame = NSRect(x: x, y: y, width: targetWidth, height: targetHeight)

        effectView.layer?.cornerRadius = isExpanded ? 16.0 : (pillHeight / 2.0)
        panel.setFrame(frame, display: true)
        effectView.frame = NSRect(x: 0, y: 0, width: targetWidth, height: targetHeight)
        effectView.layoutSubtreeIfNeeded()

        let wasVisible = panel.isVisible && panel.alphaValue > 0.95
        panel.orderFrontRegardless()

        if !wasVisible {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1.0
            }
        } else {
            panel.alphaValue = 1.0
        }
    }

    private func fadeOut(expectedGeneration: UInt64) {
        guard expectedGeneration == visibilityGeneration else { return }

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0.0
        }, completionHandler: { [weak self] in
            guard let self = self else { return }
            guard expectedGeneration == self.visibilityGeneration else { return }
            self.spinner.stopAnimation(nil)
            self.panel.orderOut(nil)
        })
    }

    private func targetScreenForMouse() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }
}
