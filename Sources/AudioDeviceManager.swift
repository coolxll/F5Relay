import Foundation
import AVFoundation
import CoreAudio
import AudioToolbox

struct AudioInputDeviceInfo: Equatable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let transportType: UInt32
    let inputChannels: Int
    let isDefaultInput: Bool
}

enum AudioInputSelection: Equatable {
    case systemDefault(avoidingIdentifiers: [String])
    case strictDevice(identifier: String, displayName: String?)
}

enum AudioDeviceManager {
    /// 纯 CoreAudio 枚举当前系统中具备输入声道（inputChannels > 0）的音频输入设备，并标记当前系统默认输入设备。
    static func listInputDevices() -> [AudioInputDeviceInfo] {
        let defaultID = defaultInputDeviceID()

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize
        )
        guard sizeStatus == noErr, dataSize > 0 else {
            return []
        }

        let deviceCount = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        guard deviceCount > 0 else {
            return []
        }

        var deviceIDs = Array(repeating: AudioDeviceID(kAudioObjectUnknown), count: deviceCount)
        let listStatus = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceIDs
        )
        guard listStatus == noErr else {
            return []
        }

        var results: [AudioInputDeviceInfo] = []
        results.reserveCapacity(deviceCount)

        for deviceID in deviceIDs where deviceID != AudioDeviceID(kAudioObjectUnknown) {
            let channels = inputChannelCount(deviceID: deviceID)
            guard channels > 0 else { continue }

            let uid = stringProperty(deviceID: deviceID, selector: kAudioDevicePropertyDeviceUID) ?? ""
            let name = stringProperty(deviceID: deviceID, selector: kAudioObjectPropertyName)
                ?? stringProperty(deviceID: deviceID, selector: kAudioDevicePropertyDeviceNameCFString)
                ?? "AudioDevice(\(deviceID))"
            let transport = transportType(deviceID: deviceID)
            let isDefault = (defaultID != AudioDeviceID(kAudioObjectUnknown) && deviceID == defaultID)

            results.append(
                AudioInputDeviceInfo(
                    id: deviceID,
                    uid: uid,
                    name: name,
                    transportType: transport,
                    inputChannels: channels,
                    isDefaultInput: isDefault
                )
            )
        }

        return results
    }

    /// 纯内存设备匹配辅助函数（便于单元测试）：先精确匹配去空白后的 UID，再忽略大小写匹配去空白后的设备名。
    static func findInputDevice(
        matching identifier: String,
        in devices: [AudioInputDeviceInfo]
    ) -> AudioInputDeviceInfo? {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let exactUIDMatch = devices.first(where: {
            $0.uid.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed
        }) {
            return exactUIDMatch
        }

        return devices.first(where: {
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(trimmed) == .orderedSame
        })
    }

    static func findInputDevice(matching identifier: String) -> AudioInputDeviceInfo? {
        findInputDevice(matching: identifier, in: listInputDevices())
    }

    /// 纯决策函数（便于单元测试）：根据输入策略决定是否需要显式绑定特定 CoreAudio 设备。
    /// - `.strictDevice`: 严格匹配目标设备，未找到直接失败，绝不静默回退至默认麦克风。
    /// - `.systemDefault(avoidingIdentifiers)`: 仅当系统当前默认输入命中避让名单时，优先选择非虚拟的物理/内置麦克风作为显式绑定目标；否则返回 `.success(nil)` 使用系统默认。
    static func resolveDevice(
        for selection: AudioInputSelection,
        in devices: [AudioInputDeviceInfo]
    ) -> Result<AudioInputDeviceInfo?, AudioRecorderError> {
        switch selection {
        case .strictDevice(let identifier, _):
            let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return .failure(.targetInputDeviceUnavailable(identifier))
            }
            guard let matched = findInputDevice(matching: trimmed, in: devices) else {
                return .failure(.targetInputDeviceUnavailable(trimmed))
            }
            return .success(matched)

        case .systemDefault(let avoidingIdentifiers):
            let cleanedAvoid = avoidingIdentifiers
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard !cleanedAvoid.isEmpty else {
                return .success(nil)
            }

            guard let defaultDevice = devices.first(where: { $0.isDefaultInput }) else {
                return .success(nil)
            }

            guard matchesAnyIdentifier(defaultDevice, identifiers: cleanedAvoid) else {
                return .success(nil)
            }

            let candidates = devices.filter { device in
                device.inputChannels > 0 && !matchesAnyIdentifier(device, identifiers: cleanedAvoid)
            }
            guard !candidates.isEmpty else {
                return .success(nil)
            }

            var bestCandidate = candidates[0]
            var bestScore = fallbackPriorityScore(for: bestCandidate.transportType)
            for candidate in candidates.dropFirst() {
                let score = fallbackPriorityScore(for: candidate.transportType)
                if score > bestScore {
                    bestCandidate = candidate
                    bestScore = score
                }
            }
            return .success(bestCandidate)
        }
    }

    /// 仅对单个 AVAudioEngine 实例的输入 AudioUnit 绑定目标设备，绝不修改 macOS 系统默认输入设备。
    static func bindInputDevice(_ deviceID: AudioDeviceID, to engine: AVAudioEngine) -> OSStatus {
        let inputNode = engine.inputNode
        guard let audioUnit = inputNode.audioUnit else {
            return OSStatus(kAudioUnitErr_Uninitialized)
        }
        var devID = deviceID
        return AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &devID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
    }

    /// 读取单个 AVAudioEngine 实例输入 AudioUnit 当前实际绑定的 CoreAudio 设备 ID。
    static func currentBoundInputDeviceID(for engine: AVAudioEngine) -> AudioDeviceID {
        let inputNode = engine.inputNode
        guard let audioUnit = inputNode.audioUnit else {
            return AudioDeviceID(kAudioObjectUnknown)
        }
        var devID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioUnitGetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &devID,
            &size
        )
        return status == noErr ? devID : AudioDeviceID(kAudioObjectUnknown)
    }

    /// 注册系统音频设备列表变更（kAudioHardwarePropertyDevices）监听；返回可用于移除的 listener block。
    static func addDeviceListChangeListener(
        on queue: DispatchQueue,
        handler: @escaping () -> Void
    ) -> AudioObjectPropertyListenerBlock? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            handler()
        }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            queue,
            block
        )
        return status == noErr ? block : nil
    }

    /// 移除此前注册的系统音频设备列表变更监听。
    static func removeDeviceListChangeListener(
        _ block: @escaping AudioObjectPropertyListenerBlock,
        on queue: DispatchQueue
    ) {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        _ = AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            queue,
            block
        )
    }

    // MARK: - Private Helpers

    private static func matchesAnyIdentifier(
        _ device: AudioInputDeviceInfo,
        identifiers: [String]
    ) -> Bool {
        let deviceUID = device.uid.trimmingCharacters(in: .whitespacesAndNewlines)
        let deviceName = device.name.trimmingCharacters(in: .whitespacesAndNewlines)
        for identifier in identifiers {
            if !deviceUID.isEmpty && deviceUID == identifier {
                return true
            }
            if !deviceName.isEmpty && deviceName.caseInsensitiveCompare(identifier) == .orderedSame {
                return true
            }
        }
        return false
    }

    private static func fallbackPriorityScore(for transportType: UInt32) -> Int {
        switch transportType {
        case kAudioDeviceTransportTypeBluetooth,
             kAudioDeviceTransportTypeBluetoothLE,
             kAudioDeviceTransportTypeUSB,
             kAudioDeviceTransportTypeThunderbolt,
             kAudioDeviceTransportTypeFireWire,
             kAudioDeviceTransportTypePCI:
            return 4
        case kAudioDeviceTransportTypeBuiltIn:
            return 3
        case kAudioDeviceTransportTypeAggregate,
             kAudioDeviceTransportTypeAutoAggregate:
            return 1
        case kAudioDeviceTransportTypeVirtual:
            return 0
        default:
            return 2
        }
    }

    private static func defaultInputDeviceID() -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        return status == noErr ? deviceID : AudioDeviceID(kAudioObjectUnknown)
    }

    private static func inputChannelCount(deviceID: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize)
        guard sizeStatus == noErr, dataSize >= UInt32(MemoryLayout<AudioBufferList>.size) else {
            return 0
        }

        let rawBuffer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawBuffer.deallocate() }

        let dataStatus = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, rawBuffer)
        guard dataStatus == noErr else {
            return 0
        }

        let bufferListPtr = rawBuffer.assumingMemoryBound(to: AudioBufferList.self)
        let buffers = UnsafeMutableAudioBufferListPointer(bufferListPtr)
        var channels = 0
        for buffer in buffers {
            channels += Int(buffer.mNumberChannels)
        }
        return channels
    }

    private static func transportType(deviceID: AudioDeviceID) -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else {
            return kAudioDeviceTransportTypeUnknown
        }
        var transport: UInt32 = kAudioDeviceTransportTypeUnknown
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &transport)
        return status == noErr ? transport : kAudioDeviceTransportTypeUnknown
    }

    private static func stringProperty(
        deviceID: AudioDeviceID,
        selector: AudioObjectPropertySelector
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else {
            return nil
        }
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &cfStr) { ptr in
            AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, ptr)
        }
        guard status == noErr, let retained = cfStr else {
            return nil
        }
        return retained.takeRetainedValue() as String
    }
}
