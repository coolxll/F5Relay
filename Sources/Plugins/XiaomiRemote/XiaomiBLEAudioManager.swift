import CoreBluetooth
import Foundation
import IOKit

// MARK: - Battery Parser

struct XiaomiIORegistryBatteryCandidate: Equatable {
    let deviceKey: String
    let physicalUniqueID: String?
    let productName: String?
    let batteryPercent: Int?
}

enum XiaomiBLEBatteryParser {
    /// Parses standard BLE GATT Battery Level characteristic (0x2A19: single UInt8 in 0...100).
    static func parseBatteryLevel(_ data: Data) -> Int? {
        guard let byte = data.first else { return nil }
        let percent = Int(byte)
        guard (0...100).contains(percent) else { return nil }
        return percent
    }

    static func formatBatteryBadge(_ percent: Int?) -> String? {
        guard let percent, (0...100).contains(percent) else { return nil }
        return "电量 \(percent)%"
    }

    /// Resolves the IORegistry fallback battery level bound to the currently connected BLE peripheral.
    /// Returns `nil` whenever attribution across multiple connected remotes is ambiguous so one remote's
    /// battery is never misattributed to another.
    static func resolveIORegistryBatteryPercent(
        candidates: [XiaomiIORegistryBatteryCandidate],
        peripheralIdentifier: String?,
        peripheralName: String?,
        connectedATVVCount: Int = 1
    ) -> Int? {
        // 1. Coalesce multiple IORegistry nodes belonging to the same physical remote (same deviceKey).
        var orderedKeys: [String] = []
        var mergedByKey: [String: XiaomiIORegistryBatteryCandidate] = [:]

        for candidate in candidates {
            let normalizedKey = candidate.deviceKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !normalizedKey.isEmpty else { continue }
            let normalizedPhysID = candidate.physicalUniqueID?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanPhysID = (normalizedPhysID?.isEmpty == false) ? normalizedPhysID : nil
            let normalizedProduct = candidate.productName?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanProduct = (normalizedProduct?.isEmpty == false) ? normalizedProduct : nil
            let validPercent = candidate.batteryPercent.flatMap { (0...100).contains($0) ? $0 : nil }

            if let existing = mergedByKey[normalizedKey] {
                mergedByKey[normalizedKey] = XiaomiIORegistryBatteryCandidate(
                    deviceKey: normalizedKey,
                    physicalUniqueID: existing.physicalUniqueID ?? cleanPhysID,
                    productName: existing.productName ?? cleanProduct,
                    batteryPercent: existing.batteryPercent ?? validPercent
                )
            } else {
                orderedKeys.append(normalizedKey)
                mergedByKey[normalizedKey] = XiaomiIORegistryBatteryCandidate(
                    deviceKey: normalizedKey,
                    physicalUniqueID: cleanPhysID,
                    productName: cleanProduct,
                    batteryPercent: validPercent
                )
            }
        }

        let devices = orderedKeys.compactMap { mergedByKey[$0] }
        guard !devices.isEmpty else { return nil }

        // 2. Exact per-peripheral UUID binding against IORegistry PhysicalDeviceUniqueID.
        if let rawID = peripheralIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawID.isEmpty {
            let targetID = rawID.lowercased()
            let idMatches = devices.filter { $0.physicalUniqueID?.lowercased() == targetID }
            if idMatches.count == 1 {
                // Explicitly bound to this peripheral; if it has no BatteryPercent, do not fall back to another remote.
                return idMatches[0].batteryPercent
            }
            if idMatches.count > 1 {
                return nil
            }
        }

        // 3. Unambiguous single physical remote attached to macOS (and at most 1 connected ATVV peripheral),
        //    unless the candidate carries a valid UUID PhysicalDeviceUniqueID that explicitly disagrees with
        //    the connected BLE peripheral's UUID.
        if devices.count == 1 && connectedATVVCount <= 1 {
            let candidate = devices[0]
            if let candPhysID = candidate.physicalUniqueID,
               UUID(uuidString: candPhysID) != nil,
               let rawID = peripheralIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rawID.isEmpty,
               candPhysID.caseInsensitiveCompare(rawID) != .orderedSame {
                return nil
            }
            return candidate.batteryPercent
        }

        // 4. Multiple remotes connected: only allow exact unique non-empty Product name binding
        //    when every physical device has a known Product name and all connected ATVV remotes are represented.
        if devices.count > 1,
           devices.count >= connectedATVVCount,
           let rawName = peripheralName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawName.isEmpty,
           devices.allSatisfy({ $0.productName != nil }) {
            let targetName = rawName.lowercased()
            let nameMatches = devices.filter { $0.productName?.lowercased() == targetName }
            if nameMatches.count == 1 {
                let matched = nameMatches[0]
                if let candPhysID = matched.physicalUniqueID,
                   UUID(uuidString: candPhysID) != nil,
                   let rawID = peripheralIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !rawID.isEmpty,
                   candPhysID.caseInsensitiveCompare(rawID) != .orderedSame {
                    return nil
                }
                return matched.batteryPercent
            }
        }

        // Ambiguous attribution: hide battery rather than displaying another remote's charge.
        return nil
    }
}

// MARK: - Connection State

enum XiaomiBLEConnectionState: Equatable {
    case disabled
    case bluetoothUnavailable(String)
    case scanning
    case connecting(String)
    case connected(name: String, version: String, sampleRate: Int)
    case streaming(name: String)

    var displayText: String {
        switch self {
        case .disabled:
            return "未启用"
        case .bluetoothUnavailable(let reason):
            return "蓝牙不可用：\(reason)"
        case .scanning:
            return "正在搜索小米遥控器..."
        case .connecting(let name):
            return "正在连接 \(name)..."
        case .connected(let name, let version, let sampleRate):
            let rateKHz = max(sampleRate / 1000, 1)
            return "已连接 \(name) (ATVV v\(version), \(rateKHz)kHz)"
        case .streaming(let name):
            return "正在接收语音 (\(name))"
        }
    }

    var isConnectedOrStreaming: Bool {
        switch self {
        case .connected, .streaming:
            return true
        default:
            return false
        }
    }
}

// MARK: - Xiaomi BLE ATVV Audio Manager

/// Manages direct CoreBluetooth ATVV connections to Xiaomi Bluetooth voice remotes (RC001/RC003).
/// All CoreBluetooth work runs on a dedicated serial `bleQueue`.
/// All public callbacks (`onConnectionStateChanged`, `onBatteryPercentChanged`, `onPeripheralUUIDDiscovered`,
/// `onStreamStart`, `onPCMChunk`, `onStreamStop`, `onStreamError`) are dispatched
/// asynchronously on `DispatchQueue.main` in strict FIFO order without blocking `bleQueue`.
final class XiaomiBLEAudioManager: NSObject {
    static let shared = XiaomiBLEAudioManager()

