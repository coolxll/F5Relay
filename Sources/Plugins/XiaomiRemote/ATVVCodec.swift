import Foundation

// MARK: - ATVV Protocol Types (Pure Foundation, CoreBluetooth-free)

enum ATVVVersion: Equatable, CustomStringConvertible {
    case v04
    case v10

    var description: String {
        switch self {
        case .v04:
            return "0.4"
        case .v10:
            return "1.0"
        }
    }
}

enum ATVVCodec: UInt8, Equatable, CustomStringConvertible {
    case adpcm8k = 0x01
    case adpcm16k = 0x02

    var sampleRate: Int {
        switch self {
        case .adpcm8k:
            return 8_000
        case .adpcm16k:
            return 16_000
        }
    }

    var description: String {
        switch self {
        case .adpcm8k:
            return "ADPCM 8 kHz"
        case .adpcm16k:
            return "ADPCM 16 kHz"
        }
    }
}

struct ATVVCapabilities: Equatable {
    let version: ATVVVersion
    let codecs: UInt8
    let interactionModel: UInt8
    let frameSize: Int

    var selectedCodec: ATVVCodec? {
        if codecs & ATVVCodec.adpcm16k.rawValue != 0 {
            return .adpcm16k
        }
        if codecs & ATVVCodec.adpcm8k.rawValue != 0 {
            return .adpcm8k
        }
        return nil
    }
}

enum ATVVControlEvent: Equatable {
    case audioStop(reason: UInt8)
    case audioStart(reason: UInt8, codec: ATVVCodec, streamID: UInt8)
    case startSearch
    case audioSync(codec: ATVVCodec, sequence: UInt16, predictor: Int16, stepIndex: UInt8)
    case capabilities(ATVVCapabilities)
    case micOpenError(UInt16)
    case unknown(Data)
}

enum ATVVProtocolError: Error, LocalizedError, Equatable {
    case unsupportedCodec(UInt8)
    case capabilitiesNotNegotiated

    var errorDescription: String? {
        switch self {
        case .unsupportedCodec(let mask):
            return String(format: "遥控器不支持 ADPCM 8/16 kHz (codecs=0x%02X)", mask)
        case .capabilitiesNotNegotiated:
            return "尚未完成 ATVV capabilities 协商"
        }
    }
}

// MARK: - IMA-ADPCM Decoder (Xiaomi RC001/RC003 ATVV Nibble Order: High Nibble First)

struct IMAADPCMDecoder: Equatable {
    private static let indexTable: [Int] = [
        -1, -1, -1, -1, 2, 4, 6, 8,
    ]

    private static let stepTable: [Int] = [
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17,
        19, 21, 23, 25, 28, 31, 34, 37, 41, 45,
        50, 55, 60, 66, 73, 80, 88, 97, 107, 118,
        130, 143, 157, 173, 190, 209, 230, 253, 279, 307,
        337, 371, 408, 449, 494, 544, 598, 658, 724, 796,
        876, 963, 1_060, 1_166, 1_282, 1_411, 1_552, 1_707, 1_878, 2_066,
        2_272, 2_499, 2_749, 3_024, 3_327, 3_660, 4_026, 4_428, 4_871, 5_358,
        5_894, 6_484, 7_132, 7_845, 8_630, 9_493, 10_442, 11_487, 12_635, 13_899,
        15_289, 16_818, 18_500, 20_350, 22_385, 24_623, 27_086, 29_794, 32_767,
    ]

    private(set) var predictor: Int = 0
    private(set) var stepIndex: Int = 0

    init(predictor: Int16 = 0, stepIndex: UInt8 = 0) {
        self.predictor = Int(predictor)
        self.stepIndex = min(max(Int(stepIndex), 0), 88)
    }

    mutating func reset(predictor: Int16 = 0, stepIndex: UInt8 = 0) {
        self.predictor = Int(predictor)
        self.stepIndex = min(max(Int(stepIndex), 0), 88)
    }

