// 设置：模型供应商 / 沙箱与权限 / 行为 / 数据
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/models.dart';
import '../services/lan.dart';
import '../services/native.dart';
import '../services/llm.dart';
import '../services/store.dart';
import '../state/app_state.dart';
import 'chat_page.dart' show confirmDialog;
import 'logs_page.dart';
import 'widgets.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.state});
  final AppState state;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final TextEditingController _promptCtl;
  bool _scanning = false;
  bool _diagnosing = false;

  @override
  void initState() {
    super.initState();
    _promptCtl = TextEditingController(text: widget.state.config.systemPromptExtra);
  }

  @override
  void dispose() {
    _promptCtl.dispose();
    super.dispose();
  }

  AppState get st => widget.state;
  AppConfig get cfg => st.config;
  SandboxConfig get sb => cfg.sandbox;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: st,
      builder: (c, _) => ListView(
        padding: const EdgeInsets.only(top: 4, bottom: 28),
        children: [
          // ---------------------------------------------------------- 概览
          Card(
            margin: const EdgeInsets.fromLTRB(12, 12, 12, 6),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          color: scheme.primary.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(11),
                        ),
                        child: Icon(Icons.bolt_rounded, color: scheme.primary),
                      ),
                      const SizedBox(width: 10),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('Forge Agent', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                          Text(st.device?.summary ?? '读取设备信息…',
                              style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      Pill(st.shizuku?.label ?? 'Shizuku ?',
                          color: st.shizuku?.granted == true ? const Color(0xFF4CAF7D) : scheme.onSurfaceVariant,
                          icon: Icons.extension_rounded),
                      Pill(st.allFilesAccess ? '所有文件访问' : '受限存储',
                          color: st.allFilesAccess ? const Color(0xFF4CAF7D) : const Color(0xFFE0A73C),
                          icon: Icons.sd_storage_rounded),
                      Pill('执行身份 ${sb.runner.label}', icon: Icons.terminal_rounded),
                      Pill('可用身份 ${st.runners.join("/")}', icon: Icons.security_rounded),
                    ],
                  ),
                ],
              ),
            ),
          ),

          // ---------------------------------------------------------- 模型
          SectionCard(
            title: '模型供应商',
            icon: Icons.memory_rounded,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton.icon(
                  onPressed: _scanning ? null : _scanBridge,
                  icon: _scanning
                      ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.wifi_find_rounded, size: 16),
                  label: Text(_scanning ? '扫描中…' : '扫描桥'),
                ),
                TextButton.icon(
                  onPressed: () => _editProvider(null),
                  icon: const Icon(Icons.add_rounded, size: 16),
                  label: const Text('新增'),
                ),
              ],
            ),
            children: [
              for (final p in cfg.providers)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: InkWell(
                    onTap: () => _editProvider(p),
                    child: Row(
                      children: [
                        Icon(
                          p.id == cfg.activeProviderId
                              ? Icons.radio_button_checked_rounded
                              : Icons.radio_button_unchecked_rounded,
                          size: 18,
                          color: p.ready ? scheme.primary : scheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(p.name, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                              Text(
                                p.ready ? '${p.model} · ${p.baseUrl}' : '未配置（点此填写）',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.bolt_rounded, size: 17),
                          tooltip: '测试连接 / 拉模型',
                          onPressed: () => _probe(p),
                        ),
                      ],
                    ),
                  ),
                ),
              const SizedBox(height: 4),
              Text(
                '全部走 OpenAI 兼容协议（POST {baseUrl}/chat/completions）。「WorkBuddy 网关」预设用于指向你自己的转发服务。',
                style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant, height: 1.4),
              ),
            ],
          ),

          // ---------------------------------------------------------- 沙箱
          SectionCard(
            title: '沙箱与工作区',
            icon: Icons.folder_special_rounded,
            children: [
              KV(
                '工作区',
                sb.workspacePath.isEmpty ? '未选择' : sb.workspacePath,
                mono: true,
                color: sb.workspacePath.isEmpty ? const Color(0xFFE0A73C) : null,
              ),
              Row(
                children: [
                  FilledButton.tonalIcon(
                    onPressed: () async {
                      await st.pickWorkspace();
                      setState(() {});
                      if (st.bootError.isNotEmpty && mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(st.bootError)));
                      }
                    },
                    icon: const Icon(Icons.folder_open_rounded, size: 16),
                    label: const Text('选择目录'),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: _manualPath,
                    icon: const Icon(Icons.edit_rounded, size: 16),
                    label: const Text('手输路径'),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: sb.jailEnabled,
                onChanged: (v) {
                  sb.jailEnabled = v;
                  st.saveConfig();
                  setState(() {});
                },
                title: const Text('工作区牢笼', style: TextStyle(fontSize: 13)),
                subtitle: const Text('禁止访问工作区之外的路径', style: TextStyle(fontSize: 11)),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: sb.networkEnabled,
                onChanged: (v) {
                  sb.networkEnabled = v;
                  st.saveConfig();
                  setState(() {});
                },
                title: const Text('允许网络工具', style: TextStyle(fontSize: 13)),
                subtitle: const Text('关闭后 http_fetch 一律拒绝', style: TextStyle(fontSize: 11)),
              ),
              const Divider(height: 18),
              Text('执行身份', style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                children: [
                  for (final r in ShellRunner.values)
                    ChoiceChip(
                      label: Text(r.label, style: const TextStyle(fontSize: 11.5)),
                      selected: sb.runner == r,
                      onSelected: (_) {
                        sb.runner = r;
                        st.saveConfig();
                        setState(() {});
                      },
                    ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '应用沙箱：以 App 自身身份执行，能访问 App 可访问的目录；Shizuku：以 shell(uid 2000) 身份执行，几乎等同 adb shell 权限；Root：su。',
                style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant, height: 1.4),
              ),
              const Divider(height: 18),
              _slider(
                '命令超时',
                '${sb.shellTimeoutSec} 秒',
                sb.shellTimeoutSec.toDouble(),
                10,
                300,
                (v) {
                  sb.shellTimeoutSec = v.round();
                  st.saveConfig();
                },
              ),
              _slider(
                '单次输出上限',
                '${sb.maxOutputKB} KB',
                sb.maxOutputKB.toDouble(),
                4,
                512,
                (v) {
                  sb.maxOutputKB = v.round();
                  st.saveConfig();
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: const Icon(Icons.rule_rounded, size: 18),
                title: const Text('命令策略（黑名单 / 白名单 / 需批准）', style: TextStyle(fontSize: 13)),
                subtitle: Text('黑名单 ${sb.denyPatterns.length} 条 · 白名单 ${sb.allowPatterns.length} 条 · 需批准 ${sb.approvalPatterns.length} 条',
                    style: const TextStyle(fontSize: 11)),
                trailing: const Icon(Icons.chevron_right_rounded, size: 18),
                onTap: _editPatterns,
              ),
            ],
          ),

          // ---------------------------------------------------------- 权限
          SectionCard(
            title: '系统权限',
            icon: Icons.security_rounded,
            children: [
              KV('所有文件访问', st.allFilesAccess ? '已授予（/sdcard 直读直写）' : '未授予（受分区存储限制）',
                  color: st.allFilesAccess ? const Color(0xFF4CAF7D) : const Color(0xFFE0A73C)),
              KV('Shizuku', st.shizuku?.label ?? '未知'),
              Row(
                children: [
                  FilledButton.tonal(
                    onPressed: st.allFilesAccess ? null : () async {
                      await st.requestAllFiles();
                    },
                    child: Text(st.allFilesAccess ? '已授权' : '申请所有文件访问'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.tonal(
                    onPressed: st.shizuku?.granted == true
                        ? null
                        : () async {
                            await st.requestShizuku();
                          },
                    child: Text(st.shizuku?.granted == true ? 'Shizuku 已授权' : '请求 Shizuku 授权'),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: _diagnosing ? null : _diagnoseShizuku,
                  icon: _diagnosing
                      ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.bug_report_rounded, size: 16),
                  label: Text(_diagnosing ? '自检中…' : 'Shizuku 自检（实测一次 id）'),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '没有 root 的情况下，权限阶梯是：App 沙箱 < SAF 目录授权 ≈ 所有文件访问 < Shizuku(shell uid 2000)。'
                'Shizuku 需要先安装 App 并通过无线调试/ADB 启动服务，本 App 只负责申请授权与以 shell 身份执行命令。',
                style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant, height: 1.5),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  OutlinedButton.icon(
                    onPressed: () async {
                      await st.refreshNative();
                      setState(() {});
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已刷新权限状态')));
                      }
                    },
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: const Text('刷新状态'),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => LogsPage(state: st))),
                    icon: const Icon(Icons.article_outlined, size: 16),
                    label: const Text('运行日志'),
                  ),
                ],
              ),
            ],
          ),

          // ---------------------------------------------------------- 行为
          SectionCard(
            title: 'Agent 行为',
            icon: Icons.psychology_rounded,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: cfg.autoContinue,
                onChanged: (v) {
                  cfg.autoContinue = v;
                  st.saveConfig();
                  setState(() {});
                },
                title: const Text('目标自动续跑', style: TextStyle(fontSize: 13)),
                subtitle: const Text('目标未完成时自动注入下一轮，直到完成或轮次耗尽', style: TextStyle(fontSize: 11)),
              ),
              _slider(
                '单次自动续跑上限',
                '${cfg.maxAutoRounds} 轮',
                cfg.maxAutoRounds.toDouble(),
                1,
                40,
                (v) {
                  cfg.maxAutoRounds = v.round();
                  st.saveConfig();
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: cfg.showReasoning,
                onChanged: (v) {
                  cfg.showReasoning = v;
                  st.saveConfig();
                  setState(() {});
                },
                title: const Text('显示思考过程', style: TextStyle(fontSize: 13)),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: cfg.keepAwake,
                onChanged: (v) {
                  cfg.keepAwake = v;
                  st.saveConfig();
                  setState(() {});
                },
                title: const Text('运行时保持唤醒', style: TextStyle(fontSize: 13)),
                subtitle: const Text('长时间任务不被息屏打断', style: TextStyle(fontSize: 11)),
              ),
              _slider(
                '字体缩放',
                '${(cfg.fontScale * 100).round()}%',
                cfg.fontScale,
                0.85,
                1.3,
                (v) {
                  cfg.fontScale = v;
                  st.saveConfig();
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: cfg.darkTheme,
                onChanged: (v) {
                  cfg.darkTheme = v;
                  st.saveConfig();
                  setState(() {});
                },
                title: const Text('深色主题', style: TextStyle(fontSize: 13)),
              ),
              const SizedBox(height: 4),
              TextField(
                controller: _promptCtl,
                maxLines: 4,
                decoration: const InputDecoration(
                  labelText: '附加系统提示',
                  hintText: '例如：优先使用中文回答；改动前先备份',
                  alignLabelWithHint: true,
                ),
                onChanged: (v) {
                  cfg.systemPromptExtra = v;
                  st.saveConfig();
                },
              ),
            ],
          ),

          // ---------------------------------------------------------- 数据
          SectionCard(
            title: '数据与诊断',
            icon: Icons.storage_rounded,
            children: [
              KV('数据目录', Store.I.rootPath, mono: true),
              KV('会话数', '${st.sessions.length}'),
              Row(
                children: [
                  OutlinedButton.icon(
                    onPressed: () async {
                      final data = await Store.I.exportAll();
                      await Clipboard.setData(ClipboardData(text: data));
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('配置 + 全部会话已复制为 JSON')),
                        );
                      }
                    },
                    icon: const Icon(Icons.ios_share_rounded, size: 16),
                    label: const Text('导出全部'),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: () async {
                      if (await confirmDialog(context, '重置配置', '恢复默认供应商与沙箱设置（会话不受影响）？')) {
                        cfg.providers = ProviderConfig.presets();
                        cfg.activeProviderId = 'deepseek';
                        cfg.sandbox = SandboxConfig();
                        await st.saveConfig();
                        setState(() {});
                      }
                    },
                    icon: const Icon(Icons.restart_alt_rounded, size: 16),
                    label: const Text('重置配置'),
                  ),
                ],
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Text(
              'Forge Agent 1.0.0 · Flutter 构建 · 目标驱动引擎对齐 DeepSeek Harness goal 子系统语义',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 10.5, color: scheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }

  Widget _slider(String label, String value, double current, double min, double max, ValueChanged<double> onEnd) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(label, style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
            const Spacer(),
            Text(value, style: const TextStyle(fontSize: 12.5)),
          ],
        ),
        Slider(
          value: current.clamp(min, max),
          min: min,
          max: max,
          onChanged: (v) => onEnd(v),
        ),
      ],
    );
  }

  // ------------------------------------------------------------------ Shizuku 自检
  Future<void> _diagnoseShizuku() async {
    setState(() => _diagnosing = true);
    try {
      final report = await Native.I.shizukuDiagnose();
      if (!mounted) return;
      final text = report.entries.map((e) => '${e.key}：${e.value}').join('\n');
      await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Shizuku 自检报告'),
          content: SizedBox(
            width: 560,
            child: SingleChildScrollView(
              child: SelectableText(
                text.isEmpty ? '（原生侧没有返回任何内容）' : text,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12, height: 1.5),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: text));
                Navigator.of(c).pop();
              },
              child: const Text('复制'),
            ),
            TextButton(onPressed: () => Navigator.of(c).pop(), child: const Text('关闭')),
          ],
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('自检失败：$e')));
    } finally {
      if (mounted) setState(() => _diagnosing = false);
    }
  }

  // ------------------------------------------------------------------ 扫描 WorkBuddy 桥
  Future<void> _scanBridge() async {
    setState(() => _scanning = true);
    try {
      final hit = await LanScanner.discover(
        progress: (done, total) {
          if (!mounted || total == 0) return;
          setState(() => _scanProgress = done / total);
        },
      );
      if (!mounted) return;
      if (hit == null) {
        final tip = LanScanner.lastError.isEmpty
            ? '确认 PC 上已运行 node server.mjs；USB 调试执行 adb reverse tcp:8790 tcp:8790'
            : '最后一次探测：${LanScanner.lastError}';
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('没找到桥。$tip'),
          duration: const Duration(seconds: 5),
        ));
        return;
      }
      final models = await LanScanner.models(hit.baseUrl);
      final p = cfg.providers.firstWhere(
        (e) => e.id == 'workbuddy',
        orElse: () {
          final created = ProviderConfig(
            id: 'workbuddy',
            name: 'WorkBuddy',
            baseUrl: hit.baseUrl,
            model: models.isNotEmpty ? models.first : 'deepseek-v4.1-flash',
            models: models,
            contextWindow: 1000000,
            maxTokens: 384000,
          );
          cfg.providers.add(created);
          return created;
        },
      );
      p.baseUrl = hit.baseUrl;
      if (models.isNotEmpty) {
        p.models = models;
        if (!models.contains(p.model)) p.model = models.first;
      }
      cfg.activeProviderId = p.id;
      await st.saveConfig();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('已连接 ${hit.address} · 上游 ${hit.upstream} · ${hit.latencyMs}ms · 模型 ${models.length} 个'),
        duration: const Duration(seconds: 4),
      ));
      setState(() {});
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  double _scanProgress = 0;

  // ------------------------------------------------------------------ 手输路径
  Future<void> _manualPath() async {
    final ctl = TextEditingController(text: sb.workspacePath);
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('工作区路径'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: ctl,
              decoration: const InputDecoration(hintText: '/sdcard/Download/forge'),
            ),
            const SizedBox(height: 8),
            const Align(
              alignment: Alignment.centerLeft,
              child: Text('Android 11+ 需要「所有文件访问」权限才能直接读写 /sdcard。',
                  style: TextStyle(fontSize: 11)),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    if (ok == true && ctl.text.trim().isNotEmpty) {
      await st.setWorkspacePath(ctl.text.trim());
      setState(() {});
    }
  }

  // ------------------------------------------------------------------ 供应商编辑
  Future<void> _editProvider(ProviderConfig? existing) async {
    final isNew = existing == null;
    final p = existing ??
        ProviderConfig(id: 'p${DateTime.now().millisecondsSinceEpoch}', name: '自定义', baseUrl: '', model: '');

    final nameCtl = TextEditingController(text: p.name);
    final baseCtl = TextEditingController(text: p.baseUrl);
    final keyCtl = TextEditingController(text: p.apiKey);
    final modelCtl = TextEditingController(text: p.model);
    final tempCtl = TextEditingController(text: p.temperature.toString());
    final maxTokCtl = TextEditingController(text: p.maxTokens.toString());
    final ctxCtl = TextEditingController(text: p.contextWindow.toString());
    var supportsTools = p.supportsTools;
    var stream = p.stream;
    var reasoning = p.reasoningField;
    String? testResult;

    await showDialog<void>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, setD) => AlertDialog(
          title: Text(isNew ? '新增供应商' : '编辑 ${p.name}'),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (isNew)
                    DropdownButtonFormField<String>(
                      value: null,
                      hint: const Text('从预设填入'),
                      items: ProviderConfig.presets()
                          .map((e) => DropdownMenuItem(value: e.id, child: Text(e.name)))
                          .toList(),
                      onChanged: (id) {
                        final preset = ProviderConfig.presets().firstWhere((e) => e.id == id);
                        setD(() {
                          nameCtl.text = preset.name;
                          baseCtl.text = preset.baseUrl;
                          modelCtl.text = preset.model;
                          ctxCtl.text = preset.contextWindow.toString();
                        });
                      },
                    ),
                  TextField(controller: nameCtl, decoration: const InputDecoration(labelText: '名称')),
                  const SizedBox(height: 8),
                  TextField(
                    controller: baseCtl,
                    decoration: const InputDecoration(
                      labelText: 'Base URL',
                      hintText: 'https://api.deepseek.com/v1',
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: keyCtl,
                    obscureText: true,
                    decoration: const InputDecoration(labelText: 'API Key', hintText: 'sk-…'),
                  ),
                  const SizedBox(height: 8),
                  TextField(controller: modelCtl, decoration: const InputDecoration(labelText: '模型')),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: ctxCtl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: '上下文窗口'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: maxTokCtl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: '最大输出'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: tempCtl,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: const InputDecoration(labelText: 'temperature'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: TextEditingController(text: reasoning),
                    decoration: const InputDecoration(
                      labelText: '思考链字段',
                      hintText: 'reasoning_content / reasoning / 留空',
                    ),
                    onChanged: (v) => reasoning = v,
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    value: supportsTools,
                    onChanged: (v) => setD(() => supportsTools = v),
                    title: const Text('支持函数调用（tools）', style: TextStyle(fontSize: 13)),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    value: stream,
                    onChanged: (v) => setD(() => stream = v),
                    title: const Text('流式输出', style: TextStyle(fontSize: 13)),
                  ),
                  if (testResult != null)
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      margin: const EdgeInsets.only(top: 6),
                      decoration: BoxDecoration(
                        color: Theme.of(c).colorScheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(testResult!, style: const TextStyle(fontSize: 11.5, fontFamily: 'monospace')),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () async {
                final probe = ProviderConfig(
                  id: p.id,
                  name: nameCtl.text,
                  baseUrl: baseCtl.text,
                  apiKey: keyCtl.text,
                  model: modelCtl.text,
                  contextWindow: int.tryParse(ctxCtl.text) ?? 32000,
                );
                setD(() => testResult = '测试中…');
                try {
                  final models = await LlmClient.I.listModels(probe);
                  setD(() => testResult = models.isEmpty
                      ? '连通，但未返回模型列表'
                      : '连通 ✅ 可用模型 ${models.length} 个：\n${models.take(12).join("\n")}');
                } catch (e) {
                  setD(() => testResult = '失败：$e');
                }
              },
              child: const Text('测试'),
            ),
            if (!isNew)
              TextButton(
                onPressed: () {
                  cfg.providers.removeWhere((e) => e.id == p.id);
                  if (cfg.activeProviderId == p.id && cfg.providers.isNotEmpty) {
                    cfg.activeProviderId = cfg.providers.first.id;
                  }
                  st.saveConfig();
                  Navigator.pop(c);
                },
                child: const Text('删除'),
              ),
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('取消')),
            FilledButton(
              onPressed: () {
                final updated = p
                  ..name = nameCtl.text.trim()
                  ..baseUrl = baseCtl.text.trim()
                  ..apiKey = keyCtl.text.trim()
                  ..model = modelCtl.text.trim()
                  ..temperature = double.tryParse(tempCtl.text.trim()) ?? 0.3
                  ..maxTokens = int.tryParse(maxTokCtl.text.trim()) ?? 4096
                  ..contextWindow = int.tryParse(ctxCtl.text.trim()) ?? 32000
                  ..supportsTools = supportsTools
                  ..stream = stream
                  ..reasoningField = reasoning.trim();
                if (isNew) cfg.providers.add(updated);
                if (cfg.activeProviderId == updated.id || isNew) cfg.activeProviderId = updated.id;
                st.saveConfig();
                Navigator.pop(c);
              },
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    setState(() {});
  }

  Future<void> _probe(ProviderConfig p) async {
    if (!p.ready) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('先填写 baseUrl 与模型')));
      return;
    }
    try {
      final models = await LlmClient.I.listModels(p);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text('${p.name} 连通正常'),
          content: SizedBox(
            width: 420,
            height: 320,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('可用模型 ${models.length} 个', style: const TextStyle(fontSize: 12)),
                const SizedBox(height: 8),
                Expanded(
                  child: ListView(
                    children: [
                      for (final m in models)
                        ListTile(
                          dense: true,
                          title: Text(m, style: const TextStyle(fontSize: 12.5)),
                          onTap: () {
                            p.model = m;
                            st.saveConfig();
                            Navigator.pop(c);
                          },
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('关闭'))],
        ),
      );
      // 选择当前供应商
      cfg.activeProviderId = p.id;
      await st.saveConfig();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('连接失败：$e')));
      }
    } finally {
    }
  }

  // ------------------------------------------------------------------ 命令策略
  Future<void> _editPatterns() async {
    final deny = TextEditingController(text: sb.denyPatterns.join('\n'));
    final allow = TextEditingController(text: sb.allowPatterns.join('\n'));
    final approve = TextEditingController(text: sb.approvalPatterns.join('\n'));
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('命令策略'),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: deny,
                  maxLines: 5,
                  decoration: const InputDecoration(
                    labelText: '黑名单（每行一个正则，命中即拒绝）',
                    alignLabelWithHint: true,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: approve,
                  maxLines: 5,
                  decoration: const InputDecoration(
                    labelText: '需人工批准（每行一个正则）',
                    alignLabelWithHint: true,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: allow,
                  maxLines: 4,
                  decoration: const InputDecoration(
                    labelText: '白名单（非空时只允许命中项）',
                    alignLabelWithHint: true,
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              deny.text = SandboxConfig.defaultDeny.join('\n');
              approve.text = SandboxConfig.defaultApproval.join('\n');
            },
            child: const Text('恢复默认'),
          ),
          TextButton(
            onPressed: () {
              sb.denyPatterns = _lines(deny.text);
              sb.approvalPatterns = _lines(approve.text);
              sb.allowPatterns = _lines(allow.text);
              st.saveConfig();
              Navigator.pop(c);
              setState(() {});
            },
            child: const Text('保存'),
          ),
        ],
      ),
    );
  }

  List<String> _lines(String s) => s
      .split('\n')
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();
}
