// Forge Agent — 核心数据模型
//
// 目标（Goal）模型严格对齐 DeepSeek Harness 的 goal 子系统语义：
//   phase: active | paused | blocked | complete（持久化命运）
//   armed: 进程内「允许自动续跑」开关，不当作承诺持久化
//   revision: 每次持久化变更 +1，所有修改都要求 CAS
import 'dart:convert';

// ---------------------------------------------------------------------------
// 枚举
// ---------------------------------------------------------------------------
enum GoalPhase { active, paused, blocked, complete }

GoalPhase goalPhaseFrom(Object? v) {
  switch (v?.toString()) {
    case 'active':
      return GoalPhase.active;
    case 'paused':
      return GoalPhase.paused;
    case 'blocked':
      return GoalPhase.blocked;
    case 'complete':
      return GoalPhase.complete;
    default:
      return GoalPhase.active;
  }
}

String goalPhaseKey(GoalPhase p) => p.name;

String goalPhaseLabel(GoalPhase p) {
  switch (p) {
    case GoalPhase.active:
      return '进行中';
    case GoalPhase.paused:
      return '已暂停';
    case GoalPhase.blocked:
      return '被阻塞';
    case GoalPhase.complete:
      return '已完成';
  }
}

/// 代理运行档位
enum AgentMode {
  /// 只读问答，不执行任何命令
  ask,

  /// 正常代理：写操作与危险命令需要批准
  agent,

  /// 计划模式：只读探索 + 产出计划，不许改文件
  plan,

  /// 全权托管：不再询问
  yolo,
}

extension AgentModeX on AgentMode {
  String get label {
    switch (this) {
      case AgentMode.ask:
        return '问答';
      case AgentMode.agent:
        return '代理';
      case AgentMode.plan:
        return '计划';
      case AgentMode.yolo:
        return '全权';
    }
  }

  String get hint {
    switch (this) {
      case AgentMode.ask:
        return '只读：禁止写文件与执行命令';
      case AgentMode.agent:
        return '写入/危险命令需要你批准';
      case AgentMode.plan:
        return '只读探索，产出可执行计划';
      case AgentMode.yolo:
        return '全部放行，谨慎使用';
    }
  }

  bool get canWrite => this == AgentMode.agent || this == AgentMode.yolo;
  bool get canExec => this != AgentMode.ask;
  bool get autoApprove => this == AgentMode.yolo;
}

/// 命令提权方式
enum ShellRunner { app, shizuku, su }

extension ShellRunnerX on ShellRunner {
  String get label {
    switch (this) {
      case ShellRunner.app:
        return '应用沙箱';
      case ShellRunner.shizuku:
        return 'Shizuku(shell)';
      case ShellRunner.su:
        return 'Root(su)';
    }
  }
}

// ---------------------------------------------------------------------------
// 消息
// ---------------------------------------------------------------------------
enum MsgRole { user, assistant, tool, system }

class ToolCall {
  ToolCall({
    required this.id,
    required this.name,
    required this.arguments,
    this.raw = '',
  });

  final String id;
  final String name;
  final Map<String, dynamic> arguments;
  final String raw;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'arguments': arguments,
        'raw': raw,
      };

  factory ToolCall.fromJson(Map<String, dynamic> j) => ToolCall(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        arguments: (j['arguments'] as Map?)?.cast<String, dynamic>() ?? const {},
        raw: (j['raw'] ?? '').toString(),
      );

  String get argSummary {
    if (arguments.isEmpty) return '';
    final cmd = arguments['command'] ?? arguments['path'] ?? arguments['url'];
    if (cmd != null) return cmd.toString();
    return jsonEncode(arguments);
  }
}

class ChatMessage {
  ChatMessage({
    required this.id,
    required this.role,
    this.text = '',
    this.reasoning = '',
    this.toolCalls = const [],
    this.toolCallId,
    this.toolName,
    this.error = false,
    DateTime? createdAt,
    this.round = 0,
    this.hidden = false,
  }) : createdAt = createdAt ?? DateTime.now();

  final String id;
  final MsgRole role;
  String text;
  String reasoning;
  List<ToolCall> toolCalls;
  final String? toolCallId;
  final String? toolName;
  bool error;

