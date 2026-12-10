// 原生桥：文件系统 / Shell / Shizuku / 存储权限 / 唤醒锁
//
// 所有重活都在 Kotlin 侧（见 android/app/src/main/kotlin/.../NativeBridge.kt），
// Dart 侧只做类型化包装，并且在非 Android 环境（单元测试）下优雅降级。
import 'package:flutter/services.dart';

import '../core/models.dart';

class ExecResult {
  ExecResult({
    required this.stdout,
    required this.stderr,
    required this.exitCode,
    required this.runner,
    this.truncated = false,
    this.durationMs = 0,
  });

  final String stdout;
  final String stderr;
  final int exitCode;
  final String runner;
  final bool truncated;
  final int durationMs;

  bool get ok => exitCode == 0;

  String get combined {
    final b = StringBuffer();
    if (stdout.isNotEmpty) b.write(stdout);
    if (stderr.isNotEmpty) {
      if (b.isNotEmpty) b.write('\n');
      b.write(stderr);
    }
    return b.toString();
  }

  Map<String, dynamic> toJson() => {
        'stdout': stdout,
        'stderr': stderr,
        'exitCode': exitCode,
        'runner': runner,
        'truncated': truncated,
        'durationMs': durationMs,
      };
}

class FileEntry {
  FileEntry({
    required this.name,
    required this.path,
    required this.isDir,
    this.size = 0,
    this.mtime = 0,
  });

  final String name;
  final String path;
  final bool isDir;
  final int size;
  final int mtime;

  factory FileEntry.fromJson(Map<String, dynamic> j) => FileEntry(
        name: (j['name'] ?? '').toString(),
        path: (j['path'] ?? '').toString(),
        isDir: j['isDir'] == true,
        size: (j['size'] as num?)?.toInt() ?? 0,
        mtime: (j['mtime'] as num?)?.toInt() ?? 0,
      );
}

class DirPick {
  DirPick({required this.uri, required this.path, required this.label});
  final String uri;
  final String path; // 可能为空：无法映射成真实路径时
  final String label;
}

class DeviceInfo {
  DeviceInfo({
    required this.model,
    required this.manufacturer,
    required this.sdk,
    required this.release,
    required this.packageName,
    required this.appVersion,
    required this.abi,
  });

  final String model;
  final String manufacturer;
  final int sdk;
  final String release;
  final String packageName;
  final String appVersion;
  final String abi;

  String get summary => '$manufacturer $model · Android $release (API $sdk) · ${abi.split(',').first}';
}

class ShizukuState {
  ShizukuState({
    required this.installed,
    required this.running,
    required this.granted,
    this.uid = -1,
    this.version = '',
  });

  final bool installed;
  final bool running;
  final bool granted;
  final int uid;
  final String version;

  String get label {
    if (!installed) return '未安装';
    if (!running) return '未运行';
    if (!granted) return '未授权';
    return '已授权 (uid=$uid)';
  }
}

class Native {
  Native._();
  static final Native I = Native._();

  static const MethodChannel _ch = MethodChannel('com.forgeagent/forge');

  bool _available = true;

  Future<dynamic> _invoke(String method, [Map<String, dynamic>? args]) async {
    if (!_available) return null;
    try {
      return await _ch.invokeMethod<dynamic>(method, args);
    } on MissingPluginException {
      _available = false;
      return null;
    } on PlatformException catch (e) {
      throw NativeError(e.code, e.message ?? 'native error');
    }
  }

  Future<DeviceInfo> deviceInfo() async {
    final m = await _invoke('deviceInfo') as Map?;
    return DeviceInfo(
      model: (m?['model'] ?? 'unknown').toString(),
      manufacturer: (m?['manufacturer'] ?? '').toString(),
      sdk: (m?['sdk'] as num?)?.toInt() ?? 0,
      release: (m?['release'] ?? '?').toString(),
      packageName: (m?['packageName'] ?? '').toString(),
      appVersion: (m?['appVersion'] ?? '0').toString(),
      abi: (m?['abi'] ?? '').toString(),
    );
  }

  Future<String> filesDir() async {
    final v = await _invoke('filesDir');
    return (v ?? '/data/data/com.forgeagent.forge/files').toString();
  }

  Future<DirPick?> pickDirectory() async {
    final m = await _invoke('pickDirectory') as Map?;
    if (m == null) return null;
    return DirPick(
      uri: (m['uri'] ?? '').toString(),
      path: (m['path'] ?? '').toString(),
      label: (m['label'] ?? '').toString(),
    );
  }

  Future<bool> hasAllFilesAccess() async =>
      (await _invoke('hasAllFilesAccess')) == true;

  Future<void> requestAllFilesAccess() async => _invoke('requestAllFilesAccess');

  Future<ShizukuState> shizukuState() async {
    final m = await _invoke('shizukuState') as Map?;
    return ShizukuState(
      installed: m?['installed'] == true,
      running: m?['running'] == true,
      granted: m?['granted'] == true,
      uid: (m?['uid'] as num?)?.toInt() ?? -1,
      version: (m?['version'] ?? '').toString(),
    );
  }

