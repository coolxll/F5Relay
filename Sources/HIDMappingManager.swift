import Foundation

struct KeyMapping: Equatable, Hashable {
    let src: UInt64
    let dst: UInt64
}

struct HIDDeviceSnapshot {
    let registryID: UInt64
    let vendorID: UInt32
    let productID: UInt32
    let productName: String
    let mappingsResult: Result<[KeyMapping], Error>

    init(
        registryID: UInt64,
        vendorID: UInt32 = 0,
        productID: UInt32 = 0,
        productName: String,
        mappingsResult: Result<[KeyMapping], Error>
    ) {
        self.registryID = registryID
        self.vendorID = vendorID
        self.productID = productID
        self.productName = productName
        self.mappingsResult = mappingsResult
    }
}

protocol HIDServiceBackend {
    func enumerateTargetDevices() -> Result<[HIDDeviceSnapshot], Error>
    func setMappings(forRegistryID registryID: UInt64, mappings: [KeyMapping]) -> Result<Void, Error>
}

struct IOKitHIDServiceBackend: HIDServiceBackend {
    func enumerateTargetDevices() -> Result<[HIDDeviceSnapshot], Error> {
        var nsError: NSError?
        guard let rawDevices = F5RelayCopyTargetHIDDevices(&nsError) else {
            let err = nsError ?? NSError(
                domain: "HIDMappingManager",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "IOKit 枚举 HID 设备失败"]
            )
            return .failure(err)
        }

        let snapshots: [HIDDeviceSnapshot] = rawDevices.map { dev in
            if !dev.isValid {
                let err = NSError(
                    domain: "HIDMappingManager",
                    code: -2,
                    userInfo: [NSLocalizedDescriptionKey: dev.errorMessage ?? "设备 UserKeyMapping 解析失败"]
                )
                return HIDDeviceSnapshot(
                    registryID: dev.registryID,
                    vendorID: dev.vendorID,
                    productID: dev.productID,
                    productName: dev.productName,
                    mappingsResult: .failure(err)
                )
            }

            let pairs: [KeyMapping] = dev.mappings.compactMap { entry in
                guard let src = entry["src"]?.uint64Value,
                      let dst = entry["dst"]?.uint64Value else {
                    return nil
                }
                return KeyMapping(src: src, dst: dst)
            }
            return HIDDeviceSnapshot(
                registryID: dev.registryID,
                vendorID: dev.vendorID,
                productID: dev.productID,
                productName: dev.productName,
                mappingsResult: .success(pairs)
            )
        }

        return .success(snapshots)
    }

    func setMappings(forRegistryID registryID: UInt64, mappings: [KeyMapping]) -> Result<Void, Error> {
        let payload: [[String: NSNumber]] = mappings.map { [
            "src": NSNumber(value: $0.src),
            "dst": NSNumber(value: $0.dst)
        ]}

        var nsError: NSError?
        if F5RelaySetHIDDeviceMappings(registryID, payload, &nsError) {
            return .success(())
        }
        let err = nsError ?? NSError(
            domain: "HIDMappingManager",
            code: -3,
            userInfo: [NSLocalizedDescriptionKey: "写入设备 0x\(String(registryID, radix: 16)) 的 HID 映射失败"]
        )
        return .failure(err)
    }
}

enum HIDMappingManager {
    static let micSrc: UInt64 = 51539607759   // 0xC000000CF: Voice Command (物理麦克风键)
    static let f13Dst: UInt64 = 30064771176  // 0x700000068: F13

    enum DesiredState {
        case applied
        case removed
    }

    /// 按设备 RegistryID 追踪的独立所有权状态
    enum DeviceOwnership: Equatable {
        /// 由 F5Relay 写入或接管（保存该设备原有的麦克风映射以便退出还原）
        case ownedBySelf(originalMicDst: UInt64?)
        /// F5Relay 接管前该设备已存在 Mic->F13 映射（只读复用，退出/禁用时绝不删除）
        case preexistingF13
        /// 该设备被用户或第三方工具修改了麦克风映射，主动让出所有权且不再覆盖
        case externalOverride
    }

