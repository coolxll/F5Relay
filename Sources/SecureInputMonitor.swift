import Cocoa
import Carbon
import IOKit
import Darwin

/// macOS 安全输入（Secure Event Input）状态快照。
/// 当任意进程持有 Secure Event Input 时，系统会屏蔽第三方 CGEventTap 键盘事件（导致本机 F5/F13 听写无响应），
/// 但蓝牙直连插件（如小米遥控器 ATVV）不受影响。
struct SecureInputStatus: Equatable {
    static let inactive = SecureInputStatus(isEnabled: false, ownerPID: nil, ownerAppName: nil)

    let isEnabled: Bool
    let ownerPID: pid_t?
    let ownerAppName: String?

    var ownerDisplayName: String? {
        if let name = ownerAppName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            if let pid = ownerPID {
                return "\(name) (PID \(pid))"
            }
            return name
        }
        if let pid = ownerPID {
            return "PID \(pid)"
        }
        return nil
    }

    var shortOwnerName: String? {
        if let name = ownerAppName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        if let pid = ownerPID {
            return "PID \(pid)"
        }
        return nil
    }

    var topMenuWarningTitle: String {
        if let owner = ownerDisplayName {
            return "⚠️ 安全输入被 \(owner) 占用，F5 暂不可用 (点击处理)"
        }
        return "⚠️ 系统安全输入已开启，本机 F5 暂不可用 (点击查看)"
    }

    var diagMenuTitle: String {
        guard isEnabled else {
            return "安全输入状态: 正常 ✅"
        }
        if let owner = shortOwnerName {
            return "⚠️ 安全输入: 被 \(owner) 占用 (点击处理)"
        }
        return "⚠️ 安全输入: 已被其他应用占用 (点击查看)"
    }

    var statusBarTooltip: String {
        guard isEnabled else {
            return "F5Relay"
        }
        if let owner = shortOwnerName {
            return "F5Relay · 安全输入被 \(owner) 占用，本机 F5 暂不可用"
        }
        return "F5Relay · 系统安全输入已开启，本机 F5 暂不可用"
    }

    var logDescription: String {
        guard isEnabled else { return "已释放" }
        if let owner = ownerDisplayName {
            return "被 \(owner) 占用"
        }
        return "已开启 (未知进程)"
    }
}

/// 零子进程检测 macOS Secure Event Input 状态及其占用进程。
enum SecureInputMonitor {
    static func currentStatus() -> SecureInputStatus {
        guard IsSecureEventInputEnabled() else {
            return .inactive
        }
        let ownerPID = querySecureInputOwnerPID()
        let ownerName = ownerPID.flatMap { resolveProcessName(pid: $0) }
        return SecureInputStatus(isEnabled: true, ownerPID: ownerPID, ownerAppName: ownerName)
    }

    /// 从 IORegistry `IOConsoleUsers` 属性数组中解析持有安全输入锁的进程 PID（纯函数，便于单元测试）。
    /// 优先选择当前控制台活跃会话（`kCGSSessionOnConsoleKey == true`）中的 PID。
    static func parseOwnerPID(from consoleUsers: [[String: Any]]) -> pid_t? {
        var fallbackPID: pid_t?

        for entry in consoleUsers {
            guard let rawPID = entry["kCGSSessionSecureInputPID"] else { continue }
            let pidValue: Int64?
            if let num = rawPID as? NSNumber {
                pidValue = num.int64Value
            } else if let intVal = rawPID as? Int {
                pidValue = Int64(intVal)
            } else if let int32Val = rawPID as? Int32 {
                pidValue = Int64(int32Val)
            } else {
                pidValue = nil
            }

            guard let validPID = pidValue, validPID > 0, validPID <= Int64(Int32.max) else {
                continue
            }

            let pid = pid_t(validPID)
            let isOnConsole = (entry["kCGSSessionOnConsoleKey"] as? Bool)
                ?? ((entry["kCGSSessionOnConsoleKey"] as? NSNumber)?.boolValue ?? false)
            if isOnConsole {
                return pid
            }
            if fallbackPID == nil {
                fallbackPID = pid
            }
        }

        return fallbackPID
    }

    private static func querySecureInputOwnerPID() -> pid_t? {
        let rootEntry = IORegistryGetRootEntry(kIOMainPortDefault)
        guard rootEntry != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(rootEntry) }

        guard let cfProp = IORegistryEntryCreateCFProperty(
            rootEntry,
            "IOConsoleUsers" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() else {
            return nil
        }

        guard let consoleUsers = cfProp as? [[String: Any]] else {
            return nil
        }
        return parseOwnerPID(from: consoleUsers)
    }

    private static func resolveProcessName(pid: pid_t) -> String? {
        if let app = NSRunningApplication(processIdentifier: pid),
           let localizedName = app.localizedName,
           !localizedName.isEmpty {
            return localizedName
        }

        var nameBuffer = [CChar](repeating: 0, count: 256)
        let length = proc_name(pid, &nameBuffer, UInt32(nameBuffer.count))
        if length > 0 {
            let name = String(cString: nameBuffer)
            if !name.isEmpty {
                return name
            }
        }
        return nil
    }
}
