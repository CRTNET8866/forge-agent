// 复用组件：聊天气泡 / 工具卡片 / 极简 Markdown / 目标条
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/models.dart';
import '../core/util.dart' as util;

const kCodeFont = TextStyle(fontFamily: 'monospace', fontSize: 12.5, height: 1.45);

// ---------------------------------------------------------------------------
// 极简 Markdown：标题 / 列表 / 代码块 / 行内粗体·斜体·代码 / 链接
// ---------------------------------------------------------------------------
class MiniMarkdown extends StatelessWidget {
  const MiniMarkdown(this.text, {super.key, this.baseStyle});
  final String text;
  final TextStyle? baseStyle;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final style = baseStyle ?? TextStyle(fontSize: 14.5, height: 1.55, color: scheme.onSurface);
    final blocks = _parseBlocks(text);
    final children = <Widget>[];
    for (final b in blocks) {
      if (b.kind == 'code') {
        children.add(_CodeBlock(code: b.text, lang: b.lang));
      } else if (b.kind == 'h1' || b.kind == 'h2' || b.kind == 'h3') {
        final size = b.kind == 'h1' ? 19.0 : (b.kind == 'h2' ? 16.5 : 15.0);
        children.add(Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 2),
          child: Text.rich(
            TextSpan(children: _inline(b.text, style.copyWith(fontSize: size, fontWeight: FontWeight.w700), scheme)),
          ),
        ));
      } else if (b.kind == 'li') {
        children.add(Padding(
          padding: const EdgeInsets.only(left: 2, top: 1, bottom: 1),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('• ', style: style.copyWith(color: scheme.primary)),
              Expanded(child: Text.rich(TextSpan(children: _inline(b.text, style, scheme)))),
            ],
          ),
        ));
      } else if (b.kind == 'quote') {
        children.add(Container(
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.only(left: 10, top: 2, bottom: 2),
          decoration: BoxDecoration(
            border: Border(left: BorderSide(color: scheme.primary.withValues(alpha: 0.6), width: 3)),
          ),
          child: Text.rich(TextSpan(children: _inline(b.text, style.copyWith(color: scheme.onSurfaceVariant), scheme))),
        ));
      } else {
        children.add(Text.rich(TextSpan(children: _inline(b.text, style, scheme))));
      }
      children.add(const SizedBox(height: 6));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: children);
  }

  List<_Block> _parseBlocks(String input) {
    final lines = input.split('\n');
    final out = <_Block>[];
    final buf = <String>[];
    var inCode = false;
    var lang = '';
    final codeBuf = <String>[];

    void flush() {
      if (buf.isEmpty) return;
      out.add(_Block('p', buf.join('\n').trim()));
      buf.clear();
    }

    for (final line in lines) {
      final trimmed = line.trimRight();
      if (trimmed.startsWith('```')) {
        if (!inCode) {
          flush();
          inCode = true;
          lang = trimmed.substring(3).trim();
        } else {
          out.add(_Block('code', codeBuf.join('\n'), lang));
          codeBuf.clear();
          inCode = false;
        }
        continue;
      }
      if (inCode) {
        codeBuf.add(line);
        continue;
      }
      if (trimmed.isEmpty) {
        flush();
        continue;
      }
      if (trimmed.startsWith('### ')) {
        flush();
        out.add(_Block('h3', trimmed.substring(4)));
      } else if (trimmed.startsWith('## ')) {
        flush();
        out.add(_Block('h2', trimmed.substring(3)));
      } else if (trimmed.startsWith('# ')) {
        flush();
        out.add(_Block('h1', trimmed.substring(2)));
      } else if (RegExp(r'^[-*+]\s+').hasMatch(trimmed)) {
        flush();
        out.add(_Block('li', trimmed.replaceFirst(RegExp(r'^[-*+]\s+'), '')));
      } else if (RegExp(r'^\d+[.)]\s+').hasMatch(trimmed)) {
        flush();
        out.add(_Block('li', trimmed));
      } else if (trimmed.startsWith('> ')) {
        flush();
        out.add(_Block('quote', trimmed.substring(2)));
      } else if (trimmed == '---' || trimmed == '***') {
        flush();
        out.add(_Block('quote', '——'));
      } else {
        buf.add(trimmed);
      }
    }
    flush();
    if (inCode && codeBuf.isNotEmpty) out.add(_Block('code', codeBuf.join('\n'), lang));
    return out;
  }

  List<InlineSpan> _inline(String text, TextStyle style, ColorScheme scheme) {
    final spans = <InlineSpan>[];
    final re = RegExp(r'(`[^`]+`|\*\*[^*]+\*\*|\*[^*]+\*|\[[^\]]+\]\([^)]+\)|https?://\S+)');
    var last = 0;
    for (final m in re.allMatches(text)) {
      if (m.start > last) spans.add(TextSpan(text: text.substring(last, m.start), style: style));
      final tok = m.group(0)!;
      if (tok.startsWith('`')) {
        spans.add(TextSpan(
          text: tok.substring(1, tok.length - 1),
          style: style.copyWith(fontFamily: 'monospace', backgroundColor: scheme.primary.withValues(alpha: 0.10)),
        ));
      } else if (tok.startsWith('**')) {
        spans.add(TextSpan(text: tok.substring(2, tok.length - 2), style: style.copyWith(fontWeight: FontWeight.w700)));
      } else if (tok.startsWith('*')) {
        spans.add(TextSpan(text: tok.substring(1, tok.length - 1), style: style.copyWith(fontStyle: FontStyle.italic)));
      } else if (tok.startsWith('[')) {
        final label = tok.substring(1, tok.indexOf(']'));
        spans.add(TextSpan(text: label, style: style.copyWith(color: scheme.primary, decoration: TextDecoration.underline)));
      } else {
        spans.add(TextSpan(text: tok, style: style.copyWith(color: scheme.primary)));
      }
      last = m.end;
    }
    if (last < text.length) spans.add(TextSpan(text: text.substring(last), style: style));
    return spans;
  }
}

