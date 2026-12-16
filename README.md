# Jot

面向 Mac 会议场景的轻量悬浮待办应用：采用 **Hallmark Editorial** 纸墨印刷美学与纯 AppKit 轻量架构（待机约 `22 MB`），基于 macOS 原生离线语音识别（`SpeechAnalyzer`）与开源本地声纹识别（`sherpa-onnx` + 原版 FP32 `3D-Speaker CAM++`），**全程本地运行，不调用任何大模型**。

## 核心能力
- **始终置顶且飞书共享可见**：窗口置顶于所有应用之前（`NSWindow.level = .floating`），跨全屏与多桌面空间常驻，并显式允许屏幕捕获（`sharingType = .readOnly`）。飞书共享整个桌面或单独共享 `Jot` 窗口时，参会人即可清晰看到实时待办。
- **精简模式与完整视图（`⇧⌘M`）**：精简模式仅展示最新 2 条未完成待办与紧凑实时记录条，不遮挡会议画面；一键展开可切换「清单 / 原文」完整视图。
- **只听我说（本地声纹过滤，可选开启）**：在偏好设置中录制 6 秒本人语音，本地提取 192 维 `3D-Speaker CAM++` 特征向量（不保存原录音）；声纹校验在独立按需子进程中运行，闲置后自动退出释放内存。
- **口令触发与 P0/P1/P2 分级**：说出对应口令自动截取后续发言落盘为 `- [ ] [HH:mm:ss] [P0] ...`（默认 `P0` 特别关注/重点关注、`P1` 需要关注、`P2` 记一下），支持静默停顿自动落笔、结束口令提前落笔与落笔提示音开关。
- **纸墨清单与 Markdown 原文同步**：勾选完成的待办自动从清单页隐藏，原文完整归档在 `~/Documents/MeetingFocusTodo/todos.md` 与「原文」视图中。

## 下载安装（推荐）

> **系统要求**：Apple Silicon（M 系列芯片，`arm64`），macOS 14.0 及以上（macOS 26 离线 `SpeechAnalyzer` 体验最佳，macOS 14–15 自动回退系统离线识别）。

1. 前往 [Releases](https://github.com/letany/jot/releases) 下载最新 `Jot-x.y.z-arm64.dmg`。
2. 双击打开 `.dmg`，将 `Jot.app` 拖入右侧 `Applications`（应用程序）文件夹。
3. **首次打开说明**：当前版本未购买 Apple 付费开发者公证（使用 ad-hoc 签名）。如果 macOS 提示“无法验证开发者”或“已损坏”，在终端执行一次解除隔离命令即可正常打开：

```bash
xattr -cr /Applications/Jot.app
```

4. 打开 `Jot` 后按系统提示授予「麦克风」权限；如需在会议中仅记录本人声音，打开右上角 `••• → 偏好设置` 录制 6 秒本人声音并开启「只听我说」。

## 从源码构建与本地安装

```bash
# 1. 下载开源声纹动态库与 3D-Speaker CAM++ 模型（首次执行）
./scripts/fetch-voiceprint-deps.sh

# 2. 运行单元测试（含真实 3D-Speaker 声纹区分测试）
swift test

# 3. 打包独立 Jot.app
./scripts/build-app.sh release

# 4. 安装到本机应用程序目录（随时通过聚焦搜索或 Dock 打开）
ditto dist/Jot.app /Applications/Jot.app
open /Applications/Jot.app

# 5. 制作可供分发的 DMG 安装镜像（输出在 dist/Jot-<version>-arm64.dmg）
./scripts/build-dmg.sh
```
