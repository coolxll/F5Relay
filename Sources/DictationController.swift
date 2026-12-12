import Foundation
import Cocoa
import AVFoundation
import ApplicationServices

struct TargetFocusContext {
    let appPID: pid_t
    let appName: String
    let focusedWindow: AXUIElement?

    static func captureCurrent() -> TargetFocusContext? {
        guard let frontApp = NSWorkspace.shared.frontmostApplication else {
            return nil
        }
        let pid = frontApp.processIdentifier
        let name = frontApp.localizedName ?? frontApp.bundleIdentifier ?? "PID \(pid)"
        let window = queryFocusedWindow(pid: pid)
        return TargetFocusContext(appPID: pid, appName: name, focusedWindow: window)
    }

    func matchesCurrent() -> Bool {
        guard let current = Self.captureCurrent() else {
            return false
        }
        return Self.matches(original: self, current: current)
    }

    /// 纯静态窗口/应用聚焦比对，便于单元测试（任一端无法确认聚焦窗口时严格返回 false，杜绝误粘贴）
    static func matches(original: TargetFocusContext, current: TargetFocusContext) -> Bool {
        guard original.appPID == current.appPID else {
            return false
        }
        guard let origWin = original.focusedWindow, let currWin = current.focusedWindow else {
            return false
        }
        return CFEqual(origWin, currWin)
    }

    private static func queryFocusedWindow(pid: pid_t) -> AXUIElement? {
        guard AXIsProcessTrusted() else { return nil }
        let appElement = AXUIElementCreateApplication(pid)
        for attr in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(appElement, attr as CFString, &value)
            if status == .success, let cfVal = value, CFGetTypeID(cfVal) == AXUIElementGetTypeID() {
                return unsafeBitCast(cfVal, to: AXUIElement.self)
            }
        }
        return nil
    }
}

enum DictationState: Equatable {
    case idle
    case recordingPendingHold
    case recordingHandsFree
    case transcribing

    var isActive: Bool {
        self != .idle
    }
}

enum DictationTriggerSource: Equatable {
    case keyboard
    case remoteMic
}

enum RemotePTTReleaseDecision: Equatable {
    case ignore
    case discardTooShort(elapsedSec: TimeInterval)
    case stopImmediately(elapsedSec: TimeInterval)
    case drainThenStop(delayMs: Int, elapsedSec: TimeInterval)
}

enum RemotePTTPolicy {
    static func canStartSession(
        currentState: DictationState,
        activeSource: DictationTriggerSource?,
        incomingSource: DictationTriggerSource
    ) -> Bool {
        return currentState == .idle && activeSource == nil
    }

    static func evaluateRemoteRelease(
        currentState: DictationState,
        activeSource: DictationTriggerSource?,
        isDrainingTail: Bool,
        pressStartUptime: TimeInterval,
        releaseUptime: TimeInterval,
        minRecordingDurationSec: TimeInterval,
        tailDrainMs: Int
    ) -> RemotePTTReleaseDecision {
        guard currentState == .recordingPendingHold,
              activeSource == .remoteMic,
              !isDrainingTail else {
            return .ignore
        }

        let elapsedSec = max(0, releaseUptime - pressStartUptime)
        if elapsedSec < minRecordingDurationSec {
            return .discardTooShort(elapsedSec: elapsedSec)
        }

        let clampedDrain = min(max(tailDrainMs, 0), 600)
        if clampedDrain == 0 {
            return .stopImmediately(elapsedSec: elapsedSec)
        }
        return .drainThenStop(delayMs: clampedDrain, elapsedSec: elapsedSec)
    }
}

final class DictationController {
    static let shared = DictationController()

    private static let minRecordingDurationSec: TimeInterval = 0.25
    private static let maxRecordingDurationSec: TimeInterval = 300.0
    private static let minEffectivePCMBytes: Int = 3_200 // 0.10s @ 16kHz 16-bit mono

    private let audioRecorder = AudioRecorder()
    private let hud = RecordingHUD.shared

    private(set) var state: DictationState = .idle {
        didSet {
            KeyInterceptor.shared.setVoiceSessionActive(state.isActive)
            if oldValue != state {
                onStateChanged?(state)
            }
        }
    }

    var onStateChanged: ((DictationState) -> Void)?
    var onTranscriptUpdated: (() -> Void)?
    var onPermissionChanged: (() -> Void)?

