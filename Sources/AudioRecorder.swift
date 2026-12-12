import Foundation
import AVFoundation
import CoreAudio
import QuartzCore

enum AudioRecorderError: LocalizedError, Equatable {
    case noInputDevice
    case targetInputDeviceUnavailable(String)
    case converterInitializationFailed
    case engineStartFailed(String)

    var errorDescription: String? {
        switch self {
        case .noInputDevice:
            return "未检测到可用麦克风设备"
        case .targetInputDeviceUnavailable(let identifier):
            return "未找到指定的远程麦克风设备: \(identifier)（请确认虚拟麦已启用，未回退至本机麦）"
        case .converterInitializationFailed:
            return "音频格式转换器初始化失败"
        case .engineStartFailed(let detail):
            return "录音启动失败: \(detail)"
        }
    }
}

struct AudioRecordingResult {
    let wavData: Data
    let pcmByteCount: Int
    let durationSeconds: TimeInterval
}

final class AudioRecorder {
    static let targetSampleRate: Double = 16_000
    static let targetChannels: AVAudioChannelCount = 1
    // 安全内存上限：305 秒的 16kHz 16-bit mono PCM (~9.76 MB)
    private static let maxPCMBytes = 305 * 16_000 * 2
    // 路由切换恢复退避计划：150ms 防抖 -> 300ms -> 500ms（最多 3 次）
    private static let routeRecoveryDelaysSec: [TimeInterval] = [0.15, 0.30, 0.50]
    private static let minUsablePCMBytesForPreservation: Int = 3_200
    // 实时流式推送分片阈值：100ms @ 16kHz 16-bit mono PCM (3200 bytes)
    private static let streamChunkBytes: Int = 3_200
    // 显式绑定 AU 输入设备后吸收单次自触发 AVAudioEngineConfigurationChange 的有效时间窗
    private static let selfBindConfigChangeWindowSec: CFTimeInterval = 0.8

    private let engineQueue = DispatchQueue(label: "com.lynn.F5Relay.audioEngineQueue", qos: .userInitiated)
    private let bufferLock = NSLock()

    private var engine: AVAudioEngine?
    private var converter: AVAudioConverter?
    private var monoIntermediateFormat: AVAudioFormat?
    private var configChangeObserver: NSObjectProtocol?
    private var pendingRouteRecoveryWorkItem: DispatchWorkItem?
    private var activeOnLevel: ((Float) -> Void)?
    private var activeOnError: ((Error) -> Void)?
    private var activeOnWarning: ((String) -> Void)?
    private var activeOnPCMChunk: ((Data) -> Void)?
    private var activeInputSelection: AudioInputSelection = .systemDefault(avoidingIdentifiers: [])
    // 仅在 engineQueue 访问：用于识别并吸收显式设置 kAudioOutputUnitProperty_CurrentDevice 引发的首次自触发通知
    private var lastExplicitBoundDeviceID: AudioDeviceID?
    private var lastExplicitBindTimestamp: CFTimeInterval = 0
    private var suppressSelfBindConfigChangeCount: Int = 0
    // 仅在 engineQueue 访问：严格模式会话期间监听系统音频设备列表变化，监测目标远程麦移除并立即中止
    private var deviceListListenerBlock: AudioObjectPropertyListenerBlock?
    private var activeStrictTargetDeviceID: AudioDeviceID?
    private var activeStrictTargetIdentifier: String?

    deinit {
        pendingRouteRecoveryWorkItem?.cancel()
        if let observer = configChangeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let listener = deviceListListenerBlock {
            AudioDeviceManager.removeDeviceListChangeListener(listener, on: engineQueue)
        }
    }

    // 受 bufferLock 保护的录音数据与状态
    private var activeSessionID: UUID?
    private var isAcceptingAudio: Bool = false
    private var pcmBuffer = Data()
    private var pendingStreamBuffer = Data()
    private var smoothedLevel: Float = 0
    private var lastLevelDispatchTime: CFTimeInterval = 0

