// 文件页：工作区浏览器 + 文本预览/编辑
import 'package:flutter/material.dart';

import '../core/models.dart';
import '../core/util.dart' as util;
import '../services/native.dart';
import '../state/app_state.dart';
import 'chat_page.dart' show confirmDialog;

class FilesPage extends StatefulWidget {
  const FilesPage({super.key, required this.state});
  final AppState state;

  @override
  State<FilesPage> createState() => _FilesPageState();
}

class _FilesPageState extends State<FilesPage> {
  String? _path;
  List<FileEntry> _entries = const [];
  bool _loading = false;
  String _error = '';

  AppState get st => widget.state;
  String get root => st.config.sandbox.workspacePath;

  @override
  void initState() {
    super.initState();
    _path = root.isEmpty ? null : root;
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final p = _path;
    if (p == null || p.isEmpty) {
      setState(() => _error = '还没有选择工作区');
      return;
    }
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final list = await Native.I.listDir(p);
      list.sort((a, b) => a.isDir == b.isDir ? a.name.toLowerCase().compareTo(b.name.toLowerCase()) : (a.isDir ? -1 : 1));
      if (mounted) setState(() => _entries = list);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _go(String path) {
    setState(() {
      _path = path;
      _entries = const [];
    });
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final p = _path ?? '';
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
          decoration: BoxDecoration(
            color: Theme.of(context).appBarTheme.backgroundColor,
            border: Border(bottom: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.4))),
          ),
          child: Row(
            children: [
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.arrow_upward_rounded, size: 18),
                tooltip: '上级目录',
                onPressed: () {
                  if (p.isEmpty) return;
                  final parent = p.substring(0, p.lastIndexOf('/') <= 0 ? 1 : p.lastIndexOf('/'));
                  _go(parent.isEmpty ? '/' : parent);
                },
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.home_rounded, size: 18),
                tooltip: '工作区根',
                onPressed: root.isEmpty ? null : () => _go(root),
              ),
              Expanded(
                child: Text(
                  p.isEmpty ? '未选择工作区' : p,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                tooltip: '刷新',
                onPressed: _load,
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.drive_folder_upload_rounded, size: 18),
                tooltip: '重新选择工作区',
                onPressed: () async {
                  await st.pickWorkspace();
                  if (root.isNotEmpty) _go(root);
                },
              ),
            ],
          ),
        ),
        if (_loading) const LinearProgressIndicator(minHeight: 2),
        if (_error.isNotEmpty)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(_error, style: TextStyle(color: scheme.error, fontSize: 12.5)),
          ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _load,
            child: _entries.isEmpty
                ? ListView(
                    children: [
                      const SizedBox(height: 80),
                      Center(
                        child: Text(
                          root.isEmpty ? '请先在设置里选择工作区' : '空目录',
                          style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
                        ),
                      ),
                    ],
                  )
                : ListView.builder(
                    itemCount: _entries.length,
                    itemBuilder: (c, i) {
                      final e = _entries[i];
                      return ListTile(
                        dense: true,
                        leading: Icon(
                          e.isDir ? Icons.folder_rounded : Icons.insert_drive_file_outlined,
                          size: 20,
                          color: e.isDir ? scheme.primary : scheme.onSurfaceVariant,
                        ),
                        title: Text(e.name, style: const TextStyle(fontSize: 13)),
                        subtitle: Text(
                          e.isDir
                              ? '目录'
                              : '${util.humanBytes(e.size)} · ${e.mtime > 0 ? util.fmtTime(DateTime.fromMillisecondsSinceEpoch(e.mtime)) : ''}',
                          style: TextStyle(fontSize: 10.5, color: scheme.onSurfaceVariant),
                        ),
                        trailing: e.isDir
                            ? const Icon(Icons.chevron_right_rounded, size: 18)
                            : PopupMenuButton<String>(
                                icon: const Icon(Icons.more_horiz_rounded, size: 18),
                                onSelected: (v) async {
                                  if (v == 'open') {
                                    _openFile(e.path);
                                  } else if (v == 'delete') {
                                    if (await confirmDialog(context, '删除文件', '确定删除 ${e.path}？')) {
                                      await Native.I.deletePath(e.path);
                                      _load();
                                    }
                                  }
                                },
                                itemBuilder: (_) => const [
                                  PopupMenuItem(value: 'open', child: Text('打开')),
                                  PopupMenuItem(value: 'delete', child: Text('删除')),
                                ],
                              ),
                        onTap: () => e.isDir ? _go(e.path) : _openFile(e.path),
                        onLongPress: () => _openFile(e.path),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }

  Future<void> _openFile(String path) async {
    final f = await Native.I.readFile(path, maxBytes: 400 * 1024);
    if (!mounted) return;
    if (!f.exists) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('无法读取该文件')));
      return;
    }
    final isBinary = f.content.codeUnits.contains(0);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.85,
        maxChildSize: 0.95,
        builder: (c, scroll) => _FileViewer(
          path: path,
          content: isBinary ? '（二进制文件，无法显示）' : f.content,
          canEdit: st.config.mode != AgentMode.ask && st.config.mode != AgentMode.plan,
          onSaved: _load,
        ),
      ),
    );
  }
}

class _FileViewer extends StatefulWidget {
  const _FileViewer({
    required this.path,
    required this.content,
    required this.canEdit,
    required this.onSaved,
  });

  final String path;
  final String content;
  final bool canEdit;
  final Future<void> Function() onSaved;

  @override
  State<_FileViewer> createState() => _FileViewerState();
}

class _FileViewerState extends State<_FileViewer> {
  late final TextEditingController _ctl;
  bool _editing = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _ctl = TextEditingController(text: widget.content);
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final lines = widget.content.split('\n').length;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Row(
            children: [
              Expanded(
                child: Text(widget.path,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, fontFamily: 'monospace')),
              ),
              Text('$lines 行', style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
              if (widget.canEdit)
                TextButton.icon(
                  onPressed: () => setState(() => _editing = !_editing),
                  icon: Icon(_editing ? Icons.visibility_rounded : Icons.edit_rounded, size: 15),
                  label: Text(_editing ? '预览' : '编辑'),
                ),
              if (_editing)
                FilledButton(
                  onPressed: _saving
                      ? null
                      : () async {
                          setState(() => _saving = true);
                          await Native.I.writeFile(widget.path, _ctl.text);
                          await widget.onSaved();
                          if (mounted) {
                            setState(() {
                              _saving = false;
                              _editing = false;
                            });
                            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已保存')));
                          }
                        },
                  child: const Text('保存'),
                ),
            ],
          ),
        ),
        const Divider(height: 12),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: _editing
                ? TextField(
                    controller: _ctl,
                    maxLines: null,
                    expands: true,
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5, height: 1.4),
                    decoration: const InputDecoration(border: OutlineInputBorder()),
                  )
                : SingleChildScrollView(
                    child: SizedBox(
                      width: double.infinity,
                      child: SelectableText(
                        widget.content,
                        style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5, height: 1.4),
                      ),
                    ),
                  ),
          ),
        ),
      ],
    );
  }
}