class _Block {
  _Block(this.kind, this.text, [this.lang = '']);
  final String kind;
  final String text;
  final String lang;
}

class _CodeBlock extends StatelessWidget {
  const _CodeBlock({required this.code, required this.lang});
  final String code;
  final String lang;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.75),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5))),
            ),
            child: Row(
              children: [
                Text(lang.isEmpty ? 'code' : lang, style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
                const Spacer(),
                InkWell(
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: code));
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已复制代码')));
                  },
                  child: Icon(Icons.copy_rounded, size: 14, color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.all(10),
            child: Text(code, style: kCodeFont.copyWith(color: scheme.onSurface)),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 消息气泡
// ---------------------------------------------------------------------------
class MessageBubble extends StatelessWidget {
  const MessageBubble({
    super.key,
    required this.message,
    this.onRetry,
    this.showReasoning = true,
  });

  final ChatMessage message;
  final VoidCallback? onRetry;
  final bool showReasoning;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final m = message;

    if (m.role == MsgRole.tool) {
      return _ToolResultCard(message: m);
    }
    if (m.role == MsgRole.user) {
      final isGoalRound = m.hidden || m.text.startsWith('<goal_round>');
      if (isGoalRound) {
        if (!showReasoning) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
          child: Row(
            children: [
              Icon(Icons.flag_rounded, size: 14, color: scheme.primary),
              const SizedBox(width: 6),
              Text('目标续跑 · 第 ${m.round} 轮', style: TextStyle(fontSize: 12, color: scheme.primary)),
              Expanded(child: Divider(indent: 10, color: scheme.primary.withValues(alpha: 0.3))),
            ],
          ),
        );
      }
      return Align(
        alignment: Alignment.centerRight,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 560),
          margin: const EdgeInsets.only(top: 6, bottom: 6, left: 40),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: scheme.primary.withValues(alpha: 0.16),
            borderRadius: const BorderRadius.only(
              topLeft: Radius.circular(16),
              topRight: Radius.circular(4),
              bottomLeft: Radius.circular(16),
              bottomRight: Radius.circular(16),
            ),
            border: Border.all(color: scheme.primary.withValues(alpha: 0.35)),
          ),
          child: Text(m.text, style: TextStyle(fontSize: 14.5, height: 1.5, color: scheme.onSurface)),
        ),
      );
    }

    if (m.role == MsgRole.system) {
      return Container(
        margin: const EdgeInsets.symmetric(vertical: 6),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: (m.error ? scheme.error : scheme.secondary).withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: [
            Icon(m.error ? Icons.error_outline : Icons.info_outline,
                size: 16, color: m.error ? scheme.error : scheme.secondary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(m.text,
                  style: TextStyle(fontSize: 13, color: m.error ? scheme.error : scheme.onSurfaceVariant)),
            ),
          ],
        ),
      );
    }

    // assistant
    return Container(
      margin: const EdgeInsets.only(top: 4, bottom: 6, right: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.smart_toy_outlined, size: 14, color: scheme.secondary),
              const SizedBox(width: 6),
              Text('Forge', style: TextStyle(fontSize: 12, color: scheme.secondary, fontWeight: FontWeight.w600)),
              if (m.round > 0)
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Text('R${m.round}', style: TextStyle(fontSize: 10, color: scheme.onSurfaceVariant)),
                ),
              const Spacer(),
              InkWell(
                onTap: () {
                  Clipboard.setData(ClipboardData(text: m.text));
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已复制')));
                },
                child: Icon(Icons.copy_rounded, size: 14, color: scheme.onSurfaceVariant),
              ),
              if (onRetry != null)
                InkWell(
                  onTap: onRetry,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 10),
                    child: Icon(Icons.refresh_rounded, size: 15, color: scheme.onSurfaceVariant),
                  ),
                ),
            ],
          ),
          if (showReasoning && m.reasoning.trim().isNotEmpty) _ReasoningBlock(text: m.reasoning),
          if (m.text.trim().isEmpty && m.toolCalls.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(children: [
                SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(strokeWidth: 2, color: scheme.primary),
                ),
                const SizedBox(width: 8),
                Text('思考中…', style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
              ]),
            )
          else if (m.text.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: MiniMarkdown(m.text),
            ),
          for (final call in m.toolCalls) _ToolCallCard(call: call),
        ],
      ),
    );
  }
}

