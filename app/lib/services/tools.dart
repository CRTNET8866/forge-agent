// 工具层：给模型暴露的能力 + 沙箱策略 + 执行器
//
// 设计要点：
//  * 每个工具都有「只读/写入」标记，供审批与计划模式判断
//  * 所有路径先过 resolvePath（相对路径 → 工作区），再过 jail 检查
//  * shell 命令先过 deny → allow → approval 三道正则闸门
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/models.dart';
import '../core/util.dart' as util;
import 'native.dart';

// ---------------------------------------------------------------------------
// 工具结果
// ---------------------------------------------------------------------------
class ToolResult {
  ToolResult(this.output, {this.isError = false, this.meta});

  final String output;
  final bool isError;
  final Map<String, dynamic>? meta;

  static ToolResult err(String msg) => ToolResult(msg, isError: true);

  String get capped => util.truncateTail(output, 24000);
}

class ApprovalRequest {
  ApprovalRequest({
    required this.tool,
    required this.summary,
    required this.reason,
    this.detail = '',
    this.dangerous = false,
  });

  final String tool;
  final String summary;
  final String reason;
  final String detail;
  final bool dangerous;
}

// ---------------------------------------------------------------------------
// 工具描述
// ---------------------------------------------------------------------------
class ToolSpec {
  const ToolSpec({
    required this.name,
    required this.description,
    required this.schema,
    this.readOnly = false,
    this.write = false,
  });

  final String name;
  final String description;
  final Map<String, dynamic> schema;
  final bool readOnly;
  final bool write;

  Map<String, dynamic> toApiJson() => {
        'type': 'function',
        'function': {
          'name': name,
          'description': description,
          'parameters': schema,
        },
      };
}

Map<String, dynamic> _obj(Map<String, dynamic> props, List<String> required) => {
      'type': 'object',
      'properties': props,
      'required': required,
      'additionalProperties': false,
    };

Map<String, dynamic> _str(String desc) => {'type': 'string', 'description': desc};
Map<String, dynamic> _int(String desc) => {'type': 'integer', 'description': desc};
Map<String, dynamic> _bool(String desc) => {'type': 'boolean', 'description': desc};

