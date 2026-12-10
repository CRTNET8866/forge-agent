// 目标页：设定 / 编辑 / 暂停 / 恢复 / 完成 / 阻塞 / 清除 + 轮次时间线
import 'package:flutter/material.dart';

import '../core/models.dart';
import '../core/util.dart' as util;
import '../state/app_state.dart';
import 'chat_page.dart' show confirmDialog;
import 'widgets.dart';

class GoalPage extends StatefulWidget {
  const GoalPage({super.key, required this.state});
  final AppState state;

  @override
  State<GoalPage> createState() => _GoalPageState();
}

class _GoalPageState extends State<GoalPage> {
  @override
  Widget build(BuildContext context) {
    final st = widget.state;
    final scheme = Theme.of(context).colorScheme;
    final g = st.goal;

    return Scaffold(
      appBar: AppBar(
        title: const Text('持久化目标'),
        actions: [
          if (g != null)
            IconButton(
              tooltip: '清除目标',
              icon: const Icon(Icons.delete_outline_rounded),
              onPressed: () async {
                if (await confirmDialog(context, '清除目标', '目标状态会被删除（含轮次记录），确定？')) {
                  await st.goalClear();
                  setState(() {});
                }
              },
            ),
        ],
      ),
      body: ListenableBuilder(
        listenable: st,
        builder: (c, _) {
          final goal = st.goal;
          return ListView(
            children: [
              if (goal == null)
                _CreateCard(onCreate: (obj, rounds) async {
                  await st.createGoal(obj, maxRounds: rounds);
                  setState(() {});
                })
              else ...[
                _GoalHeaderCard(goal: goal),
                SectionCard(
                  title: '操作',
                  icon: Icons.tune_rounded,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        if (goal.phase == GoalPhase.active) ...[
                          FilledButton.icon(
                            onPressed: st.engine.running ? null : () async {
                              await st.continueGoal();
                              if (mounted) setState(() {});
                            },
                            icon: const Icon(Icons.play_arrow_rounded, size: 18),
                            label: const Text('继续推进'),
                          ),
                          OutlinedButton.icon(
                            onPressed: () async {
                              await st.goalPause();
                              setState(() {});
                            },
                            icon: const Icon(Icons.pause_rounded, size: 18),
                            label: const Text('暂停'),
                          ),
                        ],
                        if (goal.phase == GoalPhase.paused || goal.phase == GoalPhase.blocked)
                          FilledButton.icon(
                            onPressed: () async {
                              await st.goalResume();
                              setState(() {});
                            },
                            icon: const Icon(Icons.play_arrow_rounded, size: 18),
                            label: const Text('恢复续跑'),
                          ),
                        if (goal.phase != GoalPhase.complete)
                          OutlinedButton.icon(
                            onPressed: () => _completeDialog(goal),
                            icon: const Icon(Icons.check_circle_outline, size: 18),
                            label: const Text('标记完成'),
                          ),
                        if (goal.phase != GoalPhase.complete)
                          OutlinedButton.icon(
                            onPressed: () => _blockDialog(),
                            icon: const Icon(Icons.block_rounded, size: 18),
                            label: const Text('标记阻塞'),
                          ),
                        OutlinedButton.icon(
                          onPressed: () => _editDialog(goal),
                          icon: const Icon(Icons.edit_rounded, size: 18),
                          label: const Text('编辑目标'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '目标 active 且 armed 时，Agent 每完成一轮会自动续跑，直到拿到证据标记完成或轮次耗尽。',
                      style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant, height: 1.4),
                    ),
                  ],
                ),
                if (st.active!.roundLog.isNotEmpty)
                  SectionCard(
                    title: '轮次时间线（${st.active!.roundLog.length}）',
                    icon: Icons.timeline_rounded,
                    children: [
                      for (final r in st.active!.roundLog.reversed.take(20))
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Row(
                            children: [
                              Pill('R${r.round}', icon: Icons.flag_outlined),
                              const SizedBox(width: 8),
                              Text(util.fmtTime(r.at),
                                  style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant)),
                              const Spacer(),
                              if (r.note.isNotEmpty)
                                Flexible(child: Text(r.note, maxLines: 1, overflow: TextOverflow.ellipsis)),
                            ],
                          ),
                        ),
                    ],
                  ),
                SectionCard(
                  title: '目标是怎么运作的',
                  icon: Icons.school_outlined,
                  children: [
                    _bullet('phase 表示目标的命运：active / paused / blocked / complete；'
                        'armed 表示此刻是否允许自动续跑（恢复会话后需要 resume 重新武装）。'),
                    _bullet('revision 每次变更 +1，模型改目标必须带上准确的 revision（CAS），过期会被拒绝。'),
                    _bullet('每轮续跑会注入一段 <goal_round> 提示，要求「看现状、干真活、留证据」。'),
                    _bullet('轮次耗尽自动置为 blocked(round-limit)；同一阻塞连续 3 轮才允许模型自己报阻塞。'),
                    _bullet('完成必须给证据：命令输出、测试结果、文件内容。空口说完成不算。'),
                  ],
                ),
              ],
              const SizedBox(height: 24),
            ],
          );
        },
      ),
    );
  }

  Widget _bullet(String text) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('·  '),
            Expanded(
              child: Text(text,
                  style: TextStyle(
                      fontSize: 12.5,
                      height: 1.5,
                      color: Theme.of(context).colorScheme.onSurfaceVariant)),
            ),
          ],
        ),
      );

  Future<void> _completeDialog(Goal g) async {
    final ctl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('标记完成'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('请写下可核对的证据（命令输出 / 测试结果 / 文件路径）。'),
            const SizedBox(height: 10),
            TextField(
              controller: ctl,
              maxLines: 3,
              decoration: const InputDecoration(hintText: '例如：flutter build apk 成功，产物 12.3MB'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('完成')),
        ],
      ),
    );
    if (ok == true) {
      await widget.state.goalComplete(evidence: ctl.text.trim());
      setState(() {});
    }
  }

  Future<void> _blockDialog() async {
    final ctl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('标记阻塞'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('写清具体阻塞条件（不是「太难了」）。'),
            const SizedBox(height: 10),
            TextField(controller: ctl, maxLines: 3, decoration: const InputDecoration(hintText: '缺少 API Key / 目标设备未连接 …')),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('确定')),
        ],
      ),
    );
    if (ok == true && ctl.text.trim().isNotEmpty) {
      await widget.state.goalBlock(ctl.text.trim());
      setState(() {});
    }
  }

  Future<void> _editDialog(Goal g) async {
    final ctl = TextEditingController(text: g.objective);
    final rounds = TextEditingController(text: g.maxRounds.toString());
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('编辑目标'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: ctl, maxLines: 4, decoration: const InputDecoration(labelText: '目标')),
            const SizedBox(height: 10),
            TextField(
              controller: rounds,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: '最大轮次'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('保存')),
        ],
      ),
    );
    if (ok == true) {
      await widget.state.goalEdit(ctl.text.trim(), maxRounds: int.tryParse(rounds.text.trim()));
      setState(() {});
    }
  }
}