class _ReasoningBlock extends StatefulWidget {
  const _ReasoningBlock({required this.text});
  final String text;

  @override
  State<_ReasoningBlock> createState() => _ReasoningBlockState();
}

class _ReasoningBlockState extends State<_ReasoningBlock> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: () => setState(() => _open = !_open),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(
                children: [
                  Icon(_open ? Icons.expand_less : Icons.expand_more, size: 16, color: scheme.onSurfaceVariant),
                  const SizedBox(width: 4),
                  Text('思考过程 · ${widget.text.length} 字',
                      style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant)),
                ],
              ),
            ),
          ),
          if (_open)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
              child: Text(widget.text,
                  style: TextStyle(fontSize: 12.5, height: 1.5, color: scheme.onSurfaceVariant)),
            ),
        ],
      ),
    );
  }
}

class _ToolCallCard extends StatelessWidget {
  const _ToolCallCard({required this.call});
  final ToolCall call;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final icon = _iconFor(call.name);
    return Container(
      margin: const EdgeInsets.only(top: 4),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: scheme.tertiary.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.tertiary.withValues(alpha: 0.25)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 14, color: scheme.tertiary),
          const SizedBox(width: 7),
          Text(call.name, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: scheme.tertiary)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              util.truncateMiddle(call.argSummary, 120),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, fontFamily: 'monospace', color: scheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }

  IconData _iconFor(String name) {
    switch (name) {
      case 'shell':
        return Icons.terminal_rounded;
      case 'read_file':
        return Icons.description_outlined;
      case 'write_file':
      case 'edit_file':
        return Icons.edit_note_rounded;
      case 'list_dir':
      case 'glob':
      case 'grep':
        return Icons.folder_open_rounded;
      case 'http_fetch':
        return Icons.public_rounded;
      case 'todo_write':
        return Icons.checklist_rounded;
      default:
        if (name.startsWith('goal_')) return Icons.flag_rounded;
        return Icons.bolt_rounded;
    }
  }
}

class _ToolResultCard extends StatefulWidget {
  const _ToolResultCard({required this.message});
  final ChatMessage message;

  @override
  State<_ToolResultCard> createState() => _ToolResultCardState();
}

class _ToolResultCardState extends State<_ToolResultCard> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final m = widget.message;
    final lines = m.text.split('\n').length;
    final color = m.error ? scheme.error : scheme.onSurfaceVariant;
    return Container(
      margin: const EdgeInsets.only(left: 18, bottom: 4),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: (m.error ? scheme.error : scheme.outlineVariant).withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: () => setState(() => _open = !_open),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(
                children: [
                  Icon(m.error ? Icons.error_outline : Icons.check_circle_outline,
                      size: 13, color: m.error ? scheme.error : const Color(0xFF4CAF7D)),
                  const SizedBox(width: 6),
                  Text('${m.toolName ?? 'tool'} 结果',
                      style: TextStyle(fontSize: 11.5, color: color, fontWeight: FontWeight.w600)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      util.truncateMiddle(m.text.replaceAll('\n', ' ⏎ '), 90),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
                    ),
                  ),
                  Text('$lines 行', style: TextStyle(fontSize: 10, color: scheme.onSurfaceVariant)),
                  Icon(_open ? Icons.expand_less : Icons.expand_more, size: 16, color: scheme.onSurfaceVariant),
                ],
              ),
            ),
          ),
          if (_open)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SelectableText(m.text, style: kCodeFont.copyWith(color: color)),
              ),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 目标状态条
// ---------------------------------------------------------------------------
class GoalBar extends StatelessWidget {
  const GoalBar({
    super.key,
    required this.goal,
    required this.onOpen,
    this.onPause,
    this.onResume,
    this.onContinue,
  });