class Tools {
  static final List<ToolSpec> all = [
    ToolSpec(
      name: 'shell',
      description: '在设备上执行 shell 命令。默认以应用沙箱身份运行（可在设置里改用 Shizuku 的 shell 身份）。'
          '工作目录默认是工作区根目录。返回退出码、stdout、stderr。',
      schema: _obj({
        'command': _str('要执行的命令，例如 ls -la 或 cat build.gradle'),
        'timeout_ms': _int('超时毫秒，默认取沙箱设置'),
        'elevated': _bool('是否用提权身份（Shizuku/su）执行，默认按沙箱设置'),
      }, ['command']),
    ),
    ToolSpec(
      name: 'read_file',
      description: '读取文本文件。返回带行号的内容；大文件用 offset/limit 分段读。',
      readOnly: true,
      schema: _obj({
        'path': _str('文件路径（相对工作区或绝对路径）'),
        'offset': _int('起始行号（从 1 开始）'),
        'limit': _int('最多读取多少行，默认 400'),
      }, ['path']),
    ),
    ToolSpec(
      name: 'write_file',
      description: '写入文本文件（覆盖或追加），自动创建父目录。',
      write: true,
      schema: _obj({
        'path': _str('文件路径'),
        'content': _str('要写入的完整内容'),
        'append': _bool('true 表示追加到末尾'),
      }, ['path', 'content']),
    ),
    ToolSpec(
      name: 'edit_file',
      description: '精确替换文件中的一段文本（类似补丁）。old_string 必须唯一出现，否则报错并提示先读文件。',
      write: true,
      schema: _obj({
        'path': _str('文件路径'),
        'old_string': _str('要被替换的原始文本（含缩进，需与文件完全一致）'),
        'new_string': _str('替换后的文本'),
        'replace_all': _bool('是否替换全部出现，默认 false'),
      }, ['path', 'old_string', 'new_string']),
    ),
    ToolSpec(
      name: 'list_dir',
      description: '列出目录内容（可递归指定深度）。',
      readOnly: true,
      schema: _obj({
        'path': _str('目录路径，默认工作区根'),
        'depth': _int('递归深度，默认 1，最大 4'),
      }, const []),
    ),
    ToolSpec(
      name: 'glob',
      description: '按通配符查找文件，例如 **/*.dart 或 lib/**/*.kt。返回匹配路径列表。',
      readOnly: true,
      schema: _obj({
        'pattern': _str('glob 模式，支持 * ? ** 和 {a,b}'),
        'path': _str('搜索根目录，默认工作区根'),
      }, ['pattern']),
    ),
    ToolSpec(
      name: 'grep',
      description: '在目录中搜索文本（正则），返回 文件:行号:内容。',
      readOnly: true,
      schema: _obj({
        'pattern': _str('正则表达式'),
        'path': _str('搜索根目录，默认工作区根'),
        'include': _str('文件通配符，例如 *.dart'),
        'max_results': _int('最多返回条数，默认 80'),
      }, ['pattern']),
    ),
    ToolSpec(
      name: 'http_fetch',
      description: '发起 HTTP 请求获取网页或接口内容（受沙箱网络开关约束）。',
      schema: _obj({
        'url': _str('完整 URL，必须 http/https'),
        'method': _str('GET/POST/PUT/DELETE，默认 GET'),
        'headers': {'type': 'object', 'description': '请求头键值对', 'additionalProperties': {'type': 'string'}},
        'body': _str('请求体（POST/PUT）'),
      }, ['url']),
    ),
    ToolSpec(
      name: 'todo_write',
      description: '维护任务清单，让用户看到进度。整体覆盖式写入。',
      schema: _obj({
        'items': {
          'type': 'array',
          'description': '清单项数组',
          'items': _obj({
            'text': _str('事项描述'),
            'done': _bool('是否已完成'),
          }, ['text']),
        },
      }, ['items']),
    ),
    ToolSpec(
      name: 'goal_get',
      description: '读取当前会话的持久化目标（含 id/revision/phase/轮次/阻塞原因/activation）。',
      readOnly: true,
      schema: _obj({}, const []),
    ),
    ToolSpec(
      name: 'goal_create',
      description: '为一个需要多轮推进、可验证的目标建立持久化目标。建立后系统会持续驱动你干到完成为止。',
      write: true,
      schema: _obj({
        'objective': _str('目标描述（可验证的完成条件）'),
        'max_rounds': _int('最多自动续跑轮数，默认 24'),
      }, ['objective']),
    ),
    ToolSpec(
      name: 'goal_update',
      description: '更新目标：edit 改目标 / pause 暂停 / resume 恢复续跑 / complete 完成 / blocked 阻塞。'
          '必须先 goal_get 拿到准确的 goal_id 与 revision。',
      write: true,
      schema: _obj({
        'goal_id': _str('目标 id'),
        'revision': _int('当前 revision（CAS，过期会被拒绝）'),
        'action': _str('edit | pause | resume | complete | blocked'),
        'objective': _str('edit 时的新目标'),
        'max_rounds': _int('edit 时的新轮数上限'),
        'blocked_reason': _str('blocked 时的具体阻塞条件'),
      }, ['goal_id', 'revision', 'action']),
    ),
    ToolSpec(
      name: 'memory_write',
      description: '写入长期记忆（工作区 .forge/MEMORY.md），后续会话会自动加载。',
      write: true,
      schema: _obj({
        'text': _str('要记住的内容'),
        'mode': _str('append（默认）或 replace'),
      }, ['text']),
    ),
    ToolSpec(
      name: 'memory_read',
      description: '读取长期记忆。',
      readOnly: true,
      schema: _obj({}, const []),
    ),
    ToolSpec(
      name: 'device_info',
      description: '查看设备信息、存储空间、执行身份（Shizuku/root）状态。',
      readOnly: true,
      schema: _obj({}, const []),
    ),
  ];

  static List<Map<String, dynamic>> apiSchemas() => all.map((t) => t.toApiJson()).toList();

  static ToolSpec? byName(String name) {
    for (final t in all) {
      if (t.name == name) return t;
    }
    return null;
  }
}

// ---------------------------------------------------------------------------
// 策略
// ---------------------------------------------------------------------------
class PolicyDecision {
  PolicyDecision({required this.allow, this.reason = '', this.needApproval = false, this.dangerous = false});
  final bool allow;
  final String reason;
  final bool needApproval;
  final bool dangerous;
}

class Policy {
  /// 只读命令白名单（计划/问答模式下允许）
  static const List<String> readOnlyCommands = [
    'ls', 'cat', 'head', 'tail', 'wc', 'grep', 'find', 'stat', 'file', 'du', 'df',
    'pwd', 'echo', 'which', 'id', 'uname', 'date', 'git status', 'git log', 'git diff',
    'git show', 'tree', 'md5sum', 'sha256sum', 'sed -n', 'awk',
  ];

