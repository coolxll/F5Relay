import Cocoa
import Foundation

/// 小米遥控器原生直连插件 (ATVV BLE 音频 + 隔离型 5 键 HID 映射)
/// 遵循 Vorssaint 风格“按需启用”插件契约：未启用时零蓝牙连接、零 HID 改写、零菜单冗余
final class XiaomiRemotePlugin: NSObject, F5RelayInputPlugin {
    static let pluginID = "xiaomi-remote"
    static let shared = XiaomiRemotePlugin()

    let descriptor = F5RelayPluginDescriptor(
        id: XiaomiRemotePlugin.pluginID,
        displayName: "小米遥控器原生直连 (ATVV 蓝牙)",
        summary: "通过 CoreBluetooth ATVV 直连小米遥控器接收语音并支持 5 键映射，免 SayAll 与虚拟声卡。",
        requiredPermissions: ["蓝牙", "输入监控"]
    )

    private let stateLock = NSLock()
    private weak var host: F5RelayPluginHost?

    private var _isConfiguredEnabled: Bool = false
    private var _isMasterEnabled: Bool = true
    private var _isEffectiveEnabled: Bool = false
    private var _isKeyMappingEnabled: Bool = true

    private var lastSyncedHIDConfig: XiaomiRemoteHIDConfig? = nil
    private var lastSyncedBLEEnabled: Bool? = nil
    private var lastSyncedPeripheralUUID: String = ""
    private var isBoundToManagers: Bool = false

    private override init() {
        super.init()
    }

    var isActive: Bool {
        stateLock.withLock { _isEffectiveEnabled }
    }

    var statusDisplayText: String {
        let (configured, master, keyMapping) = stateLock.withLock {
            (_isConfiguredEnabled, _isMasterEnabled, _isKeyMappingEnabled)
        }
        guard configured else {
            return "未启用"
        }
        guard master else {
            return "已暂停 (总开关已关闭)"
        }
        let bleText = XiaomiBLEAudioManager.shared.state.displayText
        let needsInputMon = keyMapping && !XiaomiRemoteHIDMapper.shared.isInputMonitoringAvailable
        return needsInputMon ? "\(bleText) · 5键需输入监控权限" : bleText
    }

    func attach(host: F5RelayPluginHost) {
        stateLock.withLock {
            self.host = host
        }
        bindManagerCallbacksIfNeeded()
    }

    private func bindManagerCallbacksIfNeeded() {
        let shouldBind = stateLock.withLock { () -> Bool in
            guard !isBoundToManagers else { return false }
            isBoundToManagers = true
            return true
        }
        guard shouldBind else { return }

        XiaomiRemoteHIDMapper.shared.onCancelDictation = { [weak self] in
            self?.currentHost?.cancelActiveDictation()
        }

        XiaomiBLEAudioManager.shared.onConnectionStateChanged = { [weak self] state in
            guard let self = self else { return }
            if case .connected = state, self.isActive {
                XiaomiRemoteHIDMapper.shared.reconcileDeviceMappingsAsync()
            }
            self.currentHost?.pluginStateDidChange(pluginID: Self.pluginID)
        }

        XiaomiBLEAudioManager.shared.onPeripheralUUIDDiscovered = { [weak self] uuid in
            guard let self = self else { return }
            let trimmed = uuid.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let changed = self.stateLock.withLock { () -> Bool in
                guard self.lastSyncedPeripheralUUID != trimmed else { return false }
                self.lastSyncedPeripheralUUID = trimmed
                return true
            }
            if changed {
                self.currentHost?.persistPluginPeripheralUUID(trimmed, pluginID: Self.pluginID)
            }
        }

        XiaomiBLEAudioManager.shared.onStreamStart = { [weak self] deviceName, sampleRate in
            guard let self = self else { return }
            guard let host = self.currentHost, host.isMasterEnabled, self.isActive else {
                XiaomiBLEAudioManager.shared.stopActiveStream(reason: "plugin_inactive")
                return
            }
            let trimmedName = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
            let badgeName = trimmedName.isEmpty ? "小米遥控器 · 蓝牙直连" : "\(trimmedName) · 蓝牙直连"
            host.beginExternalAudioStream(pluginID: Self.pluginID, deviceName: badgeName, sampleRate: sampleRate)
        }

        XiaomiBLEAudioManager.shared.onPCMChunk = { [weak self] pcm16kMono, level in
            self?.currentHost?.appendExternalPCMChunk(pluginID: Self.pluginID, pcm16kMono: pcm16kMono, level: level)
        }

        XiaomiBLEAudioManager.shared.onStreamStop = { [weak self] reason in
            self?.currentHost?.endExternalAudioStream(pluginID: Self.pluginID, reason: reason)
        }

        XiaomiBLEAudioManager.shared.onStreamError = { [weak self] message in
            self?.currentHost?.failExternalAudioStream(pluginID: Self.pluginID, message: message)
        }
    }

    private var currentHost: F5RelayPluginHost? {
        stateLock.withLock { host }
    }

