// Agent 引擎：单轮工具循环 + 目标续跑驱动（goal-round driver）
//
// 这是整个 App 的心脏。它做两件事：
//  1. 一次「模型 → 工具 → 模型」的 ReAct 循环（带审批、取消、流式）
//  2. dsh 式目标续跑：目标还 active 且 armed，就不断注入 <goal_round> 接着干，
//     直到模型拿到证据标记 complete、或轮次耗尽被置为 blocked(round-limit)
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../core/models.dart';
import '../core/util.dart' as util;
import 'llm.dart';
import 'native.dart';
import 'store.dart';
import 'tools.dart';

/// 与 dsh goal-round-driver 的 prompt.ts 同构的续跑提示
String renderGoalRoundPrompt(Goal g, int round) => '''<goal_round>
Objective: ${jsonEncode(g.objective)}
Round: $round/${g.maxRounds}

Continue working toward the objective in this same session. Treat the current workspace, tool results, and durable state as authoritative; inspect them instead of assuming earlier narration is still current. Make concrete progress and verify the result. Before claiming completion, gather evidence that the whole objective is achieved, read the current goal, and mark it complete. If work remains, leave the goal active for the next round. Follow the configured goal policy before reporting a blocker.
</goal_round>''';

enum EnginePhase { idle, thinking, streaming, tool, approval, continuing, error }

class AgentEngine extends ChangeNotifier {
  AgentEngine({required this.config});

  AppConfig config;
  Session? session;

  bool running = false;
  EnginePhase phase = EnginePhase.idle;
  String statusLine = '';

  /// 正在流式输出的助手消息（UI 直接读）
  ChatMessage? live;
  String get liveText => live?.text ?? '';
  String get liveReasoning => live?.reasoning ?? '';

  CancelToken? _cancel;
  Completer<bool>? _approvalCompleter;
  ApprovalRequest? pendingApproval;

  bool _stopRequested = false;

  /// 工具执行流水（UI 的「活动」面板）
  final List<String> activity = [];

  void Function(String kind, String message)? onLog;

  Future<bool> Function(ApprovalRequest req)? onApproval;

  // ------------------------------------------------------------------ 生命周期
  void attach(Session s) {
    if (running) return;
    session = s;
    live = null;
    phase = EnginePhase.idle;
    statusLine = '';
    notifyListeners();
  }

  Future<void> stop() async {
    _stopRequested = true;
    _cancel?.cancel();
    if (_approvalCompleter != null && !_approvalCompleter!.isCompleted) {
      _approvalCompleter!.complete(false);
    }
    statusLine = '正在停止…';
    notifyListeners();
  }

  void resolveApproval(bool ok) {
    if (_approvalCompleter != null && !_approvalCompleter!.isCompleted) {
      _approvalCompleter!.complete(ok);
    }
    pendingApproval = null;
  }

  // ------------------------------------------------------------------ 主入口
  Future<void> send(String text) async {
    final s = session;
    if (s == null) return;
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;

    final msg = ChatMessage(id: util.newId('m-'), role: MsgRole.user, text: trimmed, createdAt: DateTime.now());
    s.messages.add(msg);
    s.updatedAt = DateTime.now();
    if (s.title == '新会话' || s.title.isEmpty) {
      s.title = trimmed.length > 24 ? '${trimmed.substring(0, 24)}…' : trimmed;
    }
    await _persist();

    if (running) {
      activity.add('用户插话：${util.truncateMiddle(trimmed, 60)}');
      notifyListeners();
      return;
    }
    await _drive();
  }

