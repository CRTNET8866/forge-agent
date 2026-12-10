// 对话页：消息流 + 目标条 + 输入区 + 活动面板
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/models.dart';
import '../services/engine.dart';
import '../state/app_state.dart';
import 'goal_page.dart';
import 'widgets.dart';

class ChatPage extends StatefulWidget {
  const ChatPage({super.key, required this.state});
  final AppState state;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final _inputFocus = FocusNode();
  int _lastLen = 0;
  /// 用户是否被"甩"在了上方（决定要不要显示回到底部的按钮）
  bool _showJump = false;

  @override
  void initState() {
    super.initState();
    widget.state.engine.onApproval = widget.state.showApproval;
    widget.state.engine.addListener(_onEngine);
    _scroll.addListener(_onScroll);
    _scrollToBottom();
  }

  @override
  void dispose() {
    widget.state.engine.removeListener(_onEngine);
    _input.dispose();
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  void _onEngine() {
    final s = widget.state.active;
    final len = (s?.messages.length ?? 0) + (widget.state.engine.liveText.length);
    if (len != _lastLen) {
      _lastLen = len;
      _scrollToBottom();
    }
    if (mounted) setState(() {});
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    // 离底部超过一屏的 1/4 才出现，轻微上滑不打扰
    final away = pos.maxScrollExtent - pos.pixels > 260 && pos.maxScrollExtent > 320;
    if (away != _showJump) setState(() => _showJump = away);
  }

  void _scrollToBottom({bool force = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final pos = _scroll.position;
      if (force || pos.maxScrollExtent - pos.pixels < 420) {
        if (_showJump && mounted) setState(() => _showJump = false);
        _scroll.animateTo(
          pos.maxScrollExtent + 200,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty) return;
    _input.clear();
    _scrollToBottom(force: true);
    final st = widget.state;
    if (st.config.keepAwake) st.toggleWakelock(true);
    await st.engine.send(text);
    if (st.config.keepAwake && !st.engine.running) st.toggleWakelock(false);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final st = widget.state;
    final s = st.active;
    final engine = st.engine;

    if (s == null) {
      return const Center(child: CircularProgressIndicator());
    }

    return Column(
      children: [
        _Header(state: st, session: s),
        if (s.goal != null)
          GoalBar(
            goal: s.goal!,
            onOpen: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => GoalPage(state: st)),
            ),
            onPause: () => st.goalPause(),
            onResume: () => st.goalResume(),
            onContinue: () => st.continueGoal(),
          ),
        if (s.todos.isNotEmpty) _TodoStrip(todos: s.todos),
        Expanded(
          child: Stack(
            children: [
              Positioned.fill(
                child: s.messages.isEmpty && !engine.running
                    ? _EmptyState(state: st)
                    : ListView.builder(
                        controller: _scroll,
                        padding: const EdgeInsets.fromLTRB(12, 10, 12, 16),
                        itemCount: s.messages.length + (engine.running && engine.live == null ? 1 : 0),
                        itemBuilder: (c, i) {
                          if (i >= s.messages.length) {
                            return _ThinkingTile(status: engine.statusLine, phase: engine.phase);
                          }
                          final m = s.messages[i];
                          return MessageBubble(
                            message: m,
                            showReasoning: st.config.showReasoning,
                            onRetry: m.role == MsgRole.assistant && !engine.running && i == s.messages.length - 1
                                ? () => _retry(s)
                                : null,
                          );
                        },
                      ),
              ),
              JumpToBottom(
                visible: _showJump,
                onTap: () => _scrollToBottom(force: true),
              ),
            ],
          ),
        ),
        _InputBar(
          controller: _input,
          focus: _inputFocus,
          state: st,
          running: engine.running,
          onSend: _send,
          onStop: () async {
            await engine.stop();
            if (mounted) setState(() {});
          },
        ),
      ],
    );
  }

  Future<void> _retry(Session s) async {
    // 去掉最后一条助手消息，用同一条用户输入重试
    if (s.messages.isNotEmpty && s.messages.last.role == MsgRole.assistant) {
      s.messages.removeLast();
    }
    String? lastUser;
    for (final m in s.messages.reversed) {
      if (m.role == MsgRole.user && !m.hidden) {
        lastUser = m.text;
        break;
      }
    }
    if (lastUser == null) return;
    s.messages.removeWhere((m) => m.role == MsgRole.user && m.text == lastUser && !m.hidden);
    await widget.state.engine.send(lastUser);
  }
}

// ---------------------------------------------------------------------------
class _Header extends StatelessWidget {
  const _Header({required this.state, required this.session});
  final AppState state;
  final Session session;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final p = state.config.active;
    final sb = state.config.sandbox;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: BoxDecoration(
        color: Theme.of(context).appBarTheme.backgroundColor,
        border: Border(bottom: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.4))),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(session.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                const SizedBox(height: 3),
                Row(
                  children: [
                    Pill(p.name, icon: Icons.memory_rounded),
                    const SizedBox(width: 6),
                    Pill(
                      session.mode.label,
                      color: session.mode == AgentMode.yolo ? scheme.error : scheme.tertiary,
                      icon: session.mode == AgentMode.yolo ? Icons.lock_open_rounded : Icons.tune_rounded,
                    ),

                    const SizedBox(width: 6),
                    if (sb.workspacePath.isEmpty)
                      const Pill('无工作区', color: Colors.orangeAccent, icon: Icons.folder_off_outlined)
                    else
                      Flexible(
                        child: Text(
                          sb.workspaceLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert_rounded, size: 20),
            onSelected: (v) async {
              if (v == 'activity') {
                _showActivity(context, state);
              } else if (v == 'rename') {
                _rename(context, state);
              } else if (v == 'export') {
                final text = _exportMarkdown(session);
                await Clipboard.setData(ClipboardData(text: text));
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('已复制完整对话（Markdown）到剪贴板')),
                  );
                }
              } else if (v == 'goal') {
                Navigator.of(context).push(MaterialPageRoute(builder: (_) => GoalPage(state: state)));
              } else if (v.startsWith('mode:')) {
                state.setMode(AgentMode.values.firstWhere((m) => m.name == v.substring(5)));
              }
            },
            itemBuilder: (c) => [
              const PopupMenuItem(value: 'goal', child: Text('目标面板')),
              const PopupMenuItem(value: 'activity', child: Text('运行活动')),
              const PopupMenuItem(value: 'rename', child: Text('重命名会话')),
              const PopupMenuItem(value: 'export', child: Text('导出为 Markdown')),
              const PopupMenuDivider(),
              for (final m in AgentMode.values)
                PopupMenuItem(
                  value: 'mode:${m.name}',
                  child: Row(
                    children: [
                      if (session.mode == m) const Icon(Icons.check, size: 15) else const SizedBox(width: 15),
                      const SizedBox(width: 6),
                      Text('${m.label}模式'),
                    ],
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  void _showActivity(BuildContext context, AppState st) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => SizedBox(
        height: MediaQuery.of(c).size.height * 0.6,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  const Text('运行活动', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                  const Spacer(),
                  TextButton(
                    onPressed: () {
                      st.engine.clearActivity();
                      Navigator.of(c).pop();
                    },
                    child: const Text('清空'),
                  ),
                ],
              ),
            ),
            Expanded(
              child: st.engine.activity.isEmpty
                  ? const Center(child: Text('还没有执行记录'))
                  : ListView.builder(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      itemCount: st.engine.activity.length,
                      itemBuilder: (_, i) {
                        final a = st.engine.activity[st.engine.activity.length - 1 - i];
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3),
                          child: Text(a, style: kCodeFont.copyWith(fontSize: 11.5)),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  void _rename(BuildContext context, AppState st) {
    final ctl = TextEditingController(text: session.title);
    showDialog(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('重命名会话'),
        content: TextField(controller: ctl, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('取消')),
          FilledButton(
            onPressed: () {
              st.renameSession(session, ctl.text.trim().isEmpty ? session.title : ctl.text.trim());
              Navigator.pop(c);
            },
            child: const Text('保存'),
          ),
        ],
      ),
    );
  }

  String _exportMarkdown(Session s) {
    final b = StringBuffer('# ${s.title}\n\n');
    if (s.goal != null) {
      b.writeln('> 目标：${s.goal!.objective}（${s.goal!.phase.name}, ${s.goal!.roundsStarted}/${s.goal!.maxRounds}）\n');
    }
    for (final m in s.messages) {
      if (m.hidden) continue;
      switch (m.role) {
        case MsgRole.user:
          b.writeln('## 用户\n\n${m.text}\n');
          break;
        case MsgRole.assistant:
          if (m.text.trim().isNotEmpty) b.writeln('## Forge\n\n${m.text}\n');
          for (final c in m.toolCalls) {
            b.writeln('> 工具 ` ${c.name} `: ${c.argSummary}\n');
          }
          break;
        case MsgRole.tool:
          b.writeln('```\n${m.text}\n```\n');
          break;
        case MsgRole.system:
          b.writeln('> ${m.text}\n');
          break;
      }
    }
    return b.toString();
  }
}

// ---------------------------------------------------------------------------
class _TodoStrip extends StatelessWidget {
  const _TodoStrip({required this.todos});
  final List<TodoItem> todos;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final done = todos.where((t) => t.done).length;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
        border: Border(bottom: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.3))),
      ),
      child: Row(
        children: [
          Icon(Icons.checklist_rounded, size: 14, color: scheme.tertiary),
          const SizedBox(width: 6),
          Text('$done/${todos.length}', style: TextStyle(fontSize: 11.5, color: scheme.tertiary)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              todos.firstWhere((t) => !t.done, orElse: () => todos.last).text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }
}

class _ThinkingTile extends StatelessWidget {
  const _ThinkingTile({required this.status, required this.phase});
  final String status;
  final EnginePhase phase;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final label = status.isEmpty ? '思考中…' : status;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
      child: Row(
        children: [
          SizedBox(
            width: 13,
            height: 13,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: phase == EnginePhase.error ? scheme.error : scheme.primary,
            ),
          ),
          const SizedBox(width: 9),
          Text(label, style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final sb = state.config.sandbox;
    final ready = state.config.active.ready && sb.workspacePath.isNotEmpty;
    final items = <_Suggest>[
      _Suggest('梳理这个工作区', '看看 ${sb.workspacePath.isEmpty ? '工作区' : sb.workspaceLabel} 里有什么，给我一份结构说明', Icons.folder_open_rounded),
      _Suggest('设定一个目标', '用 goal 模式把「把项目跑通」这种多轮任务干到底', Icons.flag_rounded),
      _Suggest('写个小工具', '在工作区写一个 shell 脚本，统计目录里各语言代码行数并跑给我看', Icons.terminal_rounded),
      _Suggest('查一下设备', '用 device_info 看看当前权限、Shizuku 与存储状况', Icons.phone_android_rounded),
    ];
    return ListView(
      padding: const EdgeInsets.all(18),
      children: [
        const SizedBox(height: 12),
        Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(Icons.bolt_rounded, color: scheme.primary),
            ),
            const SizedBox(width: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Forge Agent', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                Text('设备上的 AI Agent · 目标驱动 · Shizuku 提权',
                    style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant)),
              ],
            ),
          ],
        ),
        const SizedBox(height: 16),
        if (!ready)
          Card(
            color: scheme.errorContainer.withValues(alpha: 0.35),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Icon(Icons.warning_amber_rounded, size: 18, color: scheme.error),
                    const SizedBox(width: 6),
                    const Text('还差两步才能开工', style: TextStyle(fontWeight: FontWeight.w700)),
                  ]),
                  const SizedBox(height: 6),
                  Text(
                    '${state.config.active.ready ? '' : '① 到「设置 → 模型」填 API Key（或本地 Ollama 地址）\n'}'
                    '${sb.workspacePath.isEmpty ? '② 到「设置 → 沙箱与权限」选一个工作区目录\n' : ''}'
                    '③ 建议同时授予「所有文件访问」和 Shizuku，拿到最大权限',
                    style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant, height: 1.5),
                  ),
                ],
              ),
            ),
          ),
        const SizedBox(height: 8),
        Text('试试这些', style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant, fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        for (final s in items)
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: ListTile(
              dense: true,
              leading: Icon(s.icon, size: 18, color: scheme.primary),
              title: Text(s.title, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
              subtitle: Text(s.body, style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
              onTap: () => state.engine.send(s.body),
            ),
          ),
      ],
    );
  }
}