  /// 属于第几轮 goal round（0 = 非目标轮）
  final int round;

  /// system 注入的续跑提示对用户隐藏
  final bool hidden;

  final DateTime createdAt;

  bool get isTool => role == MsgRole.tool;

  ChatMessage copyWith({String? text, String? reasoning, List<ToolCall>? toolCalls, bool? error}) =>
      ChatMessage(
        id: id,
        role: role,
        text: text ?? this.text,
        reasoning: reasoning ?? this.reasoning,
        toolCalls: toolCalls ?? this.toolCalls,
        toolCallId: toolCallId,
        toolName: toolName,
        error: error ?? this.error,
        createdAt: createdAt,
        round: round,
        hidden: hidden,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'role': role.name,
        'text': text,
        if (reasoning.isNotEmpty) 'reasoning': reasoning,
        if (toolCalls.isNotEmpty) 'toolCalls': toolCalls.map((e) => e.toJson()).toList(),
        if (toolCallId != null) 'toolCallId': toolCallId,
        if (toolName != null) 'toolName': toolName,
        if (error) 'error': true,
        'createdAt': createdAt.toIso8601String(),
        if (round > 0) 'round': round,
        if (hidden) 'hidden': true,
      };

  factory ChatMessage.fromJson(Map<String, dynamic> j) => ChatMessage(
        id: (j['id'] ?? '').toString(),
        role: MsgRole.values.firstWhere(
          (r) => r.name == j['role'],
          orElse: () => MsgRole.assistant,
        ),
        text: (j['text'] ?? '').toString(),
        reasoning: (j['reasoning'] ?? '').toString(),
        toolCalls: ((j['toolCalls'] as List?) ?? const [])
            .map((e) => ToolCall.fromJson((e as Map).cast<String, dynamic>()))
            .toList(),
        toolCallId: j['toolCallId']?.toString(),
        toolName: j['toolName']?.toString(),
        error: j['error'] == true,
        createdAt: DateTime.tryParse((j['createdAt'] ?? '').toString()) ?? DateTime.now(),
        round: (j['round'] as num?)?.toInt() ?? 0,
        hidden: j['hidden'] == true,
      );
}

class Usage {
  Usage({this.prompt = 0, this.completion = 0});

  int prompt;
  int completion;

  int get total => prompt + completion;

  Map<String, dynamic> toJson() => {'prompt': prompt, 'completion': completion};

  factory Usage.fromJson(Map<String, dynamic> j) => Usage(
        prompt: (j['prompt'] as num?)?.toInt() ?? 0,
        completion: (j['completion'] as num?)?.toInt() ?? 0,
      );
}

// ---------------------------------------------------------------------------
// 目标
// ---------------------------------------------------------------------------
class GoalBlockReason {
  GoalBlockReason({required this.code, required this.message});
  final String code;
  final String message;

  Map<String, dynamic> toJson() => {'code': code, 'message': message};
  factory GoalBlockReason.fromJson(Map<String, dynamic> j) =>
      GoalBlockReason(code: (j['code'] ?? 'unknown').toString(), message: (j['message'] ?? '').toString());
}

class Goal {
  Goal({
    required this.id,
    this.revision = 1,
    required this.objective,
    this.phase = GoalPhase.active,
    this.maxRounds = 24,
    this.roundsStarted = 0,
    DateTime? createdAt,
    DateTime? updatedAt,
    this.armed = true,
    this.blockedReason,
    this.consecutiveBlocked = 0,
  })  : createdAt = createdAt ?? DateTime.now(),
        updatedAt = updatedAt ?? DateTime.now();

  String id;
  int revision;
  String objective;
  GoalPhase phase;
  int maxRounds;
  int roundsStarted;
  DateTime createdAt;
  DateTime updatedAt;
  bool armed;
  GoalBlockReason? blockedReason;
  int consecutiveBlocked;

  bool get isLive => phase == GoalPhase.active && armed;
  bool get canContinue => isLive && roundsStarted < maxRounds;
  String get activation => isLive ? 'armed' : 'disarmed';