  Future<void> _drive() async {
    running = true;
    _stopRequested = false;
    var autoRounds = 0;
    notifyListeners();
    try {
      while (!_stopRequested) {
        await _oneTurn();
        if (_stopRequested) break;

        final g = session?.goal;
        if (g == null) break;

        // 目标续跑驱动：只在 active + armed + 有余额时继续
        if (g.phase == GoalPhase.active && g.armed) {
          if (!config.autoContinue) {
            statusLine = '目标未完成，已暂停自动续跑（设置里可开启）';
            break;
          }
          if (g.roundsStarted >= g.maxRounds) {
            g.phase = GoalPhase.blocked;
            g.armed = false;
            g.blockedReason = GoalBlockReason(
              code: 'round-limit',
              message: '目标达到 ${g.maxRounds} 轮上限',
            );
            g.revision += 1;
            g.updatedAt = DateTime.now();
            await _persist();
            _log('goal', 'round-limit → blocked');
            break;
          }
          if (autoRounds >= config.maxAutoRounds) {
            statusLine = '本轮自动续跑已达上限（${config.maxAutoRounds} 轮），可继续发消息推进';
            break;
          }
          autoRounds++;
          g.roundsStarted += 1;
          g.revision += 1;
          g.updatedAt = DateTime.now();
          final round = g.roundsStarted;
          session!.roundLog.add(RoundNote(round: round, at: DateTime.now()));
          session!.messages.add(ChatMessage(
            id: util.newId('m-'),
            role: MsgRole.user,
            text: renderGoalRoundPrompt(g, round),
            createdAt: DateTime.now(),
            round: round,
            hidden: true,
          ));
          await _persist();
          phase = EnginePhase.continuing;
          statusLine = '目标续跑：第 $round/${g.maxRounds} 轮';
          activity.add('目标续跑 → 第 $round 轮');
          notifyListeners();
          continue;
        }
        break;
      }
    } catch (e) {
      phase = EnginePhase.error;
      statusLine = '引擎异常：$e';
      _log('error', '$e');
    } finally {
      running = false;
      live = null;
      if (phase != EnginePhase.error) {
        phase = EnginePhase.idle;
        statusLine = session?.goal?.canContinue == true ? '目标未完成，等待继续' : '';
      }
      await _persist();
      notifyListeners();
    }
  }

  // ------------------------------------------------------------------ 单轮循环
  Future<void> _oneTurn() async {
    final s = session!;
    final provider = config.active;
    if (!provider.ready) {
      _systemNote('供应商未配置：请到「设置 → 模型」填写 baseUrl 与模型名', isError: true);
      _stopRequested = true;
      return;
    }

    var steps = 0;
    while (steps < 48 && !_stopRequested) {
      steps++;
      _cancel = CancelToken();
      final assistant = ChatMessage(
        id: util.newId('m-'),
        role: MsgRole.assistant,
        createdAt: DateTime.now(),
        round: session!.goal?.roundsStarted ?? 0,
      );
      s.messages.add(assistant);
      live = assistant;
      phase = EnginePhase.thinking;
      statusLine = '思考中…';
      notifyListeners();

      final partial = <int, _PartialCall>{};
      final usage = Usage();
      var finished = false;
      String? errorText;

      final stream = LlmClient.I.chat(
        cfg: provider,
        messages: _buildApiMessages(s, provider),
        tools: Tools.apiSchemas(),
        cancel: _cancel,
      );

      await for (final ev in stream) {
        if (_stopRequested) break;
        if (ev is LlmText) {
          assistant.text += ev.text;
          phase = EnginePhase.streaming;
          statusLine = '生成中…';
          notifyListeners();
        } else if (ev is LlmReasoning) {
          assistant.reasoning += ev.text;
          notifyListeners();
        } else if (ev is LlmToolDelta) {
          final p = partial.putIfAbsent(ev.index, () => _PartialCall());
          if (ev.id != null && ev.id!.isNotEmpty) p.id = ev.id!;
          if (ev.name != null && ev.name!.isNotEmpty) p.name = ev.name!;
          p.args.write(ev.argumentsDelta);
          notifyListeners();
        } else if (ev is LlmDone) {
          usage.prompt = ev.usage.prompt;
          usage.completion = ev.usage.completion;
          finished = true;
        } else if (ev is LlmError) {
          errorText = ev.message;
        }
      }

      if (errorText != null) {
        assistant.error = true;
        assistant.text = (assistant.text.isEmpty ? '' : '${assistant.text}\n\n') + '⚠️ $errorText';
        s.usage.prompt += usage.prompt;
        s.usage.completion += usage.completion;
        _log('llm', errorText);
        live = null;
        phase = EnginePhase.error;
        statusLine = '模型调用失败';
        await _persist();
        notifyListeners();
        return;
      }

      // 组装工具调用
      final calls = <ToolCall>[];
      final indices = partial.keys.toList()..sort();
      for (final i in indices) {
        final p = partial[i]!;
        if (p.name.isEmpty) continue;
        Map<String, dynamic> args = {};
        final rawArgs = p.args.toString();
        if (rawArgs.trim().isNotEmpty) {
          try {
            args = (jsonDecode(rawArgs) as Map).cast<String, dynamic>();
          } catch (_) {
            args = {'__raw': rawArgs};
          }
        }
        calls.add(ToolCall(
          id: p.id.isEmpty ? util.newId('call-') : p.id,
          name: p.name,
          arguments: args,
          raw: rawArgs,
        ));
      }
      assistant.toolCalls = calls;
      s.usage.prompt += usage.prompt;
      s.usage.completion += usage.completion;
      live = null;
      await _persist();
      notifyListeners();

      if (calls.isEmpty) {
        if (!finished && !_stopRequested) {
          // 流断但没有工具调用：视为结束，避免死循环
          _log('llm', '流结束但没有 finish_reason');
        }
        return;
      }

      // 执行工具
      final ctx = ToolContext(
        sandbox: config.sandbox,
        mode: s.mode,
        session: s,
        log: _log,
        approve: _askApproval,
        persist: _persist,
      );
      final exec = ToolExecutor(ctx);
      for (final call in calls) {
        if (_stopRequested) break;
        phase = EnginePhase.tool;
        statusLine = '执行 ${call.name}…';
        activity.add('⚙ ${call.name}: ${util.truncateMiddle(call.argSummary, 100)}');
        notifyListeners();
        final result = await exec.run(call);
        s.messages.add(ChatMessage(
          id: util.newId('m-'),
          role: MsgRole.tool,
          toolCallId: call.id,
          toolName: call.name,
          text: result.capped,
          error: result.isError,
          createdAt: DateTime.now(),
          round: session!.goal?.roundsStarted ?? 0,
        ));
        _log('tool', '${call.name} → ${result.isError ? 'ERR' : 'ok'} ${util.truncateMiddle(result.output, 200)}');
        await _persist();
        notifyListeners();
      }

      // 若模型已经把目标标记完成，立即收手
      final g = s.goal;
      if (g != null && g.phase == GoalPhase.complete) {
        _log('goal', '模型报告完成，本轮结束');
        return;
      }
      if (_stopRequested) return;
    }

    if (steps >= 48) {
      _systemNote('单轮工具调用达到 48 步上限，已停止以避免失控。可以发「继续」接着干。');
    }
  }

