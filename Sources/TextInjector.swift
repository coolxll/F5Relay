import Foundation
import Cocoa
import CoreGraphics
import ApplicationServices
import Carbon.HIToolbox

enum TextInjectionResult {
    case empty
    case injected(String)
    case copiedOnlyNoAccessibility(String)
}

final class TextInjector {
    static let shared = TextInjector()

    private let pasteQueue = DispatchQueue(label: "com.lynn.F5Relay.pasteQueue", qos: .userInteractive)
    private let stateLock = NSLock()
    private var _lastTranscript: String?

    // 仅在主线程访问的剪贴板待恢复状态（支持连续听写保留原始快照 + 应用退出前同步冲刷）
    private var pendingRestoreWorkItem: DispatchWorkItem?
    private var pendingRestoreSnapshot: [[(NSPasteboard.PasteboardType, Data)]]?
    private var pendingRestoreExpectedChangeCount: Int?

    var lastTranscript: String? {
        stateLock.lock()
        let cached = _lastTranscript
        stateLock.unlock()
        if let cached = cached, !cached.isEmpty {
            return cached
        }
        return TranscriptHistoryStore.shared.latest()?.text
    }

    private init() {}

    func clearLastTranscript() {
        stateLock.lock()
        _lastTranscript = nil
        stateLock.unlock()
    }

    /// 应用退出前同步冲刷尚未执行的剪贴板恢复任务，避免 420ms 内退出覆盖用户原剪贴板
    func flushPendingClipboardRestoreSync() {
        let execute = { [weak self] in
            self?.performPendingRestoreIfUnchanged(reason: "app-exit")
        }
        if Thread.isMainThread {
            execute()
        } else {
            DispatchQueue.main.sync(execute: execute)
        }
    }

    /// 取消未触发的 420ms 剪贴板自动恢复，并将文本直接写入系统剪贴板（绝不自动恢复覆盖）
    @discardableResult
    func copyTextToClipboard(_ text: String, updateLastTranscript: Bool = true) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        if updateLastTranscript {
            stateLock.lock()
            _lastTranscript = trimmed
            stateLock.unlock()
        }

        let writeClipboard: () -> Bool = { [weak self] in
            self?.cancelPendingClipboardRestoreOnMain()
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            return pasteboard.setString(trimmed, forType: .string)
        }