    mutating func decode<S: Sequence>(nibbles bytes: S) -> [Int16] where S.Element == UInt8 {
        var output: [Int16] = []
        let estimated = bytes.underestimatedCount
        if estimated > 0 {
            output.reserveCapacity(estimated * 2)
        }
        for byte in bytes {
            output.append(decodeNibble(Int((byte >> 4) & 0x0F)))
            output.append(decodeNibble(Int(byte & 0x0F)))
        }
        return output
    }

    private mutating func decodeNibble(_ nibble: Int) -> Int16 {
        let step = Self.stepTable[stepIndex]
        var difference = step >> 3
        if (nibble & 4) != 0 { difference += step }
        if (nibble & 2) != 0 { difference += step >> 1 }
        if (nibble & 1) != 0 { difference += step >> 2 }

        if (nibble & 8) != 0 {
            predictor -= difference
        } else {
            predictor += difference
        }
        predictor = max(Int(Int16.min), min(Int(Int16.max), predictor))

        stepIndex += Self.indexTable[nibble & 7]
        stepIndex = max(0, min(88, stepIndex))
        return Int16(predictor)
    }

    // MARK: - PCM Helpers

    /// Linearly upsamples 8 kHz mono Int16 PCM to 16 kHz mono Int16 PCM (output length = 2 * input length).
    static func upsample8kTo16k(_ samples: [Int16]) -> [Int16] {
        guard !samples.isEmpty else { return [] }
        var output: [Int16] = []
        output.reserveCapacity(samples.count * 2)
        for i in 0..<samples.count {
            let current = samples[i]
            output.append(current)
            if i + 1 < samples.count {
                let next = samples[i + 1]
                let mid = Int16((Int32(current) + Int32(next)) >> 1)
                output.append(mid)
            } else {
                output.append(current)
            }
        }
        return output
    }

    /// Streaming-safe 8 kHz -> 16 kHz linear upsampler that interpolates seamlessly across chunk boundaries.
    static func upsample8kTo16kStreaming(_ samples: [Int16], previousSample: inout Int16?) -> [Int16] {
        guard !samples.isEmpty else { return [] }
        var output: [Int16] = []
        output.reserveCapacity(samples.count * 2)
        var prev = previousSample ?? samples[0]
        for sample in samples {
            let mid = Int16((Int32(prev) + Int32(sample)) >> 1)
            output.append(mid)
            output.append(sample)
            prev = sample
        }
        previousSample = prev
        return output
    }

    /// Encodes Int16 PCM samples into little-endian raw PCM16 Data.
    static func pcm16LittleEndianData(from samples: [Int16]) -> Data {
        guard !samples.isEmpty else { return Data() }
        var data = Data(count: samples.count * MemoryLayout<Int16>.size)
        data.withUnsafeMutableBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            let bytePtr = base.assumingMemoryBound(to: UInt8.self)
            for (index, sample) in samples.enumerated() {
                let le = UInt16(bitPattern: sample.littleEndian)
                bytePtr[index * 2] = UInt8(le & 0x00FF)
                bytePtr[index * 2 + 1] = UInt8((le >> 8) & 0x00FF)
            }
        }
        return data
    }

    /// Computes normalized RMS level in 0...1 matching F5Relay HUD waveform scaling (-50 dBFS .. -8 dBFS).
    static func normalizedRMSLevel(from samples: [Int16]) -> Float {
        guard !samples.isEmpty else { return 0.0 }
        var sumSquares: Double = 0.0
        for sample in samples {
            let normalized = Double(sample) / 32768.0
            sumSquares += normalized * normalized
        }
        let rms = sqrt(sumSquares / Double(samples.count))
        guard rms > 0.0 else { return 0.0 }
        let db = 20.0 * log10(max(rms, 1e-5))
        return Float(min(max((db + 50.0) / 42.0, 0.0), 1.0))
    }
}