  // ------------------------------------------------------------------ 消息构造
  List<Map<String, dynamic>> _buildApiMessages(Session s, ProviderConfig p) {
    final out = <Map<String, dynamic>>[];
    out.add({'role': 'system', 'content': _systemPrompt(s)});

    final history = <Map<String, dynamic>>[];
    for (final m in s.messages) {
      switch (m.role) {
        case MsgRole.user:
          history.add({'role': 'user', 'content': m.text});
          break;
        case MsgRole.assistant:
          if (m.text.trim().isEmpty && m.toolCalls.isEmpty) continue;
          final entry = <String, dynamic>{'role': 'assistant', 'content': m.text};
          if (m.toolCalls.isNotEmpty) {
            entry['tool_calls'] = m.toolCalls
                .map((c) => {
                      'id': c.id,
                      'type': 'function',
                      'function': {'name': c.name, 'arguments': c.raw.isEmpty ? jsonEncode(c.arguments) : c.raw},
                    })
                .toList();
          }
          history.add(entry);
          break;
        case MsgRole.tool:
          history.add({
            'role': 'tool',
            'tool_call_id': m.toolCallId ?? '',
            'content': m.text,
          });
          break;
        case MsgRole.system:
          history.add({'role': 'system', 'content': m.text});
          break;
      }
    }

    // 上下文裁剪：保留 system + 尾部若干条，并且在 assistant(tool_calls) 处切开
    final budget = (p.contextWindow * 0.55).round();
    var total = util.estimateTokens((out.first['content'] ?? '').toString());
    var start = history.length;
    while (start > 0) {
      final m = history[start - 1];
      final t = util.estimateTokens((m['content'] ?? '').toString()) + 40;
      if (total + t > budget) break;
      total += t;
      start--;
    }
    // 避免从 tool 消息开头（会丢配对）
    while (start < history.length && history[start]['role'] == 'tool') {
      start++;
    }
    final kept = history.sublist(start);
    if (start > 0) {
      out.add({
        'role': 'user',
        'content': '（更早的 ${start} 条消息为节省上下文已折叠。如需细节，用工具重新读取工作区。）',
      });
    }
    out.addAll(kept);
    return out;
  }

