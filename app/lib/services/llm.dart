// OpenAI 兼容协议的流式客户端（SSE）
//
// 只依赖 dart:io，不引第三方包 —— 这样 Android 端不需要任何额外插件，
// 任何 OpenAI 兼容网关（DeepSeek / OpenAI / Moonshot / 本地 Ollama…）都能直连。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/models.dart';
import '../core/util.dart' as util;

sealed class LlmEvent {
  const LlmEvent();
}

class LlmText extends LlmEvent {
  const LlmText(this.text);
  final String text;
}

class LlmReasoning extends LlmEvent {
  const LlmReasoning(this.text);
  final String text;
}

class LlmToolDelta extends LlmEvent {
  const LlmToolDelta({
    required this.index,
    this.id,
    this.name,
    this.argumentsDelta = '',
  });
  final int index;
  final String? id;
  final String? name;
  final String argumentsDelta;
}

class LlmDone extends LlmEvent {
  const LlmDone({required this.usage, this.finishReason = ''});
  final Usage usage;
  final String finishReason;
}

class LlmError extends LlmEvent {
  const LlmError(this.message, {this.status});
  final String message;
  final int? status;
}

class CancelToken {
  bool _cancelled = false;
  bool get cancelled => _cancelled;
  void cancel() => _cancelled = true;
}

class LlmClient {
  LlmClient._();
  static final LlmClient I = LlmClient._();

  HttpClient _newClient() => HttpClient()
    ..connectionTimeout = const Duration(seconds: 25)
    ..idleTimeout = const Duration(seconds: 15)
    ..userAgent = 'ForgeAgent/1.0 (Android)';

  Uri _endpoint(ProviderConfig cfg, String suffix) {
    var base = cfg.baseUrl.trim();
    if (base.isEmpty) throw const FormatException('baseUrl 为空');
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    if (base.endsWith('/chat/completions')) {
      return Uri.parse(base);
    }
    // 路径里已经有版本段（/v1 /v2 /v3 … 或 compatible-mode/v1）就原样用；
    // WorkBuddy 用的是 /v2/chat/completions，绝不能再补 /v1。
    final hasVersion = RegExp(r'/v\d+(/|$)').hasMatch(Uri.parse(base).path);
    if (!hasVersion) base = '$base/v1';
    return Uri.parse('$base/$suffix');
  }

  Map<String, String> _headers(ProviderConfig cfg) => {
        'Content-Type': 'application/json',
        'Accept': 'text/event-stream',
        if (cfg.apiKey.trim().isNotEmpty) 'Authorization': 'Bearer ${cfg.apiKey.trim()}',
        ...cfg.extraHeaders,
      };