    private let targetFormat: AVAudioFormat = {
        guard let fmt = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: AudioRecorder.targetSampleRate,
            channels: AudioRecorder.targetChannels,
            interleaved: true
        ) else {
            fatalError("Failed to initialize 16kHz mono PCM16 AVAudioFormat")
        }
        return fmt
    }()

    /// 纯内存封装标准 44 字节 RIFF/WAVE 头（16-bit PCM little-endian），便于单元测试
    static func makeWAVData(fromPCM16 pcmData: Data, sampleRate: Int = 16_000, channels: Int = 1) -> Data {
        let clampedChannels = max(channels, 1)
        let clampedSampleRate = max(sampleRate, 1)
        let bitsPerSample = 16
        let byteRate = clampedSampleRate * clampedChannels * (bitsPerSample / 8)
        let blockAlign = clampedChannels * (bitsPerSample / 8)
        let dataSize = UInt32(min(pcmData.count, Int(UInt32.max) - 36))
        let chunkSize = UInt32(36) &+ dataSize

        var header = Data(capacity: 44 + pcmData.count)

        func appendASCII(_ str: String) {
            header.append(contentsOf: str.utf8)
        }

        func appendLE<T: FixedWidthInteger>(_ value: T) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { header.append(contentsOf: $0) }
        }

        appendASCII("RIFF")
        appendLE(chunkSize)
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendLE(UInt32(16))                   // PCM fmt chunk size
        appendLE(UInt16(1))                    // AudioFormat = 1 (PCM)
        appendLE(UInt16(clampedChannels))      // NumChannels
        appendLE(UInt32(clampedSampleRate))    // SampleRate
        appendLE(UInt32(byteRate))             // ByteRate
        appendLE(UInt16(blockAlign))           // BlockAlign
        appendLE(UInt16(bitsPerSample))        // BitsPerSample
        appendASCII("data")
        appendLE(dataSize)                     // Subchunk2Size
        header.append(pcmData.prefix(Int(dataSize)))

        return header
    }

    func startRecording(
        sessionID: UUID,
        preferredInputDevice: AudioInputSelection = .systemDefault(avoidingIdentifiers: []),
        onLevel: @escaping (Float) -> Void,
        onError: @escaping (Error) -> Void,
        onWarning: ((String) -> Void)? = nil,
        onPCMChunk: ((Data) -> Void)? = nil
    ) {
        bufferLock.lock()
        activeSessionID = sessionID
        isAcceptingAudio = true
        pcmBuffer.removeAll(keepingCapacity: false)
        pcmBuffer.reserveCapacity(16_000 * 2 * 10)
        pendingStreamBuffer.removeAll(keepingCapacity: false)
        pendingStreamBuffer.reserveCapacity(Self.streamChunkBytes * 2)
        smoothedLevel = 0
        lastLevelDispatchTime = 0
        bufferLock.unlock()

        engineQueue.async { [weak self] in
            guard let self = self else { return }

            // 先清理可能残留的旧实例，每次会话新建 AVAudioEngine 以适配 AirPods/内置麦克风切换
            self.teardownEngineOnQueue()

            guard self.isSessionCurrent(sessionID) else { return }

            self.activeInputSelection = preferredInputDevice
            self.activeOnLevel = onLevel
            self.activeOnError = onError
            self.activeOnWarning = onWarning
            self.activeOnPCMChunk = onPCMChunk

            let newEngine = AVAudioEngine()
            self.engine = newEngine
            self.installConfigChangeObserverOnQueue(for: newEngine, sessionID: sessionID)

            switch self.configureTapAndStartOnQueue(
                engine: newEngine,
                sessionID: sessionID,
                onLevel: onLevel,
                onPCMChunk: onPCMChunk
            ) {
            case .success(let started):
                KeyInterceptor.shared.log(
                    "[AudioRecorder] 录音引擎已启动: device=\(started.deviceDescription), hw=\(Int(started.format.sampleRate))Hz/\(started.format.channelCount)ch -> 16000Hz/1ch PCM16"
                )
            case .failure(let error):
                let stillCurrent = self.isSessionCurrent(sessionID)
                self.teardownEngineOnQueue()
                if stillCurrent {
                    self.finishWithError(sessionID: sessionID, error: error, onError: onError)
                } else {
                    KeyInterceptor.shared.log(
                        "[AudioRecorder] 录音引擎启动失败但会话已结束，静默忽略: \(error.localizedDescription)"
                    )
                }
            }
        }
    }

    private func installConfigChangeObserverOnQueue(for targetEngine: AVAudioEngine, sessionID: UUID) {
        if let oldObserver = configChangeObserver {
            NotificationCenter.default.removeObserver(oldObserver)
            configChangeObserver = nil
        }

        // 监听音频路由/硬件格式变更（如 AirPods A2DP -> HFP 切换），防抖并退避重试重建新引擎，绝不清空已录 PCM
        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: targetEngine,
            queue: nil
        ) { [weak self, weak targetEngine] _ in
            guard let self = self else { return }
            self.engineQueue.async { [weak self, weak targetEngine] in
                guard let self = self,
                      let currentEngine = self.engine,
                      let notifiedEngine = targetEngine,
                      currentEngine === notifiedEngine,
                      self.isSessionCurrent(sessionID) else {
                    return
                }
                if self.shouldAbsorbSelfTriggeredConfigChangeOnQueue(for: currentEngine) {
                    return
                }
                if self.abortStrictSessionIfTargetMissingOnQueue(sessionID: sessionID, reason: "AVAudioEngineConfigurationChange") {
                    return
                }
                self.scheduleRouteRecoveryOnQueue(sessionID: sessionID, attemptIndex: 0)
            }
        }
    }

    private func installStrictDeviceRemovalListenerOnQueue(
        for deviceID: AudioDeviceID,
        identifier: String,
        sessionID: UUID
    ) {
        removeStrictDeviceRemovalListenerOnQueue()
        activeStrictTargetDeviceID = deviceID
        activeStrictTargetIdentifier = identifier
        deviceListListenerBlock = AudioDeviceManager.addDeviceListChangeListener(on: engineQueue) { [weak self] in
            guard let self = self,
                  self.isSessionCurrent(sessionID),
                  let expectedID = self.activeStrictTargetDeviceID,
                  expectedID == deviceID else {
                return
            }
            _ = self.abortStrictSessionIfTargetMissingOnQueue(
                sessionID: sessionID,
                reason: "kAudioHardwarePropertyDevices"
            )
        }
    }

    private func removeStrictDeviceRemovalListenerOnQueue() {
        if let listener = deviceListListenerBlock {
            AudioDeviceManager.removeDeviceListChangeListener(listener, on: engineQueue)
            deviceListListenerBlock = nil
        }
        activeStrictTargetDeviceID = nil
        activeStrictTargetIdentifier = nil
    }

    /// 严格模式专用：若目标远程麦克风已从系统音频设备列表消失，立即中止会话并报错（不重试、不保留旧音频、不回退本机麦）。
    private func abortStrictSessionIfTargetMissingOnQueue(sessionID: UUID, reason: String) -> Bool {
        guard case .strictDevice(let rawIdentifier, _) = activeInputSelection else {
            return false
        }
        let availableDevices = AudioDeviceManager.listInputDevices()
        if let expectedID = activeStrictTargetDeviceID {
            if availableDevices.contains(where: { $0.id == expectedID }) {
                return false
            }
            let missingLabel = activeStrictTargetIdentifier ?? rawIdentifier
            KeyInterceptor.shared.log(
                "[AudioRecorder] 严格模式检测到远程麦克风断开 (\(reason)): deviceID=\(expectedID), target=\(missingLabel)，立即中止录音（不重试、不保留旧音频）"
            )
            abortStrictDeviceSessionOnQueue(
                sessionID: sessionID,
                error: AudioRecorderError.targetInputDeviceUnavailable(missingLabel)
            )
            return true
        }
        if case .failure(let err) = AudioDeviceManager.resolveDevice(for: activeInputSelection, in: availableDevices) {
            KeyInterceptor.shared.log(
                "[AudioRecorder] 严格模式检测到远程麦克风不可用 (\(reason)): \(err.localizedDescription)，立即中止录音"
            )
            abortStrictDeviceSessionOnQueue(sessionID: sessionID, error: err)
            return true
        }
        return false
    }

    private func abortStrictDeviceSessionOnQueue(sessionID: UUID, error: Error) {
        let onError = activeOnError
        teardownEngineOnQueue()
        if let onError = onError {
            finishWithError(sessionID: sessionID, error: error, onError: onError)
        } else {
            bufferLock.lock()
            if activeSessionID == sessionID {
                activeSessionID = nil
                isAcceptingAudio = false
                pcmBuffer.removeAll(keepingCapacity: false)
                pendingStreamBuffer.removeAll(keepingCapacity: false)
            }
            bufferLock.unlock()
        }
    }

    private func shouldAbsorbSelfTriggeredConfigChangeOnQueue(for currentEngine: AVAudioEngine) -> Bool {
        guard suppressSelfBindConfigChangeCount > 0,
              let expectedID = lastExplicitBoundDeviceID else {
            return false
        }

        let elapsed = CACurrentMediaTime() - lastExplicitBindTimestamp
        guard elapsed >= 0,
              elapsed < Self.selfBindConfigChangeWindowSec,
              currentEngine.isRunning else {
            suppressSelfBindConfigChangeCount = 0
            return false
        }

        var actualBoundID = AudioDeviceID(kAudioObjectUnknown)
        let readOK = F5RelayTryObjC({
            actualBoundID = AudioDeviceManager.currentBoundInputDeviceID(for: currentEngine)
        }, nil)

        guard readOK,
              actualBoundID == expectedID,
              AudioDeviceManager.listInputDevices().contains(where: { $0.id == expectedID }) else {
            suppressSelfBindConfigChangeCount = 0
            return false
        }

        suppressSelfBindConfigChangeCount -= 1
        KeyInterceptor.shared.log(
            "[AudioRecorder] 吸收显式绑定设备引发的自触发 AVAudioEngineConfigurationChange: deviceID=\(expectedID) (引擎持续运行中)"
        )
        return true
    }

    private func scheduleRouteRecoveryOnQueue(sessionID: UUID, attemptIndex: Int) {
        pendingRouteRecoveryWorkItem?.cancel()
        pendingRouteRecoveryWorkItem = nil

        guard isSessionCurrent(sessionID),
              attemptIndex < Self.routeRecoveryDelaysSec.count else {
            return
        }

        let delay = Self.routeRecoveryDelaysSec[attemptIndex]
        if attemptIndex == 0 {
            KeyInterceptor.shared.log(
                "[AudioRecorder] 检测到 AVAudioEngineConfigurationChange，防抖 \(Int(delay * 1000))ms 后重建录音引擎（保留既有 PCM）"
            )
        }

        let workItem = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.pendingRouteRecoveryWorkItem = nil
            self.attemptRebuildEngineOnQueue(sessionID: sessionID, attemptIndex: attemptIndex)
        }
        pendingRouteRecoveryWorkItem = workItem
        engineQueue.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private func attemptRebuildEngineOnQueue(sessionID: UUID, attemptIndex: Int) {
        guard isSessionCurrent(sessionID),
              let onLevel = activeOnLevel,
              let onError = activeOnError else {
            return
        }

        let onWarning = activeOnWarning
        let onPCMChunk = activeOnPCMChunk

        // 拆除旧引擎但绝不清空 pcmBuffer 与会话回调
        teardownEngineInstanceOnlyOnQueue()

        let freshEngine = AVAudioEngine()
        engine = freshEngine
        installConfigChangeObserverOnQueue(for: freshEngine, sessionID: sessionID)

        switch configureTapAndStartOnQueue(
            engine: freshEngine,
            sessionID: sessionID,
            onLevel: onLevel,
            onPCMChunk: onPCMChunk
        ) {
        case .success(let started):
            KeyInterceptor.shared.log(
                "[AudioRecorder] 音频路由变更后第 \(attemptIndex + 1) 次重建成功（已保留既有 PCM）: device=\(started.deviceDescription), hw=\(Int(started.format.sampleRate))Hz/\(started.format.channelCount)ch -> 16000Hz/1ch PCM16"
            )
        case .failure(let error):
            teardownEngineInstanceOnlyOnQueue()

            let isStrictSession: Bool
            if case .strictDevice = activeInputSelection {
                isStrictSession = true
            } else {
                isStrictSession = false
            }

            if isStrictSession, case AudioRecorderError.targetInputDeviceUnavailable = error {
                KeyInterceptor.shared.log(
                    "[AudioRecorder] 严格模式路由重建失败且目标远程麦克风不可用 (\(error.localizedDescription))，立即中止录音（不重试、不保留旧音频）"
                )
                abortStrictDeviceSessionOnQueue(sessionID: sessionID, error: error)
                return
            }

            let nextAttempt = attemptIndex + 1
            if nextAttempt < Self.routeRecoveryDelaysSec.count {
                KeyInterceptor.shared.log(
                    "[AudioRecorder] 第 \(attemptIndex + 1) 次路由重建失败 (\(error.localizedDescription))，\(Int(Self.routeRecoveryDelaysSec[nextAttempt] * 1000))ms 后重试"
                )
                scheduleRouteRecoveryOnQueue(sessionID: sessionID, attemptIndex: nextAttempt)
                return
            }

            // 全部 3 次重试均失败：严格远程麦模式绝不静默保留旧音频或伪装成功；普通模式若已采集有效音频则保留等待转写
            bufferLock.lock()
            let capturedBytes = (activeSessionID == sessionID) ? pcmBuffer.count : 0
            let trailingChunk = (activeSessionID == sessionID && !pendingStreamBuffer.isEmpty) ? pendingStreamBuffer : nil
            if activeSessionID == sessionID {
                pendingStreamBuffer.removeAll(keepingCapacity: false)
            }
            bufferLock.unlock()

            if !isStrictSession && capturedBytes >= Self.minUsablePCMBytesForPreservation {
                if let trailing = trailingChunk, !trailing.isEmpty {
                    onPCMChunk?(trailing)
                }
                teardownEngineOnQueue()
                KeyInterceptor.shared.log(
                    "[AudioRecorder] 音频路由重建 3 次均失败 (\(error.localizedDescription))，已保留先前录制的 \(capturedBytes) 字节音频等待结束转写"
                )
                if let onWarning = onWarning {
                    DispatchQueue.main.async {
                        onWarning("麦克风连接中断，已保留此前录制的语音")
                    }
                }
            } else {
                teardownEngineOnQueue()
                finishWithError(sessionID: sessionID, error: error, onError: onError)
            }
        }
    }

    private func configureTapAndStartOnQueue(
        engine targetEngine: AVAudioEngine,
        sessionID: UUID,
        onLevel: @escaping (Float) -> Void,
        onPCMChunk: ((Data) -> Void)?
    ) -> Result<(format: AVAudioFormat, deviceDescription: String), Error> {
        guard isSessionCurrent(sessionID) else {
            return .failure(AudioRecorderError.engineStartFailed("录音会话已取消"))
        }

        let selection = activeInputSelection
        let availableDevices = AudioDeviceManager.listInputDevices()
        let explicitDevice: AudioInputDeviceInfo?
        switch AudioDeviceManager.resolveDevice(for: selection, in: availableDevices) {
        case .success(let device):
            explicitDevice = device
        case .failure(let error):
            return .failure(error)
        }

        lastExplicitBoundDeviceID = nil
        lastExplicitBindTimestamp = 0
        suppressSelfBindConfigChangeCount = 0

        let boundDeviceDescription: String
        var didBindExplicitDevice = false
        if let targetDevice = explicitDevice {
            var bindStatus: OSStatus = noErr
            var bindObjCError: NSError?
            let bindCallOK = F5RelayTryObjC({
                bindStatus = AudioDeviceManager.bindInputDevice(targetDevice.id, to: targetEngine)
            }, &bindObjCError)

            if !bindCallOK || bindStatus != noErr {
                let errDetail = bindObjCError?.localizedDescription ?? "OSStatus=\(bindStatus)"
                if case .strictDevice = selection {
                    KeyInterceptor.shared.log(
                        "[AudioRecorder] 严格绑定指定输入设备失败（未回退至本机麦）: name=\(targetDevice.name), uid=\(targetDevice.uid), detail=\(errDetail)"
                    )
                    return .failure(AudioRecorderError.targetInputDeviceUnavailable(targetDevice.name))
                } else {
                    KeyInterceptor.shared.log(
                        "[AudioRecorder] 避让绑定输入设备失败，回退系统默认输入: name=\(targetDevice.name), uid=\(targetDevice.uid), detail=\(errDetail)"
                    )
                    if let defaultDev = availableDevices.first(where: { $0.isDefaultInput }) {
                        boundDeviceDescription = "系统默认(\(defaultDev.name) [uid=\(defaultDev.uid)])"
                    } else {
                        boundDeviceDescription = "系统默认"
                    }
                }
            } else {
                didBindExplicitDevice = true
                lastExplicitBoundDeviceID = targetDevice.id
                lastExplicitBindTimestamp = CACurrentMediaTime()
                suppressSelfBindConfigChangeCount = 1
                boundDeviceDescription = "\(targetDevice.name) [uid=\(targetDevice.uid)]"
                if case .strictDevice = selection {
                    installStrictDeviceRemovalListenerOnQueue(
                        for: targetDevice.id,
                        identifier: targetDevice.name,
                        sessionID: sessionID
                    )
                }
            }
        } else if let defaultDev = availableDevices.first(where: { $0.isDefaultInput }) {
            boundDeviceDescription = "系统默认(\(defaultDev.name) [uid=\(defaultDev.uid)])"
        } else {
            boundDeviceDescription = "系统默认"
        }

        let inputNode = targetEngine.inputNode
        let hardwareFormat: AVAudioFormat
        if didBindExplicitDevice {
            let boundInputFormat = inputNode.inputFormat(forBus: 0)
            if boundInputFormat.sampleRate > 0, boundInputFormat.channelCount > 0 {
                hardwareFormat = boundInputFormat
            } else {
                hardwareFormat = inputNode.outputFormat(forBus: 0)
            }
        } else {
            hardwareFormat = inputNode.outputFormat(forBus: 0)
        }

        guard hardwareFormat.sampleRate > 0, hardwareFormat.channelCount > 0 else {
            return .failure(AudioRecorderError.noInputDevice)
        }

        // 优先直接用硬件格式构造转换器；若多通道 USB 声卡等无标准声道布局，则退回先提取单声道 float32 再转换
        var activeConverter = AVAudioConverter(from: hardwareFormat, to: self.targetFormat)
        var intermediateFormat: AVAudioFormat? = nil

        if activeConverter == nil,
           hardwareFormat.commonFormat == .pcmFormatFloat32,
           let monoFmt = AVAudioFormat(standardFormatWithSampleRate: hardwareFormat.sampleRate, channels: 1) {
            activeConverter = AVAudioConverter(from: monoFmt, to: self.targetFormat)
            intermediateFormat = monoFmt
        }

        guard let resolvedConverter = activeConverter else {
            return .failure(AudioRecorderError.converterInitializationFailed)
        }

        self.converter = resolvedConverter
        self.monoIntermediateFormat = intermediateFormat

        var objcError: NSError?
        let preparedOK = F5RelayTryObjC({
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: hardwareFormat) { [weak self] buffer, _ in
                self?.processTapBuffer(
                    buffer,
                    sessionID: sessionID,
                    converter: resolvedConverter,
                    monoIntermediateFormat: intermediateFormat,
                    onLevel: onLevel,
                    onPCMChunk: onPCMChunk
                )
            }
            targetEngine.prepare()
        }, &objcError)

        guard preparedOK else {
            let detail = objcError?.localizedDescription ?? "安装音频 Tap 时发生 Obj-C 异常"
            return .failure(AudioRecorderError.engineStartFailed(detail))
        }

        do {
            try targetEngine.start()
            if didBindExplicitDevice {
                lastExplicitBindTimestamp = CACurrentMediaTime()
            }
            return .success((format: hardwareFormat, deviceDescription: boundDeviceDescription))
        } catch {
            return .failure(AudioRecorderError.engineStartFailed(error.localizedDescription))
        }
    }

    func stopRecording(sessionID: UUID, completion: @escaping (AudioRecordingResult) -> Void) {
        bufferLock.lock()
        if activeSessionID == sessionID {
            isAcceptingAudio = false
        }
        bufferLock.unlock()

        engineQueue.async { [weak self] in
            guard let self = self else { return }
            let onPCMChunkToFlush = self.activeOnPCMChunk
            self.teardownEngineOnQueue()

            self.bufferLock.lock()
            let matches = (self.activeSessionID == sessionID)
            let rawPCM = matches ? self.pcmBuffer : Data()
            let trailingStreamChunk = (matches && !self.pendingStreamBuffer.isEmpty) ? self.pendingStreamBuffer : nil
            if matches {
                self.activeSessionID = nil
                self.isAcceptingAudio = false
                self.pcmBuffer.removeAll(keepingCapacity: false)
                self.pendingStreamBuffer.removeAll(keepingCapacity: false)
                self.smoothedLevel = 0
            }
            self.bufferLock.unlock()

            if let trailing = trailingStreamChunk, !trailing.isEmpty {
                onPCMChunkToFlush?(trailing)
            }

            let wavData = Self.makeWAVData(fromPCM16: rawPCM, sampleRate: Int(Self.targetSampleRate), channels: Int(Self.targetChannels))
            let duration = Double(rawPCM.count) / (Self.targetSampleRate * 2.0)
            let result = AudioRecordingResult(
                wavData: wavData,
                pcmByteCount: rawPCM.count,
                durationSeconds: duration
            )

            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    func cancelRecording() {
        bufferLock.lock()
        activeSessionID = nil
        isAcceptingAudio = false
        pcmBuffer.removeAll(keepingCapacity: false)
        pendingStreamBuffer.removeAll(keepingCapacity: false)
        smoothedLevel = 0
        bufferLock.unlock()

        engineQueue.async { [weak self] in
            self?.teardownEngineOnQueue()
        }
    }

    private func isSessionCurrent(_ sessionID: UUID) -> Bool {
        bufferLock.lock()
        defer { bufferLock.unlock() }
        return activeSessionID == sessionID && isAcceptingAudio
    }

    private func teardownEngineInstanceOnlyOnQueue() {
        pendingRouteRecoveryWorkItem?.cancel()
        pendingRouteRecoveryWorkItem = nil

        if let observer = configChangeObserver {
            NotificationCenter.default.removeObserver(observer)
            configChangeObserver = nil
        }
        if let eng = engine {
            _ = F5RelayTryObjC({
                eng.inputNode.removeTap(onBus: 0)
                if eng.isRunning {
                    eng.stop()
                }
                eng.reset()
            }, nil)
        }
        engine = nil
        converter = nil
        monoIntermediateFormat = nil
        lastExplicitBoundDeviceID = nil
        lastExplicitBindTimestamp = 0
        suppressSelfBindConfigChangeCount = 0
    }

    private func teardownEngineOnQueue() {
        removeStrictDeviceRemovalListenerOnQueue()
        teardownEngineInstanceOnlyOnQueue()
        activeOnLevel = nil
        activeOnError = nil
        activeOnWarning = nil
        activeOnPCMChunk = nil
        activeInputSelection = .systemDefault(avoidingIdentifiers: [])
    }

    private func finishWithError(sessionID: UUID, error: Error, onError: @escaping (Error) -> Void) {
        bufferLock.lock()
        let matches = (activeSessionID == sessionID)
        if matches {
            activeSessionID = nil
            isAcceptingAudio = false
            pcmBuffer.removeAll(keepingCapacity: false)
            pendingStreamBuffer.removeAll(keepingCapacity: false)
        }
        bufferLock.unlock()

        guard matches else { return }
        DispatchQueue.main.async {
            onError(error)
        }
    }

    private func processTapBuffer(
        _ inputBuffer: AVAudioPCMBuffer,
        sessionID: UUID,
        converter: AVAudioConverter,
        monoIntermediateFormat: AVAudioFormat?,
        onLevel: @escaping (Float) -> Void,
        onPCMChunk: ((Data) -> Void)?
    ) {
        guard inputBuffer.frameLength > 0 else { return }

        let sourceBuffer: AVAudioPCMBuffer
        if let monoFmt = monoIntermediateFormat {
            guard let extracted = Self.extractMonoFloatBuffer(from: inputBuffer, monoFormat: monoFmt) else {
                return
            }
            sourceBuffer = extracted
        } else {
            sourceBuffer = inputBuffer
        }

        let sampleRateRatio = targetFormat.sampleRate / sourceBuffer.format.sampleRate
        let estimatedFrames = AVAudioFrameCount(ceil(Double(sourceBuffer.frameLength) * sampleRateRatio)) + 64
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: max(estimatedFrames, 256)) else {
            return
        }

        var didProvideInput = false
        var convertError: NSError?
        let status = converter.convert(to: outputBuffer, error: &convertError) { _, outStatus in
            if didProvideInput {
                outStatus.pointee = .noDataNow
                return nil
            }
            didProvideInput = true
            outStatus.pointee = .haveData
            return sourceBuffer
        }

        guard convertError == nil,
              status == .haveData || status == .inputRanDry,
              outputBuffer.frameLength > 0,
              let int16Ptr = outputBuffer.int16ChannelData?[0] else {
            return
        }

        let frameCount = Int(outputBuffer.frameLength)
        let byteCount = frameCount * MemoryLayout<Int16>.size

        // 计算对数映射后的归一化 RMS 电平 (0.0...1.0)
        var sumSquares: Double = 0
        for i in 0..<frameCount {
            let sample = Double(int16Ptr[i]) / 32768.0
            sumSquares += sample * sample
        }
        let rms = sqrt(sumSquares / Double(max(frameCount, 1)))
        let db = 20.0 * log10(max(rms, 1e-5))
        let normalized = Float(min(max((db + 50.0) / 42.0, 0.0), 1.0))

        var levelToDispatch: Float? = nil
        var streamChunkToDispatch: Data? = nil
        let now = CACurrentMediaTime()

        bufferLock.lock()
        if activeSessionID == sessionID && isAcceptingAudio {
            if pcmBuffer.count + byteCount <= Self.maxPCMBytes {
                let rawBytes = UnsafeRawPointer(int16Ptr).assumingMemoryBound(to: UInt8.self)
                pcmBuffer.append(rawBytes, count: byteCount)
                if onPCMChunk != nil {
                    pendingStreamBuffer.append(rawBytes, count: byteCount)
                    if pendingStreamBuffer.count >= Self.streamChunkBytes {
                        streamChunkToDispatch = pendingStreamBuffer
                        pendingStreamBuffer.removeAll(keepingCapacity: true)
                    }
                }
            }
            // 快起慢落的平滑滤波，让波形更跟手
            let alpha: Float = normalized > smoothedLevel ? 0.55 : 0.25
            smoothedLevel = smoothedLevel * (1.0 - alpha) + normalized * alpha
            if now - lastLevelDispatchTime >= 0.033 {
                lastLevelDispatchTime = now
                levelToDispatch = smoothedLevel
            }
        }
        bufferLock.unlock()

        if let chunk = streamChunkToDispatch, let onPCMChunk = onPCMChunk {
            onPCMChunk(chunk)
        }

        if let level = levelToDispatch {
            DispatchQueue.main.async {
                onLevel(level)
            }
        }
    }

    private static func extractMonoFloatBuffer(from buffer: AVAudioPCMBuffer, monoFormat: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let src = buffer.floatChannelData?[0],
              let dstBuffer = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameLength),
              let dst = dstBuffer.floatChannelData?[0] else {
            return nil
        }
        dstBuffer.frameLength = buffer.frameLength
        memcpy(dst, src, Int(buffer.frameLength) * MemoryLayout<Float>.size)
        return dstBuffer
    }
}