class _Suggest {
  _Suggest(this.title, this.body, this.icon);
  final String title;
  final String body;
  final IconData icon;
}

// ---------------------------------------------------------------------------
class _InputBar extends StatelessWidget {
  const _InputBar({
    required this.controller,
    required this.focus,
    required this.state,
    required this.running,
    required this.onSend,
    required this.onStop,
  });

  final TextEditingController controller;
  final FocusNode focus;
  final AppState state;
  final bool running;
  final Future<void> Function() onSend;
  final Future<void> Function() onStop;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mode = state.active?.mode ?? AgentMode.agent;
    return Container(
      padding: EdgeInsets.fromLTRB(10, 8, 10, 8 + MediaQuery.of(context).viewInsets.bottom * 0),
      decoration: BoxDecoration(
        color: Theme.of(context).appBarTheme.backgroundColor,
        border: Border(top: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.4))),
      ),
      child: SafeArea(
        top: false,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            IconButton(
              visualDensity: VisualDensity.compact,
              icon: Icon(
                mode == AgentMode.yolo ? Icons.lock_open_rounded : Icons.tune_rounded,
                size: 20,
                color: mode == AgentMode.yolo ? scheme.error : scheme.onSurfaceVariant,
              ),
              tooltip: '切换模式（${mode.label}）',
              onPressed: () {
                final next = AgentMode.values[(mode.index + 1) % AgentMode.values.length];
                state.setMode(next);
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('已切换到「${next.label}」：${next.hint}'), duration: const Duration(seconds: 2)),
                );
              },
            ),
            Expanded(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 160),
                child: TextField(
                  controller: controller,
                  focusNode: focus,
                  minLines: 1,
                  maxLines: 6,
                  textInputAction: TextInputAction.newline,
                  decoration: InputDecoration(
                    hintText: running ? '运行中：输入内容会作为补充指令插入' : '描述任务，或输入 / 快捷指令…',
                    hintStyle: TextStyle(fontSize: 13.5, color: scheme.onSurfaceVariant),
                  ),
                  style: const TextStyle(fontSize: 14),
                  onSubmitted: (_) => onSend(),
                ),
              ),
            ),
            const SizedBox(width: 6),
            if (running)
              IconButton.filledTonal(
                onPressed: onStop,
                icon: const Icon(Icons.stop_rounded, size: 20),
                tooltip: '停止',
              )
            else
              IconButton.filled(
                onPressed: onSend,
                icon: const Icon(Icons.arrow_upward_rounded, size: 20),
                tooltip: '发送',
              ),
          ],
        ),
      ),
    );
  }
}

// 供目标页/文件页共用的小工具
Future<bool> confirmDialog(BuildContext context, String title, String body, {String ok = '确定'}) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(ok)),
      ],
    ),
  );
  return r == true;
}
