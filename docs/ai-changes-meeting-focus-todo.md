# AI 变更记录：会议关注待办（MeetingFocusTodo）

## 2026-12-15 首版实现

### 需求摘要
- 在 Mac 本地开发一个置顶 Markdown 待办悬浮窗应用，在飞书会议共享屏幕时让参会人可见。
- 基于 macOS 原生 `Speech` 离线语音识别，不调用任何大模型；说出设定关键词（如“特别关注”“需要关注”）后记录后续内容为 Markdown 待办，支持静默超时自动结束与结束关键词提前结束。

### 关键实现
- **核心领域库（`Sources/MeetingFocusTodoCore`）**：
  - `AppConfiguration.swift`：关键词、静默时长、Markdown 存储路径、置顶与透明度配置模型。
  - `KeywordMatcher.swift`：最早位置 + 最长词优先匹配、中英文大小写不敏感匹配与前导/结束连接标点清洗。
  - `VoiceTodoStateMachine.swift`：基于会话编号与关键词出现次数的流式状态机，抵抗 ASR 前缀改写，支持静默超时、结束词、重复触发和会话意外结束兜底提交。
  - `MarkdownTodoDocument.swift` / `FileStores.swift`：标准 Markdown 待办行格式化、追加、解析、逐行勾选切换与原子落盘存储。
- **macOS 原生应用（`Sources/MeetingFocusTodoApp`）**：
  - `AppleSpeechRecognizerService.swift`：基于 `AVAudioEngine` + `SFSpeechRecognizer`（本机离线优先 + `contextualStrings` 关键词增强），支持锁内无停顿无缝轮转识别任务以支撑长会议连续监听。
  - `FloatingWindowAccessor.swift`：设置窗口 `.floating` 置顶、`.canJoinAllSpaces` / `.fullScreenAuxiliary` 跨空间全屏可见、`hidesOnDeactivate = false` 以及 `sharingType = .readOnly` 确保飞书共享画面可采集。
  - `MeetingTodoViewModel.swift`、`ContentView.swift`、`SettingsView.swift`、`MeetingFocusTodoApp.swift`：待办视图 / Markdown 源码双视图、实时捕获高亮条、手动添加与设置面板。
- **打包脚本与权限描述**：`Resources/Info.plist` 与 `scripts/build-app.sh`。

### 测试验证
- 按 TDD 编写 28 个单元测试覆盖 `KeywordMatcher`、`VoiceTodoStateMachine`、`StreamingTranscriptAccumulator`、`MarkdownTodoDocument` 及文件/配置存储。
- 构建并签名 `dist/MeetingFocusTodo.app`，验证应用可正常启动且窗口属性符合置顶与允许屏幕共享要求。

## 2026-12-15 语音识别引擎修复（适配未开启 Siri / 听写场景）

### 根因
- 旧版 `SFSpeechRecognizer` 依赖系统 Siri 或听写开关，当二者关闭时底层持续报错 `kLSRErrorDomain Code=201 ("Siri and Dictation are disabled")`，且原代码对持续错误未熔断展示。

### 修复内容
- **新增 `StreamingTranscriptAccumulator.swift`（TDD）**：衔接流式分段（volatile / final）文本与关键词状态机，确保跨段不断句且已提交待办不会重复触发。
- **升级 `AppleSpeechRecognizerService.swift`**：在 macOS 26+ 优先启用苹果原生离线 `SpeechAnalyzer` + `SpeechTranscriber(.progressiveTranscription)`，配合 `AVAudioConverter` 实时转换麦克风音频，无需开启 Siri 或听写且无 60 秒时长上限；macOS 14-15 回退 `SFSpeechRecognizer` 并补充致命错误（含 Code 201）立即熔断与界面错误提示。
- **更新 `MeetingTodoViewModel.swift`**：接入状态机空闲通知与异常自动复位监听按钮状态。

## 2026-12-15 界面与待办格式优化（时分秒、P0-P2 小旗子、隐藏已完成）

