// 全局状态：配置 + 会话 + 原生能力状态 + 目标操作
import 'package:flutter/material.dart';

import '../core/models.dart';
import '../core/util.dart' as util;
import '../services/engine.dart';
import '../services/native.dart';
import '../services/store.dart';
import '../services/tools.dart';

class AppState extends ChangeNotifier {
  AppState() {
    engine = AgentEngine(config: Store.I.config);
    engine.addListener(_onEngineChanged);
    engine.onLog = (kind, message) {
      Store.I.appendLog('$kind: $message');
    };
  }

  late final AgentEngine engine;

  final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

  bool ready = false;
  String bootError = '';

  List<Session> sessions = [];
  Session? active;

  DeviceInfo? device;
  ShizukuState? shizuku;
  bool allFilesAccess = false;
  List<String> runners = const ['app'];

  AppConfig get config => Store.I.config;

  void _onEngineChanged() => notifyListeners();

  // ------------------------------------------------------------------ 启动
  Future<void> boot() async {
    try {
      await Store.I.init();
      // 手机上如果有 wb-token.txt（adb push 过来的），自动导入成 WorkBuddy 令牌
      try {
        final note = await Store.I.importWorkBuddyToken();
        if (note.isNotEmpty) bootError = note;
      } catch (_) {}
      engine.config = Store.I.config;
      sessions = await Store.I.loadSessions();
      if (sessions.isEmpty) {
        final s = _blankSession();
        sessions = [s];
        await Store.I.saveSession(s);
      }
      active = sessions.first;
      engine.attach(active!);
      await refreshNative();
      await engine.reloadMemory();
      ready = true;
    } catch (e) {
      bootError = '$e';
      ready = true;
    }
    notifyListeners();
  }

  Future<void> refreshNative() async {
    try {
      device = await Native.I.deviceInfo();
      shizuku = await Native.I.shizukuState();
      allFilesAccess = await Native.I.hasAllFilesAccess();
      runners = await Native.I.probeRunners();
      if (runners.isEmpty) runners = const ['app'];
    } catch (_) {
      // 原生桥不可用时保持默认值（例如在桌面调试）
    }
  }

  Session _blankSession() => Session(
        id: util.newId('s-'),
        title: '新会话',
        providerId: config.activeProviderId,
        mode: config.mode,
      );

  // ------------------------------------------------------------------ 会话
  Future<Session> newSession({String title = '新会话'}) async {
    final s = _blankSession();
    s.title = title;
    sessions.insert(0, s);
    active = s;
    engine.attach(s);
    await Store.I.saveSession(s);
    notifyListeners();
    return s;
  }

  Future<void> select(Session s) async {
    if (engine.running) await engine.stop();
    active = s;
    engine.attach(s);
    await engine.reloadMemory();
    notifyListeners();
  }

  Future<void> deleteSession(Session s) async {
    if (engine.running) await engine.stop();
    sessions.removeWhere((e) => e.id == s.id);
    await Store.I.deleteSession(s.id);
    if (sessions.isEmpty) {
      await newSession();
    } else if (active?.id == s.id) {
      active = sessions.first;
      engine.attach(active!);
    }
    notifyListeners();
  }

  Future<void> renameSession(Session s, String title) async {
    s.title = title;
    await Store.I.saveSession(s);
    notifyListeners();
  }

  Future<void> persistActive() async {
    final s = active;
    if (s == null) return;
    await Store.I.saveSession(s);
    notifyListeners();
  }

  // ------------------------------------------------------------------ 配置
  Future<void> saveConfig() async {
    engine.config = Store.I.config;
    await Store.I.saveConfig();
    notifyListeners();
  }

  void setMode(AgentMode mode) {
    final s = active;
    if (s != null) s.mode = mode;
    Store.I.config.mode = mode;
    persistActive();
    saveConfig();
  }

  // ------------------------------------------------------------------ 目标
  Goal? get goal => active?.goal;

  Future<void> createGoal(String objective, {int maxRounds = 24}) async {
    final s = active;
    if (s == null) return;
    final cur = s.goal;
    if (cur != null && cur.phase != GoalPhase.complete) return;
    final g = Goal(id: util.newId('g-'), objective: objective.trim(), maxRounds: maxRounds);
    s.goal = g;
    await persistActive();
    notifyListeners();
  }

  Future<void> goalEdit(String objective, {int? maxRounds}) async {
    final g = goal;
    if (g == null) return;
    if (objective.trim().isNotEmpty) g.objective = objective.trim();
    if (maxRounds != null && maxRounds >= g.roundsStarted) g.maxRounds = maxRounds;
    g.revision += 1;
    g.updatedAt = DateTime.now();
    await persistActive();
  }