    static let atvvServiceCBUUID = CBUUID(string: ATVVProtocolStateMachine.serviceUUID)
    static let atvvTXCBUUID = CBUUID(string: ATVVProtocolStateMachine.txUUID)
    static let atvvRXCBUUID = CBUUID(string: ATVVProtocolStateMachine.rxUUID)
    static let atvvControlCBUUID = CBUUID(string: ATVVProtocolStateMachine.controlUUID)
    static let batteryServiceCBUUID = CBUUID(string: "180F")
    static let batteryLevelCBUUID = CBUUID(string: "2A19")

    private static let remoteNameHints = [
        "小米蓝牙语音遥控器",
        "小米",
        "mi rc",
        "xiaomi",
    ]

    private static let reconnectBackoffSchedule: [TimeInterval] = [1.0, 2.0, 4.0, 8.0, 15.0]
    private static let keepAliveIntervalSeconds: TimeInterval = 4.0
    private static let connectTimeoutSeconds: TimeInterval = 6.0
    private static let handshakeTimeoutSeconds: TimeInterval = 8.0
    private static let scanCycleResetSeconds: TimeInterval = 15.0
    private static let initialAudioPacketTimeoutSeconds: TimeInterval = 3.5
    private static let audioInactivityTimeoutSeconds: TimeInterval = 2.0
    private static let maxStreamDurationSeconds: TimeInterval = 305.0
    private static let startSearchDebounceSeconds: TimeInterval = 0.5

    // MARK: - Public Callbacks (all dispatched asynchronously on .main)

    var onConnectionStateChanged: ((XiaomiBLEConnectionState) -> Void)? {
        get { callbackLock.withLock { _onConnectionStateChanged } }
        set { callbackLock.withLock { _onConnectionStateChanged = newValue } }
    }

    var onBatteryPercentChanged: ((Int?) -> Void)? {
        get { callbackLock.withLock { _onBatteryPercentChanged } }
        set { callbackLock.withLock { _onBatteryPercentChanged = newValue } }
    }

    var onPeripheralUUIDDiscovered: ((String) -> Void)? {
        get { callbackLock.withLock { _onPeripheralUUIDDiscovered } }
        set { callbackLock.withLock { _onPeripheralUUIDDiscovered = newValue } }
    }

    var onStreamStart: ((_ deviceName: String, _ sampleRate: Int) -> Void)? {
        get { callbackLock.withLock { _onStreamStart } }
        set { callbackLock.withLock { _onStreamStart = newValue } }
    }

    var onPCMChunk: ((_ pcm16kMono: Data, _ level: Float) -> Void)? {
        get { callbackLock.withLock { _onPCMChunk } }
        set { callbackLock.withLock { _onPCMChunk = newValue } }
    }

    var onStreamStop: ((_ reason: UInt8) -> Void)? {
        get { callbackLock.withLock { _onStreamStop } }
        set { callbackLock.withLock { _onStreamStop = newValue } }
    }

    var onStreamError: ((_ message: String) -> Void)? {
        get { callbackLock.withLock { _onStreamError } }
        set { callbackLock.withLock { _onStreamError = newValue } }
    }

    // MARK: - Thread-Safe Public State

    var state: XiaomiBLEConnectionState {
        stateLock.withLock { _state }
    }

    var batteryPercent: Int? {
        let (currentState, gattPercent) = stateLock.withLock { (_state, _gattBatteryPercent) }
        guard currentState.isConnectedOrStreaming else { return nil }
        if let gattPercent {
            return gattPercent
        }
        return readXiaomiIORegistryBatteryPercent()
    }

    var isBluetoothUnauthorized: Bool {
        let auth = CBManager.authorization
        return auth == .denied || auth == .restricted
    }

    // MARK: - Internal State (accessed strictly on bleQueue unless locked)

    private static let bleQueueSpecificKey = DispatchSpecificKey<UInt8>()
    private let bleQueue = DispatchQueue(label: "com.lynn.F5Relay.xiaomiBLEQueue", qos: .userInitiated)
    private let stateLock = NSLock()
    private let callbackLock = NSLock()

    private var _state: XiaomiBLEConnectionState = .disabled
    private var _gattBatteryPercent: Int? = nil
    private var _connectedPeripheralUUID: String? = nil
    private var _connectedPeripheralRawName: String? = nil
    private var _connectedATVVPeripheralCount: Int = 0
    private var _onConnectionStateChanged: ((XiaomiBLEConnectionState) -> Void)?
    private var _onBatteryPercentChanged: ((Int?) -> Void)?
    private var _onPeripheralUUIDDiscovered: ((String) -> Void)?
    private var _onStreamStart: ((_ deviceName: String, _ sampleRate: Int) -> Void)?
    private var _onPCMChunk: ((_ pcm16kMono: Data, _ level: Float) -> Void)?
    private var _onStreamStop: ((_ reason: UInt8) -> Void)?
    private var _onStreamError: ((_ message: String) -> Void)?

    private var central: CBCentralManager?
    private var isEnabled: Bool = false
    private var savedPeripheralUUID: String = ""
    private var rejectedPeripheralIDs: Set<UUID> = []
    private var cycleSkippedPeripheralIDs: Set<UUID> = []

    private var peripheral: CBPeripheral?
    private var connectedDeviceName: String = "小米遥控器"
    private var txChar: CBCharacteristic?
    private var rxChar: CBCharacteristic?
    private var controlChar: CBCharacteristic?
    private var batteryLevelChar: CBCharacteristic?
    private var rxNotifying: Bool = false
    private var controlNotifying: Bool = false
    private var didSendGetCaps: Bool = false

    private let protocolHandler = ATVVProtocolStateMachine()
    private var activeStreamID: UInt8 = 0
    private var isStreaming: Bool = false
    private var streamReceivedAnyAudio: Bool = false
    private var upsamplePreviousSample: Int16?
    private var lastStartSearchAt: Date = .distantPast

    private var reconnectAttempt: Int = 0
    private var reconnectTimer: DispatchSourceTimer?
    private var scanCycleResetTimer: DispatchSourceTimer?
    private var connectTimer: DispatchSourceTimer?
    private var handshakeTimer: DispatchSourceTimer?
    private var keepAliveTimer: DispatchSourceTimer?
    private var streamInactivityTimer: DispatchSourceTimer?
    private var streamMaxDurationTimer: DispatchSourceTimer?

    private override init() {
        super.init()
        bleQueue.setSpecific(key: Self.bleQueueSpecificKey, value: 1)
    }

    // MARK: - Public Control API

    func start(savedPeripheralUUID: String) {
        let trimmedUUID = savedPeripheralUUID.trimmingCharacters(in: .whitespacesAndNewlines)
        bleQueue.async { [weak self] in
            guard let self else { return }
            self.savedPeripheralUUID = trimmedUUID
            self.isEnabled = true
            self.reconnectAttempt = 0
            self.rejectedPeripheralIDs.removeAll()
            self.cycleSkippedPeripheralIDs.removeAll()
            self.cancelReconnectTimer()
            self.cancelScanCycleResetTimer()

            if self.central == nil {
                // Lazy initialization so Bluetooth permission is never prompted while disabled.
                self.central = CBCentralManager(
                    delegate: self,
                    queue: self.bleQueue,
                    options: [CBCentralManagerOptionShowPowerAlertKey: false]
                )
            }

            guard let central = self.central else { return }
            self.handleCentralState(central.state, triggerDiscoveryIfIdle: true)
        }
    }