  Goal copyWith({
    String? objective,
    GoalPhase? phase,
    int? maxRounds,
    int? roundsStarted,
    bool? armed,
    GoalBlockReason? blockedReason,
    bool clearReason = false,
    int? consecutiveBlocked,
  }) =>
      Goal(
        id: id,
        revision: revision,
        objective: objective ?? this.objective,
        phase: phase ?? this.phase,
        maxRounds: maxRounds ?? this.maxRounds,
        roundsStarted: roundsStarted ?? this.roundsStarted,
        createdAt: createdAt,
        updatedAt: updatedAt,
        armed: armed ?? this.armed,
        blockedReason: clearReason ? null : (blockedReason ?? this.blockedReason),
        consecutiveBlocked: consecutiveBlocked ?? this.consecutiveBlocked,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'revision': revision,
        'objective': objective,
        'phase': phase.name,
        'maxRounds': maxRounds,
        'roundsStarted': roundsStarted,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
        'armed': armed,
        if (blockedReason != null) 'blockedReason': blockedReason!.toJson(),
        'consecutiveBlocked': consecutiveBlocked,
      };

  factory Goal.fromJson(Map<String, dynamic> j) => Goal(
        id: (j['id'] ?? 'g-0').toString(),
        revision: (j['revision'] as num?)?.toInt() ?? 1,
        objective: (j['objective'] ?? '').toString(),
        phase: goalPhaseFrom(j['phase']),
        maxRounds: (j['maxRounds'] as num?)?.toInt() ?? 24,
        roundsStarted: (j['roundsStarted'] as num?)?.toInt() ?? 0,
        createdAt: DateTime.tryParse((j['createdAt'] ?? '').toString()),
        updatedAt: DateTime.tryParse((j['updatedAt'] ?? '').toString()),
        armed: j['armed'] != false,
        blockedReason: j['blockedReason'] == null
            ? null
            : GoalBlockReason.fromJson((j['blockedReason'] as Map).cast<String, dynamic>()),
        consecutiveBlocked: (j['consecutiveBlocked'] as num?)?.toInt() ?? 0,
      );

  /// 给模型看的紧凑 JSON（与 dsh tool-goal 一致）
  Map<String, dynamic> toModelJson() => {
        'id': id,
        'revision': revision,
        'objective': objective,
        'phase': phase.name,
        'roundsStarted': roundsStarted,
        'maxGoalRounds': maxRounds,
        if (blockedReason != null) 'blockedReason': blockedReason!.toJson(),
        'activation': activation,
      };
}

// ---------------------------------------------------------------------------
// 待办
// ---------------------------------------------------------------------------
class TodoItem {
  TodoItem({required this.text, this.done = false, this.active = false});
  String text;
  bool done;
  bool active;

  Map<String, dynamic> toJson() => {'text': text, 'done': done, 'active': active};
  factory TodoItem.fromJson(Map<String, dynamic> j) => TodoItem(
        text: (j['text'] ?? '').toString(),
        done: j['done'] == true,
        active: j['active'] == true,
      );
}

// ---------------------------------------------------------------------------
// 会话
// ---------------------------------------------------------------------------
class Session {
  Session({
    required this.id,
    required this.title,
    DateTime? createdAt,
    DateTime? updatedAt,
    List<ChatMessage>? messages,
    this.goal,
    List<TodoItem>? todos,
    this.providerId = '',
    this.mode = AgentMode.agent,
    Usage? usage,
    this.roundLog = const [],
  })  : createdAt = createdAt ?? DateTime.now(),
        updatedAt = updatedAt ?? DateTime.now(),
        messages = messages ?? <ChatMessage>[],
        todos = todos ?? <TodoItem>[],
        usage = usage ?? Usage();

  String id;
  String title;
  DateTime createdAt;
  DateTime updatedAt;
  List<ChatMessage> messages;
  Goal? goal;
  List<TodoItem> todos;
  String providerId;
  AgentMode mode;
  Usage usage;

  /// 每轮目标摘要，用于目标页的时间线
  List<RoundNote> roundLog;