class _GoalHeaderCard extends StatelessWidget {
  const _GoalHeaderCard({required this.goal});
  final Goal goal;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = switch (goal.phase) {
      GoalPhase.active => const Color(0xFF4CAF7D),
      GoalPhase.paused => const Color(0xFFE0A73C),
      GoalPhase.blocked => scheme.error,
      GoalPhase.complete => scheme.primary,
    };
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 6),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.flag_rounded, color: color, size: 20),
                const SizedBox(width: 8),
                Text(goalPhaseLabel(goal.phase),
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: color)),
                const SizedBox(width: 10),
                Pill(goal.activation == 'armed' ? '续跑已武装' : '续跑已解除',
                    color: goal.activation == 'armed' ? const Color(0xFF4CAF7D) : scheme.onSurfaceVariant),
              ],
            ),
            const SizedBox(height: 10),
            SelectableText(goal.objective, style: const TextStyle(fontSize: 14.5, height: 1.5, fontWeight: FontWeight.w500)),
            const SizedBox(height: 12),
            Row(
              children: [
                Text('轮次 ${goal.roundsStarted}/${goal.maxRounds}',
                    style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
                const SizedBox(width: 10),
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(3),
                    child: LinearProgressIndicator(
                      value: goal.maxRounds == 0 ? 0 : (goal.roundsStarted / goal.maxRounds).clamp(0.0, 1.0),
                      minHeight: 4,
                      backgroundColor: color.withValues(alpha: 0.15),
                      valueColor: AlwaysStoppedAnimation(color),
                    ),
                  ),
                ),
              ],
            ),
            const Divider(height: 20),
            KV('目标 id', goal.id, mono: true),
            KV('revision', '${goal.revision}', mono: true),
            KV('创建时间', util.fmtTime(goal.createdAt)),
            KV('最近变更', util.fmtTime(goal.updatedAt)),
            if (goal.blockedReason != null)
              KV('阻塞原因', '${goal.blockedReason!.code} — ${goal.blockedReason!.message}', color: scheme.error),
          ],
        ),
      ),
    );
  }
}

class _CreateCard extends StatefulWidget {
  const _CreateCard({required this.onCreate});
  final Future<void> Function(String objective, int rounds) onCreate;

  @override
  State<_CreateCard> createState() => _CreateCardState();
}

class _CreateCardState extends State<_CreateCard> {
  final _obj = TextEditingController();
  double _rounds = 24;

  @override
  void dispose() {
    _obj.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        SectionCard(
          title: '设定一个目标',
          icon: Icons.flag_rounded,
          children: [
            Text(
              '目标 = 一个需要多轮推进、且能验证是否完成的任务。设定后 Agent 会一直干到达成（或轮次耗尽），不再做一半就交差。',
              style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant, height: 1.5),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _obj,
              maxLines: 4,
              minLines: 3,
              decoration: const InputDecoration(
                labelText: '目标描述',
                hintText: '例如：把 F:\\ForgeAgent\\app 的 Android 工程构建出可安装的 release APK，并验证签名的正确性',
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Text('最大续跑轮次', style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
                Expanded(
                  child: Slider(
                    value: _rounds,
                    min: 1,
                    max: 60,
                    divisions: 59,
                    label: _rounds.round().toString(),
                    onChanged: (v) => setState(() => _rounds = v),
                  ),
                ),
                SizedBox(width: 32, child: Text(_rounds.round().toString(), textAlign: TextAlign.end)),
              ],
            ),
            const SizedBox(height: 6),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: () async {
                  final text = _obj.text.trim();
                  if (text.isEmpty) return;
                  await widget.onCreate(text, _rounds.round());
                  _obj.clear();
                  if (mounted) setState(() {});
                },
                icon: const Icon(Icons.play_arrow_rounded),
                label: const Text('开始目标模式'),
              ),
            ),
          ],
        ),
        SectionCard(
          title: '反例（别用目标模式）',
          icon: Icons.block_rounded,
          children: [
            Text(
              '「解释一下这段代码」——单轮就能答完，不需要目标。\n'
              '「帮我建一个文件」——一次工具调用就完成。\n'
              '目标模式适合：多文件改造、构建调试、批量处理、需要反复验证的工程任务。',
              style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant, height: 1.6),
            ),
          ],
        ),
      ],
    );
  }
}