  static PolicyDecision checkShell({
    required SandboxConfig sandbox,
    required AgentMode mode,
    required String command,
  }) {
    if (!mode.canExec) {
      return PolicyDecision(allow: false, reason: '当前是「${mode.label}」模式，不执行任何命令');
    }
    final cmd = command.trim();
    if (cmd.isEmpty) return PolicyDecision(allow: false, reason: '命令为空');

    if (util.anyRegexMatch(sandbox.denyPatterns, cmd)) {
      return PolicyDecision(allow: false, reason: '命中黑名单规则，已拒绝执行');
    }
    if (sandbox.allowPatterns.isNotEmpty && !util.anyRegexMatch(sandbox.allowPatterns, cmd)) {
      return PolicyDecision(allow: false, reason: '不在命令白名单内');
    }
    if (mode == AgentMode.plan) {
      final low = cmd.toLowerCase();
      final readOnly = readOnlyCommands.any((p) => low == p || low.startsWith('$p '));
      final hasRedirect = RegExp(r'(?<![0-9&])>(?!&)').hasMatch(cmd);
      if (!readOnly || hasRedirect) {
        return PolicyDecision(allow: false, reason: '计划模式只允许只读命令（且不能重定向写文件）');
      }
    }
    final needApproval = util.anyRegexMatch(sandbox.approvalPatterns, cmd);
    return PolicyDecision(
      allow: true,
      needApproval: needApproval && !mode.autoApprove,
      dangerous: util.anyRegexMatch(const [r'\brm\b', r'\bmv\b', r'\bsu\b', r'\bsudo\b', r'\bdd\b'], cmd),
      reason: needApproval ? '该命令会改动文件或系统状态' : '',
    );
  }

  static PolicyDecision checkWrite({required AgentMode mode}) {
    if (!mode.canWrite) {
      return PolicyDecision(allow: false, reason: '当前是「${mode.label}」模式，不允许写文件');
    }
    return PolicyDecision(allow: true);
  }

  /// 把模型给的路径解析成绝对路径，并做 jail 检查
  static String resolvePath(SandboxConfig sandbox, String raw) {
    final cleaned = raw.trim().isEmpty ? '.' : raw.trim();
    final base = sandbox.workspacePath.isEmpty ? '/sdcard' : sandbox.workspacePath;
    final path = util.joinPath(base, cleaned);
    if (sandbox.jailEnabled && sandbox.workspacePath.isNotEmpty && !util.isInside(base, path)) {
      throw ToolDenied('路径越界：$path 不在工作区 $base 内（可在设置里关闭工作区限制）');
    }
    return path;
  }
}

class ToolDenied implements Exception {
  ToolDenied(this.message);
  final String message;
  @override
  String toString() => message;
}

// ---------------------------------------------------------------------------
// 执行上下文
// ---------------------------------------------------------------------------
class ToolContext {
  ToolContext({
    required this.sandbox,
    required this.mode,
    required this.session,
    required this.log,
    required this.approve,
    required this.persist,
  });

  final SandboxConfig sandbox;
  final AgentMode mode;
  final Session session;
  final void Function(String kind, String message) log;
  final Future<bool> Function(ApprovalRequest req) approve;
  final Future<void> Function() persist;

  String get workdir => sandbox.workspacePath.isEmpty ? '/sdcard' : sandbox.workspacePath;
}

// ---------------------------------------------------------------------------
// 执行器
// ---------------------------------------------------------------------------
class ToolExecutor {
  ToolExecutor(this.ctx);
  final ToolContext ctx;