// MARK: - ATVV Protocol State Machine

final class ATVVProtocolStateMachine {
    static let serviceUUID = "AB5E0001-5A21-4F05-BC7D-AF01F617B664"
    static let txUUID = "AB5E0002-5A21-4F05-BC7D-AF01F617B664"
    static let rxUUID = "AB5E0003-5A21-4F05-BC7D-AF01F617B664"
    static let controlUUID = "AB5E0004-5A21-4F05-BC7D-AF01F617B664"

    static func upsample8kTo16k(_ samples: [Int16]) -> [Int16] {
        IMAADPCMDecoder.upsample8kTo16k(samples)
    }

    static func pcm16LittleEndianData(from samples: [Int16]) -> Data {
        IMAADPCMDecoder.pcm16LittleEndianData(from: samples)
    }

    static func normalizedRMSLevel(from samples: [Int16]) -> Float {
        IMAADPCMDecoder.normalizedRMSLevel(from: samples)
    }

    /// GET_CAPS command: opcode 0x0A, version 1.0 (0x0100), codecs 8k+16k (0x0003), assistant interaction model (0x03).
    let getCapabilitiesCommand = Data([0x0A, 0x01, 0x00, 0x00, 0x03, 0x03])

    private(set) var capabilities: ATVVCapabilities?
    private(set) var codec: ATVVCodec?
    private(set) var isStreaming: Bool = false
    private(set) var lastSequence: UInt16 = 0

    private var decoder = IMAADPCMDecoder()
    private var v10Sequence: UInt16 = 0
    private var hasPendingSyncBeforeStart = false
    private var v04FragmentBuffer = Data()

    func reset() {
        capabilities = nil
        codec = nil
        isStreaming = false
        lastSequence = 0
        decoder.reset(predictor: 0, stepIndex: 0)
        v10Sequence = 0
        hasPendingSyncBeforeStart = false
        v04FragmentBuffer.removeAll(keepingCapacity: false)
    }

    func acceptCapabilities(_ capabilities: ATVVCapabilities) throws {
        guard let selected = capabilities.selectedCodec else {
            throw ATVVProtocolError.unsupportedCodec(capabilities.codecs)
        }
        self.capabilities = capabilities
        self.codec = selected
        decoder.reset(predictor: 0, stepIndex: 0)
        v10Sequence = 0
        lastSequence = 0
        isStreaming = false
        hasPendingSyncBeforeStart = false
        v04FragmentBuffer.removeAll(keepingCapacity: false)
    }

    func micOpenCommand() throws -> Data {
        guard let capabilities, let codec else {
            throw ATVVProtocolError.capabilitiesNotNegotiated
        }
        switch capabilities.version {
        case .v04:
            return Data([0x0C, 0x00, codec.rawValue])
        case .v10:
            return Data([0x0C, 0x00])
        }
    }

    func micCloseCommand(streamID: UInt8) throws -> Data {
        guard let capabilities else {
            throw ATVVProtocolError.capabilitiesNotNegotiated
        }
        switch capabilities.version {
        case .v04:
            return Data([0x0D])
        case .v10:
            return Data([0x0D, streamID])
        }
    }

    func keepAliveCommand(streamID: UInt8) throws -> Data {
        guard let capabilities else {
            throw ATVVProtocolError.capabilitiesNotNegotiated
        }
        switch capabilities.version {
        case .v04:
            return try micOpenCommand()
        case .v10:
            return Data([0x0E, streamID])
        }
    }

