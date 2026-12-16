# Jot

面向 Mac 会议场景的轻量悬浮待办应用：采用 **Hallmark Editorial** 纸墨印刷美学，基于 macOS 原生离线语音识别（`SpeechAnalyzer`）与开源本地声纹识别（`sherpa-onnx` + `3D-Speaker CAM++`），**全程本地运行，不调用任何大模型**。

## 核心能力
- **始终置顶且飞书共享可见**：窗口置顶于所有应用之前（`NSWindow.level = .floating`），跨全屏与多桌面空间常驻，并显式允许屏幕捕获（`sharingType = .readOnly`）。飞书共享整个桌面或单独共享 `Jot` 窗口时，参会人即可清晰看到实时待办。
- **本人声纹过滤（可选开启）**：在偏好设置中录制 6 秒本人语音，本地提取 192 维 `3D-Speaker CAM++` 特征向量（不保存原录音），开启后仅识别本人发言，自动忽略会议他人与外放回声。
- **口令触发与 P0/P1/P2 分级**：说出对应口令自动截取后续发言落盘为 `- [ ] [HH:mm:ss] [P0] ...`（默认 `P0` 特别关注/重点关注、`P1` 需要关注、`P2` 记一下），支持静默停顿自动落笔与结束口令提前落笔。
- **纸墨清单与 Markdown 原文同步**：勾选完成的待办自动从清单页隐藏，原文完整归档在 `~/Documents/MeetingFocusTodo/todos.md` 与 `Markdown` 源码视图中。

## 构建与运行

```bash
# 下载开源声纹库与 3D-Speaker 模型（首次执行）
./scripts/fetch-voiceprint-deps.sh

# 运行单元测试（含真实 3D-Speaker 声纹区分测试）
swift test

# 打包为内置图标、动态库与模型的独立 Jot.app
./scripts/build-app.sh

# 启动应用
open dist/Jot.app
```