### 改动内容
- **顶部状态栏去重与防折行**：`ContentView.swift` 顶部左侧改为紧凑单行状态胶囊（状态点 + 状态文案 + 音量条 + 未完成条数），消除窄窗下标题折行与状态截断。
- **时分秒与 P0/P1/P2 优先级**：`AppConfiguration.swift` 与 `MarkdownTodoDocument.swift` 将时间戳升级为 `HH:mm:ss`，移除写入正文中的触发关键词标签（如 `[特别关注]`/`[记一下]`），改为按优先级分组映射并落盘 `[P0]`/`[P1]`/`[P2]`；页面展示红/橙/蓝小旗子徽标并支持点击随时修改优先级，兼容旧版 `config.json`。
- **隐藏已完成项**：`MarkdownTodoDocument.parseVisibleChecklistBlocks` 在待办视图隐藏已勾选条目（`- [x]`），原文仍完整保留在 Markdown 文件与 `MD` 视图中。

## 2026-12-15 精简优先级弹窗、优化卡片排版与接入开源声纹识别

### 改动内容
- **UI 排版与精简**：`ContentView.swift` 去掉优先级弹窗中的中文说明（只保留彩色小旗子与 `P0/P1/P2`）；待办卡片改为正文占满上方、底部一行紧凑展示 `🚩 P0` 与 `HH:mm:ss` 时间戳，避免多行文本被左侧时间挤窄。
- **开源本地声纹识别（仅识别本人）**：
  - 集成开源 `k2-fsa/sherpa-onnx`（v2.0.4 macOS arm64 动态库）与阿里达摩院 `3D-Speaker CAM++` 中英双语 16kHz 声纹模型（27MB ONNX），通过 `CSherpaOnnxBridge` C ABI 桥接与 `SherpaSpeakerExtractor` 运行时加载，无 Python 依赖、不调用大模型或云端。
  - 新增 `VoiceprintProfile.swift`、`AudioRingBuffer.swift`（16kHz 环形音频缓冲 + 能量 VAD 去静音）、`VoiceprintEnrollmentRecorder.swift`、`SpeakerVerificationCoordinator.swift` 与 `scripts/fetch-voiceprint-deps.sh`。
  - 在设置面板支持一键 6 秒录入本人声纹（仅存 192 维数学向量，不留原始录音）、开关控制与相似度阈值滑块；实时监听时在触发与写入两阶段核验声纹并过滤非本人语音。
  - 更新 `scripts/build-app.sh` 将 `libsherpa-onnx-c-api.dylib`、`libonnxruntime.dylib` 与 3D-Speaker ONNX 模型内置打包进 `.app` 并完成签名。

## 2026-12-15 Hallmark Editorial 视觉重塑与「Jot」品牌升级

### 改动内容
- **品牌命名与原创 macOS 图标**：应用正式更名为 `Jot`（保留原 `CFBundleIdentifier = com.local.MeetingFocusTodo` 与本地数据路径以兼容既有权限和记录）；设计并生成全尺寸 macOS 规范圆角图标 `Resources/AppIcon.icns`，更新 `Info.plist` 与 `scripts/build-app.sh` 产出独立 `dist/Jot.app`。
- **Hallmark Editorial 视觉 Token 体系**：新增 `Sources/MeetingFocusTodoApp/DesignTokens.swift`，统一定义暖白未涂布纸底色阶（`#F7F5F0` / `#EFEDE6` / `#E7E4DB`）、冷调印刷墨黑（`#1A1B1E`）、两档分割线（2.5pt 重墨线 + 1px 细纸线）、印刷绿信号色（`#1F6E48`）与低噪印刷色系优先级旗帜（朱砂红 `P0` / 琥珀赭 `P1` / 靛青蓝 `P2`）。
- **主窗与设置页全面重构**：`FloatingWindowAccessor.swift` 融合无色差暖纸标题栏；`ContentView.swift` 去除默认灰底圆角卡片与重复标题，改为杂志印刷账本式单线清单、衬线 `Jot` 报头、下划线视图切换与底部合体录入/状态栏；`SettingsView.swift` 同步切换至纸墨排版风格。

## 2026-12-15 首页信息降噪、按钮重构与去技术化文案

