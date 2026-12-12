import Foundation
import Cocoa
import CoreGraphics
import Carbon.HIToolbox
import IOKit
import IOKit.hid

/// 小米蓝牙语音遥控器 (RC001 / RC003, VID 0x2717 / PID 0x32B8) 支持映射的 5 个常用按键
enum XiaomiRemoteButton: String, CaseIterable {
    case power
    case back
    case home
    case tv
    case menu

    var displayName: String {
        switch self {
        case .power: return "电源键 (Power)"
        case .back: return "返回键 (Back)"
        case .home: return "主页键 (Home)"
        case .tv: return "电视/信号键 (TV)"
        case .menu: return "菜单键 (Menu)"
        }
    }

    /// 完整 64 位 HID Usage (`(usagePage << 32) | usage`)，兼容 RC001 / RC003 键盘页与消费页差异
    var hidUsages: [UInt64] {
        switch self {
        case .power:
            return [0x700000066] // Keyboard Power (0x07 / 0x66)
        case .back:
            return [0x7000000F1, 0xC00000224] // Keyboard 0xF1 + Consumer AC Back (0x0C / 0x0224)
        case .home:
            return [0x70000004A, 0xC00000223] // Keyboard Home (0x07 / 0x4A) + Consumer AC Home (0x0C / 0x0223)
        case .tv:
            return [0x700000035] // Keyboard Grave/Tilde (0x07 / 0x35)
        case .menu:
            return [0x700000065] // Keyboard Application/Menu (0x07 / 0x65)
        }
    }
}

/// 供纯函数策略与运行时共用的遥控器 HID 配置快照
struct XiaomiRemoteHIDConfig: Equatable {
    var directBLEEnabled: Bool
    var keyMappingEnabled: Bool
    var powerAction: XiaomiRemoteButtonAction
    var backAction: XiaomiRemoteButtonAction
    var homeAction: XiaomiRemoteButtonAction
    var tvAction: XiaomiRemoteButtonAction
    var menuAction: XiaomiRemoteButtonAction

    init(
        directBLEEnabled: Bool,
        keyMappingEnabled: Bool,
        powerAction: XiaomiRemoteButtonAction = .escape,
        backAction: XiaomiRemoteButtonAction = .deleteBackward,
        homeAction: XiaomiRemoteButtonAction = .showDesktop,
        tvAction: XiaomiRemoteButtonAction = .appSwitcher,
        menuAction: XiaomiRemoteButtonAction = .rightClick
    ) {
        self.directBLEEnabled = directBLEEnabled
        self.keyMappingEnabled = keyMappingEnabled
        self.powerAction = powerAction
        self.backAction = backAction
        self.homeAction = homeAction
        self.tvAction = tvAction
        self.menuAction = menuAction
    }

    init(snapshot: ASRConfigSnapshot, effectiveDirectBLEEnabled: Bool? = nil) {
        self.directBLEEnabled = effectiveDirectBLEEnabled ?? snapshot.xiaomiDirectBLEEnabled
        self.keyMappingEnabled = snapshot.xiaomiRemoteKeyMappingEnabled
        self.powerAction = snapshot.xiaomiPowerAction
        self.backAction = snapshot.xiaomiBackAction
        self.homeAction = snapshot.xiaomiHomeAction
        self.tvAction = snapshot.xiaomiTVAction
        self.menuAction = snapshot.xiaomiMenuAction
    }

    func configuredAction(for button: XiaomiRemoteButton) -> XiaomiRemoteButtonAction {
        switch button {
        case .power: return powerAction
        case .back: return backAction
        case .home: return homeAction
        case .tv: return tvAction
        case .menu: return menuAction
        }
    }

    func effectiveAction(for button: XiaomiRemoteButton) -> XiaomiRemoteButtonAction {
        guard directBLEEnabled && keyMappingEnabled else {
            return .disabled
        }
        return configuredAction(for: button)
    }
}

/// 纯函数、可单元测试的小米遥控器 HID 隔离与 UserKeyMapping 策略
/// macOS「输入监控」权限状态（用于小米遥控器 5 键映射）
enum XiaomiInputMonitoringStatus: Equatable {
    case granted
    case notDetermined
    case denied
}

/// 针对当前「输入监控」权限状态应执行的用户引导动作
enum XiaomiInputMonitoringActionKind: Equatable {
    case none
    case requestSystemPrompt
    case openSystemSettings
}