  String _systemPrompt(Session s) {
    final sb = config.sandbox;
    final mode = s.mode;
    final ws = sb.workspacePath.isEmpty ? '（未设置工作区）' : sb.workspacePath;
    final memory = _memoryCache;
    final g = s.goal;

    return '''你是 Forge，一个运行在 Android 设备上的本地 AI Agent（类似 WorkBuddy / DeepSeek Harness / Codex）。
你能读写真实文件、执行真实 shell 命令、调用外部接口，并把事情做完 —— 不是只给建议。

# 运行环境
- 工作区：$ws
- 沙箱：${sb.jailEnabled ? '文件访问限制在工作区内' : '允许访问工作区外路径'}；网络：${sb.networkEnabled ? '允许' : '禁止'}；默认执行身份：${sb.runner.label}
- 当前模式：${mode.label} —— ${mode.hint}
- 设备：Android（提权可用 Shizuku / root，见 device_info 工具）

# 工作方式
1. 先看清现状再动手：用 list_dir / read_file / grep / shell 确认事实，不要凭想象改代码。
2. 写文件前先读；改文件优先用 edit_file 做精确替换，整文件覆盖用 write_file。
3. 一次把相关的命令合并执行，别把「先 ls 再 cd 再 ls」拆成十轮。
4. 拿证据再下结论：命令输出、退出码、文件内容、测试结果。禁止声称「已完成」而没验证。
5. 长任务用 todo_write 维护清单，让用户看到进度。
6. 回答简洁：先给结论，再给关键证据，不要复述工具输出全文。
7. 遇到需要用户决策的点，一句话说明选择与建议，然后继续做能做的部分。

# 目标（goal）策略
- 只有当人类要求一个需要多轮推进、且能验证是否完成的目标时，才调用 goal_create；单轮小活不要建目标。
- 更新目标前必须先 goal_get，复制准确的 goal_id 与 revision（CAS，过期会被拒绝）。
- 只有 objective 真正达成才能 action=complete；完成前必须收集证据。
- 同一个阻塞条件连续 3 轮以上仍未解决，才允许 action=blocked，并写明具体阻塞条件。难度高、不确定、活还没干完，都不算阻塞。
- 目标 active 且 armed 时，系统会自动注入 <goal_round> 续跑提示：把它当作「继续干」的指令，不是用户的新需求。

# 当前目标
${g == null ? '（无）' : '- id ${g.id} @rev ${g.revision} · phase ${g.phase.name} · 轮次 ${g.roundsStarted}/${g.maxRounds}\n- objective: ${g.objective}${g.blockedReason == null ? '' : '\n- blocked: ${g.blockedReason!.code} — ${g.blockedReason!.message}'}'}
${memory.trim().isEmpty ? '' : '\n# 长期记忆（工作区 .forge/MEMORY.md）\n${util.truncateTail(memory, 3000)}'}
${config.systemPromptExtra.trim().isEmpty ? '' : '\n# 用户附加要求\n${config.systemPromptExtra}'}
''';
  }

  String _memoryCache = '';

  Future<void> reloadMemory() async {
    final ws = config.sandbox.workspacePath;
    if (ws.isEmpty) {
      _memoryCache = '';
      return;
    }
    final f = await Native.I.readFile('$ws/.forge/MEMORY.md');
    _memoryCache = f.exists ? f.content : '';
  }

  // ------------------------------------------------------------------ 审批
  Future<bool> _askApproval(ApprovalRequest req) async {
    if (session?.mode == AgentMode.yolo) return true;
    if (onApproval == null) return false;
    pendingApproval = req;
    phase = EnginePhase.approval;
    statusLine = '等待批准：${req.tool}';
    notifyListeners();
    _approvalCompleter = Completer<bool>();
    final result = await _approvalCompleter!.future;
    _approvalCompleter = null;
    pendingApproval = null;
    phase = EnginePhase.tool;
    notifyListeners();
    _log('approval', '${req.tool} → ${result ? 'allow' : 'deny'}');
    return result;
  }

  // ------------------------------------------------------------------ 杂项
  void _systemNote(String text, {bool isError = false}) {
    session?.messages.add(ChatMessage(
      id: util.newId('m-'),
      role: MsgRole.system,
      text: text,
      error: isError,
      createdAt: DateTime.now(),
    ));
    if (isError) phase = EnginePhase.error;
    statusLine = text;
    _persist();
    notifyListeners();
  }

  void _log(String kind, String message) {
    activity.add('[$kind] $message');
    if (activity.length > 400) activity.removeRange(0, activity.length - 400);
    onLog?.call(kind, message);
    Store.I.appendLog('$kind: $message');
  }

  Future<void> _persist() async {
    final s = session;
    if (s == null) return;
    s.updatedAt = DateTime.now();
    await Store.I.saveSession(s);
  }

  Future<void> clearActivity() async {
    activity.clear();
    notifyListeners();
  }
}

class _PartialCall {
  String id = '';
  String name = '';
  final StringBuffer args = StringBuffer();
}
