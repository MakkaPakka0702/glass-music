import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

class PluginException implements Exception {
  PluginException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 一个可搜索/可解析的"音源"
class SourceRef {
  SourceRef({
    required this.pluginId,
    required this.kind,
    required this.platform,
    required this.label,
    required this.qualities,
    this.error,
  });

  final String pluginId;
  final String kind; // 'lx' | 'musicfree' | 'error'
  final String platform; // lx: tx/wy/kw
  final String label;
  final List<String> qualities;
  final String? error;

  bool get isLx => kind == 'lx';

  @override
  bool operator ==(Object other) =>
      other is SourceRef &&
      other.pluginId == pluginId &&
      other.platform == platform;

  @override
  int get hashCode => Object.hash(pluginId, platform);
}

class PluginHost {
  PluginHost._();
  static final PluginHost instance = PluginHost._();

  final Dio _dio = Dio();
  final Map<String, Completer<Object?>> _pending = {};
  final Set<String> _loaded = {};
  final Map<String, Map<String, dynamic>> _meta = {};
  final Completer<void> _ready = Completer<void>();
  InAppWebViewController? _web;
  int _seq = 0;

  Set<String> get loaded => _loaded;

  Map<String, dynamic>? metaOf(String id) => _meta[id];

  void attach(InAppWebViewController controller) {
    _web = controller;
    controller.addJavaScriptHandler(handlerName: 'host', callback: _onJsMessage);
  }

  void markReady() {
    if (!_ready.isCompleted) _ready.complete();
  }

  /// 插件文件被删除时清掉缓存，避免旧代码继续生效
  void forget(String id) {
    _loaded.remove(id);
    _meta.remove(id);
  }

  Future<void> _ensureReady() async {
    if (_ready.isCompleted) return;
    await _ready.future.timeout(
      const Duration(seconds: 30),
      onTimeout: () => throw PluginException('JS 运行时初始化超时'),
    );
  }

  Future<Map<String, dynamic>> load(String id, String code) async {
    await _ensureReady();
    final web = _web;
    if (web == null) throw PluginException('WebView 未创建');

    final raw = await web.evaluateJavascript(
      source: 'window.__hostTryLoad(${jsonEncode(id)}, ${jsonEncode(code)})',
    );
    if (raw is! Map) throw PluginException('插件加载失败（没有返回信息）');

    final map = raw.cast<String, dynamic>();
    if (map['ok'] != true) throw PluginException('${map['error']}');

    final value = (map['value'] as Map).cast<String, dynamic>();
    _loaded.add(id);
    _meta[id] = value;
    return value;
  }

  /// lx:    invoke(id, 'musicUrl', [平台, {musicInfo, type}])
  /// mf:    invoke(id, 'search'|'getMediaSource', [...])
  Future<dynamic> invoke(String id, String method, List<dynamic> args) async {
    if (!_loaded.contains(id)) throw PluginException('插件未加载：$id');
    await _ensureReady();

    final web = _web;
    if (web == null) throw PluginException('WebView 未创建');

    final reqId = 'r${_seq++}';
    final completer = Completer<Object?>();
    _pending[reqId] = completer;

    await web.evaluateJavascript(
      source: 'window.__hostInvokeAndReply('
          '${jsonEncode(reqId)}, ${jsonEncode(id)}, '
          '${jsonEncode(method)}, ${jsonEncode(jsonEncode(args))})',
    );

    return completer.future.timeout(
      const Duration(seconds: 45),
      onTimeout: () {
        _pending.remove(reqId);
        throw PluginException('调用 $method 超时');
      },
    );
  }

  /// 洛雪源解析直链
  Future<String> resolveLx({
    required String pluginId,
    required String platform,
    required String quality,
    required Map<String, dynamic> musicInfo,
  }) async {
    final res = await invoke(pluginId, 'musicUrl', [
      platform,
      {'musicInfo': musicInfo, 'type': quality},
    ]);
    if (res is String && res.isNotEmpty) return res;
    throw PluginException('音源没有返回下载地址（可能该歌曲所有后端都失效）');
  }

  Future<Object?> _onJsMessage(List<dynamic> args) async {
    if (args.isEmpty) return null;
    final raw = args.first;
    if (raw is! Map) return null;
    final payload = raw.cast<String, dynamic>();

    switch (payload['type']) {
      case 'http':
        return _http(payload);
      case 'result':
        final id = payload['id'] as String?;
        final completer = id == null ? null : _pending.remove(id);
        if (completer != null) {
          if (payload['ok'] == true) {
            completer.complete(payload['data']);
          } else {
            completer.completeError(PluginException('${payload['error']}'));
          }
        }
        return null;
    }
    return null;
  }

  Future<Map<String, dynamic>> _http(Map<String, dynamic> p) async {
    final url = '${p['url'] ?? ''}';
    try {
      final headers = <String, dynamic>{
        'User-Agent': 'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 '
            '(KHTML, like Gecko) Chrome/126.0 Mobile Safari/537.36',
      };
      final given = p['headers'];
      if (given is Map) {
        given.forEach((k, v) => headers['$k'] = '$v');
      }

      final timeout =
          Duration(milliseconds: (p['timeout'] as num?)?.toInt() ?? 20000);
      final hasRange = headers.keys.any((k) => k.toLowerCase() == 'range');

      // 探测音频直链：按字节读并截断，绝不把整首歌拉进内存
      if (hasRange) {
        final res = await _dio.request<List<int>>(
          url,
          data: p['body'],
          options: Options(
            method: '${p['method'] ?? 'GET'}'.toUpperCase(),
            headers: headers,
            responseType: ResponseType.bytes,
            followRedirects: true,
            validateStatus: (_) => true,
            receiveTimeout: timeout,
            sendTimeout: const Duration(seconds: 20),
          ),
        );
        final bytes = res.data ?? const <int>[];
        final capped = bytes.length > 4096 ? bytes.sublist(0, 4096) : bytes;
        return {
          'status': res.statusCode ?? 0,
          // 一字节一字符：长度信息不丢
          'data': String.fromCharCodes(capped),
          'url': res.realUri.toString(),
          'headers': res.headers.map.map((k, v) => MapEntry(k, v.join(', '))),
        };
      }

      final res = await _dio.request<String>(
        url,
        data: p['body'],
        options: Options(
          method: '${p['method'] ?? 'GET'}'.toUpperCase(),
          headers: headers,
          responseType: ResponseType.plain,
          followRedirects: true,
          validateStatus: (_) => true,
          receiveTimeout: timeout,
          sendTimeout: const Duration(seconds: 20),
        ),
      );

      return {
        'status': res.statusCode ?? 0,
        'data': res.data ?? '',
        'url': res.realUri.toString(),
        'headers': res.headers.map.map((k, v) => MapEntry(k, v.join(', '))),
      };
    } catch (e) {
      return {'error': e.toString()};
    }
  }
}