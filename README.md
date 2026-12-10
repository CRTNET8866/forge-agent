# Forge Agent

[![支持作者](https://img.shields.io/badge/支持作者-来%20KE1%20工具站-ff6b6b?style=flat-square)](https://ketool.club/support?from=github-forge-agent)

[![test](https://github.com/CRTNET8866/forge-agent/actions/workflows/test.yml/badge.svg)](https://github.com/CRTNET8866/forge-agent/actions/workflows/test.yml)

> 跑在 Android 手机上的本地 AI Agent：能真实读写文件、执行 shell 命令、调用 HTTP，
> 把活干完再汇报，而不是只给建议。Flutter + Kotlin，单 APK，无需 root。

[English](#english) · [截图/演示](#界面) · [快速开始](#快速开始) · [构建](#构建) · [安全边界](#安全边界)

---

## 它是什么

一个装在自己手机上的 agent 客户端。模型走任何 **OpenAI 兼容** 接口（DeepSeek / OpenAI /
Moonshot / 智谱 / 通义 / SiliconFlow / Ollama / 自建网关都行），工具在**本机真实执行**：

- **文件**：`read_file` / `write_file` / `edit_file` / `list_dir` / `grep` / `glob`
- **Shell**：`shell`，可选三种身份 —— App 沙箱、**Shizuku（uid 2000，等同 adb shell）**、root
- **网络**：`http_fetch`
- **目标**：`goal_create/get/update` + 自动续跑（目标没完成就不断注入下一轮，直到交付或轮次耗尽）
- **记忆**：工作区 `.forge/MEMORY.md` 长期记忆，跨会话保留

界面四个页签：**对话 / 目标 / 文件 / 设置**。对话页支持工具卡片、思考过程折叠、
一键回到底部、长任务保持唤醒。

## 主要特性

| 能力 | 说明 |
|---|---|
| 多供应商 | 任意 OpenAI 兼容端点；`stream` + `tools` + 思考内容都直通 |
| 真实执行 | Shell / 文件 / HTTP 全部走本机原生桥（Kotlin MethodChannel） |
| Shizuku 提权 | 公开链路 `Shizuku.getBinder()` → `IShizukuService.newProcess`，失败按 `shizuku → su → app` 降级并把原因写进 stderr |
| 目标续跑 | 同 dsh goal-round：`<goal_round>` 注入、CAS 更新、轮次上限、blocked 判定 |
| 沙箱开关 | 限制文件访问在工作区内、禁网、命令黑/白名单、需批准模式 |
| 自检 | 设置里一键「Shizuku 自检」，实测 `id` 并给出版本/授权/绑定/耗时 |

## 快速开始

```bash
# 1) 环境：Flutter 3.27+ / JDK 17+ / Android SDK 34+（minSdk 24）
cd app
flutter pub get

# 2) 直接跑（手机开 USB 调试）
flutter run --release

# 3) 只出包
flutter build apk --release --target-platform android-arm64
# 产物：app/build/app/outputs/flutter-apk/app-release.apk
```

装好后：设置 → 模型供应商 → 选一个填 `baseUrl` / `model` / `apiKey`（或本地网关留空 Key）。

| 场景 | baseUrl | 示例模型 |
|---|---|---|
| DeepSeek 官方 | `https://api.deepseek.com/v1` | `deepseek-chat` |
| OpenAI | `https://api.openai.com/v1` | `gpt-4o-mini` |
| Moonshot | `https://api.moonshot.cn/v1` | `moonshot-v1-8k` |
| 智谱 GLM | `https://open.bigmodel.cn/api/paas/v4` | `glm-4-plus` |
| 局域网 Ollama | `http://192.168.x.x:11434/v1` | `qwen2.5:7b` |
| 自建网关 | 你自己的地址 | 任意 |

### 可选：和令牌工具配合，免手填 Key

配套工具 [workbuddy-token-tool](https://github.com/CRTNET8866/workbuddy-token-tool) 能从本机客户端
只读取出你自己的 access token。把取到的令牌放到手机的 `Download/wb-token.txt`：

```bash
adb push token.txt /sdcard/Download/wb-token.txt
```

App 启动时会自动读取它、写进对应的供应商配置，然后把文件删掉（只读一次，不留在下载目录）。
不想要这个行为就把 `lib/services/store.dart` 里的 `_importTokenFile` 调用去掉。

## Shizuku（可选，但不是必需的）

不装 Shizuku 也能用（`app` 身份 + 所有文件访问）；装了就能以 `shell` 跑 `pm`、`settings`、
`dumpsys` 这类命令。

1. 装 [Shizuku](https://shizuku.rikka.app/)，用「无线调试」或 adb 启动服务；
2. 本 App 设置 → 系统权限 → 请求 Shizuku 授权，在弹窗里允许；
3. 点「Shizuku 自检」确认 `实测 id` 返回 `uid=2000(shell)`。

实现注意（踩过的坑，供参考）：`Shizuku.newProcess` 在 api 13.1.5 里是 `private`，
release 构建的 R8 会把它当死代码删掉，反射永远找不到；所以这里直接走公开的
`Shizuku.getBinder()` + `IShizukuService.Stub.asInterface()`，自己实现一个 `Process` 包装
`IRemoteProcess`。另外 App 私有目录对 shell 不可访问，特权身份的 cwd 会避开
`/data/user/<pkg>` 并回退到 `/data/local/tmp`。

## 目录结构

```
app/
├─ lib/
│  ├─ core/        models / theme / util
│  ├─ services/    engine（Agent 循环）、llm（流式客户端）、tools、native、store
│  ├─ state/       AppState（配置 + 会话 + 目标）
│  └─ ui/          home / chat / goal / files / settings / logs
├─ android/app/src/main/kotlin/com/forgeagent/forge/
│  ├─ MainActivity.kt     MethodChannel 注册
│  ├─ NativeBridge.kt     文件 / 存储 / 唤醒 / 分享 / Shizuku 授权
│  └─ ShellExec.kt        三种身份执行 + 身份阶梯降级 + 自检
└─ test/          Dart 单测（目标状态机、工具函数）
```

## 开发

```bash
bash scripts/check.sh        # pub get + analyze + test，一条命令跑完 CI 同款检查
```

## 构建

```bash
export ANDROID_HOME=/path/to/android-sdk
export JAVA_HOME=/path/to/jdk17
cd app
flutter pub get
flutter analyze      # 0 error
flutter test         # 单测
flutter build apk --release --target-platform android-arm64
```

产物用 debug 证书签名，可直接 `adb install -r` 安装；上架 Google Play 需自行换签名。

## 安全边界

- 这是一个**真能动你手机**的 agent。默认「全权」模式不拦截任何命令，请自己控制提示词与模型。
- 令牌只存在 App 私有目录（`config.json`），不会上传；不要把它提交进仓库或分享截图。
- `MANAGE_EXTERNAL_STORAGE` 是为了读写 `/sdcard` 全目录；不授权也能用，只是受分区存储限制。
- 与本项目无关的第三方服务（模型供应商）的使用条款、额度、风控由使用者自负。

## License

MIT（见 `LICENSE`）。

本项目与 DeepSeek、WorkBuddy 等任何公司均无关联，仅为个人自用客户端。

---

<a id="english"></a>
## English

A local Android AI agent: any OpenAI-compatible endpoint, real file/shell/HTTP tools on-device,
optional Shizuku (shell uid 2000) or root execution, goal auto-continuation, and a Flutter UI.

```bash
cd app && flutter pub get && flutter build apk --release --target-platform android-arm64
```

Configure a provider (base URL / model / API key) in Settings, then chat. No telemetry,
no third-party backend; keys stay in app-private storage. MIT licensed.

## 支持作者

这个项目是 MIT 开源、完全免费的。如果它帮你省了时间，欢迎来 **[KE1 工具站](https://ketool.club/support?from=github-forge-agent)** 看看 ——
那里有几个我每天在用的工具：教育教学资源下载、琴谱下载、PDF 加水印，免费的直接用，
付费的按积分算，就当请我喝杯咖啡。

不花钱的支持同样有用：⭐ Star 这个仓库、提 Issue 报 Bug、把项目转给用得上的人。
