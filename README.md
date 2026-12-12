# F5Relay 2.0

专为 macOS 打造的原生轻量级「闪电说」风格在线语音听写工具，同时完整保留 v1.0 的 **微信输入法 `Fn+Space` 免提中继** 作为可一键切换的回退模式。

> **配套语音后端**：开箱即用对接自建多后端语音服务 [**asr-hub**](https://github.com/coolxll/asr-hub)（支持实时流式字幕 `WS /ws/transcribe`、多引擎自动回退与服务端 LLM 润色），同时也支持任意 **OpenAI 兼容** `/v1/audio/transcriptions` 与 `/v1/chat/completions` 接口独立运行。

---

## 核心特性

### 1. 双运行模式（菜单栏一键切换）

* **在线 ASR 听写（闪电说模式，默认）**：
  * 按下键盘顶行 **物理麦克风键**（或关闭原始 F5 穿透时的标准 **F5 键**）即刻录音，松开或再次按键后上传至在线语音识别服务，自动粘贴上屏并无痕恢复原剪贴板。
  * **智能混合手势（一 key 两用）**：
    * **短按（< 350ms 松开）**：自动进入**免提模式**，持续录音直至再次按下麦克风键结束识别。
    * **长按（≥ 350ms 松开）**：松开即刻结束录音并识别上屏（Push-to-Talk）。
    * **`Esc` 取消**：仅在录音、识别或 LLM 润色进行中拦截 `Esc` 取消当前会话（空闲时完全放行 `Esc`，零干扰）。
  * **安全防护**：自动跳过 < 0.25s 误触短录音；最长录音 300s 自动停止转写防泄漏；麦克风权限缺失时友好提示。
* **微信输入法中继（`Fn+Space`，回退模式）**：
  * 100% 保留原版行为，拦截物理麦克风键并派发原子时序：
    `flagsChanged(63) -> keyDown(49) -> keyUp(49) -> flagsChanged(63, [])`。
* **原生 IOKit 按设备 `RegistryID` 隔离映射（兼容 macOS 13–26 Tahoe）**：
  * `HIDMappingManager` 通过原生 `IOKit` `IOHIDEventSystemClient` 按设备 `RegistryID` 独立读写 `UserKeyMapping`，绝不将外接键盘的改键规则泄露到内置键盘，自动识别并保留既有 `Mic -> F13` 映射（退出/禁用时绝不误删），无需启动 `hidutil` 子进程。

### 2. 原生悬浮胶囊 HUD 与纯内存音频管线

* **纯 `AVFoundation` 录音**：基于 `AVAudioEngine` + `AVAudioConverter` 实时转换为 `16kHz / 单声道 / 16-bit PCM WAV`（纯内存封装，不落盘临时音频），每次会话自动重建音频引擎以无缝适配 MacBook 内置麦克风 / AirPods / USB 麦克风切换。
* **非抢焦悬浮胶囊 HUD 与边录边显实时字幕**：位于鼠标所在屏幕底部的毛玻璃圆角胶囊，显示 7 柱实时音量波形、计时、免提提示、识别/LLM 润色转圈状态以及自动淡出的成功/错误 Toast，绝不抢占当前输入框焦点。启用菜单栏 **「边录边显实时字幕」**（配置文件 `livePreviewEnabled`，默认开启）后，使用 `asr-hub` 的 `auto / doubao / wetype / qwen` 引擎时会通过 `WS /ws/transcribe` 边录边推送实时字幕（未上屏前先在浮层最多显示最新 3 行并向上平滑扩展），若流式通道不可用或中途断开则自动零丢音无缝回退至 HTTP WAV 转写。
* **无痕上屏与防丢历史**：快照完整剪贴板内容 -> 写入识别文本 -> 发送带 `relayTag` 标记的 `Cmd+V` -> 400ms 后若剪贴板未被他人改动则自动恢复原内容；若听写期间切换了目标窗口，则跳过自动 `Cmd+V`（防止误粘贴到错误窗口）并直接将识别结果复制到系统剪贴板。所有识别结果均持久化记录至本机 `~/.config/f5relay/history.json`（`0600` 权限，保留最近 30 条），可在菜单栏 **「复制上次识别结果」** 与 **「最近识别历史」** 子菜单中随时一键取回。

### 3. 在线后端与 LLM 润色（服务端 + 客户端直连）

* **[`asr-hub`](https://github.com/coolxll/asr-hub) 配套多后端服务（默认）**：
  * 默认地址：`http://127.0.0.1:8765`
  * 支持识别引擎：`auto`（默认）、`doubao`、`wetype`、`qwen`、`local_sensevoice`
  * 支持自动检测 `/health` 连通性与 `/api/config` 服务端 LLM 配置状态，并在菜单栏与设置窗口中直接查看、修改并同步保存至 `asr-hub`。
* **OpenAI 兼容语音识别端点**：
  * 默认模板：`https://api.openai.com/v1/audio/transcriptions` + `whisper-1`
  * 支持可选 Bearer API Key（安全输入、绝不写入日志）。
* **双路径 LLM 润色**：
  * **asr-hub 服务端 LLM（默认）**：识别时向 `asr-hub` 传递 `llm_mode=polish`，可在设置窗口一键刷新/同步服务端 `enabled / base_url / model / api_key`（留空 API Key 时保留服务端现有密钥）。
  * **客户端直连 LLM（OpenAI 兼容 `/chat/completions`）**：适用于 `asr-hub` 或 OpenAI 兼容语音端点；先完成原始语音转写，再将文本直连发送至配置的 OpenAI 兼容模型润色（HUD 实时显示 `LLM 润色中 (...)`，支持 `Esc` 取消），若直连润色失败则自动安全降级使用原始转写文本，不丢失用户听写内容。
* **按音频时长动态超时**：
  * 基于基础超时下限（默认 `35s`）与录制时长自动缩放（普通模式 `duration * 1.8 + 20s`，服务端 LLM 润色模式 `duration * 2.5 + 35s`，上限 `360s`），避免长口述或润色触发误超时。

### 4. 可插拔扩展插件架构（按需启用，编译期可裁剪）

* **按需启用（默认零开销）**：
  * F5Relay 核心 (`Sources/*.swift`) 通过通用输入插件契约 (`Sources/Plugins/InputPlugin.swift`：`F5RelayInputPlugin` / `F5RelayPluginHost` / `F5RelayPluginRegistry`) 与硬件/外部输入扩展完全解耦。
  * 在设置窗口的 **「扩展插件（按需启用）」** 区域可分别开关每个插件：未启用时详细配置自动折叠隐藏、不占用蓝牙/HID 后台资源且不产生菜单冗余；重新启用时完整保留既有参数。
  * 支持**编译期零依赖裁剪**：不需要小米遥控器插件时可执行 `./build.sh --build-only --without-xiaomi-plugin`（通过 `-D F5RELAY_WITHOUT_XIAOMI_PLUGIN` 彻底排除 `Sources/Plugins/XiaomiRemote/` 与 `CoreBluetooth` 链接）。

#### 插件 A：小米遥控器原生蓝牙直连（ATVV，免虚拟声卡）

* **零虚拟声卡原生蓝牙收音（无需 SayAll / BlackHole / HAL 驱动）**：
  * `Sources/Plugins/XiaomiRemote/` 内置 **Android TV Voice over BLE (ATVV v0.4 / v1.0)** GATT 客户端与纯 Swift **IMA-ADPCM** 解码器，通过 macOS 原生 `CoreBluetooth` 直接连接已配对的小米蓝牙语音遥控器（RC001 / RC003，`VID 0x2717 / PID 0x32B8`），按住遥控器语音键即直接接收并解码为 `16kHz / Mono / PCM16` 音频，零触碰 `AVAudioEngine` 与系统麦克风。
  * 自动兼容 **已配对 macOS HID 设备**（优先 `retrieveConnectedPeripherals` 与已记忆的外设 UUID，休眠唤醒秒连），并无缝复用实时流式字幕 (`WS /ws/transcribe`)、7 柱悬浮胶囊 HUD 波形、双路径 LLM 润色、无痕粘贴与历史防丢。
* **轻量级 5 键映射与防休眠/防误触隔离**：
  * 开启插件后，`XiaomiRemoteHIDMapper` 严格仅针对小米遥控器 (`VID 0x2717 / PID 0x32B8`) 隔离操作 `UserKeyMapping`（绝不触碰 Mac 内置键盘或其他外接键盘，同时 `HIDMappingManager` 通过通用插件设备认领谓词自动跳过该设备并在共享串行队列有序释放旧有所有权），默认屏蔽遥控器语音键原生 F5 与电源键防误触休眠，应用退出或关闭开关时精准还原原设备映射。
  * 可在设置窗口自定义 **电源 (Power)、返回 (Back)、主页 (Home)、电视 (TV)、菜单 (Menu)** 5 键动作（默认：`Esc/取消听写`、`Delete`、`显示桌面`、`Cmd+Tab`、`右键菜单`，也可设为 `Enter` 或关闭）；未授予「输入监控」权限时自动保留 Back/Home/TV/Menu 原生功能并在授权后自动恢复。
* **单宿主共存提示**：
  * 蓝牙 ATVV GATT 仅支持单一宿主应用连接，开启 F5Relay 原生蓝牙直连时请先退出 SayAll，以免双方争抢遥控器蓝牙通道；如需继续通过 SayAll + 虚拟声卡联动，可关闭直连开关并改用下方的外部虚拟麦触发插件。

#### 插件 B：外部虚拟麦触发（兼容 SayAll / 虚拟麦回退方案）

* **SayAll 快捷键联动（零干扰本机键盘）**：
  * 在 SayAll 中将语音键设为 **右 Option（`Right Option`）**，并在 F5Relay 设置窗口的 **「远程麦联动 (SayAll / 虚拟麦)」** 区域开启 **启用远程麦联动**。
  * 默认勾选 **「仅拦截 SayAll 合成事件标记 (`0x5849414F`)」**：F5Relay 仅吞掉带有 SayAll `"XIAO"` 合成标记的触发事件，Mac 本机物理键盘上的右 Option（`userData == 0`）原样放行、绝不误拦截。
* **严格 CoreAudio 设备绑定（绝不静默回退本机麦）**：
  * 远程麦触发时，F5Relay 通过 CoreAudio `kAudioOutputUnitProperty_CurrentDevice` 直接将录音引擎的 `AudioUnit` 绑定至目标虚拟麦设备（默认 `MiRemoteV2ch_UID` / `MiRemoteV 2ch`），**绝不修改 macOS 系统默认输入设备**。
  * 若目标虚拟麦不可用或录音途中设备变更导致丢失，F5Relay 会立即中止并报错提示，**绝不静默回退到 Mac 内置麦克风**。
* **本机键盘听写自动避开远程虚拟麦**：
  * 默认开启 **「本机键盘听写自动避开远程虚拟麦」**：即使 SayAll 将系统默认输入临时切为 `MiRemoteV 2ch`，使用本机键盘麦克风键听写时仍会自动避开该虚拟麦并选用本机/外接真实麦克风。
* **严格按住说话（Push-to-Talk）与尾音缓冲**：
  * 远程麦会话严格遵循 **Push-to-Talk**（不会因短按进入免提模式），松开遥控器语音键后默认保留 **180ms**（可配置 `0–600ms`）尾音缓冲再停录转写，避免蓝牙音频尾帧被截断；录音、尾音缓冲与转写期间均支持 `Esc` 取消。
  * **硬件限制说明**：小米 RC003 等蓝牙语音遥控器硬件单次语音流存在约 **60 秒**上限，超长口述建议分段松手或改用本机麦克风免提模式。

---

## 独立配置文件 (`~/.config/f5relay/config.json`)

所有运行时配置与密钥均存储在独立的本机文件 **`~/.config/f5relay/config.json`**（目录权限 `0700`，文件原子写入权限 `0600`），不随仓库或 `.app` 分发。

* 顶部状态栏点击 **「配置在线语音与 LLM 润色...」**（`Cmd+,`）可在原生窗口中直观管理所有语音后端与 LLM 润色设置。
* 点击菜单栏或设置窗口中的 **「打开配置文件」** 可直接编辑 `~/.config/f5relay/config.json`；外部保存修改后会自动热加载生效。
* 可参考仓库根目录的 [config.example.json](config.example.json) 初始化或备份配置：

```bash
mkdir -p ~/.config/f5relay && chmod 700 ~/.config/f5relay
cp config.example.json ~/.config/f5relay/config.json && chmod 600 ~/.config/f5relay/config.json
```

---

## 目录结构

```text
F5Relay/
├── build.sh                          # 编译、签名与安装脚本 (支持 --build-only)
├── config.example.json               # 公开通用的配置文件示例模板
├── .gitignore                        # 忽略构建产物与本地私密配置
├── Info.plist                        # 应用配置 (LSUIElement, 麦克风权限描述, ATS)
├── AppIcon.icns                      # Retina 应用图标
├── Sources/
│   ├── main.swift                    # 应用启动入口
│   ├── AppDelegate.swift             # 状态栏图标、菜单、F5RelayPluginHost 与生命周期协调
│   ├── KeyInterceptor.swift          # 非阻塞 CGEventTap 拦截器（双模式 + Esc 取消）
│   ├── F5Relay-Bridging-Header.h     # Swift/Obj-C 桥接头文件
│   ├── ObjCBridge.m                  # Obj-C 异常捕获与 IOKit 按设备 HID 映射封装
│   ├── HIDMappingManager.swift       # IOKit 按 RegistryID 独立麦克风映射、共享串行队列与插件设备避让
│   ├── ASRConfig.swift               # 配置模型与 ~/.config/f5relay/config.json 安全原子读写
│   ├── AudioDeviceManager.swift      # CoreAudio 输入设备枚举、严格远程麦解析与 AudioUnit 绑定
│   ├── AudioRecorder.swift           # AVAudioEngine 16kHz PCM16 录音与内存 WAV 封装
│   ├── ASRClient.swift               # asr-hub / OpenAI 兼容转写、服务端/直连 LLM 润色与健康检查
│   ├── RecordingHUD.swift            # 非抢焦毛玻璃悬浮胶囊 HUD 与 7 柱波形
│   ├── TextInjector.swift            # 剪贴板快照 + Cmd+V 自动上屏 + 无痕恢复
│   ├── TranscriptHistory.swift       # 本机识别历史持久化存储 (~/.config/f5relay/history.json)
│   ├── DictationController.swift     # 听写状态机、外部插件音频流直连入口与双路径 LLM 润色
│   ├── ConfigWindowController.swift  # 原生在线语音、LLM 润色与按需插件设置窗口
│   └── Plugins/
│       ├── InputPlugin.swift         # 通用输入插件契约与 F5RelayPluginRegistry 注册中心
│       └── XiaomiRemote/             # 可选小米遥控器直连插件（--without-xiaomi-plugin 可裁剪）
│           ├── XiaomiRemotePlugin.swift    # F5RelayInputPlugin 实现（菜单、生命周期与状态聚合）
│           ├── ATVVCodec.swift             # ATVV v0.4/v1.0 协议状态机与 IMA-ADPCM 解码器
│           ├── XiaomiBLEAudioManager.swift # CoreBluetooth 原生直连小米遥控器 ATVV 语音流管理
│           └── XiaomiRemoteHIDMapper.swift # 小米遥控器 (0x2717/0x32B8) 隔离屏蔽与 5 键映射
├── Tests/
│   └── run_tests.swift               # 零 Xcode 依赖的独立 swiftc 单元测试套件
└── README.md
```

---

## 编译与使用

1. **首次配置本机固定签名证书（推荐，仅需执行一次）**：
   ```bash
   ./setup-local-cert.sh
   ```
   生成 20 年有效期自签名代码签名证书 `F5Relay Local Signer` 并导入登录钥匙串（临时私钥用完即删）。此后 `./build.sh` 会自动用该固定证书签名，后续任意改代码重编译都不会再掉辅助功能 / 麦克风权限。
2. 仅编译验证（不覆盖 `/Applications/F5Relay.app`）：
   ```bash
   ./build.sh --build-only
   # 如需最小化构建（不含小米遥控器插件与 CoreBluetooth 链接）：
   ./build.sh --build-only --without-xiaomi-plugin
   ```
3. 编译并安装至 `/Applications/F5Relay.app`：
   ```bash
   ./build.sh
   open /Applications/F5Relay.app
   ```
4. **首次授权**（切换为固定证书签名后只需最后重新勾选一次；未创建本地证书回退 ad-hoc 签名时每次重编译均需重授）：
   * **辅助功能**：前往「系统设置 -> 隐私与安全性 -> 辅助功能」，重新勾选 **F5Relay**（用于拦截麦克风键与自动粘贴 `Cmd+V`）。
   * **麦克风**：首次按下听写键或点击菜单栏「麦克风权限」时允许访问，或在「系统设置 -> 隐私与安全性 -> 麦克风」中勾选 **F5Relay**。
5. 运行日志位置：`/tmp/f5relay.log`（绝不记录任何 API Key）。