  Future<ToolResult> run(ToolCall call) async {
    final spec = Tools.byName(call.name);
    if (spec == null) {
      return ToolResult.err('未知工具 ${call.name}。可用工具：${Tools.all.map((e) => e.name).join(', ')}');
    }
    try {
      switch (call.name) {
        case 'shell':
          return await _shell(call.arguments);
        case 'read_file':
          return await _readFile(call.arguments);
        case 'write_file':
          return await _writeFile(call.arguments);
        case 'edit_file':
          return await _editFile(call.arguments);
        case 'list_dir':
          return await _listDir(call.arguments);
        case 'glob':
          return await _glob(call.arguments);
        case 'grep':
          return await _grep(call.arguments);
        case 'http_fetch':
          return await _httpFetch(call.arguments);
        case 'todo_write':
          return await _todoWrite(call.arguments);
        case 'goal_get':
          return _goalGet();
        case 'goal_create':
          return await _goalCreate(call.arguments);
        case 'goal_update':
          return await _goalUpdate(call.arguments);
        case 'memory_write':
          return await _memoryWrite(call.arguments);
        case 'memory_read':
          return await _memoryRead();
        case 'device_info':
          return await _deviceInfo();
        default:
          return ToolResult.err('未实现：${call.name}');
      }
    } on ToolDenied catch (e) {
      return ToolResult.err('拒绝执行：${e.message}');
    } on NativeError catch (e) {
      return ToolResult.err('原生错误 ${e.code}: ${e.message}');
    } catch (e) {
      return ToolResult.err('执行失败：$e');
    }
  }

  // ---------------------------------------------------------------- shell
  Future<ToolResult> _shell(Map<String, dynamic> args) async {
    final command = (args['command'] ?? '').toString().trim();
    final decision = Policy.checkShell(sandbox: ctx.sandbox, mode: ctx.mode, command: command);
    if (!decision.allow) return ToolResult.err('拒绝执行：${decision.reason}');
    if (decision.needApproval) {
      final ok = await ctx.approve(ApprovalRequest(
        tool: 'shell',
        summary: command,
        reason: decision.reason,
        dangerous: decision.dangerous,
      ));
      if (!ok) return ToolResult.err('用户拒绝执行该命令');
    }

    var runner = ctx.sandbox.runner;
    if (args['elevated'] == true) {
      final st = await Native.I.shizukuState();
      if (st.granted) {
        runner = ShellRunner.shizuku;
      } else if (await Native.I.hasRoot()) {
        runner = ShellRunner.su;
      }
    }
    final timeoutMs = ((args['timeout_ms'] as num?)?.toInt() ?? ctx.sandbox.shellTimeoutSec * 1000)
        .clamp(1000, 600000);
    ctx.log('shell', '${runner.label} \$ $command');
    final r = await Native.I.exec(
      command: command,
      cwd: ctx.workdir,
      timeoutMs: timeoutMs,
      runner: runner,
      maxOutputBytes: ctx.sandbox.maxOutputKB * 1024,
    );
    final b = StringBuffer();
    b.writeln('[exit=${r.exitCode}] via ${r.runner} · ${r.durationMs}ms${r.truncated ? ' · 输出已截断' : ''}');
    if (r.stdout.isNotEmpty) b.writeln(r.stdout);
    if (r.stderr.isNotEmpty) b.writeln('--- stderr ---\n${r.stderr}');
    return ToolResult(b.toString().trimRight(), isError: r.exitCode != 0);
  }

  // ---------------------------------------------------------------- 文件
  Future<ToolResult> _readFile(Map<String, dynamic> args) async {
    final path = Policy.resolvePath(ctx.sandbox, (args['path'] ?? '').toString());
    final offset = ((args['offset'] as num?)?.toInt() ?? 1).clamp(1, 1 << 30);
    final limit = ((args['limit'] as num?)?.toInt() ?? 400).clamp(1, 4000);
    final f = await Native.I.readFile(path, maxBytes: 2 * 1024 * 1024);
    if (!f.exists) return ToolResult.err('文件不存在：$path');
    if (f.content.codeUnits.contains(0)) return ToolResult.err('这是二进制文件，无法按文本读取：$path');
    final lines = const LineSplitter().convert(f.content);
    final start = offset - 1;
    if (start >= lines.length) {
      return ToolResult('文件共 ${lines.length} 行，offset=$offset 超出范围');
    }
    final end = (start + limit).clamp(0, lines.length);
    final b = StringBuffer();
    for (var i = start; i < end; i++) {
      b.writeln('${(i + 1).toString().padLeft(4)}| ${lines[i]}');
    }
    if (end < lines.length) b.writeln('… 还有 ${lines.length - end} 行，用 offset=${end + 1} 继续读');
    if (f.truncated) b.writeln('（文件超过 2MB，仅显示前 2MB）');
    return ToolResult(b.toString());
  }