    func syncConfig(_ snapshot: ASRConfigSnapshot, masterEnabled: Bool) {
        let effectiveEnabled = masterEnabled && snapshot.xiaomiDirectBLEEnabled
        let hidConfig = XiaomiRemoteHIDConfig(snapshot: snapshot, effectiveDirectBLEEnabled: effectiveEnabled)
        let savedUUID = snapshot.xiaomiRemotePeripheralUUID.trimmingCharacters(in: .whitespacesAndNewlines)

        let (prevEffective, hidConfigChanged, bleNeedsSync, statusChanged) = stateLock.withLock {
            () -> (Bool, Bool, Bool, Bool) in
            let prevEff = _isEffectiveEnabled
            let prevConfigured = _isConfiguredEnabled
            let prevMaster = _isMasterEnabled
            let prevKeyMap = _isKeyMappingEnabled

            _isConfiguredEnabled = snapshot.xiaomiDirectBLEEnabled
            _isMasterEnabled = masterEnabled
            _isKeyMappingEnabled = snapshot.xiaomiRemoteKeyMappingEnabled

            let hidChanged = (lastSyncedHIDConfig != hidConfig)
            if hidChanged {
                lastSyncedHIDConfig = hidConfig
            }

            let bleChanged = (lastSyncedBLEEnabled != effectiveEnabled)
                || (effectiveEnabled && lastSyncedPeripheralUUID != savedUUID)
            if bleChanged {
                lastSyncedBLEEnabled = effectiveEnabled
                lastSyncedPeripheralUUID = savedUUID
            }

            // false -> true 时先更新有效态，使 shouldClaimHIDDevice 立即返回 true 供宿主释放默认 HID
            if effectiveEnabled {
                _isEffectiveEnabled = true
            }

            let changed = (prevEff != effectiveEnabled)
                || (prevConfigured != snapshot.xiaomiDirectBLEEnabled)
                || (prevMaster != masterEnabled)
                || (prevKeyMap != snapshot.xiaomiRemoteKeyMappingEnabled)
                || hidChanged
                || bleChanged

            return (prevEff, hidChanged, bleChanged, changed)
        }

        if effectiveEnabled {
            // false -> true：严格先在共享串行队列释放宿主默认 HID 对小米遥控器的旧映射，再应用本插件映射
            if !prevEffective {
                currentHost?.releaseDefaultHIDForClaimedDevicesAsync()
            }
            if hidConfigChanged {
                XiaomiRemoteHIDMapper.shared.applyConfig(hidConfig)
            }
        } else {
            // true -> false：先在共享串行队列还原全部 ->0 屏蔽映射，再解除认领标记
            if hidConfigChanged {
                XiaomiRemoteHIDMapper.shared.applyConfig(hidConfig)
            }
            stateLock.withLock {
                _isEffectiveEnabled = false
            }
        }

        if bleNeedsSync {
            if effectiveEnabled {
                XiaomiBLEAudioManager.shared.start(savedPeripheralUUID: savedUUID)
            } else {
                XiaomiBLEAudioManager.shared.stop()
            }
        }

        if statusChanged {
            currentHost?.pluginStateDidChange(pluginID: Self.pluginID)
        }
    }

    func handleSystemWake() {
        guard isActive else { return }
        XiaomiRemoteHIDMapper.shared.reconcileDeviceMappingsAsync()
        XiaomiBLEAudioManager.shared.reconnectNow()
    }

    func handleHealthTick() {
        guard isActive else { return }
        if XiaomiRemoteHIDMapper.shared.retryInputMonitoringIfPermitted() {
            currentHost?.pluginStateDidChange(pluginID: Self.pluginID)
        }
    }

    func handleReconnectRequest() {
        guard isActive else { return }
        KeyInterceptor.shared.log("[XiaomiRemotePlugin] 触发重新连接小米遥控器")
        _ = XiaomiRemoteHIDMapper.shared.retryInputMonitoringIfPermitted()
        XiaomiRemoteHIDMapper.shared.reconcileDeviceMappingsAsync()
        XiaomiBLEAudioManager.shared.reconnectNow()
        currentHost?.pluginStateDidChange(pluginID: Self.pluginID)
    }

    func stopActiveStream(reason: String) {
        XiaomiBLEAudioManager.shared.stopActiveStream(reason: reason)
    }

    func shouldClaimHIDDevice(vendorID: UInt32, productID: UInt32) -> Bool {
        guard isActive else { return false }
        return XiaomiRemoteHIDPolicy.isTargetDevice(vendorID: vendorID, productID: productID)
    }

    func statusMenuItems() -> [NSMenuItem] {
        let (configured, master) = stateLock.withLock { (_isConfiguredEnabled, _isMasterEnabled) }
        guard configured else { return [] }

        let statusItem = NSMenuItem(
            title: "小米遥控器直连: \(statusDisplayText)",
            action: nil,
            keyEquivalent: ""
        )
        statusItem.isEnabled = false

        let reconnectItem = NSMenuItem(
            title: "重新连接小米遥控器",
            action: #selector(reconnectMenuItemClicked),
            keyEquivalent: ""
        )
        reconnectItem.target = self
        reconnectItem.isEnabled = master

        return [statusItem, reconnectItem]
    }

    func shutdown() {
        stateLock.withLock {
            _isEffectiveEnabled = false
            lastSyncedBLEEnabled = false
            lastSyncedHIDConfig = nil
        }
        XiaomiBLEAudioManager.shared.stop()
        let restored = XiaomiRemoteHIDMapper.shared.terminateAndRestoreSync()
        KeyInterceptor.shared.log("[XiaomiRemotePlugin] 插件退出清理完成，HID 恢复结果: \(restored)")
    }

    @objc private func reconnectMenuItemClicked() {
        handleReconnectRequest()
    }
}
