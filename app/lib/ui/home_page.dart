// 主框架：会话抽屉 + 四个主页面
import 'package:flutter/material.dart';

import '../core/models.dart';
import '../core/util.dart' as util;
import '../state/app_state.dart';
import 'chat_page.dart';
import 'files_page.dart';
import 'goal_page.dart';
import 'settings_page.dart';
import 'widgets.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.state});
  final AppState state;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int _index = 0;

  AppState get st => widget.state;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      drawer: _SessionDrawer(state: st),
      appBar: AppBar(
        title: Row(
          children: [
            const Text('Forge'),
            const SizedBox(width: 8),
            if (st.goal != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Pill(
                  st.goal!.phase == GoalPhase.active ? '目标进行中' : goalPhaseLabel(st.goal!.phase),
                  color: st.goal!.phase == GoalPhase.active ? const Color(0xFF4CAF7D) : null,
                  icon: Icons.flag_rounded,
                ),
              ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: '新会话',
            icon: const Icon(Icons.add_comment_outlined),
            onPressed: () async {
              await st.newSession();
              setState(() => _index = 0);
            },
          ),
        ],
      ),
      body: IndexedStack(
        index: _index,
        children: [
          ChatPage(state: st),
          GoalPage(state: st),
          FilesPage(state: st),
          SettingsPage(state: st),
        ],
      ),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _index,
        onTap: (i) => setState(() => _index = i),
        items: [
          const BottomNavigationBarItem(icon: Icon(Icons.chat_bubble_outline_rounded), label: '对话'),
          BottomNavigationBarItem(
            icon: Badge(
              isLabelVisible: st.goal != null,
              label: Text(st.goal == null ? '' : '${st.goal!.roundsStarted}'),
              child: const Icon(Icons.flag_outlined),
            ),
            label: '目标',
          ),
          const BottomNavigationBarItem(icon: Icon(Icons.folder_outlined), label: '文件'),
          const BottomNavigationBarItem(icon: Icon(Icons.settings_outlined), label: '设置'),
        ],
      ),
    );
  }
}

class _SessionDrawer extends StatelessWidget {
  const _SessionDrawer({required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Drawer(
      child: SafeArea(
        child: Column(
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(16, 18, 16, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.bolt_rounded, color: scheme.primary),
                      const SizedBox(width: 6),
                      const Text('Forge Agent', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text('会话 ${state.sessions.length} 个',
                      style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant)),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView.builder(
                itemCount: state.sessions.length,
                itemBuilder: (c, i) {
                  final s = state.sessions[i];
                  final active = state.active?.id == s.id;
                  return ListTile(
                    dense: true,
                    selected: active,
                    selectedTileColor: scheme.primary.withValues(alpha: 0.08),
                    leading: Icon(
                      s.goal != null ? Icons.flag_rounded : Icons.chat_outlined,
                      size: 18,
                      color: s.goal != null ? scheme.primary : scheme.onSurfaceVariant,
                    ),
                    title: Text(s.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
                    subtitle: Text(
                      '${s.messages.length} 条 · ${util.fmtTime(s.updatedAt)}',
                      style: TextStyle(fontSize: 10.5, color: scheme.onSurfaceVariant),
                    ),
                    trailing: PopupMenuButton<String>(
                      icon: const Icon(Icons.more_horiz_rounded, size: 16),
                      onSelected: (v) async {
                        if (v == 'delete') {
                          await state.deleteSession(s);
                        } else if (v == 'rename') {
                          final ctl = TextEditingController(text: s.title);
                          await showDialog<void>(
                            context: context,
                            builder: (c) => AlertDialog(
                              title: const Text('重命名'),
                              content: TextField(controller: ctl, autofocus: true),
                              actions: [
                                TextButton(onPressed: () => Navigator.pop(c), child: const Text('取消')),
                                FilledButton(
                                  onPressed: () {
                                    state.renameSession(s, ctl.text.trim().isEmpty ? s.title : ctl.text.trim());
                                    Navigator.pop(c);
                                  },
                                  child: const Text('保存'),
                                ),
                              ],
                            ),
                          );
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'rename', child: Text('重命名')),
                        PopupMenuItem(value: 'delete', child: Text('删除')),
                      ],
                    ),
                    onTap: () async {
                      await state.select(s);
                      if (context.mounted) Navigator.of(context).pop();
                    },
                  );
                },
              ),
            ),
            const Divider(height: 1),
            ListTile(
              dense: true,
              leading: const Icon(Icons.add_rounded, size: 18),
              title: const Text('新建会话', style: TextStyle(fontSize: 13)),
              onTap: () async {
                await state.newSession();
                if (context.mounted) Navigator.of(context).pop();
              },
            ),
          ],
        ),
      ),
    );
  }
}