    func stop() {
        bleQueue.async { [weak self] in
            guard let self else { return }
            self.isEnabled = false
            self.reconnectAttempt = 0
            self.rejectedPeripheralIDs.removeAll()
            self.cycleSkippedPeripheralIDs.removeAll()
            self.cancelAllTimers()

            if self.isStreaming {
                self.sendMicCloseIfPossible()
                self.finishActiveStream(reason: 0x00, unexpectedDisconnect: false)
            }

            if let central = self.central {
                if central.isScanning {
                    central.stopScan()
                }
                if let p = self.peripheral {
                    p.delegate = nil
                    central.cancelPeripheralConnection(p)
                }
            }

            self.clearPeripheralSession()
            self.updateState(.disabled)
            KeyInterceptor.shared.log("[XiaomiBLE] 已停止直连服务")
        }
    }

    func reconnectNow() {
        bleQueue.async { [weak self] in
            guard let self else { return }
            guard self.isEnabled else { return }

            self.reconnectAttempt = 0
            self.rejectedPeripheralIDs.removeAll()
            self.cycleSkippedPeripheralIDs.removeAll()
            self.cancelAllTimers()

            if self.isStreaming {
                self.sendMicCloseIfPossible()
                self.finishActiveStream(reason: 0x00, unexpectedDisconnect: false)
            }

            if let central = self.central {
                if central.isScanning {
                    central.stopScan()
                }
                if let p = self.peripheral {
                    p.delegate = nil
                    central.cancelPeripheralConnection(p)
                }
            }

            self.clearPeripheralSession()

            guard let central = self.central else {
                self.start(savedPeripheralUUID: self.savedPeripheralUUID)
                return
            }

            KeyInterceptor.shared.log("[XiaomiBLE] 手动触发立即重连")
            self.handleCentralState(central.state, triggerDiscoveryIfIdle: true)
        }
    }

    func refreshBatteryLevel() {
        bleQueue.async { [weak self] in
            self?.refreshBatteryLevelOnQueue()
        }
    }

    private func refreshBatteryLevelOnQueue() {
        updateConnectedPeripheralIdentityOnQueue()
        guard isEnabled,
              let p = peripheral,
              p.state == .connected,
              let batteryChar = batteryLevelChar else { return }
        p.readValue(for: batteryChar)
    }

    private func updateConnectedPeripheralIdentityOnQueue() {
        let currentUUID = peripheral?.identifier.uuidString
        let trimmedRawName = peripheral?.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentRawName = (trimmedRawName?.isEmpty == false) ? trimmedRawName : nil
        let atvvCount: Int
        if let central, central.state == .poweredOn {
            atvvCount = max(
                central.retrieveConnectedPeripherals(withServices: [Self.atvvServiceCBUUID]).count,
                peripheral == nil ? 0 : 1
            )
        } else {
            atvvCount = peripheral == nil ? 0 : 1
        }
        stateLock.withLock {
            _connectedPeripheralUUID = currentUUID
            _connectedPeripheralRawName = currentRawName
            _connectedATVVPeripheralCount = atvvCount
        }
    }

    private func liveConnectedPeripheralIdentitySnapshot() -> (uuid: String?, rawName: String?, atvvCount: Int) {
        let readOnQueue: () -> (String?, String?, Int) = {
            self.updateConnectedPeripheralIdentityOnQueue()
            return self.stateLock.withLock {
                (self._connectedPeripheralUUID, self._connectedPeripheralRawName, self._connectedATVVPeripheralCount)
            }
        }
        if DispatchQueue.getSpecific(key: Self.bleQueueSpecificKey) != nil {
            return readOnQueue()
        }
        return bleQueue.sync(execute: readOnQueue)
    }

    /// Lightweight macOS IORegistry fallback for Xiaomi RC001/RC003 remotes that expose
    /// `BatteryPercent` through HID/Bluetooth services when GATT 0x180F is absent or deferred.
    /// Queries live connected ATVV peripherals and binds strictly to the currently connected BLE peripheral
    /// to prevent cross-remote misattribution.
    func readXiaomiIORegistryBatteryPercent() -> Int? {
        let snapshot = liveConnectedPeripheralIdentitySnapshot()
        return readXiaomiIORegistryBatteryPercent(
            peripheralIdentifier: snapshot.uuid,
            peripheralName: snapshot.rawName,
            connectedATVVCount: snapshot.atvvCount
        )
    }

    private func readXiaomiIORegistryBatteryPercent(
        peripheralIdentifier: String?,
        peripheralName: String?,
        connectedATVVCount: Int
    ) -> Int? {
        let candidates = Self.collectXiaomiIORegistryBatteryCandidates()
        return XiaomiBLEBatteryParser.resolveIORegistryBatteryPercent(
            candidates: candidates,
            peripheralIdentifier: peripheralIdentifier,
            peripheralName: peripheralName,
            connectedATVVCount: connectedATVVCount
        )
    }

    private static func collectXiaomiIORegistryBatteryCandidates() -> [XiaomiIORegistryBatteryCandidate] {
        var candidates: [XiaomiIORegistryBatteryCandidate] = []
        let serviceClasses = ["AppleDeviceManagementHIDEventService", "IOHIDDevice"]
        for serviceClass in serviceClasses {
            guard let matching = IOServiceMatching(serviceClass) else { continue }
            var iterator: io_iterator_t = IO_OBJECT_NULL
            let kr = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
            guard kr == KERN_SUCCESS, iterator != IO_OBJECT_NULL else { continue }
            defer { IOObjectRelease(iterator) }

            while true {
                let service = IOIteratorNext(iterator)
                guard service != IO_OBJECT_NULL else { break }
                defer { IOObjectRelease(service) }

                if let candidate = inspectXiaomiIORegistryService(service) {
                    candidates.append(candidate)
                }
            }
        }
        return candidates
    }

