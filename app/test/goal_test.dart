import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:forge/core/models.dart';
import 'package:forge/core/util.dart' as util;
import 'package:forge/services/engine.dart' show renderGoalRoundPrompt;

void main() {
  group('Goal 状态机', () {
    test('新建目标默认 active + armed，轮次 0', () {
      final g = Goal(id: 'g-1', objective: '构建 APK');
      expect(g.phase, GoalPhase.active);
      expect(g.armed, isTrue);
      expect(g.activation, 'armed');
      expect(g.roundsStarted, 0);
      expect(g.canContinue, isTrue);
    });

    test('轮次耗尽后 canContinue 为 false', () {
      final g = Goal(id: 'g-1', objective: 'x', maxRounds: 2, roundsStarted: 2);
      expect(g.canContinue, isFalse);
    });

    test('paused 目标不再可续跑', () {
      final g = Goal(id: 'g-1', objective: 'x').copyWith(phase: GoalPhase.paused, armed: false);
      expect(g.isLive, isFalse);
      expect(g.activation, 'disarmed');
      expect(g.canContinue, isFalse);
    });

    test('JSON 往返保持字段与阻塞原因', () {
      final g = Goal(
        id: 'g-9',
        objective: '把 release APK 打出来',
        phase: GoalPhase.blocked,
        maxRounds: 8,
        roundsStarted: 3,
        armed: false,
        blockedReason: GoalBlockReason(code: 'round-limit', message: '达到上限'),
      );
      g.revision = 4;
      final back = Goal.fromJson(jsonDecode(jsonEncode(g.toJson())) as Map<String, dynamic>);
      expect(back.id, g.id);
      expect(back.objective, g.objective);
      expect(back.phase, GoalPhase.blocked);
      expect(back.revision, 4);
      expect(back.maxRounds, 8);
      expect(back.roundsStarted, 3);
      expect(back.blockedReason!.code, 'round-limit');
      expect(back.activation, 'disarmed');
    });

    test('给模型的结构包含 CAS 必需字段', () {
      final g = Goal(id: 'g-3', objective: 'o', maxRounds: 5);
      final m = g.toModelJson();
      expect(m['id'], 'g-3');
      expect(m['revision'], 1);
      expect(m['phase'], 'active');
      expect(m['roundsStarted'], 0);
      expect(m['maxGoalRounds'], 5);
      expect(m['activation'], 'armed');
    });

    test('续跑提示包含目标与轮次（对齐 dsh prompt.ts）', () {
      final g = Goal(id: 'g-1', objective: '把文档写完', maxRounds: 6);
      final text = renderGoalRoundPrompt(g, 2);
      expect(text, contains('<goal_round>'));
      expect(text, contains('把文档写完'));
      expect(text, contains('Round: 2/6'));
      expect(text, contains('mark it complete'));
    });
  });

  group('Session 序列化', () {
    test('消息、目标、待办都能往返', () {
      final s = Session(id: 's-1', title: '测试会话')
        ..messages.add(ChatMessage(id: 'm-1', role: MsgRole.user, text: '你好'))
        ..messages.add(ChatMessage(
          id: 'm-2',
          role: MsgRole.assistant,
          text: '执行命令',
          toolCalls: [
            ToolCall(id: 'c-1', name: 'shell', arguments: const {'command': 'ls -la'}),
          ],
        ))
        ..messages.add(ChatMessage(id: 'm-3', role: MsgRole.tool, toolCallId: 'c-1', toolName: 'shell', text: 'file1\nfile2'))
        ..todos.add(TodoItem(text: '读代码'))
        ..goal = Goal(id: 'g-1', objective: '目标');

      final back = Session.fromJson(jsonDecode(jsonEncode(s.toJson())) as Map<String, dynamic>);
      expect(back.messages.length, 3);
      expect(back.messages[1].toolCalls.first.name, 'shell');
      expect(back.messages[2].toolCallId, 'c-1');
      expect(back.goal!.objective, '目标');
      expect(back.todos.first.text, '读代码');
    });
  });

  group('工具函数', () {
    test('路径拼接与 jbail 检查', () {
      expect(util.joinPath('/sdcard/app', './lib/../lib/a.dart'), '/sdcard/app/lib/a.dart');
      expect(util.isInside('/sdcard/app', '/sdcard/app/lib/a.dart'), isTrue);
      expect(util.isInside('/sdcard/app', '/sdcard/other'), isFalse);
      expect(util.isInside('/sdcard/app', '/sdcard/app2/x'), isFalse);
    });

    test('正则命中（含写错正则时的退化匹配）', () {
      expect(util.anyRegexMatch([r'\brm\b'], 'rm -rf build'), isTrue);
      expect(util.anyRegexMatch([r'\brm\b'], 'echo rm'), isTrue);
      expect(util.anyRegexMatch(['['], 'a [ b'), isTrue); // 非法正则 → 子串兜底
    });

    test('token 估算与截断', () {
      expect(util.estimateTokens('abcd'), greaterThan(0));
      expect(util.truncateTail('a' * 100, 10).length, lessThan(40));
    });
  });
}
