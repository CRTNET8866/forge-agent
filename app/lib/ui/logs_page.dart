// 运行日志
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/store.dart';
import '../state/app_state.dart';
import 'chat_page.dart' show confirmDialog;

class LogsPage extends StatefulWidget {
  const LogsPage({super.key, required this.state});
  final AppState state;

  @override
  State<LogsPage> createState() => _LogsPageState();
}

class _LogsPageState extends State<LogsPage> {
  String _text = '';
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final t = await Store.I.readLog();
    if (mounted) {
      setState(() {
        _text = t;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('运行日志'),
        actions: [
          IconButton(
            icon: const Icon(Icons.copy_rounded),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: _text));
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已复制')));
            },
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline_rounded),
            onPressed: () async {
              if (await confirmDialog(context, '清空日志', '确定清空运行日志？')) {
                await Store.I.clearLog();
                await _load();
              }
            },
          ),
          IconButton(icon: const Icon(Icons.refresh_rounded), onPressed: _load),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _text.isEmpty
              ? Center(child: Text('暂无日志', style: TextStyle(color: scheme.onSurfaceVariant)))
              : ListView(
                  padding: const EdgeInsets.all(12),
                  children: [
                    SelectableText(
                      _text,
                      style: TextStyle(fontSize: 11, fontFamily: 'monospace', height: 1.5, color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
    );
  }
}