### 改动内容
- **顶部按钮重构**：主操作按钮升级为胶囊形「监听 / 停止」（监听态内嵌微动效声波条），置顶与更多按钮改为无边框悬停暖纸底色，减少线条噪点。
- **中文视图切换**：`清单 / Markdown` 改为等宽两字中文 `清单 / 原文`，避免共享屏幕中出现技术词汇。
- **「只听我说」人性化表达**：将首页和设置中的“仅本人声纹”“相似度拦截”统一改为通俗直观的「只听我说」「已过滤他人声音」，数学阈值参数保留在偏好设置内部。
- **首页收拢低频操作与整体布局精简**：移除首页底部独立文件栏和 4 个低频图标（刷新/复制/Finder/新建），全部收入顶部右上角「•••」文档菜单并补齐系统快捷键（`⌘,`、`⇧⌘C`、`⇧⌘N`、`⇧⌘O`、`⇧⌘R`）；底部收拢为单层录入条，放大清单呼吸感。

## 2026-12-15 内存大幅瘦身（<30MB）与去噪交互优化

### 改动内容
- **独立按需声纹子进程（`JotSpeakerHelper`）**：新增 `Sources/JotSpeakerHelper/main.swift` 与 `SpeakerHelperProtocol.swift`，将 `sherpa-onnx` + `3D-Speaker CAM++`（~120MB ONNX 堆内存）从主进程剥离；仅在口令命中或声纹录入时按需拉起，闲置 8 秒自动退出，彻底释放 ONNX 内存回操作系统。
- **音频引擎懒加载与取消闲时轮询**：`AppleSpeechRecognizerService.swift` 与 `VoiceprintEnrollmentRecorder.swift` 改为按需创建/销毁 `AVAudioEngine` 与 8 秒 `AudioRingBuffer`；移除每 0.6 秒的连续闲时声纹推理循环。
- **消除重复状态与他人杂音残留**：移除首页顶部闲时实时转写条，避免他人闲聊文字滞留在共享屏幕且不再与底部「只听我说」重复；仅在口令命中且通过本人校验后才展示实时记录条，过滤他人时仅在右下角原位短暂提示「已过滤他人声音」。

## 2026-12-15 底层架构彻底瘦身（CoreML INT8 ANE + 纯 AppKit 重写）

### 根因与瓶颈
- 原 `JotSpeakerHelper` 依赖 `libonnxruntime.dylib`（27 MB）+ FP32 ONNX 模型（27 MB），按需拉起时瞬时内存达 `106.4 MB`。
- 原主程序基于 SwiftUI（`SwiftUICore` / `AttributeGraph`）且在 5Hz 定时器里更新 `@Observable` 音量属性，叠加音频回调频繁分配 `[Float]`，导致监听时内存升至 `45.3~65 MB`，并额外拉起 `自动填充 (Jot)`（`12.5 MB`）与 `ThemeWidgetControlViewService (Jot)`（`9.3 MB`），总占用达 `173.5 MB`。

### 关键改造
- **CoreML INT8 + 纯 Swift Accelerate 替代 ONNX Runtime**：
  - 将阿里达摩院 `3D-Speaker CAM++` 模型量化转换为苹果原生 CoreML INT8（`Vendor/coreml/SpeakerCamPlus_INT8.mlmodelc`，7.5 MB），运行于 Apple Neural Engine（单次校验 12.4 ms）。
  - 新增独立子库 `Sources/SpeakerVerificationCoreML/`：`KaldiFbankExtractor.swift`（纯 Swift `Accelerate/vDSP` 80 维 Kaldi Fbank，与原模型余弦一致性 > 0.98，直接兼容已有 `voiceprint.json`）与 `CoreMLSpeakerExtractor.swift`。
  - 移除 `CSherpaOnnxBridge`、`SherpaSpeakerExtractor.swift` 及 `libonnxruntime.dylib` / `libsherpa-onnx-c-api.dylib`；主程序不再链接 `CoreML` 与 `Accelerate`；`JotSpeakerHelper` 峰值由 `106.4 MB` 降至 `18 MB`，4 秒闲置自动退出归零。
- **纯 AppKit 重写主窗与设置页（零 SwiftUI 依赖）**：
  - 移除 `ContentView.swift`、`SettingsView.swift`、`FloatingWindowAccessor.swift`，改以 `EditorialControls.swift`、`MainWindowController.swift`、`PreferencesWindowController.swift` 及 AppKit 原生入口 `MeetingFocusTodoApp.swift` 完整复刻 Hallmark Editorial 纸墨视觉风格与飞书屏幕共享可见性（`sharingType = .readOnly`）。
  - 5Hz 音量波动改为直接更新 4 个 `CALayer` 高度，彻底消除主视图重绘；`原文` 编辑器与偏好设置窗口均按需懒加载并在关闭后释放；隐藏绿色缩放按钮并采用点击聚焦输入条，避免启动时自动拉起 `ThemeWidgetControlViewService` 与 `自动填充` 伴生 XPC 进程。
