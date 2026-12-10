// 通用工具：id、时间、截断、正则匹配、token 估算
import 'dart:math';

final Random _rnd = Random.secure();

String newId([String prefix = '']) {
  final ts = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
  final r = List.generate(4, (_) => _rnd.nextInt(36).toRadixString(36)).join();
  return '$prefix$ts$r';
}

String fmtTime(DateTime t) {
  final now = DateTime.now();
  final diff = now.difference(t);
  if (diff.inMinutes < 1) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
  if (diff.inHours < 24) return '${diff.inHours} 小时前';
  if (diff.inDays < 7) return '${diff.inDays} 天前';
  return '${t.year}-${_2(t.month)}-${_2(t.day)}';
}

String fmtClock(DateTime t) => '${_2(t.hour)}:${_2(t.minute)}:${_2(t.second)}';

String _2(int v) => v.toString().padLeft(2, '0');

String humanBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
}

String truncateMiddle(String s, int max) {
  if (s.length <= max) return s;
  final half = (max - 5) ~/ 2;
  return '${s.substring(0, half)} ... ${s.substring(s.length - half)}';
}

String truncateTail(String s, int max) {
  if (s.length <= max) return s;
  return '... [省略 ${s.length - max} 字符]\n${s.substring(s.length - max)}';
}

/// 粗略 token 估算：中文 1 字 ≈ 1 token，英文 ≈ 4 字符/token
int estimateTokens(String text) {
  var cjk = 0;
  for (final code in text.runes) {
    if (code >= 0x4E00 && code <= 0x9FFF) cjk++;
  }
  final rest = text.length - cjk;
  return cjk + (rest / 4).ceil();
}

bool anyRegexMatch(List<String> patterns, String input) {
  for (final p in patterns) {
    if (p.trim().isEmpty) continue;
    try {
      if (RegExp(p, caseSensitive: false, multiLine: true).hasMatch(input)) return true;
    } on FormatException {
      // 用户写错正则时退化为子串匹配
      if (input.toLowerCase().contains(p.toLowerCase())) return true;
    }
  }
  return false;
}

String normalizePath(String p) {
  var s = p.replaceAll('\\', '/');
  while (s.contains('//')) {
    s = s.replaceAll('//', '/');
  }
  if (s.length > 1 && s.endsWith('/')) s = s.substring(0, s.length - 1);
  return s;
}

/// 解析 ./a/../b 这类相对路径（不访问文件系统）
String joinPath(String base, String child) {
  if (child.startsWith('/')) return normalizePath(child);
  final parts = <String>[];
  for (final seg in normalizePath(base).split('/')) {
    if (seg.isEmpty) continue;
    parts.add(seg);
  }
  for (final seg in normalizePath(child).split('/')) {
    if (seg.isEmpty || seg == '.') continue;
    if (seg == '..') {
      if (parts.isNotEmpty) parts.removeLast();
    } else {
      parts.add(seg);
    }
  }
  return '/${parts.join('/')}';
}

bool isInside(String root, String target) {
  final r = normalizePath(root);
  final t = normalizePath(target);
  return t == r || t.startsWith('$r/');
}

String glyphForFile(String name) {
  final n = name.toLowerCase();
  if (n.endsWith('.dart') || n.endsWith('.kt') || n.endsWith('.java')) return '◈';
  if (n.endsWith('.py') || n.endsWith('.js') || n.endsWith('.ts') || n.endsWith('.sh')) return '⌘';
  if (n.endsWith('.md') || n.endsWith('.txt')) return '¶';
  if (n.endsWith('.json') || n.endsWith('.yaml') || n.endsWith('.yml') || n.endsWith('.toml')) return '⛁';
  if (n.endsWith('.png') || n.endsWith('.jpg') || n.endsWith('.webp') || n.endsWith('.gif')) return '▣';
  if (n.endsWith('.apk') || n.endsWith('.zip') || n.endsWith('.tar') || n.endsWith('.gz')) return '⛃';
  return '·';
}
