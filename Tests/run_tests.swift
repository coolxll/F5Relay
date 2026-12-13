import Foundation
import Cocoa
import CoreGraphics
import CoreAudio
import IOKit.hidsystem
import IOKit.hid

// 独立零 Xcode 依赖单元测试套件（直接使用 swiftc 编译运行）：
//   mkdir -p build/tests
//   clang -O2 -fobjc-arc -target arm64-apple-macosx13.0 -c Sources/ObjCBridge.m -o build/tests/ObjCBridge.o
//   swiftc -O -target arm64-apple-macosx13.0 \
//     -import-objc-header Sources/F5Relay-Bridging-Header.h \
//     -framework Cocoa -framework ApplicationServices -framework ServiceManagement \
//     -framework Carbon -framework AVFoundation -framework CoreAudio \
//     -framework AudioToolbox -framework QuartzCore -framework IOKit -framework CoreBluetooth \
//     build/tests/ObjCBridge.o \
//     Sources/ASRConfig.swift Sources/Plugins/InputPlugin.swift \
//     Sources/Plugins/XiaomiRemote/ATVVCodec.swift \
//     Sources/Plugins/XiaomiRemote/XiaomiBLEAudioManager.swift \
//     Sources/Plugins/XiaomiRemote/XiaomiRemoteHIDMapper.swift \
//     Sources/Plugins/XiaomiRemote/XiaomiRemotePlugin.swift \
//     Sources/HIDMappingManager.swift Sources/AudioDeviceManager.swift Sources/AudioRecorder.swift \
//     Sources/ASRClient.swift Sources/KeyInterceptor.swift Sources/SecureInputMonitor.swift Sources/RecordingHUD.swift \
//     Sources/TextInjector.swift Sources/TranscriptHistory.swift Sources/DictationController.swift \
//     Tests/run_tests.swift -o build/tests/f5relay_tests && ./build/tests/f5relay_tests

private var totalTests = 0
private var failedTests = 0

private func runTest(_ name: String, _ body: () throws -> Void) {
    totalTests += 1
    do {
        try body()
        print("  [PASS] \(name)")
    } catch {
        failedTests += 1
        print("  [FAIL] \(name): \(error)")
    }
}

private struct AssertionFailure: Error, CustomStringConvertible {
    let description: String
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String = "Assertion failed", line: Int = #line) throws {
    if !condition() {
        throw AssertionFailure(description: "Line \(line): \(message)")
    }
}

private func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "", line: Int = #line) throws {
    if actual != expected {
        let prefix = message.isEmpty ? "" : "\(message) — "
        throw AssertionFailure(description: "Line \(line): \(prefix)expected \(expected), got \(actual)")
    }
}

// MARK: - 1. ASRConfig Tests

private func testASRConfig() {
    print("==> [1/7] ASRConfig 兼容解码、往返序列化与参数裁剪")

    runTest("向后兼容解码旧版 config.json（缺失远程麦字段自动填充安全默认值）") {
        let legacyJSON = """
        {
          "operatingMode": "asr",
          "backendType": "asrHub",
          "asrHubBaseURL": "http://127.0.0.1:8765",
          "asrHubProvider": "doubao",
          "llmPolishEnabled": true,
          "holdThresholdMs": 400,
          "requestTimeoutSeconds": 45,
          "isRawF5PassThrough": false
        }
        """.data(using: .utf8)!

        let decoded = try ASRConfig.decodeConfigJSON(legacyJSON).get()
        try expectEqual(decoded.asrHubProvider, .doubao)
        try expectEqual(decoded.holdThresholdMs, 400)
        try expectEqual(decoded.isRawF5PassThrough, false)
        try expectEqual(decoded.remoteTriggerEnabled, false)
        try expectEqual(decoded.remoteTriggerKey, .rightOption)
        try expectEqual(decoded.remoteTriggerRequireSyntheticMarker, true)
        try expectEqual(decoded.remoteTriggerEventUserData, 0x5849414F)
        try expectEqual(decoded.remoteInputDeviceUID, "MiRemoteV2ch_UID")
        try expectEqual(decoded.normalizedRemoteInputDeviceUID, "MiRemoteV2ch_UID")
        try expectEqual(decoded.remoteTailDrainMs, 180)
        try expectEqual(decoded.keyboardAvoidRemoteInputDevice, true)
        try expectEqual(decoded.keyboardAvoidedDeviceIdentifiers, ["MiRemoteV2ch_UID", "MiRemoteV 2ch"])
        // 小米蓝牙直连与 5 键映射默认向后兼容值
        try expectEqual(decoded.xiaomiDirectBLEEnabled, false)
        try expectEqual(decoded.xiaomiRemotePeripheralUUID, "")
        try expectEqual(decoded.xiaomiRemoteKeyMappingEnabled, true)
        try expectEqual(decoded.xiaomiPowerAction, .escape)
        try expectEqual(decoded.xiaomiBackAction, .deleteBackward)
        try expectEqual(decoded.xiaomiHomeAction, .showDesktop)
        try expectEqual(decoded.xiaomiTVAction, .appSwitcher)
        try expectEqual(decoded.xiaomiMenuAction, .rightClick)
    }

    runTest("小米蓝牙直连与 5 键映射配置 JSON 完整往返序列化与三方合并") {
        var original = ASRConfigSnapshot.defaults
        original.xiaomiDirectBLEEnabled = true
        original.xiaomiRemotePeripheralUUID = "11111111-2222-3333-4444-555555555555"
        original.xiaomiRemoteKeyMappingEnabled = false
        original.xiaomiPowerAction = .disabled
        original.xiaomiBackAction = .enter
        original.xiaomiHomeAction = .rightClick
        original.xiaomiTVAction = .showDesktop
        original.xiaomiMenuAction = .appSwitcher

        let encoded = try ASRConfig.encodeConfigJSON(original)
        let decoded = try ASRConfig.decodeConfigJSON(encoded).get()
        try expectEqual(decoded, original)

        // 验证表单编辑仅修改小米字段时与外部磁盘修改不冲突
        let loaded = ASRConfigSnapshot.defaults
        var edited = loaded
        edited.xiaomiDirectBLEEnabled = true
        edited.xiaomiPowerAction = .enter
        var latestDisk = loaded
        latestDisk.xiaomiRemotePeripheralUUID = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
        let (merged, conflicts) = ASRConfig.mergeFormEdits(loaded: loaded, edited: edited, latestDisk: latestDisk)
        try expectEqual(conflicts.isEmpty, true)
        try expectEqual(merged.xiaomiDirectBLEEnabled, true)
        try expectEqual(merged.xiaomiPowerAction, .enter)
        try expectEqual(merged.xiaomiRemotePeripheralUUID, "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")
    }

    runTest("远程麦配置 JSON 编码与解码完整往返") {
        var original = ASRConfigSnapshot.defaults
        original.remoteTriggerEnabled = true
        original.remoteTriggerKey = .f14
        original.remoteTriggerRequireSyntheticMarker = false
        original.remoteTriggerEventUserData = 0x12345678
        original.remoteInputDeviceUID = "CustomVirtualMic_UID"
        original.remoteTailDrainMs = 260
        original.keyboardAvoidRemoteInputDevice = false

        let encoded = try ASRConfig.encodeConfigJSON(original)
        let decoded = try ASRConfig.decodeConfigJSON(encoded).get()
        try expectEqual(decoded, original)
        try expectEqual(decoded.keyboardAvoidedDeviceIdentifiers, [])
    }

    runTest("remoteTailDrainMs 解码裁剪 [0, 600]") {
        let negativeJSON = """
        { "remoteTailDrainMs": -120 }
        """.data(using: .utf8)!
        let decodedNeg = try ASRConfig.decodeConfigJSON(negativeJSON).get()
        try expectEqual(decodedNeg.remoteTailDrainMs, 0)

        let overMaxJSON = """
        { "remoteTailDrainMs": 2500 }
        """.data(using: .utf8)!
        let decodedOver = try ASRConfig.decodeConfigJSON(overMaxJSON).get()
        try expectEqual(decodedOver.remoteTailDrainMs, 600)

        let boundaryJSON = """
        { "remoteTailDrainMs": 600 }
        """.data(using: .utf8)!
        let decodedBoundary = try ASRConfig.decodeConfigJSON(boundaryJSON).get()
        try expectEqual(decodedBoundary.remoteTailDrainMs, 600)
    }

    runTest("keyboardAvoidedDeviceIdentifiers 独立于 remoteTriggerEnabled 并正确生成避让名单 (F2)") {
        var snap = ASRConfigSnapshot.defaults
        // 即使远程触发开关关闭，只要开启 keyboardAvoidRemoteInputDevice，本机键盘听写仍须避开虚拟麦
        snap.remoteTriggerEnabled = false
        snap.keyboardAvoidRemoteInputDevice = true
        snap.remoteInputDeviceUID = "MiRemoteV2ch_UID"
        try expectEqual(snap.keyboardAvoidedDeviceIdentifiers, ["MiRemoteV2ch_UID", "MiRemoteV 2ch"])

        snap.remoteTriggerEnabled = true
        snap.remoteInputDeviceUID = "  MyCustomVirtual_UID  "
        try expectEqual(snap.keyboardAvoidedDeviceIdentifiers, ["MyCustomVirtual_UID"])

        snap.keyboardAvoidRemoteInputDevice = false
        try expectEqual(snap.keyboardAvoidedDeviceIdentifiers, [])

        snap.remoteTriggerEnabled = false
        try expectEqual(snap.keyboardAvoidedDeviceIdentifiers, [])
    }

    runTest("RemoteTriggerKey 支持 f13 与 f17-f20 解码、键码及修饰键侧位掩码 (F3)") {
        let expectedFKeys: [(String, RemoteTriggerKey, Int64)] = [
            ("f13", .f13, 105),
            ("f17", .f17, 64),
            ("f18", .f18, 79),
            ("f19", .f19, 80),
            ("f20", .f20, 90)
        ]
        for (raw, expectedKey, expectedCode) in expectedFKeys {
            let json = "{ \"remoteTriggerKey\": \"\(raw)\" }".data(using: .utf8)!
            let decoded = try ASRConfig.decodeConfigJSON(json).get()
            try expectEqual(decoded.remoteTriggerKey, expectedKey)
            try expectEqual(expectedKey.keyCode, expectedCode)
            try expectEqual(expectedKey.isModifier, false)
            try expectEqual(expectedKey.modifierFlag, [])
            try expectEqual(expectedKey.deviceSideMask, 0)
            try expectEqual(expectedKey.modifierGroupSideMasks, 0)
        }

        let altGroup = UInt64(NX_DEVICELALTKEYMASK | NX_DEVICERALTKEYMASK)
        let cmdGroup = UInt64(NX_DEVICELCMDKEYMASK | NX_DEVICERCMDKEYMASK)
        try expectEqual(RemoteTriggerKey.rightOption.modifierGroupSideMasks, altGroup)
        try expectEqual(RemoteTriggerKey.leftOption.modifierGroupSideMasks, altGroup)
        try expectEqual(RemoteTriggerKey.rightCommand.modifierGroupSideMasks, cmdGroup)
        try expectEqual(RemoteTriggerKey.leftCommand.modifierGroupSideMasks, cmdGroup)
    }

    runTest("mergeFormEdits 正确合并远程麦字段并检测冲突") {
        let base = ASRConfigSnapshot.defaults
        var edited = base
        edited.remoteTriggerEnabled = true
        edited.remoteTailDrainMs = 240

        let diskJSON = """
        { "holdThresholdMs": 500 }
        """.data(using: .utf8)!
        let disk = try ASRConfig.decodeConfigJSON(diskJSON).get()

        let (merged, conflicts) = ASRConfig.mergeFormEdits(loaded: base, edited: edited, latestDisk: disk)
        try expect(conflicts.isEmpty, "无冲突字段应返回空冲突列表")
        try expectEqual(merged.remoteTriggerEnabled, true)
        try expectEqual(merged.remoteTailDrainMs, 240)
        try expectEqual(merged.holdThresholdMs, 500)

        var conflictingDisk = disk
        conflictingDisk.remoteTailDrainMs = 320
        let (_, conflictList) = ASRConfig.mergeFormEdits(loaded: base, edited: edited, latestDisk: conflictingDisk)
        try expect(!conflictList.isEmpty, "两端同时修改 remoteTailDrainMs 应检出冲突")
    }
}