- **零分配音频环形缓冲**：在 `AudioRingBuffer.swift` 新增指针直写接口，`AppleSpeechRecognizerService.swift` 配合 `autoreleasepool`、4096 帧采集块与定时 `malloc_zone_pressure_relief` 消除监听期堆碎片增长。

### 实测结果
- 全部 41 项单元测试通过（含真实 CoreML INT8 3D-Speaker 中英说话人区分测试：同人 `0.930` / 异人 `0.079`）。
- 打包体积由 `65 MB` 降至 `11 MB`；实测主进程闲置 `24 MB`、持续麦克风监听 25 秒稳定在 `28~29 MB` 无上涨，无任何 `自动填充` / `ThemeWidgetControlViewService` 伴生进程，`JotSpeakerHelper` 平时 `0 MB`（命中口令时短时 `18 MB`，4 秒后退出归零）。

## 2026-12-15 精简模式（前 2 条待办 + 紧凑实时记录条）

### 改动内容
- **核心模型与筛选（TDD）**：`AppConfiguration.swift` 新增向下兼容的持久化字段 `compactMode`；`MarkdownTodoDocument.swift` 新增 `compactChecklistPreview(from:limit:)` 提取前 2 条未完成待办并统计折叠数量；在 `MarkdownTodoDocumentTests.swift` 补充 2 项单元测试（全部 43 项通过）。
- **精简模式悬浮窗（`MainWindowController.swift`、`EditorialControls.swift`、`MeetingTodoViewModel.swift`、`MeetingFocusTodoApp.swift`）**：
  - 顶部新增一键切换按钮与菜单快捷键 `⇧⌘M`（同时收入 `•••` 菜单），切换时锚定窗口左上角平滑缩放并在展开时还原标准窗口尺寸。
  - 精简模式下默认宽 `384pt`、高度按内容自动贴合；仅展示前 2 条未完成待办（行内紧凑排版：勾选框 + 可切换彩色旗标 + 最多两行正文 + 等宽时间戳），隐藏顶部 `清单 / 原文` 标签与底部手动输入栏，底部改为轻提示栏（显示 `还有 N 条待办 · 展开 ›`、临时提示与 `只听我说`）。
  - 语音命中口令进入记录时，精简模式自动切换为单栏紧凑实时记录条（彩色竖线 + 迷你旗标 + 实时内容 + `落笔`/`×`），高度随内容微幅伸缩，录完自动回缩。
- **实测验证**：43 项单元测试全绿，精简模式实测内存 `20~22 MB`，无伴生 XPC 进程；随后移除底部重复的「展开完整视图」入口，并去掉顶部展开与置顶图标按钮的常态灰底色（仅悬停时显示轻底色）。

## 2026-12-15 修复短触发词「记一下」误拦与落笔前声纹丢单

### 根因（基于系统日志实测定位）
- 短口令「记一下」（有效人声约 `0.4~0.6s`）在触发阶段声学信息过短且混入前置环境底噪，前置预检（Gate 1）得分落至 `0.20~0.33` 被直接取消并轮转会话，导致无法继续记录。
- 命中「特别关注」进入记录后，等待 `2.5s` 静默落笔时，`verifyAndCommitTodo` 直接截取末尾包含 `2.5s` 静默底噪的音频，且固定 `rmsThreshold = 0.006` 无法剔除夜间/空调等环境底噪，导致完整句子得分被拉低至 `0.41`（低于旧 `config.json` 中 `0.50` 阈值）而被拦截丢弃。