  ChatMessage? get lastAssistant {
    for (final m in messages.reversed) {
      if (m.role == MsgRole.assistant && m.text.trim().isNotEmpty) return m;
    }
    return null;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
        'messages': messages.map((m) => m.toJson()).toList(),
        if (goal != null) 'goal': goal!.toJson(),
        'todos': todos.map((t) => t.toJson()).toList(),
        'providerId': providerId,
        'mode': mode.name,
        'usage': usage.toJson(),
        'roundLog': roundLog.map((r) => r.toJson()).toList(),
      };

  factory Session.fromJson(Map<String, dynamic> j) => Session(
        id: (j['id'] ?? '').toString(),
        title: (j['title'] ?? '新会话').toString(),
        createdAt: DateTime.tryParse((j['createdAt'] ?? '').toString()),
        updatedAt: DateTime.tryParse((j['updatedAt'] ?? '').toString()),
        messages: ((j['messages'] as List?) ?? const [])
            .map((e) => ChatMessage.fromJson((e as Map).cast<String, dynamic>()))
            .toList(),
        goal: j['goal'] == null ? null : Goal.fromJson((j['goal'] as Map).cast<String, dynamic>()),
        todos: ((j['todos'] as List?) ?? const [])
            .map((e) => TodoItem.fromJson((e as Map).cast<String, dynamic>()))
            .toList(),
        providerId: (j['providerId'] ?? '').toString(),
        mode: AgentMode.values.firstWhere((m) => m.name == j['mode'], orElse: () => AgentMode.agent),
        usage: j['usage'] == null
            ? Usage()
            : Usage.fromJson((j['usage'] as Map).cast<String, dynamic>()),
        roundLog: ((j['roundLog'] as List?) ?? const [])
            .map((e) => RoundNote.fromJson((e as Map).cast<String, dynamic>()))
            .toList(),
      );
}

class RoundNote {
  RoundNote({required this.round, required this.at, this.note = ''});
  final int round;
  final DateTime at;
  String note;

  Map<String, dynamic> toJson() => {'round': round, 'at': at.toIso8601String(), 'note': note};
  factory RoundNote.fromJson(Map<String, dynamic> j) => RoundNote(
        round: (j['round'] as num?)?.toInt() ?? 0,
        at: DateTime.tryParse((j['at'] ?? '').toString()) ?? DateTime.now(),
        note: (j['note'] ?? '').toString(),
      );
}

// ---------------------------------------------------------------------------
// 供应商
// ---------------------------------------------------------------------------
class ProviderConfig {
  ProviderConfig({
    required this.id,
    required this.name,
    required this.baseUrl,
    this.apiKey = '',
    required this.model,
    this.models = const [],
    this.temperature = 0.3,
    this.maxTokens = 4096,
    this.contextWindow = 128000,
    this.supportsTools = true,
    this.reasoningField = 'reasoning_content',
    this.extraHeaders = const {},
    this.stream = true,
    this.forceStream = false,
  });

  String id;
  String name;
  String baseUrl;
  String apiKey;
  String model;
  List<String> models;
  double temperature;
  int maxTokens;
  int contextWindow;
  bool supportsTools;

  /// 思考链字段名（DeepSeek 用 reasoning_content，部分中转用 reasoning）
  String reasoningField;
  Map<String, String> extraHeaders;
  bool stream;

  /// 上游只支持流式（WorkBuddy 云端就是这种）
  bool forceStream;

  bool get ready => baseUrl.trim().isNotEmpty && model.trim().isNotEmpty;

  ProviderConfig copyWith({
    String? name,
    String? baseUrl,
    String? apiKey,
    String? model,
    List<String>? models,
    double? temperature,
    int? maxTokens,
    int? contextWindow,
    bool? supportsTools,
    String? reasoningField,
    bool? stream,
    bool? forceStream,
  }) =>
      ProviderConfig(
        id: id,
        name: name ?? this.name,
        baseUrl: baseUrl ?? this.baseUrl,
        apiKey: apiKey ?? this.apiKey,
        model: model ?? this.model,
        models: models ?? this.models,
        temperature: temperature ?? this.temperature,
        maxTokens: maxTokens ?? this.maxTokens,
        contextWindow: contextWindow ?? this.contextWindow,
        supportsTools: supportsTools ?? this.supportsTools,
        reasoningField: reasoningField ?? this.reasoningField,
        extraHeaders: extraHeaders,
        stream: stream ?? this.stream,
        forceStream: forceStream ?? this.forceStream,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'baseUrl': baseUrl,
        'apiKey': apiKey,
        'model': model,
        'models': models,
        'temperature': temperature,
        'maxTokens': maxTokens,
        'contextWindow': contextWindow,
        'supportsTools': supportsTools,
        'reasoningField': reasoningField,
        'extraHeaders': extraHeaders,
        'stream': stream,
        'forceStream': forceStream,
      };