// MARK: - 2. AudioDeviceManager Tests

private func testAudioDeviceManager() {
    print("==> [2/7] AudioDeviceManager 设备匹配与严格隔离解析")

    let builtInMic = AudioInputDeviceInfo(
        id: 10,
        uid: "BuiltInMicrophoneDevice",
        name: "MacBook Pro Microphone",
        transportType: kAudioDeviceTransportTypeBuiltIn,
        inputChannels: 1,
        isDefaultInput: true
    )
    let virtualMiMic = AudioInputDeviceInfo(
        id: 20,
        uid: "MiRemoteV2ch_UID",
        name: "MiRemoteV 2ch",
        transportType: kAudioDeviceTransportTypeVirtual,
        inputChannels: 2,
        isDefaultInput: false
    )
    let usbMic = AudioInputDeviceInfo(
        id: 30,
        uid: "USB_Podcast_Mic_UID",
        name: "Shure MV7",
        transportType: kAudioDeviceTransportTypeUSB,
        inputChannels: 1,
        isDefaultInput: false
    )
    let otherVirtualMic = AudioInputDeviceInfo(
        id: 40,
        uid: "BlackHole2ch_UID",
        name: "BlackHole 2ch",
        transportType: kAudioDeviceTransportTypeVirtual,
        inputChannels: 2,
        isDefaultInput: false
    )

    runTest("strictDevice 精确 UID 匹配成功（即使内置麦为系统默认）") {
        let devices = [builtInMic, virtualMiMic]
        let result = AudioDeviceManager.resolveDevice(
            for: .strictDevice(identifier: "MiRemoteV2ch_UID", displayName: "MiRemoteV 2ch"),
            in: devices
        )
        try expectEqual(result, .success(virtualMiMic))
    }

    runTest("strictDevice 忽略大小写按设备名匹配成功") {
        let devices = [builtInMic, virtualMiMic]
        let result = AudioDeviceManager.resolveDevice(
            for: .strictDevice(identifier: "  miremotev 2ch  ", displayName: nil),
            in: devices
        )
        try expectEqual(result, .success(virtualMiMic))
    }

    runTest("strictDevice 目标虚拟麦缺失时严格失败（绝不回退至内置麦）") {
        let devices = [builtInMic, usbMic]
        let result = AudioDeviceManager.resolveDevice(
            for: .strictDevice(identifier: "MiRemoteV2ch_UID", displayName: "MiRemoteV 2ch"),
            in: devices
        )
        try expectEqual(result, .failure(.targetInputDeviceUnavailable("MiRemoteV2ch_UID")))
    }

    runTest("strictDevice 空白标识直接失败") {
        let result = AudioDeviceManager.resolveDevice(
            for: .strictDevice(identifier: "   ", displayName: nil),
            in: [builtInMic]
        )
        try expectEqual(result, .failure(.targetInputDeviceUnavailable("   ")))
    }

    runTest("键盘 systemDefault 在系统默认切为 MiRemoteV 2ch 时自动避开并选用真实麦克风") {
        let virtualAsDefault = AudioInputDeviceInfo(
            id: 20,
            uid: "MiRemoteV2ch_UID",
            name: "MiRemoteV 2ch",
            transportType: kAudioDeviceTransportTypeVirtual,
            inputChannels: 2,
            isDefaultInput: true
        )
        let builtInNotDefault = AudioInputDeviceInfo(
            id: 10,
            uid: "BuiltInMicrophoneDevice",
            name: "MacBook Pro Microphone",
            transportType: kAudioDeviceTransportTypeBuiltIn,
            inputChannels: 1,
            isDefaultInput: false
        )

        // 存在虚拟麦 BlackHole 与内置麦时，应优先选择内置物理麦而非另一个虚拟麦
        let resultBuiltIn = AudioDeviceManager.resolveDevice(
            for: .systemDefault(avoidingIdentifiers: ["MiRemoteV2ch_UID", "MiRemoteV 2ch"]),
            in: [virtualAsDefault, otherVirtualMic, builtInNotDefault]
        )
        try expectEqual(resultBuiltIn, .success(builtInNotDefault))

        // 同时存在外接 USB 麦与内置麦时，优先选择外接物理麦
        let resultUSB = AudioDeviceManager.resolveDevice(
            for: .systemDefault(avoidingIdentifiers: ["MiRemoteV2ch_UID", "MiRemoteV 2ch"]),
            in: [virtualAsDefault, builtInNotDefault, usbMic, otherVirtualMic]
        )
        try expectEqual(resultUSB, .success(usbMic))
    }

    runTest("键盘 systemDefault 在系统默认本身为内置麦时返回 nil（不强制覆写 AU）") {
        let devices = [builtInMic, virtualMiMic]
        let result = AudioDeviceManager.resolveDevice(
            for: .systemDefault(avoidingIdentifiers: ["MiRemoteV2ch_UID", "MiRemoteV 2ch"]),
            in: devices
        )
        try expectEqual(result, .success(nil))
    }
}

// MARK: - 3. KeyInterceptor RemoteTriggerMatcher Tests

