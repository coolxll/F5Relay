import Foundation
import Darwin
import CoreGraphics
import IOKit.hidsystem

enum OperatingMode: String, CaseIterable {
    case asr = "asr"
    case wechatRelay = "wechatRelay"

    var displayName: String {
        switch self {
        case .asr:
            return "在线 ASR 听写（闪电说模式）"
        case .wechatRelay:
            return "微信输入法中继（Fn+Space）"
        }
    }

    var shortName: String {
        switch self {
        case .asr:
            return "在线听写"
        case .wechatRelay:
            return "微信中继"
        }
    }
}

enum ASRBackendType: String, CaseIterable {
    case asrHub = "asrHub"
    case openAICompat = "openAICompat"

    var displayName: String {
        switch self {
        case .asrHub:
            return "asr-hub 自建服务"
        case .openAICompat:
            return "OpenAI 兼容接口"
        }
    }
}

enum ASRHubProvider: String, CaseIterable {
    case auto = "auto"
    case doubao = "doubao"
    case wetype = "wetype"
    case qwen = "qwen"
    case localSenseVoice = "local_sensevoice"

    var displayName: String {
        switch self {
        case .auto:
            return "auto (自动路由)"
        case .doubao:
            return "doubao (豆包)"
        case .wetype:
            return "wetype (微信语音)"
        case .qwen:
            return "qwen (通义千问)"
        case .localSenseVoice:
            return "local_sensevoice (本地 SenseVoice)"
        }
    }
}

enum LLMPolishSource: String, CaseIterable {
    case asrHubServer = "asrHubServer"
    case clientDirect = "clientDirect"

    var displayName: String {
        switch self {
        case .asrHubServer:
            return "asr-hub 服务端 LLM"
        case .clientDirect:
            return "客户端直连 LLM (OpenAI 兼容)"
        }
    }

    var shortName: String {
        switch self {
        case .asrHubServer:
            return "asr-hub 服务端"
        case .clientDirect:
            return "客户端直连"
        }
    }
}

enum RemoteTriggerKey: String, Codable, CaseIterable {
    case rightOption = "rightOption"
    case leftOption = "leftOption"
    case rightCommand = "rightCommand"
    case leftCommand = "leftCommand"
    case f13 = "f13"
    case f14 = "f14"
    case f15 = "f15"
    case f16 = "f16"
    case f17 = "f17"
    case f18 = "f18"
    case f19 = "f19"
    case f20 = "f20"

    var keyCode: Int64 {
        switch self {
        case .rightOption:
            return 61
        case .leftOption:
            return 58
        case .rightCommand:
            return 54
        case .leftCommand:
            return 55
        case .f13:
            return 105
        case .f14:
            return 107
        case .f15:
            return 113
        case .f16:
            return 106
        case .f17:
            return 64
        case .f18:
            return 79
        case .f19:
            return 80
        case .f20:
            return 90
        }
    }

    var isModifier: Bool {
        switch self {
        case .rightOption, .leftOption, .rightCommand, .leftCommand:
            return true
        case .f13, .f14, .f15, .f16, .f17, .f18, .f19, .f20:
            return false
        }
    }

    var modifierFlag: CGEventFlags {
        switch self {
        case .rightOption, .leftOption:
            return .maskAlternate
        case .rightCommand, .leftCommand:
            return .maskCommand
        case .f13, .f14, .f15, .f16, .f17, .f18, .f19, .f20:
            return []
        }
    }

    var deviceSideMask: UInt64 {
        switch self {
        case .rightOption:
            return UInt64(NX_DEVICERALTKEYMASK)
        case .leftOption:
            return UInt64(NX_DEVICELALTKEYMASK)
        case .rightCommand:
            return UInt64(NX_DEVICERCMDKEYMASK)
        case .leftCommand:
            return UInt64(NX_DEVICELCMDKEYMASK)
        case .f13, .f14, .f15, .f16, .f17, .f18, .f19, .f20:
            return 0
        }
    }

    var modifierGroupSideMasks: UInt64 {
        switch self {
        case .rightOption, .leftOption:
            return UInt64(NX_DEVICELALTKEYMASK | NX_DEVICERALTKEYMASK)
        case .rightCommand, .leftCommand:
            return UInt64(NX_DEVICELCMDKEYMASK | NX_DEVICERCMDKEYMASK)
        case .f13, .f14, .f15, .f16, .f17, .f18, .f19, .f20:
            return 0
        }
    }

    var displayName: String {
        switch self {
        case .rightOption:
            return "右 Option (SayAll 推荐)"
        case .leftOption:
            return "左 Option"
        case .rightCommand:
            return "右 Command"
        case .leftCommand:
            return "左 Command"
        case .f13:
            return "F13"
        case .f14:
            return "F14"
        case .f15:
            return "F15"
        case .f16:
            return "F16"
        case .f17:
            return "F17"
        case .f18:
            return "F18"
        case .f19:
            return "F19"
        case .f20:
            return "F20"
        }
    }
}

enum XiaomiRemoteButtonAction: String, Codable, CaseIterable {
    case disabled = "disabled"
    case escape = "escape"
    case deleteBackward = "deleteBackward"
    case showDesktop = "showDesktop"
    case appSwitcher = "appSwitcher"
    case rightClick = "rightClick"
    case enter = "enter"

    var displayName: String {
        switch self {
        case .disabled:
            return "关闭 (原生)"
        case .escape:
            return "Esc (听写中取消)"
        case .deleteBackward:
            return "退格删除 Delete"
        case .showDesktop:
            return "显示桌面"
        case .appSwitcher:
            return "切换应用 Cmd+Tab"
        case .rightClick:
            return "右键菜单"
        case .enter:
            return "回车 Return"
        }
    }
}

struct ASRConfigSnapshot: Equatable {
    let operatingMode: OperatingMode
    let backendType: ASRBackendType
    let asrHubBaseURL: String
    let asrHubProvider: ASRHubProvider
    let llmPolishEnabled: Bool
    let llmPolishSource: LLMPolishSource
    let clientLLMBaseURL: String
    let clientLLMModel: String
    let clientLLMAPIKey: String
    let clientLLMSystemPrompt: String
    let openAIEndpointURL: String
    let openAIModel: String
    let openAIAPIKey: String
    let soundFeedbackEnabled: Bool
    let livePreviewEnabled: Bool
    let holdThresholdMs: Int
    let requestTimeoutSeconds: Double
    let isRawF5PassThrough: Bool
    var remoteTriggerEnabled: Bool
    var remoteTriggerKey: RemoteTriggerKey
    var remoteTriggerRequireSyntheticMarker: Bool
    var remoteTriggerEventUserData: Int64
    var remoteInputDeviceUID: String
    var remoteTailDrainMs: Int
    var keyboardAvoidRemoteInputDevice: Bool
    var xiaomiDirectBLEEnabled: Bool
    var xiaomiRemotePeripheralUUID: String
    var xiaomiRemoteKeyMappingEnabled: Bool
    var xiaomiPowerAction: XiaomiRemoteButtonAction
    var xiaomiBackAction: XiaomiRemoteButtonAction
    var xiaomiHomeAction: XiaomiRemoteButtonAction
    var xiaomiTVAction: XiaomiRemoteButtonAction
    var xiaomiMenuAction: XiaomiRemoteButtonAction

    init(
        operatingMode: OperatingMode,
        backendType: ASRBackendType,
        asrHubBaseURL: String,
        asrHubProvider: ASRHubProvider,
        llmPolishEnabled: Bool,
        llmPolishSource: LLMPolishSource,
        clientLLMBaseURL: String,
        clientLLMModel: String,
        clientLLMAPIKey: String,
        clientLLMSystemPrompt: String,
        openAIEndpointURL: String,
        openAIModel: String,
        openAIAPIKey: String,
        soundFeedbackEnabled: Bool,
        livePreviewEnabled: Bool,
        holdThresholdMs: Int,
        requestTimeoutSeconds: Double,
        isRawF5PassThrough: Bool,
        remoteTriggerEnabled: Bool = ASRConfig.defaultRemoteTriggerEnabled,
        remoteTriggerKey: RemoteTriggerKey = ASRConfig.defaultRemoteTriggerKey,
        remoteTriggerRequireSyntheticMarker: Bool = ASRConfig.defaultRemoteTriggerRequireSyntheticMarker,
        remoteTriggerEventUserData: Int64 = ASRConfig.defaultRemoteTriggerEventUserData,
        remoteInputDeviceUID: String = ASRConfig.defaultRemoteInputDeviceUID,
        remoteTailDrainMs: Int = ASRConfig.defaultRemoteTailDrainMs,
        keyboardAvoidRemoteInputDevice: Bool = ASRConfig.defaultKeyboardAvoidRemoteInputDevice,
        xiaomiDirectBLEEnabled: Bool = ASRConfig.defaultXiaomiDirectBLEEnabled,
        xiaomiRemotePeripheralUUID: String = ASRConfig.defaultXiaomiRemotePeripheralUUID,
        xiaomiRemoteKeyMappingEnabled: Bool = ASRConfig.defaultXiaomiRemoteKeyMappingEnabled,
        xiaomiPowerAction: XiaomiRemoteButtonAction = ASRConfig.defaultXiaomiPowerAction,
        xiaomiBackAction: XiaomiRemoteButtonAction = ASRConfig.defaultXiaomiBackAction,
        xiaomiHomeAction: XiaomiRemoteButtonAction = ASRConfig.defaultXiaomiHomeAction,
        xiaomiTVAction: XiaomiRemoteButtonAction = ASRConfig.defaultXiaomiTVAction,
        xiaomiMenuAction: XiaomiRemoteButtonAction = ASRConfig.defaultXiaomiMenuAction
    ) {
        self.operatingMode = operatingMode
        self.backendType = backendType
        self.asrHubBaseURL = asrHubBaseURL
        self.asrHubProvider = asrHubProvider
        self.llmPolishEnabled = llmPolishEnabled
        self.llmPolishSource = llmPolishSource
        self.clientLLMBaseURL = clientLLMBaseURL
        self.clientLLMModel = clientLLMModel
        self.clientLLMAPIKey = clientLLMAPIKey
        self.clientLLMSystemPrompt = clientLLMSystemPrompt
        self.openAIEndpointURL = openAIEndpointURL
        self.openAIModel = openAIModel
        self.openAIAPIKey = openAIAPIKey
        self.soundFeedbackEnabled = soundFeedbackEnabled
        self.livePreviewEnabled = livePreviewEnabled
        self.holdThresholdMs = holdThresholdMs
        self.requestTimeoutSeconds = requestTimeoutSeconds
        self.isRawF5PassThrough = isRawF5PassThrough
        self.remoteTriggerEnabled = remoteTriggerEnabled
        self.remoteTriggerKey = remoteTriggerKey
        self.remoteTriggerRequireSyntheticMarker = remoteTriggerRequireSyntheticMarker
        self.remoteTriggerEventUserData = remoteTriggerEventUserData
        self.remoteInputDeviceUID = remoteInputDeviceUID
        self.remoteTailDrainMs = remoteTailDrainMs
        self.keyboardAvoidRemoteInputDevice = keyboardAvoidRemoteInputDevice
        self.xiaomiDirectBLEEnabled = xiaomiDirectBLEEnabled
        self.xiaomiRemotePeripheralUUID = xiaomiRemotePeripheralUUID
        self.xiaomiRemoteKeyMappingEnabled = xiaomiRemoteKeyMappingEnabled
        self.xiaomiPowerAction = xiaomiPowerAction
        self.xiaomiBackAction = xiaomiBackAction
        self.xiaomiHomeAction = xiaomiHomeAction
        self.xiaomiTVAction = xiaomiTVAction
        self.xiaomiMenuAction = xiaomiMenuAction
    }