  Future<void> goalPause() async {
    final g = goal;
    if (g == null || g.phase != GoalPhase.active) return;
    g.phase = GoalPhase.paused;
    g.armed = false;
    g.revision += 1;
    g.updatedAt = DateTime.now();
    await persistActive();
  }

  Future<void> goalResume() async {
    final g = goal;
    if (g == null || (g.phase != GoalPhase.paused && g.phase != GoalPhase.blocked)) return;
    g.phase = GoalPhase.active;
    g.armed = true;
    g.blockedReason = null;
    g.consecutiveBlocked = 0;
    g.revision += 1;
    g.updatedAt = DateTime.now();
    await persistActive();
  }

  Future<void> goalComplete({String evidence = ''}) async {
    final g = goal;
    if (g == null || g.phase != GoalPhase.active) return;
    g.phase = GoalPhase.complete;
    g.armed = false;
    g.revision += 1;
    g.updatedAt = DateTime.now();
    final s = active;
    if (s != null) {
      s.messages.add(ChatMessage(
        id: util.newId('m-'),
        role: MsgRole.system,
        text: '目标已完成${evidence.isEmpty ? '' : '：$evidence'}',
        createdAt: DateTime.now(),
      ));
    }
    await persistActive();
  }

  Future<void> goalBlock(String reason) async {
    final g = goal;
    if (g == null) return;
    g.phase = GoalPhase.blocked;
    g.armed = false;
    g.blockedReason = GoalBlockReason(code: 'human-reported', message: reason);
    g.revision += 1;
    g.updatedAt = DateTime.now();
    await persistActive();
  }

  Future<void> goalClear() async {
    final s = active;
    if (s == null) return;
    s.goal = null;
    s.roundLog = [];
    await persistActive();
  }

  /// 让引擎继续推进未完成的目标
  Future<void> continueGoal() async {
    final s = active;
    final g = s?.goal;
    if (s == null || g == null) return;
    if (g.phase == GoalPhase.paused || g.phase == GoalPhase.blocked) {
      await goalResume();
    }
    if (engine.running) return;
    await engine.send('继续推进目标，不要在未完成时停下。');
  }

  // ------------------------------------------------------------------ 审批
  Future<bool> showApproval(ApprovalRequest req) async {
    final ctx = navigatorKey.currentContext;
    if (ctx == null) return false;
    final ok = await showDialog<bool>(
      context: ctx,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        title: Row(
          children: [
            Icon(req.dangerous ? Icons.warning_amber_rounded : Icons.verified_user_outlined,
                color: req.dangerous ? Colors.orangeAccent : null),
            const SizedBox(width: 8),
            Expanded(child: Text('需要批准 · ${req.tool}')),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (req.reason.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(req.reason, style: const TextStyle(color: Color(0xFF9AA4B2))),
                ),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Theme.of(c).colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: SelectableText(req.summary, style: const TextStyle(fontFamily: 'monospace', fontSize: 13)),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(c).pop(false), child: const Text('拒绝')),
          FilledButton(onPressed: () => Navigator.of(c).pop(true), child: const Text('允许')),
        ],
      ),
    );
    return ok == true;
  }

  // ------------------------------------------------------------------ 工作区
  Future<void> pickWorkspace() async {
    final pick = await Native.I.pickDirectory();
    if (pick == null) return;
    if (pick.path.isEmpty) {
      bootError = '该目录无法映射为真实路径（可能是网盘/SAF 虚拟目录）。请选择内部存储下的目录，或授予「所有文件访问」权限。';
      notifyListeners();
      return;
    }
    config.sandbox.workspacePath = pick.path;
    config.sandbox.workspaceUri = pick.uri;
    config.sandbox.workspaceLabel = pick.label.isEmpty ? pick.path : pick.label;
    await saveConfig();
    await engine.reloadMemory();
  }

  Future<void> setWorkspacePath(String path) async {
    config.sandbox.workspacePath = path;
    config.sandbox.workspaceLabel = path;
    await saveConfig();
    await engine.reloadMemory();
  }

  Future<void> requestAllFiles() async {
    await Native.I.requestAllFilesAccess();
    await Future<void>.delayed(const Duration(milliseconds: 400));
    await refreshNative();
    notifyListeners();
  }

  Future<void> requestShizuku() async {
    await Native.I.requestShizuku();
    await Future<void>.delayed(const Duration(milliseconds: 800));
    await refreshNative();
    notifyListeners();
  }

  Future<void> toggleWakelock(bool on) async {
    try {
      await Native.I.wakelock(on);
    } catch (_) {}
  }
}