  factory ProviderConfig.fromJson(Map<String, dynamic> j) => ProviderConfig(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        baseUrl: (j['baseUrl'] ?? '').toString(),
        apiKey: (j['apiKey'] ?? '').toString(),
        model: (j['model'] ?? '').toString(),
        models: ((j['models'] as List?) ?? const []).map((e) => e.toString()).toList(),
        temperature: (j['temperature'] as num?)?.toDouble() ?? 0.3,
        maxTokens: (j['maxTokens'] as num?)?.toInt() ?? 4096,
        contextWindow: (j['contextWindow'] as num?)?.toInt() ?? 128000,
        supportsTools: j['supportsTools'] != false,
        reasoningField: (j['reasoningField'] ?? 'reasoning_content').toString(),
        extraHeaders: ((j['extraHeaders'] as Map?) ?? const {}).map((k, v) => MapEntry(k.toString(), v.toString())),
        stream: j['stream'] != false,
        forceStream: j['forceStream'] == true,
      );

  /// 内置预设（全部走 OpenAI 兼容的 /chat/completions）
  static List<ProviderConfig> presets() => [
        ProviderConfig(
          id: 'deepseek',
          name: 'DeepSeek',
          baseUrl: 'https://api.deepseek.com/v1',
          model: 'deepseek-chat',
          models: const ['deepseek-chat', 'deepseek-reasoner'],
          contextWindow: 128000,
        ),
        ProviderConfig(
          id: 'openai',
          name: 'OpenAI',
          baseUrl: 'https://api.openai.com/v1',
          model: 'gpt-4o-mini',
          models: const ['gpt-4o', 'gpt-4o-mini', 'o4-mini'],
          contextWindow: 128000,
        ),
        ProviderConfig(
          id: 'workbuddy',
          name: 'WorkBuddy',
          // WorkBuddy 桌面端自己用的后端（探测确认：/v2/chat/completions，OpenAI 兼容，必须流式）
          baseUrl: 'https://copilot.tencent.com/v2',
          model: 'deepseek-v4.1-flash',
          models: const [
            'deepseek-v4.1-flash',
            'deepseek-v4-pro',
            'glm-5.4',
            'glm-5.3',
            'glm-5.3-flash',
            'kimi-k3.1-pro',
            'kimi-k2.8-preview',
            'minimax-m4',
            'hy4std',
            'hy4flash',
            'step-5',
            'mimo-v2.6-pro',
            'space-bunny',
            'auto',
          ],
          contextWindow: 1000000,
          maxTokens: 384000,
          forceStream: true,
        ),
        ProviderConfig(
          id: 'moonshot',
          name: 'Moonshot',
          baseUrl: 'https://api.moonshot.cn/v1',
          model: 'moonshot-v1-8k',
          models: const ['moonshot-v1-8k', 'moonshot-v1-32k', 'kimi-latest'],
          contextWindow: 32000,
        ),
        ProviderConfig(
          id: 'zhipu',
          name: '智谱 GLM',
          baseUrl: 'https://open.bigmodel.cn/api/paas/v4',
          model: 'glm-4-plus',
          models: const ['glm-4-plus', 'glm-4-air', 'glm-4-flash'],
          contextWindow: 128000,
        ),
        ProviderConfig(
          id: 'qwen',
          name: '通义千问',
          baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
          model: 'qwen-max',
          models: const ['qwen-max', 'qwen-plus', 'qwen-turbo'],
          contextWindow: 128000,
        ),
        ProviderConfig(
          id: 'siliconflow',
          name: 'SiliconFlow',
          baseUrl: 'https://api.siliconflow.cn/v1',
          model: 'deepseek-ai/DeepSeek-V3',
          models: const ['deepseek-ai/DeepSeek-V3', 'Qwen/Qwen2.5-72B-Instruct'],
          contextWindow: 64000,
        ),
        ProviderConfig(
          id: 'ollama',
          name: 'Ollama(本地)',
          baseUrl: 'http://127.0.0.1:11434/v1',
          model: 'qwen2.5:7b',
          models: const ['qwen2.5:7b', 'llama3.1:8b', 'deepseek-r1:8b'],
          supportsTools: true,
          contextWindow: 32000,
        ),
        ProviderConfig(
          id: 'lmstudio',
          name: 'LM Studio(本地)',
          baseUrl: 'http://127.0.0.1:1234/v1',
          model: 'local-model',
          models: const ['local-model'],
          contextWindow: 32000,
        ),
        ProviderConfig(
          id: 'custom',
          name: '自定义',
          baseUrl: '',
          model: '',
          models: const [],
        ),
      ];
}

