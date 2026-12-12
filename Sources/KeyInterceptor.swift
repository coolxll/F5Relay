import Foundation
import CoreGraphics
import Cocoa
import Carbon.HIToolbox
import os.log

struct RemoteTriggerConfig: Equatable {
    let enabled: Bool
    let key: RemoteTriggerKey
    let requireSyntheticMarker: Bool
    let eventUserData: Int64

    static let disabled = RemoteTriggerConfig(
        enabled: false,
        key: .rightOption,
        requireSyntheticMarker: true,
        eventUserData: 0x5849414F
    )
}

struct RemoteTriggerSessionState: Equatable {
    var isDown: Bool = false
    var activeKey: RemoteTriggerKey? = nil
    var requireSyntheticMarker: Bool = true
    var eventUserData: Int64 = 0x5849414F
}

enum RemoteTriggerMatchAction: Equatable {
    case passThrough
    case swallowNoOp
    case triggerDown
    case triggerUp
}

enum RemoteTriggerMatcher {
    /// 纯静态无副作用分类器，供 CGEventTap 热路径与单元测试共用。
    /// 支持 `.keyDown` / `.keyUp` / `.flagsChanged`，确保：
    /// 1) 开启 `requireSyntheticMarker` 时，物理 Mac 键盘 (`userData == 0`) 绝对原样放行；
    /// 2) 即使按键按住期间配置或模式变更，配对松开事件仍能干净收尾并吞掉；
    /// 3) 同一按压同时产生 `.flagsChanged` 与 `.keyDown`/`.keyUp` 时自动去重。
    static func classify(
        eventType: CGEventType,
        keyCode: Int64,
        rawFlags: UInt64,
        eventSourceUserData: Int64,
        isAutorepeat: Bool,
        operatingMode: OperatingMode,
        config: RemoteTriggerConfig,
        state: RemoteTriggerSessionState
    ) -> (action: RemoteTriggerMatchAction, nextState: RemoteTriggerSessionState) {
        guard eventType == .keyDown || eventType == .keyUp || eventType == .flagsChanged else {
            return (.passThrough, state)
        }

        // 已处于吞掉按下态：即使配置/模式中途变更，仍优先匹配对应松开事件以保证干净收尾
        // 注意：F13 与本机物理麦克风键 (HIDMappingManager -> kVK_F13) 共用键码，无论配置如何都强制校验合成标记
        if state.isDown {
            let heldKey = state.activeKey ?? config.key
            guard keyCode == heldKey.keyCode else {
                return (.passThrough, state)
            }
            let mustMatchMarker = state.requireSyntheticMarker || (heldKey == .f13)
            if mustMatchMarker && eventSourceUserData != state.eventUserData {
                return (.passThrough, state)
            }

            switch eventType {
            case .keyUp:
                return (.triggerUp, RemoteTriggerSessionState())
            case .keyDown:
                return (.swallowNoOp, state)
            case .flagsChanged:
                guard heldKey.isModifier else {
                    return (.passThrough, state)
                }
                if !isModifierPressed(rawFlags: rawFlags, key: heldKey) {
                    return (.triggerUp, RemoteTriggerSessionState())
                }
                return (.swallowNoOp, state)
            default:
                return (.passThrough, state)
            }
        }

        // 空闲态：仅在 ASR 模式且启用远程触发时匹配
        guard operatingMode == .asr, config.enabled else {
            return (.passThrough, state)
        }
        guard keyCode == config.key.keyCode else {
            return (.passThrough, state)
        }
        let mustMatchMarker = config.requireSyntheticMarker || (config.key == .f13)
        if mustMatchMarker && eventSourceUserData != config.eventUserData {
            return (.passThrough, state)
        }

        let nextDownState = RemoteTriggerSessionState(
            isDown: true,
            activeKey: config.key,
            requireSyntheticMarker: mustMatchMarker,
            eventUserData: config.eventUserData
        )

        switch eventType {
        case .keyDown:
            if isAutorepeat {
                return (.swallowNoOp, state)
            }
            return (.triggerDown, nextDownState)
        case .keyUp:
            // 孤立匹配的远程松开事件：吞掉防泄露至其他应用
            return (.swallowNoOp, state)
        case .flagsChanged:
            guard config.key.isModifier else {
                return (.passThrough, state)
            }
            if isModifierPressed(rawFlags: rawFlags, key: config.key) {
                return (.triggerDown, nextDownState)
            }
            return (.swallowNoOp, state)
        default:
            return (.passThrough, state)
        }
    }