        if Thread.isMainThread {
            return writeClipboard()
        } else {
            return DispatchQueue.main.sync(execute: writeClipboard)
        }
    }

    @discardableResult
    func copyLastTranscriptToClipboard() -> Bool {
        guard let text = lastTranscript, !text.isEmpty else { return false }
        return copyTextToClipboard(text)
    }

    private func cancelPendingClipboardRestoreOnMain() {
        pendingRestoreWorkItem?.cancel()
        pendingRestoreWorkItem = nil
        pendingRestoreSnapshot = nil
        pendingRestoreExpectedChangeCount = nil
    }

    /// 将识别结果写入剪贴板并自动触发 Cmd+V 上屏，400ms 后在剪贴板未被他人修改时无痕恢复原剪贴板内容
    /// 注意：必须在主线程调用
    func inject(text: String) -> TextInjectionResult {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .empty
        }

        stateLock.lock()
        _lastTranscript = trimmed
        stateLock.unlock()

        let pasteboard = NSPasteboard.general
        let snapshot: [[(NSPasteboard.PasteboardType, Data)]]
        if let existingWorkItem = pendingRestoreWorkItem,
           let existingSnapshot = pendingRestoreSnapshot,
           let existingExpectedCount = pendingRestoreExpectedChangeCount,
           pasteboard.changeCount == existingExpectedCount {
            // 连续听写在前一次 420ms 恢复尚未触发时到来：沿用用户最初的原始剪贴板快照
            existingWorkItem.cancel()
            pendingRestoreWorkItem = nil
            snapshot = existingSnapshot
        } else {
            pendingRestoreWorkItem?.cancel()
            pendingRestoreWorkItem = nil
            pendingRestoreSnapshot = nil
            pendingRestoreExpectedChangeCount = nil
            snapshot = capturePasteboardSnapshot(pasteboard)
        }

        pasteboard.clearContents()
        pasteboard.setString(trimmed, forType: .string)
        let expectedChangeCount = pasteboard.changeCount

        guard AXIsProcessTrusted() else {
            pendingRestoreSnapshot = nil
            pendingRestoreExpectedChangeCount = nil
            KeyInterceptor.shared.log("[TextInjector] 缺少辅助功能权限，仅写入剪贴板未自动派发 Cmd+V")
            return .copiedOnlyNoAccessibility(trimmed)
        }

        // 20ms 等待剪贴板传播稳定后，在独立交互队列发送带 relayTag 的 Cmd+V
        pasteQueue.asyncAfter(deadline: .now() + 0.020) {
            Self.postTaggedCommandV()
        }

        // 400ms 后仅当剪贴板 changeCount 未变化时恢复原内容（兼顾 Electron/浏览器等较慢应用完成粘贴）
        pendingRestoreSnapshot = snapshot
        pendingRestoreExpectedChangeCount = expectedChangeCount
        let restoreWorkItem = DispatchWorkItem { [weak self] in
            self?.performPendingRestoreIfUnchanged(reason: "timer")
        }
        pendingRestoreWorkItem = restoreWorkItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.420, execute: restoreWorkItem)

        return .injected(trimmed)
    }

    private func performPendingRestoreIfUnchanged(reason: String) {
        pendingRestoreWorkItem?.cancel()
        pendingRestoreWorkItem = nil

        guard let snapshot = pendingRestoreSnapshot,
              let expectedChangeCount = pendingRestoreExpectedChangeCount else {
            return
        }
        pendingRestoreSnapshot = nil
        pendingRestoreExpectedChangeCount = nil

        let pasteboard = NSPasteboard.general
        guard pasteboard.changeCount == expectedChangeCount else {
            KeyInterceptor.shared.log("[TextInjector] 检测到剪贴板已被更新，跳过自动恢复 (\(reason))")
            return
        }
        restorePasteboardSnapshot(snapshot, to: pasteboard)
        if reason == "app-exit" {
            KeyInterceptor.shared.log("[TextInjector] 应用退出前已同步恢复原剪贴板内容")
        }
    }

    private func capturePasteboardSnapshot(_ pasteboard: NSPasteboard) -> [[(NSPasteboard.PasteboardType, Data)]] {
        guard let items = pasteboard.pasteboardItems, !items.isEmpty else {
            return []
        }

        var result: [[(NSPasteboard.PasteboardType, Data)]] = []
        for item in items {
            var pairs: [(NSPasteboard.PasteboardType, Data)] = []
            for type in item.types {
                if let data = item.data(forType: type) {
                    pairs.append((type, data))
                }
            }
            if !pairs.isEmpty {
                result.append(pairs)
            }
        }
        return result
    }

    private func restorePasteboardSnapshot(_ snapshot: [[(NSPasteboard.PasteboardType, Data)]], to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        guard !snapshot.isEmpty else { return }

        let restoredItems: [NSPasteboardItem] = snapshot.compactMap { pairs in
            guard !pairs.isEmpty else { return nil }
            let item = NSPasteboardItem()
            for (type, data) in pairs {
                item.setData(data, forType: type)
            }
            return item
        }

        if !restoredItems.isEmpty {
            pasteboard.writeObjects(restoredItems)
        }
    }

    private static func postTaggedCommandV() {
        guard let source = CGEventSource(stateID: .combinedSessionState),
              let vDown = CGEvent(keyboardEventSource: source, virtualKey: UInt16(kVK_ANSI_V), keyDown: true),
              let vUp = CGEvent(keyboardEventSource: source, virtualKey: UInt16(kVK_ANSI_V), keyDown: false) else {
            KeyInterceptor.shared.log("[TextInjector] 构造 Cmd+V CGEvent 失败")
            return
        }

        vDown.flags = .maskCommand
        vUp.flags = .maskCommand

        for event in [vDown, vUp] {
            event.setIntegerValueField(.eventSourceUserData, value: KeyInterceptor.relayTag)
            event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
        }

        vDown.post(tap: .cghidEventTap)
        usleep(12_000)
        vUp.post(tap: .cghidEventTap)
    }
}