  final Goal goal;
  final VoidCallback onOpen;
  final VoidCallback? onPause;
  final VoidCallback? onResume;
  final VoidCallback? onContinue;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = switch (goal.phase) {
      GoalPhase.active => const Color(0xFF4CAF7D),
      GoalPhase.paused => const Color(0xFFE0A73C),
      GoalPhase.blocked => scheme.error,
      GoalPhase.complete => scheme.primary,
    };
    final progress = goal.maxRounds == 0 ? 0.0 : (goal.roundsStarted / goal.maxRounds).clamp(0.0, 1.0);
    return InkWell(
      onTap: onOpen,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 9, 8, 9),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.10),
          border: Border(bottom: BorderSide(color: color.withValues(alpha: 0.35))),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.flag_rounded, size: 15, color: color),
                const SizedBox(width: 6),
                Text(goalPhaseLabel(goal.phase), style: TextStyle(fontSize: 12, color: color, fontWeight: FontWeight.w700)),
                const SizedBox(width: 8),
                Text('${goal.roundsStarted}/${goal.maxRounds} 轮',
                    style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
                const Spacer(),
                if (goal.phase == GoalPhase.active && onPause != null)
                  _miniBtn(Icons.pause_rounded, onPause!)
                else if (goal.phase != GoalPhase.complete && onResume != null)
                  _miniBtn(Icons.play_arrow_rounded, onResume!),
                if (goal.phase == GoalPhase.active && onContinue != null)
                  _miniBtn(Icons.skip_next_rounded, onContinue!),
                _miniBtn(Icons.chevron_right_rounded, onOpen),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              goal.objective,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, color: scheme.onSurface, fontWeight: FontWeight.w500),
            ),
            if (goal.blockedReason != null)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text('阻塞 ${goal.blockedReason!.code}: ${goal.blockedReason!.message}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: scheme.error)),
              ),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 3,
                backgroundColor: color.withValues(alpha: 0.15),
                valueColor: AlwaysStoppedAnimation(color),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _miniBtn(IconData icon, VoidCallback onTap) => InkResponse(
        onTap: onTap,
        radius: 18,
        child: Padding(
          padding: const EdgeInsets.all(5),
          child: Icon(icon, size: 17),
        ),
      );
}

// ---------------------------------------------------------------------------
// 小组件
// ---------------------------------------------------------------------------
class SectionCard extends StatelessWidget {
  const SectionCard({super.key, required this.title, required this.children, this.trailing, this.icon});
  final String title;
  final List<Widget> children;
  final Widget? trailing;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (icon != null) ...[
                  Icon(icon, size: 16, color: scheme.primary),
                  const SizedBox(width: 6),
                ],
                Text(title, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
                const Spacer(),
                if (trailing != null) trailing!,
              ],
            ),
            const SizedBox(height: 8),
            ...children,
          ],
        ),
      ),
    );
  }
}

class KV extends StatelessWidget {
  const KV(this.k, this.v, {super.key, this.color, this.onTap, this.mono = false});
  final String k;
  final String v;
  final Color? color;
  final VoidCallback? onTap;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 96,
              child: Text(k, style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
            ),
            Expanded(
              child: Text(
                v,
                style: TextStyle(
                  fontSize: 12.5,
                  fontFamily: mono ? 'monospace' : null,
                  color: color ?? scheme.onSurface,
                  height: 1.4,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class Pill extends StatelessWidget {
  const Pill(this.text, {super.key, this.color, this.icon});
  final String text;
  final Color? color;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final c = color ?? scheme.primary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: c.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 11, color: c),
            const SizedBox(width: 3),
          ],
          Text(text, style: TextStyle(fontSize: 11, color: c, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }
}

/// 消息流上方的「回到底部」浮钮：visible 控制淡入淡出，隐藏时不拦截点击。
class JumpToBottom extends StatelessWidget {
  const JumpToBottom({
    super.key,
    required this.visible,
    required this.onTap,
    this.bottom = 12,
    this.right = 14,
  });

  final bool visible;
  final VoidCallback onTap;
  final double bottom;
  final double right;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Positioned(
      right: right,
      bottom: bottom,
      child: IgnorePointer(
        ignoring: !visible,
        child: AnimatedOpacity(
          opacity: visible ? 1 : 0,
          duration: const Duration(milliseconds: 150),
          child: Material(
            color: scheme.surfaceContainerHighest,
            elevation: 4,
            shape: const CircleBorder(),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Icon(
                  Icons.keyboard_double_arrow_down_rounded,
                  size: 22,
                  color: scheme.onSurface,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
