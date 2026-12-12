import Cocoa
import ApplicationServices
import AVFoundation
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, F5RelayPluginHost {
    private var statusItem: NSStatusItem!
    private var modeDetailMenuItem: NSMenuItem!
    private var corruptedConfigWarningMenuItem: NSMenuItem!

    // 运行模式子菜单项
    private var modeParentMenuItem: NSMenuItem!
    private var modeASRMenuItem: NSMenuItem!
    private var modeWeChatMenuItem: NSMenuItem!

    // 在线后端与识别引擎子菜单项
    private var backendParentMenuItem: NSMenuItem!
    private var providerMenuItems: [ASRHubProvider: NSMenuItem] = [:]
    private var openAICompatMenuItem: NSMenuItem!

    // 听写功能开关
    private var llmPolishMenuItem: NSMenuItem!
    private var soundFeedbackMenuItem: NSMenuItem!
    private var livePreviewMenuItem: NSMenuItem!

    // 原有按键拦截开关
    private var toggleMenuItem: NSMenuItem!
    private var rawF5PassThroughMenuItem: NSMenuItem!

    // 状态行
    private var authMenuItem: NSMenuItem!
    private var micAuthMenuItem: NSMenuItem!
    private var tapStatusMenuItem: NSMenuItem!
    private var hidStatusMenuItem: NSMenuItem!
    private var onlineStatusMenuItem: NSMenuItem!
    private var injectedPluginMenuItems: [NSMenuItem] = []

    // 操作项
    private var copyLastTranscriptMenuItem: NSMenuItem!
    private var historyParentMenuItem: NSMenuItem!
    private var testTriggerMenuItem: NSMenuItem!
    private var launchAtLoginMenuItem: NSMenuItem!

    private static let steadyStateHIDCheckIntervalSec: TimeInterval = 15.0
    private static let historyTimeFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm"
        return fmt
    }()
    private static let historyTooltipDateFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return fmt
    }()

    private var configWindowController: ConfigWindowController?
    private var monitorTimer: Timer?
    private var isCleaningUp = false
    private var healthCheckGeneration: UInt64 = 0
    private var lastKnownMode: OperatingMode = ASRConfig.shared.operatingMode
    private var cachedHealthStatus: ASRHealthStatus?
    private var cachedServerLLMConfig: ASRHubLLMServerConfig?
    private var lastCheckedASRHubURL: String?
    private var lastHIDCheckUptime: TimeInterval = 0
    private var lastKnownAccessibilityTrusted: Bool = AXIsProcessTrusted()
    private var lastRenderedHistoryVersion: UInt64? = nil
    private var lastActivePluginIDs: Set<String> = []

    private var sigtermSource: DispatchSourceSignal?
    private var sigintSource: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = ASRConfig.shared.reloadFromFile(force: true)
        KeyInterceptor.shared.syncFromConfig()

        setupMainEditMenu()
        setupSignalHandlers()
        setupDictationBindings()
        setupInputPlugins()
        setupStatusBar()
        setupPowerAndSessionObservers()

        // 先同步插件配置与 HID 认领谓词，避免 HIDMappingManager 首轮误接管插件独占设备
        syncInputPluginsFromConfig(forceReconcileOnRelease: false)

        // 统一以期望状态协调器初始化组件
        reconcileState(forceHIDReconcile: true)

        // 启动时异步获取一次在线服务与服务端 LLM 状态（绝不阻塞启动）
        refreshOnlineServiceStatus()

        // 启动健康监控轮询（轻量级状态协调，绝无同步进程阻塞）
        startHealthMonitor()
    }

    func applicationWillTerminate(_ notification: Notification) {
        performCleanup()
    }

    /// 为 LSUIElement 状态栏应用挂载隐藏标准 Edit 菜单，确保配置弹窗内 Cmd+C/V/X/A/Z 正常工作
    private func setupMainEditMenu() {
        let mainMenu = NSMenu()
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)
        NSApp.mainMenu = mainMenu
    }

    private func setupDictationBindings() {
        KeyInterceptor.shared.onASRTriggerKeyDown = { uptime in
            DictationController.shared.handleTriggerKeyDown(uptime: uptime)
        }
        KeyInterceptor.shared.onASRTriggerKeyUp = { uptime in
            DictationController.shared.handleTriggerKeyUp(uptime: uptime)
        }
        KeyInterceptor.shared.onASRCancelKeyDown = {
            DictationController.shared.handleCancelKeyDown()
        }
        KeyInterceptor.shared.onRemoteTriggerKeyDown = { uptime in
            DictationController.shared.handleRemoteTriggerKeyDown(at: uptime)
        }
        KeyInterceptor.shared.onRemoteTriggerKeyUp = { uptime in
            DictationController.shared.handleRemoteTriggerKeyUp(at: uptime)
        }

        DictationController.shared.onStateChanged = { [weak self] state in
            self?.updateStatusBarIcon(for: state)
        }
        DictationController.shared.onTranscriptUpdated = { [weak self] in
            self?.updateStatusMenuUI()
        }
        DictationController.shared.onPermissionChanged = { [weak self] in
            self?.updateStatusMenuUI()
        }
    }

    private func setupInputPlugins() {
        HIDMappingManager.shouldSkipDevicePredicate = { vendorID, productID in
            F5RelayPluginRegistry.shared.shouldSkipDefaultHIDMapping(vendorID: vendorID, productID: productID)
        }
        F5RelayPluginRegistry.registerBuiltInPlugins()
        F5RelayPluginRegistry.shared.attachAll(host: self)
    }

    @discardableResult
    private func syncInputPluginsFromConfig(forceReconcileOnRelease: Bool = true) -> Bool {
        guard !isCleaningUp else { return false }
        let cfg = ASRConfig.shared.snapshot()
        let prevActive = lastActivePluginIDs

        F5RelayPluginRegistry.shared.syncAllConfig(cfg, masterEnabled: KeyInterceptor.shared.isEnabled)
        F5RelayPluginRegistry.shared.handleHealthTick()

        let currentActive = Set(
            F5RelayPluginRegistry.shared.plugins
                .filter(\.isActive)
                .map(\.descriptor.id)
        )
        lastActivePluginIDs = currentActive

        let deactivatedIDs = prevActive.subtracting(currentActive)
        if !deactivatedIDs.isEmpty {
            if let activePluginID = DictationController.shared.currentTriggerSource?.externalPluginID,
               deactivatedIDs.contains(activePluginID),
               DictationController.shared.state.isActive {
                DictationController.shared.cancelActiveSession(showCancelledToast: false)
            }
            if forceReconcileOnRelease {
                reconcileState(forceHIDReconcile: true)
            }
        }

        return prevActive != currentActive
    }

    // MARK: - F5RelayPluginHost

    var isMasterEnabled: Bool {
        KeyInterceptor.shared.isEnabled
    }

    var isDictationActive: Bool {
        DictationController.shared.state.isActive
    }

    var sharedHIDQueue: DispatchQueue {
        HIDMappingManager.sharedHIDQueue
    }

    func beginExternalAudioStream(pluginID: String, deviceName: String, sampleRate: Int) {
        DictationController.shared.handleExternalAudioStreamStart(
            pluginID: pluginID,
            deviceName: deviceName,
            sampleRate: sampleRate
        )
    }

    func appendExternalPCMChunk(pluginID: String, pcm16kMono: Data, level: Float) {
        DictationController.shared.handleExternalAudioPCMChunk(
            pluginID: pluginID,
            pcm16kMono: pcm16kMono,
            level: level
        )
    }

    func endExternalAudioStream(pluginID: String, reason: UInt8) {
        DictationController.shared.handleExternalAudioStreamStop(pluginID: pluginID, reason: reason)
    }

    func failExternalAudioStream(pluginID: String, message: String) {
        DictationController.shared.handleExternalAudioStreamError(pluginID: pluginID, message: message)
    }

    func cancelActiveDictation() {
        DictationController.shared.handleCancelKeyDown()
    }

    func pluginStateDidChange(pluginID: String) {
        let refresh = { [weak self] in
            guard let self = self else { return }
            self.configWindowController?.refreshPluginStatuses()
            self.updateStatusMenuUI()
        }
        if Thread.isMainThread {
            refresh()
        } else {
            DispatchQueue.main.async(execute: refresh)
        }
    }

    func persistPluginPeripheralUUID(_ uuid: String, pluginID: String) {
        let trimmed = uuid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if ASRConfig.shared.snapshot().xiaomiRemotePeripheralUUID != trimmed {
            ASRConfig.shared.xiaomiRemotePeripheralUUID = trimmed
            KeyInterceptor.shared.log("[AppDelegate] 已记住输入插件 (\(pluginID)) 外设标识，便于休眠唤醒快速重连")
        }
    }

    func releaseDefaultHIDForClaimedDevicesAsync() {
        HIDMappingManager.releaseDevicesMatchingPredicateAsync { [weak self] _ in
            self?.updateStatusMenuUI()
        }
    }

    private func setupSignalHandlers() {
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)

        let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        termSource.setEventHandler { [weak self] in
            KeyInterceptor.shared.log("[AppDelegate] 捕获到 SIGTERM 信号，执行优雅清理...")
            self?.performCleanup()
            exit(0)
        }
        termSource.resume()
        sigtermSource = termSource

        let intSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        intSource.setEventHandler { [weak self] in
            KeyInterceptor.shared.log("[AppDelegate] 捕获到 SIGINT 信号，执行优雅清理...")
            self?.performCleanup()
            exit(0)
        }
        intSource.resume()
        sigintSource = intSource
    }

    private func performCleanup() {
        guard !isCleaningUp else { return }
        isCleaningUp = true
        monitorTimer?.invalidate()
        monitorTimer = nil

        DictationController.shared.cancelActiveSession(showCancelledToast: false)
        TextInjector.shared.flushPendingClipboardRestoreSync()
        F5RelayPluginRegistry.shared.shutdownAll()
        KeyInterceptor.shared.stop()
        let restored = HIDMappingManager.terminateAndRestoreSync()
        KeyInterceptor.shared.log("[AppDelegate] 退出清理完成，HID 恢复结果: \(restored)")
    }

    /// 核心生命周期协调器：
    /// 严格以单一真实期望状态驱动 Tap 与 HID 映射，稳态下仅每 15s 校验一次 HID 避免高频子进程开销
    func reconcileState(forceHIDReconcile: Bool = false) {
        guard !isCleaningUp else { return }

        let trusted = AXIsProcessTrusted()
        let regainedTrust = (!lastKnownAccessibilityTrusted && trusted)
        lastKnownAccessibilityTrusted = trusted
        let enabled = KeyInterceptor.shared.isEnabled
        let effectiveForceHID = forceHIDReconcile || regainedTrust

        if enabled && trusted {
            let tapReady = KeyInterceptor.shared.isRunning ? KeyInterceptor.shared.verifyTapHealth() : KeyInterceptor.shared.start()

            if tapReady {
                let now = ProcessInfo.processInfo.systemUptime
                let shouldCheckHID = effectiveForceHID
                    || !HIDMappingManager.isMappingActiveCached
                    || lastHIDCheckUptime == 0
                    || (now - lastHIDCheckUptime) >= Self.steadyStateHIDCheckIntervalSec

                if shouldCheckHID {
                    lastHIDCheckUptime = now
                    // 仅当 Tap 确认启动成功后，才在后台队列合并应用 HID 映射
                    HIDMappingManager.applyMappingAsync { [weak self] _ in
                        self?.updateStatusMenuUI()
                    }
                }
            } else {
                lastHIDCheckUptime = 0
                KeyInterceptor.shared.log("[AppDelegate] Tap 启动或核验失败，暂缓应用 HID 映射以防按键失灵")
                HIDMappingManager.removeMappingAsync { [weak self] _ in
                    self?.updateStatusMenuUI()
                }
            }
        } else {
            lastHIDCheckUptime = 0
            // 未启用或失去辅助功能权限：取消活跃听写，停止 Tap，且必须撤销 HID 映射恢复系统默认
            if DictationController.shared.state.isActive {
                DictationController.shared.cancelActiveSession(showCancelledToast: false)
            }
            if KeyInterceptor.shared.isRunning {
                KeyInterceptor.shared.stop()
            }
            HIDMappingManager.removeMappingAsync { [weak self] _ in
                self?.updateStatusMenuUI()
            }
        }

        updateStatusMenuUI()
    }

    private func setupPowerAndSessionObservers() {
        let center = NSWorkspace.shared.notificationCenter

        center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            if DictationController.shared.state.isActive {
                KeyInterceptor.shared.log("[AppDelegate] 系统即将睡眠，取消当前活跃语音会话")
                DictationController.shared.cancelActiveSession(showCancelledToast: false)
            }
        }

        center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            KeyInterceptor.shared.log("[AppDelegate] 系统自睡眠中唤醒，重新核验并协调状态...")
            self?.reconcileState(forceHIDReconcile: true)
            F5RelayPluginRegistry.shared.handleSystemWake()
        }

        center.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            KeyInterceptor.shared.log("[AppDelegate] 用户会话重新激活，重新核验并协调状态...")
            self?.reconcileState(forceHIDReconcile: true)
            F5RelayPluginRegistry.shared.handleHealthTick()
        }
    }

    private func updateStatusBarIcon(for state: DictationState) {
        guard let button = statusItem?.button else { return }

        let symbolName: String
        let tintColor: NSColor?
        switch state {
        case .idle:
            symbolName = "waveform.circle"
            tintColor = nil
        case .recordingPendingHold, .recordingHandsFree:
            symbolName = "mic.circle.fill"
            tintColor = .systemRed
        case .transcribing:
            symbolName = "ellipsis.circle"
            tintColor = nil
        }

        if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "F5Relay") {
            image.isTemplate = true
            button.image = image
            button.contentTintColor = tintColor
            button.title = ""
        } else {
            button.title = (state == .idle) ? "F5" : "REC"
        }
    }

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusBarIcon(for: .idle)

        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self

        // 标题与模式摘要
        let titleItem = NSMenuItem(title: "F5Relay 2.0 (在线语音听写 / 微信中继)", action: nil, keyEquivalent: "")
        titleItem.isEnabled = false
        menu.addItem(titleItem)

        modeDetailMenuItem = NSMenuItem(title: "初始化中...", action: nil, keyEquivalent: "")
        modeDetailMenuItem.isEnabled = false
        menu.addItem(modeDetailMenuItem)

        corruptedConfigWarningMenuItem = NSMenuItem(
            title: "⚠️ 配置文件语法错误，已暂停自动写入 (点击打开修复)",
            action: #selector(openConfigFile),
            keyEquivalent: ""
        )
        corruptedConfigWarningMenuItem.target = self
        corruptedConfigWarningMenuItem.isHidden = true
        menu.addItem(corruptedConfigWarningMenuItem)

        menu.addItem(NSMenuItem.separator())

        // 运行模式子菜单
        modeParentMenuItem = NSMenuItem(title: "运行模式", action: nil, keyEquivalent: "")
        let modeSubmenu = NSMenu()
        modeSubmenu.autoenablesItems = false

        modeASRMenuItem = NSMenuItem(title: OperatingMode.asr.displayName, action: #selector(selectASRMode), keyEquivalent: "")
        modeASRMenuItem.target = self
        modeSubmenu.addItem(modeASRMenuItem)

        modeWeChatMenuItem = NSMenuItem(title: OperatingMode.wechatRelay.displayName, action: #selector(selectWeChatRelayMode), keyEquivalent: "")
        modeWeChatMenuItem.target = self
        modeSubmenu.addItem(modeWeChatMenuItem)

        modeParentMenuItem.submenu = modeSubmenu
        menu.addItem(modeParentMenuItem)

        // 在线后端与识别引擎子菜单
        backendParentMenuItem = NSMenuItem(title: "在线后端与识别引擎", action: nil, keyEquivalent: "")
        let backendSubmenu = NSMenu()
        backendSubmenu.autoenablesItems = false

        let hubHeader = NSMenuItem(title: "asr-hub 自建服务", action: nil, keyEquivalent: "")
        hubHeader.isEnabled = false
        backendSubmenu.addItem(hubHeader)

        for provider in ASRHubProvider.allCases {
            let item = NSMenuItem(
                title: "asr-hub: \(provider.displayName)",
                action: #selector(selectASRHubProvider(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = provider.rawValue
            backendSubmenu.addItem(item)
            providerMenuItems[provider] = item
        }

        backendSubmenu.addItem(NSMenuItem.separator())

        openAICompatMenuItem = NSMenuItem(title: "自定义 OpenAI 兼容端点", action: #selector(selectOpenAICompatBackend), keyEquivalent: "")
        openAICompatMenuItem.target = self
        backendSubmenu.addItem(openAICompatMenuItem)

        backendSubmenu.addItem(NSMenuItem.separator())

        let configBackendItem = NSMenuItem(title: "配置在线语音与 LLM 润色...", action: #selector(openBackendConfig), keyEquivalent: "")
        configBackendItem.target = self
        backendSubmenu.addItem(configBackendItem)

        backendParentMenuItem.submenu = backendSubmenu
        menu.addItem(backendParentMenuItem)

        // LLM 润色 & 顶层快速配置入口 & 提示音反馈
        llmPolishMenuItem = NSMenuItem(title: "LLM 润色: 未开启", action: #selector(toggleLLMPolish), keyEquivalent: "")
        llmPolishMenuItem.target = self
        menu.addItem(llmPolishMenuItem)

        let topConfigItem = NSMenuItem(title: "配置在线语音与 LLM 润色...", action: #selector(openBackendConfig), keyEquivalent: ",")
        topConfigItem.target = self
        menu.addItem(topConfigItem)

        soundFeedbackMenuItem = NSMenuItem(title: "提示音反馈", action: #selector(toggleSoundFeedback), keyEquivalent: "")
        soundFeedbackMenuItem.target = self
        menu.addItem(soundFeedbackMenuItem)

        livePreviewMenuItem = NSMenuItem(title: "边录边显实时字幕", action: #selector(toggleLivePreview), keyEquivalent: "")
        livePreviewMenuItem.target = self
        menu.addItem(livePreviewMenuItem)

        menu.addItem(NSMenuItem.separator())

        // 原有总开关 & 原始 F5 穿透开关
        toggleMenuItem = NSMenuItem(title: "启用按键拦截与中继", action: #selector(toggleEnabled), keyEquivalent: "")
        toggleMenuItem.target = self
        toggleMenuItem.state = KeyInterceptor.shared.isEnabled ? .on : .off
        menu.addItem(toggleMenuItem)

        rawF5PassThroughMenuItem = NSMenuItem(title: "原始 F5 键穿透 (放行功能键)", action: #selector(toggleRawF5PassThrough), keyEquivalent: "p")
        rawF5PassThroughMenuItem.target = self
        rawF5PassThroughMenuItem.state = KeyInterceptor.shared.isRawF5PassThrough ? .on : .off
        menu.addItem(rawF5PassThroughMenuItem)

        menu.addItem(NSMenuItem.separator())

        // 状态监控行
        authMenuItem = NSMenuItem(title: "辅助功能权限: 检查中...", action: #selector(handleAuthCheck), keyEquivalent: "")
        authMenuItem.target = self
        menu.addItem(authMenuItem)

        micAuthMenuItem = NSMenuItem(title: "麦克风权限: 检查中...", action: #selector(handleMicAuthCheck), keyEquivalent: "")
        micAuthMenuItem.target = self
        menu.addItem(micAuthMenuItem)

        tapStatusMenuItem = NSMenuItem(title: "按键拦截器: 检查中...", action: nil, keyEquivalent: "")
        tapStatusMenuItem.isEnabled = false
        menu.addItem(tapStatusMenuItem)

        hidStatusMenuItem = NSMenuItem(title: "麦克风重定向: 检查中...", action: nil, keyEquivalent: "")
        hidStatusMenuItem.isEnabled = false
        menu.addItem(hidStatusMenuItem)

        onlineStatusMenuItem = NSMenuItem(title: "在线服务状态: 未检测", action: #selector(openBackendConfig), keyEquivalent: "")
        onlineStatusMenuItem.target = self
        menu.addItem(onlineStatusMenuItem)

        menu.addItem(NSMenuItem.separator())

        // 复制上次识别结果 & 最近识别历史 & 测试触发
        copyLastTranscriptMenuItem = NSMenuItem(title: "复制上次识别结果 (暂无)", action: #selector(copyLastTranscript), keyEquivalent: "c")
        copyLastTranscriptMenuItem.target = self
        copyLastTranscriptMenuItem.isEnabled = false
        menu.addItem(copyLastTranscriptMenuItem)

        historyParentMenuItem = NSMenuItem(title: "最近识别历史 (暂无)", action: nil, keyEquivalent: "")
        let historySubmenu = NSMenu()
        historySubmenu.autoenablesItems = false
        historyParentMenuItem.submenu = historySubmenu
        historyParentMenuItem.isEnabled = false
        menu.addItem(historyParentMenuItem)

        testTriggerMenuItem = NSMenuItem(title: "测试触发", action: #selector(testTrigger), keyEquivalent: "t")
        testTriggerMenuItem.target = self
        menu.addItem(testTriggerMenuItem)

        menu.addItem(NSMenuItem.separator())

        // 开机自启、配置文件 & 日志
        launchAtLoginMenuItem = NSMenuItem(title: "开机自启", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        launchAtLoginMenuItem.target = self
        menu.addItem(launchAtLoginMenuItem)
        updateLaunchAtLoginState()

        let openConfigFileItem = NSMenuItem(title: "打开配置文件 (~/.config/f5relay/config.json)", action: #selector(openConfigFile), keyEquivalent: "")
        openConfigFileItem.target = self
        menu.addItem(openConfigFileItem)

        let openLogItem = NSMenuItem(title: "查看运行日志 (/tmp/f5relay.log)", action: #selector(openLogFile), keyEquivalent: "l")
        openLogItem.target = self
        menu.addItem(openLogItem)

        menu.addItem(NSMenuItem.separator())

        // 退出
        let quitItem = NSMenuItem(title: "退出 F5Relay", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        updateStatusMenuUI()
    }

    func menuWillOpen(_ menu: NSMenu) {
        syncExternalConfigIfChanged(force: true)
        updateLaunchAtLoginState()
        updateStatusMenuUI()

        // 后台核验 HID 映射状态
        HIDMappingManager.checkMappingAsync { [weak self] _ in
            self?.updateStatusMenuUI()
        }

        // 后台异步检测在线 ASR 服务与服务端 LLM 配置状态
        refreshOnlineServiceStatus()
    }

    private func startHealthMonitor() {
        monitorTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.syncExternalConfigIfChanged(force: false)
            self?.reconcileState(forceHIDReconcile: false)
        }
    }

    private func syncExternalConfigIfChanged(force: Bool) {
        let reloaded = ASRConfig.shared.reloadFromFile(force: force)
        KeyInterceptor.shared.syncFromConfig()
        // 即使 ConfigWindowController 先于监控轮询重载了磁盘配置，仍幂等同步全部已注册插件与运行模式
        let pluginsChanged = syncInputPluginsFromConfig(forceReconcileOnRelease: true)
        let modeChanged = handleModeTransitionIfNeeded()
        if reloaded || pluginsChanged || modeChanged {
            updateStatusMenuUI()
        }
    }

    @discardableResult
    private func handleModeTransitionIfNeeded() -> Bool {
        let currentMode = ASRConfig.shared.operatingMode
        if currentMode != lastKnownMode {
            lastKnownMode = currentMode
            if currentMode != .asr && DictationController.shared.state.isActive {
                KeyInterceptor.shared.log("[AppDelegate] 已切换至 \(currentMode.rawValue) 模式，取消进行中的语音会话")
                DictationController.shared.cancelActiveSession(showCancelledToast: false)
            }
            return true
        }
        return false
    }

    private func refreshOnlineServiceStatus() {
        let cfg = ASRConfig.shared.snapshot()
        healthCheckGeneration &+= 1
        let gen = healthCheckGeneration

        switch cfg.backendType {
        case .asrHub:
            let baseURL = cfg.normalizedASRHubBaseURL
            if lastCheckedASRHubURL != baseURL {
                lastCheckedASRHubURL = baseURL
                cachedHealthStatus = nil
                cachedServerLLMConfig = nil
            }
            if cachedHealthStatus == nil {
                onlineStatusMenuItem.title = "在线服务状态: 检测中..."
            }

            ASRClient.shared.checkHealth(baseURL: baseURL) { [weak self] status in
                guard let self = self, gen == self.healthCheckGeneration else { return }
                self.cachedHealthStatus = status
                if !status.isOnline {
                    self.cachedServerLLMConfig = nil
                }
                self.updateOnlineStatusMenuItem()
                self.updateStatusMenuUI()
            }

            ASRClient.shared.fetchASRHubLLMConfig(baseURL: baseURL) { [weak self] result in
                guard let self = self, gen == self.healthCheckGeneration else { return }
                switch result {
                case .success(let serverCfg):
                    self.cachedServerLLMConfig = serverCfg
                case .failure:
                    if self.cachedHealthStatus?.isOnline == false {
                        self.cachedServerLLMConfig = nil
                    }
                }
                self.updateOnlineStatusMenuItem()
                self.updateStatusMenuUI()
            }
        case .openAICompat:
            updateOnlineStatusMenuItem()
        }
    }

    private func updateOnlineStatusMenuItem() {
        let cfg = ASRConfig.shared.snapshot()
        switch cfg.backendType {
        case .asrHub:
            guard let status = cachedHealthStatus else {
                onlineStatusMenuItem.title = "在线服务状态: 检测中..."
                return
            }
            if status.isOnline {
                let llmSuffix: String
                if let serverCfg = cachedServerLLMConfig {
                    llmSuffix = serverCfg.isConfigured
                        ? " · LLM: \(serverCfg.model)"
                        : " · LLM 未启用"
                } else if let llmConfigured = status.llmConfigured {
                    llmSuffix = llmConfigured ? " · LLM 已配置" : " · LLM 未配置"
                } else {
                    llmSuffix = ""
                }
                let latencySuffix = status.latencyMs.map { " (\($0)ms)" } ?? ""
                onlineStatusMenuItem.title = "在线服务状态: 在线 ✅\(llmSuffix)\(latencySuffix)"
            } else {
                onlineStatusMenuItem.title = "在线服务状态: 离线 ❌ (点击配置)"
            }
        case .openAICompat:
            let hasKey = !cfg.openAIAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let llmSuffix = cfg.llmPolishEnabled ? " · LLM: \(cfg.normalizedClientLLMModel)" : ""
            onlineStatusMenuItem.title = "在线服务状态: OpenAI 兼容 (\(cfg.hudProviderLabel), \(hasKey ? "含密钥" : "无密钥"))\(llmSuffix)"
        }
    }

    private func updateStatusMenuUI() {
        let cfg = ASRConfig.shared.snapshot()
        let isPassThrough = KeyInterceptor.shared.isRawF5PassThrough

        corruptedConfigWarningMenuItem.isHidden = !ASRConfig.shared.hasCorruptedConfigOnDisk

        // 模式勾选与摘要
        modeASRMenuItem.state = (cfg.operatingMode == .asr) ? .on : .off
        modeWeChatMenuItem.state = (cfg.operatingMode == .wechatRelay) ? .on : .off
        modeParentMenuItem.title = "运行模式: \(cfg.operatingMode.shortName)"

        // 后端勾选
        for (provider, item) in providerMenuItems {
            item.state = (cfg.backendType == .asrHub && cfg.asrHubProvider == provider) ? .on : .off
        }
        openAICompatMenuItem.state = (cfg.backendType == .openAICompat) ? .on : .off
        backendParentMenuItem.title = (cfg.backendType == .asrHub)
            ? "在线后端: asr-hub (\(cfg.asrHubProvider.rawValue))"
            : "在线后端: OpenAI (\(cfg.hudProviderLabel))"

        // 润色与提示音开关（asr-hub 与 OpenAI 兼容模式均支持）
        llmPolishMenuItem.isEnabled = true
        llmPolishMenuItem.state = cfg.llmPolishEnabled ? .on : .off
        let statusWord = cfg.llmPolishEnabled ? "已开启" : "未开启"
        switch cfg.effectiveLLMPolishSource {
        case .asrHubServer:
            if let serverCfg = cachedServerLLMConfig {
                if serverCfg.isConfigured {
                    llmPolishMenuItem.title = "LLM 润色: \(statusWord) (asr-hub · \(serverCfg.model))"
                } else {
                    llmPolishMenuItem.title = "LLM 润色: 服务端未配置 ⚠️ (点击设置)"
                }
            } else {
                llmPolishMenuItem.title = "LLM 润色: \(statusWord) (asr-hub 服务端)"
            }
        case .clientDirect:
            llmPolishMenuItem.title = "LLM 润色: \(statusWord) (直连 · \(cfg.normalizedClientLLMModel))"
        }

        soundFeedbackMenuItem.state = cfg.soundFeedbackEnabled ? .on : .off
        livePreviewMenuItem.isEnabled = (cfg.operatingMode == .asr)
        livePreviewMenuItem.state = cfg.livePreviewEnabled ? .on : .off

        // 顶部摘要
        let f5Desc = isPassThrough ? "原始 F5: 穿透" : "原始 F5: 拦截"
        if cfg.operatingMode == .asr {
            let polishSuffix = cfg.llmPolishEnabled ? "+润色" : ""
            let activePluginCount = F5RelayPluginRegistry.shared.plugins.filter(\.isActive).count
            let pluginSuffix = activePluginCount > 0 ? " · 插件:\(activePluginCount)" : ""
            let remoteSuffix = cfg.remoteTriggerEnabled ? " · 远程麦" : ""
            let backendDesc = (cfg.backendType == .asrHub)
                ? "asr-hub/\(cfg.asrHubProvider.rawValue)\(polishSuffix)"
                : "OpenAI/\(cfg.hudProviderLabel)\(polishSuffix)"
            modeDetailMenuItem.title = "闪电说听写 · \(backendDesc)\(pluginSuffix)\(remoteSuffix) · \(f5Desc)"
        } else {
            modeDetailMenuItem.title = "微信中继 (Fn+Space) · \(f5Desc)"
        }

        toggleMenuItem.state = KeyInterceptor.shared.isEnabled ? .on : .off
        rawF5PassThroughMenuItem.state = isPassThrough ? .on : .off

        // 权限与状态行
        let isTrusted = AXIsProcessTrusted()
        authMenuItem.title = isTrusted ? "辅助功能权限: 已授权 ✅" : "⚠️ 辅助功能权限: 未授权 (点击设置)"

        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        switch micStatus {
        case .authorized:
            micAuthMenuItem.title = "麦克风权限: 已授权 ✅"
        case .notDetermined:
            micAuthMenuItem.title = "⚠️ 麦克风权限: 未请求 (点击授权)"
        case .denied, .restricted:
            micAuthMenuItem.title = "⚠️ 麦克风权限: 未授权 (点击设置)"
        @unknown default:
            micAuthMenuItem.title = "⚠️ 麦克风权限: 未知 (点击设置)"
        }

        let isRunning = KeyInterceptor.shared.isRunning
        tapStatusMenuItem.title = isRunning ? "按键拦截器: 正常运行 ✅" : "按键拦截器: 未就绪 ⏸"

        let isHidActive = HIDMappingManager.isMappingActiveCached
        hidStatusMenuItem.title = isHidActive ? "麦克风重定向: 已生效 ✅" : "麦克风重定向: 未生效 ⏸"

        refreshPluginMenuItems()

        // 上次识别结果
        if let last = TextInjector.shared.lastTranscript, !last.isEmpty {
            let preview = Self.compactPreview(last, maxChars: 18)
            copyLastTranscriptMenuItem.title = "复制上次识别结果: \"\(preview)\""
            copyLastTranscriptMenuItem.isEnabled = true
        } else {
            copyLastTranscriptMenuItem.title = "复制上次识别结果 (暂无)"
            copyLastTranscriptMenuItem.isEnabled = false
        }

        // 最近识别历史子菜单
        rebuildHistorySubmenu()

        // 测试触发文案
        if cfg.operatingMode == .asr {
            let isRecording = DictationController.shared.state == .recordingPendingHold
                || DictationController.shared.state == .recordingHandsFree
            testTriggerMenuItem.title = isRecording ? "测试触发 (结束当前听写并识别)" : "测试触发 (开始免提听写)"
        } else {
            testTriggerMenuItem.title = "测试触发 (立即发送一次 Fn+Space)"
        }
    }

    @objc private func selectASRMode() {
        ASRConfig.shared.operatingMode = .asr
        KeyInterceptor.shared.syncFromConfig()
        handleModeTransitionIfNeeded()
        updateStatusMenuUI()
    }

    @objc private func selectWeChatRelayMode() {
        ASRConfig.shared.operatingMode = .wechatRelay
        KeyInterceptor.shared.syncFromConfig()
        handleModeTransitionIfNeeded()
        updateStatusMenuUI()
    }

    @objc private func selectASRHubProvider(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let provider = ASRHubProvider(rawValue: raw) else { return }
        ASRConfig.shared.backendType = .asrHub
        ASRConfig.shared.asrHubProvider = provider
        updateStatusMenuUI()
    }

    @objc private func selectOpenAICompatBackend() {
        ASRConfig.shared.backendType = .openAICompat
        updateStatusMenuUI()
    }

    @objc private func openBackendConfig() {
        if configWindowController == nil {
            configWindowController = ConfigWindowController(
                onSaved: { [weak self] in
                    KeyInterceptor.shared.syncFromConfig()
                    self?.syncInputPluginsFromConfig(forceReconcileOnRelease: true)
                    self?.updateStatusMenuUI()
                    self?.refreshOnlineServiceStatus()
                },
                onServerLLMConfigUpdated: { [weak self] serverCfg in
                    self?.cachedServerLLMConfig = serverCfg
                    self?.updateOnlineStatusMenuItem()
                    self?.updateStatusMenuUI()
                }
            )
        }
        configWindowController?.present()
    }

    @objc private func toggleLLMPolish() {
        let cfg = ASRConfig.shared.snapshot()
        if cfg.effectiveLLMPolishSource == .asrHubServer,
           let serverCfg = cachedServerLLMConfig,
           !serverCfg.isConfigured,
           !cfg.llmPolishEnabled {
            openBackendConfig()
            return
        }
        ASRConfig.shared.llmPolishEnabled.toggle()
        updateOnlineStatusMenuItem()
        updateStatusMenuUI()
    }

    @objc private func openConfigFile() {
        let url = ASRConfig.shared.ensureConfigFileExists()
        if !NSWorkspace.shared.open(url) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    @objc private func toggleSoundFeedback() {
        ASRConfig.shared.soundFeedbackEnabled.toggle()
        updateStatusMenuUI()
    }

    @objc private func toggleLivePreview() {
        ASRConfig.shared.livePreviewEnabled.toggle()
        updateStatusMenuUI()
    }

    @objc private func toggleRawF5PassThrough() {
        KeyInterceptor.shared.isRawF5PassThrough.toggle()
        updateStatusMenuUI()
    }

    @objc private func handleAuthCheck() {
        let options: NSDictionary = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func handleMicAuthCheck() {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        if status == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                DispatchQueue.main.async {
                    KeyInterceptor.shared.log("[AppDelegate] 菜单触发麦克风授权结果: \(granted)")
                    self?.updateStatusMenuUI()
                }
            }
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func toggleEnabled() {
        KeyInterceptor.shared.isEnabled.toggle()
        toggleMenuItem.state = KeyInterceptor.shared.isEnabled ? .on : .off
        if KeyInterceptor.shared.isEnabled {
            HIDMappingManager.resetExternalOverride()
        } else if DictationController.shared.state.isActive {
            DictationController.shared.cancelActiveSession(showCancelledToast: false)
        }
        syncInputPluginsFromConfig(forceReconcileOnRelease: false)
        reconcileState(forceHIDReconcile: true)
    }

    private func refreshPluginMenuItems() {
        guard let menu = statusItem?.menu else { return }
        for oldItem in injectedPluginMenuItems {
            if menu.items.contains(oldItem) {
                menu.removeItem(oldItem)
            }
        }
        injectedPluginMenuItems.removeAll()

        let newItems = F5RelayPluginRegistry.shared.statusMenuItems()
        guard !newItems.isEmpty else { return }

        let anchorIndex = menu.index(of: onlineStatusMenuItem)
        guard anchorIndex >= 0 else { return }
        var insertIndex = anchorIndex + 1
        for item in newItems {
            menu.insertItem(item, at: insertIndex)
            injectedPluginMenuItems.append(item)
            insertIndex += 1
        }
    }

    @objc private func copyLastTranscript() {
        if TextInjector.shared.copyLastTranscriptToClipboard() {
            KeyInterceptor.shared.log("[AppDelegate] 已复制上次识别结果到剪贴板")
            RecordingHUD.shared.showToast(style: .success, title: "已复制上次识别结果", subtitle: nil, duration: 1.0)
        }
    }

    private func rebuildHistorySubmenu() {
        let currentVersion = TranscriptHistoryStore.shared.version
        if lastRenderedHistoryVersion == currentVersion {
            return
        }
        lastRenderedHistoryVersion = currentVersion

        let entries = TranscriptHistoryStore.shared.entries()
        guard let submenu = historyParentMenuItem.submenu else { return }
        submenu.removeAllItems()

        if entries.isEmpty {
            historyParentMenuItem.title = "最近识别历史 (暂无)"
            historyParentMenuItem.isEnabled = false
            return
        }

        historyParentMenuItem.title = "最近识别历史 (\(entries.count) 条)"
        historyParentMenuItem.isEnabled = true

        for entry in entries {
            let timeStr = Self.historyTimeFormatter.string(from: entry.timestamp)
            let preview = Self.compactPreview(entry.text, maxChars: 28)
            let title = "\(timeStr) · \(entry.outcome.menuBadge)\(preview)"
            let item = NSMenuItem(title: title, action: #selector(copyHistoryEntry(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = entry.text

            let fullTime = Self.historyTooltipDateFormatter.string(from: entry.timestamp)
            let providerPart = entry.provider.map { " · \($0)" } ?? ""
            item.toolTip = "\(fullTime)\(providerPart)\n\(entry.text)"
            submenu.addItem(item)
        }

        submenu.addItem(NSMenuItem.separator())

        let clearItem = NSMenuItem(title: "清空历史记录", action: #selector(clearTranscriptHistory), keyEquivalent: "")
        clearItem.target = self
        submenu.addItem(clearItem)
    }

    @objc private func copyHistoryEntry(_ sender: NSMenuItem) {
        guard let fullText = sender.representedObject as? String, !fullText.isEmpty else { return }
        if TextInjector.shared.copyTextToClipboard(fullText, updateLastTranscript: false) {
            KeyInterceptor.shared.log("[AppDelegate] 已复制历史识别记录到剪贴板 (chars=\(fullText.count))")
            let preview = Self.compactPreview(fullText, maxChars: 20)
            RecordingHUD.shared.showToast(
                style: .success,
                title: "已复制历史记录",
                subtitle: preview,
                duration: 1.2
            )
        }
    }

    @objc private func clearTranscriptHistory() {
        let persisted = TranscriptHistoryStore.shared.clear()
        TextInjector.shared.clearLastTranscript()
        KeyInterceptor.shared.log("[AppDelegate] 已清空本地识别历史记录 (persisted=\(persisted))")
        updateStatusMenuUI()
        if persisted {
            RecordingHUD.shared.showToast(style: .info, title: "已清空识别历史", subtitle: nil, duration: 1.2)
        } else {
            RecordingHUD.shared.showToast(style: .warning, title: "历史已清空但写入磁盘失败", subtitle: "重启后可能恢复旧记录", duration: 1.8)
        }
    }

    private static func compactPreview(_ text: String, maxChars: Int) -> String {
        let compact = text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if compact.count <= maxChars {
            return compact
        }
        return String(compact.prefix(maxChars)) + "…"
    }

    private func updateLaunchAtLoginState() {
        if #available(macOS 13.0, *) {
            let status = SMAppService.mainApp.status
            launchAtLoginMenuItem.state = (status == .enabled) ? .on : .off
        } else {
            launchAtLoginMenuItem.isEnabled = false
            launchAtLoginMenuItem.title = "开机自启 (需 macOS 13+)"
        }
    }

    @objc private func toggleLaunchAtLogin() {
        if #available(macOS 13.0, *) {
            do {
                if SMAppService.mainApp.status == .enabled {
                    try SMAppService.mainApp.unregister()
                } else {
                    try SMAppService.mainApp.register()
                }
            } catch {
                KeyInterceptor.shared.log("[AppDelegate] 切换开机自启动失败: \(error)")
            }
            updateLaunchAtLoginState()
        }
    }

    @objc private func testTrigger() {
        if ASRConfig.shared.operatingMode == .asr {
            KeyInterceptor.shared.log("[AppDelegate] 菜单点击测试触发 (ASR 模式)")
            DictationController.shared.toggleFromMenuTest()
        } else {
            KeyInterceptor.shared.log("[AppDelegate] 菜单点击测试触发 (微信中继模式)")
            KeyInterceptor.shared.triggerAtomicFnSpace()
        }
    }

    @objc private func openLogFile() {
        let logUrl = URL(fileURLWithPath: "/tmp/f5relay.log")
        NSWorkspace.shared.open(logUrl)
    }

    @objc private func quitApp() {
        performCleanup()
        NSApplication.shared.terminate(nil)
    }
}