  /// Shizuku 全链路自检（原生侧实测一次 `id`），返回逐项报告。
  Future<Map<String, String>> shizukuDiagnose() async {
    final m = await _invoke('shizukuDiagnose') as Map?;
    return (m ?? const {}).map((k, v) => MapEntry(k.toString(), v.toString()));
  }

  Future<bool> requestShizuku() async => (await _invoke('requestShizuku')) == true;

  Future<bool> hasRoot() async => (await _invoke('hasRoot')) == true;

  Future<ExecResult> exec({
    required String command,
    required String cwd,
    int timeoutMs = 60000,
    ShellRunner runner = ShellRunner.app,
    int maxOutputBytes = 64 * 1024,
  }) async {
    final m = await _invoke('exec', {
      'command': command,
      'cwd': cwd,
      'timeoutMs': timeoutMs,
      'runner': runner.name,
      'maxOutputBytes': maxOutputBytes,
    }) as Map?;
    if (m == null) {
      return ExecResult(
        stdout: '',
        stderr: '原生执行器不可用',
        exitCode: 127,
        runner: 'none',
      );
    }
    return ExecResult(
      stdout: (m['stdout'] ?? '').toString(),
      stderr: (m['stderr'] ?? '').toString(),
      exitCode: (m['exitCode'] as num?)?.toInt() ?? -1,
      runner: (m['runner'] ?? 'app').toString(),
      truncated: m['truncated'] == true,
      durationMs: (m['durationMs'] as num?)?.toInt() ?? 0,
    );
  }

  Future<FileRead> readFile(String path, {int maxBytes = 512 * 1024}) async {
    final m = await _invoke('readFile', {'path': path, 'maxBytes': maxBytes}) as Map?;
    return FileRead(
      content: (m?['content'] ?? '').toString(),
      bytes: (m?['bytes'] as num?)?.toInt() ?? 0,
      truncated: m?['truncated'] == true,
      exists: m?['exists'] == true,
    );
  }

  Future<int> writeFile(String path, String content, {bool append = false}) async {
    final v = await _invoke('writeFile', {
      'path': path,
      'content': content,
      'append': append,
    });
    return (v as num?)?.toInt() ?? 0;
  }

  Future<List<FileEntry>> listDir(String path) async {
    final v = await _invoke('listDir', {'path': path}) as List?;
    return (v ?? const [])
        .map((e) => FileEntry.fromJson((e as Map).cast<String, dynamic>()))
        .toList();
  }

  Future<FileStat> stat(String path) async {
    final m = await _invoke('stat', {'path': path}) as Map?;
    return FileStat(
      exists: m?['exists'] == true,
      isDir: m?['isDir'] == true,
      size: (m?['size'] as num?)?.toInt() ?? 0,
      mtime: (m?['mtime'] as num?)?.toInt() ?? 0,
      canRead: m?['canRead'] != false,
      canWrite: m?['canWrite'] == true,
    );
  }

  Future<bool> deletePath(String path, {bool recursive = false}) async =>
      (await _invoke('deletePath', {'path': path, 'recursive': recursive})) == true;

  Future<bool> makeDir(String path) async =>
      (await _invoke('makeDir', {'path': path})) == true;

  Future<void> wakelock(bool on) async => _invoke('wakelock', {'on': on});

  Future<void> toast(String text) async => _invoke('toast', {'text': text});

  Future<void> shareText(String text, {String subject = ''}) async =>
      _invoke('shareText', {'text': text, 'subject': subject});

  Future<void> openUrl(String url) async => _invoke('openUrl', {'url': url});

  Future<Map<String, dynamic>> storageInfo() async {
    final m = await _invoke('storageInfo') as Map?;
    return (m ?? const {}).cast<String, dynamic>();
  }

  /// 探测可用的执行身份
  Future<List<String>> probeRunners() async {
    final v = await _invoke('probeRunners');
    if (v is List) return v.map((e) => e.toString()).toList();
    if (v is Map) return ((v['available'] as List?) ?? const []).map((e) => e.toString()).toList();
    return const ['app'];
  }
}

class FileRead {
  FileRead({
    required this.content,
    required this.bytes,
    required this.truncated,
    required this.exists,
  });
  final String content;
  final int bytes;
  final bool truncated;
  final bool exists;
}

class FileStat {
  FileStat({
    required this.exists,
    required this.isDir,
    required this.size,
    required this.mtime,
    required this.canRead,
    required this.canWrite,
  });
  final bool exists;
  final bool isDir;
  final int size;
  final int mtime;
  final bool canRead;
  final bool canWrite;
}

class NativeError implements Exception {
  NativeError(this.code, this.message);
  final String code;
  final String message;

  @override
  String toString() => 'NativeError($code): $message';
}