  /// 列出可用模型（GET /models）
  Future<List<String>> listModels(ProviderConfig cfg) async {
    final client = _newClient();
    try {
      final uri = _endpoint(cfg, 'models');
      final req = await client.getUrl(uri);
      _headers(cfg).forEach((k, v) => req.headers.set(k, v));
      final res = await req.close().timeout(const Duration(seconds: 20));
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode >= 400) {
        throw HttpException('HTTP ${res.statusCode}: ${util.truncateTail(body, 300)}');
      }
      final json = jsonDecode(body) as Map<String, dynamic>;
      final data = (json['data'] as List?) ?? const [];
      final out = data
          .map((e) => ((e as Map)['id'] ?? '').toString())
          .where((e) => e.isNotEmpty)
          .toList();
      out.sort();
      return out;
    } finally {
      client.close(force: true);
    }
  }

  /// 流式对话。事件顺序：若干 Text/Reasoning/ToolDelta → Done（或 Error）
  Stream<LlmEvent> chat({
    required ProviderConfig cfg,
    required List<Map<String, dynamic>> messages,
    List<Map<String, dynamic>>? tools,
    CancelToken? cancel,
  }) async* {
    final body = <String, dynamic>{
      'model': cfg.model,
      'messages': messages,
      'temperature': cfg.temperature,
      'stream': cfg.stream || cfg.forceStream,
    };
    if (cfg.maxTokens > 0) body['max_tokens'] = cfg.maxTokens;
    if (tools != null && tools.isNotEmpty && cfg.supportsTools) {
      body['tools'] = tools;
      body['tool_choice'] = 'auto';
    }

    final client = _newClient();
    try {
      final uri = _endpoint(cfg, 'chat/completions');
      final req = await client.postUrl(uri);
      _headers(cfg).forEach((k, v) => req.headers.set(k, v));
      req.add(utf8.encode(jsonEncode(body)));
      final res = await req.close().timeout(const Duration(seconds: 90));

      if (res.statusCode >= 400) {
        final errBody = await res.transform(utf8.decoder).join();
        yield LlmError(_explain(res.statusCode, errBody), status: res.statusCode);
        return;
      }

      if (!cfg.stream) {
        final text = await res.transform(utf8.decoder).join();
        final oneShot = await _parseOneShot(text, cfg);
        for (final ev in oneShot) {
          yield ev;
        }
        return;
      }

      final usage = Usage();
      var finish = '';
      var sawData = false;
      final buffer = StringBuffer();

      await for (final line in res.transform(utf8.decoder).transform(const LineSplitter())) {
        if (cancel?.cancelled ?? false) {
          yield LlmDone(usage: Usage(), finishReason: 'cancelled');
          return;
        }
        final trimmed = line.trim();
        if (trimmed.isEmpty) continue;
        if (trimmed.startsWith(':')) continue; // SSE 注释/心跳
        String payload;
        if (trimmed.startsWith('data:')) {
          payload = trimmed.substring(5).trim();
        } else if (trimmed.startsWith('{')) {
          payload = trimmed; // 少数网关直吐 JSON 行
        } else {
          continue;
        }
        if (payload == '[DONE]') break;
        sawData = true;
        buffer.clear();
        Map<String, dynamic> json;
        try {
          json = (jsonDecode(payload) as Map).cast<String, dynamic>();
        } catch (_) {
          continue;
        }
        final events = _parseChunk(json, cfg, usage);
        for (final e in events) {
          if (e is LlmDone) finish = e.finishReason;
          yield e;
        }
        final fr = ((json['choices'] as List?)?.isNotEmpty == true)
            ? ((json['choices'] as List).first as Map)['finish_reason']
            : null;
        if (fr != null && fr.toString().isNotEmpty) finish = fr.toString();
      }

      if (!sawData) {
        yield const LlmError('服务端没有返回任何数据（检查 baseUrl / 模型名 / 网络）');
        return;
      }
      yield LlmDone(usage: usage, finishReason: finish);
    } on SocketException catch (e) {
      yield LlmError('网络不可达：${e.message}（检查网络与 baseUrl）');
    } on HandshakeException catch (e) {
      yield LlmError('TLS 握手失败：${e.message}');
    } on TimeoutException {
      yield LlmError('请求超时');
    } catch (e) {
      yield LlmError('请求失败：$e');
    } finally {
      client.close(force: true);
    }
  }

  List<LlmEvent> _parseChunk(Map<String, dynamic> json, ProviderConfig cfg, Usage usage) {
    final out = <LlmEvent>[];
    final u = json['usage'];
    if (u is Map) {
      usage.prompt = (u['prompt_tokens'] as num?)?.toInt() ?? usage.prompt;
      usage.completion = (u['completion_tokens'] as num?)?.toInt() ?? usage.completion;
    }
    final choices = json['choices'];
    if (choices is! List || choices.isEmpty) return out;
    final first = (choices.first as Map).cast<String, dynamic>();
    final delta = (first['delta'] as Map?)?.cast<String, dynamic>();
    if (delta == null) {
      final msg = (first['message'] as Map?)?.cast<String, dynamic>();
      if (msg != null) return _parseMessage(msg, cfg, usage);
      return out;
    }
    final content = delta['content'];
    if (content is String && content.isNotEmpty) out.add(LlmText(content));
    if (content is List) {
      for (final part in content) {
        if (part is Map && part['text'] != null) out.add(LlmText(part['text'].toString()));
      }
    }
    final reasoning = delta[cfg.reasoningField] ?? delta['reasoning_content'] ?? delta['reasoning'];
    if (reasoning is String && reasoning.isNotEmpty) out.add(LlmReasoning(reasoning));
    out.addAll(_parseToolCalls(delta['tool_calls']));
    final fr = first['finish_reason'];
    if (fr != null) out.add(LlmDone(usage: usage, finishReason: fr.toString()));
    return out;
  }

  List<LlmEvent> _parseMessage(Map<String, dynamic> msg, ProviderConfig cfg, Usage usage) {
    final out = <LlmEvent>[];
    final content = msg['content'];
    if (content is String && content.isNotEmpty) out.add(LlmText(content));
    if (content is List) {
      for (final part in content) {
        if (part is Map && part['text'] != null) out.add(LlmText(part['text'].toString()));
      }
    }
    final reasoning = msg[cfg.reasoningField] ?? msg['reasoning_content'] ?? msg['reasoning'];
    if (reasoning is String && reasoning.isNotEmpty) out.add(LlmReasoning(reasoning));
    out.addAll(_parseToolCalls(msg['tool_calls'], whole: true));
    return out;
  }

  List<LlmEvent> _parseToolCalls(Object? raw, {bool whole = false}) {
    if (raw is! List) return const [];
    final out = <LlmEvent>[];
    for (var i = 0; i < raw.length; i++) {
      final item = raw[i];
      if (item is! Map) continue;
      final fn = (item['function'] as Map?)?.cast<String, dynamic>();
      final idx = (item['index'] as num?)?.toInt() ?? i;
      out.add(LlmToolDelta(
        index: idx,
        id: item['id']?.toString(),
        name: fn?['name']?.toString(),
        argumentsDelta: (fn?['arguments'] ?? '').toString(),
      ));
    }
    return out;
  }

  Future<List<LlmEvent>> _parseOneShot(String text, ProviderConfig cfg) async {
    final out = <LlmEvent>[];
    final usage = Usage();
    try {
      final json = (jsonDecode(text) as Map).cast<String, dynamic>();
      final u = json['usage'];
      if (u is Map) {
        usage.prompt = (u['prompt_tokens'] as num?)?.toInt() ?? 0;
        usage.completion = (u['completion_tokens'] as num?)?.toInt() ?? 0;
      }
      final choices = (json['choices'] as List?) ?? const [];
      if (choices.isNotEmpty) {
        final first = (choices.first as Map).cast<String, dynamic>();
        final msg = (first['message'] as Map?)?.cast<String, dynamic>() ?? {};
        out.addAll(_parseMessage(msg, cfg, usage));
        out.add(LlmDone(usage: usage, finishReason: (first['finish_reason'] ?? '').toString()));
      } else {
        out.add(const LlmError('响应缺少 choices'));
      }
    } catch (e) {
      out.add(LlmError('响应解析失败：$e'));
    }
    return out;
  }

  String _explain(int status, String body) {
    final short = util.truncateTail(body, 500);
    switch (status) {
      case 401:
        return 'API Key 无效或未填（401）。\n$short';
      case 403:
        return '无权访问该模型（403）。\n$short';
      case 404:
        return '接口路径不对（404），检查 baseUrl 是否需要 /v1。\n$short';
      case 429:
        return '触发限流（429），稍后重试。\n$short';
      default:
        return 'HTTP $status\n$short';
    }
  }
}

