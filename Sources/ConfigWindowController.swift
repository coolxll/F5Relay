import Cocoa

private final class FlippedContentView: NSView {
    override var isFlipped: Bool { true }
}

final class ConfigWindowController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    private var corruptedConfigBannerLabel: NSTextField!
    private var corruptedConfigBannerRow: NSStackView!

    private var backendSegment: NSSegmentedControl!

    // asr-hub 配置区
    private var asrHubURLField: NSTextField!
    private var providerPopup: NSPopUpButton!
    private var testHealthButton: NSButton!
    private var healthStatusLabel: NSTextField!

    // OpenAI 兼容 ASR 配置区
    private var openAIURLField: NSTextField!
    private var openAIModelField: NSTextField!
    private var openAIAPIKeyField: NSSecureTextField!

    // LLM 润色配置区
    private var polishCheckbox: NSButton!
    private var llmSourceSegment: NSSegmentedControl!
    private var llmBackendHintLabel: NSTextField!
    private var llmBackendHintRow: NSStackView!
    private var llmLiveStatusLabel: NSTextField!

    // asr-hub 服务端 LLM 子面板
    private var serverLLMContainer: NSStackView!
    private var serverLLMEnabledCheckbox: NSButton!
    private var serverLLMBaseURLField: NSTextField!
    private var serverLLMModelField: NSTextField!
    private var serverLLMAPIKeyField: NSSecureTextField!
    private var refreshServerLLMButton: NSButton!
    private var syncServerLLMButton: NSButton!
    private var serverLLMSyncStatusLabel: NSTextField!

    // 客户端直连 LLM 子面板
    private var clientLLMContainer: NSStackView!
    private var clientLLMBaseURLField: NSTextField!
    private var clientLLMModelField: NSTextField!
    private var clientLLMAPIKeyField: NSSecureTextField!
    private var testClientLLMButton: NSButton!
    private var clientLLMTestStatusLabel: NSTextField!

    // 通用参数
    private var holdThresholdField: NSTextField!
    private var baseTimeoutField: NSTextField!

    // 扩展插件（按需启用）
    #if !F5RELAY_WITHOUT_XIAOMI_PLUGIN
    private static let xiaomiPluginID = "xiaomi-remote"
    private var xiaomiDirectBLEEnabledCheckbox: NSButton!
    private var xiaomiCardStatusLabel: NSTextField!
    private var xiaomiBLEStatusLabel: NSTextField!
    private var xiaomiBLEReconnectButton: NSButton!
    private var xiaomiDetailContainer: NSStackView!
    private var xiaomiKeyMappingEnabledCheckbox: NSButton!
    private var xiaomiPowerActionPopup: NSPopUpButton!
    private var xiaomiBackActionPopup: NSPopUpButton!
    private var xiaomiHomeActionPopup: NSPopUpButton!
    private var xiaomiTVActionPopup: NSPopUpButton!
    private var xiaomiMenuActionPopup: NSPopUpButton!
    #endif

    // 外部虚拟麦触发插件 (SayAll / 虚拟麦)
    private var remoteTriggerEnabledCheckbox: NSButton!
    private var remoteCardStatusLabel: NSTextField!
    private var remoteMicDetailContainer: NSStackView!
    private var remoteTriggerKeyPopup: NSPopUpButton!
    private var remoteRequireMarkerCheckbox: NSButton!
    private var remoteInputDevicePopup: NSPopUpButton!
    private var refreshAudioDevicesButton: NSButton!
    private var remoteInputDeviceField: NSTextField!
    private var remoteTailDrainField: NSTextField!
    private var keyboardAvoidRemoteMicCheckbox: NSButton!

    private static let customRemoteDeviceSentinel = "__CUSTOM_REMOTE_DEVICE__"

    // 底部区域
    private var errorLabel: NSTextField!
    private var saveButton: NSButton!

    private var onSaved: (() -> Void)?
    private var onServerLLMConfigUpdated: ((ASRHubLLMServerConfig?) -> Void)?

    private var windowSessionGeneration: UInt64 = 0
    private var refreshGeneration: UInt64 = 0
    private var syncGeneration: UInt64 = 0
    private var loadedSnapshot: ASRConfigSnapshot?
    private var fetchedServerLLMConfig: ASRHubLLMServerConfig?
    private var didUserEditServerLLMFields = false
    private var lastCheckedASRHubURL: String = ""

    private var activeHealthTask: URLSessionDataTask?
    private var activeFetchConfigTask: URLSessionDataTask?
    private var activeSyncTask: URLSessionDataTask?
    private var activeClientLLMTestTask: URLSessionDataTask?

    private let labelColumnWidth: CGFloat = 96
    private let controlColumnWidth: CGFloat = 414

    init(
        onSaved: (() -> Void)?,
        onServerLLMConfigUpdated: ((ASRHubLLMServerConfig?) -> Void)? = nil
    ) {
        self.onSaved = onSaved
        self.onServerLLMConfigUpdated = onServerLLMConfigUpdated

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 580, height: 680),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "F5Relay 在线语音与 LLM 润色设置"
        window.minSize = NSSize(width: 560, height: 520)
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)
        window.delegate = self

        buildUI(in: window)
        loadFromConfig()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func present() {
        windowSessionGeneration &+= 1
        cancelActiveRequests()

        _ = ASRConfig.shared.reloadFromFile(force: true)
        KeyInterceptor.shared.syncFromConfig()
        loadFromConfig()

        errorLabel.stringValue = ""
        healthStatusLabel.stringValue = ""
        healthStatusLabel.toolTip = nil
        serverLLMSyncStatusLabel.stringValue = ""
        serverLLMSyncStatusLabel.toolTip = nil
        clientLLMTestStatusLabel.stringValue = ""
        clientLLMTestStatusLabel.toolTip = nil
        didUserEditServerLLMFields = false
        fetchedServerLLMConfig = nil
        serverLLMEnabledCheckbox.state = .off
        serverLLMBaseURLField.stringValue = ""
        serverLLMModelField.stringValue = ""
        serverLLMAPIKeyField.stringValue = ""
        serverLLMAPIKeyField.placeholderString = "未读取服务端密钥状态，留空保持不变"

        saveButton.isEnabled = true
        syncServerLLMButton.isEnabled = true
        refreshServerLLMButton.isEnabled = true
        testHealthButton.isEnabled = true
        testClientLLMButton.isEnabled = true
        refreshPluginStatuses()

        window?.center()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)

        refreshASRHubStatusAndLLMConfig(forceOverwriteFields: true)
    }

    func windowWillClose(_ notification: Notification) {
        windowSessionGeneration &+= 1
        cancelActiveRequests()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        let reloaded = ASRConfig.shared.reloadFromFile(force: true)
        KeyInterceptor.shared.syncFromConfig()
        updateCorruptedConfigBanner()

        let currentDisk = ASRConfig.shared.snapshot()
        guard !ASRConfig.shared.hasCorruptedConfigOnDisk else { return }
        if !hasLocalFormEdits(), (reloaded || currentDisk != loadedSnapshot) {
            let oldHubURL = loadedSnapshot?.normalizedASRHubBaseURL
            loadFromConfig()
            if oldHubURL != currentDisk.normalizedASRHubBaseURL {
                refreshASRHubStatusAndLLMConfig(forceOverwriteFields: true)
            }
        }
    }

    private func cancelActiveRequests() {
        refreshGeneration &+= 1
        syncGeneration &+= 1
        activeHealthTask?.cancel()
        activeHealthTask = nil
        activeFetchConfigTask?.cancel()
        activeFetchConfigTask = nil
        activeSyncTask?.cancel()
        activeSyncTask = nil
        activeClientLLMTestTask?.cancel()
        activeClientLLMTestTask = nil
    }

    private func buildUI(in window: NSWindow) {
        let content = NSView(frame: window.contentRect(forFrameRect: window.frame))
        window.contentView = content

        // 可滚动主体，避免任意屏幕高度或长文案造成重叠/截断
        let scrollView = NSScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        let docView = FlippedContentView()
        docView.translatesAutoresizingMaskIntoConstraints = false

        let rootStack = NSStackView()
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 10
        rootStack.detachesHiddenViews = true
        rootStack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)
        rootStack.translatesAutoresizingMaskIntoConstraints = false

        docView.addSubview(rootStack)
        scrollView.documentView = docView

        // 底部固定操作栏
        let footerSeparator = NSBox()
        footerSeparator.boxType = .separator
        footerSeparator.translatesAutoresizingMaskIntoConstraints = false

        errorLabel = NSTextField(labelWithString: "")
        errorLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        errorLabel.textColor = .systemRed
        errorLabel.lineBreakMode = .byWordWrapping
        errorLabel.maximumNumberOfLines = 2
        errorLabel.preferredMaxLayoutWidth = 530

        let resetButton = NSButton(title: "恢复默认", target: self, action: #selector(resetDefaults))
        resetButton.bezelStyle = .rounded

        let openConfigButton = NSButton(title: "打开配置文件", target: self, action: #selector(openConfigFileClicked))
        openConfigButton.bezelStyle = .rounded
        openConfigButton.toolTip = "~/.config/f5relay/config.json"

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let cancelButton = NSButton(title: "取消", target: self, action: #selector(cancelClicked))
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"

        saveButton = NSButton(title: "保存", target: self, action: #selector(saveClicked))
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"

        let buttonRow = NSStackView(views: [resetButton, openConfigButton, spacer, cancelButton, saveButton])
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 8
        buttonRow.alignment = .centerY
        buttonRow.translatesAutoresizingMaskIntoConstraints = false

        let footerStack = NSStackView(views: [errorLabel, buttonRow])
        footerStack.orientation = .vertical
        footerStack.alignment = .leading
        footerStack.spacing = 6
        footerStack.edgeInsets = NSEdgeInsets(top: 10, left: 20, bottom: 14, right: 20)
        footerStack.translatesAutoresizingMaskIntoConstraints = false

        content.addSubview(scrollView)
        content.addSubview(footerSeparator)
        content.addSubview(footerStack)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: content.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: footerSeparator.topAnchor),

            docView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            docView.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            docView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            docView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),

            rootStack.leadingAnchor.constraint(equalTo: docView.leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: docView.trailingAnchor),
            rootStack.topAnchor.constraint(equalTo: docView.topAnchor),
            rootStack.bottomAnchor.constraint(equalTo: docView.bottomAnchor),

            footerSeparator.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            footerSeparator.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            footerSeparator.bottomAnchor.constraint(equalTo: footerStack.topAnchor),

            footerStack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            footerStack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            footerStack.bottomAnchor.constraint(equalTo: content.bottomAnchor),

            buttonRow.widthAnchor.constraint(equalTo: footerStack.widthAnchor, constant: -40)
        ])

        // MARK: - 0. 损坏配置文件告警条
        corruptedConfigBannerLabel = makeWrappingLabel(
            fontSize: 12,
            color: .systemRed,
            maxWidth: labelColumnWidth + 10 + controlColumnWidth
        )
        corruptedConfigBannerLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        corruptedConfigBannerLabel.stringValue = "⚠️ 配置文件语法错误，已暂停自动写入（点击「打开配置文件」修复，或点保存先备份 .bak 后覆盖）"
        corruptedConfigBannerRow = NSStackView(views: [corruptedConfigBannerLabel])
        corruptedConfigBannerRow.orientation = .horizontal
        corruptedConfigBannerRow.alignment = .centerY
        corruptedConfigBannerRow.isHidden = true
        rootStack.addArrangedSubview(corruptedConfigBannerRow)

        // MARK: - 1. ASR 后端选择
        backendSegment = NSSegmentedControl(
            labels: ["asr-hub (自建服务)", "OpenAI 兼容接口"],
            trackingMode: .selectOne,
            target: self,
            action: #selector(backendSelectionChanged)
        )
        rootStack.addArrangedSubview(makeRow(label: "默认 ASR 后端:", control: backendSegment))

        // MARK: - 2. asr-hub 语音识别配置
        rootStack.addArrangedSubview(makeSectionHeader("asr-hub 语音识别配置"))

        asrHubURLField = NSTextField()
        asrHubURLField.placeholderString = ASRConfig.defaultASRHubBaseURL
        asrHubURLField.delegate = self
        rootStack.addArrangedSubview(makeRow(label: "Base URL:", control: asrHubURLField))

        providerPopup = NSPopUpButton()
        for provider in ASRHubProvider.allCases {
            providerPopup.addItem(withTitle: provider.displayName)
            providerPopup.lastItem?.representedObject = provider.rawValue
        }
        rootStack.addArrangedSubview(makeRow(label: "识别引擎:", control: providerPopup))

        testHealthButton = NSButton(title: "刷新/检测连通性", target: self, action: #selector(testASRHubHealthClicked))
        testHealthButton.bezelStyle = .rounded
        testHealthButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        testHealthButton.setContentHuggingPriority(.required, for: .horizontal)

        healthStatusLabel = makeTruncatingStatusLabel(fontSize: 12)

        let healthStack = NSStackView(views: [testHealthButton, healthStatusLabel])
        healthStack.orientation = .horizontal
        healthStack.spacing = 10
        healthStack.alignment = .centerY
        healthStack.translatesAutoresizingMaskIntoConstraints = false
        healthStack.widthAnchor.constraint(lessThanOrEqualToConstant: controlColumnWidth).isActive = true
        rootStack.addArrangedSubview(makeIndentedRow(control: healthStack))

        rootStack.addArrangedSubview(makeSeparator())

        // MARK: - 3. OpenAI 兼容 ASR 配置
        rootStack.addArrangedSubview(makeSectionHeader("OpenAI 兼容语音识别端点 (Whisper / Groq 等)"))

        openAIURLField = NSTextField()
        openAIURLField.placeholderString = ASRConfig.defaultOpenAIEndpointURL
        rootStack.addArrangedSubview(makeRow(label: "接口 URL:", control: openAIURLField))

        openAIModelField = NSTextField()
        openAIModelField.placeholderString = ASRConfig.defaultOpenAIModel
        rootStack.addArrangedSubview(makeRow(label: "模型名称:", control: openAIModelField))

        openAIAPIKeyField = NSSecureTextField()
        openAIAPIKeyField.placeholderString = "可选，留空则不发送 Authorization 头"
        rootStack.addArrangedSubview(makeRow(label: "API Key:", control: openAIAPIKeyField))

        rootStack.addArrangedSubview(makeSeparator())

        // MARK: - 4. LLM 润色配置
        rootStack.addArrangedSubview(makeSectionHeader("LLM 润色配置"))

        polishCheckbox = NSButton(
            checkboxWithTitle: "启用语音识别后 LLM 润色（去口语词、修正同音字并补全标点）",
            target: self,
            action: #selector(polishCheckboxChanged)
        )
        rootStack.addArrangedSubview(makeIndentedRow(control: polishCheckbox))

        llmSourceSegment = NSSegmentedControl(
            labels: ["asr-hub 服务端 LLM", "客户端直连 LLM"],
            trackingMode: .selectOne,
            target: self,
            action: #selector(llmSourceChanged)
        )
        rootStack.addArrangedSubview(makeRow(label: "润色方式:", control: llmSourceSegment))

        llmBackendHintLabel = makeWrappingLabel(fontSize: 11.5, color: .secondaryLabelColor)
        llmBackendHintLabel.stringValue = "提示：OpenAI 兼容语音识别不经过 asr-hub，将自动使用客户端直连 LLM 润色"
        llmBackendHintRow = makeIndentedRow(control: llmBackendHintLabel)
        llmBackendHintRow.isHidden = true
        rootStack.addArrangedSubview(llmBackendHintRow)

        llmLiveStatusLabel = makeWrappingLabel(fontSize: 12, color: .secondaryLabelColor)
        llmLiveStatusLabel.stringValue = "正在检测 asr-hub 服务端 LLM 状态..."
        rootStack.addArrangedSubview(makeIndentedRow(control: llmLiveStatusLabel))

        // 4a. asr-hub 服务端 LLM 子面板
        serverLLMContainer = NSStackView()
        serverLLMContainer.orientation = .vertical
        serverLLMContainer.alignment = .leading
        serverLLMContainer.spacing = 8

        serverLLMEnabledCheckbox = NSButton(
            checkboxWithTitle: "服务端启用 LLM (同步自 asr-hub /api/config)",
            target: self,
            action: #selector(serverLLMFieldEdited)
        )
        serverLLMContainer.addArrangedSubview(makeIndentedRow(control: serverLLMEnabledCheckbox))

        serverLLMBaseURLField = NSTextField()
        serverLLMBaseURLField.placeholderString = ASRConfig.defaultClientLLMBaseURL
        serverLLMBaseURLField.delegate = self
        serverLLMContainer.addArrangedSubview(makeRow(label: "LLM Base URL:", control: serverLLMBaseURLField))

        serverLLMModelField = NSTextField()
        serverLLMModelField.placeholderString = ASRConfig.defaultClientLLMModel
        serverLLMModelField.delegate = self
        serverLLMContainer.addArrangedSubview(makeRow(label: "LLM Model:", control: serverLLMModelField))

        serverLLMAPIKeyField = NSSecureTextField()
        serverLLMAPIKeyField.placeholderString = "未读取服务端密钥状态，留空保持不变"
        serverLLMAPIKeyField.delegate = self
        serverLLMContainer.addArrangedSubview(makeRow(label: "LLM API Key:", control: serverLLMAPIKeyField))

        refreshServerLLMButton = NSButton(title: "刷新服务端配置", target: self, action: #selector(refreshServerLLMClicked))
        refreshServerLLMButton.bezelStyle = .rounded
        refreshServerLLMButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        refreshServerLLMButton.setContentHuggingPriority(.required, for: .horizontal)

        syncServerLLMButton = NSButton(title: "同步保存到 asr-hub", target: self, action: #selector(syncServerLLMClicked))
        syncServerLLMButton.bezelStyle = .rounded
        syncServerLLMButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        syncServerLLMButton.setContentHuggingPriority(.required, for: .horizontal)

        serverLLMSyncStatusLabel = makeTruncatingStatusLabel(fontSize: 11.5)

        let serverActionRow = NSStackView(views: [refreshServerLLMButton, syncServerLLMButton, serverLLMSyncStatusLabel])
        serverActionRow.orientation = .horizontal
        serverActionRow.spacing = 8
        serverActionRow.alignment = .centerY
        serverActionRow.translatesAutoresizingMaskIntoConstraints = false
        serverActionRow.widthAnchor.constraint(lessThanOrEqualToConstant: controlColumnWidth).isActive = true
        serverLLMContainer.addArrangedSubview(makeIndentedRow(control: serverActionRow))

        rootStack.addArrangedSubview(serverLLMContainer)

        // 4b. 客户端直连 LLM 子面板
        clientLLMContainer = NSStackView()
        clientLLMContainer.orientation = .vertical
        clientLLMContainer.alignment = .leading
        clientLLMContainer.spacing = 8

        clientLLMBaseURLField = NSTextField()
        clientLLMBaseURLField.placeholderString = ASRConfig.defaultClientLLMBaseURL
        clientLLMContainer.addArrangedSubview(makeRow(label: "LLM Base URL:", control: clientLLMBaseURLField))

        clientLLMModelField = NSTextField()
        clientLLMModelField.placeholderString = ASRConfig.defaultClientLLMModel
        clientLLMContainer.addArrangedSubview(makeRow(label: "LLM Model:", control: clientLLMModelField))

        clientLLMAPIKeyField = NSSecureTextField()
        clientLLMAPIKeyField.placeholderString = "可选，留空则不发送 Authorization 头"
        clientLLMContainer.addArrangedSubview(makeRow(label: "LLM API Key:", control: clientLLMAPIKeyField))

        testClientLLMButton = NSButton(title: "测试直连润色", target: self, action: #selector(testClientLLMClicked))
        testClientLLMButton.bezelStyle = .rounded
        testClientLLMButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        testClientLLMButton.setContentHuggingPriority(.required, for: .horizontal)

        clientLLMTestStatusLabel = makeTruncatingStatusLabel(fontSize: 11.5)

        let clientLLMTestRow = NSStackView(views: [testClientLLMButton, clientLLMTestStatusLabel])
        clientLLMTestRow.orientation = .horizontal
        clientLLMTestRow.spacing = 10
        clientLLMTestRow.alignment = .centerY
        clientLLMTestRow.translatesAutoresizingMaskIntoConstraints = false
        clientLLMTestRow.widthAnchor.constraint(lessThanOrEqualToConstant: controlColumnWidth).isActive = true
        clientLLMContainer.addArrangedSubview(makeIndentedRow(control: clientLLMTestRow))

        rootStack.addArrangedSubview(clientLLMContainer)

        rootStack.addArrangedSubview(makeSeparator())

        // MARK: - 5. 通用交互与超时参数
        rootStack.addArrangedSubview(makeSectionHeader("听写交互与超时参数"))

        holdThresholdField = NSTextField()
        holdThresholdField.placeholderString = "350"
        holdThresholdField.widthAnchor.constraint(equalToConstant: 76).isActive = true
        let holdHint = NSTextField(labelWithString: "ms（短按切换免提 / 长按松开即停，范围 150-2000）")
        holdHint.font = NSFont.systemFont(ofSize: 11.5)
        holdHint.textColor = .secondaryLabelColor
        let holdStack = NSStackView(views: [holdThresholdField, holdHint])
        holdStack.orientation = .horizontal
        holdStack.spacing = 8
        rootStack.addArrangedSubview(makeRow(label: "长按阈值:", control: holdStack))

        baseTimeoutField = NSTextField()
        baseTimeoutField.placeholderString = "35"
        baseTimeoutField.widthAnchor.constraint(equalToConstant: 76).isActive = true
        let timeoutHint = NSTextField(labelWithString: "秒（基础下限，长录音按音频时长自动放大至 360s）")
        timeoutHint.font = NSFont.systemFont(ofSize: 11.5)
        timeoutHint.textColor = .secondaryLabelColor
        let timeoutStack = NSStackView(views: [baseTimeoutField, timeoutHint])
        timeoutStack.orientation = .horizontal
        timeoutStack.spacing = 8
        rootStack.addArrangedSubview(makeRow(label: "基础超时:", control: timeoutStack))

        rootStack.addArrangedSubview(makeSeparator())

        // MARK: - 6. 扩展插件（按需启用）
        rootStack.addArrangedSubview(makeSectionHeader("扩展插件（按需启用）"))

        let pluginIntroLabel = makeWrappingLabel(
            fontSize: 11.5,
            color: .secondaryLabelColor,
            maxWidth: labelColumnWidth + 10 + controlColumnWidth
        )
        pluginIntroLabel.stringValue = "仅启用您需要的硬件或外部输入扩展；关闭插件后自动折叠详细设置且不占用后台资源，重新启用时保留原配置。"
        rootStack.addArrangedSubview(pluginIntroLabel)

        #if !F5RELAY_WITHOUT_XIAOMI_PLUGIN
        // 插件卡片 1：小米遥控器原生直连 (ATVV 蓝牙)
        xiaomiDirectBLEEnabledCheckbox = NSButton(
            checkboxWithTitle: "小米遥控器原生直连 (ATVV 蓝牙)",
            target: self,
            action: #selector(xiaomiSettingsChanged)
        )
        xiaomiCardStatusLabel = makeTruncatingStatusLabel(fontSize: 11.5)
        let xiaomiCardHeader = makePluginCardHeader(
            checkbox: xiaomiDirectBLEEnabledCheckbox,
            permissionBadges: ["蓝牙", "输入监控"],
            statusLabel: xiaomiCardStatusLabel
        )

        xiaomiDetailContainer = NSStackView()
        xiaomiDetailContainer.orientation = .vertical
        xiaomiDetailContainer.alignment = .leading
        xiaomiDetailContainer.spacing = 8
        xiaomiDetailContainer.detachesHiddenViews = true

        xiaomiBLEStatusLabel = makeTruncatingStatusLabel(fontSize: 12)
        xiaomiBLEReconnectButton = NSButton(title: "重新扫描连接", target: self, action: #selector(reconnectXiaomiBLEClicked))
        xiaomiBLEReconnectButton.bezelStyle = .rounded
        xiaomiBLEReconnectButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        xiaomiBLEReconnectButton.setContentHuggingPriority(.required, for: .horizontal)

        let xiaomiStatusStack = NSStackView(views: [xiaomiBLEStatusLabel, xiaomiBLEReconnectButton])
        xiaomiStatusStack.orientation = .horizontal
        xiaomiStatusStack.spacing = 8
        xiaomiStatusStack.alignment = .centerY
        xiaomiStatusStack.translatesAutoresizingMaskIntoConstraints = false
        xiaomiStatusStack.widthAnchor.constraint(equalToConstant: controlColumnWidth - 20).isActive = true
        xiaomiDetailContainer.addArrangedSubview(makeRow(label: "蓝牙状态:", control: xiaomiStatusStack))

        let xiaomiSayAllHintLabel = makeWrappingLabel(
            fontSize: 11.5,
            color: .systemOrange,
            maxWidth: controlColumnWidth - 20
        )
        xiaomiSayAllHintLabel.stringValue = "提示：蓝牙 ATVV 为单宿主连接，开启直连模式时请先退出 SayAll；5 键自定义映射需在系统设置授予「输入监控」权限（未授权时自动保留原生按键）。"
        xiaomiDetailContainer.addArrangedSubview(makeIndentedRow(control: xiaomiSayAllHintLabel))

        xiaomiKeyMappingEnabledCheckbox = NSButton(
            checkboxWithTitle: "启用遥控器常用按键映射（屏蔽休眠与原生 F5）",
            target: self,
            action: #selector(xiaomiSettingsChanged)
        )
        xiaomiDetailContainer.addArrangedSubview(makeIndentedRow(control: xiaomiKeyMappingEnabledCheckbox))

        xiaomiPowerActionPopup = makeXiaomiActionPopup()
        xiaomiDetailContainer.addArrangedSubview(makeRow(label: "电源键 (Power):", control: xiaomiPowerActionPopup, controlWidth: controlColumnWidth - 20))

        xiaomiBackActionPopup = makeXiaomiActionPopup()
        xiaomiDetailContainer.addArrangedSubview(makeRow(label: "返回键 (Back):", control: xiaomiBackActionPopup, controlWidth: controlColumnWidth - 20))

        xiaomiHomeActionPopup = makeXiaomiActionPopup()
        xiaomiDetailContainer.addArrangedSubview(makeRow(label: "主页键 (Home):", control: xiaomiHomeActionPopup, controlWidth: controlColumnWidth - 20))

        xiaomiTVActionPopup = makeXiaomiActionPopup()
        xiaomiDetailContainer.addArrangedSubview(makeRow(label: "电视键 (TV):", control: xiaomiTVActionPopup, controlWidth: controlColumnWidth - 20))

        xiaomiMenuActionPopup = makeXiaomiActionPopup()
        xiaomiDetailContainer.addArrangedSubview(makeRow(label: "菜单键 (Menu):", control: xiaomiMenuActionPopup, controlWidth: controlColumnWidth - 20))

        rootStack.addArrangedSubview(makePluginCard(header: xiaomiCardHeader, detailContainer: xiaomiDetailContainer))
        #endif

        // 插件卡片 2：外部虚拟麦触发 (SayAll / 虚拟麦)
        remoteTriggerEnabledCheckbox = NSButton(
            checkboxWithTitle: "外部虚拟麦触发 (SayAll / 虚拟麦)",
            target: self,
            action: #selector(remoteTriggerSettingsChanged)
        )
        remoteCardStatusLabel = makeTruncatingStatusLabel(fontSize: 11.5)
        let remoteCardHeader = makePluginCardHeader(
            checkbox: remoteTriggerEnabledCheckbox,
            permissionBadges: ["辅助功能"],
            statusLabel: remoteCardStatusLabel
        )

        remoteMicDetailContainer = NSStackView()
        remoteMicDetailContainer.orientation = .vertical
        remoteMicDetailContainer.alignment = .leading
        remoteMicDetailContainer.spacing = 8
        remoteMicDetailContainer.detachesHiddenViews = true

        remoteTriggerKeyPopup = NSPopUpButton()
        remoteTriggerKeyPopup.target = self
        remoteTriggerKeyPopup.action = #selector(remoteTriggerSettingsChanged)
        for key in RemoteTriggerKey.allCases {
            remoteTriggerKeyPopup.addItem(withTitle: key.displayName)
            remoteTriggerKeyPopup.lastItem?.representedObject = key.rawValue
        }
        remoteMicDetailContainer.addArrangedSubview(makeRow(label: "远程触发键:", control: remoteTriggerKeyPopup, controlWidth: controlColumnWidth - 20))

        remoteRequireMarkerCheckbox = NSButton(
            checkboxWithTitle: "仅拦截 SayAll 合成事件标记 (0x5849414F，本机物理键盘原样放行)",
            target: self,
            action: nil
        )
        remoteMicDetailContainer.addArrangedSubview(makeIndentedRow(control: remoteRequireMarkerCheckbox))

        remoteInputDevicePopup = NSPopUpButton()
        remoteInputDevicePopup.target = self
        remoteInputDevicePopup.action = #selector(remoteInputDevicePopupChanged)
        remoteInputDevicePopup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        remoteInputDevicePopup.setContentHuggingPriority(.defaultLow, for: .horizontal)

        refreshAudioDevicesButton = NSButton(title: "刷新设备", target: self, action: #selector(refreshAudioDevicesClicked))
        refreshAudioDevicesButton.bezelStyle = .rounded
        refreshAudioDevicesButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        refreshAudioDevicesButton.setContentHuggingPriority(.required, for: .horizontal)

        let remoteDevicePickerStack = NSStackView(views: [remoteInputDevicePopup, refreshAudioDevicesButton])
        remoteDevicePickerStack.orientation = .horizontal
        remoteDevicePickerStack.spacing = 8
        remoteDevicePickerStack.alignment = .centerY
        remoteDevicePickerStack.translatesAutoresizingMaskIntoConstraints = false
        remoteDevicePickerStack.widthAnchor.constraint(equalToConstant: controlColumnWidth - 20).isActive = true
        remoteMicDetailContainer.addArrangedSubview(makeRow(label: "目标输入设备:", control: remoteDevicePickerStack))

        remoteInputDeviceField = NSTextField()
        remoteInputDeviceField.placeholderString = ASRConfig.defaultRemoteInputDeviceUID
        remoteInputDeviceField.delegate = self
        remoteMicDetailContainer.addArrangedSubview(makeRow(label: "设备 UID/名称:", control: remoteInputDeviceField, controlWidth: controlColumnWidth - 20))

        remoteTailDrainField = NSTextField()
        remoteTailDrainField.placeholderString = "\(ASRConfig.defaultRemoteTailDrainMs)"
        remoteTailDrainField.widthAnchor.constraint(equalToConstant: 76).isActive = true
        let tailDrainHint = NSTextField(labelWithString: "ms（尾音缓冲，范围 0-600）")
        tailDrainHint.font = NSFont.systemFont(ofSize: 11.5)
        tailDrainHint.textColor = .secondaryLabelColor
        let tailDrainStack = NSStackView(views: [remoteTailDrainField, tailDrainHint])
        tailDrainStack.orientation = .horizontal
        tailDrainStack.spacing = 8
        remoteMicDetailContainer.addArrangedSubview(makeRow(label: "尾音缓冲:", control: tailDrainStack))

        keyboardAvoidRemoteMicCheckbox = NSButton(
            checkboxWithTitle: "本机键盘听写自动避开远程虚拟麦",
            target: self,
            action: #selector(remoteTriggerSettingsChanged)
        )
        remoteMicDetailContainer.addArrangedSubview(makeIndentedRow(control: keyboardAvoidRemoteMicCheckbox))

        let remoteHintLabel = makeWrappingLabel(
            fontSize: 11.5,
            color: .secondaryLabelColor,
            maxWidth: controlColumnWidth - 20
        )
        remoteHintLabel.stringValue = "提示：推荐在 SayAll 中将语音键设为右 Option 并勾选合成标记；目标虚拟麦不可用时将报错而绝不回退本机麦。"
        remoteMicDetailContainer.addArrangedSubview(makeIndentedRow(control: remoteHintLabel))

        rootStack.addArrangedSubview(makePluginCard(header: remoteCardHeader, detailContainer: remoteMicDetailContainer))
    }

    private func makePluginCardHeader(
        checkbox: NSButton,
        permissionBadges: [String],
        statusLabel: NSTextField
    ) -> NSStackView {
        checkbox.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        checkbox.setContentHuggingPriority(.required, for: .horizontal)

        var views: [NSView] = [checkbox]
        for badge in permissionBadges {
            let pill = NSTextField(labelWithString: " \(badge) ")
            pill.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
            pill.textColor = .secondaryLabelColor
            pill.wantsLayer = true
            pill.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.10).cgColor
            pill.layer?.cornerRadius = 4
            pill.setContentHuggingPriority(.required, for: .horizontal)
            pill.setContentCompressionResistancePriority(.required, for: .horizontal)
            views.append(pill)
        }

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        views.append(spacer)

        statusLabel.alignment = .right
        views.append(statusLabel)

        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(equalToConstant: labelColumnWidth + controlColumnWidth - 10).isActive = true
        return row
    }

    private func makePluginCard(header: NSView, detailContainer: NSStackView) -> NSBox {
        let box = NSBox()
        box.boxType = .custom
        box.cornerRadius = 8
        box.borderWidth = 1
        box.borderColor = NSColor.separatorColor.withAlphaComponent(0.6)
        box.fillColor = NSColor.controlBackgroundColor.withAlphaComponent(0.45)
        box.contentViewMargins = NSSize(width: 10, height: 10)
        box.translatesAutoresizingMaskIntoConstraints = false

        let cardStack = NSStackView(views: [header, detailContainer])
        cardStack.orientation = .vertical
        cardStack.alignment = .leading
        cardStack.spacing = 10
        cardStack.detachesHiddenViews = true
        cardStack.translatesAutoresizingMaskIntoConstraints = false

        box.contentView = cardStack
        box.widthAnchor.constraint(equalToConstant: labelColumnWidth + 10 + controlColumnWidth).isActive = true
        return box
    }

    #if !F5RELAY_WITHOUT_XIAOMI_PLUGIN
    private func makeXiaomiActionPopup() -> NSPopUpButton {
        let popup = NSPopUpButton()
        for action in XiaomiRemoteButtonAction.allCases {
            popup.addItem(withTitle: action.displayName)
            popup.lastItem?.representedObject = action.rawValue
        }
        return popup
    }

    private func selectXiaomiAction(_ action: XiaomiRemoteButtonAction, in popup: NSPopUpButton) {
        if let idx = XiaomiRemoteButtonAction.allCases.firstIndex(of: action) {
            popup.selectItem(at: idx)
        }
    }

    private func selectedXiaomiAction(from popup: NSPopUpButton, fallback: XiaomiRemoteButtonAction) -> XiaomiRemoteButtonAction {
        guard let raw = popup.selectedItem?.representedObject as? String,
              let action = XiaomiRemoteButtonAction(rawValue: raw) else {
            return fallback
        }
        return action
    }
    #endif

    func refreshPluginStatuses() {
        #if !F5RELAY_WITHOUT_XIAOMI_PLUGIN
        if xiaomiBLEStatusLabel != nil {
            let plugin = F5RelayPluginRegistry.shared.plugin(id: Self.xiaomiPluginID)
            let isChecked = (xiaomiDirectBLEEnabledCheckbox?.state == .on)
            let text: String
            let color: NSColor
            if !isChecked {
                text = "未启用"
                color = .secondaryLabelColor
            } else if let plugin {
                text = plugin.statusDisplayText
                if text.contains("已连接") || text.contains("收音中") {
                    color = text.contains("输入监控") ? .systemOrange : .systemGreen
                } else if text.contains("未授权") || text.contains("关闭") || text.contains("未开启") || text.contains("输入监控") {
                    color = .systemOrange
                } else {
                    color = .secondaryLabelColor
                }
            } else {
                text = "待保存后生效"
                color = .secondaryLabelColor
            }
            xiaomiBLEStatusLabel.stringValue = text
            xiaomiBLEStatusLabel.toolTip = text
            xiaomiBLEStatusLabel.textColor = color
            xiaomiCardStatusLabel?.stringValue = text
            xiaomiCardStatusLabel?.toolTip = text
            xiaomiCardStatusLabel?.textColor = color
        }
        #endif

        if remoteCardStatusLabel != nil {
            let remoteOn = (remoteTriggerEnabledCheckbox?.state == .on)
            remoteCardStatusLabel.stringValue = remoteOn ? "已启用" : "未启用"
            remoteCardStatusLabel.textColor = remoteOn ? .systemGreen : .secondaryLabelColor
        }
    }

    private func makeSectionHeader(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        label.textColor = .labelColor
        return label
    }

    private func makeTruncatingStatusLabel(fontSize: CGFloat) -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.font = NSFont.systemFont(ofSize: fontSize)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return label
    }

    private func makeWrappingLabel(
        fontSize: CGFloat,
        color: NSColor,
        maxWidth: CGFloat? = nil
    ) -> NSTextField {
        let width = maxWidth ?? controlColumnWidth
        let label = NSTextField(wrappingLabelWithString: "")
        label.font = NSFont.systemFont(ofSize: fontSize)
        label.textColor = color
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 2
        label.preferredMaxLayoutWidth = width
        label.translatesAutoresizingMaskIntoConstraints = false
        label.widthAnchor.constraint(lessThanOrEqualToConstant: width).isActive = true
        return label
    }

    private func makeSeparator() -> NSBox {
        let sep = NSBox()
        sep.boxType = .separator
        sep.translatesAutoresizingMaskIntoConstraints = false
        sep.widthAnchor.constraint(equalToConstant: labelColumnWidth + 10 + controlColumnWidth).isActive = true
        return sep
    }

    private func makeRow(label: String, control: NSView, controlWidth: CGFloat? = nil) -> NSStackView {
        let titleField = NSTextField(labelWithString: label)
        titleField.alignment = .right
        titleField.font = NSFont.systemFont(ofSize: 12.5)
        titleField.translatesAutoresizingMaskIntoConstraints = false
        titleField.widthAnchor.constraint(equalToConstant: labelColumnWidth).isActive = true

        if control is NSTextField || control is NSPopUpButton {
            control.translatesAutoresizingMaskIntoConstraints = false
            control.widthAnchor.constraint(equalToConstant: controlWidth ?? controlColumnWidth).isActive = true
        }

        let row = NSStackView(views: [titleField, control])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        return row
    }

    private func makeIndentedRow(control: NSView) -> NSStackView {
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.widthAnchor.constraint(equalToConstant: labelColumnWidth).isActive = true

        let row = NSStackView(views: [spacer, control])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        return row
    }

    private func loadFromConfig() {
        let cfg = ASRConfig.shared.snapshot()
        loadedSnapshot = cfg
        backendSegment.selectedSegment = (cfg.backendType == .asrHub) ? 0 : 1
        asrHubURLField.stringValue = cfg.asrHubBaseURL
        lastCheckedASRHubURL = cfg.normalizedASRHubBaseURL

        if let idx = ASRHubProvider.allCases.firstIndex(of: cfg.asrHubProvider) {
            providerPopup.selectItem(at: idx)
        }

        openAIURLField.stringValue = cfg.openAIEndpointURL
        openAIModelField.stringValue = cfg.openAIModel
        openAIAPIKeyField.stringValue = cfg.openAIAPIKey

        polishCheckbox.state = cfg.llmPolishEnabled ? .on : .off
        if cfg.backendType == .openAICompat {
            llmSourceSegment.selectedSegment = 1
        } else {
            llmSourceSegment.selectedSegment = (cfg.llmPolishSource == .asrHubServer) ? 0 : 1
        }

        clientLLMBaseURLField.stringValue = cfg.clientLLMBaseURL
        clientLLMModelField.stringValue = cfg.clientLLMModel
        clientLLMAPIKeyField.stringValue = cfg.clientLLMAPIKey

        serverLLMAPIKeyField.stringValue = ""

        holdThresholdField.stringValue = "\(cfg.holdThresholdMs)"
        baseTimeoutField.stringValue = String(format: "%.0f", cfg.requestTimeoutSeconds)

        #if !F5RELAY_WITHOUT_XIAOMI_PLUGIN
        xiaomiDirectBLEEnabledCheckbox.state = cfg.xiaomiDirectBLEEnabled ? .on : .off
        xiaomiKeyMappingEnabledCheckbox.state = cfg.xiaomiRemoteKeyMappingEnabled ? .on : .off
        selectXiaomiAction(cfg.xiaomiPowerAction, in: xiaomiPowerActionPopup)
        selectXiaomiAction(cfg.xiaomiBackAction, in: xiaomiBackActionPopup)
        selectXiaomiAction(cfg.xiaomiHomeAction, in: xiaomiHomeActionPopup)
        selectXiaomiAction(cfg.xiaomiTVAction, in: xiaomiTVActionPopup)
        selectXiaomiAction(cfg.xiaomiMenuAction, in: xiaomiMenuActionPopup)
        #endif

        remoteTriggerEnabledCheckbox.state = cfg.remoteTriggerEnabled ? .on : .off
        if let keyIdx = RemoteTriggerKey.allCases.firstIndex(of: cfg.remoteTriggerKey) {
            remoteTriggerKeyPopup.selectItem(at: keyIdx)
        }
        remoteRequireMarkerCheckbox.state = cfg.remoteTriggerRequireSyntheticMarker ? .on : .off
        let targetRemoteUID = cfg.normalizedRemoteInputDeviceUID
        remoteInputDeviceField.stringValue = targetRemoteUID
        reloadAudioDevicePopup(selecting: targetRemoteUID)
        remoteTailDrainField.stringValue = "\(cfg.remoteTailDrainMs)"
        keyboardAvoidRemoteMicCheckbox.state = cfg.keyboardAvoidRemoteInputDevice ? .on : .off

        updateCorruptedConfigBanner()
        updateSectionState()
        refreshPluginStatuses()
    }

    private func reloadAudioDevicePopup(selecting identifier: String) {
        let devices = AudioDeviceManager.listInputDevices()
        remoteInputDevicePopup.removeAllItems()

        let defaultUID = ASRConfig.defaultRemoteInputDeviceUID
        let defaultAlias = ASRConfig.defaultRemoteInputDeviceAliasName
        var hasDefaultVirtualMic = false

        for dev in devices {
            let trimmedUID = dev.uid.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedUID == defaultUID
                || dev.name.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(defaultAlias) == .orderedSame {
                hasDefaultVirtualMic = true
            }
            let defaultBadge = dev.isDefaultInput ? " [当前默认]" : ""
            let title = trimmedUID.isEmpty
                ? "\(dev.name)\(defaultBadge)"
                : "\(dev.name) (\(trimmedUID))\(defaultBadge)"
            remoteInputDevicePopup.addItem(withTitle: title)
            remoteInputDevicePopup.lastItem?.representedObject = trimmedUID.isEmpty ? dev.name : trimmedUID
        }

        if !hasDefaultVirtualMic {
            remoteInputDevicePopup.addItem(withTitle: "\(defaultAlias) (\(defaultUID) · 未连接)")
            remoteInputDevicePopup.lastItem?.representedObject = defaultUID
        }

        remoteInputDevicePopup.menu?.addItem(NSMenuItem.separator())
        remoteInputDevicePopup.addItem(withTitle: "自定义 UID / 名称（手动填写下方输入框）")
        remoteInputDevicePopup.lastItem?.representedObject = Self.customRemoteDeviceSentinel

        syncRemoteDevicePopupSelection(for: identifier)
    }

    private func syncRemoteDevicePopupSelection(for identifier: String) {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            for item in remoteInputDevicePopup.itemArray {
                if let rep = item.representedObject as? String,
                   rep != Self.customRemoteDeviceSentinel,
                   (rep == trimmed || rep.caseInsensitiveCompare(trimmed) == .orderedSame) {
                    remoteInputDevicePopup.select(item)
                    return
                }
            }
        }
        if let customItem = remoteInputDevicePopup.itemArray.first(where: {
            ($0.representedObject as? String) == Self.customRemoteDeviceSentinel
        }) {
            remoteInputDevicePopup.select(customItem)
        }
    }

    private func updateCorruptedConfigBanner() {
        let corrupted = ASRConfig.shared.hasCorruptedConfigOnDisk
        corruptedConfigBannerRow.isHidden = !corrupted
        if corrupted, let errDetail = ASRConfig.shared.lastLoadError, !errDetail.isEmpty {
            corruptedConfigBannerLabel.toolTip = errDetail
        } else {
            corruptedConfigBannerLabel.toolTip = nil
        }
    }

    private func buildFormSnapshot(basedOn base: ASRConfigSnapshot) -> ASRConfigSnapshot {
        let backendType: ASRBackendType = (backendSegment.selectedSegment == 0) ? .asrHub : .openAICompat
        let hubURL = asrHubURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let openaiURL = openAIURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let openaiModel = openAIModelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let openAIAPIKey = openAIAPIKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)

        let polishEnabled = (polishCheckbox.state == .on)
        let llmSource: LLMPolishSource = (backendType == .openAICompat || llmSourceSegment.selectedSegment == 1)
            ? .clientDirect
            : .asrHubServer
        let clientLLMURL = clientLLMBaseURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let clientLLMModel = clientLLMModelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let clientLLMAPIKey = clientLLMAPIKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)

        let rawHoldMs = Int(holdThresholdField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
            ?? ASRConfig.defaultHoldThresholdMs
        let holdMs = min(max(rawHoldMs, 150), 2000)

        let rawTimeout = Double(baseTimeoutField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
            ?? ASRConfig.defaultRequestTimeoutSeconds
        let baseTimeout = min(max(rawTimeout, 15.0), 360.0)

        let providerRaw = (providerPopup.selectedItem?.representedObject as? String) ?? ASRHubProvider.auto.rawValue
        let provider = ASRHubProvider(rawValue: providerRaw) ?? .auto

        #if !F5RELAY_WITHOUT_XIAOMI_PLUGIN
        let defaults = ASRConfigSnapshot.defaults
        let xiaomiDirectEnabled = (xiaomiDirectBLEEnabledCheckbox.state == .on)
        let xiaomiKeyMappingEnabled = (xiaomiKeyMappingEnabledCheckbox.state == .on)
        let xiaomiPowerAction = selectedXiaomiAction(from: xiaomiPowerActionPopup, fallback: defaults.xiaomiPowerAction)
        let xiaomiBackAction = selectedXiaomiAction(from: xiaomiBackActionPopup, fallback: defaults.xiaomiBackAction)
        let xiaomiHomeAction = selectedXiaomiAction(from: xiaomiHomeActionPopup, fallback: defaults.xiaomiHomeAction)
        let xiaomiTVAction = selectedXiaomiAction(from: xiaomiTVActionPopup, fallback: defaults.xiaomiTVAction)
        let xiaomiMenuAction = selectedXiaomiAction(from: xiaomiMenuActionPopup, fallback: defaults.xiaomiMenuAction)
        #else
        let xiaomiDirectEnabled = base.xiaomiDirectBLEEnabled
        let xiaomiKeyMappingEnabled = base.xiaomiRemoteKeyMappingEnabled
        let xiaomiPowerAction = base.xiaomiPowerAction
        let xiaomiBackAction = base.xiaomiBackAction
        let xiaomiHomeAction = base.xiaomiHomeAction
        let xiaomiTVAction = base.xiaomiTVAction
        let xiaomiMenuAction = base.xiaomiMenuAction
        #endif

        let remoteEnabled = (remoteTriggerEnabledCheckbox.state == .on)
        let remoteKeyRaw = (remoteTriggerKeyPopup.selectedItem?.representedObject as? String)
            ?? ASRConfig.defaultRemoteTriggerKey.rawValue
        let remoteKey = RemoteTriggerKey(rawValue: remoteKeyRaw) ?? ASRConfig.defaultRemoteTriggerKey
        let remoteRequireMarker = (remoteKey == .f13) ? true : (remoteRequireMarkerCheckbox.state == .on)
        let remoteUIDRaw = remoteInputDeviceField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let remoteUID = remoteUIDRaw.isEmpty ? ASRConfig.defaultRemoteInputDeviceUID : remoteUIDRaw
        let rawTailDrain = Int(remoteTailDrainField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
            ?? ASRConfig.defaultRemoteTailDrainMs
        let tailDrainMs = min(max(rawTailDrain, 0), 600)
        let keyboardAvoidRemote = (keyboardAvoidRemoteMicCheckbox.state == .on)

        return ASRConfigSnapshot(
            operatingMode: base.operatingMode,
            backendType: backendType,
            asrHubBaseURL: hubURL.isEmpty ? ASRConfig.defaultASRHubBaseURL : hubURL,
            asrHubProvider: provider,
            llmPolishEnabled: polishEnabled,
            llmPolishSource: llmSource,
            clientLLMBaseURL: clientLLMURL.isEmpty ? ASRConfig.defaultClientLLMBaseURL : clientLLMURL,
            clientLLMModel: clientLLMModel.isEmpty ? ASRConfig.defaultClientLLMModel : clientLLMModel,
            clientLLMAPIKey: clientLLMAPIKey,
            clientLLMSystemPrompt: base.clientLLMSystemPrompt,
            openAIEndpointURL: openaiURL.isEmpty ? ASRConfig.defaultOpenAIEndpointURL : openaiURL,
            openAIModel: openaiModel.isEmpty ? ASRConfig.defaultOpenAIModel : openaiModel,
            openAIAPIKey: openAIAPIKey,
            soundFeedbackEnabled: base.soundFeedbackEnabled,
            livePreviewEnabled: base.livePreviewEnabled,
            holdThresholdMs: holdMs,
            requestTimeoutSeconds: baseTimeout,
            isRawF5PassThrough: base.isRawF5PassThrough,
            remoteTriggerEnabled: remoteEnabled,
            remoteTriggerKey: remoteKey,
            remoteTriggerRequireSyntheticMarker: remoteRequireMarker,
            remoteTriggerEventUserData: base.remoteTriggerEventUserData,
            remoteInputDeviceUID: remoteUID,
            remoteTailDrainMs: tailDrainMs,
            keyboardAvoidRemoteInputDevice: keyboardAvoidRemote,
            xiaomiDirectBLEEnabled: xiaomiDirectEnabled,
            xiaomiRemotePeripheralUUID: base.xiaomiRemotePeripheralUUID,
            xiaomiRemoteKeyMappingEnabled: xiaomiKeyMappingEnabled,
            xiaomiPowerAction: xiaomiPowerAction,
            xiaomiBackAction: xiaomiBackAction,
            xiaomiHomeAction: xiaomiHomeAction,
            xiaomiTVAction: xiaomiTVAction,
            xiaomiMenuAction: xiaomiMenuAction
        )
    }

    private func hasLocalFormEdits() -> Bool {
        guard let loaded = loadedSnapshot else { return false }
        let edited = buildFormSnapshot(basedOn: loaded)
        return edited != loaded || didUserEditServerLLMFields
    }

    private func updateSectionState() {
        let isHub = (backendSegment.selectedSegment == 0)
        asrHubURLField.alphaValue = isHub ? 1.0 : 0.65
        providerPopup.alphaValue = isHub ? 1.0 : 0.65
        openAIURLField.alphaValue = isHub ? 0.65 : 1.0
        openAIModelField.alphaValue = isHub ? 0.65 : 1.0
        openAIAPIKeyField.alphaValue = isHub ? 0.65 : 1.0

        llmSourceSegment.setEnabled(isHub, forSegment: 0)
        if !isHub && llmSourceSegment.selectedSegment == 0 {
            llmSourceSegment.selectedSegment = 1
        }
        llmBackendHintRow.isHidden = isHub

        let isServerLLM = (llmSourceSegment.selectedSegment == 0)
        serverLLMContainer.isHidden = !isServerLLM
        clientLLMContainer.isHidden = isServerLLM

        let polishOn = (polishCheckbox.state == .on)
        let llmAlpha: CGFloat = polishOn ? 1.0 : 0.72
        llmSourceSegment.alphaValue = llmAlpha
        serverLLMContainer.alphaValue = llmAlpha
        clientLLMContainer.alphaValue = llmAlpha

        #if !F5RELAY_WITHOUT_XIAOMI_PLUGIN
        let xiaomiOn = (xiaomiDirectBLEEnabledCheckbox.state == .on)
        let xiaomiMappingOn = (xiaomiKeyMappingEnabledCheckbox.state == .on)
        xiaomiDetailContainer.isHidden = !xiaomiOn
        xiaomiBLEReconnectButton.isEnabled = xiaomiOn
        xiaomiBLEStatusLabel.alphaValue = xiaomiOn ? 1.0 : 0.65

        let xiaomiPopupAlpha: CGFloat = (xiaomiOn && xiaomiMappingOn) ? 1.0 : 0.65
        for popup in [xiaomiPowerActionPopup, xiaomiBackActionPopup, xiaomiHomeActionPopup, xiaomiTVActionPopup, xiaomiMenuActionPopup] {
            popup?.isEnabled = xiaomiOn && xiaomiMappingOn
            popup?.alphaValue = xiaomiPopupAlpha
        }
        #endif

        let remoteOn = (remoteTriggerEnabledCheckbox.state == .on)
        remoteMicDetailContainer.isHidden = !remoteOn
        let selectedRemoteKeyRaw = (remoteTriggerKeyPopup.selectedItem?.representedObject as? String)
            ?? ASRConfig.defaultRemoteTriggerKey.rawValue
        let selectedRemoteKey = RemoteTriggerKey(rawValue: selectedRemoteKeyRaw) ?? ASRConfig.defaultRemoteTriggerKey
        let isF13Selected = (selectedRemoteKey == .f13)
        if isF13Selected {
            remoteRequireMarkerCheckbox.state = .on
            remoteRequireMarkerCheckbox.isEnabled = false
            remoteRequireMarkerCheckbox.title = "仅拦截 SayAll 合成事件标记 (0x5849414F，选择 F13 时强制开启以保护本机麦克风键)"
            remoteRequireMarkerCheckbox.toolTip = "F13 与本机物理麦克风键 HID 重映射共用键码，选择 F13 时强制校验 SayAll 合成标记以防止劫持本机听写。"
        } else {
            remoteRequireMarkerCheckbox.isEnabled = true
            remoteRequireMarkerCheckbox.title = "仅拦截 SayAll 合成事件标记 (0x5849414F，本机物理键盘原样放行)"
            remoteRequireMarkerCheckbox.toolTip = nil
        }
        refreshPluginStatuses()
    }

    private func refreshASRHubStatusAndLLMConfig(forceOverwriteFields: Bool) {
        activeHealthTask?.cancel()
        activeHealthTask = nil
        activeFetchConfigTask?.cancel()
        activeFetchConfigTask = nil

        let rawURL = asrHubURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawURL.isEmpty else {
            testHealthButton.isEnabled = true
            refreshServerLLMButton.isEnabled = true
            healthStatusLabel.textColor = .systemRed
            healthStatusLabel.stringValue = "请先填写 Base URL"
            healthStatusLabel.toolTip = healthStatusLabel.stringValue
            llmLiveStatusLabel.textColor = .systemOrange
            llmLiveStatusLabel.stringValue = "⚠️ 未填写 asr-hub Base URL，无法读取服务端 LLM 状态"
            return
        }

        lastCheckedASRHubURL = rawURL
        refreshGeneration &+= 1
        let gen = refreshGeneration
        let sessionGen = windowSessionGeneration

        testHealthButton.isEnabled = false
        refreshServerLLMButton.isEnabled = false
        healthStatusLabel.textColor = .secondaryLabelColor
        healthStatusLabel.stringValue = "检测中..."
        healthStatusLabel.toolTip = nil
        llmLiveStatusLabel.textColor = .secondaryLabelColor
        llmLiveStatusLabel.stringValue = "正在读取 asr-hub 服务端 LLM 配置..."

        activeHealthTask = ASRClient.shared.checkHealth(baseURL: rawURL) { [weak self] status in
            guard let self = self,
                  sessionGen == self.windowSessionGeneration,
                  gen == self.refreshGeneration else { return }
            self.activeHealthTask = nil
            self.testHealthButton.isEnabled = true
            if status.isOnline {
                self.healthStatusLabel.textColor = .systemGreen
                let llmText: String
                if let llm = status.llmConfigured {
                    llmText = llm ? "在线 · LLM 已配置" : "在线 · LLM 未配置"
                } else {
                    llmText = "在线"
                }
                let latencyText = status.latencyMs.map { " (\($0)ms)" } ?? ""
                let msg = "✅ \(llmText)\(latencyText)"
                self.healthStatusLabel.stringValue = msg
                self.healthStatusLabel.toolTip = msg
            } else {
                self.healthStatusLabel.textColor = .systemRed
                let msg = "❌ 离线 (\(status.message ?? "不可达"))"
                self.healthStatusLabel.stringValue = msg
                self.healthStatusLabel.toolTip = msg
            }
        }

        activeFetchConfigTask = ASRClient.shared.fetchASRHubLLMConfig(baseURL: rawURL) { [weak self] result in
            guard let self = self,
                  sessionGen == self.windowSessionGeneration,
                  gen == self.refreshGeneration else { return }
            self.activeFetchConfigTask = nil
            self.refreshServerLLMButton.isEnabled = true
            switch result {
            case .success(let serverCfg):
                self.fetchedServerLLMConfig = serverCfg
                self.onServerLLMConfigUpdated?(serverCfg)
                self.applyFetchedServerLLMConfig(serverCfg, forceOverwriteFields: forceOverwriteFields)
            case .failure(let error):
                if case .cancelled = error { return }
                self.fetchedServerLLMConfig = nil
                self.onServerLLMConfigUpdated?(nil)
                self.llmLiveStatusLabel.textColor = .systemOrange
                self.llmLiveStatusLabel.stringValue = "⚠️ 无法读取服务端 LLM 配置: \(error.localizedDescription)"
            }
        }
    }

    private func applyFetchedServerLLMConfig(_ cfg: ASRHubLLMServerConfig, forceOverwriteFields: Bool) {
        if forceOverwriteFields || !didUserEditServerLLMFields {
            serverLLMEnabledCheckbox.state = cfg.enabled ? .on : .off
            serverLLMBaseURLField.stringValue = cfg.baseURL
            serverLLMModelField.stringValue = cfg.model
            serverLLMAPIKeyField.stringValue = ""
            didUserEditServerLLMFields = false
        }

        if !cfg.maskedAPIKey.isEmpty {
            serverLLMAPIKeyField.placeholderString = "已配置: \(cfg.maskedAPIKey)，留空保持不变"
        } else {
            serverLLMAPIKeyField.placeholderString = "未配置，请填写密钥"
        }

        if cfg.isConfigured {
            let keyDesc = cfg.maskedAPIKey.isEmpty ? "无" : cfg.maskedAPIKey
            llmLiveStatusLabel.textColor = .systemGreen
            llmLiveStatusLabel.stringValue = "✅ 服务端已配置: \(cfg.model) @ \(cfg.baseURL) (密钥: \(keyDesc))"
        } else if !cfg.enabled && !cfg.model.isEmpty {
            let endpointDesc = cfg.baseURL.isEmpty ? "未填地址" : cfg.baseURL
            llmLiveStatusLabel.textColor = .systemOrange
            llmLiveStatusLabel.stringValue = "⚠️ 服务端 LLM 未启用 (\(cfg.model) @ \(endpointDesc))"
        } else {
            llmLiveStatusLabel.textColor = .systemOrange
            llmLiveStatusLabel.stringValue = "⚠️ 服务端 LLM 未配置 / 未启用"
        }
    }

    private func hasPendingServerLLMModifications() -> Bool {
        let currentEnabled = (serverLLMEnabledCheckbox.state == .on)
        let currentURL = serverLLMBaseURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentModel = serverLLMModelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let newKey = serverLLMAPIKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)

        if let fetched = fetchedServerLLMConfig {
            return currentEnabled != fetched.enabled
                || currentURL != fetched.baseURL
                || currentModel != fetched.model
                || !newKey.isEmpty
        }
        return didUserEditServerLLMFields
    }

    private func syncServerLLMToHub(closeWindowOnSuccess: Bool) {
        let hubURL = asrHubURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let llmURL = serverLLMBaseURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let llmModel = serverLLMModelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let llmKey = serverLLMAPIKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let llmEnabled = (serverLLMEnabledCheckbox.state == .on)

        guard !hubURL.isEmpty else {
            let msg = "❌ 请先填写 asr-hub Base URL"
            serverLLMSyncStatusLabel.textColor = .systemRed
            serverLLMSyncStatusLabel.stringValue = msg
            serverLLMSyncStatusLabel.toolTip = msg
            return
        }

        if fetchedServerLLMConfig == nil && llmURL.isEmpty && llmModel.isEmpty {
            let msg = "请先等待服务端配置加载完成，或手动填写 LLM 地址与模型"
            serverLLMSyncStatusLabel.textColor = .systemRed
            serverLLMSyncStatusLabel.stringValue = "❌ \(msg)"
            serverLLMSyncStatusLabel.toolTip = msg
            errorLabel.stringValue = msg
            return
        }

        if llmEnabled && (llmURL.isEmpty || llmModel.isEmpty) {
            let msg = "启用服务端 LLM 时请填写 LLM Base URL 与 Model"
            serverLLMSyncStatusLabel.textColor = .systemRed
            serverLLMSyncStatusLabel.stringValue = "❌ \(msg)"
            serverLLMSyncStatusLabel.toolTip = msg
            if closeWindowOnSuccess {
                errorLabel.stringValue = msg
            }
            return
        }

        activeSyncTask?.cancel()
        activeSyncTask = nil
        syncGeneration &+= 1
        let currentSyncGen = syncGeneration
        let sessionGen = windowSessionGeneration

        syncServerLLMButton.isEnabled = false
        saveButton.isEnabled = false
        serverLLMSyncStatusLabel.textColor = .secondaryLabelColor
        serverLLMSyncStatusLabel.stringValue = "同步中..."
        serverLLMSyncStatusLabel.toolTip = nil

        activeSyncTask = ASRClient.shared.updateASRHubLLMConfig(
            baseURL: hubURL,
            enabled: llmEnabled,
            llmBaseURL: llmURL.isEmpty ? nil : llmURL,
            model: llmModel.isEmpty ? nil : llmModel,
            apiKey: llmKey.isEmpty ? nil : llmKey
        ) { [weak self] result in
            guard let self = self,
                  sessionGen == self.windowSessionGeneration,
                  currentSyncGen == self.syncGeneration else { return }
            self.activeSyncTask = nil
            self.syncServerLLMButton.isEnabled = true
            self.saveButton.isEnabled = true

            switch result {
            case .success(let updated):
                self.fetchedServerLLMConfig = updated
                self.didUserEditServerLLMFields = false
                self.applyFetchedServerLLMConfig(updated, forceOverwriteFields: true)
                let okMsg = "✅ 已同步到 asr-hub"
                self.serverLLMSyncStatusLabel.textColor = .systemGreen
                self.serverLLMSyncStatusLabel.stringValue = okMsg
                self.serverLLMSyncStatusLabel.toolTip = okMsg
                self.onServerLLMConfigUpdated?(updated)
                self.onSaved?()
                if closeWindowOnSuccess {
                    self.errorLabel.stringValue = ""
                    self.window?.close()
                }
            case .failure(let error):
                if case .cancelled = error { return }
                let failShort = "❌ 同步失败"
                self.serverLLMSyncStatusLabel.textColor = .systemRed
                self.serverLLMSyncStatusLabel.stringValue = failShort
                self.serverLLMSyncStatusLabel.toolTip = error.localizedDescription
                if closeWindowOnSuccess {
                    self.errorLabel.stringValue = "本地设置已保存，但同步 asr-hub LLM 失败: \(error.localizedDescription)"
                } else {
                    self.errorLabel.stringValue = "同步 asr-hub LLM 失败: \(error.localizedDescription)"
                }
            }
        }
    }

    // MARK: - NSTextFieldDelegate

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        if field === asrHubURLField {
            // 切换目标 asr-hub 地址时清空旧服务器快照与修改标记，防止将 Hub A 的配置误推到 Hub B
            fetchedServerLLMConfig = nil
            didUserEditServerLLMFields = false
            refreshGeneration &+= 1
            syncGeneration &+= 1
            activeHealthTask?.cancel()
            activeHealthTask = nil
            activeFetchConfigTask?.cancel()
            activeFetchConfigTask = nil
            activeSyncTask?.cancel()
            activeSyncTask = nil
            testHealthButton.isEnabled = true
            refreshServerLLMButton.isEnabled = true
            syncServerLLMButton.isEnabled = true
            saveButton.isEnabled = true
            serverLLMEnabledCheckbox.state = .off
            serverLLMBaseURLField.stringValue = ""
            serverLLMModelField.stringValue = ""
            serverLLMAPIKeyField.stringValue = ""
            serverLLMAPIKeyField.placeholderString = "请刷新读取新服务端配置"
            serverLLMSyncStatusLabel.stringValue = ""
            serverLLMSyncStatusLabel.toolTip = nil
            llmLiveStatusLabel.textColor = .secondaryLabelColor
            llmLiveStatusLabel.stringValue = "asr-hub 地址已变更，结束编辑或点击刷新以读取服务端 LLM 配置"
        } else if field === serverLLMBaseURLField || field === serverLLMModelField || field === serverLLMAPIKeyField {
            didUserEditServerLLMFields = true
        } else if field === remoteInputDeviceField {
            syncRemoteDevicePopupSelection(for: remoteInputDeviceField.stringValue)
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        if field === asrHubURLField {
            let trimmed = asrHubURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && trimmed != lastCheckedASRHubURL {
                refreshASRHubStatusAndLLMConfig(forceOverwriteFields: true)
            }
        }
    }

    // MARK: - Actions

    @objc private func backendSelectionChanged() {
        let isHub = (backendSegment.selectedSegment == 0)
        if !isHub {
            llmSourceSegment.selectedSegment = 1
        }
        updateSectionState()
        if isHub && fetchedServerLLMConfig == nil {
            refreshASRHubStatusAndLLMConfig(forceOverwriteFields: false)
        }
    }

    @objc private func polishCheckboxChanged() {
        updateSectionState()
    }

    @objc private func llmSourceChanged() {
        updateSectionState()
    }

    @objc private func serverLLMFieldEdited() {
        didUserEditServerLLMFields = true
    }

    #if !F5RELAY_WITHOUT_XIAOMI_PLUGIN
    @objc private func xiaomiSettingsChanged() {
        updateSectionState()
    }

    @objc private func reconnectXiaomiBLEClicked() {
        let savedEnabled = ASRConfig.shared.snapshot().xiaomiDirectBLEEnabled
        if savedEnabled {
            F5RelayPluginRegistry.shared.handleReconnectRequest(pluginID: Self.xiaomiPluginID)
            refreshPluginStatuses()
        } else {
            xiaomiBLEStatusLabel.textColor = .systemOrange
            xiaomiBLEStatusLabel.stringValue = "请先点击「保存」以启用小米蓝牙直连"
            xiaomiBLEStatusLabel.toolTip = xiaomiBLEStatusLabel.stringValue
        }
    }
    #endif

    @objc private func remoteTriggerSettingsChanged() {
        updateSectionState()
    }

    @objc private func remoteInputDevicePopupChanged() {
        guard let rep = remoteInputDevicePopup.selectedItem?.representedObject as? String,
              rep != Self.customRemoteDeviceSentinel else {
            return
        }
        remoteInputDeviceField.stringValue = rep
    }

    @objc private func refreshAudioDevicesClicked() {
        let current = remoteInputDeviceField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        reloadAudioDevicePopup(selecting: current.isEmpty ? ASRConfig.defaultRemoteInputDeviceUID : current)
    }

    @objc private func testASRHubHealthClicked() {
        refreshASRHubStatusAndLLMConfig(forceOverwriteFields: false)
    }

    @objc private func refreshServerLLMClicked() {
        serverLLMSyncStatusLabel.stringValue = ""
        refreshASRHubStatusAndLLMConfig(forceOverwriteFields: true)
    }

    @objc private func syncServerLLMClicked() {
        errorLabel.stringValue = ""
        syncServerLLMToHub(closeWindowOnSuccess: false)
    }

    @objc private func testClientLLMClicked() {
        let baseURL = clientLLMBaseURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = clientLLMModelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let apiKey = clientLLMAPIKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)

        guard ASRClient.buildChatCompletionsURL(from: baseURL) != nil else {
            let msg = "❌ 请输入有效的 http:// 或 https:// LLM Base URL"
            clientLLMTestStatusLabel.textColor = .systemRed
            clientLLMTestStatusLabel.stringValue = msg
            clientLLMTestStatusLabel.toolTip = msg
            return
        }

        activeClientLLMTestTask?.cancel()
        activeClientLLMTestTask = nil
        let sessionGen = windowSessionGeneration

        testClientLLMButton.isEnabled = false
        clientLLMTestStatusLabel.textColor = .secondaryLabelColor
        clientLLMTestStatusLabel.stringValue = "测试润色中..."
        clientLLMTestStatusLabel.toolTip = nil

        activeClientLLMTestTask = ASRClient.shared.testClientLLM(
            baseURL: baseURL,
            model: model.isEmpty ? ASRConfig.defaultClientLLMModel : model,
            apiKey: apiKey
        ) { [weak self] ok, outputOrError, latencyMs in
            guard let self = self, sessionGen == self.windowSessionGeneration else { return }
            self.activeClientLLMTestTask = nil
            self.testClientLLMButton.isEnabled = true
            if ok {
                let preview = outputOrError.count > 36
                    ? String(outputOrError.prefix(36)) + "…"
                    : outputOrError
                let msg = "✅ 润色正常 (\(latencyMs)ms): \(preview)"
                self.clientLLMTestStatusLabel.textColor = .systemGreen
                self.clientLLMTestStatusLabel.stringValue = msg
                self.clientLLMTestStatusLabel.toolTip = "✅ (\(latencyMs)ms): \(outputOrError)"
            } else {
                let msg = "❌ 失败 (\(latencyMs)ms): \(outputOrError)"
                self.clientLLMTestStatusLabel.textColor = .systemRed
                self.clientLLMTestStatusLabel.stringValue = msg
                self.clientLLMTestStatusLabel.toolTip = msg
            }
        }
    }

    @objc private func openConfigFileClicked() {
        let url = ASRConfig.shared.ensureConfigFileExists()
        if !NSWorkspace.shared.open(url) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    @objc private func resetDefaults() {
        cancelActiveRequests()
        fetchedServerLLMConfig = nil
        didUserEditServerLLMFields = false
        lastCheckedASRHubURL = ""

        testHealthButton.isEnabled = true
        refreshServerLLMButton.isEnabled = true
        syncServerLLMButton.isEnabled = true
        testClientLLMButton.isEnabled = true
        saveButton.isEnabled = true

        asrHubURLField.stringValue = ASRConfig.defaultASRHubBaseURL
        providerPopup.selectItem(at: 0)
        polishCheckbox.state = .off
        llmSourceSegment.selectedSegment = (backendSegment.selectedSegment == 0) ? 0 : 1
        serverLLMEnabledCheckbox.state = .off
        serverLLMBaseURLField.stringValue = ""
        serverLLMModelField.stringValue = ""
        serverLLMAPIKeyField.stringValue = ""
        serverLLMAPIKeyField.placeholderString = "请刷新读取默认服务端配置"
        serverLLMSyncStatusLabel.stringValue = ""
        serverLLMSyncStatusLabel.toolTip = nil
        clientLLMBaseURLField.stringValue = ASRConfig.defaultClientLLMBaseURL
        clientLLMModelField.stringValue = ASRConfig.defaultClientLLMModel
        clientLLMTestStatusLabel.stringValue = ""
        clientLLMTestStatusLabel.toolTip = nil
        openAIURLField.stringValue = ASRConfig.defaultOpenAIEndpointURL
        openAIModelField.stringValue = ASRConfig.defaultOpenAIModel
        holdThresholdField.stringValue = "\(ASRConfig.defaultHoldThresholdMs)"
        baseTimeoutField.stringValue = String(format: "%.0f", ASRConfig.defaultRequestTimeoutSeconds)
        #if !F5RELAY_WITHOUT_XIAOMI_PLUGIN
        let defaults = ASRConfigSnapshot.defaults
        xiaomiDirectBLEEnabledCheckbox.state = defaults.xiaomiDirectBLEEnabled ? .on : .off
        xiaomiKeyMappingEnabledCheckbox.state = defaults.xiaomiRemoteKeyMappingEnabled ? .on : .off
        selectXiaomiAction(defaults.xiaomiPowerAction, in: xiaomiPowerActionPopup)
        selectXiaomiAction(defaults.xiaomiBackAction, in: xiaomiBackActionPopup)
        selectXiaomiAction(defaults.xiaomiHomeAction, in: xiaomiHomeActionPopup)
        selectXiaomiAction(defaults.xiaomiTVAction, in: xiaomiTVActionPopup)
        selectXiaomiAction(defaults.xiaomiMenuAction, in: xiaomiMenuActionPopup)
        #endif

        remoteTriggerEnabledCheckbox.state = ASRConfig.defaultRemoteTriggerEnabled ? .on : .off
        if let keyIdx = RemoteTriggerKey.allCases.firstIndex(of: ASRConfig.defaultRemoteTriggerKey) {
            remoteTriggerKeyPopup.selectItem(at: keyIdx)
        }
        remoteRequireMarkerCheckbox.state = ASRConfig.defaultRemoteTriggerRequireSyntheticMarker ? .on : .off
        remoteInputDeviceField.stringValue = ASRConfig.defaultRemoteInputDeviceUID
        reloadAudioDevicePopup(selecting: ASRConfig.defaultRemoteInputDeviceUID)
        remoteTailDrainField.stringValue = "\(ASRConfig.defaultRemoteTailDrainMs)"
        keyboardAvoidRemoteMicCheckbox.state = ASRConfig.defaultKeyboardAvoidRemoteInputDevice ? .on : .off
        errorLabel.stringValue = ""
        let hint = "已填充默认参数（未清除 API Key），点击保存生效"
        healthStatusLabel.stringValue = hint
        healthStatusLabel.toolTip = hint
        healthStatusLabel.textColor = .secondaryLabelColor
        llmLiveStatusLabel.textColor = .secondaryLabelColor
        llmLiveStatusLabel.stringValue = "已恢复默认地址，可点击「刷新服务端配置」检测"
        updateSectionState()
    }

    @objc private func cancelClicked() {
        window?.close()
    }

    @objc private func saveClicked() {
        let backendType: ASRBackendType = (backendSegment.selectedSegment == 0) ? .asrHub : .openAICompat
        let hubURL = asrHubURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let openaiURL = openAIURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)

        let polishEnabled = (polishCheckbox.state == .on)
        let llmSource: LLMPolishSource = (backendType == .openAICompat || llmSourceSegment.selectedSegment == 1)
            ? .clientDirect
            : .asrHubServer
        let clientLLMURL = clientLLMBaseURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)

        let activeASRURL = (backendType == .asrHub) ? hubURL : openaiURL
        guard let parsed = URL(string: activeASRURL),
              let scheme = parsed.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              parsed.host != nil else {
            errorLabel.stringValue = "请输入有效的 http:// 或 https:// ASR 服务地址"
            return
        }

        if polishEnabled && llmSource == .clientDirect {
            let resolvedClientURL = clientLLMURL.isEmpty ? ASRConfig.defaultClientLLMBaseURL : clientLLMURL
            guard ASRClient.buildChatCompletionsURL(from: resolvedClientURL) != nil else {
                errorLabel.stringValue = "请输入有效的 http:// 或 https:// 客户端直连 LLM Base URL"
                return
            }
        }

        // 先尝试从磁盘热加载最新配置，感知外部手工修改或损坏状态
        _ = ASRConfig.shared.reloadFromFile(force: true)
        updateCorruptedConfigBanner()

        let latestDisk = ASRConfig.shared.snapshot()
        let formSnapshot = buildFormSnapshot(basedOn: latestDisk)

        let targetToSave: ASRConfigSnapshot
        let allowOverwriteCorrupted: Bool

        if ASRConfig.shared.hasCorruptedConfigOnDisk {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "原配置文件存在语法错误"
            alert.informativeText = "原配置文件存在语法错误，继续保存将先备份原文件至 .bak 后覆盖。"
            alert.addButton(withTitle: "备份并覆盖保存")
            alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else {
                return
            }
            targetToSave = formSnapshot
            allowOverwriteCorrupted = true
        } else if let loaded = loadedSnapshot {
            let (merged, conflicts) = ASRConfig.mergeFormEdits(
                loaded: loaded,
                edited: formSnapshot,
                latestDisk: latestDisk
            )
            if !conflicts.isEmpty {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "配置文件已在外部被修改"
                alert.informativeText = "以下配置项同时被外部文件修改：\n• \(conflicts.joined(separator: "\n• "))"
                alert.addButton(withTitle: "重新加载磁盘配置")
                alert.addButton(withTitle: "仍用当前表单覆盖")
                if alert.runModal() == .alertFirstButtonReturn {
                    loadFromConfig()
                    refreshASRHubStatusAndLLMConfig(forceOverwriteFields: true)
                    return
                }
            }
            targetToSave = merged
            allowOverwriteCorrupted = false
        } else {
            targetToSave = formSnapshot
            allowOverwriteCorrupted = false
        }

        guard ASRConfig.shared.saveSnapshot(targetToSave, allowOverwriteCorrupted: allowOverwriteCorrupted) else {
            errorLabel.stringValue = "保存配置文件失败，请检查 ~/.config/f5relay/config.json 权限"
            return
        }

        KeyInterceptor.shared.syncFromConfig()
        loadedSnapshot = ASRConfig.shared.snapshot()
        updateCorruptedConfigBanner()
        errorLabel.stringValue = ""
        onSaved?()

        if backendType == .asrHub && llmSource == .asrHubServer && hasPendingServerLLMModifications() {
            syncServerLLMToHub(closeWindowOnSuccess: true)
            return
        }

        window?.close()
    }
}
