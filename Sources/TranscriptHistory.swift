import Foundation

enum TranscriptHistoryOutcome: String, Codable {
    case injected
    case copiedFocusChanged
    case copiedNoAccessibility

    var menuBadge: String {
        switch self {
        case .injected:
            return ""
        case .copiedFocusChanged:
            return "[切窗已复制] "
        case .copiedNoAccessibility:
            return "[仅复制] "
        }
    }
}

struct TranscriptHistoryEntry: Codable, Equatable {
    let id: String
    let timestamp: Date
    let text: String
    let provider: String?
    let outcome: TranscriptHistoryOutcome
}

final class TranscriptHistoryStore {
    static let shared = TranscriptHistoryStore()
    static let defaultMaxEntries = 30

    static var defaultHistoryFileURL: URL {
        ASRConfig.defaultConfigDirectoryURL.appendingPathComponent("history.json", isDirectory: false)
    }

    let fileURL: URL
    let maxEntries: Int

    private let lock = NSLock()
    private var _entries: [TranscriptHistoryEntry] = []
    private var _version: UInt64 = 0
    private var _hasCorruptedFileOnDisk: Bool = false

    var version: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return _version
    }

    /// 注意：初始化阶段绝不访问 KeyInterceptor.shared，避免单例互相初始化死锁
    init(
        fileURL: URL = TranscriptHistoryStore.defaultHistoryFileURL,
        maxEntries: Int = TranscriptHistoryStore.defaultMaxEntries
    ) {
        self.fileURL = fileURL
        self.maxEntries = max(1, maxEntries)
        let loadResult = Self.loadEntries(from: fileURL, maxEntries: self.maxEntries)
        self._entries = loadResult.entries
        self._hasCorruptedFileOnDisk = loadResult.wasCorrupted
    }

    @discardableResult
    func add(
        text: String,
        provider: String?,
        outcome: TranscriptHistoryOutcome,
        timestamp: Date = Date()
    ) -> TranscriptHistoryEntry? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let cleanedProvider = provider?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedProvider = (cleanedProvider?.isEmpty == false) ? cleanedProvider : nil
        // 统一毫秒精度，保证 JSON ISO-8601 往返编码一致
        let roundedTimestamp = Date(timeIntervalSince1970: floor(timestamp.timeIntervalSince1970 * 1000.0) / 1000.0)

        let entry = TranscriptHistoryEntry(
            id: UUID().uuidString,
            timestamp: roundedTimestamp,
            text: trimmed,
            provider: normalizedProvider,
            outcome: outcome
        )

        lock.lock()
        _entries.insert(entry, at: 0)
        if _entries.count > maxEntries {
            _entries.removeLast(_entries.count - maxEntries)
        }
        _version &+= 1
        let snapshot = _entries
        _ = persistLocked(snapshot)
        lock.unlock()

        return entry
    }

    func entries() -> [TranscriptHistoryEntry] {
        lock.lock()
        defer { lock.unlock() }
        return _entries
    }

    func latest() -> TranscriptHistoryEntry? {
        lock.lock()
        defer { lock.unlock() }
        return _entries.first
    }

    @discardableResult
    func clear() -> Bool {
        lock.lock()
        _entries.removeAll(keepingCapacity: false)
        _version &+= 1
        let persisted = persistLocked([])
        lock.unlock()
        return persisted
    }

    // MARK: - 编解码与原子持久化

    private static func makeISO8601Formatter(withFractionalSeconds: Bool) -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = withFractionalSeconds
            ? [.withInternetDateTime, .withFractionalSeconds]
            : [.withInternetDateTime]
        return formatter
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            let formatted = makeISO8601Formatter(withFractionalSeconds: true).string(from: date)
            try container.encode(formatted)
        }
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            if let date = makeISO8601Formatter(withFractionalSeconds: true).date(from: raw)
                ?? makeISO8601Formatter(withFractionalSeconds: false).date(from: raw) {
                return date
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid ISO8601 date: \(raw)")
        }
        return decoder
    }

    private static func loadEntries(from url: URL, maxEntries: Int) -> (entries: [TranscriptHistoryEntry], wasCorrupted: Bool) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return ([], false)
        }
        guard let data = try? Data(contentsOf: url),
              let decoded = try? makeDecoder().decode([TranscriptHistoryEntry].self, from: data) else {
            return ([], true)
        }
        if decoded.count > maxEntries {
            return (Array(decoded.prefix(maxEntries)), false)
        }
        return (decoded, false)
    }

    private func backupCorruptedFileLocked() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else {
            _hasCorruptedFileOnDisk = false
            return
        }
        do {
            let rawData = try Data(contentsOf: fileURL)
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let stamp = formatter.string(from: Date())
            let baseName = fileURL.lastPathComponent
            let dirURL = fileURL.deletingLastPathComponent()

            var backupURL = dirURL.appendingPathComponent("\(baseName).corrupted-\(stamp)")
            if fm.fileExists(atPath: backupURL.path) {
                let shortID = String(UUID().uuidString.prefix(6))
                backupURL = dirURL.appendingPathComponent("\(baseName).corrupted-\(stamp)-\(shortID)")
            }
            try ASRConfig.writeConfigAtomically(rawData, to: backupURL)
            _hasCorruptedFileOnDisk = false
            KeyInterceptor.shared.log("[TranscriptHistory] 已备份损坏的历史文件至: \(backupURL.path)")
        } catch {
            KeyInterceptor.shared.log("[TranscriptHistory] 备份损坏的历史文件失败: \(error.localizedDescription)")
        }
    }

    private func persistLocked(_ snapshot: [TranscriptHistoryEntry]) -> Bool {
        if _hasCorruptedFileOnDisk {
            backupCorruptedFileLocked()
        }
        do {
            var data = try Self.makeEncoder().encode(snapshot)
            data.append(0x0A)
            try ASRConfig.writeConfigAtomically(data, to: fileURL)
            return true
        } catch {
            KeyInterceptor.shared.log("[TranscriptHistory] 写入识别历史失败: \(error.localizedDescription)")
            return false
        }
    }
}
