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

/// WebView 里的 JS 运行时 + 网络转发（网络请求由 Dart 发出，绕开 CORS）
class PluginHost {
  PluginHost._();
  static final PluginHost instance = PluginHost._();

  final Dio _dio = Dio();
  final Map<String, Completer<Object?>> _pending = {};
  final Set<String> _loaded = {};
  final Completer<void> _ready = Completer<void>();
  InAppWebViewController? _web;
  int _seq = 0;

  Set<String> get loaded => _loaded;

  void attach(InAppWebViewController controller) {
    _web = controller;
    controller.addJavaScriptHandler(handlerName: 'host', callback: _onJsMessage);
  }

  void markReady() {
    if (!_ready.isCompleted) _ready.complete();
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

    _loaded.add(id);
    return (map['value'] as Map).cast<String, dynamic>();
  }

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

  /// 真正的网络请求在 Dart 侧发出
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

      final res = await _dio.request<String>(
        url,
        data: p['body'],
        options: Options(
          method: '${p['method'] ?? 'GET'}'.toUpperCase(),
          headers: headers,
          responseType: ResponseType.plain,
          followRedirects: true,
          validateStatus: (_) => true,
          receiveTimeout: Duration(
            milliseconds: (p['timeout'] as num?)?.toInt() ?? 20000,
          ),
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