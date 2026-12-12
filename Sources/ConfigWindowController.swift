import Cocoa
import ApplicationServices
import AVFoundation
import ServiceManagement

private final class FlippedClipDocumentView: NSView {
    override var isFlipped: Bool { true }
}

private final class FullWidthStackView: NSStackView {
    private var trailingConstraints: [ObjectIdentifier: NSLayoutConstraint] = [:]
    private var hiddenObservations: [ObjectIdentifier: NSKeyValueObservation] = [:]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        orientation = .vertical
        alignment = .leading
        distribution = .fill
        detachesHiddenViews = true
    }

    convenience init(arrangedViews: [NSView]) {
        self.init(frame: .zero)
        for view in arrangedViews {
            addArrangedSubview(view)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func addArrangedSubview(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        let key = ObjectIdentifier(view)
        hiddenObservations[key] = view.observe(\.isHidden, options: [.new]) { [weak self, weak view] _, _ in
            guard let self, let view else { return }
            if view.isHidden {
                self.unpinChildTrailing(view)
            } else if view.superview === self {
                self.pinChildTrailing(view)
            }
        }
        super.addArrangedSubview(view)
        if view.superview === self && !view.isHidden {
            pinChildTrailing(view)
        }
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        if arrangedSubviews.contains(subview) && !subview.isHidden {
            pinChildTrailing(subview)
        }
    }

    override func willRemoveSubview(_ subview: NSView) {
        unpinChildTrailing(subview)
        super.willRemoveSubview(subview)
    }

    private func pinChildTrailing(_ view: NSView) {
        let key = ObjectIdentifier(view)
        if let existing = trailingConstraints[key], existing.isActive {
            return
        }
        let constraint = view.trailingAnchor.constraint(equalTo: trailingAnchor)
        constraint.priority = NSLayoutConstraint.Priority(999)
        constraint.isActive = true
        trailingConstraints[key] = constraint
    }

    private func unpinChildTrailing(_ view: NSView) {
        let key = ObjectIdentifier(view)
        if let existing = trailingConstraints.removeValue(forKey: key) {
            existing.isActive = false
        }
    }
}

final class ConfigWindowController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    private enum SettingsTab: Int, CaseIterable {
        case asr = 0
        case llm = 1
        case general = 2
        case plugins = 3

        var title: String {
            switch self {
            case .asr:
                return "语音识别"
            case .llm:
                return "LLM 润色"
            case .general:
                return "听写常规"
            case .plugins:
                return "扩展插件"
            }
        }

        var identifier: String {
            switch self {
            case .asr:
                return "asr"
            case .llm:
                return "llm"
            case .general:
                return "general"
            case .plugins:
                return "plugins"
            }
        }
    }

    // 顶部导航与异常配置告警
    private var tabSegment: NSSegmentedControl!
    private var tabView: NSTabView!
    private var tabScrollViews: [NSScrollView] = []
    private var corruptedConfigBannerBox: NSBox!
    private var corruptedConfigBannerLabel: NSTextField!

    // MARK: - Tab 1: 语音识别
    private var backendSegment: NSSegmentedControl!
    private var healthStatusRow: NSStackView!
    private var testHealthButton: NSButton!
    private var healthStatusLabel: NSTextField!
    private var openAIHealthHintRow: NSStackView!

    private var asrHubCard: NSBox!
    private var asrHubURLField: NSTextField!
    private var providerPopup: NSPopUpButton!

    private var openAICard: NSBox!
    private var openAIURLField: NSTextField!
    private var openAIModelField: NSTextField!
    private var openAIAPIKeyField: NSSecureTextField!

    // MARK: - Tab 2: LLM 润色
    private var polishCheckbox: NSButton!
    private var llmSourceSegment: NSSegmentedControl!
    private var llmBackendHintLabel: NSTextField!
    private var llmBackendHintRow: NSStackView!

    private var serverLLMCard: NSBox!
    private var llmLiveStatusLabel: NSTextField!
    private var refreshServerLLMButton: NSButton!
    private var openASRHubWebUIButton: NSButton!

    private var clientLLMCard: NSBox!
    private var clientLLMBaseURLField: NSTextField!
    private var clientLLMModelField: NSTextField!
    private var clientLLMAPIKeyField: NSSecureTextField!
    private var clientLLMSystemPromptTextView: NSTextView!
    private var testClientLLMButton: NSButton!
    private var clientLLMTestStatusLabel: NSTextField!

    // MARK: - Tab 3: 听写常规
    private var operatingModeSegment: NSSegmentedControl!
    private var operatingModeHintLabel: NSTextField!
    private var launchAtLoginCheckbox: NSButton!
    private var launchAtLoginStatusLabel: NSTextField!
    private var accessibilityStatusLabel: NSTextField!
    private var accessibilityActionButton: NSButton!
    private var microphoneStatusLabel: NSTextField!
    private var microphoneActionButton: NSButton!
    private var livePreviewCheckbox: NSButton!
    private var soundFeedbackCheckbox: NSButton!
    private var rawF5PassThroughCheckbox: NSButton!
    private var holdThresholdField: NSTextField!
    private var baseTimeoutField: NSTextField!
    private var keyboardAvoidRemoteMicCheckbox: NSButton!

    // MARK: - Tab 4: 扩展插件
    #if !F5RELAY_WITHOUT_XIAOMI_PLUGIN
    private static let xiaomiPluginID = "xiaomi-remote"
    private var xiaomiDirectBLEEnabledCheckbox: NSButton!
    private var xiaomiCardStatusLabel: NSTextField!
    private var xiaomiBLEStatusLabel: NSTextField!
    private var xiaomiBatteryPillBox: NSBox!
    private var xiaomiBatteryPillLabel: NSTextField!
    private var xiaomiBLEReconnectButton: NSButton!
    private var xiaomiInputMonitoringStatusLabel: NSTextField!
    private var xiaomiInputMonitoringButton: NSButton!
    private var xiaomiInputMonitoringHintLabel: NSTextField!
    private var xiaomiInputMonitoringHintRow: NSStackView!
    private var xiaomiDetailContainer: NSStackView!
    private var xiaomiKeyMappingEnabledCheckbox: NSButton!
    private var xiaomiDiagramView: XiaomiRemoteDiagramView!
    private var xiaomiPowerActionPopup: NSPopUpButton!
    private var xiaomiBackActionPopup: NSPopUpButton!
    private var xiaomiHomeActionPopup: NSPopUpButton!
    private var xiaomiTVActionPopup: NSPopUpButton!
    private var xiaomiMenuActionPopup: NSPopUpButton!
    #endif

    private var remoteTriggerEnabledCheckbox: NSButton!
    private var remoteCardStatusLabel: NSTextField!
    private var remoteMicDetailContainer: NSStackView!
    private var remoteTriggerKeyPopup: NSPopUpButton!
    private var remoteRequireMarkerCheckbox: NSButton!
    private var remoteRequireMarkerHintLabel: NSTextField!
    private var remoteInputDevicePopup: NSPopUpButton!
    private var refreshAudioDevicesButton: NSButton!
    private var remoteInputDeviceField: NSTextField!
    private var remoteTailDrainField: NSTextField!

    private static let customRemoteDeviceSentinel = "__CUSTOM_REMOTE_DEVICE__"

    // MARK: - 底部操作区
    private var errorLabel: NSTextField!
    private var saveButton: NSButton!

    private var onSaved: (() -> Void)?
    private var onServerLLMConfigUpdated: ((ASRHubLLMServerConfig?) -> Void)?

    private var windowSessionGeneration: UInt64 = 0
    private var refreshGeneration: UInt64 = 0
    private var clientLLMTestGeneration: UInt64 = 0
    private var loadedSnapshot: ASRConfigSnapshot?
    private var fetchedServerLLMConfig: ASRHubLLMServerConfig?
    private var lastCheckedASRHubURL: String = ""

    private var activeHealthTask: URLSessionDataTask?
    private var activeFetchConfigTask: URLSessionDataTask?
    private var activeClientLLMTestTask: URLSessionDataTask?
    private var appDidBecomeActiveObserver: NSObjectProtocol?

    private let labelColumnWidth: CGFloat = 112

    init(
        onSaved: (() -> Void)?,
        onServerLLMConfigUpdated: ((ASRHubLLMServerConfig?) -> Void)? = nil
    ) {
        self.onSaved = onSaved
        self.onServerLLMConfigUpdated = onServerLLMConfigUpdated

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 660, height: 560),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "F5Relay 设置"
        window.minSize = NSSize(width: 600, height: 480)
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)
        window.delegate = self

        buildUI(in: window)
        loadFromConfig()

        appDidBecomeActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshPermissionsIfVisible()
        }
    }

    deinit {
        if let observer = appDidBecomeActiveObserver {
            NotificationCenter.default.removeObserver(observer)
        }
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

        setErrorMessage(nil)
        healthStatusLabel.stringValue = ""
        healthStatusLabel.toolTip = nil
        clientLLMTestStatusLabel.stringValue = ""
        clientLLMTestStatusLabel.toolTip = nil
        launchAtLoginStatusLabel.stringValue = ""
        launchAtLoginStatusLabel.toolTip = nil
        fetchedServerLLMConfig = nil

        saveButton.isEnabled = true
        refreshServerLLMButton.isEnabled = true
        testHealthButton.isEnabled = true
        testClientLLMButton.isEnabled = true
        F5RelayPluginRegistry.shared.plugins.forEach { $0.handlePermissionRefresh() }
        refreshSystemPermissions()
        refreshLaunchAtLoginState()
        refreshPluginStatuses()

        for scrollView in tabScrollViews {
            scrollView.contentView.scroll(to: .zero)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }

        window?.center()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)

        refreshASRHubStatusAndLLMConfig()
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
        if !ASRConfig.shared.hasCorruptedConfigOnDisk,
           !hasLocalFormEdits(),
           (reloaded || currentDisk != loadedSnapshot) {
            let oldHubURL = loadedSnapshot?.normalizedASRHubBaseURL
            loadFromConfig()
            if oldHubURL != currentDisk.normalizedASRHubBaseURL {
                refreshASRHubStatusAndLLMConfig()
            }
        }

        refreshPermissionsIfVisible()
    }

    private func refreshPermissionsIfVisible() {
        guard window?.isVisible == true else { return }
        F5RelayPluginRegistry.shared.plugins.forEach { $0.handlePermissionRefresh() }
        refreshSystemPermissions()
        refreshLaunchAtLoginState()
        refreshPluginStatuses()
    }

    private func cancelActiveRequests() {
        refreshGeneration &+= 1
        clientLLMTestGeneration &+= 1
        activeHealthTask?.cancel()
        activeHealthTask = nil
        activeFetchConfigTask?.cancel()
        activeFetchConfigTask = nil
        activeClientLLMTestTask?.cancel()
        activeClientLLMTestTask = nil
    }

    private func selectTab(_ tab: SettingsTab) {
        tabSegment.selectedSegment = tab.rawValue
        tabView.selectTabViewItem(at: tab.rawValue)
    }

    // MARK: - UI Construction

    private func buildUI(in window: NSWindow) {
        let content = NSView(frame: window.contentRect(forFrameRect: window.frame))
        window.contentView = content

        // MARK: 顶部导航栏 + 损坏告警条
        tabSegment = NSSegmentedControl(
            labels: SettingsTab.allCases.map(\.title),
            trackingMode: .selectOne,
            target: self,
            action: #selector(tabSelectionChanged)
        )
        tabSegment.segmentStyle = .rounded
        tabSegment.segmentDistribution = .fillEqually
        tabSegment.selectedSegment = SettingsTab.asr.rawValue
        tabSegment.translatesAutoresizingMaskIntoConstraints = false

        let tabBarRow = NSView()
        tabBarRow.translatesAutoresizingMaskIntoConstraints = false
        tabBarRow.addSubview(tabSegment)
        NSLayoutConstraint.activate([
            tabSegment.centerXAnchor.constraint(equalTo: tabBarRow.centerXAnchor),
            tabSegment.topAnchor.constraint(equalTo: tabBarRow.topAnchor),
            tabSegment.bottomAnchor.constraint(equalTo: tabBarRow.bottomAnchor),
            tabSegment.widthAnchor.constraint(greaterThanOrEqualToConstant: 420),
            tabSegment.leadingAnchor.constraint(greaterThanOrEqualTo: tabBarRow.leadingAnchor),
            tabSegment.trailingAnchor.constraint(lessThanOrEqualTo: tabBarRow.trailingAnchor)
        ])

        corruptedConfigBannerLabel = makeWrappingLabel(
            text: "⚠️ 配置文件存在语法错误，已暂停自动写入（点击左下角「打开配置文件」修复，或点保存先备份 .bak 后覆盖）",
            fontSize: 12,
            weight: .medium,
            color: .systemRed
        )
        corruptedConfigBannerBox = NSBox()
        corruptedConfigBannerBox.boxType = .custom
        corruptedConfigBannerBox.cornerRadius = 8
        corruptedConfigBannerBox.borderWidth = 1
        corruptedConfigBannerBox.borderColor = NSColor.systemRed.withAlphaComponent(0.35)
        corruptedConfigBannerBox.fillColor = NSColor.systemRed.withAlphaComponent(0.08)
        corruptedConfigBannerBox.contentViewMargins = .zero
        corruptedConfigBannerBox.translatesAutoresizingMaskIntoConstraints = false
        corruptedConfigBannerBox.isHidden = true
        if let bannerContent = corruptedConfigBannerBox.contentView {
            bannerContent.addSubview(corruptedConfigBannerLabel)
            NSLayoutConstraint.activate([
                corruptedConfigBannerLabel.leadingAnchor.constraint(equalTo: bannerContent.leadingAnchor, constant: 12),
                corruptedConfigBannerLabel.trailingAnchor.constraint(equalTo: bannerContent.trailingAnchor, constant: -12),
                corruptedConfigBannerLabel.topAnchor.constraint(equalTo: bannerContent.topAnchor, constant: 8),
                corruptedConfigBannerLabel.bottomAnchor.constraint(equalTo: bannerContent.bottomAnchor, constant: -8)
            ])
        }

        let headerStack = FullWidthStackView(arrangedViews: [tabBarRow, corruptedConfigBannerBox])
        headerStack.spacing = 10
        headerStack.translatesAutoresizingMaskIntoConstraints = false

        let headerSeparator = NSBox()
        headerSeparator.boxType = .separator
        headerSeparator.translatesAutoresizingMaskIntoConstraints = false

        // MARK: 中间 4-Tab 内容区
        tabView = NSTabView()
        tabView.tabViewType = .noTabsNoBorder
        tabView.drawsBackground = false
        tabView.translatesAutoresizingMaskIntoConstraints = false
        tabScrollViews = []

        addTab(.asr, to: tabView) { stack in
            self.buildASRTab(into: stack)
        }
        addTab(.llm, to: tabView) { stack in
            self.buildLLMTab(into: stack)
        }
        addTab(.general, to: tabView) { stack in
            self.buildGeneralTab(into: stack)
        }
        addTab(.plugins, to: tabView) { stack in
            self.buildPluginsTab(into: stack)
        }
        tabView.selectTabViewItem(at: SettingsTab.asr.rawValue)

        // MARK: 底部固定操作栏
        let footerSeparator = NSBox()
        footerSeparator.boxType = .separator
        footerSeparator.translatesAutoresizingMaskIntoConstraints = false

        errorLabel = makeWrappingLabel(text: "", fontSize: 12, weight: .medium, color: .systemRed)
        errorLabel.isHidden = true

        let openConfigButton = NSButton(title: "打开配置文件", target: self, action: #selector(openConfigFileClicked))
        openConfigButton.bezelStyle = .rounded
        openConfigButton.toolTip = "~/.config/f5relay/config.json"

        let resetButton = NSButton(title: "恢复默认", target: self, action: #selector(resetDefaults))
        resetButton.bezelStyle = .rounded

        let spacer = NSView()
        spacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)

        let cancelButton = NSButton(title: "取消", target: self, action: #selector(cancelClicked))
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"

        saveButton = NSButton(title: "保存并生效", target: self, action: #selector(saveClicked))
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"

        let buttonRow = NSStackView(views: [openConfigButton, resetButton, spacer, cancelButton, saveButton])
        buttonRow.orientation = .horizontal
        buttonRow.distribution = .fill
        buttonRow.spacing = 8
        buttonRow.alignment = .centerY
        buttonRow.translatesAutoresizingMaskIntoConstraints = false

        let footerStack = FullWidthStackView(arrangedViews: [errorLabel, buttonRow])
        footerStack.spacing = 8
        footerStack.translatesAutoresizingMaskIntoConstraints = false

        content.addSubview(headerStack)
        content.addSubview(headerSeparator)
        content.addSubview(tabView)
        content.addSubview(footerSeparator)
        content.addSubview(footerStack)

        NSLayoutConstraint.activate([
            headerStack.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            headerStack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            headerStack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),

            headerSeparator.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 12),
            headerSeparator.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            headerSeparator.trailingAnchor.constraint(equalTo: content.trailingAnchor),

            tabView.topAnchor.constraint(equalTo: headerSeparator.bottomAnchor),
            tabView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            tabView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            tabView.bottomAnchor.constraint(equalTo: footerSeparator.topAnchor),

            footerSeparator.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            footerSeparator.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            footerSeparator.bottomAnchor.constraint(equalTo: footerStack.topAnchor, constant: -10),

            footerStack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            footerStack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            footerStack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14)
        ])
    }

    private func addTab(
        _ tab: SettingsTab,
        to tabView: NSTabView,
        populate: (NSStackView) -> Void
    ) {
        let container = NSView()

        let scrollView = NSScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        let docView = FlippedClipDocumentView()
        docView.translatesAutoresizingMaskIntoConstraints = false

        let stackView = FullWidthStackView()
        stackView.spacing = 14
        stackView.translatesAutoresizingMaskIntoConstraints = false

        docView.addSubview(stackView)
        scrollView.documentView = docView
        container.addSubview(scrollView)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: container.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: container.bottomAnchor),

            docView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            docView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            docView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),

            stackView.topAnchor.constraint(equalTo: docView.topAnchor, constant: 16),
            stackView.bottomAnchor.constraint(equalTo: docView.bottomAnchor, constant: -20),
            stackView.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: 20),
            stackView.trailingAnchor.constraint(equalTo: docView.trailingAnchor, constant: -20)
        ])

        populate(stackView)

        let item = NSTabViewItem(identifier: tab.identifier)
        item.label = tab.title
        item.view = container
        tabView.addTabViewItem(item)
        tabScrollViews.append(scrollView)
    }

    // MARK: - Tab 1: 语音识别

    private func buildASRTab(into stack: NSStackView) {
        // Card 1: 识别后端与服务状态
        let (backendCard, backendStack) = makeCard(title: "识别后端与连通性")

        backendSegment = NSSegmentedControl(
            labels: ["asr-hub (自建服务)", "OpenAI 兼容接口"],
            trackingMode: .selectOne,
            target: self,
            action: #selector(backendSelectionChanged)
        )
        backendSegment.segmentStyle = .rounded
        backendStack.addArrangedSubview(makeFormRow(label: "识别后端:", control: backendSegment, expandControl: false))

        testHealthButton = NSButton(title: "检测连通性", target: self, action: #selector(testASRHubHealthClicked))
        testHealthButton.bezelStyle = .rounded
        testHealthButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        testHealthButton.setContentHuggingPriority(.required, for: .horizontal)

        healthStatusLabel = makeTruncatingStatusLabel(fontSize: 12)

        let healthContent = NSStackView(views: [testHealthButton, healthStatusLabel])
        healthContent.orientation = .horizontal
        healthContent.distribution = .fill
        healthContent.spacing = 10
        healthContent.alignment = .centerY
        healthStatusRow = makeFormRow(label: "实时服务状态:", control: healthContent)
        backendStack.addArrangedSubview(healthStatusRow)

        let openAIHint = makeWrappingLabel(
            text: "当前已选择 OpenAI 兼容接口直连模式（不依赖 asr-hub 服务）；保存后即可直接听写。",
            fontSize: 11.5,
            color: .secondaryLabelColor
        )
        openAIHealthHintRow = makeIndentedRow(control: openAIHint)
        openAIHealthHintRow.isHidden = true
        backendStack.addArrangedSubview(openAIHealthHintRow)

        stack.addArrangedSubview(backendCard)

        // Card 2a: asr-hub 配置
        let (hubBox, hubStack) = makeCard(
            title: "asr-hub 自建服务配置",
            subtitle: "支持 WS 实时流式字幕（auto / doubao / wetype / qwen）以及服务端集中管理 LLM 润色。"
        )
        asrHubCard = hubBox

        asrHubURLField = NSTextField()
        asrHubURLField.placeholderString = ASRConfig.defaultASRHubBaseURL
        asrHubURLField.delegate = self
        hubStack.addArrangedSubview(makeFormRow(label: "Base URL:", control: asrHubURLField))

        providerPopup = NSPopUpButton()
        for provider in ASRHubProvider.allCases {
            providerPopup.addItem(withTitle: provider.displayName)
            providerPopup.lastItem?.representedObject = provider.rawValue
        }
        hubStack.addArrangedSubview(makeFormRow(label: "识别引擎:", control: providerPopup))

        stack.addArrangedSubview(asrHubCard)

        // Card 2b: OpenAI 兼容端点配置
        let (openAIBox, openAIStack) = makeCard(
            title: "OpenAI 兼容语音识别端点",
            subtitle: "兼容 Whisper / Groq 等标准 Audio Transcriptions 接口；润色时将自动走客户端直连 LLM。"
        )
        openAICard = openAIBox

        openAIURLField = NSTextField()
        openAIURLField.placeholderString = ASRConfig.defaultOpenAIEndpointURL
        openAIStack.addArrangedSubview(makeFormRow(label: "Endpoint URL:", control: openAIURLField))

        openAIModelField = NSTextField()
        openAIModelField.placeholderString = ASRConfig.defaultOpenAIModel
        openAIStack.addArrangedSubview(makeFormRow(label: "Model:", control: openAIModelField))

        openAIAPIKeyField = NSSecureTextField()
        openAIAPIKeyField.placeholderString = "可选，留空则不发送 Authorization 头"
        openAIStack.addArrangedSubview(makeFormRow(label: "API Key:", control: openAIAPIKeyField))

        stack.addArrangedSubview(openAICard)
    }

    // MARK: - Tab 2: LLM 润色

    private func buildLLMTab(into stack: NSStackView) {
        // Card 1: 开关与路径
        let (routeCard, routeStack) = makeCard(title: "润色策略")

        polishCheckbox = NSButton(
            checkboxWithTitle: "启用 LLM 文本润色",
            target: self,
            action: #selector(polishCheckboxChanged)
        )
        polishCheckbox.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        routeStack.addArrangedSubview(
            makeCheckboxBlock(
                checkbox: polishCheckbox,
                subtitle: "识别结束后自动去除口语填充词、修正同音错别字并补全标点。"
            )
        )

        routeStack.addArrangedSubview(makeDivider())

        llmSourceSegment = NSSegmentedControl(
            labels: ["asr-hub 服务端润色", "客户端直连 LLM"],
            trackingMode: .selectOne,
            target: self,
            action: #selector(llmSourceChanged)
        )
        llmSourceSegment.segmentStyle = .rounded
        routeStack.addArrangedSubview(makeFormRow(label: "润色路径:", control: llmSourceSegment, expandControl: false))

        llmBackendHintLabel = makeWrappingLabel(
            text: "提示：OpenAI 兼容语音识别不经过 asr-hub，将自动使用客户端直连 LLM 润色。",
            fontSize: 11.5,
            color: .secondaryLabelColor
        )
        llmBackendHintRow = makeIndentedRow(control: llmBackendHintLabel)
        llmBackendHintRow.isHidden = true
        routeStack.addArrangedSubview(llmBackendHintRow)

        stack.addArrangedSubview(routeCard)

        // Card 2a: asr-hub 服务端润色状态（只读）
        let (serverBox, serverStack) = makeCard(
            title: "asr-hub 服务端润色状态",
            subtitle: "服务端 LLM 属于 asr-hub 实例自身配置，请通过 asr-hub Web 管理页维护，F5Relay 仅读取其就绪状态。"
        )
        serverLLMCard = serverBox

        llmLiveStatusLabel = makeWrappingLabel(
            text: "正在检测 asr-hub 服务端 LLM 状态...",
            fontSize: 12,
            color: .secondaryLabelColor
        )
        serverStack.addArrangedSubview(llmLiveStatusLabel)

        refreshServerLLMButton = NSButton(title: "刷新状态", target: self, action: #selector(refreshServerLLMClicked))
        refreshServerLLMButton.bezelStyle = .rounded
        refreshServerLLMButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        refreshServerLLMButton.setContentHuggingPriority(.required, for: .horizontal)

        openASRHubWebUIButton = NSButton(title: "打开 asr-hub 管理页", target: self, action: #selector(openASRHubWebUIClicked))
        openASRHubWebUIButton.bezelStyle = .rounded
        openASRHubWebUIButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        openASRHubWebUIButton.setContentHuggingPriority(.required, for: .horizontal)

        let serverActionSpacer = NSView()
        serverActionSpacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)

        let serverActionRow = NSStackView(views: [refreshServerLLMButton, openASRHubWebUIButton, serverActionSpacer])
        serverActionRow.orientation = .horizontal
        serverActionRow.distribution = .fill
        serverActionRow.spacing = 8
        serverActionRow.alignment = .centerY
        serverStack.addArrangedSubview(serverActionRow)

        stack.addArrangedSubview(serverLLMCard)

        // Card 2b: 客户端直连 LLM
        let (clientBox, clientStack) = makeCard(
            title: "客户端直连 LLM 配置",
            subtitle: "由本机 Mac 直接请求 OpenAI 兼容 Chat Completions 接口执行文本润色（需填写本机可达地址）。"
        )
        clientLLMCard = clientBox

        clientLLMBaseURLField = NSTextField()
        clientLLMBaseURLField.placeholderString = ASRConfig.defaultClientLLMBaseURL
        clientStack.addArrangedSubview(makeFormRow(label: "Base URL:", control: clientLLMBaseURLField))

        clientLLMModelField = NSTextField()
        clientLLMModelField.placeholderString = ASRConfig.defaultClientLLMModel
        clientStack.addArrangedSubview(makeFormRow(label: "Model:", control: clientLLMModelField))

        clientLLMAPIKeyField = NSSecureTextField()
        clientLLMAPIKeyField.placeholderString = "可选，留空则不发送 Authorization 头"
        clientStack.addArrangedSubview(makeFormRow(label: "API Key:", control: clientLLMAPIKeyField))

        let promptScrollView = makePromptTextView(height: 84)
        clientStack.addArrangedSubview(
            makeFormRow(label: "润色提示词:", control: promptScrollView, rowAlignment: .top)
        )

        let promptHint = makeWrappingLabel(
            text: "System Prompt 留空保存时将自动恢复内置默认润色提示词。",
            fontSize: 11,
            color: .secondaryLabelColor
        )
        clientStack.addArrangedSubview(makeIndentedRow(control: promptHint))

        testClientLLMButton = NSButton(title: "测试直连 LLM", target: self, action: #selector(testClientLLMClicked))
        testClientLLMButton.bezelStyle = .rounded
        testClientLLMButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        testClientLLMButton.setContentHuggingPriority(.required, for: .horizontal)

        clientLLMTestStatusLabel = makeTruncatingStatusLabel(fontSize: 11.5)

        let clientTestRow = NSStackView(views: [testClientLLMButton, clientLLMTestStatusLabel])
        clientTestRow.orientation = .horizontal
        clientTestRow.distribution = .fill
        clientTestRow.spacing = 10
        clientTestRow.alignment = .centerY
        clientStack.addArrangedSubview(makeIndentedRow(control: clientTestRow))

        stack.addArrangedSubview(clientLLMCard)
    }

    // MARK: - Tab 3: 听写常规

    private func buildGeneralTab(into stack: NSStackView) {
        // Card 1: 运行模式与启动
        let (modeCard, modeStack) = makeCard(title: "运行模式与启动")

        operatingModeSegment = NSSegmentedControl(
            labels: ["闪电说听写", "微信中继"],
            trackingMode: .selectOne,
            target: self,
            action: #selector(operatingModeChanged)
        )
        operatingModeSegment.segmentStyle = .rounded
        modeStack.addArrangedSubview(makeFormRow(label: "运行模式:", control: operatingModeSegment, expandControl: false))

        operatingModeHintLabel = makeWrappingLabel(
            text: "",
            fontSize: 11.5,
            color: .secondaryLabelColor
        )
        modeStack.addArrangedSubview(makeIndentedRow(control: operatingModeHintLabel))

        modeStack.addArrangedSubview(makeDivider())

        launchAtLoginCheckbox = NSButton(
            checkboxWithTitle: "登录 macOS 时自动启动 F5Relay",
            target: self,
            action: #selector(launchAtLoginChanged)
        )
        launchAtLoginCheckbox.setContentHuggingPriority(.required, for: .horizontal)
        launchAtLoginCheckbox.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        launchAtLoginStatusLabel = makeTruncatingStatusLabel(fontSize: 11.5)

        let loginRow = NSStackView(views: [launchAtLoginCheckbox, launchAtLoginStatusLabel])
        loginRow.orientation = .horizontal
        loginRow.distribution = .fill
        loginRow.spacing = 10
        loginRow.alignment = .centerY
        modeStack.addArrangedSubview(loginRow)

        stack.addArrangedSubview(modeCard)

        // Card 2: 系统权限
        let (permCard, permStack) = makeCard(
            title: "系统权限",
            subtitle: "辅助功能用于全局按键拦截与文本上屏，麦克风用于本机听写录音；已授权项自动隐藏操作按钮。"
        )

        accessibilityStatusLabel = makeTruncatingStatusLabel(fontSize: 12)
        accessibilityActionButton = NSButton(title: "前往授权", target: self, action: #selector(accessibilityPermissionClicked))
        accessibilityActionButton.bezelStyle = .rounded
        accessibilityActionButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        accessibilityActionButton.setContentHuggingPriority(.required, for: .horizontal)

        let accessibilityContent = NSStackView(views: [accessibilityStatusLabel, accessibilityActionButton])
        accessibilityContent.orientation = .horizontal
        accessibilityContent.distribution = .fill
        accessibilityContent.spacing = 8
        accessibilityContent.alignment = .centerY
        accessibilityContent.detachesHiddenViews = true
        permStack.addArrangedSubview(makeFormRow(label: "辅助功能权限:", control: accessibilityContent))

        microphoneStatusLabel = makeTruncatingStatusLabel(fontSize: 12)
        microphoneActionButton = NSButton(title: "请求授权", target: self, action: #selector(microphonePermissionClicked))
        microphoneActionButton.bezelStyle = .rounded
        microphoneActionButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        microphoneActionButton.setContentHuggingPriority(.required, for: .horizontal)

        let microphoneContent = NSStackView(views: [microphoneStatusLabel, microphoneActionButton])
        microphoneContent.orientation = .horizontal
        microphoneContent.distribution = .fill
        microphoneContent.spacing = 8
        microphoneContent.alignment = .centerY
        microphoneContent.detachesHiddenViews = true
        permStack.addArrangedSubview(makeFormRow(label: "麦克风权限:", control: microphoneContent))

        stack.addArrangedSubview(permCard)

        // Card 3: 听写体验
        let (experienceCard, experienceStack) = makeCard(title: "听写体验")

        livePreviewCheckbox = NSButton(
            checkboxWithTitle: "启用边录边显实时字幕 (WS 流式)",
            target: nil,
            action: nil
        )
        experienceStack.addArrangedSubview(
            makeCheckboxBlock(
                checkbox: livePreviewCheckbox,
                subtitle: "使用 asr-hub 时在悬浮窗实时预览识别文字（支持 auto / doubao / wetype / qwen）。"
            )
        )

        experienceStack.addArrangedSubview(makeDivider())

        soundFeedbackCheckbox = NSButton(
            checkboxWithTitle: "启用提示音反馈",
            target: nil,
            action: nil
        )
        experienceStack.addArrangedSubview(
            makeCheckboxBlock(
                checkbox: soundFeedbackCheckbox,
                subtitle: "在开始录音、停止识别或出错时播放轻提示音。"
            )
        )

        experienceStack.addArrangedSubview(makeDivider())

        rawF5PassThroughCheckbox = NSButton(
            checkboxWithTitle: "原始 F5 键穿透放行",
            target: nil,
            action: nil
        )
        experienceStack.addArrangedSubview(
            makeCheckboxBlock(
                checkbox: rawF5PassThroughCheckbox,
                subtitle: "保留物理键盘原生 F5 行为，仅拦截经 HID 映射的听写触发键。"
            )
        )

        stack.addArrangedSubview(experienceCard)

        // Card 2: 手势与超时
        let (timingCard, timingStack) = makeCard(title: "手势与超时")

        holdThresholdField = NSTextField()
        holdThresholdField.placeholderString = "\(ASRConfig.defaultHoldThresholdMs)"
        holdThresholdField.translatesAutoresizingMaskIntoConstraints = false
        holdThresholdField.widthAnchor.constraint(equalToConstant: 78).isActive = true
        let holdUnitLabel = NSTextField(labelWithString: "ms")
        holdUnitLabel.font = NSFont.systemFont(ofSize: 12.5)
        holdUnitLabel.textColor = .labelColor
        holdUnitLabel.setContentHuggingPriority(.required, for: .horizontal)
        let holdHintLabel = makeWrappingLabel(
            text: "短按切换免提 / 长按松开即停（150–2000，默认 350）",
            fontSize: 11.5,
            color: .secondaryLabelColor
        )
        let holdRowContent = NSStackView(views: [holdThresholdField, holdUnitLabel, holdHintLabel])
        holdRowContent.orientation = .horizontal
        holdRowContent.distribution = .fill
        holdRowContent.spacing = 8
        holdRowContent.alignment = .centerY
        timingStack.addArrangedSubview(makeFormRow(label: "长按/短按分界:", control: holdRowContent))

        baseTimeoutField = NSTextField()
        baseTimeoutField.placeholderString = String(format: "%.0f", ASRConfig.defaultRequestTimeoutSeconds)
        baseTimeoutField.translatesAutoresizingMaskIntoConstraints = false
        baseTimeoutField.widthAnchor.constraint(equalToConstant: 78).isActive = true
        let timeoutUnitLabel = NSTextField(labelWithString: "秒")
        timeoutUnitLabel.font = NSFont.systemFont(ofSize: 12.5)
        timeoutUnitLabel.textColor = .labelColor
        timeoutUnitLabel.setContentHuggingPriority(.required, for: .horizontal)
        let timeoutHintLabel = makeWrappingLabel(
            text: "基础下限，长录音按音频时长自动放大（15–360，默认 35）",
            fontSize: 11.5,
            color: .secondaryLabelColor
        )
        let timeoutRowContent = NSStackView(views: [baseTimeoutField, timeoutUnitLabel, timeoutHintLabel])
        timeoutRowContent.orientation = .horizontal
        timeoutRowContent.distribution = .fill
        timeoutRowContent.spacing = 8
        timeoutRowContent.alignment = .centerY
        timingStack.addArrangedSubview(makeFormRow(label: "基础识别超时:", control: timeoutRowContent))

        stack.addArrangedSubview(timingCard)

        // Card 3: 本机麦克风保护
        let (micCard, micStack) = makeCard(title: "本机麦克风保护")

        keyboardAvoidRemoteMicCheckbox = NSButton(
            checkboxWithTitle: "本机键盘听写自动避开远程虚拟麦",
            target: self,
            action: #selector(remoteTriggerSettingsChanged)
        )
        micStack.addArrangedSubview(
            makeCheckboxBlock(
                checkbox: keyboardAvoidRemoteMicCheckbox,
                subtitle: "使用本机键盘听写时自动避开远程虚拟麦克风设备，防止系统默认输入切到无声虚拟通道。"
            )
        )

        stack.addArrangedSubview(micCard)
    }

    // MARK: - Tab 4: 扩展插件

    private func buildPluginsTab(into stack: NSStackView) {
        let introLabel = makeWrappingLabel(
            text: "按需启用扩展功能；未启用的插件不加载后台服务、不申请多余权限，停用后配置仍自动保留。",
            fontSize: 12,
            color: .secondaryLabelColor
        )
        stack.addArrangedSubview(introLabel)

        #if !F5RELAY_WITHOUT_XIAOMI_PLUGIN
        // Plugin Card 1: 小米遥控器原生直连（ATVV 蓝牙）
        xiaomiDirectBLEEnabledCheckbox = NSButton(
            checkboxWithTitle: "小米遥控器原生直连（ATVV 蓝牙）",
            target: self,
            action: #selector(xiaomiSettingsChanged)
        )
        xiaomiCardStatusLabel = makeTruncatingStatusLabel(fontSize: 11.5)
        let xiaomiHeader = makePluginCardHeader(
            checkbox: xiaomiDirectBLEEnabledCheckbox,
            permissionBadges: ["蓝牙", "输入监控"],
            statusLabel: xiaomiCardStatusLabel
        )

        xiaomiDetailContainer = FullWidthStackView()
        xiaomiDetailContainer.spacing = 10

        xiaomiDetailContainer.addArrangedSubview(makeDivider())

        xiaomiBLEStatusLabel = makeTruncatingStatusLabel(fontSize: 12)

        let (batteryBox, batteryLabel) = makeBatteryPill()
        xiaomiBatteryPillBox = batteryBox
        xiaomiBatteryPillLabel = batteryLabel
        xiaomiBatteryPillBox.isHidden = true

        xiaomiBLEReconnectButton = NSButton(title: "重新扫描连接", target: self, action: #selector(reconnectXiaomiBLEClicked))
        xiaomiBLEReconnectButton.bezelStyle = .rounded
        xiaomiBLEReconnectButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        xiaomiBLEReconnectButton.setContentHuggingPriority(.required, for: .horizontal)

        let xiaomiStatusContent = NSStackView(views: [xiaomiBLEStatusLabel, xiaomiBatteryPillBox, xiaomiBLEReconnectButton])
        xiaomiStatusContent.orientation = .horizontal
        xiaomiStatusContent.distribution = .fill
        xiaomiStatusContent.spacing = 8
        xiaomiStatusContent.alignment = .centerY
        xiaomiStatusContent.detachesHiddenViews = true
        xiaomiDetailContainer.addArrangedSubview(makeFormRow(label: "蓝牙连接状态:", control: xiaomiStatusContent))

        let xiaomiSayAllHint = makeWrappingLabel(
            text: "蓝牙 ATVV 为单宿主连接，开启直连模式时请先退出 SayAll。",
            fontSize: 11.5,
            color: .secondaryLabelColor
        )
        xiaomiDetailContainer.addArrangedSubview(makeIndentedRow(control: xiaomiSayAllHint))

        xiaomiDetailContainer.addArrangedSubview(makeDivider())

        xiaomiInputMonitoringStatusLabel = makeTruncatingStatusLabel(fontSize: 12)
        xiaomiInputMonitoringButton = NSButton(
            title: "请求授权",
            target: self,
            action: #selector(xiaomiInputMonitoringActionClicked)
        )
        xiaomiInputMonitoringButton.bezelStyle = .rounded
        xiaomiInputMonitoringButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        xiaomiInputMonitoringButton.setContentHuggingPriority(.required, for: .horizontal)

        let xiaomiInputMonitoringContent = NSStackView(views: [xiaomiInputMonitoringStatusLabel, xiaomiInputMonitoringButton])
        xiaomiInputMonitoringContent.orientation = .horizontal
        xiaomiInputMonitoringContent.distribution = .fill
        xiaomiInputMonitoringContent.spacing = 8
        xiaomiInputMonitoringContent.alignment = .centerY
        xiaomiInputMonitoringContent.detachesHiddenViews = true
        xiaomiDetailContainer.addArrangedSubview(makeFormRow(label: "输入监控权限:", control: xiaomiInputMonitoringContent))

        xiaomiInputMonitoringHintLabel = makeWrappingLabel(
            text: "",
            fontSize: 11.5,
            color: .secondaryLabelColor
        )
        xiaomiInputMonitoringHintRow = makeIndentedRow(control: xiaomiInputMonitoringHintLabel)
        xiaomiDetailContainer.addArrangedSubview(xiaomiInputMonitoringHintRow)

        xiaomiKeyMappingEnabledCheckbox = NSButton(
            checkboxWithTitle: "启用遥控器常用按键映射（屏蔽物理 F5 与电源休眠）",
            target: self,
            action: #selector(xiaomiSettingsChanged)
        )
        xiaomiDetailContainer.addArrangedSubview(xiaomiKeyMappingEnabledCheckbox)

        xiaomiPowerActionPopup = makeXiaomiActionPopup(diagramKey: .power)
        xiaomiBackActionPopup = makeXiaomiActionPopup(diagramKey: .back)
        xiaomiHomeActionPopup = makeXiaomiActionPopup(diagramKey: .home)
        xiaomiMenuActionPopup = makeXiaomiActionPopup(diagramKey: .menu)
        xiaomiTVActionPopup = makeXiaomiActionPopup(diagramKey: .tv)

        xiaomiDiagramView = XiaomiRemoteDiagramView(
            powerPopup: xiaomiPowerActionPopup,
            backPopup: xiaomiBackActionPopup,
            homePopup: xiaomiHomeActionPopup,
            menuPopup: xiaomiMenuActionPopup,
            tvPopup: xiaomiTVActionPopup
        )
        xiaomiDetailContainer.addArrangedSubview(xiaomiDiagramView)

        stack.addArrangedSubview(
            makePluginCard(
                header: xiaomiHeader,
                subtitle: "无需 SayAll / 虚拟声卡，直接接收蓝牙语音并支持常用 5 键映射。",
                detailContainer: xiaomiDetailContainer
            )
        )
        #endif

        // Plugin Card 2: 外部虚拟麦触发（SayAll / 虚拟麦）
        remoteTriggerEnabledCheckbox = NSButton(
            checkboxWithTitle: "外部虚拟麦触发（SayAll / 虚拟麦）",
            target: self,
            action: #selector(remoteTriggerSettingsChanged)
        )
        remoteCardStatusLabel = makeTruncatingStatusLabel(fontSize: 11.5)
        let remoteHeader = makePluginCardHeader(
            checkbox: remoteTriggerEnabledCheckbox,
            permissionBadges: ["辅助功能"],
            statusLabel: remoteCardStatusLabel
        )

        remoteMicDetailContainer = FullWidthStackView()
        remoteMicDetailContainer.spacing = 10

        remoteMicDetailContainer.addArrangedSubview(makeDivider())

        remoteTriggerKeyPopup = NSPopUpButton()
        remoteTriggerKeyPopup.target = self
        remoteTriggerKeyPopup.action = #selector(remoteTriggerSettingsChanged)
        for key in RemoteTriggerKey.allCases {
            remoteTriggerKeyPopup.addItem(withTitle: key.displayName)
            remoteTriggerKeyPopup.lastItem?.representedObject = key.rawValue
        }
        remoteMicDetailContainer.addArrangedSubview(makeFormRow(label: "触发按键:", control: remoteTriggerKeyPopup))

        remoteRequireMarkerCheckbox = NSButton(
            checkboxWithTitle: "仅拦截 SayAll 合成标记 (0x5849414F)",
            target: nil,
            action: nil
        )
        remoteRequireMarkerHintLabel = makeWrappingLabel(
            text: "勾选后本机物理键盘同键位将原样放行。",
            fontSize: 11.5,
            color: .secondaryLabelColor
        )
        let markerIndentSpacer = NSView()
        markerIndentSpacer.translatesAutoresizingMaskIntoConstraints = false
        markerIndentSpacer.widthAnchor.constraint(equalToConstant: 18).isActive = true
        let markerSubRow = NSStackView(views: [markerIndentSpacer, remoteRequireMarkerHintLabel])
        markerSubRow.orientation = .horizontal
        markerSubRow.distribution = .fill
        markerSubRow.alignment = .top
        markerSubRow.spacing = 0
        let markerBlock = FullWidthStackView(arrangedViews: [remoteRequireMarkerCheckbox, markerSubRow])
        markerBlock.spacing = 3
        remoteMicDetailContainer.addArrangedSubview(makeIndentedRow(control: markerBlock))

        remoteInputDevicePopup = NSPopUpButton()
        remoteInputDevicePopup.target = self
        remoteInputDevicePopup.action = #selector(remoteInputDevicePopupChanged)
        remoteInputDevicePopup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        remoteInputDevicePopup.setContentHuggingPriority(.defaultLow, for: .horizontal)

        refreshAudioDevicesButton = NSButton(title: "刷新", target: self, action: #selector(refreshAudioDevicesClicked))
        refreshAudioDevicesButton.bezelStyle = .rounded
        refreshAudioDevicesButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        refreshAudioDevicesButton.setContentHuggingPriority(.required, for: .horizontal)

        let devicePickerRow = NSStackView(views: [remoteInputDevicePopup, refreshAudioDevicesButton])
        devicePickerRow.orientation = .horizontal
        devicePickerRow.distribution = .fill
        devicePickerRow.spacing = 8
        devicePickerRow.alignment = .centerY
        remoteMicDetailContainer.addArrangedSubview(makeFormRow(label: "目标输入设备:", control: devicePickerRow))

        remoteInputDeviceField = NSTextField()
        remoteInputDeviceField.placeholderString = ASRConfig.defaultRemoteInputDeviceUID
        remoteInputDeviceField.delegate = self
        remoteMicDetailContainer.addArrangedSubview(makeFormRow(label: "手动 UID/名称:", control: remoteInputDeviceField))

        remoteTailDrainField = NSTextField()
        remoteTailDrainField.placeholderString = "\(ASRConfig.defaultRemoteTailDrainMs)"
        remoteTailDrainField.translatesAutoresizingMaskIntoConstraints = false
        remoteTailDrainField.widthAnchor.constraint(equalToConstant: 78).isActive = true
        let tailUnitLabel = NSTextField(labelWithString: "ms")
        tailUnitLabel.font = NSFont.systemFont(ofSize: 12.5)
        tailUnitLabel.textColor = .labelColor
        tailUnitLabel.setContentHuggingPriority(.required, for: .horizontal)
        let tailHintLabel = makeWrappingLabel(
            text: "松开按键后的尾音排空时长（0–600）",
            fontSize: 11.5,
            color: .secondaryLabelColor
        )
        let tailRowContent = NSStackView(views: [remoteTailDrainField, tailUnitLabel, tailHintLabel])
        tailRowContent.orientation = .horizontal
        tailRowContent.distribution = .fill
        tailRowContent.spacing = 8
        tailRowContent.alignment = .centerY
        remoteMicDetailContainer.addArrangedSubview(makeFormRow(label: "尾音排空时长:", control: tailRowContent))

        let remoteTipLabel = makeWrappingLabel(
            text: "提示：推荐在 SayAll 中将语音键设为右 Option 并勾选合成标记；目标虚拟麦不可用时将报错而绝不回退本机麦。",
            fontSize: 11.5,
            color: .secondaryLabelColor
        )
        remoteMicDetailContainer.addArrangedSubview(makeIndentedRow(control: remoteTipLabel))

        stack.addArrangedSubview(
            makePluginCard(
                header: remoteHeader,
                subtitle: "通过外部工具的虚拟麦克风与合成快捷键触发纯按住说话。",
                detailContainer: remoteMicDetailContainer
            )
        )
    }

    // MARK: - Reusable Native Card & Form Builders

    private func makeCard(title: String? = nil, subtitle: String? = nil) -> (box: NSBox, contentStack: NSStackView) {
        let box = NSBox()
        box.boxType = .custom
        box.cornerRadius = 10
        box.borderWidth = 1
        box.borderColor = NSColor.separatorColor.withAlphaComponent(0.6)
        box.fillColor = NSColor.controlBackgroundColor
        box.contentViewMargins = .zero
        box.translatesAutoresizingMaskIntoConstraints = false

        let cardStack = FullWidthStackView()
        cardStack.spacing = 10
        cardStack.translatesAutoresizingMaskIntoConstraints = false

        if let title {
            let titleLabel = NSTextField(labelWithString: title)
            titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
            titleLabel.textColor = .labelColor
            if let subtitle {
                let subLabel = makeWrappingLabel(text: subtitle, fontSize: 11.5, color: .secondaryLabelColor)
                let titleGroup = FullWidthStackView(arrangedViews: [titleLabel, subLabel])
                titleGroup.spacing = 3
                cardStack.addArrangedSubview(titleGroup)
            } else {
                cardStack.addArrangedSubview(titleLabel)
            }
        }

        if let contentView = box.contentView {
            contentView.addSubview(cardStack)
            NSLayoutConstraint.activate([
                cardStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
                cardStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -12),
                cardStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
                cardStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14)
            ])
        }

        return (box, cardStack)
    }

    private func makePluginCardHeader(
        checkbox: NSButton,
        permissionBadges: [String],
        statusLabel: NSTextField
    ) -> NSStackView {
        checkbox.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        checkbox.setContentHuggingPriority(.required, for: .horizontal)
        checkbox.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        var views: [NSView] = [checkbox]
        for badge in permissionBadges {
            views.append(makePermissionPill(badge))
        }

        let spacer = NSView()
        spacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        views.append(spacer)

        statusLabel.alignment = .right
        statusLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        views.append(statusLabel)

        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.distribution = .fill
        row.alignment = .centerY
        row.spacing = 6
        return row
    }

    private func makePermissionPill(_ title: String) -> NSBox {
        let pillBox = NSBox()
        pillBox.boxType = .custom
        pillBox.cornerRadius = 5
        pillBox.borderWidth = 0
        pillBox.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.12)
        pillBox.contentViewMargins = .zero
        pillBox.translatesAutoresizingMaskIntoConstraints = false
        pillBox.setContentHuggingPriority(.required, for: .horizontal)
        pillBox.setContentCompressionResistancePriority(.required, for: .horizontal)

        let label = NSTextField(labelWithString: title)
        label.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)

        if let contentView = pillBox.contentView {
            contentView.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 6),
                label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -6),
                label.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 2),
                label.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -2)
            ])
        }
        return pillBox
    }

    private func makePluginCard(
        header: NSView,
        subtitle: String,
        detailContainer: NSStackView
    ) -> NSBox {
        let (box, cardStack) = makeCard()
        let subLabel = makeWrappingLabel(text: subtitle, fontSize: 11.5, color: .secondaryLabelColor)

        let headerBlock = FullWidthStackView(arrangedViews: [header, subLabel])
        headerBlock.spacing = 4

        cardStack.addArrangedSubview(headerBlock)
        cardStack.addArrangedSubview(detailContainer)
        return box
    }

    private func makeCheckboxBlock(checkbox: NSButton, subtitle: String) -> NSStackView {
        let subLabel = makeWrappingLabel(text: subtitle, fontSize: 11.5, color: .secondaryLabelColor)
        let indentSpacer = NSView()
        indentSpacer.translatesAutoresizingMaskIntoConstraints = false
        indentSpacer.widthAnchor.constraint(equalToConstant: 18).isActive = true

        let subRow = NSStackView(views: [indentSpacer, subLabel])
        subRow.orientation = .horizontal
        subRow.distribution = .fill
        subRow.alignment = .top
        subRow.spacing = 0

        let block = FullWidthStackView(arrangedViews: [checkbox, subRow])
        block.spacing = 3
        return block
    }

    private func makePromptTextView(height: CGFloat) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.borderType = .bezelBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.heightAnchor.constraint(equalToConstant: height).isActive = true

        guard let textView = scrollView.documentView as? NSTextView else {
            let fallback = NSTextView(frame: NSRect(x: 0, y: 0, width: 320, height: height))
            scrollView.documentView = fallback
            clientLLMSystemPromptTextView = fallback
            return scrollView
        }
        textView.minSize = NSSize(width: 0, height: height)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.font = NSFont.systemFont(ofSize: 12)
        textView.textColor = .labelColor
        textView.backgroundColor = .textBackgroundColor
        textView.drawsBackground = true
        textView.textContainerInset = NSSize(width: 4, height: 6)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false

        clientLLMSystemPromptTextView = textView
        return scrollView
    }

    private func makeDivider() -> NSBox {
        let sep = NSBox()
        sep.boxType = .separator
        sep.translatesAutoresizingMaskIntoConstraints = false
        return sep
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
        text: String,
        fontSize: CGFloat,
        weight: NSFont.Weight = .regular,
        color: NSColor
    ) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = NSFont.systemFont(ofSize: fontSize, weight: weight)
        label.textColor = color
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    private func makeFormRow(
        label: String,
        control: NSView,
        expandControl: Bool = true,
        rowAlignment: NSLayoutConstraint.Attribute = .centerY
    ) -> NSStackView {
        let titleField = NSTextField(labelWithString: label)
        titleField.alignment = .right
        titleField.font = NSFont.systemFont(ofSize: 12.5)
        titleField.textColor = .labelColor
        titleField.translatesAutoresizingMaskIntoConstraints = false
        titleField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        titleField.setContentCompressionResistancePriority(.required, for: .horizontal)
        titleField.widthAnchor.constraint(equalToConstant: labelColumnWidth).isActive = true

        if expandControl {
            control.setContentHuggingPriority(.defaultLow, for: .horizontal)
            if control is NSPopUpButton || control is NSTextField {
                control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            }
            let row = NSStackView(views: [titleField, control])
            row.orientation = .horizontal
            row.distribution = .fill
            row.alignment = rowAlignment
            row.spacing = 10
            return row
        } else {
            let trailingSpacer = NSView()
            trailingSpacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
            let row = NSStackView(views: [titleField, control, trailingSpacer])
            row.orientation = .horizontal
            row.distribution = .fill
            row.alignment = rowAlignment
            row.spacing = 10
            return row
        }
    }

    private func makeIndentedRow(control: NSView) -> NSStackView {
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.widthAnchor.constraint(equalToConstant: labelColumnWidth).isActive = true

        let row = NSStackView(views: [spacer, control])
        row.orientation = .horizontal
        row.distribution = .fill
        row.alignment = .centerY
        row.spacing = 10
        return row
    }

    private func setErrorMessage(_ message: String?) {
        let text = (message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        errorLabel.stringValue = text
        errorLabel.isHidden = text.isEmpty
    }

    #if !F5RELAY_WITHOUT_XIAOMI_PLUGIN
    private func makeBatteryPill() -> (box: NSBox, label: NSTextField) {
        let box = NSBox()
        box.boxType = .custom
        box.cornerRadius = 5
        box.borderWidth = 1
        box.borderColor = NSColor.systemGreen.withAlphaComponent(0.35)
        box.fillColor = NSColor.systemGreen.withAlphaComponent(0.12)
        box.contentViewMargins = .zero
        box.translatesAutoresizingMaskIntoConstraints = false
        box.setContentHuggingPriority(.required, for: .horizontal)
        box.setContentCompressionResistancePriority(.required, for: .horizontal)

        let label = NSTextField(labelWithString: "")
        label.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .systemGreen
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)

        if let contentView = box.contentView {
            contentView.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 6),
                label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -6),
                label.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 2),
                label.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -2)
            ])
        }
        return (box, label)
    }

    private func makeXiaomiActionPopup(diagramKey: XiaomiRemoteDiagramKey) -> NSPopUpButton {
        let popup = NSPopUpButton()
        popup.target = self
        popup.action = #selector(xiaomiActionPopupChanged(_:))
        popup.tag = XiaomiRemoteDiagramKey.allCases.firstIndex(of: diagramKey) ?? 0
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

    // MARK: - Live System Permissions & Launch at Login

    private func refreshSystemPermissions() {
        if accessibilityStatusLabel != nil {
            let trusted = AXIsProcessTrusted()
            if trusted {
                accessibilityStatusLabel.stringValue = "已授权"
                accessibilityStatusLabel.toolTip = "已授权"
                accessibilityStatusLabel.textColor = .systemGreen
                accessibilityActionButton.isHidden = true
            } else {
                let text = "未授权（用于全局快捷键与自动上屏）"
                accessibilityStatusLabel.stringValue = text
                accessibilityStatusLabel.toolTip = text
                accessibilityStatusLabel.textColor = .systemOrange
                accessibilityActionButton.title = "前往授权"
                accessibilityActionButton.isHidden = false
            }
        }

        if microphoneStatusLabel != nil {
            let status = AVCaptureDevice.authorizationStatus(for: .audio)
            switch status {
            case .authorized:
                microphoneStatusLabel.stringValue = "已授权"
                microphoneStatusLabel.toolTip = "已授权"
                microphoneStatusLabel.textColor = .systemGreen
                microphoneActionButton.isHidden = true
            case .notDetermined:
                let text = "未请求（用于本机麦克风录音）"
                microphoneStatusLabel.stringValue = text
                microphoneStatusLabel.toolTip = text
                microphoneStatusLabel.textColor = .systemOrange
                microphoneActionButton.title = "请求授权"
                microphoneActionButton.isHidden = false
            case .denied, .restricted:
                let text = "未授权（用于本机麦克风录音）"
                microphoneStatusLabel.stringValue = text
                microphoneStatusLabel.toolTip = text
                microphoneStatusLabel.textColor = .systemOrange
                microphoneActionButton.title = "打开设置"
                microphoneActionButton.isHidden = false
            @unknown default:
                let text = "未知状态（用于本机麦克风录音）"
                microphoneStatusLabel.stringValue = text
                microphoneStatusLabel.toolTip = text
                microphoneStatusLabel.textColor = .systemOrange
                microphoneActionButton.title = "打开设置"
                microphoneActionButton.isHidden = false
            }
        }
    }

    private func refreshLaunchAtLoginState() {
        guard launchAtLoginCheckbox != nil else { return }
        if #available(macOS 13.0, *) {
            let status = SMAppService.mainApp.status
            launchAtLoginCheckbox.isEnabled = true
            launchAtLoginCheckbox.state = (status == .enabled) ? .on : .off
            if status == .requiresApproval {
                launchAtLoginStatusLabel.textColor = .systemOrange
                launchAtLoginStatusLabel.stringValue = "需在系统设置 → 登录项中允许"
                launchAtLoginStatusLabel.toolTip = launchAtLoginStatusLabel.stringValue
            } else if launchAtLoginStatusLabel.textColor != .systemRed {
                launchAtLoginStatusLabel.stringValue = ""
                launchAtLoginStatusLabel.toolTip = nil
            }
        } else {
            launchAtLoginCheckbox.isEnabled = false
            launchAtLoginCheckbox.state = .off
            launchAtLoginStatusLabel.textColor = .secondaryLabelColor
            launchAtLoginStatusLabel.stringValue = "需 macOS 13+"
        }
    }

    // MARK: - Live Plugin Status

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

            if xiaomiBatteryPillBox != nil {
                if isChecked, let percent = XiaomiRemotePlugin.shared.batteryPercent {
                    let pillColor: NSColor = percent <= 20 ? .systemOrange : .systemGreen
                    xiaomiBatteryPillLabel.stringValue = "🔋 \(percent)%"
                    xiaomiBatteryPillLabel.textColor = pillColor
                    xiaomiBatteryPillBox.fillColor = pillColor.withAlphaComponent(0.12)
                    xiaomiBatteryPillBox.borderColor = pillColor.withAlphaComponent(0.35)
                    xiaomiBatteryPillBox.toolTip = "小米遥控器当前电量 \(percent)%"
                    xiaomiBatteryPillBox.isHidden = false
                } else {
                    xiaomiBatteryPillBox.isHidden = true
                }
            }

            if xiaomiBLEReconnectButton != nil {
                xiaomiBLEReconnectButton.title = XiaomiRemotePlugin.shared.isBluetoothUnauthorized
                    ? "打开蓝牙设置"
                    : "重新扫描连接"
            }
        }

        if xiaomiInputMonitoringStatusLabel != nil {
            let inputStatus = XiaomiRemotePlugin.shared.currentInputMonitoringStatus
            let keyMappingOn = (xiaomiKeyMappingEnabledCheckbox?.state == .on)

            switch inputStatus {
            case .granted:
                xiaomiInputMonitoringStatusLabel.stringValue = "已授权"
                xiaomiInputMonitoringStatusLabel.toolTip = "已授权"
                xiaomiInputMonitoringStatusLabel.textColor = .systemGreen
                xiaomiInputMonitoringButton.isHidden = true
                xiaomiInputMonitoringHintLabel.stringValue = ""
                xiaomiInputMonitoringHintRow.isHidden = true
            case .notDetermined:
                let statusText = "未请求（用于 5 键映射）"
                xiaomiInputMonitoringStatusLabel.stringValue = statusText
                xiaomiInputMonitoringStatusLabel.toolTip = statusText
                xiaomiInputMonitoringStatusLabel.textColor = .systemOrange
                xiaomiInputMonitoringButton.title = "请求授权"
                xiaomiInputMonitoringButton.isHidden = false
                xiaomiInputMonitoringHintLabel.stringValue = "点击「请求授权」触发系统授权弹窗；未授权时自动保留返回/主页/菜单/TV 原生按键。"
                xiaomiInputMonitoringHintRow.isHidden = !keyMappingOn
            case .denied:
                let statusText = "未授权（用于 5 键映射）"
                xiaomiInputMonitoringStatusLabel.stringValue = statusText
                xiaomiInputMonitoringStatusLabel.toolTip = statusText
                xiaomiInputMonitoringStatusLabel.textColor = .systemOrange
                xiaomiInputMonitoringButton.title = "打开系统设置"
                xiaomiInputMonitoringButton.isHidden = false
                xiaomiInputMonitoringHintLabel.stringValue = "请在「系统设置 → 隐私与安全性 → 输入监控」中勾选 F5Relay；若勾选后未立即生效，重启 F5Relay 即可。"
                xiaomiInputMonitoringHintRow.isHidden = !keyMappingOn
            }
        }
        #endif

        if remoteCardStatusLabel != nil {
            let remoteOn = (remoteTriggerEnabledCheckbox?.state == .on)
            remoteCardStatusLabel.stringValue = remoteOn ? "已启用" : "未启用"
            remoteCardStatusLabel.textColor = remoteOn ? .systemGreen : .secondaryLabelColor
        }
    }

    // MARK: - Config Load & Form Snapshot

    private func loadFromConfig() {
        let cfg = ASRConfig.shared.snapshot()
        applyLocalConfigToForm(cfg)
    }

    private func applyLocalConfigToForm(_ cfg: ASRConfigSnapshot) {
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
        clientLLMSystemPromptTextView.string = cfg.normalizedClientLLMSystemPrompt

        operatingModeSegment.selectedSegment = (cfg.operatingMode == .asr) ? 0 : 1
        livePreviewCheckbox.state = cfg.livePreviewEnabled ? .on : .off
        soundFeedbackCheckbox.state = cfg.soundFeedbackEnabled ? .on : .off
        rawF5PassThroughCheckbox.state = cfg.isRawF5PassThrough ? .on : .off
        holdThresholdField.stringValue = "\(cfg.holdThresholdMs)"
        baseTimeoutField.stringValue = String(format: "%.0f", cfg.requestTimeoutSeconds)
        keyboardAvoidRemoteMicCheckbox.state = cfg.keyboardAvoidRemoteInputDevice ? .on : .off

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

        updateCorruptedConfigBanner()
        updateSectionState()
        refreshSystemPermissions()
        refreshLaunchAtLoginState()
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
        corruptedConfigBannerBox.isHidden = !corrupted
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
        let rawPrompt = clientLLMSystemPromptTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let clientPrompt = rawPrompt.isEmpty ? ASRConfig.defaultClientLLMSystemPrompt : rawPrompt

        let operatingMode: OperatingMode = (operatingModeSegment.selectedSegment == 0) ? .asr : .wechatRelay
        let livePreviewEnabled = (livePreviewCheckbox.state == .on)
        let soundFeedbackEnabled = (soundFeedbackCheckbox.state == .on)
        let rawF5PassThrough = (rawF5PassThroughCheckbox.state == .on)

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
            operatingMode: operatingMode,
            backendType: backendType,
            asrHubBaseURL: hubURL.isEmpty ? ASRConfig.defaultASRHubBaseURL : hubURL,
            asrHubProvider: provider,
            llmPolishEnabled: polishEnabled,
            llmPolishSource: llmSource,
            clientLLMBaseURL: clientLLMURL.isEmpty ? ASRConfig.defaultClientLLMBaseURL : clientLLMURL,
            clientLLMModel: clientLLMModel.isEmpty ? ASRConfig.defaultClientLLMModel : clientLLMModel,
            clientLLMAPIKey: clientLLMAPIKey,
            clientLLMSystemPrompt: clientPrompt,
            openAIEndpointURL: openaiURL.isEmpty ? ASRConfig.defaultOpenAIEndpointURL : openaiURL,
            openAIModel: openaiModel.isEmpty ? ASRConfig.defaultOpenAIModel : openaiModel,
            openAIAPIKey: openAIAPIKey,
            soundFeedbackEnabled: soundFeedbackEnabled,
            livePreviewEnabled: livePreviewEnabled,
            holdThresholdMs: holdMs,
            requestTimeoutSeconds: baseTimeout,
            isRawF5PassThrough: rawF5PassThrough,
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

    private func mergeFormEditsIncludingExtendedFields(
        loaded: ASRConfigSnapshot,
        edited: ASRConfigSnapshot,
        latestDisk: ASRConfigSnapshot
    ) -> (merged: ASRConfigSnapshot, conflicts: [String]) {
        let (baseMerged, baseConflicts) = ASRConfig.mergeFormEdits(
            loaded: loaded,
            edited: edited,
            latestDisk: latestDisk
        )
        var conflicts = baseConflicts

        func resolveExtra<T: Equatable>(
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

        let resolvedOperatingMode = resolveExtra(
            label: "运行模式",
            loadedVal: loaded.operatingMode,
            editedVal: edited.operatingMode,
            diskVal: latestDisk.operatingMode
        )
        let resolvedPrompt = resolveExtra(
            label: "客户端直连 LLM 润色提示词",
            loadedVal: loaded.normalizedClientLLMSystemPrompt,
            editedVal: edited.normalizedClientLLMSystemPrompt,
            diskVal: latestDisk.normalizedClientLLMSystemPrompt
        )
        let resolvedSound = resolveExtra(
            label: "启用提示音反馈",
            loadedVal: loaded.soundFeedbackEnabled,
            editedVal: edited.soundFeedbackEnabled,
            diskVal: latestDisk.soundFeedbackEnabled
        )
        let resolvedLivePreview = resolveExtra(
            label: "启用边录边显实时字幕",
            loadedVal: loaded.livePreviewEnabled,
            editedVal: edited.livePreviewEnabled,
            diskVal: latestDisk.livePreviewEnabled
        )
        let resolvedRawF5 = resolveExtra(
            label: "原始 F5 键穿透放行",
            loadedVal: loaded.isRawF5PassThrough,
            editedVal: edited.isRawF5PassThrough,
            diskVal: latestDisk.isRawF5PassThrough
        )

        let merged = ASRConfigSnapshot(
            operatingMode: resolvedOperatingMode,
            backendType: baseMerged.backendType,
            asrHubBaseURL: baseMerged.asrHubBaseURL,
            asrHubProvider: baseMerged.asrHubProvider,
            llmPolishEnabled: baseMerged.llmPolishEnabled,
            llmPolishSource: baseMerged.llmPolishSource,
            clientLLMBaseURL: baseMerged.clientLLMBaseURL,
            clientLLMModel: baseMerged.clientLLMModel,
            clientLLMAPIKey: baseMerged.clientLLMAPIKey,
            clientLLMSystemPrompt: resolvedPrompt,
            openAIEndpointURL: baseMerged.openAIEndpointURL,
            openAIModel: baseMerged.openAIModel,
            openAIAPIKey: baseMerged.openAIAPIKey,
            soundFeedbackEnabled: resolvedSound,
            livePreviewEnabled: resolvedLivePreview,
            holdThresholdMs: baseMerged.holdThresholdMs,
            requestTimeoutSeconds: baseMerged.requestTimeoutSeconds,
            isRawF5PassThrough: resolvedRawF5,
            remoteTriggerEnabled: baseMerged.remoteTriggerEnabled,
            remoteTriggerKey: baseMerged.remoteTriggerKey,
            remoteTriggerRequireSyntheticMarker: baseMerged.remoteTriggerRequireSyntheticMarker,
            remoteTriggerEventUserData: baseMerged.remoteTriggerEventUserData,
            remoteInputDeviceUID: baseMerged.remoteInputDeviceUID,
            remoteTailDrainMs: baseMerged.remoteTailDrainMs,
            keyboardAvoidRemoteInputDevice: baseMerged.keyboardAvoidRemoteInputDevice,
            xiaomiDirectBLEEnabled: baseMerged.xiaomiDirectBLEEnabled,
            xiaomiRemotePeripheralUUID: baseMerged.xiaomiRemotePeripheralUUID,
            xiaomiRemoteKeyMappingEnabled: baseMerged.xiaomiRemoteKeyMappingEnabled,
            xiaomiPowerAction: baseMerged.xiaomiPowerAction,
            xiaomiBackAction: baseMerged.xiaomiBackAction,
            xiaomiHomeAction: baseMerged.xiaomiHomeAction,
            xiaomiTVAction: baseMerged.xiaomiTVAction,
            xiaomiMenuAction: baseMerged.xiaomiMenuAction
        )
        return (merged, conflicts)
    }

    private func hasLocalFormEdits() -> Bool {
        guard let loaded = loadedSnapshot else { return false }
        let edited = buildFormSnapshot(basedOn: loaded)
        return edited != loaded
    }

    private func updateSectionState() {
        let isHub = (backendSegment.selectedSegment == 0)
        asrHubCard.isHidden = !isHub
        openAICard.isHidden = isHub
        healthStatusRow.isHidden = !isHub
        openAIHealthHintRow.isHidden = isHub

        llmSourceSegment.setEnabled(isHub, forSegment: 0)
        if !isHub && llmSourceSegment.selectedSegment == 0 {
            llmSourceSegment.selectedSegment = 1
        }
        llmBackendHintRow.isHidden = isHub

        let isServerLLM = (llmSourceSegment.selectedSegment == 0)
        serverLLMCard.isHidden = !isServerLLM
        clientLLMCard.isHidden = isServerLLM

        let polishOn = (polishCheckbox.state == .on)
        let llmAlpha: CGFloat = polishOn ? 1.0 : 0.72
        llmSourceSegment.alphaValue = llmAlpha
        serverLLMCard.alphaValue = llmAlpha
        clientLLMCard.alphaValue = llmAlpha

        let isASRMode = (operatingModeSegment.selectedSegment == 0)
        operatingModeHintLabel.stringValue = isASRMode
            ? "按下快捷键直接在线语音转文字并自动上屏。"
            : "将物理 F5 / 听写键中继为 Fn+Space 触发微信语音输入。"
        livePreviewCheckbox.alphaValue = isASRMode ? 1.0 : 0.65

        #if !F5RELAY_WITHOUT_XIAOMI_PLUGIN
        let xiaomiOn = (xiaomiDirectBLEEnabledCheckbox.state == .on)
        let xiaomiMappingOn = (xiaomiKeyMappingEnabledCheckbox.state == .on)
        xiaomiDetailContainer.isHidden = !xiaomiOn
        xiaomiBLEReconnectButton.isEnabled = xiaomiOn
        xiaomiBLEStatusLabel.alphaValue = xiaomiOn ? 1.0 : 0.65
        xiaomiInputMonitoringButton.isEnabled = xiaomiOn
        xiaomiInputMonitoringStatusLabel.alphaValue = xiaomiOn ? 1.0 : 0.65
        xiaomiDiagramView.isSectionEnabled = xiaomiOn
        xiaomiDiagramView.isKeyMappingEnabled = xiaomiMappingOn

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
            remoteRequireMarkerCheckbox.title = "仅拦截 SayAll 合成标记 (0x5849414F)"
            remoteRequireMarkerCheckbox.toolTip = "F13 与本机物理麦克风键 HID 重映射共用键码，选择 F13 时强制校验 SayAll 合成标记以防止劫持本机听写。"
            remoteRequireMarkerHintLabel.stringValue = "选择 F13 时强制开启以保护本机物理麦克风键，避免劫持本机听写。"
            remoteRequireMarkerHintLabel.textColor = .systemOrange
        } else {
            remoteRequireMarkerCheckbox.isEnabled = true
            remoteRequireMarkerCheckbox.title = "仅拦截 SayAll 合成标记 (0x5849414F)"
            remoteRequireMarkerCheckbox.toolTip = nil
            remoteRequireMarkerHintLabel.stringValue = "勾选后本机物理键盘同键位将原样放行。"
            remoteRequireMarkerHintLabel.textColor = .secondaryLabelColor
        }
        refreshPluginStatuses()
    }

    // MARK: - Async Health & Server LLM Status (Read-Only)

    private func refreshASRHubStatusAndLLMConfig() {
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
            llmLiveStatusLabel.stringValue = "未填写 asr-hub 地址，无法读取服务端 LLM 状态"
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
        llmLiveStatusLabel.stringValue = "正在检测 asr-hub 服务端 LLM 状态..."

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
                self.applyFetchedServerLLMConfig(serverCfg)
            case .failure(let error):
                if case .cancelled = error { return }
                self.fetchedServerLLMConfig = nil
                self.onServerLLMConfigUpdated?(nil)
                self.llmLiveStatusLabel.textColor = .systemOrange
                self.llmLiveStatusLabel.stringValue = "无法连接 asr-hub：\(error.localizedDescription)"
            }
        }
    }

    private func applyFetchedServerLLMConfig(_ cfg: ASRHubLLMServerConfig) {
        let modelDesc = cfg.model.trimmingCharacters(in: .whitespacesAndNewlines)
        if cfg.isConfigured {
            llmLiveStatusLabel.textColor = .systemGreen
            llmLiveStatusLabel.stringValue = modelDesc.isEmpty
                ? "已就绪 · 服务端已启用 LLM"
                : "已就绪 · 服务端已启用 LLM（模型：\(modelDesc)）"
        } else if !cfg.enabled {
            llmLiveStatusLabel.textColor = .systemOrange
            llmLiveStatusLabel.stringValue = "未启用 · 请在 asr-hub 管理页开启 LLM 润色"
        } else {
            llmLiveStatusLabel.textColor = .systemOrange
            llmLiveStatusLabel.stringValue = "未就绪 · 请在 asr-hub 管理页完善 LLM 配置"
        }
    }

    // MARK: - NSTextFieldDelegate

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        if field === asrHubURLField {
            fetchedServerLLMConfig = nil
            refreshGeneration &+= 1
            activeHealthTask?.cancel()
            activeHealthTask = nil
            activeFetchConfigTask?.cancel()
            activeFetchConfigTask = nil
            testHealthButton.isEnabled = true
            refreshServerLLMButton.isEnabled = true
            llmLiveStatusLabel.textColor = .secondaryLabelColor
            llmLiveStatusLabel.stringValue = "asr-hub 地址已变更，结束编辑或点击「刷新状态」以读取最新服务端状态"
        } else if field === remoteInputDeviceField {
            syncRemoteDevicePopupSelection(for: remoteInputDeviceField.stringValue)
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        if field === asrHubURLField {
            let trimmed = asrHubURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && trimmed != lastCheckedASRHubURL {
                refreshASRHubStatusAndLLMConfig()
            }
        }
    }

    // MARK: - Actions

    @objc private func tabSelectionChanged() {
        let idx = tabSegment.selectedSegment
        guard idx >= 0, idx < SettingsTab.allCases.count else { return }
        tabView.selectTabViewItem(at: idx)
    }

    @objc private func backendSelectionChanged() {
        let isHub = (backendSegment.selectedSegment == 0)
        if !isHub {
            llmSourceSegment.selectedSegment = 1
        }
        updateSectionState()
        if isHub && fetchedServerLLMConfig == nil {
            refreshASRHubStatusAndLLMConfig()
        }
    }

    @objc private func polishCheckboxChanged() {
        updateSectionState()
    }

    @objc private func llmSourceChanged() {
        updateSectionState()
    }

    @objc private func operatingModeChanged() {
        updateSectionState()
    }

    @objc private func launchAtLoginChanged() {
        if #available(macOS 13.0, *) {
            do {
                if launchAtLoginCheckbox.state == .on {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
                launchAtLoginStatusLabel.textColor = .secondaryLabelColor
                launchAtLoginStatusLabel.stringValue = ""
                launchAtLoginStatusLabel.toolTip = nil
            } catch {
                KeyInterceptor.shared.log("[ConfigWindow] 切换开机自启失败: \(error)")
                launchAtLoginStatusLabel.textColor = .systemRed
                launchAtLoginStatusLabel.stringValue = "操作失败，请在系统设置中调整"
                launchAtLoginStatusLabel.toolTip = error.localizedDescription
            }
            refreshLaunchAtLoginState()
        }
    }

    @objc private func accessibilityPermissionClicked() {
        let options: NSDictionary = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func microphonePermissionClicked() {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        if status == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                DispatchQueue.main.async {
                    self?.refreshSystemPermissions()
                }
            }
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    #if !F5RELAY_WITHOUT_XIAOMI_PLUGIN
    @objc private func xiaomiSettingsChanged() {
        updateSectionState()
    }

    @objc private func xiaomiActionPopupChanged(_ sender: NSPopUpButton) {
        let allKeys = XiaomiRemoteDiagramKey.allCases
        if sender.tag >= 0, sender.tag < allKeys.count {
            xiaomiDiagramView.flashHighlight(for: allKeys[sender.tag])
        }
    }

    @objc private func reconnectXiaomiBLEClicked() {
        if XiaomiRemotePlugin.shared.isBluetoothUnauthorized {
            XiaomiRemotePlugin.shared.openBluetoothPrivacySettings()
            return
        }
        let savedEnabled = ASRConfig.shared.snapshot().xiaomiDirectBLEEnabled
        if savedEnabled {
            F5RelayPluginRegistry.shared.handleReconnectRequest(pluginID: Self.xiaomiPluginID)
            refreshPluginStatuses()
        } else {
            xiaomiBLEStatusLabel.textColor = .systemOrange
            xiaomiBLEStatusLabel.stringValue = "请先点击「保存并生效」以启用小米蓝牙直连"
            xiaomiBLEStatusLabel.toolTip = xiaomiBLEStatusLabel.stringValue
        }
    }

    @objc private func xiaomiInputMonitoringActionClicked() {
        _ = XiaomiRemotePlugin.shared.requestOrOpenInputMonitoringPermission()
        refreshPluginStatuses()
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
        refreshASRHubStatusAndLLMConfig()
    }

    @objc private func refreshServerLLMClicked() {
        refreshASRHubStatusAndLLMConfig()
    }

    @objc private func openASRHubWebUIClicked() {
        let rawURL = asrHubURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = URL(string: rawURL),
              let scheme = parsed.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              parsed.host != nil else {
            setErrorMessage("请先在「语音识别」标签页填写有效的 http:// 或 https:// asr-hub 地址")
            return
        }
        setErrorMessage(nil)
        NSWorkspace.shared.open(parsed)
    }

    @objc private func testClientLLMClicked() {
        let baseURL = clientLLMBaseURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = clientLLMModelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let apiKey = clientLLMAPIKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let promptRaw = clientLLMSystemPromptTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)

        let resolvedBaseURL = baseURL.isEmpty ? ASRConfig.defaultClientLLMBaseURL : baseURL
        guard ASRClient.buildChatCompletionsURL(from: resolvedBaseURL) != nil else {
            let msg = "❌ 请输入有效的 http:// 或 https:// LLM Base URL"
            clientLLMTestStatusLabel.textColor = .systemRed
            clientLLMTestStatusLabel.stringValue = msg
            clientLLMTestStatusLabel.toolTip = msg
            return
        }

        activeClientLLMTestTask?.cancel()
        activeClientLLMTestTask = nil
        clientLLMTestGeneration &+= 1
        let testGen = clientLLMTestGeneration
        let sessionGen = windowSessionGeneration

        testClientLLMButton.isEnabled = false
        clientLLMTestStatusLabel.textColor = .secondaryLabelColor
        clientLLMTestStatusLabel.stringValue = "测试润色中..."
        clientLLMTestStatusLabel.toolTip = nil

        let start = Date()
        let baseSnapshot = ASRConfig.shared.snapshot()
        let testSnapshot = ASRConfigSnapshot(
            operatingMode: baseSnapshot.operatingMode,
            backendType: baseSnapshot.backendType,
            asrHubBaseURL: baseSnapshot.asrHubBaseURL,
            asrHubProvider: baseSnapshot.asrHubProvider,
            llmPolishEnabled: true,
            llmPolishSource: .clientDirect,
            clientLLMBaseURL: resolvedBaseURL,
            clientLLMModel: model.isEmpty ? ASRConfig.defaultClientLLMModel : model,
            clientLLMAPIKey: apiKey,
            clientLLMSystemPrompt: promptRaw.isEmpty ? ASRConfig.defaultClientLLMSystemPrompt : promptRaw,
            openAIEndpointURL: baseSnapshot.openAIEndpointURL,
            openAIModel: baseSnapshot.openAIModel,
            openAIAPIKey: baseSnapshot.openAIAPIKey,
            soundFeedbackEnabled: baseSnapshot.soundFeedbackEnabled,
            livePreviewEnabled: baseSnapshot.livePreviewEnabled,
            holdThresholdMs: baseSnapshot.holdThresholdMs,
            requestTimeoutSeconds: 30.0,
            isRawF5PassThrough: baseSnapshot.isRawF5PassThrough
        )

        activeClientLLMTestTask = ASRClient.shared.polishTextDirect(
            text: "呃那个测试一下润色功能",
            config: testSnapshot
        ) { [weak self] result in
            guard let self = self,
                  sessionGen == self.windowSessionGeneration,
                  testGen == self.clientLLMTestGeneration else { return }
            self.activeClientLLMTestTask = nil
            self.testClientLLMButton.isEnabled = true
            let latencyMs = Int(Date().timeIntervalSince(start) * 1000.0)
            switch result {
            case .success(let output):
                let preview = output.count > 36
                    ? String(output.prefix(36)) + "…"
                    : output
                let msg = "✅ 润色正常 (\(latencyMs)ms): \(preview)"
                self.clientLLMTestStatusLabel.textColor = .systemGreen
                self.clientLLMTestStatusLabel.stringValue = msg
                self.clientLLMTestStatusLabel.toolTip = "✅ (\(latencyMs)ms): \(output)"
            case .failure(let error):
                if case .cancelled = error { return }
                let msg = "❌ 失败 (\(latencyMs)ms): \(error.localizedDescription)"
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
        lastCheckedASRHubURL = ""

        testHealthButton.isEnabled = true
        refreshServerLLMButton.isEnabled = true
        testClientLLMButton.isEnabled = true
        saveButton.isEnabled = true

        let defaults = ASRConfigSnapshot.defaults

        asrHubURLField.stringValue = ASRConfig.defaultASRHubBaseURL
        providerPopup.selectItem(at: 0)
        polishCheckbox.state = defaults.llmPolishEnabled ? .on : .off
        llmSourceSegment.selectedSegment = (backendSegment.selectedSegment == 0) ? 0 : 1
        clientLLMBaseURLField.stringValue = ASRConfig.defaultClientLLMBaseURL
        clientLLMModelField.stringValue = ASRConfig.defaultClientLLMModel
        clientLLMSystemPromptTextView.string = ASRConfig.defaultClientLLMSystemPrompt
        clientLLMTestStatusLabel.stringValue = ""
        clientLLMTestStatusLabel.toolTip = nil
        openAIURLField.stringValue = ASRConfig.defaultOpenAIEndpointURL
        openAIModelField.stringValue = ASRConfig.defaultOpenAIModel

        operatingModeSegment.selectedSegment = (defaults.operatingMode == .asr) ? 0 : 1
        livePreviewCheckbox.state = defaults.livePreviewEnabled ? .on : .off
        soundFeedbackCheckbox.state = defaults.soundFeedbackEnabled ? .on : .off
        rawF5PassThroughCheckbox.state = defaults.isRawF5PassThrough ? .on : .off
        holdThresholdField.stringValue = "\(ASRConfig.defaultHoldThresholdMs)"
        baseTimeoutField.stringValue = String(format: "%.0f", ASRConfig.defaultRequestTimeoutSeconds)
        keyboardAvoidRemoteMicCheckbox.state = ASRConfig.defaultKeyboardAvoidRemoteInputDevice ? .on : .off

        #if !F5RELAY_WITHOUT_XIAOMI_PLUGIN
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

        setErrorMessage(nil)
        let hint = "已填充默认参数（未清除 API Key），点击「保存并生效」应用"
        healthStatusLabel.stringValue = hint
        healthStatusLabel.toolTip = hint
        healthStatusLabel.textColor = .secondaryLabelColor
        llmLiveStatusLabel.textColor = .secondaryLabelColor
        llmLiveStatusLabel.stringValue = "已恢复默认地址，可点击「刷新状态」检测"
        updateSectionState()
    }

    @objc private func cancelClicked() {
        window?.close()
    }

    @objc private func saveClicked() {
        let operatingMode: OperatingMode = (operatingModeSegment.selectedSegment == 0) ? .asr : .wechatRelay
        let backendType: ASRBackendType = (backendSegment.selectedSegment == 0) ? .asrHub : .openAICompat
        let hubURL = asrHubURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let openaiURL = openAIURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)

        let polishEnabled = (polishCheckbox.state == .on)
        let llmSource: LLMPolishSource = (backendType == .openAICompat || llmSourceSegment.selectedSegment == 1)
            ? .clientDirect
            : .asrHubServer
        let clientLLMURL = clientLLMBaseURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. 校验 Tab 1: 语音识别地址（微信中继模式无需后端；仅切入听写模式或显式修改 ASR 配置时校验）
        let activeASRURL = (backendType == .asrHub) ? hubURL : openaiURL
        let didModifyASRConfig: Bool
        if let loaded = loadedSnapshot {
            let loadedActiveURL = (backendType == .asrHub)
                ? loaded.asrHubBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
                : loaded.openAIEndpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
            didModifyASRConfig = (loaded.backendType != backendType) || (activeASRURL != loadedActiveURL)
        } else {
            didModifyASRConfig = false
        }
        if operatingMode == .asr || didModifyASRConfig {
            guard let parsed = URL(string: activeASRURL),
                  let scheme = parsed.scheme?.lowercased(),
                  (scheme == "http" || scheme == "https"),
                  parsed.host != nil else {
                selectTab(.asr)
                setErrorMessage("请输入有效的 http:// 或 https:// ASR 服务地址")
                window?.makeFirstResponder(backendType == .asrHub ? asrHubURLField : openAIURLField)
                return
            }
        }

        // 2. 校验 Tab 2: 客户端直连 LLM 地址（微信中继模式未改动客户端 LLM 地址时不阻塞切换）
        let didModifyClientLLMURL: Bool
        if let loaded = loadedSnapshot {
            didModifyClientLLMURL = clientLLMURL != loaded.clientLLMBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            didModifyClientLLMURL = false
        }
        if polishEnabled && llmSource == .clientDirect && (operatingMode == .asr || didModifyClientLLMURL) {
            let resolvedClientURL = clientLLMURL.isEmpty ? ASRConfig.defaultClientLLMBaseURL : clientLLMURL
            guard ASRClient.buildChatCompletionsURL(from: resolvedClientURL) != nil else {
                selectTab(.llm)
                setErrorMessage("请输入有效的 http:// 或 https:// 客户端直连 LLM Base URL")
                window?.makeFirstResponder(clientLLMBaseURLField)
                return
            }
        }

        // 3. 校验 Tab 3: 手势与超时参数
        let holdText = holdThresholdField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !holdText.isEmpty {
            guard let holdVal = Int(holdText), (150...2000).contains(holdVal) else {
                selectTab(.general)
                setErrorMessage("长按/短按分界阈值需为 150–2000 之间的整数 (ms)")
                window?.makeFirstResponder(holdThresholdField)
                return
            }
        }

        let timeoutText = baseTimeoutField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !timeoutText.isEmpty {
            guard let timeoutVal = Double(timeoutText), (15.0...360.0).contains(timeoutVal) else {
                selectTab(.general)
                setErrorMessage("基础识别超时需为 15–360 之间的数值 (秒)")
                window?.makeFirstResponder(baseTimeoutField)
                return
            }
        }

        // 4. 校验 Tab 4: 虚拟麦尾音排空时长
        if remoteTriggerEnabledCheckbox.state == .on {
            let tailText = remoteTailDrainField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !tailText.isEmpty {
                guard let tailVal = Int(tailText), (0...600).contains(tailVal) else {
                    selectTab(.plugins)
                    setErrorMessage("尾音排空时长需为 0–600 之间的整数 (ms)")
                    window?.makeFirstResponder(remoteTailDrainField)
                    return
                }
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
            let (merged, conflicts) = mergeFormEditsIncludingExtendedFields(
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
                    refreshASRHubStatusAndLLMConfig()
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
            setErrorMessage("保存配置文件失败，请检查 ~/.config/f5relay/config.json 权限")
            return
        }

        KeyInterceptor.shared.syncFromConfig()
        let savedSnapshot = ASRConfig.shared.snapshot()
        applyLocalConfigToForm(savedSnapshot)
        setErrorMessage(nil)
        onSaved?()
        window?.close()
    }
}