    private static func readIORegistryIntProperty(_ entry: io_registry_entry_t, key: String) -> Int? {
        guard let cfValue = IORegistryEntryCreateCFProperty(
            entry,
            key as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() else {
            return nil
        }
        if let number = cfValue as? NSNumber {
            return number.intValue
        }
        return nil
    }

    private static func readIORegistryStringProperty(_ entry: io_registry_entry_t, key: String) -> String? {
        guard let cfValue = IORegistryEntryCreateCFProperty(
            entry,
            key as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() else {
            return nil
        }
        guard let raw = cfValue as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func inspectXiaomiIORegistryService(
        _ entry: io_registry_entry_t,
        maxParentDepth: Int = 3
    ) -> XiaomiIORegistryBatteryCandidate? {
        var current: io_registry_entry_t = entry
        var ownsCurrent = false
        defer {
            if ownsCurrent && current != IO_OBJECT_NULL {
                IOObjectRelease(current)
            }
        }

        var matchedXiaomi = false
        var highestMatchedRegistryID: UInt64 = 0
        var physicalUniqueID: String?
        var deviceAddress: String?
        var serialNumber: String?
        var locationID: Int?
        var productName: String?

        let rawBattery = readIORegistryIntProperty(entry, key: "BatteryPercent")
        let validBattery = rawBattery.flatMap { (0...100).contains($0) ? $0 : nil }

        for depth in 0...maxParentDepth {
            let vendor = readIORegistryIntProperty(current, key: "VendorID")
            let product = readIORegistryIntProperty(current, key: "ProductID")
            let isXiaomiNode: Bool
            if let vendor, let product {
                if vendor == Int(XiaomiRemoteHIDPolicy.xiaomiVendorID)
                    && product == Int(XiaomiRemoteHIDPolicy.xiaomiProductID) {
                    isXiaomiNode = true
                    matchedXiaomi = true
                } else {
                    if !matchedXiaomi {
                        return nil
                    }
                    isXiaomiNode = false
                }
            } else {
                isXiaomiNode = false
            }

            if isXiaomiNode {
                var regID: UInt64 = 0
                if IORegistryEntryGetRegistryEntryID(current, &regID) == KERN_SUCCESS, regID != 0 {
                    highestMatchedRegistryID = regID
                }
                if physicalUniqueID == nil {
                    physicalUniqueID = readIORegistryStringProperty(current, key: "PhysicalDeviceUniqueID")
                }
                if deviceAddress == nil {
                    deviceAddress = readIORegistryStringProperty(current, key: "DeviceAddress")
                }
                if serialNumber == nil {
                    serialNumber = readIORegistryStringProperty(current, key: "SerialNumber")
                }
                if locationID == nil,
                   let loc = readIORegistryIntProperty(current, key: "LocationID"),
                   loc != 0 {
                    locationID = loc
                }
                if productName == nil {
                    productName = readIORegistryStringProperty(current, key: "Product")
                }
            }

            guard depth < maxParentDepth else { break }
            var parent: io_registry_entry_t = IO_OBJECT_NULL
            let kr = IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent)
            guard kr == KERN_SUCCESS, parent != IO_OBJECT_NULL else { break }
            if ownsCurrent && current != IO_OBJECT_NULL {
                IOObjectRelease(current)
            }
            current = parent
            ownsCurrent = true
        }

        guard matchedXiaomi else { return nil }

        if physicalUniqueID == nil {
            physicalUniqueID = readIORegistryStringProperty(entry, key: "PhysicalDeviceUniqueID")
        }
        if productName == nil {
            productName = readIORegistryStringProperty(entry, key: "Product")
        }

        let deviceKey: String
        if let physicalUniqueID {
            deviceKey = "phys:\(physicalUniqueID.lowercased())"
        } else if let deviceAddress {
            deviceKey = "addr:\(deviceAddress.lowercased())"
        } else if let serialNumber {
            deviceKey = "serial:\(serialNumber.lowercased())"
        } else if let locationID {
            deviceKey = "loc:\(locationID)"
        } else if highestMatchedRegistryID != 0 {
            deviceKey = "reg:\(highestMatchedRegistryID)"
        } else {
            return nil
        }

        return XiaomiIORegistryBatteryCandidate(
            deviceKey: deviceKey,
            physicalUniqueID: physicalUniqueID,
            productName: productName,
            batteryPercent: validBattery
        )
    }

    /// Host-initiated stream stop (e.g. user cancel, local timeout, or rejected incoming stream).
    /// Sends MIC_CLOSE, cancels stream timers, resets stream state, and restores `.connected`
    /// without emitting a redundant `onStreamStop`.
    func stopActiveStream(reason: String = "host_stop") {
        bleQueue.async { [weak self] in
            guard let self else { return }
            guard self.isStreaming else { return }

            KeyInterceptor.shared.log("[XiaomiBLE] 主动关闭遥控器音频流: reason=\(reason)")
            self.sendMicCloseIfPossible()
            self.cancelStreamTimers()
            self.isStreaming = false
            self.streamReceivedAnyAudio = false
            self.upsamplePreviousSample = nil
            self.protocolHandler.endAudioStream()

            if let caps = self.protocolHandler.capabilities,
               let codec = self.protocolHandler.codec {
                self.updateState(.connected(name: self.connectedDeviceName, version: caps.version.description, sampleRate: codec.sampleRate))
            }
        }
    }

    // MARK: - State & Callback Dispatch Helpers

    private func updateState(_ newState: XiaomiBLEConnectionState) {
        let changed: Bool = stateLock.withLock {
            guard _state != newState else { return false }
            _state = newState
            return true
        }
        guard changed else { return }
        let callback = onConnectionStateChanged
        DispatchQueue.main.async {
            callback?(newState)
        }
    }

    @discardableResult
    private func updateGattBatteryPercent(_ percent: Int?) -> Bool {
        let normalized = percent.flatMap { (0...100).contains($0) ? $0 : nil }
        let changed: Bool = stateLock.withLock {
            guard _gattBatteryPercent != normalized else { return false }
            _gattBatteryPercent = normalized
            return true
        }
        guard changed else { return false }
        let callback = onBatteryPercentChanged
        DispatchQueue.main.async {
            callback?(normalized)
        }
        return true
    }

    private func emitPeripheralUUIDDiscovered(_ uuidString: String) {
        let callback = onPeripheralUUIDDiscovered
        DispatchQueue.main.async {
            callback?(uuidString)
        }
    }

    private func emitStreamStart(deviceName: String) {
        let callback = onStreamStart
        DispatchQueue.main.async {
            callback?(deviceName, 16_000)
        }
    }

    private func emitPCMChunk(pcm16kMono: Data, level: Float) {
        let callback = onPCMChunk
        DispatchQueue.main.async {
            callback?(pcm16kMono, level)
        }
    }

    private func emitStreamStop(reason: UInt8) {
        let callback = onStreamStop
        DispatchQueue.main.async {
            callback?(reason)
        }
    }

    private func emitStreamError(_ message: String) {
        let callback = onStreamError
        DispatchQueue.main.async {
            callback?(message)
        }
    }

    // MARK: - Discovery & Connection

    private func handleCentralState(_ cbState: CBManagerState, triggerDiscoveryIfIdle: Bool) {
        guard isEnabled else {
            updateState(.disabled)
            return
        }

        switch cbState {
        case .poweredOn:
            if triggerDiscoveryIfIdle {
                if peripheral == nil {
                    discoverAndConnect()
                } else {
                    refreshBatteryLevelOnQueue()
                }
            }
        case .poweredOff:
            handleBluetoothUnavailable("系统蓝牙未开启")
        case .unauthorized:
            handleBluetoothUnavailable("未授予蓝牙访问权限")
        case .unsupported:
            handleBluetoothUnavailable("此 Mac 不支持低功耗蓝牙 (BLE)")
        case .resetting:
            handleBluetoothUnavailable("蓝牙服务正在重置")
        case .unknown:
            updateState(.scanning)
        @unknown default:
            handleBluetoothUnavailable("蓝牙状态未知")
        }
    }

    private func handleBluetoothUnavailable(_ reason: String) {
        cancelAllTimers()
        if isStreaming {
            finishActiveStream(reason: 0xFF, unexpectedDisconnect: true)
        }
        clearPeripheralSession()
        updateState(.bluetoothUnavailable(reason))
        KeyInterceptor.shared.log("[XiaomiBLE] 蓝牙不可用: \(reason)")
    }

    private func discoverAndConnect() {
        guard isEnabled, let central, central.state == .poweredOn else { return }

        cancelReconnectTimer()
        cancelScanCycleResetTimer()
        if central.isScanning {
            central.stopScan()
        }

        // 1. Retrieve already-connected macOS HID-paired peripherals exposing the ATVV service.
        let connected = central
            .retrieveConnectedPeripherals(withServices: [Self.atvvServiceCBUUID])
            .filter { !rejectedPeripheralIDs.contains($0.identifier) && !cycleSkippedPeripheralIDs.contains($0.identifier) }
        if !connected.isEmpty {
            let preferred: CBPeripheral
            if let savedUUID = UUID(uuidString: savedPeripheralUUID),
               let exact = connected.first(where: { $0.identifier == savedUUID }) {
                preferred = exact
            } else {
                preferred = connected[0]
            }
            KeyInterceptor.shared.log("[XiaomiBLE] 从系统已连接 HID 设备命中 ATVV 遥控器: \(normalizedRemoteName(preferred.name))")
            connect(to: preferred)
            return
        }

        // 2. Retrieve previously paired peripheral by saved CoreBluetooth UUID.
        if let savedUUID = UUID(uuidString: savedPeripheralUUID),
           !rejectedPeripheralIDs.contains(savedUUID),
           !cycleSkippedPeripheralIDs.contains(savedUUID) {
            let known = central.retrievePeripherals(withIdentifiers: [savedUUID])
            if let knownPeripheral = known.first {
                KeyInterceptor.shared.log("[XiaomiBLE] 通过已保存记录直连遥控器: \(normalizedRemoteName(knownPeripheral.name))")
                connect(to: knownPeripheral)
                return
            }
        }

        // 3. Fallback to active BLE scan matching ATVV service UUID or Xiaomi remote name.
        updateState(.scanning)
        KeyInterceptor.shared.log("[XiaomiBLE] 开始扫描小米蓝牙语音遥控器...")
        central.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
        if !cycleSkippedPeripheralIDs.isEmpty {
            startScanCycleResetTimer()
        }
    }

    private func connect(to target: CBPeripheral) {
        guard let central else { return }
        if central.isScanning {
            central.stopScan()
        }
        cancelScanCycleResetTimer()

        clearPeripheralSession()
        peripheral = target
        target.delegate = self

        let resolvedName = normalizedRemoteName(target.name)
        connectedDeviceName = resolvedName
        updateState(.connecting(resolvedName))

        startConnectTimer(for: target)
        central.connect(target, options: nil)
    }

    private func rejectPeripheralAsNonATVV(_ target: CBPeripheral, reason: String) {
        cancelConnectTimer()
        cancelHandshakeTimer()
        rejectedPeripheralIDs.insert(target.identifier)
        cycleSkippedPeripheralIDs.remove(target.identifier)
        if savedPeripheralUUID == target.identifier.uuidString {
            savedPeripheralUUID = ""
        }
        KeyInterceptor.shared.log("[XiaomiBLE] 忽略非 ATVV 设备 (\(normalizedRemoteName(target.name))): \(reason)")
        central?.cancelPeripheralConnection(target)
    }

    private func clearPeripheralSession() {
        peripheral = nil
        txChar = nil
        rxChar = nil
        controlChar = nil
        batteryLevelChar = nil
        rxNotifying = false
        controlNotifying = false
        didSendGetCaps = false
        activeStreamID = 0
        isStreaming = false
        streamReceivedAnyAudio = false
        upsamplePreviousSample = nil
        protocolHandler.reset()
        stateLock.withLock {
            _connectedPeripheralUUID = nil
            _connectedPeripheralRawName = nil
            _connectedATVVPeripheralCount = 0
        }
        updateGattBatteryPercent(nil)
    }

    private func normalizedRemoteName(_ raw: String?) -> String {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "小米遥控器" : trimmed
    }

    private func matchesXiaomiRemote(name: String?, advertisementData: [String: Any]) -> Bool {
        let advertisedServices = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        if advertisedServices.contains(Self.atvvServiceCBUUID) {
            return true
        }
        let localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let candidates = [name, localName].compactMap { $0?.lowercased() }
        for candidate in candidates {
            for hint in Self.remoteNameHints {
                if candidate.contains(hint.lowercased()) {
                    return true
                }
            }
        }
        return false
    }

    // MARK: - GATT Command & Timers

    private func writeCommand(_ data: Data) {
        guard let p = peripheral, let c = txChar else { return }
        let writeType: CBCharacteristicWriteType = c.properties.contains(.write)
            ? .withResponse
            : .withoutResponse
        p.writeValue(data, for: c, type: writeType)
    }

    private func sendGetCapabilitiesIfReady() {
        guard !didSendGetCaps, txChar != nil, rxNotifying, controlNotifying else { return }
        didSendGetCaps = true
        writeCommand(protocolHandler.getCapabilitiesCommand)
        KeyInterceptor.shared.log("[XiaomiBLE] 已发送 ATVV GET_CAPS 握手请求")
    }

    private func sendMicCloseIfPossible() {
        guard let cmd = try? protocolHandler.micCloseCommand(streamID: activeStreamID) else { return }
        writeCommand(cmd)
    }

    private func startConnectTimer(for target: CBPeripheral) {
        cancelConnectTimer()
        let timer = DispatchSource.makeTimerSource(queue: bleQueue)
        timer.schedule(deadline: .now() + Self.connectTimeoutSeconds)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            guard self.isEnabled, self.peripheral === target else { return }
            self.cancelConnectTimer()
            self.cycleSkippedPeripheralIDs.insert(target.identifier)
            KeyInterceptor.shared.log("[XiaomiBLE] 连接 \(self.connectedDeviceName) 超时，切换候选设备或转入扫描")
            target.delegate = nil
            self.central?.cancelPeripheralConnection(target)
            self.clearPeripheralSession()
            self.discoverAndConnect()
        }
        connectTimer = timer
        timer.resume()
    }

    private func cancelConnectTimer() {
        connectTimer?.cancel()
        connectTimer = nil
    }

    private func startScanCycleResetTimer() {
        cancelScanCycleResetTimer()
        let timer = DispatchSource.makeTimerSource(queue: bleQueue)
        timer.schedule(deadline: .now() + Self.scanCycleResetSeconds)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.cancelScanCycleResetTimer()
            guard self.isEnabled, self.peripheral == nil, let central = self.central, central.state == .poweredOn else { return }
            self.cycleSkippedPeripheralIDs.removeAll()
            self.discoverAndConnect()
        }
        scanCycleResetTimer = timer
        timer.resume()
    }