  Future<ToolResult> _writeFile(Map<String, dynamic> args) async {
    final d = Policy.checkWrite(mode: ctx.mode);
    if (!d.allow) return ToolResult.err(d.reason);
    final path = Policy.resolvePath(ctx.sandbox, (args['path'] ?? '').toString());
    final content = (args['content'] ?? '').toString();
    final append = args['append'] == true;
    if (!append) {
      final st = await Native.I.stat(path);
      if (st.exists && st.size > 0) {
        final ok = await ctx.approve(ApprovalRequest(
          tool: 'write_file',
          summary: '覆盖 $path（${util.humanBytes(st.size)}）',
          reason: 'overwrite 已存在文件',
        ));
        if (!ok) return ToolResult.err('用户拒绝覆盖 $path');
      }
    }
    final n = await Native.I.writeFile(path, content, append: append);
    ctx.log('write', '$path (+${util.humanBytes(n)})');
    return ToolResult('已${append ? '追加' : '写入'} $path（${util.humanBytes(n)}，${content.split('\n').length} 行）');
  }

  Future<ToolResult> _editFile(Map<String, dynamic> args) async {
    final d = Policy.checkWrite(mode: ctx.mode);
    if (!d.allow) return ToolResult.err(d.reason);
    final path = Policy.resolvePath(ctx.sandbox, (args['path'] ?? '').toString());
    final oldS = (args['old_string'] ?? '').toString();
    final newS = (args['new_string'] ?? '').toString();
    final all = args['replace_all'] == true;
    if (oldS.isEmpty) return ToolResult.err('old_string 不能为空');
    final f = await Native.I.readFile(path, maxBytes: 4 * 1024 * 1024);
    if (!f.exists) return ToolResult.err('文件不存在：$path');
    final count = oldS.allMatches(f.content).length;
    if (count == 0) {
      return ToolResult.err('未找到 old_string。请先 read_file 确认原文（注意缩进与换行必须完全一致）');
    }
    if (count > 1 && !all) {
      return ToolResult.err('old_string 出现了 $count 次，不唯一。请提供更多上下文，或设置 replace_all=true');
    }
    final next = all ? f.content.replaceAll(oldS, newS) : f.content.replaceFirst(oldS, newS);
    await Native.I.writeFile(path, next);
    ctx.log('edit', '$path (${all ? count : 1} 处替换)');
    return ToolResult('已修改 $path：${all ? count : 1} 处替换，文件现有 ${next.split('\n').length} 行');
  }

  Future<ToolResult> _listDir(Map<String, dynamic> args) async {
    final path = Policy.resolvePath(ctx.sandbox, (args['path'] ?? '.').toString());
    final depth = ((args['depth'] as num?)?.toInt() ?? 1).clamp(1, 4);
    final b = StringBuffer();
    var count = 0;
    Future<void> walk(String dir, int level) async {
      if (count > 500) return;
      List<FileEntry> entries;
      try {
        entries = await Native.I.listDir(dir);
      } catch (e) {
        b.writeln('${'  ' * level}[无法读取] $dir: $e');
        return;
      }
      entries.sort((a, b2) => a.isDir == b2.isDir ? a.name.compareTo(b2.name) : (a.isDir ? -1 : 1));
      for (final e in entries) {
        if (e.name == '.' || e.name == '..') continue;
        count++;
        final pad = '  ' * level;
        final mark = e.isDir ? '📁' : util.glyphForFile(e.name);
        final size = e.isDir ? '' : '  ${util.humanBytes(e.size)}';
        b.writeln('$pad$mark ${e.name}$size');
        if (e.isDir && level + 1 < depth && !_skipDir(e.name)) {
          await walk(e.path, level + 1);
        }
      }
    }

    await walk(path, 0);
    if (count == 0) return ToolResult('$path 是空目录');
    return ToolResult('$path\n${b.toString().trimRight()}');
  }

  bool _skipDir(String name) =>
      const {'.git', 'node_modules', 'build', '.gradle', '.dart_tool', '__pycache__', '.idea'}.contains(name);

  Future<List<FileEntry>> _walkFiles(String root, {int maxFiles = 4000}) async {
    final out = <FileEntry>[];
    Future<void> walk(String dir, int depth) async {
      if (out.length >= maxFiles || depth > 12) return;
      List<FileEntry> entries;
      try {
        entries = await Native.I.listDir(dir);
      } catch (_) {
        return;
      }
      for (final e in entries) {
        if (out.length >= maxFiles) return;
        if (e.isDir) {
          if (!_skipDir(e.name) && !e.name.startsWith('.')) await walk(e.path, depth + 1);
        } else {
          out.add(e);
        }
      }
    }

    await walk(root, 0);
    return out;
  }