    static func parseCapabilities(_ data: Data) -> ATVVCapabilities? {
        let bytes = [UInt8](data)
        guard bytes.count >= 3, bytes[0] == 0x0B else { return nil }
        let versionRaw = UInt16(bytes[1]) << 8 | UInt16(bytes[2])
        switch versionRaw {
        case 0x0004:
            guard bytes.count >= 9 else { return nil }
            let frameSize = Int(UInt16(bytes[5]) << 8 | UInt16(bytes[6]))
            return ATVVCapabilities(
                version: .v04,
                codecs: bytes[4],
                interactionModel: 0,
                frameSize: frameSize
            )
        case 0x0100:
            guard bytes.count >= 7 else { return nil }
            let standardCodecs = bytes[3]
            let standardInteractionModel = bytes[4]
            // Some Xiaomi firmware revisions return codecs & interactionModel swapped.
            let hasKnownStandardCodec = (standardCodecs & 0x03) != 0
            let hasKnownSwappedCodec = (standardInteractionModel & 0x03) != 0
            let resolvedCodecs = (!hasKnownStandardCodec && hasKnownSwappedCodec)
                ? standardInteractionModel
                : standardCodecs
            let resolvedInteractionModel = (!hasKnownStandardCodec && hasKnownSwappedCodec)
                ? standardCodecs
                : standardInteractionModel
            let frameSize = Int(UInt16(bytes[5]) << 8 | UInt16(bytes[6]))
            return ATVVCapabilities(
                version: .v10,
                codecs: resolvedCodecs,
                interactionModel: resolvedInteractionModel,
                frameSize: frameSize
            )
        default:
            return nil
        }
    }

    func parseControl(_ data: Data) -> ATVVControlEvent {
        let bytes = [UInt8](data)
        guard let opcode = bytes.first else { return .unknown(data) }
        switch opcode {
        case 0x00:
            return .audioStop(reason: bytes.count > 1 ? bytes[1] : 0)
        case 0x04:
            if capabilities?.version == .v10,
               bytes.count >= 4,
               let parsedCodec = ATVVCodec(rawValue: bytes[2]) {
                return .audioStart(reason: bytes[1], codec: parsedCodec, streamID: bytes[3])
            }
            return .audioStart(
                reason: bytes.count > 1 ? bytes[1] : 0,
                codec: codec ?? .adpcm8k,
                streamID: 0
            )
        case 0x08:
            return .startSearch
        case 0x0A:
            if bytes.count >= 7,
               let parsedCodec = ATVVCodec(rawValue: bytes[1]) {
                let sequence = UInt16(bytes[2]) << 8 | UInt16(bytes[3])
                let predictorBits = UInt16(bytes[4]) << 8 | UInt16(bytes[5])
                let predictor = Int16(bitPattern: predictorBits)
                return .audioSync(
                    codec: parsedCodec,
                    sequence: sequence,
                    predictor: predictor,
                    stepIndex: bytes[6]
                )
            }
            return .unknown(data)
        case 0x0B:
            guard let caps = Self.parseCapabilities(data) else { return .unknown(data) }
            return .capabilities(caps)
        case 0x0C:
            guard bytes.count >= 3 else { return .micOpenError(0xFFFF) }
            let code = UInt16(bytes[1]) << 8 | UInt16(bytes[2])
            return .micOpenError(code)
        default:
            return .unknown(data)
        }
    }

    /// Resets decoder state prior to sending MIC_OPEN so an AUDIO_SYNC arriving before AUDIO_START is preserved.
    func prepareForAudioStream() {
        v10Sequence = 0
        lastSequence = 0
        decoder.reset(predictor: 0, stepIndex: 0)
        isStreaming = false
        hasPendingSyncBeforeStart = false
        v04FragmentBuffer.removeAll(keepingCapacity: true)
    }

    func beginAudioStream(codec: ATVVCodec) {
        self.codec = codec
        if !hasPendingSyncBeforeStart {
            v10Sequence = 0
            lastSequence = 0
            decoder.reset(predictor: 0, stepIndex: 0)
        }
        v04FragmentBuffer.removeAll(keepingCapacity: true)
        isStreaming = true
        hasPendingSyncBeforeStart = false
    }

    func applyAudioSync(sequence: UInt16, predictor: Int16, stepIndex: UInt8) {
        v10Sequence = sequence
        lastSequence = sequence
        decoder.reset(predictor: predictor, stepIndex: stepIndex)
        hasPendingSyncBeforeStart = !isStreaming
    }