    private func cancelScanCycleResetTimer() {
        scanCycleResetTimer?.cancel()
        scanCycleResetTimer = nil
    }

    private func startHandshakeTimer() {
        cancelHandshakeTimer()
        let timer = DispatchSource.makeTimerSource(queue: bleQueue)
        timer.schedule(deadline: .now() + Self.handshakeTimeoutSeconds)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            guard self.isEnabled, self.protocolHandler.capabilities == nil, let p = self.peripheral else { return }
            self.cancelHandshakeTimer()
            self.cycleSkippedPeripheralIDs.insert(p.identifier)
            KeyInterceptor.shared.log("[XiaomiBLE] ATVV 握手超时，跳过当前候选并尝试其他设备")
            p.delegate = nil
            self.central?.cancelPeripheralConnection(p)
            self.clearPeripheralSession()
            self.discoverAndConnect()
        }
        handshakeTimer = timer
        timer.resume()
    }

    private func cancelHandshakeTimer() {
        handshakeTimer?.cancel()
        handshakeTimer = nil
    }

    private func startKeepAliveTimer() {
        cancelKeepAliveTimer()
        guard let capabilities = protocolHandler.capabilities,
              capabilities.interactionModel != 0x00 else {
            // Do not send periodic keep-alive for On-request firmwares (interactionModel == 0x00),
            // so the remote's own transfer timeout can finish cleanly if no AUDIO_STOP is sent.
            return
        }
        let timer = DispatchSource.makeTimerSource(queue: bleQueue)
        timer.schedule(
            deadline: .now() + Self.keepAliveIntervalSeconds,
            repeating: Self.keepAliveIntervalSeconds
        )
        timer.setEventHandler { [weak self] in
            guard let self,
                  self.isStreaming,
                  self.protocolHandler.capabilities?.interactionModel != 0x00 else { return }
            do {
                let cmd = try self.protocolHandler.keepAliveCommand(streamID: self.activeStreamID)
                self.writeCommand(cmd)
            } catch {
                KeyInterceptor.shared.log("[XiaomiBLE] 发送 KeepAlive 失败: \(error.localizedDescription)")
            }
        }
        keepAliveTimer = timer
        timer.resume()
    }

    private func cancelKeepAliveTimer() {
        keepAliveTimer?.cancel()
        keepAliveTimer = nil
    }

    private func resetStreamInactivityTimer(timeout: TimeInterval) {
        cancelStreamInactivityTimer()
        let timer = DispatchSource.makeTimerSource(queue: bleQueue)
        timer.schedule(deadline: .now() + timeout)
        timer.setEventHandler { [weak self] in
            guard let self, self.isStreaming else { return }
            self.cancelStreamInactivityTimer()
            self.sendMicCloseIfPossible()
            if self.streamReceivedAnyAudio {
                KeyInterceptor.shared.log("[XiaomiBLE] 语音包静默超时，发送 MIC_CLOSE 并结束录音流")
                self.finishActiveStream(reason: 0x02, unexpectedDisconnect: false)
            } else {
                KeyInterceptor.shared.log("[XiaomiBLE] AUDIO_START 后超时未收到语音包，发送 MIC_CLOSE 并中止录音流")
                self.cancelStreamTimers()
                self.isStreaming = false
                self.streamReceivedAnyAudio = false
                self.upsamplePreviousSample = nil
                self.protocolHandler.endAudioStream()
                if let caps = self.protocolHandler.capabilities, let codec = self.protocolHandler.codec {
                    self.updateState(.connected(name: self.connectedDeviceName, version: caps.version.description, sampleRate: codec.sampleRate))
                }
                self.emitStreamError("遥控器未发送语音数据（超时）")
            }
        }
        streamInactivityTimer = timer
        timer.resume()
    }

    private func cancelStreamInactivityTimer() {
        streamInactivityTimer?.cancel()
        streamInactivityTimer = nil
    }

    private func startStreamMaxDurationTimer() {
        cancelStreamMaxDurationTimer()
        let timer = DispatchSource.makeTimerSource(queue: bleQueue)
        timer.schedule(deadline: .now() + Self.maxStreamDurationSeconds)
        timer.setEventHandler { [weak self] in
            guard let self, self.isStreaming else { return }
            KeyInterceptor.shared.log("[XiaomiBLE] 达到单次语音流最大时长上限，发送 MIC_CLOSE 并结束录音流")
            self.sendMicCloseIfPossible()
            self.finishActiveStream(reason: 0x03, unexpectedDisconnect: false)
        }
        streamMaxDurationTimer = timer
        timer.resume()
    }

    private func cancelStreamMaxDurationTimer() {
        streamMaxDurationTimer?.cancel()
        streamMaxDurationTimer = nil
    }

    private func cancelStreamTimers() {
        cancelKeepAliveTimer()
        cancelStreamInactivityTimer()
        cancelStreamMaxDurationTimer()
    }

    private func scheduleReconnect() {
        guard isEnabled else { return }
        cancelReconnectTimer()

        let index = min(reconnectAttempt, Self.reconnectBackoffSchedule.count - 1)
        let delay = Self.reconnectBackoffSchedule[index]
        reconnectAttempt += 1

        KeyInterceptor.shared.log(String(format: "[XiaomiBLE] %.0f 秒后尝试第 %d 次自动重连", delay, reconnectAttempt))
        let timer = DispatchSource.makeTimerSource(queue: bleQueue)
        timer.schedule(deadline: .now() + delay)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.cancelReconnectTimer()
            guard self.isEnabled, let central = self.central, central.state == .poweredOn else { return }
            self.discoverAndConnect()
        }
        reconnectTimer = timer
        timer.resume()
    }

    private func cancelReconnectTimer() {
        reconnectTimer?.cancel()
        reconnectTimer = nil
    }

    private func cancelAllTimers() {
        cancelReconnectTimer()
        cancelScanCycleResetTimer()
        cancelConnectTimer()
        cancelHandshakeTimer()
        cancelStreamTimers()
    }

    // MARK: - ATVV Control & Audio Processing

    private func handleControlData(_ data: Data) {
        let event = protocolHandler.parseControl(data)
        switch event {
        case .capabilities(let caps):
            handleCapabilitiesResponse(caps)

        case .startSearch:
            let now = Date()
            if isStreaming {
                return
            }
            if now.timeIntervalSince(lastStartSearchAt) < Self.startSearchDebounceSeconds {
                return
            }
            lastStartSearchAt = now

            if protocolHandler.capabilities == nil {
                KeyInterceptor.shared.log("[XiaomiBLE] 收到 START_SEARCH 但尚未完成能力协商，补发 GET_CAPS")
                writeCommand(protocolHandler.getCapabilitiesCommand)
                return
            }

            do {
                protocolHandler.prepareForAudioStream()
                let cmd = try protocolHandler.micOpenCommand()
                writeCommand(cmd)
                KeyInterceptor.shared.log("[XiaomiBLE] 收到 START_SEARCH，已下发 MIC_OPEN")
            } catch {
                KeyInterceptor.shared.log("[XiaomiBLE] 发送 MIC_OPEN 失败: \(error.localizedDescription)")
                emitStreamError(error.localizedDescription)
            }

        case .audioSync(let codec, let sequence, let predictor, let stepIndex):
            protocolHandler.applyAudioSync(
                codec: codec,
                sequence: sequence,
                predictor: predictor,
                stepIndex: stepIndex
            )

        case .audioStart(_, let codec, let streamID):
            if isStreaming {
                return
            }
            // Support Xiaomi firmware that jumps straight to AUDIO_START without prior START_SEARCH.
            protocolHandler.beginAudioStream(codec: codec)
            activeStreamID = streamID
            isStreaming = true
            streamReceivedAnyAudio = false
            upsamplePreviousSample = nil
            startKeepAliveTimer()
            resetStreamInactivityTimer(timeout: Self.initialAudioPacketTimeoutSeconds)
            startStreamMaxDurationTimer()
            updateState(.streaming(name: connectedDeviceName))
            KeyInterceptor.shared.log("[XiaomiBLE] AUDIO_START streamID=\(streamID), codec=\(codec.description) -> 输出 16kHz PCM")
            emitStreamStart(deviceName: connectedDeviceName)

        case .audioStop(let reason):
            guard isStreaming else { return }
            KeyInterceptor.shared.log(String(format: "[XiaomiBLE] AUDIO_STOP reason=0x%02X", reason))
            finishActiveStream(reason: reason, unexpectedDisconnect: false)

        case .micOpenError(let code):
            let message = String(format: "遥控器打开麦克风失败 (0x%04X)", code)
            if isStreaming {
                if streamReceivedAnyAudio {
                    // Ignore keep-alive MIC_OPEN rejection while audio is actively flowing so active speech is not aborted.
                    KeyInterceptor.shared.log("[XiaomiBLE] 语音流进行中收到 \(message)，忽略以保持当前录音不断流")
                } else {
                    KeyInterceptor.shared.log("[XiaomiBLE] \(message)（尚未收到音频，中止当前流并恢复已连接状态）")
                    cancelStreamTimers()
                    isStreaming = false
                    streamReceivedAnyAudio = false
                    upsamplePreviousSample = nil
                    protocolHandler.endAudioStream()
                    if let caps = protocolHandler.capabilities, let codec = protocolHandler.codec {
                        updateState(.connected(name: connectedDeviceName, version: caps.version.description, sampleRate: codec.sampleRate))
                    }
                    emitStreamError(message)
                }
            } else {
                protocolHandler.endAudioStream()
                KeyInterceptor.shared.log("[XiaomiBLE] \(message)")
                emitStreamError(message)
            }

        case .unknown(let raw):
            if raw.first == 0x0B, let caps = ATVVProtocolStateMachine.parseCapabilities(raw) {
                handleCapabilitiesResponse(caps)
            }
        }
    }

    private func handleCapabilitiesResponse(_ caps: ATVVCapabilities) {
        do {
            try protocolHandler.acceptCapabilities(caps)
            cancelConnectTimer()
            cancelHandshakeTimer()
            cancelScanCycleResetTimer()
            reconnectAttempt = 0
            cycleSkippedPeripheralIDs.removeAll()
            if let verifiedUUID = peripheral?.identifier.uuidString,
               verifiedUUID != savedPeripheralUUID {
                savedPeripheralUUID = verifiedUUID
                emitPeripheralUUIDDiscovered(verifiedUUID)
            }
            let sampleRate = protocolHandler.codec?.sampleRate ?? 8_000
            updateConnectedPeripheralIdentityOnQueue()
            updateState(.connected(name: connectedDeviceName, version: caps.version.description, sampleRate: sampleRate))
            KeyInterceptor.shared.log(
                "[XiaomiBLE] ATVV 握手成功: device=\(connectedDeviceName), v\(caps.version.description), codec=\(protocolHandler.codec?.description ?? "?"), frameSize=\(caps.frameSize)"
            )
        } catch {
            KeyInterceptor.shared.log("[XiaomiBLE] ATVV 能力协商失败: \(error.localizedDescription)")
            emitStreamError(error.localizedDescription)
            if let p = peripheral {
                rejectPeripheralAsNonATVV(p, reason: error.localizedDescription)
            }
        }
    }

    private func handleAudioData(_ data: Data) {
        guard isStreaming else { return }
        let decodedSamples = protocolHandler.decodeAudioPacket(data)
        guard !decodedSamples.isEmpty else { return }

        let pcm16kSamples: [Int16]
        if protocolHandler.codec == .adpcm8k {
            pcm16kSamples = IMAADPCMDecoder.upsample8kTo16kStreaming(
                decodedSamples,
                previousSample: &upsamplePreviousSample
            )
        } else {
            pcm16kSamples = decodedSamples
        }

        let pcmData = ATVVProtocolStateMachine.pcm16LittleEndianData(from: pcm16kSamples)
        let level = ATVVProtocolStateMachine.normalizedRMSLevel(from: pcm16kSamples)
        streamReceivedAnyAudio = true
        resetStreamInactivityTimer(timeout: Self.audioInactivityTimeoutSeconds)
        emitPCMChunk(pcm16kMono: pcmData, level: level)
    }

    private func finishActiveStream(reason: UInt8, unexpectedDisconnect: Bool) {
        let hadAudio = streamReceivedAnyAudio
        cancelStreamTimers()
        isStreaming = false
        streamReceivedAnyAudio = false
        upsamplePreviousSample = nil
        protocolHandler.endAudioStream()

        if !unexpectedDisconnect,
           let caps = protocolHandler.capabilities,
           let codec = protocolHandler.codec {
            updateState(.connected(name: connectedDeviceName, version: caps.version.description, sampleRate: codec.sampleRate))
        }

        if unexpectedDisconnect && !hadAudio {
            emitStreamError("遥控器蓝牙连接意外断开，未收到语音数据")
        } else {
            emitStreamStop(reason: reason)
        }
    }
}