### 修复内容
- **恢复单次温和 VAD + 尾部静默安全裁剪**：移除会导致真实人声被过度裁切的 `relativePeakRatio: 0.20` 与 `JotSpeakerHelper` 二次重复 VAD，改为仅在协调器做单次 `rmsThreshold = 0.005` 能量门限；`AudioRingBuffer` 扩容至 `12s` 并在落笔时裁掉末尾 `2.5s` 静默（附不足 `0.5s` 自动回退全窗口兜底）。
- **短口令延迟预检、落笔连续性容错与默认阈值调优**：`SpeakerVerificationPolicy` 在人声达到 `0.40s` 即立刻执行预检（修复 `0.76~0.86s` 的「特别关注 / 需要关注」被 `0.90s` 门槛吞掉不弹框的问题），仅在 `< 0.95s` 且得分偏低时静默延后而不提前取消；默认匹配阈值调整为 `0.38`，辅助进程闲置超时设为 `8s` 让单句触发与落笔复用同一热进程（`8~12 ms`），并在 `scripts/build-app.sh` 内置打包后自动 ANE 缓存预热消除首次 `4s` 冷编译延迟。
- **精简模式非阻塞高度刷新**：实时识别更新高度改为无阻塞即时刷新，避免主线程卡在窗口动画循环。
- **验证**：全部 45 项单元测试通过，重新签名构建并预热 ANE 缓存。

## 2026-12-16 声纹引擎切回原版 FP32 3D-Speaker CAM++（保留独立按需进程与 < 30MB 主进程）

### 改动原因
- 实测 CoreML INT8 固定 `T=200` 帧重复填充方案在真实麦克风短口令（「记一下」）上得分偏低（`0.15~0.21`）且响应不够跟手，且用户已有声纹档案是基于原版 ONNX 模型录制的。

### 改动内容
- **恢复原版 FP32 `sherpa-onnx` 3D-Speaker CAM++**：新建独立模块 `Sources/CSherpaOnnxBridge` 与 `Sources/SpeakerVerificationSherpa/SherpaSpeakerExtractor.swift`，使用原版动态变长输入与 C++ `kaldi-native-fbank`，彻底移除 `Sources/SpeakerVerificationCoreML`。
- **保持主进程极致轻量**：仅 `JotSpeakerHelper` 与测试目标链接 `SpeakerVerificationSherpa`，主进程 `MeetingFocusTodoApp` 仍为纯 AppKit 且零 ONNX/SwiftUI 依赖；`JotSpeakerHelper` 仅在口令命中时按需拉起（冷启动单次校验实测 `~203ms`，热态短句校验 `~15ms`），静默 `8s` 后自动退出归零。
- **降低采集缓冲延迟**：`AppleSpeechRecognizerService.swift` 音频采集 `installTap` 缓冲从 `4096` 调回 `2048`，并补充目标采样率启动日志。
- **打包与测试**：更新 `Package.swift`、`scripts/build-app.sh`（内置并签名 `libonnxruntime.dylib`、`libsherpa-onnx-c-api.dylib` 与 FP32 ONNX 模型）及 `VoiceprintTests.swift`（新增短口令「记一下」端到端声纹校验用例，全部 44 项测试通过）。

## 2026-12-16 精简模式改为展示最新 2 条未完成待办

- **核心筛选**：`MarkdownTodoDocument.compactChecklistPreview(from:limit:)` 由取最开始的 `prefix(limit)` 改为取最新的 `suffix(limit)`，勾选最新项后自动回补上一条未完成待办。
- **界面文案同步**：`MainWindowController.swift` 顶部计数与悬浮提示由「前 2 条」同步改为「最新 2 条」。
- **验证**：先更新 `MarkdownTodoDocumentTests.swift` 按 TDD 验证先红后绿，全量 44 项单测通过并重新打包重启 `dist/Jot.app`。

## 2026-12-16 修复久置后再次语音唤起迟钝与首句短口令误拒

### 根因（基于实测系统日志 `00:16:05 ~ 00:18:02`）
- 久停约 `100s` 后，声纹子进程已自动退出，首次说「记一下」命中约 `282ms` 冷启动；同时 `rmsThreshold = 0.005` 低于环境底噪，2 秒窗口中约 `1.48s` 被误判为有效人声，大量底噪稀释短口令声纹导致得分跌至 `0.192`（低于 `0.220`）被直接拒掉，用户只能停顿数秒后重新喊一次。
- 后台悬浮监听期间未声明 `ProcessInfo.beginActivity`，长时间未聚焦容易被 macOS App Nap 节流。