    static func isModifierPressed(rawFlags: UInt64, key: RemoteTriggerKey) -> Bool {
        if key.modifierGroupSideMasks != 0 && (rawFlags & key.modifierGroupSideMasks) != 0 {
            return (rawFlags & key.deviceSideMask) != 0
        }
        let eventFlags = CGEventFlags(rawValue: rawFlags)
        return !key.modifierFlag.isEmpty && eventFlags.contains(key.modifierFlag)
    }
}

final class KeyInterceptor {
    static let shared = KeyInterceptor()

    // 内部标识与自定义 Tag，防止事件循环与混淆（TextInjector 的 Cmd+V 同步复用此 Tag）
    static let relayTag: Int64 = 0x463552656C6179 // "F5Relay"
    private let logger = Logger(subsystem: "com.lynn.F5Relay", category: "KeyInterceptor")

    var isEnabled: Bool = true

    static let rawF5PassThroughKey = "isRawF5PassThrough"
    private var _isRawF5PassThrough: Bool = true
    private var _remoteTriggerConfig: RemoteTriggerConfig = .disabled
    private let configLock = NSLock()

    // 供 handleEvent 在 O(1) 非阻塞路径检查当前是否处于活跃听写会话
    private var _isVoiceSessionActive: Bool = false
    private let sessionLock = NSLock()

    // 仅在 handleEvent (主 RunLoop 串行) 中追踪已吞掉/已放行的配对按键，确保 keyUp 干净收尾
    private var swallowedF13Down: Bool = false
    private var swallowedF5Down: Bool = false
    private var passedThroughF5Down: Bool = false
    private var swallowedEscapeDown: Bool = false
    private var remoteTriggerState = RemoteTriggerSessionState()

    // 在线 ASR 模式异步回调（始终通过主队列异步派发，严禁阻塞 CGEventTap）
    var onASRTriggerKeyDown: ((TimeInterval) -> Void)?
    var onASRTriggerKeyUp: ((TimeInterval) -> Void)?
    var onASRCancelKeyDown: (() -> Void)?
    var onRemoteTriggerKeyDown: ((TimeInterval) -> Void)?
    var onRemoteTriggerKeyUp: ((TimeInterval) -> Void)?

    var isVoiceSessionActive: Bool {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        return _isVoiceSessionActive
    }

    func setVoiceSessionActive(_ active: Bool) {
        sessionLock.lock()
        _isVoiceSessionActive = active
        sessionLock.unlock()
    }

    /// 原始 F5 (keyCode 96) 是否穿透放行：
    /// - true: 直接放行原始 F5，不触发免提 (默认)
    /// - false: 拦截原始 F5 并中继为 Fn+Space (适合无 Mac 麦克风键的外接/远程键盘)
    var isRawF5PassThrough: Bool {
        get {
            configLock.lock()
            defer { configLock.unlock() }
            return _isRawF5PassThrough
        }
        set {
            configLock.lock()
            let changed = (_isRawF5PassThrough != newValue)
            _isRawF5PassThrough = newValue
            configLock.unlock()

            if changed {
                ASRConfig.shared.isRawF5PassThrough = newValue
                log("[KeyInterceptor] 原始 F5 穿透开关变更: \(newValue ? "开启 (穿透放行)" : "关闭 (拦截并中继为 Fn+Space)")")
            }
        }
    }

    private var remoteTriggerConfigSnapshot: RemoteTriggerConfig {
        configLock.lock()
        defer { configLock.unlock() }
        return _remoteTriggerConfig
    }

