// 局域网发现：在手机同网段里找 PC 上的 WorkBuddy 纯 API 桥
//
// 桥的 /healthz 会返回 {"service":"workbuddy-pure-api",...}，以此作为指纹，
// 避免误连到同段其它 8790 端口。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

class BridgeHit {
  BridgeHit({
    required this.baseUrl,
    required this.address,
    required this.upstream,
    required this.models,
    this.latencyMs = 0,
  });

  final String baseUrl; // http://ip:port/v1
  final String address;
  final String upstream;
  final List<String> models;
  final int latencyMs;

  bool get isWorkBuddyChannel => upstream.startsWith('workbuddy');
}

class LanScanner {
  /// 探本机回环要宽松一点：adb reverse 的首个连接可能慢
  static String lastError = '';

  /// 先探本机回环（adb reverse / 同机），再扫同网段。
  static Future<BridgeHit?> discover({
    int port = 8790,
    Duration timeout = const Duration(milliseconds: 600),
    int concurrency = 48,
    void Function(int done, int total)? progress,
  }) async {
    lastError = '';
    // 优先回环：USB 调试时 adb reverse 已经把手机 127.0.0.1:8790 指到 PC
    final loopback = await probe('127.0.0.1', port, const Duration(milliseconds: 2000));
    if (loopback != null) return loopback;

    final candidates = <String>{};
    try {
      final ifaces = await NetworkInterface.list(type: InternetAddressType.IPv4, includeLinkLocal: false);
      for (final iface in ifaces) {
        for (final addr in iface.addresses) {
          if (addr.isLoopback) continue;
          final ip = addr.address;
          final prefix = ip.substring(0, ip.lastIndexOf('.'));
          for (var i = 1; i < 255; i++) {
            candidates.add('$prefix.$i');
          }
        }
      }
    } catch (_) {}

    final list = candidates.toList();
    var done = 0;
    final found = <BridgeHit>[];
    final queue = List<String>.from(list);

    Future<void> worker() async {
      while (queue.isNotEmpty && found.isEmpty) {
        final ip = queue.removeLast();
        final hit = await probe(ip, port, timeout);
        done++;
        progress?.call(done, list.length);
        if (hit != null) found.add(hit);
      }
    }

    final workers = List.generate(concurrency, (_) => worker());
    await Future.wait(workers);
    if (found.isEmpty) return null;
    found.sort((a, b) => a.latencyMs.compareTo(b.latencyMs));
    return found.first;
  }

  static Future<BridgeHit?> probe(String ip, int port, Duration timeout) async {
    final sw = Stopwatch()..start();
    final client = HttpClient()
      ..connectionTimeout = timeout
      ..findProxy = ((_) => 'DIRECT'); // 绕过系统代理，直连局域网/回环
    try {
      final req = await client.getUrl(Uri.parse('http://$ip:$port/healthz'));
      final res = await req.close().timeout(timeout);
      if (res.statusCode != 200) {
        await res.drain<void>();
        return null;
      }
      final text = await res.transform(utf8.decoder).join().timeout(timeout);
      final json = (jsonDecode(text) as Map).cast<String, dynamic>();
      if (json['service'] != 'workbuddy-pure-api') return null;
      sw.stop();
      return BridgeHit(
        baseUrl: 'http://$ip:$port/v1',
        address: '$ip:$port',
        upstream: (json['upstream'] ?? 'unknown').toString(),
        models: ((json['models'] as List?) ?? const []).map((e) => e.toString()).toList(),
        latencyMs: sw.elapsedMilliseconds,
      );
    } catch (e) {
      lastError = '$ip:$port → $e';
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// 从桥的 /v1/models 拉真实模型清单
  static Future<List<String>> models(String baseUrl, {Duration timeout = const Duration(seconds: 6)}) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final req = await client.getUrl(Uri.parse('${baseUrl.replaceFirst(RegExp(r'/$'), '')}/models'));
      final res = await req.close().timeout(timeout);
      final text = await res.transform(utf8.decoder).join();
      final json = (jsonDecode(text) as Map).cast<String, dynamic>();
      return ((json['data'] as List?) ?? const [])
          .map((e) => ((e as Map)['id'] ?? '').toString())
          .where((e) => e.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    } finally {
      client.close(force: true);
    }
  }
}