// MARK: - CBCentralManagerDelegate

extension XiaomiBLEAudioManager: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        handleCentralState(central.state, triggerDiscoveryIfIdle: true)
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        guard isEnabled, self.peripheral == nil else { return }
        guard !rejectedPeripheralIDs.contains(peripheral.identifier) else { return }
        guard !cycleSkippedPeripheralIDs.contains(peripheral.identifier) else { return }
        guard matchesXiaomiRemote(name: peripheral.name, advertisementData: advertisementData) else { return }
        KeyInterceptor.shared.log(
            "[XiaomiBLE] 扫描发现候选遥控器: \(normalizedRemoteName(peripheral.name)), RSSI=\(RSSI)"
        )
        connect(to: peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard isEnabled, peripheral === self.peripheral else { return }
        cancelConnectTimer()
        connectedDeviceName = normalizedRemoteName(peripheral.name)
        updateConnectedPeripheralIdentityOnQueue()
        KeyInterceptor.shared.log("[XiaomiBLE] BLE 已连接: \(connectedDeviceName)，开始发现 ATVV 与电池服务")
        startHandshakeTimer()
        peripheral.discoverServices([Self.atvvServiceCBUUID, Self.batteryServiceCBUUID])
    }

    func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        guard peripheral === self.peripheral else { return }
        cancelConnectTimer()
        cancelHandshakeTimer()
        cycleSkippedPeripheralIDs.insert(peripheral.identifier)
        KeyInterceptor.shared.log("[XiaomiBLE] 连接失败: \(error?.localizedDescription ?? "unknown")")
        clearPeripheralSession()
        if isEnabled {
            if central.state == .poweredOn {
                discoverAndConnect()
            } else {
                handleCentralState(central.state, triggerDiscoveryIfIdle: false)
            }
        } else {
            updateState(.disabled)
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        guard peripheral === self.peripheral else { return }
        cancelConnectTimer()
        cancelHandshakeTimer()
        let wasStreaming = isStreaming
        if wasStreaming {
            KeyInterceptor.shared.log("[XiaomiBLE] 录音中意外断连: \(error?.localizedDescription ?? "ok")")
            finishActiveStream(reason: 0xFF, unexpectedDisconnect: true)
        } else {
            KeyInterceptor.shared.log("[XiaomiBLE] 连接已断开: \(error?.localizedDescription ?? "ok")")
        }

        clearPeripheralSession()
        if isEnabled {
            if central.state == .poweredOn {
                updateState(.scanning)
                scheduleReconnect()
            } else {
                handleCentralState(central.state, triggerDiscoveryIfIdle: false)
            }
        } else {
            updateState(.disabled)
        }
    }
}