    /// 从统一外部配置重新同步内存态（不阻塞 EventTap）
    func syncFromConfig() {
        let snap = ASRConfig.shared.snapshot()
        let val = snap.isRawF5PassThrough
        let remoteCfg = RemoteTriggerConfig(
            enabled: snap.remoteTriggerEnabled,
            key: snap.remoteTriggerKey,
            requireSyntheticMarker: snap.remoteTriggerRequireSyntheticMarker,
            eventUserData: snap.remoteTriggerEventUserData
        )
        configLock.lock()
        let f5Changed = (_isRawF5PassThrough != val)
        let remoteChanged = (_remoteTriggerConfig != remoteCfg)
        _isRawF5PassThrough = val
        _remoteTriggerConfig = remoteCfg
        configLock.unlock()
        if f5Changed {
            log("[KeyInterceptor] 配置已重新载入，原始 F5 穿透: \(val ? "开启 (穿透放行)" : "关闭 (拦截中继)")")
        }
        if remoteChanged {
            let effectiveRequireMarker = remoteCfg.requireSyntheticMarker || (remoteCfg.key == .f13)
            let markerDesc = effectiveRequireMarker
                ? String(format: "0x%llX", UInt64(bitPattern: remoteCfg.eventUserData))
                : "不限"
            log("[KeyInterceptor] 远程麦触发配置已同步: enabled=\(remoteCfg.enabled), key=\(remoteCfg.key.rawValue)(\(remoteCfg.key.keyCode)), marker=\(markerDesc)")
        }
    }

    /// 精确检查 Tap 状态：必须非空、句柄有效且系统处于启用状态
    var isRunning: Bool {
        guard let tap = eventTap else { return false }
        return CFMachPortIsValid(tap) && CGEvent.tapIsEnabled(tap: tap)
    }

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private let source = CGEventSource(stateID: .combinedSessionState)

    // 目标模拟按键：微信输入法免提模式 (Fn + Space)
    private let targetKeyCode: UInt16 = UInt16(kVK_Space) // 49
    private let modifierFlag: CGEventFlags = .maskSecondaryFn

    // 专属串行执行队列：保证物理按键、菜单测试、清理动作绝对串行化，不产生修饰标志竞态
    private let dispatchQueue = DispatchQueue(label: "com.lynn.F5Relay.dispatchQueue", qos: .userInteractive)
    private let logQueue = DispatchQueue(label: "com.lynn.F5Relay.logQueue", qos: .utility)

    private init() {
        let snap = ASRConfig.shared.snapshot()
        self._isRawF5PassThrough = snap.isRawF5PassThrough
        self._remoteTriggerConfig = RemoteTriggerConfig(
            enabled: snap.remoteTriggerEnabled,
            key: snap.remoteTriggerKey,
            requireSyntheticMarker: snap.remoteTriggerRequireSyntheticMarker,
            eventUserData: snap.remoteTriggerEventUserData
        )
    }

    /// 异步非阻塞写日志，避免在 Tap 核心回调内发生同步文件 I/O 导致超时被系统 Disable
    func log(_ message: String) {
        logger.notice("\(message, privacy: .public)")
        let ts = ISO8601DateFormatter().string(from: Date())
        let line = "[\(ts)] \(message)\n"
        logQueue.async {
            guard let data = line.data(using: .utf8) else { return }
            let logPath = "/tmp/f5relay.log"
            if let handle = FileHandle(forWritingAtPath: logPath) {
                handle.seekToEndOfFile()
                handle.write(data)
                handle.closeFile()
            } else {
                try? data.write(to: URL(fileURLWithPath: logPath))
            }
        }
    }

    @discardableResult
    func start() -> Bool {
        stop()

        guard AXIsProcessTrusted() else {
            log("[KeyInterceptor] 缺少辅助功能权限 (AXIsProcessTrusted == false)，无法启动 Tap")
            return false
        }

        let mask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        // 优先使用 .cghidEventTap，在事件进入 WindowServer 最前沿拦截
        var tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: { proxy, type, event, refcon -> Unmanaged<CGEvent>? in
                guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
                let obj = Unmanaged<KeyInterceptor>.fromOpaque(refcon).takeUnretainedValue()
                return obj.handleEvent(proxy: proxy, type: type, event: event)
            },
            userInfo: refcon
        )