    static let defaults = ASRConfigSnapshot(
        operatingMode: .asr,
        backendType: .asrHub,
        asrHubBaseURL: ASRConfig.defaultASRHubBaseURL,
        asrHubProvider: .auto,
        llmPolishEnabled: false,
        llmPolishSource: .asrHubServer,
        clientLLMBaseURL: ASRConfig.defaultClientLLMBaseURL,
        clientLLMModel: ASRConfig.defaultClientLLMModel,
        clientLLMAPIKey: ASRConfig.defaultClientLLMAPIKey,
        clientLLMSystemPrompt: ASRConfig.defaultClientLLMSystemPrompt,
        openAIEndpointURL: ASRConfig.defaultOpenAIEndpointURL,
        openAIModel: ASRConfig.defaultOpenAIModel,
        openAIAPIKey: "",
        soundFeedbackEnabled: true,
        livePreviewEnabled: true,
        holdThresholdMs: ASRConfig.defaultHoldThresholdMs,
        requestTimeoutSeconds: ASRConfig.defaultRequestTimeoutSeconds,
        isRawF5PassThrough: true,
        remoteTriggerEnabled: ASRConfig.defaultRemoteTriggerEnabled,
        remoteTriggerKey: ASRConfig.defaultRemoteTriggerKey,
        remoteTriggerRequireSyntheticMarker: ASRConfig.defaultRemoteTriggerRequireSyntheticMarker,
        remoteTriggerEventUserData: ASRConfig.defaultRemoteTriggerEventUserData,
        remoteInputDeviceUID: ASRConfig.defaultRemoteInputDeviceUID,
        remoteTailDrainMs: ASRConfig.defaultRemoteTailDrainMs,
        keyboardAvoidRemoteInputDevice: ASRConfig.defaultKeyboardAvoidRemoteInputDevice,
        xiaomiDirectBLEEnabled: ASRConfig.defaultXiaomiDirectBLEEnabled,
        xiaomiRemotePeripheralUUID: ASRConfig.defaultXiaomiRemotePeripheralUUID,
        xiaomiRemoteKeyMappingEnabled: ASRConfig.defaultXiaomiRemoteKeyMappingEnabled,
        xiaomiPowerAction: ASRConfig.defaultXiaomiPowerAction,
        xiaomiBackAction: ASRConfig.defaultXiaomiBackAction,
        xiaomiHomeAction: ASRConfig.defaultXiaomiHomeAction,
        xiaomiTVAction: ASRConfig.defaultXiaomiTVAction,
        xiaomiMenuAction: ASRConfig.defaultXiaomiMenuAction
    )

    var normalizedASRHubBaseURL: String {
        var trimmed = asrHubBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }

    var normalizedClientLLMBaseURL: String {
        var trimmed = clientLLMBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed.isEmpty ? ASRConfig.defaultClientLLMBaseURL : trimmed
    }

    var normalizedClientLLMModel: String {
        let trimmed = clientLLMModel.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? ASRConfig.defaultClientLLMModel : trimmed
    }

    var normalizedClientLLMSystemPrompt: String {
        let trimmed = clientLLMSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? ASRConfig.defaultClientLLMSystemPrompt : trimmed
    }

    var normalizedOpenAIEndpointURL: String {
        openAIEndpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var normalizedOpenAIModel: String {
        let trimmed = openAIModel.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? ASRConfig.defaultOpenAIModel : trimmed
    }

    var normalizedRemoteInputDeviceUID: String {
        let trimmed = remoteInputDeviceUID.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? ASRConfig.defaultRemoteInputDeviceUID : trimmed
    }

    var keyboardAvoidedDeviceIdentifiers: [String] {
        guard keyboardAvoidRemoteInputDevice else {
            return []
        }
        let uid = normalizedRemoteInputDeviceUID
        if uid == ASRConfig.defaultRemoteInputDeviceUID {
            return [uid, ASRConfig.defaultRemoteInputDeviceAliasName]
        }
        return [uid]
    }

    /// 实际生效的润色来源（OpenAI 兼容 ASR 端点不经由 asr-hub，固定走客户端直连）
    var effectiveLLMPolishSource: LLMPolishSource {
        backendType == .openAICompat ? .clientDirect : llmPolishSource
    }

    var shouldUseServerSideLLMPolish: Bool {
        llmPolishEnabled && backendType == .asrHub && llmPolishSource == .asrHubServer
    }

    var shouldUseClientDirectLLMPolish: Bool {
        llmPolishEnabled && (llmPolishSource == .clientDirect || backendType == .openAICompat)
    }

    /// 传递给 asr-hub `/api/transcribe` 的 `llm_mode` 参数
    var llmModeParam: String {
        shouldUseServerSideLLMPolish ? "polish" : "none"
    }

    var supportsLiveStreaming: Bool {
        guard livePreviewEnabled, backendType == .asrHub else { return false }
        switch asrHubProvider {
        case .auto, .doubao, .wetype, .qwen:
            return true
        case .localSenseVoice:
            return false
        }
    }

    var hudProviderLabel: String {
        switch backendType {
        case .asrHub:
            return asrHubProvider.rawValue
        case .openAICompat:
            let model = normalizedOpenAIModel
            if let last = model.split(separator: "/").last, !last.isEmpty {
                return String(last)
            }
            return model
        }
    }

    /// 绝不包含任何 API Key 的安全日志描述
    var logSafeTargetDescription: String {
        let llmDesc: String
        if !llmPolishEnabled {
            llmDesc = "none"
        } else if shouldUseServerSideLLMPolish {
            llmDesc = "server"
        } else {
            let hasClientKey = !clientLLMAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            llmDesc = "direct(\(normalizedClientLLMModel), auth=\(hasClientKey ? "bearer" : "none"))"
        }

        switch backendType {
        case .asrHub:
            return "asr-hub(\(normalizedASRHubBaseURL), provider=\(asrHubProvider.rawValue), llm=\(llmDesc))"
        case .openAICompat:
            let hasKey = !openAIAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return "openAICompat(\(normalizedOpenAIEndpointURL), model=\(normalizedOpenAIModel), auth=\(hasKey ? "bearer" : "none"), llm=\(llmDesc))"
        }
    }
}

final class ASRConfig {
    static let shared = ASRConfig()

    // 独立配置文件路径：~/.config/f5relay/config.json (目录 0700，文件 0600)
    static var defaultConfigDirectoryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("f5relay", isDirectory: true)
    }

    static var defaultConfigFileURL: URL {
        defaultConfigDirectoryURL.appendingPathComponent("config.json", isDirectory: false)
    }

    // 历史 UserDefaults 键名（仅在 config.json 首次不存在时执行一次性平滑迁移）
    static let operatingModeKey = "operatingMode"
    static let backendTypeKey = "asrBackendType"
    static let asrHubBaseURLKey = "asrHubBaseURL"
    static let asrHubProviderKey = "asrHubProvider"
    static let llmPolishEnabledKey = "llmPolishEnabled"
    static let llmPolishSourceKey = "llmPolishSource"
    static let clientLLMBaseURLKey = "clientLLMBaseURL"
    static let clientLLMModelKey = "clientLLMModel"
    static let clientLLMAPIKeyKey = "clientLLMAPIKey"
    static let clientLLMSystemPromptKey = "clientLLMSystemPrompt"
    static let openAIEndpointURLKey = "openAIEndpointURL"
    static let openAIModelKey = "openAIModel"
    static let openAIAPIKeyKey = "openAIAPIKey"
    static let soundFeedbackEnabledKey = "soundFeedbackEnabled"
    static let livePreviewEnabledKey = "livePreviewEnabled"
    static let holdThresholdMsKey = "holdThresholdMs"
    static let requestTimeoutSecondsKey = "requestTimeoutSeconds"
    static let rawF5PassThroughKey = "isRawF5PassThrough"

    // 干净通用的公开默认配置（不包含任何个人服务器或密钥）
    static let defaultASRHubBaseURL = "http://127.0.0.1:8765"
    static let defaultOpenAIEndpointURL = "https://api.openai.com/v1/audio/transcriptions"
    static let defaultOpenAIModel = "whisper-1"
    static let defaultClientLLMBaseURL = "https://api.openai.com/v1"
    static let defaultClientLLMModel = "gpt-4o-mini"
    static let defaultClientLLMAPIKey = ""
    static let defaultClientLLMSystemPrompt = "你是一个语音听写文字润色助手。请去除口语填充词（如呃、啊、那个、就是说）、修正明显同音错别字、补充合理标点并保持原意与语气，只输出润色后的最终文本，不要解释或加引号。"
    static let defaultHoldThresholdMs = 350
    static let defaultRequestTimeoutSeconds: Double = 35.0
    static let defaultRemoteTriggerEnabled = false
    static let defaultRemoteTriggerKey: RemoteTriggerKey = .rightOption
    static let defaultRemoteTriggerRequireSyntheticMarker = true
    static let defaultRemoteTriggerEventUserData: Int64 = 0x5849414F
    static let defaultRemoteInputDeviceUID = "MiRemoteV2ch_UID"
    static let defaultRemoteInputDeviceAliasName = "MiRemoteV 2ch"
    static let defaultRemoteTailDrainMs = 180
    static let defaultKeyboardAvoidRemoteInputDevice = true
    static let defaultXiaomiDirectBLEEnabled = false
    static let defaultXiaomiRemotePeripheralUUID = ""
    static let defaultXiaomiRemoteKeyMappingEnabled = true
    static let defaultXiaomiPowerAction: XiaomiRemoteButtonAction = .escape
    static let defaultXiaomiBackAction: XiaomiRemoteButtonAction = .deleteBackward
    static let defaultXiaomiHomeAction: XiaomiRemoteButtonAction = .showDesktop
    static let defaultXiaomiTVAction: XiaomiRemoteButtonAction = .appSwitcher
    static let defaultXiaomiMenuAction: XiaomiRemoteButtonAction = .rightClick

    let configFileURL: URL

    private let lock = NSLock()
    private var _snapshot: ASRConfigSnapshot
    private var lastLoadedModDate: Date?
    private var lastLoadedFileSize: UInt64?
    private var _hasCorruptedConfigOnDisk: Bool = false
    private var _lastLoadError: String? = nil
    private var _didLogCorruptedWriteBlock: Bool = false