// MARK: - CBPeripheralDelegate

extension XiaomiBLEAudioManager: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard isEnabled, peripheral === self.peripheral else { return }
        if let error {
            KeyInterceptor.shared.log("[XiaomiBLE] 发现服务失败: \(error.localizedDescription)")
            central?.cancelPeripheralConnection(peripheral)
            return
        }

        guard let atvvService = peripheral.services?.first(where: { $0.uuid == Self.atvvServiceCBUUID }) else {
            rejectPeripheralAsNonATVV(peripheral, reason: "设备未暴露 ATVV 服务")
            return
        }

        peripheral.discoverCharacteristics(
            [Self.atvvTXCBUUID, Self.atvvRXCBUUID, Self.atvvControlCBUUID],
            for: atvvService
        )

        if let batteryService = peripheral.services?.first(where: { $0.uuid == Self.batteryServiceCBUUID }) {
            peripheral.discoverCharacteristics([Self.batteryLevelCBUUID], for: batteryService)
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        guard isEnabled, peripheral === self.peripheral else { return }

        if service.uuid == Self.batteryServiceCBUUID {
            if let error {
                KeyInterceptor.shared.log("[XiaomiBLE] 发现电池服务特征失败（不影响语音直连）: \(error.localizedDescription)")
                return
            }
            guard let batteryChar = service.characteristics?.first(where: { $0.uuid == Self.batteryLevelCBUUID }) else {
                return
            }
            batteryLevelChar = batteryChar
            peripheral.readValue(for: batteryChar)
            if batteryChar.properties.contains(.notify) && !batteryChar.isNotifying {
                peripheral.setNotifyValue(true, for: batteryChar)
            }
            return
        }

        guard service.uuid == Self.atvvServiceCBUUID else { return }
        if let error {
            KeyInterceptor.shared.log("[XiaomiBLE] 发现 ATVV 特征失败: \(error.localizedDescription)")
            central?.cancelPeripheralConnection(peripheral)
            return
        }

        guard let characteristics = service.characteristics else { return }
        for char in characteristics {
            switch char.uuid {
            case Self.atvvTXCBUUID:
                txChar = char
            case Self.atvvRXCBUUID:
                rxChar = char
                if char.isNotifying {
                    rxNotifying = true
                } else {
                    peripheral.setNotifyValue(true, for: char)
                }
            case Self.atvvControlCBUUID:
                controlChar = char
                if char.isNotifying {
                    controlNotifying = true
                } else {
                    peripheral.setNotifyValue(true, for: char)
                }
            default:
                break
            }
        }

        guard txChar != nil, rxChar != nil, controlChar != nil else {
            rejectPeripheralAsNonATVV(peripheral, reason: "ATVV 特征不完整")
            return
        }

        sendGetCapabilitiesIfReady()
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard isEnabled, peripheral === self.peripheral else { return }
        if characteristic.uuid == Self.batteryLevelCBUUID {
            if let error {
                KeyInterceptor.shared.log("[XiaomiBLE] 订阅电池电量通知失败（不影响语音直连）: \(error.localizedDescription)")
            }
            return
        }
        if let error {
            KeyInterceptor.shared.log("[XiaomiBLE] 订阅特征 \(characteristic.uuid.uuidString) 失败: \(error.localizedDescription)")
            central?.cancelPeripheralConnection(peripheral)
            return
        }

        switch characteristic.uuid {
        case Self.atvvRXCBUUID:
            rxNotifying = characteristic.isNotifying
        case Self.atvvControlCBUUID:
            controlNotifying = characteristic.isNotifying
        default:
            break
        }

        sendGetCapabilitiesIfReady()
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard isEnabled, peripheral === self.peripheral else { return }
        if let error {
            if characteristic.uuid == Self.batteryLevelCBUUID {
                KeyInterceptor.shared.log("[XiaomiBLE] 读取电池电量失败（不影响语音直连）: \(error.localizedDescription)")
            } else {
                KeyInterceptor.shared.log("[XiaomiBLE] 读取特征通知失败: \(error.localizedDescription)")
            }
            return
        }
        guard let data = characteristic.value else { return }

        switch characteristic.uuid {
        case Self.atvvControlCBUUID:
            handleControlData(data)
        case Self.atvvRXCBUUID:
            handleAudioData(data)
        case Self.batteryLevelCBUUID:
            if let percent = XiaomiBLEBatteryParser.parseBatteryLevel(data),
               updateGattBatteryPercent(percent) {
                KeyInterceptor.shared.log("[XiaomiBLE] 读取到遥控器电量 (GATT): \(percent)%")
            }
        default:
            break
        }
    }
}