enum XiaomiRemoteHIDPolicy {
    static let xiaomiVendorID: UInt32 = 0x2717
    static let xiaomiProductID: UInt32 = 0x32B8

    /// 小米遥控器语音键 (Keyboard F5: 0x07 / 0x3E) 与电源键 (Keyboard Power: 0x07 / 0x66)
    static let voiceUsage: UInt64 = 0x70000003E
    static let powerUsage: UInt64 = 0x700000066
    static let neutralizedDst: UInt64 = 0

    static func isTargetDevice(vendorID: UInt32, productID: UInt32) -> Bool {
        vendorID == xiaomiVendorID && productID == xiaomiProductID
    }

    static func isTargetDevice(_ snapshot: HIDDeviceSnapshot) -> Bool {
        isTargetDevice(vendorID: snapshot.vendorID, productID: snapshot.productID)
    }

    /// 将底层 `IOHIDAccessType` 映射为纯策略枚举
    static func inputMonitoringStatus(from access: IOHIDAccessType) -> XiaomiInputMonitoringStatus {
        switch access {
        case kIOHIDAccessTypeGranted:
            return .granted
        case kIOHIDAccessTypeUnknown:
            return .notDetermined
        default:
            return .denied
        }
    }

    /// 根据当前权限状态决定点击授权按钮时的动作
    static func permissionActionKind(for status: XiaomiInputMonitoringStatus) -> XiaomiInputMonitoringActionKind {
        switch status {
        case .granted:
            return .none
        case .notDetermined:
            return .requestSystemPrompt
        case .denied:
            return .openSystemSettings
        }
    }

    /// 仅当系统明确授予「输入监控」权限 (`kIOHIDAccessTypeGranted`) 时才允许开启 5 键 IOHIDManager 监听与屏蔽，
    /// 避免在 `.unknown` / `.denied` 且无外设接入时被 `IOHIDManagerOpen == kIOReturnSuccess` 误导
    static func canEnableInputMonitoring(access: IOHIDAccessType) -> Bool {
        inputMonitoringStatus(from: access) == .granted
    }

    /// `IOHIDDeviceCallback` 收到非 `kIOReturnSuccess` 结果时必须降级关闭 5 键屏蔽并还原原生按键
    static func shouldFallbackOnDeviceMatch(result: IOReturn) -> Bool {
        result != kIOReturnSuccess
    }

    static func fullUsage(usagePage: UInt32, usage: UInt32) -> UInt64 {
        (UInt64(usagePage) << 32) | UInt64(usage)
    }

    static func button(forUsagePage usagePage: UInt32, usage: UInt32) -> XiaomiRemoteButton? {
        let combined = fullUsage(usagePage: usagePage, usage: usage)
        switch combined {
        case 0x700000066:
            return .power
        case 0x7000000F1, 0xC00000224:
            return .back
        case 0x70000004A, 0xC00000223:
            return .home
        case 0x700000035:
            return .tv
        case 0x700000065:
            return .menu
        default:
            return nil
        }
    }

    /// 计算在当前配置下需要在小米遥控器 `UserKeyMapping` 中屏蔽（`-> 0`）的源 HID Usage 列表：
    /// - `directBLEEnabled == false`: 返回空列表（不屏蔽任何按键）
    /// - `directBLEEnabled == true`: 始终屏蔽语音键 (`0x70000003E`) 与电源键 (`0x700000066`)，防止触发原生 F5 或让 Mac 休眠
    /// - 仅当 `keyMappingEnabled == true` 且 `inputMonitoringAvailable == true` 时，才追加 Back/Home/TV/Menu 等合成动作按键的屏蔽，
    ///   避免在未授予「输入监控」权限时屏蔽原生按键导致按键彻底失灵
    static func desiredNeutralizedUsages(
        for config: XiaomiRemoteHIDConfig,
        inputMonitoringAvailable: Bool = true
    ) -> [UInt64] {
        guard config.directBLEEnabled else {
            return []
        }

        var ordered: [UInt64] = []
        var seen = Set<UInt64>()

        func appendUnique(_ usage: UInt64) {
            if seen.insert(usage).inserted {
                ordered.append(usage)
            }
        }

        // 蓝牙直连开启时始终屏蔽语音 F5 与 Power，避免系统误触发听写或休眠
        appendUnique(voiceUsage)
        appendUnique(powerUsage)

        if config.keyMappingEnabled && inputMonitoringAvailable {
            for button in XiaomiRemoteButton.allCases {
                guard config.configuredAction(for: button) != .disabled else { continue }
                for usage in button.hidUsages {
                    appendUnique(usage)
                }
            }
        }

        return ordered
    }