private func testRemoteTriggerMatcher() {
    print("==> [3/7] KeyInterceptor 远程麦事件分类器 (RemoteTriggerMatcher)")

    let sayAllMarker: Int64 = 0x5849414F
    let rightOptConfig = RemoteTriggerConfig(
        enabled: true,
        key: .rightOption,
        requireSyntheticMarker: true,
        eventUserData: sayAllMarker
    )

    runTest("SayAll 合成标记右 Option .flagsChanged 按下/松开准确触发并吞掉") {
        var state = RemoteTriggerSessionState()

        // 按下（仅含 .maskAlternate）
        let r1 = RemoteTriggerMatcher.classify(
            eventType: .flagsChanged,
            keyCode: 61,
            rawFlags: CGEventFlags.maskAlternate.rawValue,
            eventSourceUserData: sayAllMarker,
            isAutorepeat: false,
            operatingMode: .asr,
            config: rightOptConfig,
            state: state
        )
        try expectEqual(r1.action, .triggerDown)
        try expectEqual(r1.nextState.isDown, true)
        state = r1.nextState

        // 松开（SayAll 发送 flags = []）
        let r2 = RemoteTriggerMatcher.classify(
            eventType: .flagsChanged,
            keyCode: 61,
            rawFlags: 0,
            eventSourceUserData: sayAllMarker,
            isAutorepeat: false,
            operatingMode: .asr,
            config: rightOptConfig,
            state: state
        )
        try expectEqual(r2.action, .triggerUp)
        try expectEqual(r2.nextState.isDown, false)
    }

    runTest("物理 Mac 键盘右 Option (userData == 0) 在开启合成标记时完全放行（含按住远程键期间）") {
        let idleState = RemoteTriggerSessionState()
        let physFlagsDown = RemoteTriggerMatcher.classify(
            eventType: .flagsChanged,
            keyCode: 61,
            rawFlags: CGEventFlags.maskAlternate.rawValue | UInt64(NX_DEVICERALTKEYMASK),
            eventSourceUserData: 0,
            isAutorepeat: false,
            operatingMode: .asr,
            config: rightOptConfig,
            state: idleState
        )
        try expectEqual(physFlagsDown.action, .passThrough)
        try expectEqual(physFlagsDown.nextState.isDown, false)

        let physKeyDown = RemoteTriggerMatcher.classify(
            eventType: .keyDown,
            keyCode: 61,
            rawFlags: 0,
            eventSourceUserData: 0,
            isAutorepeat: false,
            operatingMode: .asr,
            config: rightOptConfig,
            state: idleState
        )
        try expectEqual(physKeyDown.action, .passThrough)

        // 即使远程麦正处于按下态，物理键盘右 Option 松开也不能提前结束或被吞掉
        let heldState = RemoteTriggerSessionState(
            isDown: true,
            activeKey: .rightOption,
            requireSyntheticMarker: true,
            eventUserData: sayAllMarker
        )
        let physWhileHeld = RemoteTriggerMatcher.classify(
            eventType: .flagsChanged,
            keyCode: 61,
            rawFlags: 0,
            eventSourceUserData: 0,
            isAutorepeat: false,
            operatingMode: .asr,
            config: rightOptConfig,
            state: heldState
        )
        try expectEqual(physWhileHeld.action, .passThrough)
        try expectEqual(physWhileHeld.nextState, heldState)
    }

    runTest(".flagsChanged 与 .keyDown/.keyUp 双路径去重及自动重复过滤") {
        var state = RemoteTriggerSessionState()

        // 首次 .flagsChanged 按下触发
        let d1 = RemoteTriggerMatcher.classify(
            eventType: .flagsChanged,
            keyCode: 61,
            rawFlags: UInt64(NX_DEVICERALTKEYMASK),
            eventSourceUserData: sayAllMarker,
            isAutorepeat: false,
            operatingMode: .asr,
            config: rightOptConfig,
            state: state
        )
        try expectEqual(d1.action, .triggerDown)
        state = d1.nextState

        // 紧随的重复 .keyDown（以及 autorepeat）只吞掉不重复回调
        let d2 = RemoteTriggerMatcher.classify(
            eventType: .keyDown,
            keyCode: 61,
            rawFlags: CGEventFlags.maskAlternate.rawValue,
            eventSourceUserData: sayAllMarker,
            isAutorepeat: true,
            operatingMode: .asr,
            config: rightOptConfig,
            state: state
        )
        try expectEqual(d2.action, .swallowNoOp)
        try expectEqual(d2.nextState.isDown, true)

        // .flagsChanged 松开触发 triggerUp
        let u1 = RemoteTriggerMatcher.classify(
            eventType: .flagsChanged,
            keyCode: 61,
            rawFlags: 0,
            eventSourceUserData: sayAllMarker,
            isAutorepeat: false,
            operatingMode: .asr,
            config: rightOptConfig,
            state: state
        )
        try expectEqual(u1.action, .triggerUp)
        try expectEqual(u1.nextState.isDown, false)
        state = u1.nextState

        // 紧随的孤立 .keyUp 吞掉防泄露但不二次回调
        let u2 = RemoteTriggerMatcher.classify(
            eventType: .keyUp,
            keyCode: 61,
            rawFlags: 0,
            eventSourceUserData: sayAllMarker,
            isAutorepeat: false,
            operatingMode: .asr,
            config: rightOptConfig,
            state: state
        )
        try expectEqual(u2.action, .swallowNoOp)
        try expectEqual(u2.nextState.isDown, false)
    }

    runTest("按住期间禁用开关或切换模式仍能干净收尾释放") {
        let heldState = RemoteTriggerSessionState(
            isDown: true,
            activeKey: .rightOption,
            requireSyntheticMarker: true,
            eventUserData: sayAllMarker
        )
        let disabledCfg = RemoteTriggerConfig(
            enabled: false,
            key: .f14,
            requireSyntheticMarker: false,
            eventUserData: 0
        )
        let release = RemoteTriggerMatcher.classify(
            eventType: .flagsChanged,
            keyCode: 61,
            rawFlags: 0,
            eventSourceUserData: sayAllMarker,
            isAutorepeat: false,
            operatingMode: .wechatRelay,
            config: disabledCfg,
            state: heldState
        )
        try expectEqual(release.action, .triggerUp)
        try expectEqual(release.nextState.isDown, false)
    }

    runTest("非修饰键 F14 支持 .keyDown/.keyUp 并忽略 autorepeat") {
        let f14Config = RemoteTriggerConfig(
            enabled: true,
            key: .f14,
            requireSyntheticMarker: false,
            eventUserData: sayAllMarker
        )
        var state = RemoteTriggerSessionState()

        // 空闲态 autorepeat keyDown 不触发
        let repIdle = RemoteTriggerMatcher.classify(
            eventType: .keyDown,
            keyCode: 107,
            rawFlags: 0,
            eventSourceUserData: 0,
            isAutorepeat: true,
            operatingMode: .asr,
            config: f14Config,
            state: state
        )
        try expectEqual(repIdle.action, .swallowNoOp)
        try expectEqual(repIdle.nextState.isDown, false)

        // 正常按下 F14
        let down = RemoteTriggerMatcher.classify(
            eventType: .keyDown,
            keyCode: 107,
            rawFlags: 0,
            eventSourceUserData: 0,
            isAutorepeat: false,
            operatingMode: .asr,
            config: f14Config,
            state: state
        )
        try expectEqual(down.action, .triggerDown)
        state = down.nextState

        // F14 不会把 .flagsChanged 误判为释放
        let bogusFlags = RemoteTriggerMatcher.classify(
            eventType: .flagsChanged,
            keyCode: 107,
            rawFlags: 0,
            eventSourceUserData: 0,
            isAutorepeat: false,
            operatingMode: .asr,
            config: f14Config,
            state: state
        )
        try expectEqual(bogusFlags.action, .passThrough)
        try expectEqual(bogusFlags.nextState.isDown, true)

        // 正常松开 F14
        let up = RemoteTriggerMatcher.classify(
            eventType: .keyUp,
            keyCode: 107,
            rawFlags: 0,
            eventSourceUserData: 0,
            isAutorepeat: false,
            operatingMode: .asr,
            config: f14Config,
            state: state
        )
        try expectEqual(up.action, .triggerUp)
        try expectEqual(up.nextState.isDown, false)
    }

    runTest("微信中继模式下远程触发键不拦截") {
        let r = RemoteTriggerMatcher.classify(
            eventType: .flagsChanged,
            keyCode: 61,
            rawFlags: CGEventFlags.maskAlternate.rawValue,
            eventSourceUserData: sayAllMarker,
            isAutorepeat: false,
            operatingMode: .wechatRelay,
            config: rightOptConfig,
            state: RemoteTriggerSessionState()
        )
        try expectEqual(r.action, .passThrough)
    }

    runTest("修饰键侧位语义：按住左 Option 时松开右 Option 准确释放，且兼容仅带 .maskAlternate 的 SayAll 合成事件 (F4)") {
        let noMarkerRightOpt = RemoteTriggerConfig(
            enabled: true,
            key: .rightOption,
            requireSyntheticMarker: false,
            eventUserData: sayAllMarker
        )
        var state = RemoteTriggerSessionState()

        // 左 Option + 右 Option 同时按下
        let bothAltDown = CGEventFlags.maskAlternate.rawValue | UInt64(NX_DEVICELALTKEYMASK) | UInt64(NX_DEVICERALTKEYMASK)
        let d = RemoteTriggerMatcher.classify(
            eventType: .flagsChanged,
            keyCode: 61,
            rawFlags: bothAltDown,
            eventSourceUserData: 0,
            isAutorepeat: false,
            operatingMode: .asr,
            config: noMarkerRightOpt,
            state: state
        )
        try expectEqual(d.action, .triggerDown)
        try expectEqual(d.nextState.isDown, true)
        state = d.nextState

        // 松开右 Option，但左 Option 仍按住（maskAlternate 仍置位，仅 NX_DEVICELALTKEYMASK 存在）
        let leftAltOnly = CGEventFlags.maskAlternate.rawValue | UInt64(NX_DEVICELALTKEYMASK)
        let u = RemoteTriggerMatcher.classify(
            eventType: .flagsChanged,
            keyCode: 61,
            rawFlags: leftAltOnly,
            eventSourceUserData: 0,
            isAutorepeat: false,
            operatingMode: .asr,
            config: noMarkerRightOpt,
            state: state
        )
        try expectEqual(u.action, .triggerUp)
        try expectEqual(u.nextState.isDown, false)

        // 右 Command 在左 Command 按住时松开同样准确释放
        let rightCmdCfg = RemoteTriggerConfig(
            enabled: true,
            key: .rightCommand,
            requireSyntheticMarker: false,
            eventUserData: sayAllMarker
        )
        let bothCmdDown = CGEventFlags.maskCommand.rawValue | UInt64(NX_DEVICELCMDKEYMASK) | UInt64(NX_DEVICERCMDKEYMASK)
        let cd = RemoteTriggerMatcher.classify(
            eventType: .flagsChanged,
            keyCode: 54,
            rawFlags: bothCmdDown,
            eventSourceUserData: 0,
            isAutorepeat: false,
            operatingMode: .asr,
            config: rightCmdCfg,
            state: RemoteTriggerSessionState()
        )
        try expectEqual(cd.action, .triggerDown)
        let leftCmdOnly = CGEventFlags.maskCommand.rawValue | UInt64(NX_DEVICELCMDKEYMASK)
        let cu = RemoteTriggerMatcher.classify(
            eventType: .flagsChanged,
            keyCode: 54,
            rawFlags: leftCmdOnly,
            eventSourceUserData: 0,
            isAutorepeat: false,
            operatingMode: .asr,
            config: rightCmdCfg,
            state: cd.nextState
        )
        try expectEqual(cu.action, .triggerUp)
        try expectEqual(cu.nextState.isDown, false)

        // SayAll 合成事件仅带通用 .maskAlternate（无侧位 bit）仍正常按下与释放
        let synDown = RemoteTriggerMatcher.classify(
            eventType: .flagsChanged,
            keyCode: 61,
            rawFlags: CGEventFlags.maskAlternate.rawValue,
            eventSourceUserData: sayAllMarker,
            isAutorepeat: false,
            operatingMode: .asr,
            config: rightOptConfig,
            state: RemoteTriggerSessionState()
        )
        try expectEqual(synDown.action, .triggerDown)
        let synUp = RemoteTriggerMatcher.classify(
            eventType: .flagsChanged,
            keyCode: 61,
            rawFlags: 0,
            eventSourceUserData: sayAllMarker,
            isAutorepeat: false,
            operatingMode: .asr,
            config: rightOptConfig,
            state: synDown.nextState
        )
        try expectEqual(synUp.action, .triggerUp)
        try expectEqual(synUp.nextState.isDown, false)
    }

    runTest("F13 远程触发键开启合成标记时拦截 SayAll F13，物理 F13 (userData == 0) 放行至本机听写 (F3)") {
        let f13StrictConfig = RemoteTriggerConfig(
            enabled: true,
            key: .f13,
            requireSyntheticMarker: true,
            eventUserData: sayAllMarker
        )

        // 物理键盘 F13（userData == 0）放行，交给后续本机 kVK_F13 分支处理
        let physDown = RemoteTriggerMatcher.classify(
            eventType: .keyDown,
            keyCode: 105,
            rawFlags: 0,
            eventSourceUserData: 0,
            isAutorepeat: false,
            operatingMode: .asr,
            config: f13StrictConfig,
            state: RemoteTriggerSessionState()
        )
        try expectEqual(physDown.action, .passThrough)

        // SayAll 合成 F13（userData == 0x5849414F）命中远程触发
        let remoteDown = RemoteTriggerMatcher.classify(
            eventType: .keyDown,
            keyCode: 105,
            rawFlags: 0,
            eventSourceUserData: sayAllMarker,
            isAutorepeat: false,
            operatingMode: .asr,
            config: f13StrictConfig,
            state: RemoteTriggerSessionState()
        )
        try expectEqual(remoteDown.action, .triggerDown)
        try expectEqual(remoteDown.nextState.isDown, true)

        // 远程 F13 按住期间，物理 F13 仍放行不干扰
        let physWhileHeld = RemoteTriggerMatcher.classify(
            eventType: .keyUp,
            keyCode: 105,
            rawFlags: 0,
            eventSourceUserData: 0,
            isAutorepeat: false,
            operatingMode: .asr,
            config: f13StrictConfig,
            state: remoteDown.nextState
        )
        try expectEqual(physWhileHeld.action, .passThrough)
        try expectEqual(physWhileHeld.nextState.isDown, true)

        // SayAll 合成 F13 松开正常结束
        let remoteUp = RemoteTriggerMatcher.classify(
            eventType: .keyUp,
            keyCode: 105,
            rawFlags: 0,
            eventSourceUserData: sayAllMarker,
            isAutorepeat: false,
            operatingMode: .asr,
            config: f13StrictConfig,
            state: remoteDown.nextState
        )
        try expectEqual(remoteUp.action, .triggerUp)
        try expectEqual(remoteUp.nextState.isDown, false)
    }

    runTest("F13 即使配置 requireSyntheticMarker == false 仍强制校验合成标记，绝不劫持物理 Mac 麦克风键 (F3)") {
        let f13UncheckedConfig = RemoteTriggerConfig(
            enabled: true,
            key: .f13,
            requireSyntheticMarker: false,
            eventUserData: sayAllMarker
        )

        // 空闲态：物理 F13 (userData == 0) 必须放行给本机听写
        let physIdleDown = RemoteTriggerMatcher.classify(
            eventType: .keyDown,
            keyCode: 105,
            rawFlags: 0,
            eventSourceUserData: 0,
            isAutorepeat: false,
            operatingMode: .asr,
            config: f13UncheckedConfig,
            state: RemoteTriggerSessionState()
        )
        try expectEqual(physIdleDown.action, .passThrough)
        try expectEqual(physIdleDown.nextState.isDown, false)

        // 合成 F13 (userData == 0x5849414F) 正常按下并记录强制标记态
        let synDown = RemoteTriggerMatcher.classify(
            eventType: .keyDown,
            keyCode: 105,
            rawFlags: 0,
            eventSourceUserData: sayAllMarker,
            isAutorepeat: false,
            operatingMode: .asr,
            config: f13UncheckedConfig,
            state: RemoteTriggerSessionState()
        )
        try expectEqual(synDown.action, .triggerDown)
        try expectEqual(synDown.nextState.isDown, true)
        try expectEqual(synDown.nextState.requireSyntheticMarker, true)

        // 按住态（包括显式构造 requireSyntheticMarker=false 的 heldState）：物理 F13 (userData == 0) 依然放行不提前结束
        let syntheticHeldWithFalseFlag = RemoteTriggerSessionState(
            isDown: true,
            activeKey: .f13,
            requireSyntheticMarker: false,
            eventUserData: sayAllMarker
        )
        let physHeldUp = RemoteTriggerMatcher.classify(
            eventType: .keyUp,
            keyCode: 105,
            rawFlags: 0,
            eventSourceUserData: 0,
            isAutorepeat: false,
            operatingMode: .asr,
            config: f13UncheckedConfig,
            state: syntheticHeldWithFalseFlag
        )
        try expectEqual(physHeldUp.action, .passThrough)
        try expectEqual(physHeldUp.nextState.isDown, true)

        // 合成 F13 松开正常结束
        let synUp = RemoteTriggerMatcher.classify(
            eventType: .keyUp,
            keyCode: 105,
            rawFlags: 0,
            eventSourceUserData: sayAllMarker,
            isAutorepeat: false,
            operatingMode: .asr,
            config: f13UncheckedConfig,
            state: synDown.nextState
        )
        try expectEqual(synUp.action, .triggerUp)
        try expectEqual(synUp.nextState.isDown, false)
    }
}

// MARK: - 4. PTT Policy, Tail-Drain & HUD Hint Tests