  Future<ToolResult> _glob(Map<String, dynamic> args) async {
    final pattern = (args['pattern'] ?? '').toString().trim();
    if (pattern.isEmpty) return ToolResult.err('pattern 不能为空');
    final root = Policy.resolvePath(ctx.sandbox, (args['path'] ?? '.').toString());
    final files = await _walkFiles(root);
    final re = _globToRegex(pattern);
    final hits = files.where((f) => re.hasMatch(util.normalizePath(f.path).substring(root.length).replaceFirst(RegExp(r'^/'), ''))).toList();
    if (hits.isEmpty) return ToolResult('没有匹配 $pattern 的文件（扫描了 ${files.length} 个文件）');
    final b = StringBuffer('匹配 ${hits.length} 个文件：\n');
    for (final f in hits.take(300)) {
      b.writeln('${util.normalizePath(f.path)}  ${util.humanBytes(f.size)}');
    }
    if (hits.length > 300) b.writeln('… 仅显示前 300 条');
    return ToolResult(b.toString().trimRight());
  }

  RegExp _globToRegex(String glob) {
    final b = StringBuffer('^');
    for (var i = 0; i < glob.length; i++) {
      final c = glob[i];
      if (c == '*') {
        if (i + 1 < glob.length && glob[i + 1] == '*') {
          b.write('.*');
          i++;
          if (i + 1 < glob.length && glob[i + 1] == '/') i++;
        } else {
          b.write('[^/]*');
        }
      } else if (c == '?') {
        b.write('[^/]');
      } else if (c == '{') {
        final close = glob.indexOf('}', i);
        if (close > i) {
          final opts = glob.substring(i + 1, close).split(',').map(RegExp.escape).join('|');
          b.write('($opts)');
          i = close;
        } else {
          b.write(RegExp.escape(c));
        }
      } else {
        b.write(RegExp.escape(c));
      }
    }
    b.write(r'$');
    return RegExp(b.toString());
  }

  Future<ToolResult> _grep(Map<String, dynamic> args) async {
    final pattern = (args['pattern'] ?? '').toString();
    if (pattern.isEmpty) return ToolResult.err('pattern 不能为空');
    final root = Policy.resolvePath(ctx.sandbox, (args['path'] ?? '.').toString());
    final include = (args['include'] ?? '').toString().trim();
    final maxResults = ((args['max_results'] as num?)?.toInt() ?? 80).clamp(1, 500);
    RegExp re;
    try {
      re = RegExp(pattern, multiLine: true);
    } on FormatException catch (e) {
      return ToolResult.err('正则无效：${e.message}');
    }
    final includeRe = include.isEmpty ? null : _globToRegex(include);
    // 优先用系统 grep（快）；失败则退回 Dart 扫描
    final grepCmd = include.isEmpty
        ? "grep -rnI -- \"$pattern\" . 2>/dev/null | head -$maxResults"
        : "grep -rnI --include=\"$include\" -- \"$pattern\" . 2>/dev/null | head -$maxResults";
    final r = await Native.I.exec(
      command: grepCmd,
      cwd: root,
      timeoutMs: 30000,
      runner: ShellRunner.app,
      maxOutputBytes: 512 * 1024,
    );
    if (r.exitCode == 0 && r.stdout.trim().isNotEmpty) {
      return ToolResult('[grep]\n${r.stdout.trim()}');
    }
    final files = await _walkFiles(root, maxFiles: 1500);
    final b = StringBuffer();
    var hits = 0;
    for (final f in files) {
      if (includeRe != null && !includeRe.hasMatch(f.name)) continue;
      if (f.size > 1024 * 1024) continue;
      final read = await Native.I.readFile(f.path, maxBytes: 512 * 1024);
      if (!read.exists) continue;
      final lines = const LineSplitter().convert(read.content);
      for (var i = 0; i < lines.length; i++) {
        if (re.hasMatch(lines[i])) {
          b.writeln('${util.normalizePath(f.path)}:${i + 1}: ${util.truncateMiddle(lines[i], 220)}');
          hits++;
          if (hits >= maxResults) break;
        }
      }
      if (hits >= maxResults) break;
    }
    if (hits == 0) return ToolResult('没有匹配 "$pattern" 的内容');
    return ToolResult(b.toString().trimRight());
  }