    func applyAudioSync(codec: ATVVCodec, sequence: UInt16, predictor: Int16, stepIndex: UInt8) {
        self.codec = codec
        applyAudioSync(sequence: sequence, predictor: predictor, stepIndex: stepIndex)
    }

    /// Decodes an incoming RX audio notification packet into mono Int16 PCM at the negotiated codec rate.
    /// Safely handles v0.4 full frames, v0.4 BLE-fragmented frames, v1.0 packets, and corrupt/truncated packets.
    func decodeAudioPacket(_ data: Data) -> [Int16] {
        guard let capabilities, codec != nil, !data.isEmpty else { return [] }

        switch capabilities.version {
        case .v04:
            return decodeV04Packet(data, expectedFrameSize: capabilities.frameSize)
        case .v10:
            lastSequence = v10Sequence
            v10Sequence &+= 1
            return decoder.decode(nibbles: data)
        }
    }

    func endAudioStream() {
        isStreaming = false
        hasPendingSyncBeforeStart = false
        v04FragmentBuffer.removeAll(keepingCapacity: false)
    }

    // MARK: - Private v0.4 Frame Decoding

    private func decodeV04Packet(_ data: Data, expectedFrameSize: Int) -> [Int16] {
        // Fallback when remote reported invalid frameSize < 6: treat each >= 6-byte packet as a standalone frame.
        guard expectedFrameSize >= 6 else {
            guard data.count >= 6 else { return [] }
            return decodeCompleteV04Frame(data)
        }

        // Fast path / clean re-sync when a full v0.4 frame arrives in one BLE notification.
        if data.count == expectedFrameSize {
            if !v04FragmentBuffer.isEmpty {
                v04FragmentBuffer.removeAll(keepingCapacity: true)
            }
            return decodeCompleteV04Frame(data)
        }

        // Handle oversized packet: decode if exact multiple of frameSize, otherwise drop & re-sync cleanly.
        if data.count > expectedFrameSize {
            v04FragmentBuffer.removeAll(keepingCapacity: true)
            guard data.count % expectedFrameSize == 0 else { return [] }
            var output: [Int16] = []
            var offset = data.startIndex
            while offset < data.endIndex {
                let next = data.index(offset, offsetBy: expectedFrameSize)
                output.append(contentsOf: decodeCompleteV04Frame(data[offset..<next]))
                offset = next
            }
            return output
        }

        // BLE MTU fragmentation path: accumulate sub-frame packets until reaching expectedFrameSize.
        v04FragmentBuffer.append(data)
        if v04FragmentBuffer.count == expectedFrameSize {
            let frame = v04FragmentBuffer
            v04FragmentBuffer.removeAll(keepingCapacity: true)
            return decodeCompleteV04Frame(frame)
        }
        if v04FragmentBuffer.count > expectedFrameSize {
            // Corrupt fragment boundary — drop stale buffer to re-sync cleanly.
            v04FragmentBuffer.removeAll(keepingCapacity: true)
            return []
        }
        return []
    }

    private func decodeCompleteV04Frame<D: DataProtocol>(_ frame: D) -> [Int16] {
        let bytes = [UInt8](frame)
        guard bytes.count >= 6 else { return [] }
        let sequence = UInt16(bytes[0]) << 8 | UInt16(bytes[1])
        let predictorBits = UInt16(bytes[3]) << 8 | UInt16(bytes[4])
        let predictor = Int16(bitPattern: predictorBits)
        let stepIndex = bytes[5]

        lastSequence = sequence
        decoder.reset(predictor: predictor, stepIndex: stepIndex)
        var samples: [Int16] = [predictor]
        if bytes.count > 6 {
            samples.append(contentsOf: decoder.decode(nibbles: bytes.dropFirst(6)))
        }
        return samples
    }
}