    /// 合并单台小米遥控器的 `UserKeyMapping`：
    /// 1. 保留所有与本次屏蔽无关的既有用户映射
    /// 2. 首次接管某个源 Usage 时记录其原始目标（nil 表示原先无映射），以便禁用/退出时精准还原
    /// 3. 若某源 Usage 从所需集合移除（例如用户在设置中将该键改为 `.disabled`），立即恢复其原始映射
    static func mergeMappings(
        existing: [KeyMapping],
        desiredNeutralized: [UInt64],
        savedOriginalBySource: [UInt64: UInt64?]
    ) -> (merged: [KeyMapping], updatedSavedOriginals: [UInt64: UInt64?]) {
        let desiredSet = Set(desiredNeutralized)
        var updatedOriginals = savedOriginalBySource
        var result = existing

        // 1) 释放不再需要屏蔽的已接管源 Usage
        let sourcesToRelease = updatedOriginals.keys.filter { !desiredSet.contains($0) }.sorted()
        for src in sourcesToRelease {
            let originalDst = updatedOriginals[src] ?? nil
            if let currentRule = result.first(where: { $0.src == src }), currentRule.dst == neutralizedDst {
                result.removeAll { $0.src == src && $0.dst == neutralizedDst }
                if let orig = originalDst {
                    result.append(KeyMapping(src: src, dst: orig))
                }
            }
            updatedOriginals.removeValue(forKey: src)
        }

        // 2) 应用本次需要屏蔽的源 Usage
        for src in desiredNeutralized {
            if updatedOriginals[src] == nil {
                let existingDst = result.first(where: { $0.src == src })?.dst
                updatedOriginals[src] = existingDst
            }
            let matching = result.filter { $0.src == src }
            if matching.count == 1 && matching[0].dst == neutralizedDst {
                continue
            }
            result.removeAll { $0.src == src }
            result.append(KeyMapping(src: src, dst: neutralizedDst))
        }

        return (result, updatedOriginals)
    }

    /// 退出或停用时按记录的原始映射精准还原单台小米遥控器
    static func restoreMappings(
        current: [KeyMapping],
        savedOriginalBySource: [UInt64: UInt64?]
    ) -> [KeyMapping] {
        var result = current
        for src in savedOriginalBySource.keys.sorted() {
            let originalDst = savedOriginalBySource[src] ?? nil
            if let rule = result.first(where: { $0.src == src }) {
                if rule.dst == neutralizedDst {
                    result.removeAll { $0.src == src && $0.dst == neutralizedDst }
                    if let orig = originalDst {
                        result.append(KeyMapping(src: src, dst: orig))
                    }
                }
            }
        }
        return result
    }
}

/// 面向小米遥控器 (`VID 0x2717 / PID 0x32B8`) 的隔离型 HID 映射器与 5 键动作派发器
final class XiaomiRemoteHIDMapper {
    static let shared = XiaomiRemoteHIDMapper()

    /// 听写进行中按下映射为 `.escape` 的按键时触发取消回调（在主线程执行）
    var onCancelDictation: (() -> Void)?

    private static let pressDebounceSeconds: TimeInterval = 0.12

    private var backend: HIDServiceBackend
    /// 与 HIDMappingManager 共用同一串行队列，严格串行化所有 UserKeyMapping 读写以杜绝并发覆盖
    private let hidQueue: DispatchQueue = HIDMappingManager.sharedHIDQueue
    private let actionQueue = DispatchQueue(label: "com.lynn.F5Relay.xiaomiHIDActionQueue", qos: .userInteractive)
    private let configLock = NSLock()
    private let debounceLock = NSLock()

    private var _config = XiaomiRemoteHIDConfig(directBLEEnabled: false, keyMappingEnabled: true)
    private var _isInputMonitoringAvailable: Bool = false
    private var savedOriginalsByRegistryID: [UInt64: [UInt64: UInt64?]] = [:]
    private var lastTriggerUptimeByButton: [XiaomiRemoteButton: TimeInterval] = [:]

    // 仅在主线程访问的 IOHIDManager 状态
    private var hidManager: IOHIDManager?
    private var isManagerRunning: Bool = false
    private var didLogInputMonitoringDenied: Bool = false
    private let eventSource = CGEventSource(stateID: .combinedSessionState)