private func testPTTAndHUD() {
    print("==> [4/7] 远程麦 PTT 策略、尾音缓冲取消与 HUD 文案")

    runTest("严格 PTT：短于键盘 holdThreshold (350ms) 仍直接结束并进入尾音缓冲，绝不进入免提") {
        let decision = RemotePTTPolicy.evaluateRemoteRelease(
            currentState: .recordingPendingHold,
            activeSource: .remoteMic,
            isDrainingTail: false,
            pressStartUptime: 100.0,
            releaseUptime: 100.30, // 0.30s >= 0.25s, < 0.35s holdThreshold
            minRecordingDurationSec: 0.25,
            tailDrainMs: 180
        )
        guard case .drainThenStop(let delayMs, let elapsedSec) = decision else {
            throw AssertionFailure(description: "expected .drainThenStop, got \(decision)")
        }
        try expectEqual(delayMs, 180)
        try expect(abs(elapsedSec - 0.30) < 1e-9, "elapsedSec=\(elapsedSec)")
    }

    runTest("防误触：按住不足 0.25s 在尾音缓冲之前直接丢弃") {
        let decision = RemotePTTPolicy.evaluateRemoteRelease(
            currentState: .recordingPendingHold,
            activeSource: .remoteMic,
            isDrainingTail: false,
            pressStartUptime: 100.0,
            releaseUptime: 100.12, // 0.12s < 0.25s（即使加 180ms 尾音超过 0.25s 也必须先丢弃）
            minRecordingDurationSec: 0.25,
            tailDrainMs: 180
        )
        guard case .discardTooShort(let elapsedSec) = decision else {
            throw AssertionFailure(description: "expected .discardTooShort, got \(decision)")
        }
        try expect(abs(elapsedSec - 0.12) < 1e-9, "elapsedSec=\(elapsedSec)")
    }

    runTest("tailDrainMs == 0 时立即停录；缓冲中重复松开或跨来源事件被安全忽略") {
        let immediate = RemotePTTPolicy.evaluateRemoteRelease(
            currentState: .recordingPendingHold,
            activeSource: .remoteMic,
            isDrainingTail: false,
            pressStartUptime: 10.0,
            releaseUptime: 11.0,
            minRecordingDurationSec: 0.25,
            tailDrainMs: 0
        )
        try expectEqual(immediate, .stopImmediately(elapsedSec: 1.0))

        let dupDrain = RemotePTTPolicy.evaluateRemoteRelease(
            currentState: .recordingPendingHold,
            activeSource: .remoteMic,
            isDrainingTail: true,
            pressStartUptime: 10.0,
            releaseUptime: 11.1,
            minRecordingDurationSec: 0.25,
            tailDrainMs: 180
        )
        try expectEqual(dupDrain, .ignore)

        let wrongSource = RemotePTTPolicy.evaluateRemoteRelease(
            currentState: .recordingPendingHold,
            activeSource: .keyboard,
            isDrainingTail: false,
            pressStartUptime: 10.0,
            releaseUptime: 11.0,
            minRecordingDurationSec: 0.25,
            tailDrainMs: 180
        )
        try expectEqual(wrongSource, .ignore)

        try expectEqual(
            RemotePTTPolicy.canStartSession(currentState: .recordingPendingHold, activeSource: .keyboard, incomingSource: .remoteMic),
            false
        )
        try expectEqual(
            RemotePTTPolicy.canStartSession(currentState: .idle, activeSource: nil, incomingSource: .remoteMic),
            true
        )
    }

    runTest("尾音缓冲 DispatchWorkItem 正常触发与 Esc 取消中止") {
        var normalFired = false
        let normalWork = DispatchWorkItem { normalFired = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(40), execute: normalWork)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.10))
        try expect(normalFired, "未取消的尾音缓冲应在到期后执行")

        var cancelledFired = false
        let cancelledWork = DispatchWorkItem { cancelledFired = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(40), execute: cancelledWork)
        cancelledWork.cancel()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.10))
        try expect(!cancelledFired, "Esc 取消后尾音缓冲工作项绝不应触发转写")
    }

    runTest("RecordingHUD 提示文案：远程麦显示设备标识，本机键盘保持原样") {
        let remoteIdle = RecordingHUD.makeRecordingHint(
            sourceBadge: "MiRemoteV 2ch",
            providerLabel: nil,
            handsFree: false,
            hasLiveTranscript: false
        )
        try expectEqual(remoteIdle, "MiRemoteV 2ch · 松开上屏 · Esc 取消")

        let remoteLive = RecordingHUD.makeRecordingHint(
            sourceBadge: "MiRemoteV 2ch",
            providerLabel: "doubao",
            handsFree: false,
            hasLiveTranscript: true
        )
        try expectEqual(remoteLive, "MiRemoteV 2ch · doubao · 松开上屏 · Esc")

        let kbHold = RecordingHUD.makeRecordingHint(
            sourceBadge: nil,
            providerLabel: nil,
            handsFree: false,
            hasLiveTranscript: false
        )
        try expectEqual(kbHold, "松开结束 · Esc 取消")

        let kbHandsFree = RecordingHUD.makeRecordingHint(
            sourceBadge: nil,
            providerLabel: nil,
            handsFree: true,
            hasLiveTranscript: false
        )
        try expectEqual(kbHandsFree, "免提中 · 再按结束 · Esc 取消")
    }
}

// MARK: - 5. ATVV Codec & Protocol State Machine Tests

private func testATVVCodec() {
    print("==> [5/7] ATVV 协议解析、IMA-ADPCM 解码、升采样与异常包容错")

    runTest("ATVV 标准 GATT UUID 与控制命令字节序列正确") {
        try expectEqual(ATVVProtocolStateMachine.serviceUUID, "AB5E0001-5A21-4F05-BC7D-AF01F617B664")
        try expectEqual(ATVVProtocolStateMachine.txUUID, "AB5E0002-5A21-4F05-BC7D-AF01F617B664")
        try expectEqual(ATVVProtocolStateMachine.rxUUID, "AB5E0003-5A21-4F05-BC7D-AF01F617B664")
        try expectEqual(ATVVProtocolStateMachine.controlUUID, "AB5E0004-5A21-4F05-BC7D-AF01F617B664")

        let sm = ATVVProtocolStateMachine()
        try expectEqual([UInt8](sm.getCapabilitiesCommand), [0x0A, 0x01, 0x00, 0x00, 0x03, 0x03])

        // 未协商 capabilities 前调用 micOpenCommand 应抛出 capabilitiesNotNegotiated
        var threwNotNegotiated = false
        do {
            _ = try sm.micOpenCommand()
        } catch let err as ATVVProtocolError {
            threwNotNegotiated = (err == .capabilitiesNotNegotiated)
        }
        try expect(threwNotNegotiated, "未协商前应抛出 capabilitiesNotNegotiated")
    }

    runTest("IMA-ADPCM 高低半字节顺序、predictor/stepIndex 钳位与 8k->16k 线性升采样") {
        var dec = IMAADPCMDecoder(predictor: 0, stepIndex: 0)
        // Byte 0x7F: high nibble = 0x7 (+step + step/2 + step/4 + step/8), low nibble = 0xF (sign=1, mag=7)
        // step[0]=7: diff = 7/8 + 7 + 3 + 1 = 0 + 7 + 3 + 1 = 11 -> pred = +11, stepIndex = 0 + 8 = 8
        // step[8]=16: diff = 2 + 16 + 8 + 4 = 30 -> pred = 11 - 30 = -19, stepIndex = 8 + 8 = 16
        let samples = dec.decode(nibbles: [0x7F])
        try expectEqual(samples, [11, -19])
        try expectEqual(dec.stepIndex, 16)

        // 极限钳位测试：predictor 绝不溢出 Int16，stepIndex 始终限制在 0...88
        var clampDec = IMAADPCMDecoder(predictor: Int16.max, stepIndex: 200)
        try expectEqual(clampDec.stepIndex, 88)
        let clampedPos = clampDec.decode(nibbles: [0x77, 0x77])
        try expect(clampedPos.allSatisfy { $0 == Int16.max }, "正向溢出应钳位至 Int16.max")
        try expectEqual(clampDec.stepIndex, 88)

        clampDec.reset(predictor: Int16.min, stepIndex: 88)
        let clampedNeg = clampDec.decode(nibbles: [0xFF, 0xFF])
        try expect(clampedNeg.allSatisfy { $0 == Int16.min }, "负向溢出应钳位至 Int16.min")
        try expectEqual(clampDec.stepIndex, 88)

        // 8kHz -> 16kHz 线性升采样
        let up = IMAADPCMDecoder.upsample8kTo16k([100, 300, -100])
        try expectEqual(up, [100, 200, 300, 100, -100, -100])

        var prev: Int16? = nil
        let upStream1 = IMAADPCMDecoder.upsample8kTo16kStreaming([100, 300], previousSample: &prev)
        let upStream2 = IMAADPCMDecoder.upsample8kTo16kStreaming([500], previousSample: &prev)
        try expectEqual(upStream1, [100, 100, 200, 300])
        try expectEqual(upStream2, [400, 500])

        // Little-endian PCM16 编码与归一化 RMS 电平
        let pcmData = IMAADPCMDecoder.pcm16LittleEndianData(from: [0x0102, -1])
        try expectEqual([UInt8](pcmData), [0x02, 0x01, 0xFF, 0xFF])
        try expectEqual(IMAADPCMDecoder.normalizedRMSLevel(from: [0, 0, 0, 0]), 0.0)
        let loudLevel = IMAADPCMDecoder.normalizedRMSLevel(from: [16000, -16000, 16000, -16000])
        try expect(loudLevel > 0.7 && loudLevel <= 1.0, "loudLevel=\(loudLevel)")

        // 高 stepIndex (61, 70, 87) 标准 IMA-ADPCM 步长表精确校验（防止高音量语音失真漂移）
        var hi61 = IMAADPCMDecoder(predictor: 0, stepIndex: 61)
        // step[61]=2499, nibble 0x4 => diff = 2499 + (2499>>3) = 2811, next idx=63 (step[63]=3024), nibble 0x0 => +378 = 3189
        let s61 = hi61.decode(nibbles: [0x40])
        try expectEqual(s61, [2811, 3189])
        try expectEqual(hi61.stepIndex, 62)

        var hi70 = IMAADPCMDecoder(predictor: 0, stepIndex: 70)
        // step[70]=5894, nibble 0x4 => diff = 5894 + 736 = 6630, next idx=72 (step[72]=7132), nibble 0x0 => +891 = 7521
        let s70 = hi70.decode(nibbles: [0x40])
        try expectEqual(s70, [6630, 7521])

        var hi87 = IMAADPCMDecoder(predictor: -20000, stepIndex: 87)
        // step[87]=29794, nibble 0x4 => diff = 29794 + 3724 = 33518 => -20000 + 33518 = 13518, next idx=88 (step[88]=32767)
        // low nibble 0x8 (sign=1, mag=0) => diff = 32767>>3 = 4095 => 13518 - 4095 = 9423
        let s87 = hi87.decode(nibbles: [0x48])
        try expectEqual(s87, [13518, 9423])
        try expectEqual(hi87.stepIndex, 87)
    }

    runTest("ATVV v0.4 控制解析、134 字节整帧与 BLE MTU 分片重组解码") {
        let sm = ATVVProtocolStateMachine()
        // v0.4 CAPS_RESP: 0x0B, ver=0x0004, reserved=0x00, codecs=0x03 (8k+16k), frameSize=134 (0x0086), reserved=0x0014
        let capsData = Data([0x0B, 0x00, 0x04, 0x00, 0x03, 0x00, 0x86, 0x00, 0x14])
        guard case .capabilities(let caps) = sm.parseControl(capsData) else {
            throw AssertionFailure(description: "v0.4 CAPS_RESP 解析失败")
        }
        try expectEqual(caps.version, .v04)
        try expectEqual(caps.selectedCodec, .adpcm16k)
        try expectEqual(caps.frameSize, 134)

        try sm.acceptCapabilities(caps)
        try expectEqual([UInt8](try sm.micOpenCommand()), [0x0C, 0x00, 0x02])
        try expectEqual([UInt8](try sm.micCloseCommand(streamID: 0)), [0x0D])
        try expectEqual(sm.parseControl(Data([0x08])), .startSearch)
        try expectEqual(sm.parseControl(Data([0x04, 0x01])), .audioStart(reason: 0x01, codec: .adpcm16k, streamID: 0))
        try expectEqual(sm.parseControl(Data([0x00, 0x02])), .audioStop(reason: 0x02))

        sm.beginAudioStream(codec: .adpcm16k)

        // 构造标准 134 字节 v0.4 帧：seq=0x0005, id=0x00, predictor=0x0064 (100), stepIndex=10, 128 字节 ADPCM payload
        var frame = Data([0x00, 0x05, 0x00, 0x00, 0x64, 0x0A])
        frame.append(Data(repeating: 0x12, count: 128))
        try expectEqual(frame.count, 134)

        let fullDecoded = sm.decodeAudioPacket(frame)
        try expectEqual(fullDecoded.count, 257) // 1 header predictor + 128 * 2 nibbles
        try expectEqual(fullDecoded[0], 100)
        try expectEqual(sm.lastSequence, 5)

        // 模拟 20 字节 BLE MTU 分片（6*20 + 14 = 134）
        var frame2 = Data([0x00, 0x06, 0x00, 0xFF, 0x9C, 0x08]) // predictor = -100
        frame2.append(Data(repeating: 0x34, count: 128))
        var assembled: [Int16] = []
        var offset = 0
        while offset < frame2.count {
            let end = min(offset + 20, frame2.count)
            assembled.append(contentsOf: sm.decodeAudioPacket(frame2.subdata(in: offset..<end)))
            offset = end
        }
        try expectEqual(assembled.count, 257)
        try expectEqual(assembled[0], -100)
        try expectEqual(sm.lastSequence, 6)
    }

    runTest("ATVV v1.0 控制解析（含小米字节序兼容）、AUDIO_SYNC 与异常截断包弹性恢复") {
        let sm = ATVVProtocolStateMachine()
        // v1.0 CAPS_RESP (含部分小米固件 codecs/interactionModel 互换字节序): 0x0B, ver=0x0100, byte3=0x00, byte4=0x01(8k), frameSize=120
        let swappedCapsData = Data([0x0B, 0x01, 0x00, 0x00, 0x01, 0x00, 0x78])
        guard case .capabilities(let caps) = sm.parseControl(swappedCapsData) else {
            throw AssertionFailure(description: "v1.0 CAPS_RESP 解析失败")
        }
        try expectEqual(caps.version, .v10)
        try expectEqual(caps.selectedCodec, .adpcm8k)
        try expectEqual(caps.frameSize, 120)

        try sm.acceptCapabilities(caps)
        try expectEqual([UInt8](try sm.micOpenCommand()), [0x0C, 0x00])
        try expectEqual([UInt8](try sm.micCloseCommand(streamID: 3)), [0x0D, 0x03])

        // AUDIO_START v1.0: opcode=0x04, reason=0x00, codec=0x02(16k), streamID=0x03
        try expectEqual(
            sm.parseControl(Data([0x04, 0x00, 0x02, 0x03])),
            .audioStart(reason: 0x00, codec: .adpcm16k, streamID: 0x03)
        )

        // AUDIO_SYNC: opcode=0x0A, codec=0x02, seq=0x0010, predictor=-500 (0xFE0C), stepIndex=12
        let syncData = Data([0x0A, 0x02, 0x00, 0x10, 0xFE, 0x0C, 0x0C])
        guard case .audioSync(let syncCodec, let seq, let pred, let stepIdx) = sm.parseControl(syncData) else {
            throw AssertionFailure(description: "AUDIO_SYNC 解析失败")
        }
        try expectEqual(syncCodec, .adpcm16k)
        try expectEqual(seq, 16)
        try expectEqual(pred, -500)
        try expectEqual(stepIdx, 12)

        // 先于 AUDIO_START 到达的 AUDIO_SYNC 应被保留
        sm.prepareForAudioStream()
        sm.applyAudioSync(codec: syncCodec, sequence: seq, predictor: pred, stepIndex: stepIdx)
        sm.beginAudioStream(codec: syncCodec)
        let v10Samples = sm.decodeAudioPacket(Data([0x00, 0x80]))
        try expectEqual(v10Samples.count, 4)
        try expectEqual(sm.lastSequence, 16)

        // 畸形/空/截断控制包与音频包绝不崩溃
        try expectEqual(sm.parseControl(Data()), .unknown(Data()))
        try expectEqual(sm.parseControl(Data([0x0A, 0x02, 0x00])), .unknown(Data([0x0A, 0x02, 0x00])))
        try expectEqual(sm.parseControl(Data([0x0B, 0x99, 0x99])), .unknown(Data([0x0B, 0x99, 0x99])))
        try expectEqual(sm.parseControl(Data([0x0C, 0x01, 0x02])), .micOpenError(0x0102))
        try expectEqual(sm.decodeAudioPacket(Data()), [])

        // v0.4 错位碎片后收到完整 134 字节帧可干净重同步
        let v04SM = ATVVProtocolStateMachine()
        try v04SM.acceptCapabilities(ATVVCapabilities(version: .v04, codecs: 0x02, interactionModel: 0, frameSize: 134))
        v04SM.beginAudioStream(codec: .adpcm16k)
        try expectEqual(v04SM.decodeAudioPacket(Data(repeating: 0xAA, count: 50)), [])
        try expectEqual(v04SM.decodeAudioPacket(Data(repeating: 0xBB, count: 100)), []) // >134 丢弃重同步
        var validFrame = Data([0x00, 0x09, 0x00, 0x00, 0x20, 0x05])
        validFrame.append(Data(repeating: 0x11, count: 128))
        let recovered = v04SM.decodeAudioPacket(validFrame)
        try expectEqual(recovered.count, 257)
        try expectEqual(recovered[0], 0x20)
        try expectEqual(v04SM.lastSequence, 9)
    }
}