    private var activeSessionID: UUID?
    private var activeTriggerSource: DictationTriggerSource?
    private var activeTargetFocus: TargetFocusContext?
    private var activeSessionConfig: ASRConfigSnapshot?
    private var pressStartUptime: TimeInterval = 0
    private var recordingStartDate: Date = Date()
    private var maxDurationTimer: Timer?
    private var pendingTailDrainWorkItem: DispatchWorkItem?
    private var isDrainingRemoteTail: Bool = false
    private var activeASRTask: URLSessionDataTask?
    private var activeStreamingSession: ASRStreamingSession?
    private var activeStreamingProvider: String?
    private var latestLivePreviewText: String = ""
    private var streamingFailedDuringRecording: Bool = false
    private var pendingFallbackRecording: AudioRecordingResult?

    private init() {}

    func handleTriggerKeyDown(uptime: TimeInterval) {
        assert(Thread.isMainThread)

        switch state {
        case .idle:
            startRecordingSession(handsFreeInitially: false, pressUptime: uptime, source: .keyboard)
        case .recordingHandsFree:
            guard activeTriggerSource == .keyboard || activeTriggerSource == nil else {
                KeyInterceptor.shared.log("[DictationController] 当前为远程麦会话，忽略本机键盘触发")
                return
            }
            KeyInterceptor.shared.log("[DictationController] 免提模式下再次按键，结束录音并开始识别")
            stopAndTranscribe(stopUptime: uptime)
        case .recordingPendingHold, .transcribing:
            break
        }
    }

    func handleTriggerKeyUp(uptime: TimeInterval) {
        assert(Thread.isMainThread)
        guard state == .recordingPendingHold, activeTriggerSource == .keyboard else { return }

        let elapsedMs = max(0, (uptime - pressStartUptime) * 1000.0)
        let thresholdMs = Double(ASRConfig.shared.snapshot().holdThresholdMs)

        if elapsedMs < thresholdMs {
            KeyInterceptor.shared.log(
                "[DictationController] 短按释放 (\(Int(elapsedMs))ms < \(Int(thresholdMs))ms)，进入免提录音"
            )
            state = .recordingHandsFree
            hud.updateRecordingMode(handsFree: true)
        } else {
            KeyInterceptor.shared.log(
                "[DictationController] 长按释放 (\(Int(elapsedMs))ms >= \(Int(thresholdMs))ms)，结束录音并识别"
            )
            stopAndTranscribe(stopUptime: uptime)
        }
    }

    func handleRemoteTriggerKeyDown(at uptime: TimeInterval) {
        assert(Thread.isMainThread)

        guard RemotePTTPolicy.canStartSession(
            currentState: state,
            activeSource: activeTriggerSource,
            incomingSource: .remoteMic
        ) else {
            KeyInterceptor.shared.log(
                "[DictationController] 当前已有活跃会话 (state=\(state), source=\(String(describing: activeTriggerSource)))，忽略远程麦按下"
            )
            return
        }

        startRecordingSession(handsFreeInitially: false, pressUptime: uptime, source: .remoteMic)
    }