    init(backend: HIDServiceBackend = IOKitHIDServiceBackend()) {
        self.backend = backend
    }

    var currentConfig: XiaomiRemoteHIDConfig {
        configLock.lock()
        defer { configLock.unlock() }
        return _config
    }

    /// 实时读取系统「输入监控」权限状态
    var currentInputMonitoringStatus: XiaomiInputMonitoringStatus {
        XiaomiRemoteHIDPolicy.inputMonitoringStatus(from: IOHIDCheckAccess(kIOHIDRequestTypeListenEvent))
    }

    /// 根据当前「输入监控」权限状态执行对应授权动作：
    /// - `.granted`: 若插件已启用则立即尝试恢复 IOHIDManager 并返回 `.granted`
    /// - `.notDetermined`: 触发原生 `IOHIDRequestAccess` 授权弹窗并在系统设置中注册 F5Relay；不抢占弹窗焦点
    /// - `.denied`: 直接跳转「系统设置 → 隐私与安全性 → 输入监控」
    @discardableResult
    func requestOrOpenInputMonitoringPermission() -> XiaomiInputMonitoringStatus {
        let status = currentInputMonitoringStatus
        switch XiaomiRemoteHIDPolicy.permissionActionKind(for: status) {
        case .none:
            _ = retryInputMonitoringIfPermitted()
            return .granted
        case .requestSystemPrompt:
            KeyInterceptor.shared.log("[XiaomiRemoteHIDMapper] 正在请求「输入监控」系统授权弹窗")
            let requestGranted = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
            let refreshed = currentInputMonitoringStatus
            if requestGranted || refreshed == .granted {
                _ = retryInputMonitoringIfPermitted()
                return .granted
            }
            return refreshed
        case .openSystemSettings:
            KeyInterceptor.shared.log("[XiaomiRemoteHIDMapper] 「输入监控」权限未授权，正在打开系统设置 → 隐私与安全性 → 输入监控")
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
                NSWorkspace.shared.open(url)
            }
            return .denied
        }
    }

    /// 当前是否已成功打开 IOHIDManager 并具备「输入监控」权限以派发 5 键合成动作
    var isInputMonitoringAvailable: Bool {
        configLock.lock()
        defer { configLock.unlock() }
        return _isInputMonitoringAvailable
    }

    private func setInputMonitoringAvailable(_ available: Bool) {
        configLock.lock()
        _isInputMonitoringAvailable = available
        configLock.unlock()
    }

    /// 同步最新配置并按需启停 IOHIDManager 与小米遥控器 UserKeyMapping
    func applyConfig(_ config: XiaomiRemoteHIDConfig) {
        configLock.lock()
        _config = config
        configLock.unlock()

        let performUpdate = { [weak self] in
            guard let self = self else { return }
            if config.directBLEEnabled {
                // 先按严格 IOHIDCheckAccess 状态更新 IOHIDManager 与输入监控权限状态，再计算 UserKeyMapping
                self.startHIDManagerIfNeeded()
                self.reconcileDeviceMappingsAsync()
            } else {
                self.stopHIDManager()
                self.restoreAllMappingsAsync()
            }
        }

        if Thread.isMainThread {
            performUpdate()
        } else {
            DispatchQueue.main.async(execute: performUpdate)
        }
    }

    /// 在后台轮询时以零日志开销检查「输入监控」权限是否新近获批；一旦获批立即打开 IOHIDManager 并重新应用 5 键屏蔽
    @discardableResult
    func retryInputMonitoringIfPermitted() -> Bool {
        let cfg = currentConfig
        guard cfg.directBLEEnabled, !isInputMonitoringAvailable else { return false }
        guard XiaomiRemoteHIDPolicy.canEnableInputMonitoring(access: IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)) else {
            return false
        }

        let recover = { [weak self] in
            guard let self = self else { return }
            guard self.currentConfig.directBLEEnabled, !self.isManagerRunning else { return }
            KeyInterceptor.shared.log("[XiaomiRemoteHIDMapper] 检测到「输入监控」权限已获批，自动启用小米遥控器 5 键映射")
            self.startHIDManagerIfNeeded()
            self.reconcileDeviceMappingsAsync()
        }

        if Thread.isMainThread {
            recover()
        } else {
            DispatchQueue.main.async(execute: recover)
        }
        return isInputMonitoringAvailable
    }

    func syncFromConfig() {
        let snap = ASRConfig.shared.snapshot()
        let effectiveEnabled = KeyInterceptor.shared.isEnabled && snap.xiaomiDirectBLEEnabled
        applyConfig(XiaomiRemoteHIDConfig(snapshot: snap, effectiveDirectBLEEnabled: effectiveEnabled))
    }

    /// 重新应用设备 UserKeyMapping（例如系统唤醒或检测到遥控器重连后调用）
    func reconcileDeviceMappingsAsync() {
        hidQueue.async { [weak self] in
            guard let self = self else { return }
            _ = self.reconcileDeviceMappingsSyncInternal()
        }
    }

    /// 异步停止监听并还原全部小米遥控器映射
    func stop() {
        configLock.lock()
        _config.directBLEEnabled = false
        configLock.unlock()

        if Thread.isMainThread {
            stopHIDManager()
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.stopHIDManager()
            }
        }
        restoreAllMappingsAsync()
    }

    /// 应用退出时的同步停止与精准还原
    @discardableResult
    func terminateAndRestoreSync() -> Bool {
        configLock.lock()
        _config.directBLEEnabled = false
        configLock.unlock()

        if Thread.isMainThread {
            stopHIDManager()
        } else {
            DispatchQueue.main.sync { [weak self] in
                self?.stopHIDManager()
            }
        }

        var restored = true
        hidQueue.sync {
            restored = self.restoreAllMappingsSyncInternal()
        }
        return restored
    }

    // MARK: - 单元测试辅助方法

    @discardableResult
    func applyConfigSyncForTesting(
        _ config: XiaomiRemoteHIDConfig,
        inputMonitoringAvailable: Bool = true
    ) -> Bool {
        configLock.lock()
        _config = config
        _isInputMonitoringAvailable = config.directBLEEnabled ? inputMonitoringAvailable : false
        configLock.unlock()
        if config.directBLEEnabled {
            return reconcileDeviceMappingsSyncInternal()
        } else {
            return restoreAllMappingsSyncInternal()
        }
    }

    @discardableResult
    func restoreAllMappingsSyncForTesting() -> Bool {
        restoreAllMappingsSyncInternal()
    }

    func trackedRegistryIDsForTesting() -> Set<UInt64> {
        Set(savedOriginalsByRegistryID.keys)
    }

    // MARK: - 按设备 RegistryID 隔离写入与还原 (仅限 0x2717 / 0x32B8)

    private func hexID(_ id: UInt64) -> String {
        "0x\(String(id, radix: 16))"
    }

    @discardableResult
    private func reconcileDeviceMappingsSyncInternal() -> Bool {
        configLock.lock()
        let config = _config
        let inputMonitoringOK = _isInputMonitoringAvailable
        configLock.unlock()

        guard config.directBLEEnabled else {
            return restoreAllMappingsSyncInternal()
        }

        let desired = XiaomiRemoteHIDPolicy.desiredNeutralizedUsages(
            for: config,
            inputMonitoringAvailable: inputMonitoringOK
        )
        guard case .success(let devices) = backend.enumerateTargetDevices() else {
            return false
        }

        let xiaomiDevices = devices.filter { XiaomiRemoteHIDPolicy.isTargetDevice($0) }
        let attachedXiaomiIDs = Set(xiaomiDevices.map(\.registryID))
        var allSucceeded = true

        for device in xiaomiDevices {
            let regID = device.registryID
            guard case .success(let currentMappings) = device.mappingsResult else {
                allSucceeded = false
                continue
            }

            let saved = savedOriginalsByRegistryID[regID] ?? [:]
            let (merged, updatedSaved) = XiaomiRemoteHIDPolicy.mergeMappings(
                existing: currentMappings,
                desiredNeutralized: desired,
                savedOriginalBySource: saved
            )

            if merged == currentMappings {
                if updatedSaved.isEmpty {
                    savedOriginalsByRegistryID.removeValue(forKey: regID)
                } else {
                    savedOriginalsByRegistryID[regID] = updatedSaved
                }
                continue
            }

            switch backend.setMappings(forRegistryID: regID, mappings: merged) {
            case .success:
                if updatedSaved.isEmpty {
                    savedOriginalsByRegistryID.removeValue(forKey: regID)
                } else {
                    savedOriginalsByRegistryID[regID] = updatedSaved
                }
                KeyInterceptor.shared.log(
                    "[XiaomiRemoteHIDMapper] 已更新小米遥控器 \(device.productName) (\(hexID(regID))) UserKeyMapping（屏蔽 \(desired.count) 项，总规则 \(merged.count) 条）"
                )
            case .failure(let error):
                allSucceeded = false
                KeyInterceptor.shared.log(
                    "[XiaomiRemoteHIDMapper] 写入小米遥控器 \(device.productName) (\(hexID(regID))) UserKeyMapping 失败: \(error.localizedDescription)"
                )
            }
        }

        // 清理已断开的旧 RegistryID 记录
        for staleID in savedOriginalsByRegistryID.keys where !attachedXiaomiIDs.contains(staleID) {
            savedOriginalsByRegistryID.removeValue(forKey: staleID)
        }

        return allSucceeded
    }

    private func restoreAllMappingsAsync() {
        hidQueue.async { [weak self] in
            _ = self?.restoreAllMappingsSyncInternal()
        }
    }

    @discardableResult
    private func restoreAllMappingsSyncInternal() -> Bool {
        guard !savedOriginalsByRegistryID.isEmpty else {
            return true
        }

        guard case .success(let devices) = backend.enumerateTargetDevices() else {
            return false
        }

        // 严格二次校验仅操作小米遥控器 (0x2717 / 0x32B8)
        let xiaomiByID = Dictionary(
            uniqueKeysWithValues: devices
                .filter { XiaomiRemoteHIDPolicy.isTargetDevice($0) }
                .map { ($0.registryID, $0) }
        )

        var allSucceeded = true
        for (regID, savedOriginals) in savedOriginalsByRegistryID {
            guard let device = xiaomiByID[regID] else {
                savedOriginalsByRegistryID.removeValue(forKey: regID)
                continue
            }

            guard case .success(let currentMappings) = device.mappingsResult else {
                allSucceeded = false
                continue
            }

            let restored = XiaomiRemoteHIDPolicy.restoreMappings(
                current: currentMappings,
                savedOriginalBySource: savedOriginals
            )

            if restored == currentMappings {
                savedOriginalsByRegistryID.removeValue(forKey: regID)
                continue
            }

            switch backend.setMappings(forRegistryID: regID, mappings: restored) {
            case .success:
                savedOriginalsByRegistryID.removeValue(forKey: regID)
                KeyInterceptor.shared.log(
                    "[XiaomiRemoteHIDMapper] 已还原小米遥控器 \(device.productName) (\(hexID(regID))) UserKeyMapping（保留规则 \(restored.count) 条）"
                )
            case .failure(let error):
                allSucceeded = false
                KeyInterceptor.shared.log(
                    "[XiaomiRemoteHIDMapper] 还原小米遥控器 \(device.productName) (\(hexID(regID))) UserKeyMapping 失败: \(error.localizedDescription)"
                )
            }
        }

        return allSucceeded
    }

    // MARK: - IOHIDManager 监听 (严格限定 VID 0x2717 / PID 0x32B8)

    private func startHIDManagerIfNeeded() {
        assert(Thread.isMainThread)
        guard !isManagerRunning else { return }

        let access = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)
        guard XiaomiRemoteHIDPolicy.canEnableInputMonitoring(access: access) else {
            setInputMonitoringAvailable(false)
            if !didLogInputMonitoringDenied {
                didLogInputMonitoringDenied = true
                KeyInterceptor.shared.log(
                    "[XiaomiRemoteHIDMapper] 未获得「输入监控」权限 (IOHIDCheckAccess=\(access.rawValue))：已保留 Back/Home/TV/Menu 原生功能，语音键与电源键防误触屏蔽仍生效；授权后将自动启用 5 键映射"
                )
            }
            return
        }

        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matchingDict: [String: Any] = [
            kIOHIDVendorIDKey as String: Int(XiaomiRemoteHIDPolicy.xiaomiVendorID),
            kIOHIDProductIDKey as String: Int(XiaomiRemoteHIDPolicy.xiaomiProductID)
        ]
        IOHIDManagerSetDeviceMatching(manager, matchingDict as CFDictionary)

        let context = Unmanaged.passUnretained(self).toOpaque()

        let matchingCallback: IOHIDDeviceCallback = { ctx, result, _, _ in
            guard let ctx = ctx else { return }
            let mapper = Unmanaged<XiaomiRemoteHIDMapper>.fromOpaque(ctx).takeUnretainedValue()
            if XiaomiRemoteHIDPolicy.shouldFallbackOnDeviceMatch(result: result) {
                KeyInterceptor.shared.log(
                    "[XiaomiRemoteHIDMapper] 小米遥控器 HID 匹配回调返回异常状态 (\(result))，降级停用 5 键监听并还原 Back/Home/TV/Menu 原生映射"
                )
                mapper.stopHIDManager(preserveDeniedLogFlag: true)
                mapper.reconcileDeviceMappingsAsync()
                return
            }
            KeyInterceptor.shared.log("[XiaomiRemoteHIDMapper] 检测到小米遥控器 HID 设备上线，自动应用按键屏蔽映射")
            mapper.reconcileDeviceMappingsAsync()
        }

        let removalCallback: IOHIDDeviceCallback = { ctx, _, _, _ in
            guard let ctx = ctx else { return }
            let mapper = Unmanaged<XiaomiRemoteHIDMapper>.fromOpaque(ctx).takeUnretainedValue()
            KeyInterceptor.shared.log("[XiaomiRemoteHIDMapper] 检测到小米遥控器 HID 设备休眠/断开")
            mapper.reconcileDeviceMappingsAsync()
        }

        let inputValueCallback: IOHIDValueCallback = { ctx, _, _, value in
            guard let ctx = ctx else { return }
            let mapper = Unmanaged<XiaomiRemoteHIDMapper>.fromOpaque(ctx).takeUnretainedValue()
            mapper.handleHIDInputValue(value)
        }

        IOHIDManagerRegisterDeviceMatchingCallback(manager, matchingCallback, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, removalCallback, context)
        IOHIDManagerRegisterInputValueCallback(manager, inputValueCallback, context)

        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        let status = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        if status != kIOReturnSuccess {
            IOHIDManagerRegisterDeviceMatchingCallback(manager, nil, nil)
            IOHIDManagerRegisterDeviceRemovalCallback(manager, nil, nil)
            IOHIDManagerRegisterInputValueCallback(manager, nil, nil)
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
            hidManager = nil
            isManagerRunning = false
            setInputMonitoringAvailable(false)
            if !didLogInputMonitoringDenied {
                didLogInputMonitoringDenied = true
                KeyInterceptor.shared.log(
                    "[XiaomiRemoteHIDMapper] 未获得「输入监控」权限 (IOHIDManagerOpen=\(status))：已保留 Back/Home/TV/Menu 原生功能，语音键与电源键防误触屏蔽仍生效；授权后将自动启用 5 键映射"
                )
            }
            return
        }

        hidManager = manager
        isManagerRunning = true
        didLogInputMonitoringDenied = false
        setInputMonitoringAvailable(true)
        KeyInterceptor.shared.log("[XiaomiRemoteHIDMapper] 已启动小米遥控器 HID 监听 (VID=0x2717, PID=0x32B8)")
    }

    private func stopHIDManager(preserveDeniedLogFlag: Bool = false) {
        assert(Thread.isMainThread)
        setInputMonitoringAvailable(false)
        if !preserveDeniedLogFlag {
            didLogInputMonitoringDenied = false
        }
        guard let manager = hidManager else {
            isManagerRunning = false
            return
        }
        IOHIDManagerRegisterDeviceMatchingCallback(manager, nil, nil)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, nil, nil)
        IOHIDManagerRegisterInputValueCallback(manager, nil, nil)
        IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        hidManager = nil
        isManagerRunning = false

        debounceLock.lock()
        lastTriggerUptimeByButton.removeAll()
        debounceLock.unlock()

        KeyInterceptor.shared.log("[XiaomiRemoteHIDMapper] 已停止小米遥控器 HID 监听")
    }

    private func handleHIDInputValue(_ value: IOHIDValue) {
        let intValue = IOHIDValueGetIntegerValue(value)
        // 仅在按下沿触发 (value == 1)
        guard intValue == 1 else { return }

        let element = IOHIDValueGetElement(value)
        let usagePage = IOHIDElementGetUsagePage(element)
        let usage = IOHIDElementGetUsage(element)

        guard let button = XiaomiRemoteHIDPolicy.button(forUsagePage: usagePage, usage: usage) else {
            return
        }

        let action = currentConfig.effectiveAction(for: button)
        guard action != .disabled else { return }

        let now = ProcessInfo.processInfo.systemUptime
        debounceLock.lock()
        if let lastTime = lastTriggerUptimeByButton[button], (now - lastTime) < Self.pressDebounceSeconds {
            debounceLock.unlock()
            return
        }
        lastTriggerUptimeByButton[button] = now
        debounceLock.unlock()

        executeAction(action, triggeredBy: button)
    }

    // MARK: - 5 键合成动作执行（所有事件均标记 KeyInterceptor.relayTag）

    private func executeAction(_ action: XiaomiRemoteButtonAction, triggeredBy button: XiaomiRemoteButton) {
        switch action {
        case .disabled:
            return

        case .escape:
            if KeyInterceptor.shared.isVoiceSessionActive {
                KeyInterceptor.shared.log("[XiaomiRemoteHIDMapper] 按下 \(button.rawValue) -> 取消当前语音听写")
                DispatchQueue.main.async { [weak self] in
                    self?.onCancelDictation?()
                }
            } else {
                postKeyTap(keyCode: CGKeyCode(kVK_Escape))
            }

        case .deleteBackward:
            postKeyTap(keyCode: CGKeyCode(kVK_Delete))

        case .enter:
            postKeyTap(keyCode: CGKeyCode(kVK_Return))

        case .showDesktop:
            postKeyTap(keyCode: CGKeyCode(kVK_F11))

        case .appSwitcher:
            postCmdTab()

        case .rightClick:
            postRightClick()
        }
    }

    private func postKeyTap(keyCode: CGKeyCode, flags: CGEventFlags = []) {
        actionQueue.async { [weak self] in
            guard let self = self else { return }
            guard let down = CGEvent(keyboardEventSource: self.eventSource, virtualKey: keyCode, keyDown: true),
                  let up = CGEvent(keyboardEventSource: self.eventSource, virtualKey: keyCode, keyDown: false) else {
                return
            }
            down.flags = flags
            up.flags = flags
            down.setIntegerValueField(.eventSourceUserData, value: KeyInterceptor.relayTag)
            up.setIntegerValueField(.eventSourceUserData, value: KeyInterceptor.relayTag)
            down.post(tap: .cghidEventTap)
            usleep(12_000)
            up.post(tap: .cghidEventTap)
        }
    }

    private func postCmdTab() {
        actionQueue.async { [weak self] in
            guard let self = self else { return }
            let cmdKey = CGKeyCode(kVK_Command)
            let tabKey = CGKeyCode(kVK_Tab)

            guard let cmdDown = CGEvent(keyboardEventSource: self.eventSource, virtualKey: cmdKey, keyDown: true),
                  let tabDown = CGEvent(keyboardEventSource: self.eventSource, virtualKey: tabKey, keyDown: true),
                  let tabUp = CGEvent(keyboardEventSource: self.eventSource, virtualKey: tabKey, keyDown: false),
                  let cmdUp = CGEvent(keyboardEventSource: self.eventSource, virtualKey: cmdKey, keyDown: false) else {
                return
            }

            cmdDown.type = .flagsChanged
            cmdDown.flags = .maskCommand
            cmdDown.setIntegerValueField(.eventSourceUserData, value: KeyInterceptor.relayTag)

            tabDown.flags = .maskCommand
            tabDown.setIntegerValueField(.eventSourceUserData, value: KeyInterceptor.relayTag)

            tabUp.flags = .maskCommand
            tabUp.setIntegerValueField(.eventSourceUserData, value: KeyInterceptor.relayTag)

            cmdUp.type = .flagsChanged
            cmdUp.flags = []
            cmdUp.setIntegerValueField(.eventSourceUserData, value: KeyInterceptor.relayTag)

            cmdDown.post(tap: .cghidEventTap)
            usleep(15_000)
            tabDown.post(tap: .cghidEventTap)
            usleep(15_000)
            tabUp.post(tap: .cghidEventTap)
            usleep(15_000)
            cmdUp.post(tap: .cghidEventTap)
        }
    }

    private func postRightClick() {
        actionQueue.async { [weak self] in
            guard let self = self else { return }
            guard let currentPos = CGEvent(source: nil)?.location else { return }
            guard let down = CGEvent(
                mouseEventSource: self.eventSource,
                mouseType: .rightMouseDown,
                mouseCursorPosition: currentPos,
                mouseButton: .right
            ),
            let up = CGEvent(
                mouseEventSource: self.eventSource,
                mouseType: .rightMouseUp,
                mouseCursorPosition: currentPos,
                mouseButton: .right
            ) else {
                return
            }
            down.setIntegerValueField(.eventSourceUserData, value: KeyInterceptor.relayTag)
            up.setIntegerValueField(.eventSourceUserData, value: KeyInterceptor.relayTag)
            down.post(tap: .cghidEventTap)
            usleep(12_000)
            up.post(tap: .cghidEventTap)
        }
    }
}