// MARK: - 6. Xiaomi Remote HID Isolation & Policy Tests

private final class MockHIDServiceBackend: HIDServiceBackend {
    var devices: [HIDDeviceSnapshot]
    var writeLog: [(registryID: UInt64, mappings: [KeyMapping])] = []

    init(devices: [HIDDeviceSnapshot]) {
        self.devices = devices
    }

    func enumerateTargetDevices() -> Result<[HIDDeviceSnapshot], Error> {
        return .success(devices)
    }

    func setMappings(forRegistryID registryID: UInt64, mappings: [KeyMapping]) -> Result<Void, Error> {
        writeLog.append((registryID, mappings))
        if let idx = devices.firstIndex(where: { $0.registryID == registryID }) {
            let old = devices[idx]
            devices[idx] = HIDDeviceSnapshot(
                registryID: old.registryID,
                vendorID: old.vendorID,
                productID: old.productID,
                productName: old.productName,
                mappingsResult: .success(mappings)
            )
        }
        return .success(())
    }

    func mappings(forRegistryID registryID: UInt64) -> [KeyMapping] {
        guard let dev = devices.first(where: { $0.registryID == registryID }),
              case .success(let list) = dev.mappingsResult else {
            return []
        }
        return list
    }
}

private func testXiaomiRemoteHIDPolicyAndIsolation() {
    print("==> [6/7] 小米遥控器 HID 设备隔离、按键屏蔽策略与精准还原")

    runTest("设备 VID/PID 严格隔离与 RC001/RC003 按键 Usage 分类") {
        try expectEqual(XiaomiRemoteHIDPolicy.isTargetDevice(vendorID: 0x2717, productID: 0x32B8), true)
        try expectEqual(XiaomiRemoteHIDPolicy.isTargetDevice(vendorID: 0x05AC, productID: 0x0342), false) // Apple 内置键盘
        try expectEqual(XiaomiRemoteHIDPolicy.isTargetDevice(vendorID: 0x2717, productID: 0x9999), false)

        try expectEqual(XiaomiRemoteHIDPolicy.button(forUsagePage: 0x07, usage: 0x66), .power)
        try expectEqual(XiaomiRemoteHIDPolicy.button(forUsagePage: 0x07, usage: 0xF1), .back)
        try expectEqual(XiaomiRemoteHIDPolicy.button(forUsagePage: 0x0C, usage: 0x0224), .back)
        try expectEqual(XiaomiRemoteHIDPolicy.button(forUsagePage: 0x07, usage: 0x4A), .home)
        try expectEqual(XiaomiRemoteHIDPolicy.button(forUsagePage: 0x0C, usage: 0x0223), .home)
        try expectEqual(XiaomiRemoteHIDPolicy.button(forUsagePage: 0x07, usage: 0x35), .tv)
        try expectEqual(XiaomiRemoteHIDPolicy.button(forUsagePage: 0x07, usage: 0x65), .menu)
        try expectEqual(XiaomiRemoteHIDPolicy.button(forUsagePage: 0x07, usage: 0x04), nil) // 普通 A 键
    }

    runTest("策略计算：关闭直连不屏蔽；开启直连始终屏蔽 F5 与 Power；关闭/禁用项不误屏蔽") {
        let disabledCfg = XiaomiRemoteHIDConfig(directBLEEnabled: false, keyMappingEnabled: true)
        try expectEqual(XiaomiRemoteHIDPolicy.desiredNeutralizedUsages(for: disabledCfg), [])

        let bleOnlyCfg = XiaomiRemoteHIDConfig(directBLEEnabled: true, keyMappingEnabled: false)
        try expectEqual(
            XiaomiRemoteHIDPolicy.desiredNeutralizedUsages(for: bleOnlyCfg),
            [XiaomiRemoteHIDPolicy.voiceUsage, XiaomiRemoteHIDPolicy.powerUsage]
        )

        let partialCfg = XiaomiRemoteHIDConfig(
            directBLEEnabled: true,
            keyMappingEnabled: true,
            powerAction: .disabled,       // 即使 Power 动作关闭，仍必须屏蔽防休眠
            backAction: .deleteBackward,
            homeAction: .disabled,        // Home 关闭则不屏蔽
            tvAction: .appSwitcher,
            menuAction: .disabled
        )
        let partialDesired = Set(XiaomiRemoteHIDPolicy.desiredNeutralizedUsages(for: partialCfg))
        try expect(partialDesired.contains(0x70000003E), "必须屏蔽语音 F5")
        try expect(partialDesired.contains(0x700000066), "必须屏蔽 Power 防休眠")
        try expect(partialDesired.contains(0x7000000F1), "必须屏蔽 Back (Keyboard)")
        try expect(partialDesired.contains(0xC00000224), "必须屏蔽 AC Back (Consumer)")
        try expect(partialDesired.contains(0x700000035), "必须屏蔽 TV")
        try expect(!partialDesired.contains(0x70000004A), "Home 设为 disabled 不应屏蔽")
        try expect(!partialDesired.contains(0xC00000223), "AC Home 设为 disabled 不应屏蔽")
        try expect(!partialDesired.contains(0x700000065), "Menu 设为 disabled 不应屏蔽")
    }

    runTest("XiaomiRemoteHIDMapper 绝不触碰 Mac 内置键盘，且退出时 100% 精准还原小米遥控器原映射") {
        let macKeyboardID: UInt64 = 0x1001
        let xiaomiRemoteID: UInt64 = 0x2002
        let existingUnrelated = KeyMapping(src: 0x700000039, dst: 0x7000000E0) // Caps -> Ctrl
        let existingPowerCustom = KeyMapping(src: 0x700000066, dst: 0x70000006F)

        let mockBackend = MockHIDServiceBackend(devices: [
            HIDDeviceSnapshot(
                registryID: macKeyboardID,
                vendorID: 0x05AC,
                productID: 0x0342,
                productName: "Apple Internal Keyboard",
                mappingsResult: .success([existingUnrelated])
            ),
            HIDDeviceSnapshot(
                registryID: xiaomiRemoteID,
                vendorID: 0x2717,
                productID: 0x32B8,
                productName: "小米蓝牙语音遥控器",
                mappingsResult: .success([existingUnrelated, existingPowerCustom])
            )
        ])

        let mapper = XiaomiRemoteHIDMapper(backend: mockBackend)
        let cfg = XiaomiRemoteHIDConfig(
            directBLEEnabled: true,
            keyMappingEnabled: true,
            powerAction: .escape,
            backAction: .deleteBackward,
            homeAction: .disabled,
            tvAction: .disabled,
            menuAction: .disabled
        )
        try expectEqual(mapper.applyConfigSyncForTesting(cfg), true)

        // Mac 内置键盘绝不能有任何写入
        try expect(mockBackend.writeLog.allSatisfy { $0.registryID == xiaomiRemoteID }, "严禁写入非小米设备")
        try expectEqual(mockBackend.mappings(forRegistryID: macKeyboardID), [existingUnrelated])

        // 小米遥控器保留既有无关规则，同时屏蔽 Voice/Power/Back
        let appliedXiaomi = mockBackend.mappings(forRegistryID: xiaomiRemoteID)
        try expect(appliedXiaomi.contains(existingUnrelated), "应保留既有无关规则")
        try expect(appliedXiaomi.contains(KeyMapping(src: 0x70000003E, dst: 0)))
        try expect(appliedXiaomi.contains(KeyMapping(src: 0x700000066, dst: 0)))
        try expect(appliedXiaomi.contains(KeyMapping(src: 0x7000000F1, dst: 0)))
        try expect(appliedXiaomi.contains(KeyMapping(src: 0xC00000224, dst: 0)))

        // 禁用 Back 后，仅还原 Back，其他屏蔽保持生效
        let updatedCfg = XiaomiRemoteHIDConfig(
            directBLEEnabled: true,
            keyMappingEnabled: true,
            powerAction: .escape,
            backAction: .disabled,
            homeAction: .disabled,
            tvAction: .disabled,
            menuAction: .disabled
        )
        try expectEqual(mapper.applyConfigSyncForTesting(updatedCfg), true)
        let afterBackDisabled = mockBackend.mappings(forRegistryID: xiaomiRemoteID)
        try expect(!afterBackDisabled.contains { $0.src == 0x7000000F1 })
        try expect(!afterBackDisabled.contains { $0.src == 0xC00000224 })
        try expect(afterBackDisabled.contains(KeyMapping(src: 0x70000003E, dst: 0)))

        // 退出/关闭直连：精准还原既有 Power 自定义映射并移除全部 F5Relay 添加的 -> 0 规则
        try expectEqual(mapper.restoreAllMappingsSyncForTesting(), true)
        let restoredXiaomi = mockBackend.mappings(forRegistryID: xiaomiRemoteID)
        try expectEqual(Set(restoredXiaomi), Set([existingUnrelated, existingPowerCustom]))
        try expectEqual(mapper.trackedRegistryIDsForTesting(), [])
    }

    runTest("HIDMappingManager 通过通用插件设备谓词跳过已认领设备并释放其旧有麦克风映射所有权") {
        let macKeyboardID: UInt64 = 0x3001
        let xiaomiRemoteID: UInt64 = 0x3002
        let mockBackend = MockHIDServiceBackend(devices: [
            HIDDeviceSnapshot(
                registryID: macKeyboardID,
                vendorID: 0x05AC,
                productID: 0x0342,
                productName: "Apple Internal Keyboard",
                mappingsResult: .success([])
            ),
            HIDDeviceSnapshot(
                registryID: xiaomiRemoteID,
                vendorID: 0x2717,
                productID: 0x32B8,
                productName: "小米蓝牙语音遥控器",
                mappingsResult: .success([])
            )
        ])

        HIDMappingManager.resetForTesting(backend: mockBackend)
        defer { HIDMappingManager.resetForTesting() }

        // 先在无插件认领时应用：两台设备均获得 Mic->F13
        HIDMappingManager.shouldSkipDevicePredicate = nil
        try expectEqual(HIDMappingManager.applyMapping(), true)
        try expectEqual(mockBackend.mappings(forRegistryID: macKeyboardID), [KeyMapping(src: HIDMappingManager.micSrc, dst: HIDMappingManager.f13Dst)])
        try expectEqual(mockBackend.mappings(forRegistryID: xiaomiRemoteID), [KeyMapping(src: HIDMappingManager.micSrc, dst: HIDMappingManager.f13Dst)])

        // 启用通用认领谓词（认领 0x2717/0x32B8）：HIDMappingManager 释放小米遥控器上的 Mic->F13，但保留 Mac 键盘映射
        HIDMappingManager.shouldSkipDevicePredicate = { vid, pid in
            XiaomiRemoteHIDPolicy.isTargetDevice(vendorID: vid, productID: pid)
        }
        try expectEqual(HIDMappingManager.applyMapping(), true)
        try expectEqual(mockBackend.mappings(forRegistryID: macKeyboardID), [KeyMapping(src: HIDMappingManager.micSrc, dst: HIDMappingManager.f13Dst)])
        try expectEqual(mockBackend.mappings(forRegistryID: xiaomiRemoteID), [])
        try expect(HIDMappingManager.ownershipSnapshotForTesting()[xiaomiRemoteID] == nil, "应移除已认领设备所有权记录")
    }

    runTest("共享串行队列有序切换：false->true 先释放再屏蔽，true->false 先还原再接管，零竞态零残留") {
        let macKeyboardID: UInt64 = 0x4001
        let xiaomiRemoteID: UInt64 = 0x4002
        let mockBackend = MockHIDServiceBackend(devices: [
            HIDDeviceSnapshot(
                registryID: macKeyboardID,
                vendorID: 0x05AC,
                productID: 0x0342,
                productName: "Apple Internal Keyboard",
                mappingsResult: .success([])
            ),
            HIDDeviceSnapshot(
                registryID: xiaomiRemoteID,
                vendorID: 0x2717,
                productID: 0x32B8,
                productName: "小米蓝牙语音遥控器",
                mappingsResult: .success([])
            )
        ])

        HIDMappingManager.resetForTesting(backend: mockBackend)
        defer { HIDMappingManager.resetForTesting() }
        let mapper = XiaomiRemoteHIDMapper(backend: mockBackend)

        // 1) 初始常规模式：两台设备均有 Mic->F13
        HIDMappingManager.shouldSkipDevicePredicate = nil
        try expectEqual(HIDMappingManager.applyMapping(), true)
        try expectEqual(mockBackend.mappings(forRegistryID: xiaomiRemoteID), [KeyMapping(src: HIDMappingManager.micSrc, dst: HIDMappingManager.f13Dst)])

        // 2) false -> true：严格先按谓词释放默认 HID，再由插件写入屏蔽映射
        HIDMappingManager.shouldSkipDevicePredicate = { vid, pid in
            XiaomiRemoteHIDPolicy.isTargetDevice(vendorID: vid, productID: pid)
        }
        try expectEqual(HIDMappingManager.releaseDevicesMatchingPredicateSyncInternal(), true)
        let enableCfg = XiaomiRemoteHIDConfig(directBLEEnabled: true, keyMappingEnabled: true)
        try expectEqual(mapper.applyConfigSyncForTesting(enableCfg), true)

        let duringDirect = mockBackend.mappings(forRegistryID: xiaomiRemoteID)
        try expect(!duringDirect.contains { $0.src == HIDMappingManager.micSrc }, "不应残留 Mic->F13")
        try expect(duringDirect.contains(KeyMapping(src: XiaomiRemoteHIDPolicy.voiceUsage, dst: 0)))
        try expect(duringDirect.contains(KeyMapping(src: XiaomiRemoteHIDPolicy.powerUsage, dst: 0)))

        // 3) true -> false：严格先插件还原，再解除谓词并由 HIDMappingManager 重新接管
        let disableCfg = XiaomiRemoteHIDConfig(directBLEEnabled: false, keyMappingEnabled: true)
        try expectEqual(mapper.applyConfigSyncForTesting(disableCfg), true)
        HIDMappingManager.shouldSkipDevicePredicate = nil
        try expectEqual(HIDMappingManager.applyMapping(), true)

        let afterDisable = mockBackend.mappings(forRegistryID: xiaomiRemoteID)
        try expect(!afterDisable.contains { $0.dst == 0 }, "禁用插件后不应残留任何 ->0 规则")
        try expectEqual(afterDisable, [KeyMapping(src: HIDMappingManager.micSrc, dst: HIDMappingManager.f13Dst)])
        try expectEqual(mockBackend.mappings(forRegistryID: macKeyboardID), [KeyMapping(src: HIDMappingManager.micSrc, dst: HIDMappingManager.f13Dst)])
    }

    runTest("缺少输入监控权限时保留 Back/Home/TV/Menu 原生功能，权限变更时自动还原与恢复 (F5)") {
        let fullCfg = XiaomiRemoteHIDConfig(
            directBLEEnabled: true,
            keyMappingEnabled: true,
            powerAction: .escape,
            backAction: .deleteBackward,
            homeAction: .showDesktop,
            tvAction: .appSwitcher,
            menuAction: .rightClick
        )

        // 权限门控策略：仅 kIOHIDAccessTypeGranted 允许开启 IOHIDManager，.unknown/.denied 严格禁止；匹配回调非成功时降级
        try expectEqual(XiaomiRemoteHIDPolicy.inputMonitoringStatus(from: kIOHIDAccessTypeGranted), .granted)
        try expectEqual(XiaomiRemoteHIDPolicy.inputMonitoringStatus(from: kIOHIDAccessTypeUnknown), .notDetermined)
        try expectEqual(XiaomiRemoteHIDPolicy.inputMonitoringStatus(from: kIOHIDAccessTypeDenied), .denied)
        try expectEqual(XiaomiRemoteHIDPolicy.permissionActionKind(for: .granted), .none)
        try expectEqual(XiaomiRemoteHIDPolicy.permissionActionKind(for: .notDetermined), .requestSystemPrompt)
        try expectEqual(XiaomiRemoteHIDPolicy.permissionActionKind(for: .denied), .openSystemSettings)
        try expectEqual(XiaomiRemoteHIDPolicy.canEnableInputMonitoring(access: kIOHIDAccessTypeGranted), true)
        try expectEqual(XiaomiRemoteHIDPolicy.canEnableInputMonitoring(access: kIOHIDAccessTypeUnknown), false)
        try expectEqual(XiaomiRemoteHIDPolicy.canEnableInputMonitoring(access: kIOHIDAccessTypeDenied), false)
        try expectEqual(XiaomiRemoteHIDPolicy.shouldFallbackOnDeviceMatch(result: kIOReturnSuccess), false)
        try expectEqual(XiaomiRemoteHIDPolicy.shouldFallbackOnDeviceMatch(result: kIOReturnNotPermitted), true)

        // 纯策略：inputMonitoringAvailable == false 时仅屏蔽 Voice + Power，绝不屏蔽 Back/Home/TV/Menu；== true 时屏蔽全部已配置 5 键
        let deniedDesired = XiaomiRemoteHIDPolicy.desiredNeutralizedUsages(for: fullCfg, inputMonitoringAvailable: false)
        try expectEqual(deniedDesired, [XiaomiRemoteHIDPolicy.voiceUsage, XiaomiRemoteHIDPolicy.powerUsage])
        let grantedDesired = XiaomiRemoteHIDPolicy.desiredNeutralizedUsages(for: fullCfg, inputMonitoringAvailable: true)
        try expect(grantedDesired.contains(XiaomiRemoteHIDPolicy.voiceUsage))
        try expect(grantedDesired.contains(XiaomiRemoteHIDPolicy.powerUsage))
        try expect(grantedDesired.contains(0x7000000F1))
        try expect(grantedDesired.contains(0xC00000224))
        try expect(grantedDesired.contains(0x70000004A))
        try expect(grantedDesired.contains(0xC00000223))
        try expect(grantedDesired.contains(0x700000035))
        try expect(grantedDesired.contains(0x700000065))

        // 端到端状态迁移：true -> false 还原 Back/Home/TV/Menu（含原自定义规则），false -> true 重新接管
        let xiaomiRemoteID: UInt64 = 0x5002
        let existingBackCustom = KeyMapping(src: 0x7000000F1, dst: 0x700000029)
        let mockBackend = MockHIDServiceBackend(devices: [
            HIDDeviceSnapshot(
                registryID: xiaomiRemoteID,
                vendorID: 0x2717,
                productID: 0x32B8,
                productName: "小米蓝牙语音遥控器",
                mappingsResult: .success([existingBackCustom])
            )
        ])
        let mapper = XiaomiRemoteHIDMapper(backend: mockBackend)

        // 1) 初始有权限：5 键全部屏蔽
        try expectEqual(mapper.applyConfigSyncForTesting(fullCfg, inputMonitoringAvailable: true), true)
        let whenGranted = mockBackend.mappings(forRegistryID: xiaomiRemoteID)
        try expect(whenGranted.contains(KeyMapping(src: 0x7000000F1, dst: 0)))
        try expect(whenGranted.contains(KeyMapping(src: 0x70000004A, dst: 0)))
        try expect(whenGranted.contains(KeyMapping(src: 0x700000035, dst: 0)))
        try expect(whenGranted.contains(KeyMapping(src: 0x700000065, dst: 0)))

        // 2) 权限丢失/不可用：Back 精准恢复原自定义规则，Home/TV/Menu 移除 ->0，Voice/Power 保持防护
        try expectEqual(mapper.applyConfigSyncForTesting(fullCfg, inputMonitoringAvailable: false), true)
        let whenDenied = mockBackend.mappings(forRegistryID: xiaomiRemoteID)
        try expect(whenDenied.contains(existingBackCustom), "Back 应还原原有自定义映射")
        try expect(!whenDenied.contains { $0.src == 0xC00000224 && $0.dst == 0 }, "AC Back 不应被屏蔽")
        try expect(!whenDenied.contains { $0.src == 0x70000004A && $0.dst == 0 }, "Home 不应被屏蔽")
        try expect(!whenDenied.contains { $0.src == 0x700000035 && $0.dst == 0 }, "TV 不应被屏蔽")
        try expect(!whenDenied.contains { $0.src == 0x700000065 && $0.dst == 0 }, "Menu 不应被屏蔽")
        try expect(whenDenied.contains(KeyMapping(src: XiaomiRemoteHIDPolicy.voiceUsage, dst: 0)))
        try expect(whenDenied.contains(KeyMapping(src: XiaomiRemoteHIDPolicy.powerUsage, dst: 0)))

        // 3) 权限恢复：重新屏蔽 Back/Home/TV/Menu
        try expectEqual(mapper.applyConfigSyncForTesting(fullCfg, inputMonitoringAvailable: true), true)
        let whenRecovered = mockBackend.mappings(forRegistryID: xiaomiRemoteID)
        try expect(whenRecovered.contains(KeyMapping(src: 0x7000000F1, dst: 0)))
        try expect(whenRecovered.contains(KeyMapping(src: 0x70000004A, dst: 0)))
        try expect(whenRecovered.contains(KeyMapping(src: 0x700000035, dst: 0)))
        try expect(whenRecovered.contains(KeyMapping(src: 0x700000065, dst: 0)))
    }
}

