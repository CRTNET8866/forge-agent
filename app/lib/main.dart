// Forge Agent — 入口
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'core/theme.dart';
import 'state/app_state.dart';
import 'ui/home_page.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp, DeviceOrientation.portraitDown]);
  runApp(const ForgeApp());
}

class ForgeApp extends StatefulWidget {
  const ForgeApp({super.key});

  @override
  State<ForgeApp> createState() => _ForgeAppState();
}

class _ForgeAppState extends State<ForgeApp> {
  final AppState _state = AppState();
  bool _booted = false;

  @override
  void initState() {
    super.initState();
    _state.addListener(_onChange);
    _boot();
  }

  Future<void> _boot() async {
    await _state.boot();
    if (mounted) setState(() => _booted = true);
  }

  void _onChange() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _state.removeListener(_onChange);
    _state.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cfg = _state.config;
    return MaterialApp(
      title: 'Forge Agent',
      debugShowCheckedModeBanner: false,
      navigatorKey: _state.navigatorKey,
      theme: buildTheme(
        dark: cfg.darkTheme,
        seed: Color(cfg.seedColor),
        fontScale: cfg.fontScale,
      ),
      home: !_booted
          ? const _Splash()
          : (_state.bootError.isNotEmpty && !_state.ready ? _BootError(message: _state.bootError) : HomePage(state: _state)),
    );
  }
}

class _Splash extends StatelessWidget {
  const _Splash();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(18),
              ),
              child: Icon(Icons.bolt_rounded, size: 34, color: scheme.primary),
            ),
            const SizedBox(height: 16),
            const Text('Forge Agent', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            Text('正在初始化本地运行时…', style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
            const SizedBox(height: 20),
            const SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 2.4)),
          ],
        ),
      ),
    );
  }
}

class _BootError extends StatelessWidget {
  const _BootError({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, size: 40),
              const SizedBox(height: 12),
              const Text('初始化失败', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              SelectableText(message, style: const TextStyle(fontSize: 12)),
            ],
          ),
        ),
      ),
    );
  }
}