    // 所有权追踪与后端实例（均在 hidQueue 串行队列或同步测试入口内修改）
    private static var backend: HIDServiceBackend = IOKitHIDServiceBackend()
    private static var deviceOwnership: [UInt64: DeviceOwnership] = [:]
    private static var loggedExternalOverrideDevices: Set<UInt64> = []
    private static var loggedPreexistingDevices: Set<UInt64> = []

    // 目标期望状态与代数（受 stateLock 保护）
    private static var desiredState: DesiredState = .removed
    private static var currentGeneration: UInt64 = 0
    private static var isApplyInFlight: Bool = false
    private static var isTerminated: Bool = false
    private static var _shouldSkipDevicePredicate: ((UInt32, UInt32) -> Bool)? = nil
    private static let stateLock = NSLock()

    /// 通用插件设备认领过滤谓词：当插件声明接管某 `(vendorID, productID)` 时返回 `true`，
    /// HIDMappingManager 立即跳过该设备并释放旧有所有权，避免与插件争抢同一设备的 UserKeyMapping
    static var shouldSkipDevicePredicate: ((_ vendorID: UInt32, _ productID: UInt32) -> Bool)? {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _shouldSkipDevicePredicate
        }
        set {
            stateLock.lock()
            _shouldSkipDevicePredicate = newValue
            stateLock.unlock()
        }
    }

    private static func shouldSkipDevice(_ device: HIDDeviceSnapshot, predicate: ((UInt32, UInt32) -> Bool)?) -> Bool {
        predicate?(device.vendorID, device.productID) ?? false
    }

    // 专属串行后台队列，与输入插件共用，串行化所有 IOKit UserKeyMapping 读写以杜绝跨队列竞态
    static let sharedHIDQueue = DispatchQueue(label: "com.lynn.F5Relay.hidQueue", qos: .utility)
    private static var hidQueue: DispatchQueue { sharedHIDQueue }

    // 独立微秒级短锁，主线程读取绝无阻塞
    private static var _isMappingActiveCached: Bool = false
    private static let cacheLock = NSLock()
    static var isMappingActiveCached: Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return _isMappingActiveCached
    }

    // 枚举/解析失败日志节流（首次、消息变更或每 60s 记录一次）
    private static let readFailureLogThrottleSeconds: TimeInterval = 60.0
    private static let logThrottleLock = NSLock()
    private static var lastReadFailureMessage: String? = nil
    private static var lastReadFailureLogUptime: TimeInterval? = nil
    private static var suppressedReadFailureCount: Int = 0

    private static func setCachedActive(_ active: Bool) {
        cacheLock.lock()
        _isMappingActiveCached = active
        cacheLock.unlock()
    }

    private static func resetReadFailureLogThrottle() {
        logThrottleLock.lock()
        lastReadFailureMessage = nil
        lastReadFailureLogUptime = nil
        suppressedReadFailureCount = 0
        logThrottleLock.unlock()
    }

    private static func logThrottledReadFailure(_ error: Error) {
        let message = error.localizedDescription
        let now = ProcessInfo.processInfo.systemUptime

        logThrottleLock.lock()
        let shouldLog: Bool
        var suppressed = 0
        if lastReadFailureMessage == nil || lastReadFailureMessage != message {
            shouldLog = true
            suppressed = suppressedReadFailureCount
            suppressedReadFailureCount = 0
        } else if let lastTime = lastReadFailureLogUptime, (now - lastTime) >= readFailureLogThrottleSeconds {
            shouldLog = true
            suppressed = suppressedReadFailureCount
            suppressedReadFailureCount = 0
        } else {
            shouldLog = false
            suppressedReadFailureCount += 1
        }

        if shouldLog {
            lastReadFailureMessage = message
            lastReadFailureLogUptime = now
        }
        logThrottleLock.unlock()

        if shouldLog {
            let suffix = suppressed > 0 ? " (已抑制 \(suppressed) 次相同错误)" : ""
            KeyInterceptor.shared.log("[HIDMappingManager] 读取 HID 设备映射失败，放弃写入以防破坏配置: \(message)\(suffix)")
        }
    }

    private static func hexID(_ id: UInt64) -> String {
        "0x\(String(id, radix: 16))"
    }

    // MARK: - 单元测试注入与状态复位钩子

    static func resetForTesting(backend newBackend: HIDServiceBackend = IOKitHIDServiceBackend()) {
        stateLock.lock()
        desiredState = .applied
        currentGeneration = 0
        isApplyInFlight = false
        isTerminated = false
        _shouldSkipDevicePredicate = nil
        stateLock.unlock()

        backend = newBackend
        deviceOwnership.removeAll()
        loggedExternalOverrideDevices.removeAll()
        loggedPreexistingDevices.removeAll()
        setCachedActive(false)
        resetReadFailureLogThrottle()
    }

    static func ownershipSnapshotForTesting() -> [UInt64: DeviceOwnership] {
        deviceOwnership
    }

    /// 用户主动重新启用时重置所有设备的外部覆盖标记
    static func resetExternalOverride() {
        hidQueue.async {
            for (regID, ownership) in deviceOwnership where ownership == .externalOverride {
                deviceOwnership.removeValue(forKey: regID)
            }
            loggedExternalOverrideDevices.removeAll()
        }
    }

    /// 主动在共享串行队列上释放已被插件认领设备（命中 `shouldSkipDevicePredicate`）的麦克风映射所有权（不受 isApplyInFlight 去重阻塞）
    static func releaseDevicesMatchingPredicateAsync(completion: ((Bool) -> Void)? = nil) {
        hidQueue.async {
            let ok = releaseDevicesMatchingPredicateSyncInternal()
            if let completion = completion {
                DispatchQueue.main.async {
                    completion(ok)
                }
            }
        }
    }

    @discardableResult
    static func releaseDevicesMatchingPredicateSyncInternal() -> Bool {
        let predicate = shouldSkipDevicePredicate
        guard let predicate else { return true }

        let ownedDevices: [(registryID: UInt64, originalMicDst: UInt64?)] = deviceOwnership.compactMap { key, value in
            if case .ownedBySelf(let orig) = value {
                return (key, orig)
            }
            return nil
        }

        guard !ownedDevices.isEmpty else {
            return true
        }

        let enumResult = backend.enumerateTargetDevices()
        guard case .success(let devices) = enumResult else {
            if case .failure(let error) = enumResult {
                logThrottledReadFailure(error)
            }
            return false
        }

        let claimedByID = Dictionary(
            uniqueKeysWithValues: devices
                .filter { predicate($0.vendorID, $0.productID) }
                .map { ($0.registryID, $0) }
        )
        var allSucceeded = true

        for (regID, originalMicDst) in ownedDevices {
            guard let device = claimedByID[regID] else { continue }
            switch device.mappingsResult {
            case .failure(let parseErr):
                allSucceeded = false
                logThrottledReadFailure(parseErr)
            case .success(var current):
                if let micRule = current.first(where: { $0.src == micSrc }), micRule.dst == f13Dst {
                    current.removeAll { $0.src == micSrc && $0.dst == f13Dst }
                    if let orig = originalMicDst {
                        current.append(KeyMapping(src: micSrc, dst: orig))
                    }
                    switch backend.setMappings(forRegistryID: regID, mappings: current) {
                    case .success:
                        deviceOwnership.removeValue(forKey: regID)
                        loggedExternalOverrideDevices.remove(regID)
                        loggedPreexistingDevices.remove(regID)
                        KeyInterceptor.shared.log(
                            "[HIDMappingManager] 插件已认领设备 \(device.productName) (\(hexID(regID)))，已释放默认麦克风映射所有权"
                        )
                    case .failure(let writeErr):
                        allSucceeded = false
                        KeyInterceptor.shared.log(
                            "[HIDMappingManager] 释放插件认领设备 \(device.productName) (\(hexID(regID))) 映射所有权失败: \(writeErr.localizedDescription)"
                        )
                    }
                } else {
                    deviceOwnership.removeValue(forKey: regID)
                    loggedExternalOverrideDevices.remove(regID)
                    loggedPreexistingDevices.remove(regID)
                }
            }
        }
        return allSucceeded
    }

    /// 同步检查当前是否有至少一个目标 HID 设备启用了 Mic->F13 映射，并更新缓存
    static func isMappingActive() -> Bool {
        let predicate = shouldSkipDevicePredicate
        switch backend.enumerateTargetDevices() {
        case .success(let devices):
            let active = devices.contains { dev in
                if shouldSkipDevice(dev, predicate: predicate) {
                    return false
                }
                guard case .success(let mappings) = dev.mappingsResult else { return false }
                return mappings.contains { $0.src == micSrc && $0.dst == f13Dst }
            }
            setCachedActive(active)
            return active
        case .failure:
            setCachedActive(false)
            return false
        }
    }

    /// 异步核验映射状态
    static func checkMappingAsync(completion: ((Bool) -> Void)? = nil) {
        hidQueue.async {
            let active = isMappingActive()
            if let completion = completion {
                DispatchQueue.main.async {
                    completion(active)
                }
            }
        }
    }

    /// 按设备 RegistryID 独立安全合并并应用映射：
    /// 1. 每台设备仅读写自身映射，绝不将设备 B 的其他改键规则泄露到设备 A
    /// 2. 既有外部 Mic->F13 记为 `.preexistingF13`，退出/禁用时绝不删除
    /// 3. 新接入键盘在下一轮调谐时自动映射，已接管设备若被外部改写则仅让出该设备所有权
    @discardableResult
    static func applyMapping(expectedGen: UInt64? = nil) -> Bool {
        stateLock.lock()
        let isStaleAtStart = isTerminated || (expectedGen != nil && expectedGen != currentGeneration) || (desiredState != .applied)
        stateLock.unlock()
        guard !isStaleAtStart else { return false }

        let enumResult = backend.enumerateTargetDevices()
        guard case .success(let devices) = enumResult else {
            if case .failure(let error) = enumResult {
                setCachedActive(false)
                logThrottledReadFailure(error)
            }
            return false
        }
        resetReadFailureLogThrottle()

        if let gen = expectedGen {
            stateLock.lock()
            let isStaleAfterRead = isTerminated || (gen != currentGeneration) || (desiredState != .applied)
            stateLock.unlock()
            guard !isStaleAfterRead else {
                KeyInterceptor.shared.log("[HIDMappingManager] 枚举后检测到目标状态已变更，放弃写入")
                return false
            }
        }

        let skipPredicate = shouldSkipDevicePredicate
        let attachedIDs = Set(devices.map(\.registryID))
        var anyActive = false
        var allSucceeded = true

        for device in devices {
            let regID = device.registryID

            if shouldSkipDevice(device, predicate: skipPredicate) {
                if case .ownedBySelf(let originalMicDst) = deviceOwnership[regID] {
                    switch device.mappingsResult {
                    case .failure(let parseErr):
                        allSucceeded = false
                        logThrottledReadFailure(parseErr)
                    case .success(var current):
                        if let micRule = current.first(where: { $0.src == micSrc }), micRule.dst == f13Dst {
                            current.removeAll { $0.src == micSrc && $0.dst == f13Dst }
                            if let orig = originalMicDst {
                                current.append(KeyMapping(src: micSrc, dst: orig))
                            }
                            switch backend.setMappings(forRegistryID: regID, mappings: current) {
                            case .success:
                                deviceOwnership.removeValue(forKey: regID)
                                loggedExternalOverrideDevices.remove(regID)
                                loggedPreexistingDevices.remove(regID)
                                KeyInterceptor.shared.log(
                                    "[HIDMappingManager] 插件已认领设备 \(device.productName) (\(hexID(regID)))，已释放默认麦克风映射所有权"
                                )
                            case .failure(let writeErr):
                                allSucceeded = false
                                KeyInterceptor.shared.log(
                                    "[HIDMappingManager] 释放插件认领设备 \(device.productName) (\(hexID(regID))) 映射所有权失败: \(writeErr.localizedDescription)"
                                )
                            }
                        } else {
                            deviceOwnership.removeValue(forKey: regID)
                            loggedExternalOverrideDevices.remove(regID)
                            loggedPreexistingDevices.remove(regID)
                        }
                    }
                } else {
                    deviceOwnership.removeValue(forKey: regID)
                    loggedExternalOverrideDevices.remove(regID)
                    loggedPreexistingDevices.remove(regID)
                }
                continue
            }

            switch device.mappingsResult {
            case .failure(let parseErr):
                allSucceeded = false
                logThrottledReadFailure(parseErr)
                continue

            case .success(var current):
                let existingMic = current.first(where: { $0.src == micSrc })
                let prevOwnership = deviceOwnership[regID]

                if let existing = existingMic, existing.dst == f13Dst {
                    anyActive = true
                    if prevOwnership == nil {
                        deviceOwnership[regID] = .preexistingF13
                        if !loggedPreexistingDevices.contains(regID) {
                            loggedPreexistingDevices.insert(regID)
                            KeyInterceptor.shared.log(
                                "[HIDMappingManager] 设备 \(device.productName) (\(hexID(regID))) 已存在既有 Mic->F13 映射，保持只读复用（退出时不删除）"
                            )
                        }
                    } else if prevOwnership == .externalOverride {
                        // 外部工具随后将其设回 F13：保持非自有状态，绝不在退出时删除
                        deviceOwnership[regID] = .preexistingF13
                    }
                    continue
                }

                if let existing = existingMic, existing.dst != f13Dst {
                    if case .ownedBySelf = prevOwnership {
                        deviceOwnership[regID] = .externalOverride
                        if !loggedExternalOverrideDevices.contains(regID) {
                            loggedExternalOverrideDevices.insert(regID)
                            KeyInterceptor.shared.log(
                                "[HIDMappingManager] 检测到设备 \(device.productName) (\(hexID(regID))) 的麦克风映射被外部修改为 \(existing.dst)，让出该设备所有权"
                            )
                        }
                        continue
                    }
                    if prevOwnership == .externalOverride {
                        continue
                    }

                    // 未接管设备原有其他麦克风映射：记录 originalMicDst 并仅替换该设备的 micSrc 条目
                    stateLock.lock()
                    let staleBeforeWrite = isTerminated || (expectedGen != nil && expectedGen != currentGeneration) || (desiredState != .applied)
                    stateLock.unlock()
                    guard !staleBeforeWrite else { return false }

                    current.removeAll { $0.src == micSrc }
                    current.append(KeyMapping(src: micSrc, dst: f13Dst))

                    switch backend.setMappings(forRegistryID: regID, mappings: current) {
                    case .success:
                        deviceOwnership[regID] = .ownedBySelf(originalMicDst: existing.dst)
                        anyActive = true
                        KeyInterceptor.shared.log(
                            "[HIDMappingManager] 已为设备 \(device.productName) (\(hexID(regID))) 写入麦克风映射（记录原目标: \(existing.dst)，设备规则数: \(current.count)）"
                        )
                    case .failure(let writeErr):
                        allSucceeded = false
                        KeyInterceptor.shared.log(
                            "[HIDMappingManager] 写入设备 \(device.productName) (\(hexID(regID))) 映射失败: \(writeErr.localizedDescription)"
                        )
                    }
                    continue
                }

                // 当前设备无任何 micSrc 规则
                if prevOwnership == .externalOverride {
                    continue
                }

                let preservedOriginalDst: UInt64?
                if case .ownedBySelf(let orig) = prevOwnership {
                    preservedOriginalDst = orig
                } else {
                    preservedOriginalDst = nil
                }

                stateLock.lock()
                let staleBeforeWrite = isTerminated || (expectedGen != nil && expectedGen != currentGeneration) || (desiredState != .applied)
                stateLock.unlock()
                guard !staleBeforeWrite else { return false }

                current.append(KeyMapping(src: micSrc, dst: f13Dst))

                switch backend.setMappings(forRegistryID: regID, mappings: current) {
                case .success:
                    deviceOwnership[regID] = .ownedBySelf(originalMicDst: preservedOriginalDst)
                    anyActive = true
                    KeyInterceptor.shared.log(
                        "[HIDMappingManager] 已为设备 \(device.productName) (\(hexID(regID))) 写入麦克风映射（设备规则数: \(current.count)）"
                    )
                case .failure(let writeErr):
                    allSucceeded = false
                    KeyInterceptor.shared.log(
                        "[HIDMappingManager] 写入设备 \(device.productName) (\(hexID(regID))) 映射失败: \(writeErr.localizedDescription)"
                    )
                }
            }
        }

        // 清理已拔出设备的陈旧记录
        for staleID in deviceOwnership.keys where !attachedIDs.contains(staleID) {
            deviceOwnership.removeValue(forKey: staleID)
            loggedExternalOverrideDevices.remove(staleID)
            loggedPreexistingDevices.remove(staleID)
        }

        setCachedActive(anyActive)

        // 写入后检查：若写入期间目标状态变更为 removed，立即补偿撤销
        stateLock.lock()
        let shouldRollback = isTerminated || (desiredState == .removed)
        stateLock.unlock()
        if shouldRollback {
            KeyInterceptor.shared.log("[HIDMappingManager] 写入完成后发现目标状态已变更为 removed，立即执行撤销补偿")
            _ = removeMapping()
            return false
        }

        return allSucceeded
    }

    /// 带 Generation 代数防竞争与在途去重的异步应用映射，所有回调统一派发主队列
    static func applyMappingAsync(completion: ((Bool) -> Void)? = nil) {
        stateLock.lock()
        guard !isTerminated else {
            stateLock.unlock()
            if let completion = completion {
                DispatchQueue.main.async { completion(false) }
            }
            return
        }

        if desiredState == .applied && isApplyInFlight {
            stateLock.unlock()
            if let completion = completion {
                let cached = isMappingActiveCached
                DispatchQueue.main.async { completion(cached) }
            }
            return
        }

        if desiredState != .applied {
            currentGeneration &+= 1
            desiredState = .applied
        }
        let gen = currentGeneration
        isApplyInFlight = true
        stateLock.unlock()

        hidQueue.async {
            defer {
                stateLock.lock()
                if gen == currentGeneration {
                    isApplyInFlight = false
                }
                stateLock.unlock()
            }

            stateLock.lock()
            let isStale = (gen != currentGeneration) || isTerminated || (desiredState != .applied)
            stateLock.unlock()
            guard !isStale else {
                if let completion = completion {
                    DispatchQueue.main.async { completion(false) }
                }
                return
            }

            let success = applyMapping(expectedGen: gen)
            if let completion = completion {
                DispatchQueue.main.async {
                    completion(success)
                }
            }
        }
    }

    /// 按设备 RegistryID 精准还原映射：
    /// 1. 仅还原 `.ownedBySelf` 设备，绝不触碰 `.preexistingF13` 或 `.externalOverride` 设备
    /// 2. 仅修改该设备自身的 `micSrc -> f13Dst` 规则并保留其全部其他规则
    @discardableResult
    static func removeMapping(expectedGen: UInt64? = nil) -> Bool {
        let ownedDevices: [(registryID: UInt64, originalMicDst: UInt64?)] = deviceOwnership.compactMap { key, value in
            if case .ownedBySelf(let orig) = value {
                return (key, orig)
            }
            return nil
        }

        guard !ownedDevices.isEmpty else {
            setCachedActive(false)
            return true
        }

        let enumResult = backend.enumerateTargetDevices()
        guard case .success(let devices) = enumResult else {
            if case .failure(let error) = enumResult {
                KeyInterceptor.shared.log("[HIDMappingManager] 枚举 HID 设备失败，放弃清理以防破坏其他规则: \(error.localizedDescription)")
            }
            return false
        }

        if let gen = expectedGen {
            stateLock.lock()
            let isStaleAfterRead = isTerminated ? false : ((gen != currentGeneration) || (desiredState != .removed))
            stateLock.unlock()
            guard !isStaleAfterRead else {
                KeyInterceptor.shared.log("[HIDMappingManager] 撤销读取后检测到新代数，放弃提交撤销")
                return false
            }
        }

        let attachedByID = Dictionary(uniqueKeysWithValues: devices.map { ($0.registryID, $0) })
        var allSucceeded = true

        for (regID, originalMicDst) in ownedDevices {
            guard let device = attachedByID[regID] else {
                deviceOwnership.removeValue(forKey: regID)
                continue
            }

            switch device.mappingsResult {
            case .failure(let parseErr):
                allSucceeded = false
                KeyInterceptor.shared.log(
                    "[HIDMappingManager] 设备 \(device.productName) (\(hexID(regID))) 映射解析失败，跳过撤销: \(parseErr.localizedDescription)"
                )
            case .success(var current):
                if let micRule = current.first(where: { $0.src == micSrc }) {
                    if micRule.dst == f13Dst {
                        current.removeAll { $0.src == micSrc && $0.dst == f13Dst }
                        if let orig = originalMicDst {
                            current.append(KeyMapping(src: micSrc, dst: orig))
                        }

                        switch backend.setMappings(forRegistryID: regID, mappings: current) {
                        case .success:
                            deviceOwnership.removeValue(forKey: regID)
                            let origMsg = originalMicDst.map { "，已复原原目标 \($0)" } ?? ""
                            KeyInterceptor.shared.log(
                                "[HIDMappingManager] 已释放设备 \(device.productName) (\(hexID(regID))) 映射所有权\(origMsg)，保留其他规则数: \(current.count)"
                            )
                        case .failure(let writeErr):
                            allSucceeded = false
                            KeyInterceptor.shared.log(
                                "[HIDMappingManager] 还原设备 \(device.productName) (\(hexID(regID))) 映射失败: \(writeErr.localizedDescription)"
                            )
                        }
                    } else {
                        // 已被外部修改为其他目标，尊重外部设置
                        KeyInterceptor.shared.log(
                            "[HIDMappingManager] 设备 \(device.productName) (\(hexID(regID))) 当前麦克风映射已为外部设置 \(micRule.dst)，退出时不予覆盖"
                        )
                        deviceOwnership.removeValue(forKey: regID)
                    }
                } else {
                    // 外部已清空，尊重外部状态
                    deviceOwnership.removeValue(forKey: regID)
                }
            }
        }

        let remainingPreexisting = devices.contains { dev in
            guard deviceOwnership[dev.registryID] == .preexistingF13,
                  case .success(let list) = dev.mappingsResult else { return false }
            return list.contains { $0.src == micSrc && $0.dst == f13Dst }
        }
        setCachedActive(remainingPreexisting)

        return allSucceeded
    }

    /// 带 Generation 代数防竞争的异步撤销映射，所有回调统一派发主队列
    static func removeMappingAsync(completion: ((Bool) -> Void)? = nil) {
        stateLock.lock()
        if desiredState != .removed {
            currentGeneration &+= 1
            desiredState = .removed
            isApplyInFlight = false
        }
        let gen = currentGeneration
        stateLock.unlock()

        hidQueue.async {
            stateLock.lock()
            let isStale = (gen != currentGeneration) || (isTerminated ? false : (desiredState != .removed))
            stateLock.unlock()
            guard !isStale else {
                if let completion = completion {
                    DispatchQueue.main.async { completion(false) }
                }
                return
            }

            let success = removeMapping(expectedGen: gen)
            if let completion = completion {
                DispatchQueue.main.async {
                    completion(success)
                }
            }
        }
    }

    /// 应用终止时的排空与恢复：
    /// 递增代数并标记终止，使全部排队中的异步任务失效，并在 hidQueue 中同步完成恢复
    @discardableResult
    static func terminateAndRestoreSync() -> Bool {
        stateLock.lock()
        currentGeneration &+= 1
        isTerminated = true
        desiredState = .removed
        isApplyInFlight = false
        stateLock.unlock()

        var success = false
        hidQueue.sync {
            success = removeMapping()
        }
        return success
    }
}