// ---------------------------------------------------------------------------
// 沙箱
// ---------------------------------------------------------------------------
class SandboxConfig {
  SandboxConfig({
    this.workspacePath = '',
    this.workspaceUri = '',
    this.workspaceLabel = '未选择',
    this.jailEnabled = true,
    this.allowOutsideRead = false,
    this.networkEnabled = true,
    this.shellTimeoutSec = 60,
    this.maxOutputKB = 64,
    this.runner = ShellRunner.app,
    this.denyPatterns = const [],
    this.allowPatterns = const [],
    this.approvalPatterns = const [],
    this.preferElevated = false,
  });

  String workspacePath;
  String workspaceUri;
  String workspaceLabel;

  /// 是否把文件访问限制在工作区内（越界即拒绝）
  bool jailEnabled;

  /// 允许读取工作区外的系统文件（/system 等）
  bool allowOutsideRead;
  bool networkEnabled;
  int shellTimeoutSec;
  int maxOutputKB;

  /// 默认执行身份
  ShellRunner runner;

  /// 拒绝执行（正则）
  List<String> denyPatterns;

  /// 仅这些允许（空 = 不限制）
  List<String> allowPatterns;

  /// 需要人工批准（正则）
  List<String> approvalPatterns;

  /// shell 默认就走 Shizuku
  bool preferElevated;

  static const List<String> defaultDeny = [
    r'\brm\s+-rf\s+/(\s|$)',
    r'\bmkfs(\.\w+)?\b',
    r'\bdd\s+if=.*\bof=/dev/',
    r'\b(shutdown|reboot|poweroff)\b',
    r'\bchmod\s+-R\s+777\s+/',
    r'curl[^|]*\|\s*(ba)?sh',
    r'wget[^|]*\|\s*(ba)?sh',
    r'>\s*/dev/block/',
    r'\bpm\s+(uninstall|clear)\b',
    r'\bsettings\s+put\b',
  ];

  static const List<String> defaultApproval = [
    r'\brm\b',
    r'\bmv\b',
    r'\bchmod\b',
    r'\bchown\b',
    r'\bgit\s+push\b',
    r'\b(git\s+)?reset\s+--hard\b',
    r'\bapt\b|\bpkg\b|\bnpm\s+(install|i)\b|\bpip\s+install\b',
    r'>\s*/',
    r'\bsu\b|\bsudo\b',
  ];

  Map<String, dynamic> toJson() => {
        'workspacePath': workspacePath,
        'workspaceUri': workspaceUri,
        'workspaceLabel': workspaceLabel,
        'jailEnabled': jailEnabled,
        'allowOutsideRead': allowOutsideRead,
        'networkEnabled': networkEnabled,
        'shellTimeoutSec': shellTimeoutSec,
        'maxOutputKB': maxOutputKB,
        'runner': runner.name,
        'denyPatterns': denyPatterns,
        'allowPatterns': allowPatterns,
        'approvalPatterns': approvalPatterns,
        'preferElevated': preferElevated,
      };