  // ---------------------------------------------------------------- HTTP
  Future<ToolResult> _httpFetch(Map<String, dynamic> args) async {
    if (!ctx.sandbox.networkEnabled) return ToolResult.err('沙箱已关闭网络访问');
    final url = (args['url'] ?? '').toString().trim();
    final uri = Uri.tryParse(url);
    if (uri == null || !(uri.scheme == 'http' || uri.scheme == 'https')) {
      return ToolResult.err('URL 必须是 http/https：$url');
    }
    final method = ((args['method'] ?? 'GET').toString().toUpperCase());
    final headers = (args['headers'] as Map?)?.map((k, v) => MapEntry(k.toString(), v.toString())) ?? {};
    final body = (args['body'] ?? '').toString();
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    try {
      final req = await client.openUrl(method, uri);
      headers.forEach((k, v) => req.headers.set(k, v));
      if (body.isNotEmpty) req.add(utf8.encode(body));
      final res = await req.close().timeout(const Duration(seconds: 60));
      final text = await res.transform(const Utf8Decoder(allowMalformed: true)).join();
      final head = 'HTTP ${res.statusCode} ${res.reasonPhrase} · ${util.humanBytes(text.length)}';
      return ToolResult('$head\n\n${util.truncateTail(text, 60000)}', isError: res.statusCode >= 400);
    } catch (e) {
      return ToolResult.err('请求失败：$e');
    } finally {
      client.close(force: true);
    }
  }

  // ---------------------------------------------------------------- 待办
  Future<ToolResult> _todoWrite(Map<String, dynamic> args) async {
    final raw = (args['items'] as List?) ?? const [];
    final items = raw
        .map((e) => TodoItem(
              text: ((e as Map)['text'] ?? '').toString(),
              done: e['done'] == true,
            ))
        .where((e) => e.text.isNotEmpty)
        .toList();
    ctx.session.todos = items;
    await ctx.persist();
    if (items.isEmpty) return ToolResult('清单已清空');
    final b = StringBuffer('清单（${items.where((e) => e.done).length}/${items.length}）：\n');
    for (final t in items) {
      b.writeln('${t.done ? '✅' : '⬜'} ${t.text}');
    }
    return ToolResult(b.toString().trimRight());
  }

  // ---------------------------------------------------------------- 目标
  ToolResult _goalGet() {
    final g = ctx.session.goal;
    if (g == null) {
      return ToolResult(jsonEncode({'goal': null, 'activation': 'none'}));
    }
    return ToolResult(jsonEncode({'goal': g.toModelJson(), 'activation': g.activation}));
  }

  Future<ToolResult> _goalCreate(Map<String, dynamic> args) async {
    final objective = (args['objective'] ?? '').toString().trim();
    if (objective.isEmpty) return ToolResult.err('objective 不能为空');
    final maxRounds = ((args['max_rounds'] as num?)?.toInt() ?? 24).clamp(1, 200);
    final current = ctx.session.goal;
    if (current != null && current.phase != GoalPhase.complete) {
      return ToolResult.err(
        '已存在目标（${current.phase.name}，revision=${current.revision}）：同一会话只能有一个目标。'
        '要换目标请先 goal_update action=edit 修改 objective，或 action=complete/blocked 结束它。',
      );
    }
    final g = Goal(id: util.newId('g-'), objective: objective, maxRounds: maxRounds);
    ctx.session.goal = g;
    await ctx.persist();
    ctx.log('goal', 'create: $objective (max ${maxRounds} 轮)');
    return ToolResult(jsonEncode({'goal': g.toModelJson(), 'activation': g.activation}));
  }