// MARK: - 7. Plugin Registry, External Stream Buffer & Policy Tests

private final class MockInputPlugin: F5RelayInputPlugin {
    let descriptor: F5RelayPluginDescriptor
    var isActive: Bool = false
    var statusDisplayText: String = "未启用"
    var claimedVID: UInt32
    var claimedPID: UInt32
    var attachedHost: F5RelayPluginHost?
    var wakeCount = 0
    var healthTickCount = 0
    var reconnectCount = 0
    var shutdownCount = 0
    var stopReasons: [String] = []
    var syncedMasterFlags: [Bool] = []

    init(id: String, vid: UInt32, pid: UInt32) {
        self.descriptor = F5RelayPluginDescriptor(
            id: id,
            displayName: "Mock \(id)",
            summary: "Test plugin",
            requiredPermissions: ["蓝牙"]
        )
        self.claimedVID = vid
        self.claimedPID = pid
    }

    func attach(host: F5RelayPluginHost) { attachedHost = host }
    func syncConfig(_ snapshot: ASRConfigSnapshot, masterEnabled: Bool) {
        syncedMasterFlags.append(masterEnabled)
        isActive = masterEnabled && snapshot.xiaomiDirectBLEEnabled
        statusDisplayText = isActive ? "已连接" : "未启用"
    }
    func handleSystemWake() { wakeCount += 1 }
    func handleHealthTick() { healthTickCount += 1 }
    func handleReconnectRequest() { reconnectCount += 1 }
    func stopActiveStream(reason: String) { stopReasons.append(reason) }
    func shouldClaimHIDDevice(vendorID: UInt32, productID: UInt32) -> Bool {
        isActive && vendorID == claimedVID && productID == claimedPID
    }
    func statusMenuItems() -> [NSMenuItem] {
        guard isActive else { return [] }
        return [NSMenuItem(title: "Mock \(descriptor.id): \(statusDisplayText)", action: nil, keyEquivalent: "")]
    }
    func shutdown() {
        isActive = false
        shutdownCount += 1
    }
}

