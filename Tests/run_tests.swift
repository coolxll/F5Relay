import Foundation
import CoreGraphics
import CoreAudio
import IOKit.hidsystem

// 独立零 Xcode 依赖单元测试套件（直接使用 swiftc 编译运行）：
//   mkdir -p build/tests
//   clang -O2 -fobjc-arc -target arm64-apple-macosx13.0 -c Sources/ObjCBridge.m -o build/tests/ObjCBridge.o
//   swiftc -O -target arm64-apple-macosx13.0 \
//     -import-objc-header Sources/F5Relay-Bridging-Header.h \
//     -framework Cocoa -framework ApplicationServices -framework ServiceManagement \
//     -framework Carbon -framework AVFoundation -framework CoreAudio \
//     -framework AudioToolbox -framework QuartzCore -framework IOKit \
//     build/tests/ObjCBridge.o \
//     Sources/ASRConfig.swift Sources/AudioDeviceManager.swift Sources/AudioRecorder.swift \
//     Sources/ASRClient.swift Sources/KeyInterceptor.swift Sources/RecordingHUD.swift \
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
    print("==> [1/4] ASRConfig 兼容解码、往返序列化与参数裁剪")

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
    print("==> [2/4] AudioDeviceManager 设备匹配与严格隔离解析")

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
    print("==> [3/4] KeyInterceptor 远程麦事件分类器 (RemoteTriggerMatcher)")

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
    print("==> [4/4] 远程麦 PTT 策略、尾音缓冲取消与 HUD 文案")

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

// MARK: - Main Entry

@main
enum F5RelayTestRunner {
    static func main() {
        print("=== F5Relay 远程麦联动单元测试 ===")
        testASRConfig()
        testAudioDeviceManager()
        testRemoteTriggerMatcher()
        testPTTAndHUD()

        print("=== 测试结果: \(totalTests - failedTests)/\(totalTests) 通过 ===")
        if failedTests > 0 {
            exit(1)
        }
    }
}