### 修复内容
- **底噪对比自适应 VAD（`AudioRingBuffer.swift`、`SpeakerVerificationCoordinator.swift`）**：新增 `SpeechActivityFilter.extractVoicedAudio` 及 `noiseFloorMultiplier = 1.9`，仅在 `p90` 与 `p15` 存在明显语音/底噪对比时动态抬高门限，既剔除前置环境底噪（防止短口令被底噪稀释与误判时长），又不裁切连续讲话和轻声人声；纯口令预检窗口收窄为 `1.6s`。
- **口令首字前缀提前预热 + 15s 闲置退出（`KeywordMatcher.swift`、`SpeakerVerificationCoordinator.swift`、`MeetingTodoViewModel.swift`）**：在监听空闲态检测到转写末尾出现口令前缀（如「特 / 特别 / 记 / 记一」）时异步拉起 `JotSpeakerHelper`，把 `~200ms` 冷启动隐藏在口令剩余音节期间，日常静默与普通闲聊仍保持 `0 MB`；闲置自动退出时间从 `8s` 调为 `15s`。
- **禁止监听期 App Nap（`MeetingTodoViewModel.swift`）**：监听开启期间持有 `.userInitiatedAllowingIdleSystemSleep` + `.latencyCritical` 活动令牌，停止监听或退出时立即释放。
- **验证**：新增 2 项单元测试覆盖噪声底自适应 VAD 与口令前缀检测，全量 46 项单测通过并重新打包重启 `dist/Jot.app`。

## 2026-12-16 修复首句「记一下」无反应与连续口令写入正文问题

### 根因（基于实测系统日志 `07:53:55 ~ 07:54:35` 与 `todos.md`）
- 三字短口令「记一下」（有效人声 `0.60~0.84s`，且未出现在旧录音声纹朗读句中）在冷态直接开口时，原版 FP32 模型对本人的实测得分为 `0.101~0.202`，低于 `0.220` 预检门槛而被静默延后，导致界面不弹框、用户误以为未触发；随后补说「特别关注 / 需要关注」时，状态机仍停留在前一条未关闭的记录中，直接把新口令拼进了待办正文（如 `[P2] 特别关注记一下`、`[P2] 特别关注`）。

### 修复内容
- **连续口令切换与去重（`KeywordMatcher.swift`、`VoiceTodoStateMachine.swift`）**：新增 `KeywordMatcher.findLeadingMatch`；捕获开头若紧跟新口令或重复口令（含流式识别中间单字过渡），自动切换为最新口令与优先级并跳过旧口令，不把口令写入正文；仅说多个口令无正文时超时静默取消；句子中段自然出现的口令词仍保持完整保留。
- **两级短口令预检（`VoiceprintProfile.swift`、`MeetingTodoViewModel.swift`）**：新增 `SpeakerVerificationPolicy.evaluateTriggerPreGate`，`< 0.95s` 短口令得分达到 `0.08`（远高于他人声音的 `-0.07`）即可立即弹出记录条并响提示音（临时放行，不享受落笔折扣），随后在正文达到 `>= 3` 字且 `>= 1.1s` 时后台复核并由落笔终检兜底拦截他人声音；同步在声纹录入朗读提示句补全三个触发口令。
- **验证**：新增 2 项连续口令切换/空取消单测并扩展预检策略单测，全量 48 项测试通过并重新打包重启 `dist/Jot.app`。

## 2026-12-16 新增「记录完成时播放提示音」设置开关

- **配置持久化（`AppConfiguration.swift`）**：新增向下兼容字段 `playCompletionSound: Bool`（默认 `true`），老配置文件自动兼容。
- **行为与设置页（`MeetingTodoViewModel.swift`、`PreferencesWindowController.swift`）**：在「偏好设置 → 口令与断句」增加「记录完成时播放提示音」开关，关闭后待办落笔完成不再播放 `Glass` 提示音。
- **验证**：按 TDD 新增 `playCompletionSound` 编解码与旧配置兼容单测，全量 49 项单测通过并重新打包重启 `dist/Jot.app`。

## 2026-12-16 精简模式隐藏左下角已记录内容提示

- **改动（`MeetingTodoViewModel.swift`、`MainWindowController.swift`）**：为 `showTemporaryNotice` 增加 `showInCompactMode` 控制，待办落笔完成（`已记录 [...]：...`）与手动添加通知不在精简模式左下角重复展示；完整视图与「已过滤他人声音 / 已复制全部内容」等操作提示不受影响。
- **验证**：全量 49 项单测通过并重新打包重启 `dist/Jot.app`。

