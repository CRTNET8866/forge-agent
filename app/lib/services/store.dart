// 本地持久化：配置 / 会话 / 运行日志（全部 JSON 文件，便于导出与迁移）
import 'dart:convert';
import 'dart:io';

import '../core/models.dart';
import 'native.dart';

class Store {
  Store._();
  static final Store I = Store._();

  late Directory _root;
  bool _ready = false;

  AppConfig config = AppConfig();

  String get rootPath => _root.path;
  Directory get sessionsDir => Directory('${_root.path}/sessions');
  Directory get logsDir => Directory('${_root.path}/logs');
  File get configFile => File('${_root.path}/config.json');
  File get memoryFile => File('${_root.path}/memory.md');

  Future<void> init() async {
    if (_ready) return;
    final base = await Native.I.filesDir();
    _root = Directory(base);
    if (!await _root.exists()) await _root.create(recursive: true);
    if (!await sessionsDir.exists()) await sessionsDir.create(recursive: true);
    if (!await logsDir.exists()) await logsDir.create(recursive: true);
    await _loadConfig();
    _ready = true;
  }

  Future<void> _loadConfig() async {
    try {
      if (await configFile.exists()) {
        final raw = await configFile.readAsString();
        config = AppConfig.fromJson((jsonDecode(raw) as Map).cast<String, dynamic>());
        return;
      }
    } catch (_) {
      // 配置坏了就重建，别让应用起不来
    }
    config = AppConfig();
    await saveConfig();
  }

  Future<void> saveConfig() async {
    await configFile.writeAsString(const JsonEncoder.withIndent('  ').convert(config.toJson()));
  }

  Future<List<Session>> loadSessions() async {
    final out = <Session>[];
    if (!await sessionsDir.exists()) return out;
    await for (final e in sessionsDir.list()) {
      if (e is! File || !e.path.endsWith('.json')) continue;
      try {
        final raw = await e.readAsString();
        out.add(Session.fromJson((jsonDecode(raw) as Map).cast<String, dynamic>()));
      } catch (_) {
        // 单个会话损坏不影响其它
      }
    }
    out.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return out;
  }

  Future<void> saveSession(Session s) async {
    final f = File('${sessionsDir.path}/${s.id}.json');
    await f.writeAsString(jsonEncode(s.toJson()));
  }

  Future<void> deleteSession(String id) async {
    final f = File('${sessionsDir.path}/$id.json');
    if (await f.exists()) await f.delete();
  }

  Future<void> appendLog(String message) async {
    try {
      final f = File('${logsDir.path}/run.log');
      if (await f.exists() && await f.length() > 2 * 1024 * 1024) {
        await f.rename('${logsDir.path}/run.log.1');
      }
      await f.writeAsString('[${DateTime.now().toIso8601String()}] $message\n', mode: FileMode.append);
    } catch (_) {}
  }

  Future<String> readLog() async {
    final f = File('${logsDir.path}/run.log');
    if (!await f.exists()) return '';
    final text = await f.readAsString();
    return text.length > 120000 ? text.substring(text.length - 120000) : text;
  }

  Future<void> clearLog() async {
    final f = File('${logsDir.path}/run.log');
    if (await f.exists()) await f.delete();
  }

  Future<String> readMemory() async {
    if (!await memoryFile.exists()) return '';
    return await memoryFile.readAsString();
  }

  Future<void> writeMemory(String text) async => memoryFile.writeAsString(text);

  /// 从手机存储里导入 WorkBuddy 令牌（adb push 一个文件即可，App 自动吃掉）
  /// 找 /sdcard/Download/wb-token.txt → 写入 workbuddy 供应商的 apiKey
  Future<String> importWorkBuddyToken() async {
    const candidates = [
      '/sdcard/Download/wb-token.txt',
      '/storage/emulated/0/Download/wb-token.txt',
      '/sdcard/wb-token.txt',
    ];
    for (final path in candidates) {
      final f = await Native.I.readFile(path, maxBytes: 8000);
      if (!f.exists) continue;
      var token = f.content.trim();
      if (token.startsWith('"') || token.startsWith("'")) token = token.substring(1);
      if (token.endsWith('"') || token.endsWith("'")) token = token.substring(0, token.length - 1);
      token = token.trim();
      if (token.length < 40 || !token.contains('.')) continue;
      final p = config.providers.firstWhere(
        (e) => e.id == 'workbuddy',
        orElse: () {
          final created = ProviderConfig(
            id: 'workbuddy',
            name: 'WorkBuddy',
            baseUrl: 'https://copilot.tencent.com/v2',
            model: 'deepseek-v4.1-flash',
            forceStream: true,
          );
          config.providers.add(created);
          return created;
        },
      );
      final preset = ProviderConfig.presets().firstWhere((e) => e.id == 'workbuddy');
      p.apiKey = token;
      p.name = 'WorkBuddy';
      p.baseUrl = preset.baseUrl;
      p.forceStream = true;
      p.models = preset.models;
      p.contextWindow = preset.contextWindow;
      p.maxTokens = preset.maxTokens;
      // 旧配置里可能是 'workbuddy-agent' 这类占位模型，必须纠正
      if (!preset.models.contains(p.model)) p.model = preset.model;
      config.activeProviderId = 'workbuddy';
      await saveConfig();
      await Native.I.deletePath(path);
      return '已导入 WorkBuddy 令牌（${token.length} 字符）';
    }
    return '';
  }

  /// 导出整个工作数据（JSON 包），供用户备份
  Future<String> exportAll() async {
    final sessions = await loadSessions();
    return const JsonEncoder.withIndent('  ').convert({
      'app': 'Forge Agent',
      'exportedAt': DateTime.now().toIso8601String(),
      'config': config.toJson(),
      'sessions': sessions.map((s) => s.toJson()).toList(),
    });
  }
}