    func handleRemoteTriggerKeyUp(at uptime: TimeInterval) {
        assert(Thread.isMainThread)

        let cfg = activeSessionConfig ?? ASRConfig.shared.snapshot()
        let decision = RemotePTTPolicy.evaluateRemoteRelease(
            currentState: state,
            activeSource: activeTriggerSource,
            isDrainingTail: isDrainingRemoteTail,
            pressStartUptime: pressStartUptime,
            releaseUptime: uptime,
            minRecordingDurationSec: Self.minRecordingDurationSec,
            tailDrainMs: cfg.remoteTailDrainMs
        )

        switch decision {
        case .ignore:
            return
        case .discardTooShort(let elapsedSec):
            KeyInterceptor.shared.log(
                "[DictationController] 远程麦按住时长过短 (\(String(format: "%.2f", elapsedSec))s < \(String(format: "%.2f", Self.minRecordingDurationSec))s)，已丢弃"
            )
            clearActiveSessionState()
            resetStreamingState(cancelSession: true)
            audioRecorder.cancelRecording()
            state = .idle
            hud.showToast(style: .warning, title: "录音过短", subtitle: nil, duration: 1.4)
        case .stopImmediately(let elapsedSec):
            KeyInterceptor.shared.log(
                "[DictationController] 远程麦松开 (\(String(format: "%.2f", elapsedSec))s, tailDrain=0ms)，立即结束录音并识别"
            )
            stopAndTranscribe(stopUptime: uptime, measuredHoldDurationSec: elapsedSec)
        case .drainThenStop(let delayMs, let elapsedSec):
            guard let sessionID = activeSessionID else { return }
            KeyInterceptor.shared.log(
                "[DictationController] 远程麦松开 (\(String(format: "%.2f", elapsedSec))s)，等待 \(delayMs)ms 尾音缓冲后停录转写"
            )
            cancelPendingTailDrain()
            isDrainingRemoteTail = true
            let workItem = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                guard self.activeSessionID == sessionID,
                      self.activeTriggerSource == .remoteMic,
                      self.state == .recordingPendingHold else { return }
                self.pendingTailDrainWorkItem = nil
                self.isDrainingRemoteTail = false
                self.stopAndTranscribe(
                    stopUptime: ProcessInfo.processInfo.systemUptime,
                    measuredHoldDurationSec: elapsedSec
                )
            }
            pendingTailDrainWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMs), execute: workItem)
        }
    }

    func handleCancelKeyDown() {
        assert(Thread.isMainThread)
        guard state.isActive else { return }

        KeyInterceptor.shared.log("[DictationController] 收到 Esc 取消指令 (原状态: \(state), source=\(String(describing: activeTriggerSource)), draining=\(isDrainingRemoteTail))")
        cancelActiveSession(showCancelledToast: true)
    }

    /// 供状态栏菜单“测试触发”使用：空闲时直接进入免提录音，录音中则停止并识别
    func toggleFromMenuTest() {
        assert(Thread.isMainThread)
        let nowUptime = ProcessInfo.processInfo.systemUptime

        switch state {
        case .idle:
            KeyInterceptor.shared.log("[DictationController] 菜单触发测试：开始免提听写")
            startRecordingSession(handsFreeInitially: true, pressUptime: nowUptime, source: .keyboard)
        case .recordingPendingHold, .recordingHandsFree:
            KeyInterceptor.shared.log("[DictationController] 菜单触发测试：结束录音并识别")
            stopAndTranscribe(stopUptime: nowUptime)
        case .transcribing:
            KeyInterceptor.shared.log("[DictationController] 正在识别中，忽略菜单测试触发")
        }
    }

    func cancelActiveSession(showCancelledToast: Bool) {
        assert(Thread.isMainThread)
        let wasActive = state.isActive

        clearActiveSessionState()
        activeASRTask?.cancel()
        activeASRTask = nil
        resetStreamingState(cancelSession: true)
        audioRecorder.cancelRecording()
        state = .idle

        if showCancelledToast && wasActive {
            hud.showToast(style: .info, title: "已取消", subtitle: nil, duration: 1.2)
        } else {
            hud.hideImmediately()
        }
    }

    private func startRecordingSession(
        handsFreeInitially: Bool,
        pressUptime: TimeInterval,
        source: DictationTriggerSource
    ) {
        let authStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        switch authStatus {
        case .notDetermined:
            KeyInterceptor.shared.log("[DictationController] 麦克风权限尚未授权，正在发起请求...")
            hud.showToast(style: .info, title: "请在弹窗中允许麦克风权限", subtitle: nil, duration: 2.0)
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                DispatchQueue.main.async {
                    self?.onPermissionChanged?()
                    if granted {
                        KeyInterceptor.shared.log("[DictationController] 用户已授予麦克风权限")
                        self?.hud.showToast(style: .success, title: "麦克风已授权，请再次按键开始", subtitle: nil, duration: 1.6)
                    } else {
                        KeyInterceptor.shared.log("[DictationController] 用户拒绝了麦克风权限")
                        self?.hud.showToast(style: .warning, title: "请开启麦克风权限", subtitle: nil, duration: 1.8)
                    }
                }
            }
            return
        case .denied, .restricted:
            KeyInterceptor.shared.log("[DictationController] 麦克风权限被拒绝/受限 (status=\(authStatus.rawValue))")
            hud.showToast(style: .warning, title: "请开启麦克风权限", subtitle: "系统设置 → 隐私与安全性 → 麦克风", duration: 1.8)
            return
        case .authorized:
            break
        @unknown default:
            KeyInterceptor.shared.log("[DictationController] 未知麦克风权限状态，中止录音")
            hud.showToast(style: .warning, title: "请开启麦克风权限", subtitle: nil, duration: 1.8)
            return
        }

        let sessionID = UUID()
        let startDate = Date()
        let cfg = ASRConfig.shared.snapshot()

        let inputSelection: AudioInputSelection
        let hudSourceBadge: String?
        switch source {
        case .remoteMic:
            let targetID = cfg.normalizedRemoteInputDeviceUID
            let devices = AudioDeviceManager.listInputDevices()
            let resolvedDevice = AudioDeviceManager.findInputDevice(matching: targetID, in: devices)
            let selection = AudioInputSelection.strictDevice(
                identifier: targetID,
                displayName: resolvedDevice?.name
            )
            if case .failure(let deviceError) = AudioDeviceManager.resolveDevice(for: selection, in: devices) {
                KeyInterceptor.shared.log("[DictationController] 远程麦设备不可用，已中止录音（绝不回退本机麦）: \(deviceError.localizedDescription)")
                hud.showToast(style: .error, title: deviceError.localizedDescription, subtitle: nil, duration: 2.2)
                return
            }
            inputSelection = selection
            hudSourceBadge = resolvedDevice?.name ?? "远程麦"
            KeyInterceptor.shared.log("[DictationController] 启动远程麦 PTT 录音，严格绑定设备: \(hudSourceBadge ?? targetID) (\(targetID))")
        case .keyboard:
            inputSelection = .systemDefault(avoidingIdentifiers: cfg.keyboardAvoidedDeviceIdentifiers)
            hudSourceBadge = nil
        }

        clearActiveSessionState()
        resetStreamingState(cancelSession: true)
        activeSessionID = sessionID
        activeTriggerSource = source
        activeTargetFocus = TargetFocusContext.captureCurrent()
        activeSessionConfig = cfg
        pressStartUptime = pressUptime
        recordingStartDate = startDate
        let effectiveHandsFree = (source == .remoteMic) ? false : handsFreeInitially
        state = effectiveHandsFree ? .recordingHandsFree : .recordingPendingHold

        playFeedbackSound(named: "Tink")
        hud.showRecording(handsFree: effectiveHandsFree, startDate: startDate, sourceBadge: hudSourceBadge)
        scheduleMaxDurationTimer(for: sessionID)

        if cfg.supportsLiveStreaming, let stream = ASRStreamingSession(config: cfg) {
            activeStreamingSession = stream

            stream.onReady = { [weak self] provider in
                guard let self = self, self.activeSessionID == sessionID else { return }
                if !provider.isEmpty {
                    self.activeStreamingProvider = provider
                }
                KeyInterceptor.shared.log("[DictationController] 实时字幕会话就绪: provider=\(provider)")
            }

            stream.onPartial = { [weak self] text, provider in
                guard let self = self, self.activeSessionID == sessionID else { return }
                if let provider = provider, !provider.isEmpty {
                    self.activeStreamingProvider = provider
                }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                self.latestLivePreviewText = trimmed
                if self.state == .recordingPendingHold || self.state == .recordingHandsFree {
                    let isHandsFree = (self.state == .recordingHandsFree)
                    self.hud.updateLiveTranscript(
                        trimmed,
                        providerLabel: self.activeStreamingProvider ?? cfg.hudProviderLabel,
                        handsFree: isHandsFree
                    )
                }
            }

            stream.onPolishing = { [weak self] rawText, provider in
                guard let self = self, self.activeSessionID == sessionID else { return }
                if let provider = provider, !provider.isEmpty {
                    self.activeStreamingProvider = provider
                }
                let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    self.latestLivePreviewText = trimmed
                }
                if self.state == .transcribing {
                    let preview = self.latestLivePreviewText.isEmpty ? nil : self.latestLivePreviewText
                    self.hud.showPolishing(modelLabel: "asr-hub 服务端", previewText: preview)
                }
            }

            stream.onFinal = { [weak self] transcription in
                guard let self = self, self.activeSessionID == sessionID, self.state == .transcribing else { return }
                let expectedFocus = self.activeTargetFocus
                self.activeStreamingSession = nil
                self.pendingFallbackRecording = nil
                self.handleASRResult(
                    .success(transcription),
                    config: cfg,
                    sessionID: sessionID,
                    expectedTargetFocus: expectedFocus
                )
            }

            stream.onFailure = { [weak self] error in
                guard let self = self, self.activeSessionID == sessionID else { return }
                if case .cancelled = error { return }
                self.activeStreamingSession = nil

                if self.state == .recordingPendingHold || self.state == .recordingHandsFree {
                    self.streamingFailedDuringRecording = true
                    KeyInterceptor.shared.log(
                        "[DictationController] 实时字幕连接在录音中异常 (\(error.localizedDescription))，已保持录音并将于停录后无缝回退 HTTP"
                    )
                    return
                }

                if self.state == .transcribing {
                    if let fallbackRecording = self.pendingFallbackRecording {
                        self.pendingFallbackRecording = nil
                        let expectedFocus = self.activeTargetFocus
                        KeyInterceptor.shared.log(
                            "[DictationController] 流式转写失败 (\(error.localizedDescription))，自动无缝回退 HTTP 转写"
                        )
                        self.runHTTPTranscription(
                            recording: fallbackRecording,
                            config: cfg,
                            sessionID: sessionID,
                            expectedTargetFocus: expectedFocus
                        )
                    } else {
                        self.streamingFailedDuringRecording = true
                        KeyInterceptor.shared.log(
                            "[DictationController] 实时字幕在停录收尾瞬间中断 (\(error.localizedDescription))，音频收齐后将自动回退 HTTP"
                        )
                    }
                }
            }

            stream.start()
        }

        let onPCMChunk: ((Data) -> Void)? = activeStreamingSession.map { stream in
            return { [weak stream] chunk in
                stream?.sendPCM(chunk)
            }
        }

        audioRecorder.startRecording(
            sessionID: sessionID,
            preferredInputDevice: inputSelection,
            onLevel: { [weak self] level in
                guard let self = self, self.activeSessionID == sessionID else { return }
                if self.state == .recordingPendingHold || self.state == .recordingHandsFree {
                    self.hud.updateAudioLevel(level)
                }
            },
            onError: { [weak self] error in
                guard let self = self, self.activeSessionID == sessionID else { return }
                KeyInterceptor.shared.log("[DictationController] 录音引擎异常: \(error.localizedDescription)")
                self.clearActiveSessionState()
                self.resetStreamingState(cancelSession: true)
                self.state = .idle
                self.hud.showToast(style: .error, title: error.localizedDescription, subtitle: nil, duration: 2.2)
            },
            onWarning: { [weak self] warning in
                guard let self = self, self.activeSessionID == sessionID else { return }
                KeyInterceptor.shared.log("[DictationController] 录音设备告警（已保留已录 PCM）: \(warning)")
            },
            onPCMChunk: onPCMChunk
        )
    }

    private func stopAndTranscribe(stopUptime: TimeInterval, measuredHoldDurationSec: TimeInterval? = nil) {
        guard let sessionID = activeSessionID,
              state == .recordingPendingHold || state == .recordingHandsFree else {
            return
        }

        invalidateMaxDurationTimer()
        cancelPendingTailDrain()

        let cfg = activeSessionConfig ?? ASRConfig.shared.snapshot()
        let source = activeTriggerSource ?? .keyboard
        let effectiveMinDurationSec: TimeInterval
        if source == .remoteMic {
            effectiveMinDurationSec = Self.minRecordingDurationSec
        } else {
            effectiveMinDurationSec = min(
                Self.minRecordingDurationSec,
                Double(cfg.holdThresholdMs) / 1000.0 * 0.8
            )
        }
        let elapsedSec = measuredHoldDurationSec ?? max(0, stopUptime - pressStartUptime)
        if elapsedSec < effectiveMinDurationSec {
            KeyInterceptor.shared.log(
                "[DictationController] 录音时长过短 (\(String(format: "%.2f", elapsedSec))s < \(String(format: "%.2f", effectiveMinDurationSec))s)，已丢弃"
            )
            clearActiveSessionState()
            resetStreamingState(cancelSession: true)
            audioRecorder.cancelRecording()
            state = .idle
            hud.showToast(style: .warning, title: "录音过短", subtitle: nil, duration: 1.4)
            return
        }

        // 严格保持起录时锁定的目标窗口焦点，不在停录阶段补采新窗口
        let expectedTargetFocus = activeTargetFocus

        playFeedbackSound(named: "Pop")

        state = .transcribing
        let initialPreview = latestLivePreviewText.isEmpty ? nil : latestLivePreviewText
        hud.showTranscribing(
            providerLabel: activeStreamingProvider ?? cfg.hudProviderLabel,
            polish: cfg.shouldUseServerSideLLMPolish,
            previewText: initialPreview
        )

        audioRecorder.stopRecording(sessionID: sessionID) { [weak self] recording in
            guard let self = self else { return }
            guard self.activeSessionID == sessionID, self.state == .transcribing else { return }

            if recording.pcmByteCount < Self.minEffectivePCMBytes {
                KeyInterceptor.shared.log(
                    "[DictationController] 采集音频有效字节不足 (pcmBytes=\(recording.pcmByteCount), elapsed=\(String(format: "%.2f", elapsedSec))s)"
                )
                self.clearActiveSessionState()
                self.resetStreamingState(cancelSession: true)
                self.state = .idle
                let msg = elapsedSec < 0.5 ? "录音过短" : "未采集到有效音频"
                self.hud.showToast(style: .warning, title: msg, subtitle: nil, duration: 1.6)
                return
            }

            self.pendingFallbackRecording = recording

            if let stream = self.activeStreamingSession, !self.streamingFailedDuringRecording {
                KeyInterceptor.shared.log(
                    "[DictationController] 录音结束: 音频 \(String(format: "%.2f", recording.durationSeconds))s, WAV \(recording.wavData.count) bytes, 发送流式 finish 至 \(cfg.logSafeTargetDescription)"
                )
                stream.finish(durationSeconds: recording.durationSeconds)
            } else {
                self.pendingFallbackRecording = nil
                self.runHTTPTranscription(
                    recording: recording,
                    config: cfg,
                    sessionID: sessionID,
                    expectedTargetFocus: expectedTargetFocus
                )
            }
        }
    }

    private func runHTTPTranscription(
        recording: AudioRecordingResult,
        config cfg: ASRConfigSnapshot,
        sessionID: UUID,
        expectedTargetFocus: TargetFocusContext?
    ) {
        guard activeSessionID == sessionID, state == .transcribing else { return }

        KeyInterceptor.shared.log(
            "[DictationController] 录音结束: 音频 \(String(format: "%.2f", recording.durationSeconds))s, WAV \(recording.wavData.count) bytes, 提交 HTTP 转写至 \(cfg.logSafeTargetDescription)"
        )

        activeASRTask = ASRClient.shared.transcribe(
            wavData: recording.wavData,
            durationSeconds: recording.durationSeconds,
            config: cfg
        ) { [weak self] result in
            guard let self = self else { return }
            guard self.activeSessionID == sessionID else { return }

            self.activeASRTask = nil
            self.handleASRResult(
                result,
                config: cfg,
                sessionID: sessionID,
                expectedTargetFocus: expectedTargetFocus
            )
        }
    }

    private func handleASRResult(
        _ result: Result<ASRTranscriptionResult, ASRError>,
        config cfg: ASRConfigSnapshot,
        sessionID: UUID,
        expectedTargetFocus: TargetFocusContext?
    ) {
        guard activeSessionID == sessionID else { return }

        switch result {
        case .success(let transcription):
            if cfg.shouldUseClientDirectLLMPolish {
                let rawTrimmed = transcription.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if rawTrimmed.isEmpty {
                    clearActiveSessionState()
                    resetStreamingState(cancelSession: false)
                    state = .idle
                    handleTranscriptionSuccess(transcription, expectedTargetFocus: expectedTargetFocus)
                    return
                }

                // 进入客户端直连 LLM 润色阶段，继续保持 .transcribing 状态以便 Esc 取消，并在浮层保留预览文本
                let modelName = cfg.normalizedClientLLMModel
                let polishStart = Date()
                let preview: String? = cfg.livePreviewEnabled ? rawTrimmed : nil
                hud.showPolishing(modelLabel: modelName, previewText: preview)
                KeyInterceptor.shared.log(
                    "[DictationController] 原始转写完成 (\(transcription.text.count) 字)，开始客户端直连 LLM 润色: model=\(modelName)"
                )

                activeASRTask = ASRClient.shared.polishTextDirect(
                    text: transcription.text,
                    config: cfg
                ) { [weak self] polishResult in
                    guard let self = self else { return }
                    guard self.activeSessionID == sessionID else { return }

                    self.activeASRTask = nil
                    self.clearActiveSessionState()
                    self.resetStreamingState(cancelSession: false)
                    self.state = .idle

                    let polishMs = Date().timeIntervalSince(polishStart) * 1000.0
                    switch polishResult {
                    case .success(let polishedText):
                        KeyInterceptor.shared.log(
                            "[DictationController] 客户端直连 LLM 润色成功: model=\(modelName), polishLatency=\(Int(polishMs))ms, chars=\(transcription.text.count)->\(polishedText.count)"
                        )
                        let finalResult = ASRTranscriptionResult(
                            text: polishedText,
                            rawText: transcription.text,
                            provider: transcription.provider,
                            latencyMs: transcription.latencyMs + polishMs,
                            llmMode: "client_direct",
                            llmError: nil
                        )
                        self.handleTranscriptionSuccess(finalResult, expectedTargetFocus: expectedTargetFocus)
                    case .failure(let polishError):
                        if case .cancelled = polishError { return }
                        KeyInterceptor.shared.log(
                            "[DictationController] 客户端直连 LLM 润色失败，已安全降级使用原始转写文本: \(polishError.localizedDescription)"
                        )
                        let fallbackResult = ASRTranscriptionResult(
                            text: transcription.text,
                            rawText: transcription.text,
                            provider: transcription.provider,
                            latencyMs: transcription.latencyMs,
                            llmMode: "client_direct_fallback",
                            llmError: polishError.localizedDescription
                        )
                        self.handleTranscriptionSuccess(fallbackResult, expectedTargetFocus: expectedTargetFocus)
                    }
                }
                return
            }

            clearActiveSessionState()
            resetStreamingState(cancelSession: false)
            state = .idle
            if let llmError = transcription.llmError, !llmError.isEmpty {
                KeyInterceptor.shared.log("[DictationController] LLM 润色异常已降级原文: \(llmError)")
            }
            handleTranscriptionSuccess(transcription, expectedTargetFocus: expectedTargetFocus)

        case .failure(let error):
            clearActiveSessionState()
            resetStreamingState(cancelSession: false)
            state = .idle
            if case .cancelled = error { return }
            KeyInterceptor.shared.log("[DictationController] 在线识别失败: \(error.localizedDescription)")
            hud.showToast(style: .error, title: error.hudShortMessage, subtitle: nil, duration: 1.8)
        }
    }

    private func resetStreamingState(cancelSession: Bool) {
        if cancelSession {
            activeStreamingSession?.cancel()
        }
        activeStreamingSession = nil
        activeStreamingProvider = nil
        latestLivePreviewText = ""
        streamingFailedDuringRecording = false
        pendingFallbackRecording = nil
    }

    private func handleTranscriptionSuccess(
        _ result: ASRTranscriptionResult,
        expectedTargetFocus: TargetFocusContext?
    ) {
        let trimmedText = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else {
            KeyInterceptor.shared.log("[DictationController] 识别结果为空白文本，未粘贴")
            hud.showToast(style: .warning, title: "未识别到语音内容", subtitle: nil, duration: 1.4)
            return
        }

        // 粘贴前严格核验起录时目标应用与聚焦窗口：未捕获或已切换时均跳过自动 Cmd+V，直接复制到剪贴板并存入历史
        let focusVerified = expectedTargetFocus?.matchesCurrent() ?? false
        if !focusVerified {
            let currentFocus = TargetFocusContext.captureCurrent()
            let origDesc = expectedTargetFocus.map {
                "\($0.appName)[pid=\($0.appPID), win=\($0.focusedWindow != nil ? "ok" : "nil")]"
            } ?? "nil"
            let currentDesc = currentFocus.map {
                "\($0.appName)[pid=\($0.appPID), win=\($0.focusedWindow != nil ? "ok" : "nil")]"
            } ?? "unknown"
            _ = TextInjector.shared.copyTextToClipboard(trimmedText)
            TranscriptHistoryStore.shared.add(
                text: trimmedText,
                provider: result.provider,
                outcome: .copiedFocusChanged
            )
            onTranscriptUpdated?()
            KeyInterceptor.shared.log(
                "[DictationController] 目标窗口已切换或无法确认 (原: \(origDesc), 现: \(currentDesc))，已跳过自动粘贴并将结果复制到剪贴板及历史 (chars=\(trimmedText.count))"
            )
            hud.showToast(
                style: .warning,
                title: "目标窗口已切换 · 已复制到剪贴板",
                subtitle: "切回后按 ⌘V 粘贴 · 已存入历史",
                duration: 2.2
            )
            return
        }

        let injectOutcome = TextInjector.shared.inject(text: trimmedText)
        switch injectOutcome {
        case .empty:
            KeyInterceptor.shared.log("[DictationController] 识别结果为空白文本，未粘贴")
            hud.showToast(style: .warning, title: "未识别到语音内容", subtitle: nil, duration: 1.4)
        case .injected(let finalText):
            let latencySec = result.latencyMs / 1000.0
            let providerName = result.provider ?? "-"
            KeyInterceptor.shared.log(
                "[DictationController] 识别上屏成功: provider=\(providerName), latency=\(Int(result.latencyMs))ms, chars=\(finalText.count)"
            )
            TranscriptHistoryStore.shared.add(
                text: finalText,
                provider: result.provider,
                outcome: .injected
            )
            onTranscriptUpdated?()
            let preview = Self.makePreview(finalText, maxChars: 22)
            let meta = Self.makeMetaSubtitle(provider: result.provider, latencySec: latencySec)
            hud.showToast(style: .success, title: preview, subtitle: meta, duration: 1.0)
        case .copiedOnlyNoAccessibility(let finalText):
            TranscriptHistoryStore.shared.add(
                text: finalText,
                provider: result.provider,
                outcome: .copiedNoAccessibility
            )
            onTranscriptUpdated?()
            let preview = Self.makePreview(finalText, maxChars: 18)
            hud.showToast(style: .warning, title: "已复制: \(preview)", subtitle: "需开启辅助功能自动粘贴", duration: 1.8)
        }
    }

    private func scheduleMaxDurationTimer(for sessionID: UUID) {
        invalidateMaxDurationTimer()
        let timer = Timer(timeInterval: Self.maxRecordingDurationSec, repeats: false) { [weak self] _ in
            guard let self = self, self.activeSessionID == sessionID else { return }
            guard self.state == .recordingPendingHold || self.state == .recordingHandsFree else { return }
            KeyInterceptor.shared.log("[DictationController] 达到最大录音时长 (\(Int(Self.maxRecordingDurationSec))s)，自动结束并识别")
            self.stopAndTranscribe(stopUptime: ProcessInfo.processInfo.systemUptime)
        }
        RunLoop.main.add(timer, forMode: .common)
        maxDurationTimer = timer
    }

    private func invalidateMaxDurationTimer() {
        maxDurationTimer?.invalidate()
        maxDurationTimer = nil
    }

    private func cancelPendingTailDrain() {
        pendingTailDrainWorkItem?.cancel()
        pendingTailDrainWorkItem = nil
        isDrainingRemoteTail = false
    }

    private func clearActiveSessionState() {
        invalidateMaxDurationTimer()
        cancelPendingTailDrain()
        activeSessionID = nil
        activeTriggerSource = nil
        activeTargetFocus = nil
        activeSessionConfig = nil
    }

    private func playFeedbackSound(named soundName: String) {
        guard ASRConfig.shared.soundFeedbackEnabled else { return }
        guard let sound = NSSound(named: NSSound.Name(soundName))?.copy() as? NSSound else { return }
        sound.volume = 0.25
        sound.play()
    }

    private static func makePreview(_ text: String, maxChars: Int) -> String {
        let singleLine = text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if singleLine.count <= maxChars {
            return singleLine
        }
        return String(singleLine.prefix(maxChars)) + "…"
    }

    private static func makeMetaSubtitle(provider: String?, latencySec: Double) -> String {
        let timeStr = String(format: "%.1fs", max(latencySec, 0.05))
        if let provider = provider, !provider.isEmpty {
            return "\(provider) · \(timeStr)"
        }
        return timeStr
    }
}