  Future<ToolResult> _goalUpdate(Map<String, dynamic> args) async {
    final g = ctx.session.goal;
    if (g == null) return ToolResult.err('当前没有目标（先用 goal_create）');
    final id = (args['goal_id'] ?? '').toString();
    final revision = (args['revision'] as num?)?.toInt() ?? -1;
    final action = (args['action'] ?? '').toString().trim();
    if (id.isNotEmpty && id != g.id) {
      return ToolResult.err('goal_id 不匹配：当前目标是 ${g.id}');
    }
    if (revision != g.revision) {
      return ToolResult.err(
        'revision 过期（期望 $revision，实际 ${g.revision}）。先 goal_get 重新读取再更新。',
      );
    }
    switch (action) {
      case 'edit':
        final obj = (args['objective'] ?? '').toString().trim();
        final mr = (args['max_rounds'] as num?)?.toInt();
        if (obj.isEmpty && mr == null) return ToolResult.err('edit 至少要改 objective 或 max_rounds');
        if (obj.isNotEmpty) g.objective = obj;
        if (mr != null) {
          if (mr < g.roundsStarted) return ToolResult.err('新的 max_rounds 不能小于已用轮次 ${g.roundsStarted}');
          g.maxRounds = mr.clamp(1, 200);
        }
        break;
      case 'pause':
        if (g.phase != GoalPhase.active) return ToolResult.err('只有 active 目标能 pause');
        g.phase = GoalPhase.paused;
        g.armed = false;
        break;
      case 'resume':
        if (g.phase != GoalPhase.paused && g.phase != GoalPhase.blocked) {
          return ToolResult.err('只有 paused/blocked 目标能 resume');
        }
        g.phase = GoalPhase.active;
        g.armed = true;
        g.blockedReason = null;
        g.consecutiveBlocked = 0;
        break;
      case 'complete':
        if (g.phase != GoalPhase.active) return ToolResult.err('只有 active 目标能 complete');
        g.phase = GoalPhase.complete;
        g.armed = false;
        break;
      case 'blocked':
      case 'block':
        final reason = (args['blocked_reason'] ?? '').toString().trim();
        if (reason.isEmpty) return ToolResult.err('blocked 必须给出 blocked_reason（具体条件）');
        if (g.consecutiveBlocked + 1 < 3) {
          g.consecutiveBlocked += 1;
          await ctx.persist();
          return ToolResult.err(
            '同一阻塞条件必须连续 3 轮才允许标记阻塞（当前第 ${g.consecutiveBlocked} 轮）。'
            '换个思路继续试；只在真的无解时再报。',
          );
        }
        g.phase = GoalPhase.blocked;
        g.armed = false;
        g.blockedReason = GoalBlockReason(code: 'model-reported', message: reason);
        break;
      default:
        return ToolResult.err('未知 action：$action（可选 edit/pause/resume/complete/blocked）');
    }
    g.revision += 1;
    g.updatedAt = DateTime.now();
    await ctx.persist();
    ctx.log('goal', '$action → ${g.phase.name} @${g.revision}');
    return ToolResult(jsonEncode({'goal': g.toModelJson(), 'activation': g.activation}));
  }

  // ---------------------------------------------------------------- 记忆
  Future<ToolResult> _memoryWrite(Map<String, dynamic> args) async {
    final text = (args['text'] ?? '').toString();
    if (text.trim().isEmpty) return ToolResult.err('text 不能为空');
    final path = '${ctx.workdir}/.forge/MEMORY.md';
    final mode = (args['mode'] ?? 'append').toString();
    if (mode == 'replace') {
      await Native.I.writeFile(path, text);
      return ToolResult('已重写长期记忆 $path');
    }
    final before = await Native.I.readFile(path);
    final stamp = DateTime.now().toIso8601String().substring(0, 16);
    final merged = (before.exists ? before.content : '# 长期记忆\n') + '\n- ($stamp) $text\n';
    await Native.I.writeFile(path, merged);
    return ToolResult('已追加长期记忆 $path');
  }

  Future<ToolResult> _memoryRead() async {
    final f = await Native.I.readFile('${ctx.workdir}/.forge/MEMORY.md');
    if (!f.exists || f.content.trim().isEmpty) return ToolResult('（暂无长期记忆）');
    return ToolResult(f.content);
  }

  Future<ToolResult> _deviceInfo() async {
    final info = await Native.I.deviceInfo();
    final shizuku = await Native.I.shizukuState();
    final root = await Native.I.hasRoot();
    final storage = await Native.I.storageInfo();
    final allFiles = await Native.I.hasAllFilesAccess();
    final runners = await Native.I.probeRunners();
    return ToolResult([
      '设备：${info.summary}',
      '应用：${info.packageName} v${info.appVersion}',
      '工作区：${ctx.sandbox.workspacePath.isEmpty ? '（未设置）' : ctx.sandbox.workspacePath}',
      '所有文件访问权限：${allFiles ? '已授予' : '未授予'}',
      'Shizuku：${shizuku.label}${shizuku.version.isEmpty ? '' : ' · v${shizuku.version}'}',
      'Root：${root ? '可用' : '不可用'}',
      '可用执行身份：${runners.isEmpty ? 'app' : runners.join(', ')}',
      '存储：${storage.entries.map((e) => '${e.key}=${util.humanBytes((e.value as num?)?.toInt() ?? 0)}').join(' · ')}',
    ].join('\n'));
  }
}