    var hasCorruptedConfigOnDisk: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _hasCorruptedConfigOnDisk
    }

    var lastLoadError: String? {
        lock.lock()
        defer { lock.unlock() }
        return _lastLoadError
    }

    /// 注意：初始化阶段绝不访问 KeyInterceptor.shared，避免单例互相初始化死锁
    init(configFileURL: URL = ASRConfig.defaultConfigFileURL, allowUserDefaultsMigration: Bool = true) {
        self.configFileURL = configFileURL
        self._snapshot = .defaults

        let fm = FileManager.default
        if fm.fileExists(atPath: configFileURL.path) {
            do {
                let data = try Data(contentsOf: configFileURL)
                switch Self.decodeConfigJSON(data, fallback: .defaults) {
                case .success(let decoded):
                    self._snapshot = decoded
                    self._hasCorruptedConfigOnDisk = false
                    self._lastLoadError = nil
                case .failure(let error):
                    self._snapshot = .defaults
                    self._hasCorruptedConfigOnDisk = true
                    self._lastLoadError = error.localizedDescription
                }
            } catch {
                self._snapshot = .defaults
                self._hasCorruptedConfigOnDisk = true
                self._lastLoadError = error.localizedDescription
            }
            let meta = Self.readFileMetadata(at: configFileURL)
            self.lastLoadedModDate = meta.modDate
            self.lastLoadedFileSize = meta.size
        } else {
            let initial: ASRConfigSnapshot
            if allowUserDefaultsMigration, let migrated = Self.readMigratedSnapshotFromUserDefaultsIfPresent() {
                initial = migrated
            } else {
                initial = .defaults
            }
            self._snapshot = initial
            if let encoded = try? Self.encodeConfigJSON(initial) {
                try? Self.writeConfigAtomically(encoded, to: configFileURL)
                let meta = Self.readFileMetadata(at: configFileURL)
                self.lastLoadedModDate = meta.modDate
                self.lastLoadedFileSize = meta.size
            }
        }
    }

    // MARK: - 静态纯编解码、合并与安全落盘（便于单元测试）

    /// 三路字段级合并：仅应用设置窗口相对 `loaded` 实际改动过的字段，保留外部在 `latestDisk` 中修改的其他字段（如轮换 API Key）
    /// 若同一字段既被表单修改又被外部文件修改为不同值，则记入 `conflicts`
    static func mergeFormEdits(
        loaded: ASRConfigSnapshot,
        edited: ASRConfigSnapshot,
        latestDisk: ASRConfigSnapshot
    ) -> (merged: ASRConfigSnapshot, conflicts: [String]) {
        var conflicts: [String] = []

        func resolve<T: Equatable>(
            label: String,
            loadedVal: T,
            editedVal: T,
            diskVal: T
        ) -> T {
            guard editedVal != loadedVal else {
                return diskVal
            }
            if diskVal != loadedVal && diskVal != editedVal {
                conflicts.append(label)
            }
            return editedVal
        }

        let merged = ASRConfigSnapshot(
            operatingMode: latestDisk.operatingMode,
            backendType: resolve(label: "默认 ASR 后端", loadedVal: loaded.backendType, editedVal: edited.backendType, diskVal: latestDisk.backendType),
            asrHubBaseURL: resolve(label: "asr-hub Base URL", loadedVal: loaded.asrHubBaseURL, editedVal: edited.asrHubBaseURL, diskVal: latestDisk.asrHubBaseURL),
            asrHubProvider: resolve(label: "asr-hub 识别引擎", loadedVal: loaded.asrHubProvider, editedVal: edited.asrHubProvider, diskVal: latestDisk.asrHubProvider),
            llmPolishEnabled: resolve(label: "启用 LLM 润色", loadedVal: loaded.llmPolishEnabled, editedVal: edited.llmPolishEnabled, diskVal: latestDisk.llmPolishEnabled),
            llmPolishSource: resolve(label: "LLM 润色方式", loadedVal: loaded.llmPolishSource, editedVal: edited.llmPolishSource, diskVal: latestDisk.llmPolishSource),
            clientLLMBaseURL: resolve(label: "客户端直连 LLM Base URL", loadedVal: loaded.clientLLMBaseURL, editedVal: edited.clientLLMBaseURL, diskVal: latestDisk.clientLLMBaseURL),
            clientLLMModel: resolve(label: "客户端直连 LLM Model", loadedVal: loaded.clientLLMModel, editedVal: edited.clientLLMModel, diskVal: latestDisk.clientLLMModel),
            clientLLMAPIKey: resolve(label: "客户端直连 LLM API Key", loadedVal: loaded.clientLLMAPIKey, editedVal: edited.clientLLMAPIKey, diskVal: latestDisk.clientLLMAPIKey),
            clientLLMSystemPrompt: latestDisk.clientLLMSystemPrompt,
            openAIEndpointURL: resolve(label: "OpenAI 兼容接口 URL", loadedVal: loaded.openAIEndpointURL, editedVal: edited.openAIEndpointURL, diskVal: latestDisk.openAIEndpointURL),
            openAIModel: resolve(label: "OpenAI 兼容模型名称", loadedVal: loaded.openAIModel, editedVal: edited.openAIModel, diskVal: latestDisk.openAIModel),
            openAIAPIKey: resolve(label: "OpenAI 兼容 API Key", loadedVal: loaded.openAIAPIKey, editedVal: edited.openAIAPIKey, diskVal: latestDisk.openAIAPIKey),
            soundFeedbackEnabled: latestDisk.soundFeedbackEnabled,
            livePreviewEnabled: latestDisk.livePreviewEnabled,
            holdThresholdMs: resolve(label: "长按阈值", loadedVal: loaded.holdThresholdMs, editedVal: edited.holdThresholdMs, diskVal: latestDisk.holdThresholdMs),
            requestTimeoutSeconds: resolve(label: "基础超时", loadedVal: loaded.requestTimeoutSeconds, editedVal: edited.requestTimeoutSeconds, diskVal: latestDisk.requestTimeoutSeconds),
            isRawF5PassThrough: latestDisk.isRawF5PassThrough,
            remoteTriggerEnabled: resolve(label: "启用远程麦克风触发", loadedVal: loaded.remoteTriggerEnabled, editedVal: edited.remoteTriggerEnabled, diskVal: latestDisk.remoteTriggerEnabled),
            remoteTriggerKey: resolve(label: "远程触发按键", loadedVal: loaded.remoteTriggerKey, editedVal: edited.remoteTriggerKey, diskVal: latestDisk.remoteTriggerKey),
            remoteTriggerRequireSyntheticMarker: resolve(label: "要求虚拟事件标记", loadedVal: loaded.remoteTriggerRequireSyntheticMarker, editedVal: edited.remoteTriggerRequireSyntheticMarker, diskVal: latestDisk.remoteTriggerRequireSyntheticMarker),
            remoteTriggerEventUserData: resolve(label: "远程事件标记值", loadedVal: loaded.remoteTriggerEventUserData, editedVal: edited.remoteTriggerEventUserData, diskVal: latestDisk.remoteTriggerEventUserData),
            remoteInputDeviceUID: resolve(label: "远程麦克风设备 UID", loadedVal: loaded.remoteInputDeviceUID, editedVal: edited.remoteInputDeviceUID, diskVal: latestDisk.remoteInputDeviceUID),
            remoteTailDrainMs: resolve(label: "远程尾音排空延迟", loadedVal: loaded.remoteTailDrainMs, editedVal: edited.remoteTailDrainMs, diskVal: latestDisk.remoteTailDrainMs),
            keyboardAvoidRemoteInputDevice: resolve(label: "键盘触发避让远程麦克风", loadedVal: loaded.keyboardAvoidRemoteInputDevice, editedVal: edited.keyboardAvoidRemoteInputDevice, diskVal: latestDisk.keyboardAvoidRemoteInputDevice),
            xiaomiDirectBLEEnabled: resolve(label: "启用小米遥控器直连", loadedVal: loaded.xiaomiDirectBLEEnabled, editedVal: edited.xiaomiDirectBLEEnabled, diskVal: latestDisk.xiaomiDirectBLEEnabled),
            xiaomiRemotePeripheralUUID: resolve(label: "小米遥控器蓝牙 UUID", loadedVal: loaded.xiaomiRemotePeripheralUUID, editedVal: edited.xiaomiRemotePeripheralUUID, diskVal: latestDisk.xiaomiRemotePeripheralUUID),
            xiaomiRemoteKeyMappingEnabled: resolve(label: "启用小米遥控器按键映射", loadedVal: loaded.xiaomiRemoteKeyMappingEnabled, editedVal: edited.xiaomiRemoteKeyMappingEnabled, diskVal: latestDisk.xiaomiRemoteKeyMappingEnabled),
            xiaomiPowerAction: resolve(label: "小米遥控器电源键动作", loadedVal: loaded.xiaomiPowerAction, editedVal: edited.xiaomiPowerAction, diskVal: latestDisk.xiaomiPowerAction),
            xiaomiBackAction: resolve(label: "小米遥控器返回键动作", loadedVal: loaded.xiaomiBackAction, editedVal: edited.xiaomiBackAction, diskVal: latestDisk.xiaomiBackAction),
            xiaomiHomeAction: resolve(label: "小米遥控器主页键动作", loadedVal: loaded.xiaomiHomeAction, editedVal: edited.xiaomiHomeAction, diskVal: latestDisk.xiaomiHomeAction),
            xiaomiTVAction: resolve(label: "小米遥控器直播键动作", loadedVal: loaded.xiaomiTVAction, editedVal: edited.xiaomiTVAction, diskVal: latestDisk.xiaomiTVAction),
            xiaomiMenuAction: resolve(label: "小米遥控器菜单键动作", loadedVal: loaded.xiaomiMenuAction, editedVal: edited.xiaomiMenuAction, diskVal: latestDisk.xiaomiMenuAction)
        )

        return (merged, conflicts)
    }

    static func encodeConfigJSON(_ snapshot: ASRConfigSnapshot) throws -> Data {
        let dict: [String: Any] = [
            "operatingMode": snapshot.operatingMode.rawValue,
            "backendType": snapshot.backendType.rawValue,
            "asrHubBaseURL": snapshot.asrHubBaseURL,
            "asrHubProvider": snapshot.asrHubProvider.rawValue,
            "llmPolishEnabled": snapshot.llmPolishEnabled,
            "llmPolishSource": snapshot.llmPolishSource.rawValue,
            "clientLLMBaseURL": snapshot.clientLLMBaseURL,
            "clientLLMModel": snapshot.clientLLMModel,
            "clientLLMAPIKey": snapshot.clientLLMAPIKey,
            "clientLLMSystemPrompt": snapshot.clientLLMSystemPrompt,
            "openAIEndpointURL": snapshot.openAIEndpointURL,
            "openAIModel": snapshot.openAIModel,
            "openAIAPIKey": snapshot.openAIAPIKey,
            "soundFeedbackEnabled": snapshot.soundFeedbackEnabled,
            "livePreviewEnabled": snapshot.livePreviewEnabled,
            "holdThresholdMs": snapshot.holdThresholdMs,
            "requestTimeoutSeconds": snapshot.requestTimeoutSeconds,
            "isRawF5PassThrough": snapshot.isRawF5PassThrough,
            "remoteTriggerEnabled": snapshot.remoteTriggerEnabled,
            "remoteTriggerKey": snapshot.remoteTriggerKey.rawValue,
            "remoteTriggerRequireSyntheticMarker": snapshot.remoteTriggerRequireSyntheticMarker,
            "remoteTriggerEventUserData": snapshot.remoteTriggerEventUserData,
            "remoteInputDeviceUID": snapshot.normalizedRemoteInputDeviceUID,
            "remoteTailDrainMs": min(max(snapshot.remoteTailDrainMs, 0), 600),
            "keyboardAvoidRemoteInputDevice": snapshot.keyboardAvoidRemoteInputDevice,
            "xiaomiDirectBLEEnabled": snapshot.xiaomiDirectBLEEnabled,
            "xiaomiRemotePeripheralUUID": snapshot.xiaomiRemotePeripheralUUID.trimmingCharacters(in: .whitespacesAndNewlines),
            "xiaomiRemoteKeyMappingEnabled": snapshot.xiaomiRemoteKeyMappingEnabled,
            "xiaomiPowerAction": snapshot.xiaomiPowerAction.rawValue,
            "xiaomiBackAction": snapshot.xiaomiBackAction.rawValue,
            "xiaomiHomeAction": snapshot.xiaomiHomeAction.rawValue,
            "xiaomiTVAction": snapshot.xiaomiTVAction.rawValue,
            "xiaomiMenuAction": snapshot.xiaomiMenuAction.rawValue
        ]
        var data = try JSONSerialization.data(
            withJSONObject: dict,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        data.append(0x0A) // trailing newline
        return data
    }

    static func decodeConfigJSON(
        _ data: Data,
        fallback: ASRConfigSnapshot = .defaults
    ) -> Result<ASRConfigSnapshot, Error> {
        do {
            let obj = try JSONSerialization.jsonObject(with: data, options: [])
            guard let dict = obj as? [String: Any] else {
                return .failure(NSError(domain: "ASRConfig", code: -1, userInfo: [NSLocalizedDescriptionKey: "config.json 顶层必须为 JSON 对象"]))
            }

            let mode = (dict["operatingMode"] as? String).flatMap(OperatingMode.init(rawValue:)) ?? fallback.operatingMode
            let backend = (dict["backendType"] as? String).flatMap(ASRBackendType.init(rawValue:)) ?? fallback.backendType

            let rawHubURL = ((dict["asrHubBaseURL"] as? String) ?? fallback.asrHubBaseURL)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let hubURL = rawHubURL.isEmpty ? defaultASRHubBaseURL : rawHubURL

            let provider = (dict["asrHubProvider"] as? String).flatMap(ASRHubProvider.init(rawValue:)) ?? fallback.asrHubProvider
            let llmPolishEnabled = parseBool(dict["llmPolishEnabled"]) ?? fallback.llmPolishEnabled
            let llmPolishSource = (dict["llmPolishSource"] as? String).flatMap(LLMPolishSource.init(rawValue:)) ?? fallback.llmPolishSource

            let rawClientURL = ((dict["clientLLMBaseURL"] as? String) ?? fallback.clientLLMBaseURL)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let clientLLMBaseURL = rawClientURL.isEmpty ? defaultClientLLMBaseURL : rawClientURL

            let rawClientModel = ((dict["clientLLMModel"] as? String) ?? fallback.clientLLMModel)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let clientLLMModel = rawClientModel.isEmpty ? defaultClientLLMModel : rawClientModel

            let clientLLMAPIKey = ((dict["clientLLMAPIKey"] as? String) ?? fallback.clientLLMAPIKey)
                .trimmingCharacters(in: .whitespacesAndNewlines)

            let rawPrompt = ((dict["clientLLMSystemPrompt"] as? String) ?? fallback.clientLLMSystemPrompt)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let clientLLMSystemPrompt = rawPrompt.isEmpty ? defaultClientLLMSystemPrompt : rawPrompt

            let rawOpenAIURL = ((dict["openAIEndpointURL"] as? String) ?? fallback.openAIEndpointURL)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let openAIURL = rawOpenAIURL.isEmpty ? defaultOpenAIEndpointURL : rawOpenAIURL

            let rawOpenAIModel = ((dict["openAIModel"] as? String) ?? fallback.openAIModel)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let openAIModel = rawOpenAIModel.isEmpty ? defaultOpenAIModel : rawOpenAIModel

            let openAIAPIKey = ((dict["openAIAPIKey"] as? String) ?? fallback.openAIAPIKey)
                .trimmingCharacters(in: .whitespacesAndNewlines)

            let soundFeedback = parseBool(dict["soundFeedbackEnabled"]) ?? fallback.soundFeedbackEnabled
            let livePreview = parseBool(dict["livePreviewEnabled"]) ?? fallback.livePreviewEnabled
            let rawThreshold = parseInt(dict["holdThresholdMs"]) ?? fallback.holdThresholdMs
            let clampedThreshold = min(max(rawThreshold > 0 ? rawThreshold : defaultHoldThresholdMs, 150), 2000)

            let rawTimeout = parseDouble(dict["requestTimeoutSeconds"]) ?? fallback.requestTimeoutSeconds
            let clampedTimeout = rawTimeout > 0 ? min(max(rawTimeout, 15.0), 360.0) : defaultRequestTimeoutSeconds

            let isRawF5PassThrough = parseBool(dict["isRawF5PassThrough"]) ?? fallback.isRawF5PassThrough

            let remoteTriggerEnabled = parseBool(dict["remoteTriggerEnabled"]) ?? fallback.remoteTriggerEnabled
            let remoteTriggerKey = (dict["remoteTriggerKey"] as? String).flatMap(RemoteTriggerKey.init(rawValue:)) ?? fallback.remoteTriggerKey
            let remoteTriggerRequireSyntheticMarker = parseBool(dict["remoteTriggerRequireSyntheticMarker"]) ?? fallback.remoteTriggerRequireSyntheticMarker
            let remoteTriggerEventUserData = parseInt64(dict["remoteTriggerEventUserData"]) ?? fallback.remoteTriggerEventUserData
            let rawRemoteInputUID = ((dict["remoteInputDeviceUID"] as? String) ?? fallback.remoteInputDeviceUID)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let remoteInputDeviceUID = rawRemoteInputUID.isEmpty ? defaultRemoteInputDeviceUID : rawRemoteInputUID
            let rawRemoteTailDrainMs = parseInt(dict["remoteTailDrainMs"]) ?? fallback.remoteTailDrainMs
            let clampedRemoteTailDrainMs = min(max(rawRemoteTailDrainMs, 0), 600)
            let keyboardAvoidRemoteInputDevice = parseBool(dict["keyboardAvoidRemoteInputDevice"]) ?? fallback.keyboardAvoidRemoteInputDevice
            let xiaomiDirectBLEEnabled = parseBool(dict["xiaomiDirectBLEEnabled"]) ?? fallback.xiaomiDirectBLEEnabled
            let xiaomiRemotePeripheralUUID = ((dict["xiaomiRemotePeripheralUUID"] as? String) ?? fallback.xiaomiRemotePeripheralUUID)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let xiaomiRemoteKeyMappingEnabled = parseBool(dict["xiaomiRemoteKeyMappingEnabled"]) ?? fallback.xiaomiRemoteKeyMappingEnabled
            let xiaomiPowerAction = (dict["xiaomiPowerAction"] as? String).flatMap(XiaomiRemoteButtonAction.init(rawValue:)) ?? fallback.xiaomiPowerAction
            let xiaomiBackAction = (dict["xiaomiBackAction"] as? String).flatMap(XiaomiRemoteButtonAction.init(rawValue:)) ?? fallback.xiaomiBackAction
            let xiaomiHomeAction = (dict["xiaomiHomeAction"] as? String).flatMap(XiaomiRemoteButtonAction.init(rawValue:)) ?? fallback.xiaomiHomeAction
            let xiaomiTVAction = (dict["xiaomiTVAction"] as? String).flatMap(XiaomiRemoteButtonAction.init(rawValue:)) ?? fallback.xiaomiTVAction
            let xiaomiMenuAction = (dict["xiaomiMenuAction"] as? String).flatMap(XiaomiRemoteButtonAction.init(rawValue:)) ?? fallback.xiaomiMenuAction

            return .success(
                ASRConfigSnapshot(
                    operatingMode: mode,
                    backendType: backend,
                    asrHubBaseURL: hubURL,
                    asrHubProvider: provider,
                    llmPolishEnabled: llmPolishEnabled,
                    llmPolishSource: llmPolishSource,
                    clientLLMBaseURL: clientLLMBaseURL,
                    clientLLMModel: clientLLMModel,
                    clientLLMAPIKey: clientLLMAPIKey,
                    clientLLMSystemPrompt: clientLLMSystemPrompt,
                    openAIEndpointURL: openAIURL,
                    openAIModel: openAIModel,
                    openAIAPIKey: openAIAPIKey,
                    soundFeedbackEnabled: soundFeedback,
                    livePreviewEnabled: livePreview,
                    holdThresholdMs: clampedThreshold,
                    requestTimeoutSeconds: clampedTimeout,
                    isRawF5PassThrough: isRawF5PassThrough,
                    remoteTriggerEnabled: remoteTriggerEnabled,
                    remoteTriggerKey: remoteTriggerKey,
                    remoteTriggerRequireSyntheticMarker: remoteTriggerRequireSyntheticMarker,
                    remoteTriggerEventUserData: remoteTriggerEventUserData,
                    remoteInputDeviceUID: remoteInputDeviceUID,
                    remoteTailDrainMs: clampedRemoteTailDrainMs,
                    keyboardAvoidRemoteInputDevice: keyboardAvoidRemoteInputDevice,
                    xiaomiDirectBLEEnabled: xiaomiDirectBLEEnabled,
                    xiaomiRemotePeripheralUUID: xiaomiRemotePeripheralUUID,
                    xiaomiRemoteKeyMappingEnabled: xiaomiRemoteKeyMappingEnabled,
                    xiaomiPowerAction: xiaomiPowerAction,
                    xiaomiBackAction: xiaomiBackAction,
                    xiaomiHomeAction: xiaomiHomeAction,
                    xiaomiTVAction: xiaomiTVAction,
                    xiaomiMenuAction: xiaomiMenuAction
                )
            )
        } catch {
            return .failure(error)
        }
    }

    /// 创建 0700 父目录，并以 0600 权限临时文件 + fsync + rename 原子写入配置文件，杜绝密钥权限窗口泄漏
    static func writeConfigAtomically(_ data: Data, to fileURL: URL) throws {
        let fm = FileManager.default
        let dirURL = fileURL.deletingLastPathComponent()
        try fm.createDirectory(
            at: dirURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: NSNumber(value: Int16(0o700))]
        )
        try? fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o700))], ofItemAtPath: dirURL.path)

        let tempURL = dirURL.appendingPathComponent(".config.json.tmp.\(UUID().uuidString)")
        let fd = open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL, mode_t(0o600))
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "无法创建临时配置文件"])
        }

        var wroteAll = false
        defer {
            close(fd)
            if !wroteAll {
                try? fm.removeItem(at: tempURL)
            }
        }

        try data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var totalWritten = 0
            while totalWritten < rawBuf.count {
                let written = Darwin.write(fd, base.advanced(by: totalWritten), rawBuf.count - totalWritten)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "写入配置文件失败"])
                }
                totalWritten += written
            }
        }

        _ = fsync(fd)
        _ = fchmod(fd, mode_t(0o600))
        wroteAll = true

        if Darwin.rename(tempURL.path, fileURL.path) != 0 {
            let errCode = Int(errno)
            try? fm.removeItem(at: tempURL)
            throw NSError(domain: NSPOSIXErrorDomain, code: errCode, userInfo: [NSLocalizedDescriptionKey: "原子替换配置文件失败"])
        }
    }

    private static func parseBool(_ val: Any?) -> Bool? {
        guard let num = val as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() else {
            return nil
        }
        return num.boolValue
    }

    private static func parseInt(_ val: Any?) -> Int? {
        guard let num = val as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else {
            return nil
        }
        return num.intValue
    }

    private static func parseInt64(_ val: Any?) -> Int64? {
        if let num = val as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() {
            return num.int64Value
        }
        if let str = val as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("0x") || trimmed.hasPrefix("0X") {
                return Int64(trimmed.dropFirst(2), radix: 16)
            }
            return Int64(trimmed)
        }
        return nil
    }

    private static func parseDouble(_ val: Any?) -> Double? {
        guard let num = val as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else {
            return nil
        }
        return num.doubleValue
    }

    private static func readFileMetadata(at url: URL) -> (modDate: Date?, size: UInt64?) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return (nil, nil)
        }
        let modDate = attrs[.modificationDate] as? Date
        let size = (attrs[.size] as? NSNumber)?.uint64Value
        return (modDate, size)
    }

    private static func readMigratedSnapshotFromUserDefaultsIfPresent() -> ASRConfigSnapshot? {
        let defaults = UserDefaults.standard
        let allKeys = [
            operatingModeKey, backendTypeKey, asrHubBaseURLKey, asrHubProviderKey,
            llmPolishEnabledKey, llmPolishSourceKey, clientLLMBaseURLKey, clientLLMModelKey,
            clientLLMAPIKeyKey, clientLLMSystemPromptKey, openAIEndpointURLKey, openAIModelKey,
            openAIAPIKeyKey, soundFeedbackEnabledKey, holdThresholdMsKey, requestTimeoutSecondsKey,
            rawF5PassThroughKey
        ]
        guard allKeys.contains(where: { defaults.object(forKey: $0) != nil }) else {
            return nil
        }

        let d = ASRConfigSnapshot.defaults
        let mode = defaults.string(forKey: operatingModeKey).flatMap(OperatingMode.init(rawValue:)) ?? d.operatingMode
        let backend = defaults.string(forKey: backendTypeKey).flatMap(ASRBackendType.init(rawValue:)) ?? d.backendType

        let rawHubURL = (defaults.string(forKey: asrHubBaseURLKey) ?? d.asrHubBaseURL).trimmingCharacters(in: .whitespacesAndNewlines)
        let hubURL = rawHubURL.isEmpty ? defaultASRHubBaseURL : rawHubURL

        let provider = defaults.string(forKey: asrHubProviderKey).flatMap(ASRHubProvider.init(rawValue:)) ?? d.asrHubProvider
        let llmPolish = defaults.object(forKey: llmPolishEnabledKey) != nil ? defaults.bool(forKey: llmPolishEnabledKey) : d.llmPolishEnabled
        let llmSource = defaults.string(forKey: llmPolishSourceKey).flatMap(LLMPolishSource.init(rawValue:)) ?? d.llmPolishSource

        let rawClientURL = (defaults.string(forKey: clientLLMBaseURLKey) ?? d.clientLLMBaseURL).trimmingCharacters(in: .whitespacesAndNewlines)
        let clientURL = rawClientURL.isEmpty ? defaultClientLLMBaseURL : rawClientURL

        let rawClientModel = (defaults.string(forKey: clientLLMModelKey) ?? d.clientLLMModel).trimmingCharacters(in: .whitespacesAndNewlines)
        let clientModel = rawClientModel.isEmpty ? defaultClientLLMModel : rawClientModel

        let clientKey = (defaults.string(forKey: clientLLMAPIKeyKey) ?? d.clientLLMAPIKey).trimmingCharacters(in: .whitespacesAndNewlines)
        let rawPrompt = (defaults.string(forKey: clientLLMSystemPromptKey) ?? d.clientLLMSystemPrompt).trimmingCharacters(in: .whitespacesAndNewlines)
        let clientPrompt = rawPrompt.isEmpty ? defaultClientLLMSystemPrompt : rawPrompt

        let rawOpenAIURL = (defaults.string(forKey: openAIEndpointURLKey) ?? d.openAIEndpointURL).trimmingCharacters(in: .whitespacesAndNewlines)
        let openAIURL = rawOpenAIURL.isEmpty ? defaultOpenAIEndpointURL : rawOpenAIURL

        let rawOpenAIModel = (defaults.string(forKey: openAIModelKey) ?? d.openAIModel).trimmingCharacters(in: .whitespacesAndNewlines)
        let openAIModel = rawOpenAIModel.isEmpty ? defaultOpenAIModel : rawOpenAIModel

        let openAIKey = (defaults.string(forKey: openAIAPIKeyKey) ?? d.openAIAPIKey).trimmingCharacters(in: .whitespacesAndNewlines)
        let soundFeedback = defaults.object(forKey: soundFeedbackEnabledKey) != nil ? defaults.bool(forKey: soundFeedbackEnabledKey) : d.soundFeedbackEnabled
        let livePreview = defaults.object(forKey: livePreviewEnabledKey) != nil ? defaults.bool(forKey: livePreviewEnabledKey) : d.livePreviewEnabled

        let rawThreshold = defaults.object(forKey: holdThresholdMsKey) != nil ? defaults.integer(forKey: holdThresholdMsKey) : d.holdThresholdMs
        let clampedThreshold = min(max(rawThreshold > 0 ? rawThreshold : defaultHoldThresholdMs, 150), 2000)

        let rawTimeout = defaults.object(forKey: requestTimeoutSecondsKey) != nil ? defaults.double(forKey: requestTimeoutSecondsKey) : d.requestTimeoutSeconds
        let clampedTimeout = rawTimeout > 0 ? min(max(rawTimeout, 15.0), 360.0) : defaultRequestTimeoutSeconds

        let rawF5 = defaults.object(forKey: rawF5PassThroughKey) != nil ? defaults.bool(forKey: rawF5PassThroughKey) : d.isRawF5PassThrough

        return ASRConfigSnapshot(
            operatingMode: mode,
            backendType: backend,
            asrHubBaseURL: hubURL,
            asrHubProvider: provider,
            llmPolishEnabled: llmPolish,
            llmPolishSource: llmSource,
            clientLLMBaseURL: clientURL,
            clientLLMModel: clientModel,
            clientLLMAPIKey: clientKey,
            clientLLMSystemPrompt: clientPrompt,
            openAIEndpointURL: openAIURL,
            openAIModel: openAIModel,
            openAIAPIKey: openAIKey,
            soundFeedbackEnabled: soundFeedback,
            livePreviewEnabled: livePreview,
            holdThresholdMs: clampedThreshold,
            requestTimeoutSeconds: clampedTimeout,
            isRawF5PassThrough: rawF5
        )
    }

    // MARK: - 线程安全读取与持久化

    func snapshot() -> ASRConfigSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return _snapshot
    }

    @discardableResult
    func ensureConfigFileExists() -> URL {
        lock.lock()
        let current = _snapshot
        lock.unlock()

        if !FileManager.default.fileExists(atPath: configFileURL.path) {
            persist(current)
        }
        return configFileURL
    }

    @discardableResult
    func saveSnapshot(_ snapshot: ASRConfigSnapshot, allowOverwriteCorrupted: Bool = false) -> Bool {
        lock.lock()
        let old = _snapshot
        _snapshot = snapshot
        lock.unlock()

        let didWrite = persist(snapshot, allowOverwriteCorrupted: allowOverwriteCorrupted)
        if didWrite && old != snapshot {
            KeyInterceptor.shared.log(
                "[ASRConfig] 配置已保存: mode=\(snapshot.operatingMode.rawValue), target=\(snapshot.logSafeTargetDescription), sound=\(snapshot.soundFeedbackEnabled), livePreview=\(snapshot.livePreviewEnabled), rawF5=\(snapshot.isRawF5PassThrough), holdThresholdMs=\(snapshot.holdThresholdMs), baseTimeoutSec=\(String(format: "%.1f", snapshot.requestTimeoutSeconds)), remoteTrigger=\(snapshot.remoteTriggerEnabled)"
            )
        }
        return didWrite
    }

    var operatingMode: OperatingMode {
        get { snapshot().operatingMode }
        set {
            mutateAndPersist { cur in
                ASRConfigSnapshot(
                    operatingMode: newValue,
                    backendType: cur.backendType,
                    asrHubBaseURL: cur.asrHubBaseURL,
                    asrHubProvider: cur.asrHubProvider,
                    llmPolishEnabled: cur.llmPolishEnabled,
                    llmPolishSource: cur.llmPolishSource,
                    clientLLMBaseURL: cur.clientLLMBaseURL,
                    clientLLMModel: cur.clientLLMModel,
                    clientLLMAPIKey: cur.clientLLMAPIKey,
                    clientLLMSystemPrompt: cur.clientLLMSystemPrompt,
                    openAIEndpointURL: cur.openAIEndpointURL,
                    openAIModel: cur.openAIModel,
                    openAIAPIKey: cur.openAIAPIKey,
                    soundFeedbackEnabled: cur.soundFeedbackEnabled,
                    livePreviewEnabled: cur.livePreviewEnabled,
                    holdThresholdMs: cur.holdThresholdMs,
                    requestTimeoutSeconds: cur.requestTimeoutSeconds,
                    isRawF5PassThrough: cur.isRawF5PassThrough,
                    remoteTriggerEnabled: cur.remoteTriggerEnabled,
                    remoteTriggerKey: cur.remoteTriggerKey,
                    remoteTriggerRequireSyntheticMarker: cur.remoteTriggerRequireSyntheticMarker,
                    remoteTriggerEventUserData: cur.remoteTriggerEventUserData,
                    remoteInputDeviceUID: cur.remoteInputDeviceUID,
                    remoteTailDrainMs: cur.remoteTailDrainMs,
                    keyboardAvoidRemoteInputDevice: cur.keyboardAvoidRemoteInputDevice,
                    xiaomiDirectBLEEnabled: cur.xiaomiDirectBLEEnabled,
                    xiaomiRemotePeripheralUUID: cur.xiaomiRemotePeripheralUUID,
                    xiaomiRemoteKeyMappingEnabled: cur.xiaomiRemoteKeyMappingEnabled,
                    xiaomiPowerAction: cur.xiaomiPowerAction,
                    xiaomiBackAction: cur.xiaomiBackAction,
                    xiaomiHomeAction: cur.xiaomiHomeAction,
                    xiaomiTVAction: cur.xiaomiTVAction,
                    xiaomiMenuAction: cur.xiaomiMenuAction
                )
            }
        }
    }

    var backendType: ASRBackendType {
        get { snapshot().backendType }
        set {
            mutateAndPersist { cur in
                ASRConfigSnapshot(
                    operatingMode: cur.operatingMode,
                    backendType: newValue,
                    asrHubBaseURL: cur.asrHubBaseURL,
                    asrHubProvider: cur.asrHubProvider,
                    llmPolishEnabled: cur.llmPolishEnabled,
                    llmPolishSource: cur.llmPolishSource,
                    clientLLMBaseURL: cur.clientLLMBaseURL,
                    clientLLMModel: cur.clientLLMModel,
                    clientLLMAPIKey: cur.clientLLMAPIKey,
                    clientLLMSystemPrompt: cur.clientLLMSystemPrompt,
                    openAIEndpointURL: cur.openAIEndpointURL,
                    openAIModel: cur.openAIModel,
                    openAIAPIKey: cur.openAIAPIKey,
                    soundFeedbackEnabled: cur.soundFeedbackEnabled,
                    livePreviewEnabled: cur.livePreviewEnabled,
                    holdThresholdMs: cur.holdThresholdMs,
                    requestTimeoutSeconds: cur.requestTimeoutSeconds,
                    isRawF5PassThrough: cur.isRawF5PassThrough,
                    remoteTriggerEnabled: cur.remoteTriggerEnabled,
                    remoteTriggerKey: cur.remoteTriggerKey,
                    remoteTriggerRequireSyntheticMarker: cur.remoteTriggerRequireSyntheticMarker,
                    remoteTriggerEventUserData: cur.remoteTriggerEventUserData,
                    remoteInputDeviceUID: cur.remoteInputDeviceUID,
                    remoteTailDrainMs: cur.remoteTailDrainMs,
                    keyboardAvoidRemoteInputDevice: cur.keyboardAvoidRemoteInputDevice,
                    xiaomiDirectBLEEnabled: cur.xiaomiDirectBLEEnabled,
                    xiaomiRemotePeripheralUUID: cur.xiaomiRemotePeripheralUUID,
                    xiaomiRemoteKeyMappingEnabled: cur.xiaomiRemoteKeyMappingEnabled,
                    xiaomiPowerAction: cur.xiaomiPowerAction,
                    xiaomiBackAction: cur.xiaomiBackAction,
                    xiaomiHomeAction: cur.xiaomiHomeAction,
                    xiaomiTVAction: cur.xiaomiTVAction,
                    xiaomiMenuAction: cur.xiaomiMenuAction
                )
            }
        }
    }

    var asrHubProvider: ASRHubProvider {
        get { snapshot().asrHubProvider }
        set {
            mutateAndPersist { cur in
                ASRConfigSnapshot(
                    operatingMode: cur.operatingMode,
                    backendType: cur.backendType,
                    asrHubBaseURL: cur.asrHubBaseURL,
                    asrHubProvider: newValue,
                    llmPolishEnabled: cur.llmPolishEnabled,
                    llmPolishSource: cur.llmPolishSource,
                    clientLLMBaseURL: cur.clientLLMBaseURL,
                    clientLLMModel: cur.clientLLMModel,
                    clientLLMAPIKey: cur.clientLLMAPIKey,
                    clientLLMSystemPrompt: cur.clientLLMSystemPrompt,
                    openAIEndpointURL: cur.openAIEndpointURL,
                    openAIModel: cur.openAIModel,
                    openAIAPIKey: cur.openAIAPIKey,
                    soundFeedbackEnabled: cur.soundFeedbackEnabled,
                    livePreviewEnabled: cur.livePreviewEnabled,
                    holdThresholdMs: cur.holdThresholdMs,
                    requestTimeoutSeconds: cur.requestTimeoutSeconds,
                    isRawF5PassThrough: cur.isRawF5PassThrough,
                    remoteTriggerEnabled: cur.remoteTriggerEnabled,
                    remoteTriggerKey: cur.remoteTriggerKey,
                    remoteTriggerRequireSyntheticMarker: cur.remoteTriggerRequireSyntheticMarker,
                    remoteTriggerEventUserData: cur.remoteTriggerEventUserData,
                    remoteInputDeviceUID: cur.remoteInputDeviceUID,
                    remoteTailDrainMs: cur.remoteTailDrainMs,
                    keyboardAvoidRemoteInputDevice: cur.keyboardAvoidRemoteInputDevice,
                    xiaomiDirectBLEEnabled: cur.xiaomiDirectBLEEnabled,
                    xiaomiRemotePeripheralUUID: cur.xiaomiRemotePeripheralUUID,
                    xiaomiRemoteKeyMappingEnabled: cur.xiaomiRemoteKeyMappingEnabled,
                    xiaomiPowerAction: cur.xiaomiPowerAction,
                    xiaomiBackAction: cur.xiaomiBackAction,
                    xiaomiHomeAction: cur.xiaomiHomeAction,
                    xiaomiTVAction: cur.xiaomiTVAction,
                    xiaomiMenuAction: cur.xiaomiMenuAction
                )
            }
        }
    }

    var llmPolishEnabled: Bool {
        get { snapshot().llmPolishEnabled }
        set {
            mutateAndPersist { cur in
                ASRConfigSnapshot(
                    operatingMode: cur.operatingMode,
                    backendType: cur.backendType,
                    asrHubBaseURL: cur.asrHubBaseURL,
                    asrHubProvider: cur.asrHubProvider,
                    llmPolishEnabled: newValue,
                    llmPolishSource: cur.llmPolishSource,
                    clientLLMBaseURL: cur.clientLLMBaseURL,
                    clientLLMModel: cur.clientLLMModel,
                    clientLLMAPIKey: cur.clientLLMAPIKey,
                    clientLLMSystemPrompt: cur.clientLLMSystemPrompt,
                    openAIEndpointURL: cur.openAIEndpointURL,
                    openAIModel: cur.openAIModel,
                    openAIAPIKey: cur.openAIAPIKey,
                    soundFeedbackEnabled: cur.soundFeedbackEnabled,
                    livePreviewEnabled: cur.livePreviewEnabled,
                    holdThresholdMs: cur.holdThresholdMs,
                    requestTimeoutSeconds: cur.requestTimeoutSeconds,
                    isRawF5PassThrough: cur.isRawF5PassThrough,
                    remoteTriggerEnabled: cur.remoteTriggerEnabled,
                    remoteTriggerKey: cur.remoteTriggerKey,
                    remoteTriggerRequireSyntheticMarker: cur.remoteTriggerRequireSyntheticMarker,
                    remoteTriggerEventUserData: cur.remoteTriggerEventUserData,
                    remoteInputDeviceUID: cur.remoteInputDeviceUID,
                    remoteTailDrainMs: cur.remoteTailDrainMs,
                    keyboardAvoidRemoteInputDevice: cur.keyboardAvoidRemoteInputDevice,
                    xiaomiDirectBLEEnabled: cur.xiaomiDirectBLEEnabled,
                    xiaomiRemotePeripheralUUID: cur.xiaomiRemotePeripheralUUID,
                    xiaomiRemoteKeyMappingEnabled: cur.xiaomiRemoteKeyMappingEnabled,
                    xiaomiPowerAction: cur.xiaomiPowerAction,
                    xiaomiBackAction: cur.xiaomiBackAction,
                    xiaomiHomeAction: cur.xiaomiHomeAction,
                    xiaomiTVAction: cur.xiaomiTVAction,
                    xiaomiMenuAction: cur.xiaomiMenuAction
                )
            }
        }
    }

    var llmPolishSource: LLMPolishSource {
        get { snapshot().llmPolishSource }
        set {
            mutateAndPersist { cur in
                ASRConfigSnapshot(
                    operatingMode: cur.operatingMode,
                    backendType: cur.backendType,
                    asrHubBaseURL: cur.asrHubBaseURL,
                    asrHubProvider: cur.asrHubProvider,
                    llmPolishEnabled: cur.llmPolishEnabled,
                    llmPolishSource: newValue,
                    clientLLMBaseURL: cur.clientLLMBaseURL,
                    clientLLMModel: cur.clientLLMModel,
                    clientLLMAPIKey: cur.clientLLMAPIKey,
                    clientLLMSystemPrompt: cur.clientLLMSystemPrompt,
                    openAIEndpointURL: cur.openAIEndpointURL,
                    openAIModel: cur.openAIModel,
                    openAIAPIKey: cur.openAIAPIKey,
                    soundFeedbackEnabled: cur.soundFeedbackEnabled,
                    livePreviewEnabled: cur.livePreviewEnabled,
                    holdThresholdMs: cur.holdThresholdMs,
                    requestTimeoutSeconds: cur.requestTimeoutSeconds,
                    isRawF5PassThrough: cur.isRawF5PassThrough,
                    remoteTriggerEnabled: cur.remoteTriggerEnabled,
                    remoteTriggerKey: cur.remoteTriggerKey,
                    remoteTriggerRequireSyntheticMarker: cur.remoteTriggerRequireSyntheticMarker,
                    remoteTriggerEventUserData: cur.remoteTriggerEventUserData,
                    remoteInputDeviceUID: cur.remoteInputDeviceUID,
                    remoteTailDrainMs: cur.remoteTailDrainMs,
                    keyboardAvoidRemoteInputDevice: cur.keyboardAvoidRemoteInputDevice,
                    xiaomiDirectBLEEnabled: cur.xiaomiDirectBLEEnabled,
                    xiaomiRemotePeripheralUUID: cur.xiaomiRemotePeripheralUUID,
                    xiaomiRemoteKeyMappingEnabled: cur.xiaomiRemoteKeyMappingEnabled,
                    xiaomiPowerAction: cur.xiaomiPowerAction,
                    xiaomiBackAction: cur.xiaomiBackAction,
                    xiaomiHomeAction: cur.xiaomiHomeAction,
                    xiaomiTVAction: cur.xiaomiTVAction,
                    xiaomiMenuAction: cur.xiaomiMenuAction
                )
            }
        }
    }

    var soundFeedbackEnabled: Bool {
        get { snapshot().soundFeedbackEnabled }
        set {
            mutateAndPersist { cur in
                ASRConfigSnapshot(
                    operatingMode: cur.operatingMode,
                    backendType: cur.backendType,
                    asrHubBaseURL: cur.asrHubBaseURL,
                    asrHubProvider: cur.asrHubProvider,
                    llmPolishEnabled: cur.llmPolishEnabled,
                    llmPolishSource: cur.llmPolishSource,
                    clientLLMBaseURL: cur.clientLLMBaseURL,
                    clientLLMModel: cur.clientLLMModel,
                    clientLLMAPIKey: cur.clientLLMAPIKey,
                    clientLLMSystemPrompt: cur.clientLLMSystemPrompt,
                    openAIEndpointURL: cur.openAIEndpointURL,
                    openAIModel: cur.openAIModel,
                    openAIAPIKey: cur.openAIAPIKey,
                    soundFeedbackEnabled: newValue,
                    livePreviewEnabled: cur.livePreviewEnabled,
                    holdThresholdMs: cur.holdThresholdMs,
                    requestTimeoutSeconds: cur.requestTimeoutSeconds,
                    isRawF5PassThrough: cur.isRawF5PassThrough,
                    remoteTriggerEnabled: cur.remoteTriggerEnabled,
                    remoteTriggerKey: cur.remoteTriggerKey,
                    remoteTriggerRequireSyntheticMarker: cur.remoteTriggerRequireSyntheticMarker,
                    remoteTriggerEventUserData: cur.remoteTriggerEventUserData,
                    remoteInputDeviceUID: cur.remoteInputDeviceUID,
                    remoteTailDrainMs: cur.remoteTailDrainMs,
                    keyboardAvoidRemoteInputDevice: cur.keyboardAvoidRemoteInputDevice,
                    xiaomiDirectBLEEnabled: cur.xiaomiDirectBLEEnabled,
                    xiaomiRemotePeripheralUUID: cur.xiaomiRemotePeripheralUUID,
                    xiaomiRemoteKeyMappingEnabled: cur.xiaomiRemoteKeyMappingEnabled,
                    xiaomiPowerAction: cur.xiaomiPowerAction,
                    xiaomiBackAction: cur.xiaomiBackAction,
                    xiaomiHomeAction: cur.xiaomiHomeAction,
                    xiaomiTVAction: cur.xiaomiTVAction,
                    xiaomiMenuAction: cur.xiaomiMenuAction
                )
            }
        }
    }

    var livePreviewEnabled: Bool {
        get { snapshot().livePreviewEnabled }
        set {
            mutateAndPersist { cur in
                ASRConfigSnapshot(
                    operatingMode: cur.operatingMode,
                    backendType: cur.backendType,
                    asrHubBaseURL: cur.asrHubBaseURL,
                    asrHubProvider: cur.asrHubProvider,
                    llmPolishEnabled: cur.llmPolishEnabled,
                    llmPolishSource: cur.llmPolishSource,
                    clientLLMBaseURL: cur.clientLLMBaseURL,
                    clientLLMModel: cur.clientLLMModel,
                    clientLLMAPIKey: cur.clientLLMAPIKey,
                    clientLLMSystemPrompt: cur.clientLLMSystemPrompt,
                    openAIEndpointURL: cur.openAIEndpointURL,
                    openAIModel: cur.openAIModel,
                    openAIAPIKey: cur.openAIAPIKey,
                    soundFeedbackEnabled: cur.soundFeedbackEnabled,
                    livePreviewEnabled: newValue,
                    holdThresholdMs: cur.holdThresholdMs,
                    requestTimeoutSeconds: cur.requestTimeoutSeconds,
                    isRawF5PassThrough: cur.isRawF5PassThrough,
                    remoteTriggerEnabled: cur.remoteTriggerEnabled,
                    remoteTriggerKey: cur.remoteTriggerKey,
                    remoteTriggerRequireSyntheticMarker: cur.remoteTriggerRequireSyntheticMarker,
                    remoteTriggerEventUserData: cur.remoteTriggerEventUserData,
                    remoteInputDeviceUID: cur.remoteInputDeviceUID,
                    remoteTailDrainMs: cur.remoteTailDrainMs,
                    keyboardAvoidRemoteInputDevice: cur.keyboardAvoidRemoteInputDevice,
                    xiaomiDirectBLEEnabled: cur.xiaomiDirectBLEEnabled,
                    xiaomiRemotePeripheralUUID: cur.xiaomiRemotePeripheralUUID,
                    xiaomiRemoteKeyMappingEnabled: cur.xiaomiRemoteKeyMappingEnabled,
                    xiaomiPowerAction: cur.xiaomiPowerAction,
                    xiaomiBackAction: cur.xiaomiBackAction,
                    xiaomiHomeAction: cur.xiaomiHomeAction,
                    xiaomiTVAction: cur.xiaomiTVAction,
                    xiaomiMenuAction: cur.xiaomiMenuAction
                )
            }
        }
    }

    var isRawF5PassThrough: Bool {
        get { snapshot().isRawF5PassThrough }
        set {
            mutateAndPersist { cur in
                ASRConfigSnapshot(
                    operatingMode: cur.operatingMode,
                    backendType: cur.backendType,
                    asrHubBaseURL: cur.asrHubBaseURL,
                    asrHubProvider: cur.asrHubProvider,
                    llmPolishEnabled: cur.llmPolishEnabled,
                    llmPolishSource: cur.llmPolishSource,
                    clientLLMBaseURL: cur.clientLLMBaseURL,
                    clientLLMModel: cur.clientLLMModel,
                    clientLLMAPIKey: cur.clientLLMAPIKey,
                    clientLLMSystemPrompt: cur.clientLLMSystemPrompt,
                    openAIEndpointURL: cur.openAIEndpointURL,
                    openAIModel: cur.openAIModel,
                    openAIAPIKey: cur.openAIAPIKey,
                    soundFeedbackEnabled: cur.soundFeedbackEnabled,
                    livePreviewEnabled: cur.livePreviewEnabled,
                    holdThresholdMs: cur.holdThresholdMs,
                    requestTimeoutSeconds: cur.requestTimeoutSeconds,
                    isRawF5PassThrough: newValue,
                    remoteTriggerEnabled: cur.remoteTriggerEnabled,
                    remoteTriggerKey: cur.remoteTriggerKey,
                    remoteTriggerRequireSyntheticMarker: cur.remoteTriggerRequireSyntheticMarker,
                    remoteTriggerEventUserData: cur.remoteTriggerEventUserData,
                    remoteInputDeviceUID: cur.remoteInputDeviceUID,
                    remoteTailDrainMs: cur.remoteTailDrainMs,
                    keyboardAvoidRemoteInputDevice: cur.keyboardAvoidRemoteInputDevice,
                    xiaomiDirectBLEEnabled: cur.xiaomiDirectBLEEnabled,
                    xiaomiRemotePeripheralUUID: cur.xiaomiRemotePeripheralUUID,
                    xiaomiRemoteKeyMappingEnabled: cur.xiaomiRemoteKeyMappingEnabled,
                    xiaomiPowerAction: cur.xiaomiPowerAction,
                    xiaomiBackAction: cur.xiaomiBackAction,
                    xiaomiHomeAction: cur.xiaomiHomeAction,
                    xiaomiTVAction: cur.xiaomiTVAction,
                    xiaomiMenuAction: cur.xiaomiMenuAction
                )
            }
        }
    }

    var remoteTriggerEnabled: Bool {
        get { snapshot().remoteTriggerEnabled }
        set {
            mutateAndPersist { cur in
                var next = cur
                next.remoteTriggerEnabled = newValue
                return next
            }
        }
    }

    var remoteTriggerKey: RemoteTriggerKey {
        get { snapshot().remoteTriggerKey }
        set {
            mutateAndPersist { cur in
                var next = cur
                next.remoteTriggerKey = newValue
                return next
            }
        }
    }

    var remoteTriggerRequireSyntheticMarker: Bool {
        get { snapshot().remoteTriggerRequireSyntheticMarker }
        set {
            mutateAndPersist { cur in
                var next = cur
                next.remoteTriggerRequireSyntheticMarker = newValue
                return next
            }
        }
    }

    var remoteTriggerEventUserData: Int64 {
        get { snapshot().remoteTriggerEventUserData }
        set {
            mutateAndPersist { cur in
                var next = cur
                next.remoteTriggerEventUserData = newValue
                return next
            }
        }
    }

    var remoteInputDeviceUID: String {
        get { snapshot().remoteInputDeviceUID }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = trimmed.isEmpty ? Self.defaultRemoteInputDeviceUID : trimmed
            mutateAndPersist { cur in
                var next = cur
                next.remoteInputDeviceUID = normalized
                return next
            }
        }
    }

    var remoteTailDrainMs: Int {
        get { snapshot().remoteTailDrainMs }
        set {
            let clamped = min(max(newValue, 0), 600)
            mutateAndPersist { cur in
                var next = cur
                next.remoteTailDrainMs = clamped
                return next
            }
        }
    }

    var keyboardAvoidRemoteInputDevice: Bool {
        get { snapshot().keyboardAvoidRemoteInputDevice }
        set {
            mutateAndPersist { cur in
                var next = cur
                next.keyboardAvoidRemoteInputDevice = newValue
                return next
            }
        }
    }

    var xiaomiDirectBLEEnabled: Bool {
        get { snapshot().xiaomiDirectBLEEnabled }
        set {
            mutateAndPersist { cur in
                var next = cur
                next.xiaomiDirectBLEEnabled = newValue
                return next
            }
        }
    }

    var xiaomiRemotePeripheralUUID: String {
        get { snapshot().xiaomiRemotePeripheralUUID }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            mutateAndPersist { cur in
                var next = cur
                next.xiaomiRemotePeripheralUUID = trimmed
                return next
            }
        }
    }

    var xiaomiRemoteKeyMappingEnabled: Bool {
        get { snapshot().xiaomiRemoteKeyMappingEnabled }
        set {
            mutateAndPersist { cur in
                var next = cur
                next.xiaomiRemoteKeyMappingEnabled = newValue
                return next
            }
        }
    }

    var xiaomiPowerAction: XiaomiRemoteButtonAction {
        get { snapshot().xiaomiPowerAction }
        set {
            mutateAndPersist { cur in
                var next = cur
                next.xiaomiPowerAction = newValue
                return next
            }
        }
    }

    var xiaomiBackAction: XiaomiRemoteButtonAction {
        get { snapshot().xiaomiBackAction }
        set {
            mutateAndPersist { cur in
                var next = cur
                next.xiaomiBackAction = newValue
                return next
            }
        }
    }

    var xiaomiHomeAction: XiaomiRemoteButtonAction {
        get { snapshot().xiaomiHomeAction }
        set {
            mutateAndPersist { cur in
                var next = cur
                next.xiaomiHomeAction = newValue
                return next
            }
        }
    }

    var xiaomiTVAction: XiaomiRemoteButtonAction {
        get { snapshot().xiaomiTVAction }
        set {
            mutateAndPersist { cur in
                var next = cur
                next.xiaomiTVAction = newValue
                return next
            }
        }
    }

    var xiaomiMenuAction: XiaomiRemoteButtonAction {
        get { snapshot().xiaomiMenuAction }
        set {
            mutateAndPersist { cur in
                var next = cur
                next.xiaomiMenuAction = newValue
                return next
            }
        }
    }

    func saveXiaomiRemoteSettings(
        directBLEEnabled: Bool,
        peripheralUUID: String,
        keyMappingEnabled: Bool,
        powerAction: XiaomiRemoteButtonAction,
        backAction: XiaomiRemoteButtonAction,
        homeAction: XiaomiRemoteButtonAction,
        tvAction: XiaomiRemoteButtonAction,
        menuAction: XiaomiRemoteButtonAction
    ) {
        let trimmedUUID = peripheralUUID.trimmingCharacters(in: .whitespacesAndNewlines)
        mutateAndPersist { cur in
            var next = cur
            next.xiaomiDirectBLEEnabled = directBLEEnabled
            next.xiaomiRemotePeripheralUUID = trimmedUUID
            next.xiaomiRemoteKeyMappingEnabled = keyMappingEnabled
            next.xiaomiPowerAction = powerAction
            next.xiaomiBackAction = backAction
            next.xiaomiHomeAction = homeAction
            next.xiaomiTVAction = tvAction
            next.xiaomiMenuAction = menuAction
            return next
        }
    }

    func saveRemoteTriggerSettings(
        enabled: Bool,
        triggerKey: RemoteTriggerKey,
        requireSyntheticMarker: Bool,
        eventUserData: Int64,
        inputDeviceUID: String,
        tailDrainMs: Int,
        keyboardAvoidRemoteInputDevice: Bool
    ) {
        let trimmedUID = inputDeviceUID.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedUID = trimmedUID.isEmpty ? Self.defaultRemoteInputDeviceUID : trimmedUID
        let clampedDrain = min(max(tailDrainMs, 0), 600)
        mutateAndPersist { cur in
            var next = cur
            next.remoteTriggerEnabled = enabled
            next.remoteTriggerKey = triggerKey
            next.remoteTriggerRequireSyntheticMarker = requireSyntheticMarker
            next.remoteTriggerEventUserData = eventUserData
            next.remoteInputDeviceUID = normalizedUID
            next.remoteTailDrainMs = clampedDrain
            next.keyboardAvoidRemoteInputDevice = keyboardAvoidRemoteInputDevice
            return next
        }
    }

    func saveBackendSettings(
        backendType: ASRBackendType,
        asrHubBaseURL: String,
        asrHubProvider: ASRHubProvider,
        llmPolishEnabled: Bool,
        llmPolishSource: LLMPolishSource,
        clientLLMBaseURL: String,
        clientLLMModel: String,
        clientLLMAPIKey: String,
        clientLLMSystemPrompt: String? = nil,
        openAIEndpointURL: String,
        openAIModel: String,
        openAIAPIKey: String,
        holdThresholdMs: Int,
        requestTimeoutSeconds: Double
    ) {
        let clampedThreshold = min(max(holdThresholdMs, 150), 2000)
        let clampedTimeout = min(max(requestTimeoutSeconds, 15.0), 360.0)
        let trimmedHub = asrHubBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedClientURL = clientLLMBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedClientModel = clientLLMModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedClientKey = clientLLMAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedOpenAIURL = openAIEndpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedOpenAIModel = openAIModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedOpenAIKey = openAIAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)

        mutateAndPersist { cur in
            let resolvedPrompt: String
            if let prompt = clientLLMSystemPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty {
                resolvedPrompt = prompt
            } else {
                resolvedPrompt = cur.clientLLMSystemPrompt
            }

            return ASRConfigSnapshot(
                operatingMode: cur.operatingMode,
                backendType: backendType,
                asrHubBaseURL: trimmedHub.isEmpty ? Self.defaultASRHubBaseURL : trimmedHub,
                asrHubProvider: asrHubProvider,
                llmPolishEnabled: llmPolishEnabled,
                llmPolishSource: llmPolishSource,
                clientLLMBaseURL: trimmedClientURL.isEmpty ? Self.defaultClientLLMBaseURL : trimmedClientURL,
                clientLLMModel: trimmedClientModel.isEmpty ? Self.defaultClientLLMModel : trimmedClientModel,
                clientLLMAPIKey: trimmedClientKey,
                clientLLMSystemPrompt: resolvedPrompt,
                openAIEndpointURL: trimmedOpenAIURL.isEmpty ? Self.defaultOpenAIEndpointURL : trimmedOpenAIURL,
                openAIModel: trimmedOpenAIModel.isEmpty ? Self.defaultOpenAIModel : trimmedOpenAIModel,
                openAIAPIKey: trimmedOpenAIKey,
                soundFeedbackEnabled: cur.soundFeedbackEnabled,
                livePreviewEnabled: cur.livePreviewEnabled,
                holdThresholdMs: clampedThreshold,
                requestTimeoutSeconds: clampedTimeout,
                isRawF5PassThrough: cur.isRawF5PassThrough,
                remoteTriggerEnabled: cur.remoteTriggerEnabled,
                remoteTriggerKey: cur.remoteTriggerKey,
                remoteTriggerRequireSyntheticMarker: cur.remoteTriggerRequireSyntheticMarker,
                remoteTriggerEventUserData: cur.remoteTriggerEventUserData,
                remoteInputDeviceUID: cur.remoteInputDeviceUID,
                remoteTailDrainMs: cur.remoteTailDrainMs,
                keyboardAvoidRemoteInputDevice: cur.keyboardAvoidRemoteInputDevice,
                xiaomiDirectBLEEnabled: cur.xiaomiDirectBLEEnabled,
                xiaomiRemotePeripheralUUID: cur.xiaomiRemotePeripheralUUID,
                xiaomiRemoteKeyMappingEnabled: cur.xiaomiRemoteKeyMappingEnabled,
                xiaomiPowerAction: cur.xiaomiPowerAction,
                xiaomiBackAction: cur.xiaomiBackAction,
                xiaomiHomeAction: cur.xiaomiHomeAction,
                xiaomiTVAction: cur.xiaomiTVAction,
                xiaomiMenuAction: cur.xiaomiMenuAction
            )
        }
    }

    /// 按 mtime/size 检查并热加载 `~/.config/f5relay/config.json`（外部手工修改即时生效）
    /// 若磁盘文件损坏，保留当前内存配置并标记 `hasCorruptedConfigOnDisk = true`，绝不自动覆盖；外部修复后自动清零恢复
    @discardableResult
    func reloadFromFile(force: Bool = false) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: configFileURL.path) else {
            return false
        }

        let meta = Self.readFileMetadata(at: configFileURL)
        lock.lock()
        let isUnchanged = !force
            && meta.modDate != nil
            && meta.modDate == lastLoadedModDate
            && meta.size == lastLoadedFileSize
        let previous = _snapshot
        let wasCorrupted = _hasCorruptedConfigOnDisk
        lock.unlock()

        if isUnchanged {
            return false
        }

        let data: Data
        do {
            data = try Data(contentsOf: configFileURL)
        } catch {
            lock.lock()
            lastLoadedModDate = meta.modDate
            lastLoadedFileSize = meta.size
            _hasCorruptedConfigOnDisk = true
            _lastLoadError = error.localizedDescription
            lock.unlock()
            KeyInterceptor.shared.log("[ASRConfig] 读取配置文件失败，保留当前内存配置并暂停自动写入: \(error.localizedDescription)")
            return !wasCorrupted
        }

        switch Self.decodeConfigJSON(data, fallback: .defaults) {
        case .success(let fresh):
            lock.lock()
            let changed = (_snapshot != fresh)
            _snapshot = fresh
            lastLoadedModDate = meta.modDate
            lastLoadedFileSize = meta.size
            _hasCorruptedConfigOnDisk = false
            _lastLoadError = nil
            _didLogCorruptedWriteBlock = false
            lock.unlock()

            if wasCorrupted {
                KeyInterceptor.shared.log("[ASRConfig] 配置文件已修复并恢复加载: path=\(configFileURL.path)")
            }
            if changed || previous != fresh {
                KeyInterceptor.shared.log(
                    "[ASRConfig] 已从配置文件同步: path=\(configFileURL.path), mode=\(fresh.operatingMode.rawValue), target=\(fresh.logSafeTargetDescription), sound=\(fresh.soundFeedbackEnabled), livePreview=\(fresh.livePreviewEnabled), rawF5=\(fresh.isRawF5PassThrough), holdThresholdMs=\(fresh.holdThresholdMs), baseTimeoutSec=\(String(format: "%.1f", fresh.requestTimeoutSeconds)), remoteTrigger=\(fresh.remoteTriggerEnabled)"
                )
            }
            return changed || wasCorrupted
        case .failure(let error):
            lock.lock()
            lastLoadedModDate = meta.modDate
            lastLoadedFileSize = meta.size
            _hasCorruptedConfigOnDisk = true
            _lastLoadError = error.localizedDescription
            lock.unlock()
            KeyInterceptor.shared.log("[ASRConfig] 配置文件解析失败，保留当前内存配置并暂停自动写入: \(error.localizedDescription)")
            return !wasCorrupted
        }
    }

    private func mutateAndPersist(_ transform: (ASRConfigSnapshot) -> ASRConfigSnapshot) {
        // 提交普通开关前先实时核验磁盘最新状态：
        // 1. 若磁盘文件刚被外部写坏，立即进入只读保护并拒绝覆盖
        // 2. 若磁盘文件被外部有效修改，则以最新磁盘基线叠加本次开关变更，避免回滚外部修改
        _ = reloadFromFile(force: true)

        lock.lock()
        let old = _snapshot
        let updated = transform(old)
        _snapshot = updated
        lock.unlock()

        let didWrite = persist(updated, allowOverwriteCorrupted: false)

        if old != updated && didWrite {
            KeyInterceptor.shared.log(
                "[ASRConfig] 配置已保存: mode=\(updated.operatingMode.rawValue), target=\(updated.logSafeTargetDescription), sound=\(updated.soundFeedbackEnabled), livePreview=\(updated.livePreviewEnabled), rawF5=\(updated.isRawF5PassThrough), holdThresholdMs=\(updated.holdThresholdMs), baseTimeoutSec=\(String(format: "%.1f", updated.requestTimeoutSeconds)), remoteTrigger=\(updated.remoteTriggerEnabled)"
            )
        }
    }

    private func backupCorruptedConfigFile() throws -> URL? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: configFileURL.path) else {
            return nil
        }
        let rawData = try Data(contentsOf: configFileURL)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        let baseName = configFileURL.lastPathComponent
        let dirURL = configFileURL.deletingLastPathComponent()

        var backupURL = dirURL.appendingPathComponent("\(baseName).corrupted.\(stamp).bak")
        if fm.fileExists(atPath: backupURL.path) {
            let shortID = String(UUID().uuidString.prefix(6))
            backupURL = dirURL.appendingPathComponent("\(baseName).corrupted.\(stamp)-\(shortID).bak")
        }

        try Self.writeConfigAtomically(rawData, to: backupURL)
        return backupURL
    }

    @discardableResult
    private func persist(_ snapshot: ASRConfigSnapshot, allowOverwriteCorrupted: Bool = false) -> Bool {
        // 写前实时校验磁盘文件：即使缓存标记尚未刷新，只要磁盘上现存文件已损坏就绝不静默覆盖
        let fm = FileManager.default
        if !allowOverwriteCorrupted && fm.fileExists(atPath: configFileURL.path) {
            let diskValidationError: String?
            do {
                let diskData = try Data(contentsOf: configFileURL)
                if case .failure(let decodeErr) = Self.decodeConfigJSON(diskData, fallback: .defaults) {
                    diskValidationError = decodeErr.localizedDescription
                } else {
                    diskValidationError = nil
                }
            } catch {
                diskValidationError = error.localizedDescription
            }

            if let errMsg = diskValidationError {
                lock.lock()
                _hasCorruptedConfigOnDisk = true
                _lastLoadError = errMsg
                let shouldLog = !_didLogCorruptedWriteBlock
                if shouldLog {
                    _didLogCorruptedWriteBlock = true
                }
                lock.unlock()
                if shouldLog {
                    KeyInterceptor.shared.log(
                        "[ASRConfig] 写入前检测到磁盘配置文件损坏 (\(errMsg))，已中止自动覆盖（请在设置中确认保存或手工修复）"
                    )
                }
                return false
            }
        }

        lock.lock()
        let isCorrupted = _hasCorruptedConfigOnDisk
        let shouldLogBlock = isCorrupted && !allowOverwriteCorrupted && !_didLogCorruptedWriteBlock
        if shouldLogBlock {
            _didLogCorruptedWriteBlock = true
        }
        lock.unlock()

        if isCorrupted && !allowOverwriteCorrupted {
            if shouldLogBlock {
                KeyInterceptor.shared.log(
                    "[ASRConfig] 检测到配置文件语法错误，已暂停自动写入以防覆盖原文件（请在设置中确认保存或手工修复）"
                )
            }
            return false
        }

        if isCorrupted && allowOverwriteCorrupted {
            do {
                if let backupURL = try backupCorruptedConfigFile() {
                    KeyInterceptor.shared.log("[ASRConfig] 已备份损坏的原配置文件至: \(backupURL.path)")
                }
            } catch {
                KeyInterceptor.shared.log("[ASRConfig] 备份损坏的原配置文件失败，放弃覆盖写入: \(error.localizedDescription)")
                return false
            }
        }

        do {
            let data = try Self.encodeConfigJSON(snapshot)
            try Self.writeConfigAtomically(data, to: configFileURL)
            let meta = Self.readFileMetadata(at: configFileURL)
            lock.lock()
            lastLoadedModDate = meta.modDate
            lastLoadedFileSize = meta.size
            _hasCorruptedConfigOnDisk = false
            _lastLoadError = nil
            _didLogCorruptedWriteBlock = false
            lock.unlock()
            return true
        } catch {
            KeyInterceptor.shared.log("[ASRConfig] 写入配置文件失败: \(error.localizedDescription)")
            return false
        }
    }
}