private final class MockPluginHost: F5RelayPluginHost {
    var isMasterEnabled: Bool = true
    var isDictationActive: Bool = false
    let sharedHIDQueue = DispatchQueue(label: "test.plugin.hidQueue")
    var startedStreams: [(String, String, Int)] = []
    var appendedChunks: [(String, Int)] = []
    var endedStreams: [(String, UInt8)] = []
    var failedStreams: [(String, String)] = []
    var cancelCount = 0
    var stateChangePluginIDs: [String] = []
    var persistedUUIDs: [(String, String)] = []
    var releaseHIDCount = 0

    func beginExternalAudioStream(pluginID: String, deviceName: String, sampleRate: Int) {
        startedStreams.append((pluginID, deviceName, sampleRate))
    }
    func appendExternalPCMChunk(pluginID: String, pcm16kMono: Data, level: Float) {
        appendedChunks.append((pluginID, pcm16kMono.count))
    }
    func endExternalAudioStream(pluginID: String, reason: UInt8) {
        endedStreams.append((pluginID, reason))
    }
    func failExternalAudioStream(pluginID: String, message: String) {
        failedStreams.append((pluginID, message))
    }
    func cancelActiveDictation() { cancelCount += 1 }
    func pluginStateDidChange(pluginID: String) { stateChangePluginIDs.append(pluginID) }
    func persistPluginPeripheralUUID(_ uuid: String, pluginID: String) { persistedUUIDs.append((uuid, pluginID)) }
    func releaseDefaultHIDForClaimedDevicesAsync() { releaseHIDCount += 1 }
}