        // 回退至 .cgSessionEventTap
        if tap == nil {
            tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: CGEventMask(mask),
                callback: { proxy, type, event, refcon -> Unmanaged<CGEvent>? in
                    guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
                    let obj = Unmanaged<KeyInterceptor>.fromOpaque(refcon).takeUnretainedValue()
                    return obj.handleEvent(proxy: proxy, type: type, event: event)
                },
                userInfo: refcon
            )
        }

        guard let validTap = tap else {
            log("[KeyInterceptor] CGEvent.tapCreate 失败！请检查辅助功能权限")
            return false
        }

        self.eventTap = validTap
        self.swallowedF13Down = false
        self.swallowedF5Down = false
        self.passedThroughF5Down = false
        self.swallowedEscapeDown = false
        self.remoteTriggerState = RemoteTriggerSessionState()
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, validTap, 0)
        self.runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: validTap, enable: true)
        let modeDesc = ASRConfig.shared.operatingMode.displayName
        let remoteCfg = remoteTriggerConfigSnapshot
        let remoteDesc = remoteCfg.enabled
            ? "开启 (\(remoteCfg.key.rawValue)/\(remoteCfg.key.keyCode), marker=\(remoteCfg.requireSyntheticMarker ? "strict" : "any"))"
            : "关闭"
        log("[KeyInterceptor] 拦截器已成功启动！模式: \(modeDesc)；物理麦克风键 (F13/105) 监听中；原始 F5 (96) 穿透状态: \(isRawF5PassThrough ? "开启 (放行)" : "关闭 (拦截)")；远程麦触发: \(remoteDesc)")
        return isRunning
    }

    func stop() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
        swallowedF13Down = false
        swallowedF5Down = false
        passedThroughF5Down = false
        swallowedEscapeDown = false
        remoteTriggerState = RemoteTriggerSessionState()
        // 等待排队中的按键事件执行完毕，防止退出或停止时残留按下状态的修饰键
        dispatchQueue.sync {}
        log("[KeyInterceptor] 键盘拦截器已停止")
    }

    /// 检查并在需要时重置/恢复 Tap
    @discardableResult
    func verifyTapHealth() -> Bool {
        guard let tap = eventTap else {
            if isEnabled && AXIsProcessTrusted() {
                return start()
            }
            return false
        }

        if !CFMachPortIsValid(tap) {
            log("[KeyInterceptor] 检测到 EventTap 已失效 (Invalid)，正在重新创建...")
            return start()
        } else if !CGEvent.tapIsEnabled(tap: tap) {
            log("[KeyInterceptor] 检测到 EventTap 被系统禁用 (Disabled)，正在重新启用...")
            CGEvent.tapEnable(tap: tap, enable: true)
            return CGEvent.tapIsEnabled(tap: tap)
        }
        return true
    }

    private func handleEvent(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // 自愈处理：若 tap 因超时被系统自动挂起，立即唤醒
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
                log("[KeyInterceptor] 捕获到 tapDisabled，已重新启用 Tap")
            }
            return Unmanaged.passUnretained(event)
        }

        // 过滤自身合成事件，避免二次拦截与环路
        if event.getIntegerValueField(.eventSourceUserData) == Self.relayTag {
            return Unmanaged.passUnretained(event)
        }

        guard isEnabled else {
            return Unmanaged.passUnretained(event)
        }

        if type == .keyDown || type == .keyUp || type == .flagsChanged {
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            let mode = ASRConfig.shared.operatingMode
            let remoteCfg = remoteTriggerConfigSnapshot

            // 远程麦触发键分类（O(1) 非阻塞）：处理 .keyDown / .keyUp / .flagsChanged
            if remoteCfg.enabled || remoteTriggerState.isDown {
                let userData = event.getIntegerValueField(.eventSourceUserData)
                let isRepeat = (type == .keyDown) && (event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
                let match = RemoteTriggerMatcher.classify(
                    eventType: type,
                    keyCode: keyCode,
                    rawFlags: event.flags.rawValue,
                    eventSourceUserData: userData,
                    isAutorepeat: isRepeat,
                    operatingMode: mode,
                    config: remoteCfg,
                    state: remoteTriggerState
                )
                remoteTriggerState = match.nextState

                switch match.action {
                case .passThrough:
                    break
                case .swallowNoOp:
                    return nil
                case .triggerDown:
                    let uptime = ProcessInfo.processInfo.systemUptime
                    DispatchQueue.main.async { [weak self] in
                        self?.onRemoteTriggerKeyDown?(uptime)
                    }
                    return nil
                case .triggerUp:
                    let uptime = ProcessInfo.processInfo.systemUptime
                    DispatchQueue.main.async { [weak self] in
                        self?.onRemoteTriggerKeyUp?(uptime)
                    }
                    return nil
                }
            }
        }

        if type == .keyDown || type == .keyUp {
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            let mode = ASRConfig.shared.operatingMode

            // Esc (kVK_Escape = 53): 仅在 ASR 语音会话活跃时拦截取消；空闲时绝不吞掉 Esc
            if keyCode == Int64(kVK_Escape) {
                if mode == .asr {
                    if type == .keyDown {
                        let flags = event.flags
                        let blockingModifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate]
                        if isVoiceSessionActive && flags.intersection(blockingModifiers).isEmpty {
                            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
                            swallowedEscapeDown = true
                            if !isRepeat {
                                DispatchQueue.main.async { [weak self] in
                                    self?.onASRCancelKeyDown?()
                                }
                            }
                            return nil
                        }
                        if swallowedEscapeDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
                            return nil
                        }
                    } else if type == .keyUp && swallowedEscapeDown {
                        swallowedEscapeDown = false
                        return nil
                    }
                }
                return Unmanaged.passUnretained(event)
            }

            // 处理标准功能键 F5 (kVK_F5 = 96)
            if keyCode == Int64(kVK_F5) {
                if isRawF5PassThrough {
                    passedThroughF5Down = false
                    // 若按键按下期间用户动态切换了穿透开关，仍为已吞掉的配对 keyUp 做收尾
                    if type == .keyUp && swallowedF5Down {
                        swallowedF5Down = false
                        if mode == .asr {
                            let uptime = ProcessInfo.processInfo.systemUptime
                            DispatchQueue.main.async { [weak self] in
                                self?.onASRTriggerKeyUp?(uptime)
                            }
                        }
                        return nil
                    }
                    // 穿透模式：不做任何拦截，原样直接放行
                    return Unmanaged.passUnretained(event)
                }

                // 若先前因携带修饰键放行了 F5 keyDown，则无论修饰键是否已先松开，其后的自动重复 keyDown 与配对 keyUp 均原样放行
                if passedThroughF5Down {
                    if type == .keyUp {
                        passedThroughF5Down = false
                        return Unmanaged.passUnretained(event)
                    }
                    if type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
                        return Unmanaged.passUnretained(event)
                    }
                }

                // 穿透已关闭：检查是否带有其它修饰键 (Cmd, Ctrl, Opt, Shift)
                let flags = event.flags
                let standardModifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
                if !flags.intersection(standardModifiers).isEmpty {
                    if type == .keyDown {
                        passedThroughF5Down = true
                        return Unmanaged.passUnretained(event)
                    }
                    // 若 keyUp 对应一个我们先前已吞掉的裸 F5 keyDown，则仍干净结束；否则放行组合键
                    if !(type == .keyUp && swallowedF5Down) {
                        passedThroughF5Down = false
                        return Unmanaged.passUnretained(event)
                    }
                }

                if type == .keyDown {
                    passedThroughF5Down = false
                }

                if mode == .wechatRelay {
                    if type == .keyDown {
                        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
                        if !isRepeat {
                            triggerAtomicFnSpace()
                        }
                    }
                    return nil
                } else {
                    if type == .keyDown {
                        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
                        if !isRepeat {
                            swallowedF5Down = true
                            let uptime = ProcessInfo.processInfo.systemUptime
                            DispatchQueue.main.async { [weak self] in
                                self?.onASRTriggerKeyDown?(uptime)
                            }
                        }
                    } else if type == .keyUp && swallowedF5Down {
                        swallowedF5Down = false
                        let uptime = ProcessInfo.processInfo.systemUptime
                        DispatchQueue.main.async { [weak self] in
                            self?.onASRTriggerKeyUp?(uptime)
                        }
                    }
                    return nil
                }
            }

            // 仅拦截从物理麦克风键转入的专用键码 (kVK_F13 = 105)
            if keyCode == Int64(kVK_F13) {
                if mode == .wechatRelay {
                    if type == .keyDown {
                        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
                        if !isRepeat {
                            // 收到首次按下，派发一次自包含的原子脉冲
                            triggerAtomicFnSpace()
                        }
                    }
                    return nil
                } else {
                    if type == .keyDown {
                        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
                        if !isRepeat {
                            swallowedF13Down = true
                            let uptime = ProcessInfo.processInfo.systemUptime
                            DispatchQueue.main.async { [weak self] in
                                self?.onASRTriggerKeyDown?(uptime)
                            }
                        }
                    } else if type == .keyUp && swallowedF13Down {
                        swallowedF13Down = false
                        let uptime = ProcessInfo.processInfo.systemUptime
                        DispatchQueue.main.async { [weak self] in
                            self?.onASRTriggerKeyUp?(uptime)
                        }
                    }
                    return nil
                }
            }
        }

        return Unmanaged.passUnretained(event)
    }

    /// 构造完整的 4 事件原子序列（Codex 建议），确保创建失败时不派发残缺序列
    private func makeFnSpaceSequence() -> (fnDown: CGEvent, spaceDown: CGEvent, spaceUp: CGEvent, fnUp: CGEvent)? {
        guard let source = source,
              let fnDown = CGEvent(source: source),
              let spaceDown = CGEvent(keyboardEventSource: source, virtualKey: targetKeyCode, keyDown: true),
              let spaceUp = CGEvent(keyboardEventSource: source, virtualKey: targetKeyCode, keyDown: false),
              let fnUp = CGEvent(source: source)
        else {
            return nil
        }

        // 1. flagsChanged (Fn down)
        fnDown.type = .flagsChanged
        fnDown.setIntegerValueField(.keyboardEventKeycode, value: Int64(kVK_Function))
        fnDown.flags = modifierFlag

        // 2. Space down
        spaceDown.flags = modifierFlag

        // 3. Space up
        spaceUp.flags = modifierFlag

        // 4. flagsChanged (Fn up)
        fnUp.type = .flagsChanged
        fnUp.setIntegerValueField(.keyboardEventKeycode, value: Int64(kVK_Function))
        fnUp.flags = []

        // 给每个合成事件打上专用 Tag，autorepeat 设为 0
        let events = [fnDown, spaceDown, spaceUp, fnUp]
        for e in events {
            e.setIntegerValueField(.eventSourceUserData, value: Self.relayTag)
            e.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
        }

        return (fnDown, spaceDown, spaceUp, fnUp)
    }

    /// 统一免提触发入口：无论物理按键还是菜单测试，均进入同一串行队列提交原子脉冲
    func triggerAtomicFnSpace() {
        dispatchQueue.async { [weak self] in
            guard let self = self else { return }
            guard let seq = self.makeFnSpaceSequence() else {
                self.log("[KeyInterceptor] 创建 Fn+Space 序列事件失败，已安全取消派发")
                return
            }

            self.log("[KeyInterceptor] 派发原子免提脉冲: flagsChanged(63) -> spaceDown(49) -> spaceUp(49) -> flagsChanged(63, [])")

            // 1. 发送 Fn 按下
            seq.fnDown.post(tap: .cghidEventTap)

            // 2. 发送 Space 按下 (保持 25ms 满足微信输入法主循环检测)
            seq.spaceDown.post(tap: .cghidEventTap)
            usleep(25_000)

            // 3. 发送 Space 松开
            seq.spaceUp.post(tap: .cghidEventTap)

            // 4. 发送 Fn 松开
            seq.fnUp.post(tap: .cghidEventTap)
        }
    }
}