  factory SandboxConfig.fromJson(Map<String, dynamic> j) => SandboxConfig(
        workspacePath: (j['workspacePath'] ?? '').toString(),
        workspaceUri: (j['workspaceUri'] ?? '').toString(),
        workspaceLabel: (j['workspaceLabel'] ?? '未选择').toString(),
        jailEnabled: j['jailEnabled'] != false,
        allowOutsideRead: j['allowOutsideRead'] == true,
        networkEnabled: j['networkEnabled'] != false,
        shellTimeoutSec: (j['shellTimeoutSec'] as num?)?.toInt() ?? 60,
        maxOutputKB: (j['maxOutputKB'] as num?)?.toInt() ?? 64,
        runner: ShellRunner.values.firstWhere(
          (r) => r.name == j['runner'],
          orElse: () => ShellRunner.app,
        ),
        denyPatterns: ((j['denyPatterns'] as List?) ?? defaultDeny).map((e) => e.toString()).toList(),
        allowPatterns: ((j['allowPatterns'] as List?) ?? const []).map((e) => e.toString()).toList(),
        approvalPatterns:
            ((j['approvalPatterns'] as List?) ?? defaultApproval).map((e) => e.toString()).toList(),
        preferElevated: j['preferElevated'] == true,
      );
}

// ---------------------------------------------------------------------------
// 全局配置
// ---------------------------------------------------------------------------
class AppConfig {
  AppConfig({
    List<ProviderConfig>? providers,
    this.activeProviderId = 'deepseek',
    SandboxConfig? sandbox,
    this.mode = AgentMode.agent,
    this.darkTheme = true,
    this.seedColor = 0xFF6C7CFF,
    this.autoContinue = true,
    this.maxAutoRounds = 12,
    this.showReasoning = true,
    this.keepAwake = true,
    this.fontScale = 1.0,
    this.systemPromptExtra = '',
  })  : providers = providers ?? ProviderConfig.presets(),
        sandbox = sandbox ?? SandboxConfig();

  List<ProviderConfig> providers;
  String activeProviderId;
  SandboxConfig sandbox;
  AgentMode mode;
  bool darkTheme;
  int seedColor;
  bool autoContinue;
  int maxAutoRounds;
  bool showReasoning;
  bool keepAwake;
  double fontScale;
  String systemPromptExtra;

  ProviderConfig get active {
    if (providers.isEmpty) {
      providers.addAll(ProviderConfig.presets());
    }
    return providers.firstWhere(
      (p) => p.id == activeProviderId,
      orElse: () => providers.first,
    );
  }

  Map<String, dynamic> toJson() => {
        'providers': providers.map((p) => p.toJson()).toList(),
        'activeProviderId': activeProviderId,
        'sandbox': sandbox.toJson(),
        'mode': mode.name,
        'darkTheme': darkTheme,
        'seedColor': seedColor,
        'autoContinue': autoContinue,
        'maxAutoRounds': maxAutoRounds,
        'showReasoning': showReasoning,
        'keepAwake': keepAwake,
        'fontScale': fontScale,
        'systemPromptExtra': systemPromptExtra,
      };

  factory AppConfig.fromJson(Map<String, dynamic> j) {
    final list = (j['providers'] as List?) ?? const [];
    final providers = list.isEmpty
        ? ProviderConfig.presets()
        : list.map((e) => ProviderConfig.fromJson((e as Map).cast<String, dynamic>())).toList();
    return AppConfig(
      providers: providers,
      activeProviderId: (j['activeProviderId'] ?? 'deepseek').toString(),
      sandbox: j['sandbox'] == null
          ? SandboxConfig()
          : SandboxConfig.fromJson((j['sandbox'] as Map).cast<String, dynamic>()),
      mode: AgentMode.values.firstWhere((m) => m.name == j['mode'], orElse: () => AgentMode.agent),
      darkTheme: j['darkTheme'] != false,
      seedColor: (j['seedColor'] as num?)?.toInt() ?? 0xFF6C7CFF,
      autoContinue: j['autoContinue'] != false,
      maxAutoRounds: (j['maxAutoRounds'] as num?)?.toInt() ?? 12,
      showReasoning: j['showReasoning'] != false,
      keepAwake: j['keepAwake'] != false,
      fontScale: (j['fontScale'] as num?)?.toDouble() ?? 1.0,
      systemPromptExtra: (j['systemPromptExtra'] ?? '').toString(),
    );
  }
}