private func testDirectBLEAudioBufferAndPolicy() {
    print("==> [7/7] 插件注册中心、ExternalAudioStreamBuffer 流式分片与会话策略")

    runTest("F5RelayPluginRegistry 注册、生命周期分发、HID 认领谓词与按需菜单项隔离") {
        let registry = F5RelayPluginRegistry()
        let host = MockPluginHost()
        let plugin = MockInputPlugin(id: "mock-ble", vid: 0x2717, pid: 0x32B8)

        registry.attachAll(host: host)
        registry.register(plugin)
        try expect(plugin.attachedHost === host, "晚注册的插件应自动 attach 至现有 host")
        try expectEqual(registry.plugins.count, 1)
        try expect(registry.plugin(id: "mock-ble") === plugin)

        // 未启用时：不认领 HID，不产出菜单项
        try expectEqual(registry.shouldSkipDefaultHIDMapping(vendorID: 0x2717, productID: 0x32B8), false)
        try expectEqual(registry.statusMenuItems().count, 0)

        // 启用后：认领指定 VID/PID，忽略 Mac 键盘，产出状态菜单项，并正确路由事件
        var cfg = ASRConfigSnapshot.defaults
        cfg.xiaomiDirectBLEEnabled = true
        registry.syncAllConfig(cfg, masterEnabled: true)
        try expectEqual(plugin.isActive, true)
        try expectEqual(registry.shouldSkipDefaultHIDMapping(vendorID: 0x2717, productID: 0x32B8), true)
        try expectEqual(registry.shouldSkipDefaultHIDMapping(vendorID: 0x05AC, productID: 0x0342), false)
        try expectEqual(registry.statusMenuItems().count, 1)

        registry.handleSystemWake()
        registry.handleHealthTick()
        registry.handleReconnectRequest(pluginID: "mock-ble")
        registry.stopActiveStream(pluginID: "mock-ble", reason: "test_stop")
        try expectEqual(plugin.wakeCount, 1)
        try expectEqual(plugin.healthTickCount, 1)
        try expectEqual(plugin.reconnectCount, 1)
        try expectEqual(plugin.stopReasons, ["test_stop"])

        // 退出清理
        registry.shutdownAll()
        try expectEqual(plugin.shutdownCount, 1)
        try expectEqual(plugin.isActive, false)
        try expectEqual(registry.shouldSkipDefaultHIDMapping(vendorID: 0x2717, productID: 0x32B8), false)
    }

    runTest("RemotePTTPolicy 会话互斥：外部插件直连与本机键盘/远程麦互不抢占") {
        let extSource = DictationTriggerSource.externalPlugin(pluginID: "xiaomi-remote")
        try expectEqual(
            RemotePTTPolicy.canStartSession(currentState: .idle, activeSource: nil, incomingSource: extSource),
            true
        )
        try expectEqual(
            RemotePTTPolicy.canStartSession(currentState: .recordingPendingHold, activeSource: .keyboard, incomingSource: extSource),
            false
        )
        try expectEqual(
            RemotePTTPolicy.canStartSession(currentState: .recordingPendingHold, activeSource: extSource, incomingSource: .remoteMic),
            false
        )
    }

    runTest("ExternalAudioStreamBuffer 3200 字节 100ms 切片、尾音排空、WAV 封装与 33ms 波形节流") {
        var buf = ExternalAudioStreamBuffer()

        // 追加 1600 字节：不足 3200 不产出流式切片，首次电平立即可派发
        let r1 = buf.append(Data(repeating: 0x11, count: 1_600), level: 0.8, now: 1.000)
        try expectEqual(r1.streamChunks.count, 0)
        try expect(r1.levelToDispatch != nil, "首次音量应立即派发")

        // 10ms 后再追加 5000 字节（累计 6600）：产出 2 个精确 3200 字节切片，剩余 200 字节；波形被 33ms 节流抑制
        let r2 = buf.append(Data(repeating: 0x22, count: 5_000), level: 0.6, now: 1.010)
        try expectEqual(r2.streamChunks.count, 2)
        try expectEqual(r2.streamChunks[0].count, 3_200)
        try expectEqual(r2.streamChunks[1].count, 3_200)
        try expect(r2.levelToDispatch == nil, "33ms 内应节流波形刷新")

        // 50ms 后波形解除节流，尾音排空准确返回 200 字节
        let r3 = buf.append(Data(), level: 0.4, now: 1.050)
        try expect(r3.levelToDispatch != nil, "超过 33ms 应恢复波形刷新")

        let tail = buf.drainPendingStreamTail()
        try expectEqual(tail?.count, 200)
        try expectEqual(buf.drainPendingStreamTail(), nil)

        // WAV 封装头部与时长校验 (6600 bytes @ 16kHz 16-bit mono = 0.20625s)
        let recording = buf.buildRecordingResult(sampleRate: 16_000)
        try expectEqual(recording.pcmByteCount, 6_600)
        try expectEqual(recording.wavData.count, 44 + 6_600)
        try expectEqual(String(data: recording.wavData.prefix(4), encoding: .ascii), "RIFF")
        try expectEqual(String(data: recording.wavData.subdata(in: 8..<12), encoding: .ascii), "WAVE")
        try expect(abs(recording.durationSeconds - (6_600.0 / 32_000.0)) < 1e-9)

        // HUD 蓝牙直连提示文案校验
        let bleHint = RecordingHUD.makeRecordingHint(
            sourceBadge: "小米蓝牙语音遥控器 · 蓝牙直连",
            providerLabel: nil,
            handsFree: false,
            hasLiveTranscript: false
        )
        try expectEqual(bleHint, "小米蓝牙语音遥控器 · 蓝牙直连 · 松开上屏 · Esc 取消")
    }

    runTest("总开关关闭时拒绝外部插件语音流并立即通过插件注册路径请求停止 (F2/F3)") {
        let prevEnabled = KeyInterceptor.shared.isEnabled
        let prevStopHandler = DictationController.shared.stopExternalStreamHandler
        defer {
            KeyInterceptor.shared.isEnabled = prevEnabled
            DictationController.shared.stopExternalStreamHandler = prevStopHandler
        }

        var stopCalls: [(String, String)] = []
        DictationController.shared.stopExternalStreamHandler = { pluginID, reason in
            stopCalls.append((pluginID, reason))
        }
        KeyInterceptor.shared.isEnabled = false
        DictationController.shared.handleExternalAudioStreamStart(
            pluginID: "xiaomi-remote",
            deviceName: "小米遥控器 · 蓝牙直连",
            sampleRate: 16_000
        )

        try expectEqual(DictationController.shared.state, .idle)
        try expectEqual(stopCalls.count, 1)
        try expectEqual(stopCalls[0].0, "xiaomi-remote")
        try expectEqual(stopCalls[0].1, "rejected_disabled_or_mode")
    }

    runTest("XiaomiBLEBatteryParser 电池 GATT 字节解析与徽章格式化边界校验") {
        // parseBatteryLevel: 0...100 有效，空数据或 >100 返回 nil
        try expectEqual(XiaomiBLEBatteryParser.parseBatteryLevel(Data()), nil)
        try expectEqual(XiaomiBLEBatteryParser.parseBatteryLevel(Data([0])), 0)
        try expectEqual(XiaomiBLEBatteryParser.parseBatteryLevel(Data([85])), 85)
        try expectEqual(XiaomiBLEBatteryParser.parseBatteryLevel(Data([100])), 100)
        try expectEqual(XiaomiBLEBatteryParser.parseBatteryLevel(Data([72, 0xFF])), 72)
        try expectEqual(XiaomiBLEBatteryParser.parseBatteryLevel(Data([101])), nil)
        try expectEqual(XiaomiBLEBatteryParser.parseBatteryLevel(Data([255])), nil)

        // formatBatteryBadge: 0...100 返回 "电量 X%"，nil 或越界返回 nil
        try expectEqual(XiaomiBLEBatteryParser.formatBatteryBadge(nil), nil)
        try expectEqual(XiaomiBLEBatteryParser.formatBatteryBadge(-1), nil)
        try expectEqual(XiaomiBLEBatteryParser.formatBatteryBadge(101), nil)
        try expectEqual(XiaomiBLEBatteryParser.formatBatteryBadge(0), "电量 0%")
        try expectEqual(XiaomiBLEBatteryParser.formatBatteryBadge(20), "电量 20%")
        try expectEqual(XiaomiBLEBatteryParser.formatBatteryBadge(100), "电量 100%")
    }

    runTest("XiaomiBLEBatteryParser IORegistry 回退电量归属校验（防双遥控器串显）") {
        // 1) 单台遥控器多个 IORegistry 节点合并：仅 1 台物理遥控器且 connectedATVVCount == 1 时可安全回退
        let coalescedSingle = [
            XiaomiIORegistryBatteryCandidate(deviceKey: "addr:aa:bb", physicalUniqueID: nil, productName: "小米蓝牙语音遥控器", batteryPercent: nil),
            XiaomiIORegistryBatteryCandidate(deviceKey: "ADDR:AA:BB", physicalUniqueID: nil, productName: nil, batteryPercent: 82)
        ]
        try expectEqual(
            XiaomiBLEBatteryParser.resolveIORegistryBatteryPercent(
                candidates: coalescedSingle,
                peripheralIdentifier: "11111111-1111-1111-1111-111111111111",
                peripheralName: "小米蓝牙语音遥控器",
                connectedATVVCount: 1
            ),
            82
        )

        // 2) 两台遥控器精确按 physicalUniqueID 绑定（区分大小写无关），且当前遥控器电量为 nil 时绝不回退到另一台
        let twoByUUID = [
            XiaomiIORegistryBatteryCandidate(
                deviceKey: "dev-a",
                physicalUniqueID: "AAAAAAAA-0000-0000-0000-000000000001",
                productName: "小米蓝牙语音遥控器",
                batteryPercent: nil
            ),
            XiaomiIORegistryBatteryCandidate(
                deviceKey: "dev-b",
                physicalUniqueID: "BBBBBBBB-0000-0000-0000-000000000002",
                productName: "小米蓝牙语音遥控器",
                batteryPercent: 64
            )
        ]
        try expectEqual(
            XiaomiBLEBatteryParser.resolveIORegistryBatteryPercent(
                candidates: twoByUUID,
                peripheralIdentifier: "aaaaaaaa-0000-0000-0000-000000000001",
                peripheralName: "小米蓝牙语音遥控器",
                connectedATVVCount: 2
            ),
            nil
        )
        try expectEqual(
            XiaomiBLEBatteryParser.resolveIORegistryBatteryPercent(
                candidates: twoByUUID,
                peripheralIdentifier: "bbbbbbbb-0000-0000-0000-000000000002",
                peripheralName: "小米蓝牙语音遥控器",
                connectedATVVCount: 2
            ),
            64
        )

        // 3) 两台同名遥控器无 UUID 匹配时归属歧义，必须返回 nil
        let ambiguousTwo = [
            XiaomiIORegistryBatteryCandidate(deviceKey: "dev-1", physicalUniqueID: nil, productName: "小米蓝牙语音遥控器", batteryPercent: 90),
            XiaomiIORegistryBatteryCandidate(deviceKey: "dev-2", physicalUniqueID: nil, productName: "小米蓝牙语音遥控器", batteryPercent: 30)
        ]
        try expectEqual(
            XiaomiBLEBatteryParser.resolveIORegistryBatteryPercent(
                candidates: ambiguousTwo,
                peripheralIdentifier: "CCCCCCCC-0000-0000-0000-000000000003",
                peripheralName: "小米蓝牙语音遥控器",
                connectedATVVCount: 2
            ),
            nil
        )

        // 4) 两台遥控器产品名互异且全部已知时允许唯一名称匹配；若任一缺失产品名则返回 nil
        let distinctNames = [
            XiaomiIORegistryBatteryCandidate(deviceKey: "dev-1", physicalUniqueID: nil, productName: "LivingRoom RC", batteryPercent: 77),
            XiaomiIORegistryBatteryCandidate(deviceKey: "dev-2", physicalUniqueID: nil, productName: "Office RC", batteryPercent: 41)
        ]
        try expectEqual(
            XiaomiBLEBatteryParser.resolveIORegistryBatteryPercent(
                candidates: distinctNames,
                peripheralIdentifier: nil,
                peripheralName: "office rc",
                connectedATVVCount: 2
            ),
            41
        )
        let missingOneName = [
            XiaomiIORegistryBatteryCandidate(deviceKey: "dev-1", physicalUniqueID: nil, productName: nil, batteryPercent: 77),
            XiaomiIORegistryBatteryCandidate(deviceKey: "dev-2", physicalUniqueID: nil, productName: "Office RC", batteryPercent: 41)
        ]
        try expectEqual(
            XiaomiBLEBatteryParser.resolveIORegistryBatteryPercent(
                candidates: missingOneName,
                peripheralIdentifier: nil,
                peripheralName: "Office RC",
                connectedATVVCount: 2
            ),
            nil
        )

        // 5) 仅查到 1 台 HID 但系统已连 2 台 ATVV 遥控器时，无法确认唯一归属，必须返回 nil
        try expectEqual(
            XiaomiBLEBatteryParser.resolveIORegistryBatteryPercent(
                candidates: coalescedSingle,
                peripheralIdentifier: "DDDDDDDD-0000-0000-0000-000000000004",
                peripheralName: "小米蓝牙语音遥控器",
                connectedATVVCount: 2
            ),
            nil
        )

        // 6) 单台 HID 携带明确不同的合法 UUID 时，即使 connectedATVVCount == 1 也必须拒绝，防止误显另一台遥控器电量
        let mismatchedUUIDSingle = [
            XiaomiIORegistryBatteryCandidate(
                deviceKey: "phys:eeeeeeee-0000-0000-0000-000000000005",
                physicalUniqueID: "EEEEEEEE-0000-0000-0000-000000000005",
                productName: "小米蓝牙语音遥控器",
                batteryPercent: 95
            )
        ]
        try expectEqual(
            XiaomiBLEBatteryParser.resolveIORegistryBatteryPercent(
                candidates: mismatchedUUIDSingle,
                peripheralIdentifier: "FFFFFFFF-0000-0000-0000-000000000006",
                peripheralName: "小米蓝牙语音遥控器",
                connectedATVVCount: 1
            ),
            nil
        )
    }
}

// MARK: - 8. SecureInputMonitor Tests

private func testSecureInputMonitor() {
    print("— 8. SecureInputMonitor")

    runTest("IOConsoleUsers 解析优先命中 on-console 会话的 PID") {
        let consoleUsers: [[String: Any]] = [
            ["kCGSSessionOnConsoleKey": false, "kCGSSessionSecureInputPID": NSNumber(value: 1001)],
            ["kCGSSessionOnConsoleKey": true, "kCGSSessionSecureInputPID": NSNumber(value: 43226)],
        ]
        try expectEqual(SecureInputMonitor.parseOwnerPID(from: consoleUsers), 43226)
    }

    runTest("IOConsoleUsers 解析在无 on-console 标记时回退首个有效 PID") {
        let consoleUsers: [[String: Any]] = [
            ["kCGSSessionSecureInputPID": 0],
            ["kCGSSessionSecureInputPID": NSNumber(value: 2048)],
        ]
        try expectEqual(SecureInputMonitor.parseOwnerPID(from: consoleUsers), 2048)
    }

    runTest("IOConsoleUsers 无安全输入锁或无效值时返回 nil") {
        let consoleUsers: [[String: Any]] = [
            ["kCGSSessionOnConsoleKey": true],
            ["kCGSSessionOnConsoleKey": true, "kCGSSessionSecureInputPID": NSNumber(value: -1)],
        ]
        try expectEqual(SecureInputMonitor.parseOwnerPID(from: consoleUsers), nil)
    }

    runTest("SecureInputStatus 告警文案包含应用名与 PID") {
        let status = SecureInputStatus(isEnabled: true, ownerPID: 43226, ownerAppName: "Google Chrome")
        try expect(status.topMenuWarningTitle.contains("Google Chrome (PID 43226)"))
        try expect(status.diagMenuTitle.contains("Google Chrome"))
        try expect(status.statusBarTooltip.contains("Google Chrome"))

        let unknown = SecureInputStatus(isEnabled: true, ownerPID: nil, ownerAppName: nil)
        try expect(unknown.topMenuWarningTitle.contains("系统安全输入已开启"))
        try expect(unknown.diagMenuTitle.contains("已被其他应用占用"))

        try expectEqual(SecureInputStatus.inactive.diagMenuTitle, "安全输入状态: 正常 ✅")
    }
}

// MARK: - Main Entry

@main
enum F5RelayTestRunner {
    static func main() {
        print("=== F5Relay 单元测试套件 ===")
        testASRConfig()
        testAudioDeviceManager()
        testRemoteTriggerMatcher()
        testPTTAndHUD()
        testATVVCodec()
        testXiaomiRemoteHIDPolicyAndIsolation()
        testDirectBLEAudioBufferAndPolicy()
        testSecureInputMonitor()

        print("=== 测试结果: \(totalTests - failedTests)/\(totalTests) 通过 ===")
        if failedTests > 0 {
            exit(1)
        }
    }
}
