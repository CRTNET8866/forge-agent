# Forge Agent 架构

## 分层

```
lib/
├─ main.dart                 入口：启动、主题、路由
├─ core/
│  ├─ models.dart            Goal / Session / ChatMessage / ProviderConfig / SandboxConfig
│  ├─ theme.dart             Material 3 主题
│  └─ util.dart              路径、正则、截断、token 估算
├─ services/
│  ├─ native.dart            MethodChannel 封装（文件/Shell/Shizuku/权限/唤醒锁）
│  ├─ store.dart             JSON 落盘：config.json / sessions/*.json / logs/run.log
│  ├─ llm.dart               OpenAI 兼容 SSE 流式客户端（纯 dart:io）
│  ├─ tools.dart             工具 schema + 沙箱策略 + 执行器
│  └─ engine.dart            ReAct 循环 + 目标续跑驱动（goal-round driver）
├─ state/
│  └─ app_state.dart         全局状态、目标操作、审批对话框
└─ ui/                       对话 / 目标 / 文件 / 设置 / 日志 五页
android/app/src/main/kotlin/com/forgeagent/forge/
├─ MainActivity.kt           Activity + onActivityResult 转发
├─ NativeBridge.kt           MethodChannel 实现（含 SAF 目录、权限、唤醒锁）
└─ ShellExec.kt              三种身份执行 shell（超时/截断/双流）
```

零第三方 Flutter 插件：网络用 `dart:io`，文件与 Shell 走原生，避免任何 pub 插件版本风险。

## Agent 循环（engine.dart）

```
send(text)
  └─ 追加 user 消息 → 落盘
  └─ _drive()
       while 未停止:
         _oneTurn()                      # 一次模型回合
           循环（≤48 步）:
             构建 messages（system + 历史裁剪 + 工具结果）
             LLM 流式（text / reasoning / tool_calls）
             有 tool_calls → 策略检查 → 审批 → 执行 → 追加 tool 消息 → 继续
             无 tool_calls → 回合结束
         目标驱动:
           若 goal.phase==active && armed:
             roundsStarted >= maxRounds → blocked(round-limit) → break
             autoRounds >= 上限 → break（提示用户继续）
             否则 roundsStarted++，注入 <goal_round> 隐藏 user 消息 → 继续 while
           否则 break
```

关键点：
- **续跑提示是隐藏的 user 消息**，仍会进模型上下文（与 dsh 一致：goal round 是一条 goal-sourced user message）。
- **单回合步数上限 48**，防止模型在一步里失控地无限调工具。
- **取消**：`CancelToken` + 审批 Completer 一并放开；停止后 phase 归位。
- **插话（steer）**：运行中收到的用户消息直接进历史，工具批次结束后下一轮模型调用自然看到。

## 沙箱策略（tools.dart / Policy）

三道闸门，全部是用户可编辑的正则清单：

| 闸门 | 行为 |
|---|---|
| 黑名单 `denyPatterns` | 命中即拒绝（默认含 `rm -rf /`、`mkfs`、`dd of=/dev/*`、`shutdown`、`curl|sh`、`pm uninstall`…） |
| 白名单 `allowPatterns` | 非空时只允许命中项 |
| 批准 `approvalPatterns` | 命中则弹审批（`rm`、`mv`、`chmod`、`git push`、包管理、重定向写、`su`…） |

路径闸门：`resolvePath()` 把相对路径拼到工作区，再 `isInside()` 检查牢笼；越界抛 `ToolDenied`。

模式闸门：
- 问答：禁止任何执行与写入
- 计划：仅只读命令（且不许重定向），禁止写文件
- 代理：写入/危险命令需审批
- 全权：不询问（风险自负）

## 权限模型（无 root）

```
App UID (u0_aXXX)
  ├─ 私有目录：/data/data/com.forgeagent.forge/files   （配置、会话）
  ├─ SAF 目录：ACTION_OPEN_DOCUMENT_TREE + takePersistableUriPermission
  │            tree uri → primary:/XXXX-XXXX: 映射成真实路径，否则提示
  ├─ 所有文件访问：MANAGE_EXTERNAL_STORAGE → /sdcard 直读直写，shell 也会跟着有权限
  ├─ Shizuku：Shizuku.newProcess(...) → 以 shell(uid 2000) 执行，等同 adb shell
  └─ Root：su -c（存在即列出）
```

`ShellExec` 是唯一执行点，统一做：超时 kill、stdout/stderr 双流读、按 `maxOutputBytes` 截断、
返回 runner 与耗时，便于审计。

## 数据格式

`config.json`：providers / activeProviderId / sandbox / 行为开关
`sessions/<id>.json`：messages[]（含 tool_calls/tool 结果）、goal、todos、usage、roundLog
`logs/run.log`：工具调用与 LLM 错误流水（>2MB 自动滚一份 `run.log.1`）
`<workspace>/.forge/MEMORY.md`：长期记忆，注进 system prompt

## 与 dsh 的对应关系

| dsh | Forge |
|---|---|
| `ctx.goals`（GoalService） | `AppState` 的 goal 方法 + `Session.goal` |
| `tool-goal`（get/create/update） | `tools.dart` 的 `goal_get/goal_create/goal_update` |
| `goal-round-driver` + `prompt.ts` | `engine.dart` 的 `_drive()` + `renderGoalRoundPrompt()` |
| `command-goal`（`/goal`） | 目标页 + 顶部目标条 |
| 会话事件 `goal/change` | `Session.roundLog` + `store` 落盘 |
| `blockedAfterConsecutiveRounds: 3` | `consecutiveBlocked` 计数，同一阈值 |