## 2026-12-16 禁止未确认声纹的他人内容弹出记录框

### 根因（基于 `08:08:31` 实测日志）
- 此前短口令临时放行策略（`provisionalAllow`，门限 `0.08`）会让他人触发词（实测 `score = 0.157`）先弹出记录框并展示文字约 `2s`，随后复核未通过（`0.187 < 0.220`）再消失并提示「已过滤他人声音」，造成会议共享时误以为已记录。

### 修复内容
- **严格先确认本人再显示记录框（`VoiceprintProfile.swift`、`MeetingTodoViewModel.swift`）**：移除 `provisionalAllow`，声纹未通过预检门限前绝不显示记录框；预检门限微调为 `max(0.20, baseThreshold - 0.17)`（在 `0.38` 阈值下为 `0.21`，覆盖本人短口令 `0.217+`，完全挡住他人 `0.157~0.187`）。
- **静默过滤隐藏态他人触发**：未弹出过记录框即被预检拦截的他人发言直接静默取消，不再弹出误导性的「已过滤他人声音」条幅。
- **验证**：先更新 `VoiceprintTests.swift` 按 TDD 验证，全量 49 项单测通过并重新打包重启 `dist/Jot.app`。

## 2026-12-16 修复多人说话抢触发无反应、录制中他人文字混入与首遍「记一下」门槛偏紧

### 根因（基于 `08:13:48 ~ 08:17:08` 实测日志）
- **他人刚说完我紧接着喊口令无反应**：`08:13:48 / 08:14:27` 的 `1.6s` 预检窗口同时混入了前一段他人人声与后半段本人触发词（`voiced=1.22~1.56s`），向量被平均拉低至 `0.136~0.196` 被直接拒掉，直到再喊第二遍窗口才纯为本人声音。
- **记录框打开后他人文字持续混入页面**：`08:15:17` 本人触发开启记录框后，后续 `24s` 内他人持续发言（`91` 字）不断刷新静默计时器且中途未复检声纹，导致他人文字长时间显示在记录框里直到落笔终检才拦截。
- **独处首遍「记一下」差一点唤起**：现有 `voiceprint.json` 仍为前一天旧提示句（不含「记一下」）录制，`08:17:03` 首遍「记一下」（`0.66s`）实测 `0.205`，仅差 `0.005` 未过 `0.210` 预检线。

### 修复内容
- **尾部人声隔离复检（`AudioRingBuffer.swift`、`SpeakerVerificationCoordinator.swift`）**：新增 `SpeechActivityFilter.trailingVoicedSlice`；当预检窗口有效人声 `>= 1.10s` 且整段未过线时，追加一次仅截取末尾 `0.80s` 触发词人声的快速复检（约 `15ms`），把前段他人声音剥离掉，让他人说话期间直接喊口令一次唤起。
- **录制中实时声纹看守（`VoiceprintProfile.swift`、`MeetingTodoViewModel.swift`）**：新增 `SpeakerVerificationPolicy.evaluateMidCaptureSegment`，记录框打开期间每 `1.5s` 校验最近 `1.6s` 发言者；一旦检测到他人插话立即中断关闭记录框（若此前已录到本人确认正文则只保留并落笔本人那段，不混入他人文字）。
- **预检门限微调**：`triggerPreGateThreshold` 调整为 `max(0.19, baseThreshold - 0.19)`（`0.38` 阈值下为 `0.19`，仍高于实测他人 `0.157~0.187`，覆盖首遍本人「记一下」`0.205+`）。
- **验证**：新增 2 项单元测试覆盖录制中声纹看守与尾部人声切片，全量 51 项单测通过并重新打包重启 `dist/Jot.app`。

## 2026-12-16 发布 v1.0.0 本地安装与 DMG 打包脚本

- **版本与脚本**：将 `Resources/Info.plist` 版本号统一设为 `1.0.0`（build `1`），新增 `scripts/build-dmg.sh` 调用 `build-app.sh release` 与 `hdiutil` 生成标准拖拽安装镜像 `dist/Jot-1.0.0-arm64.dmg` 并自动校验完整性与 SHA-256。
- **文档与本机安装**：更新 `README.md` 补充 DMG 下载安装、首次打开解除隔离命令与源码安装步骤；将最新 `Jot.app` 安装到 `/Applications/Jot.app` 并启动验证。
