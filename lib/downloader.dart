import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import 'notifications.dart';
import 'plugin_host.dart';
import 'settings.dart';

enum DlStatus { queued, running, done, failed }

extension DlStatusText on DlStatus {
  String get text => switch (this) {
        DlStatus.queued => '等待中',
        DlStatus.running => '下载中',
        DlStatus.done => '已完成',
        DlStatus.failed => '失败',
      };
}

class DownloadTask {
  DownloadTask({
    required this.id,
    required this.source,
    required this.item,
    required this.quality,
  });

  final String id;
  final SourceRef source;
  final Map<String, dynamic> item;
  final String quality;

  DlStatus status = DlStatus.queued;
  double progress = 0;
  String? filePath;
  String? error;
  CancelToken? cancel;

  String get title => '${item['title'] ?? item['name'] ?? '未知歌曲'}';
  String get artist => '${item['artist'] ?? item['singer'] ?? ''}';
}

class DownloadManager {
  DownloadManager._();
  static final DownloadManager instance = DownloadManager._();

  final ValueNotifier<List<DownloadTask>> tasks =
      ValueNotifier<List<DownloadTask>>([]);

  final List<DownloadTask> _queue = [];
  bool _busy = false;
  int _seq = 0;

  void add(SourceRef source, Map<String, dynamic> item, String quality) {
    final t = DownloadTask(
      id: 'd${_seq++}',
      source: source,
      item: item,
      quality: quality,
    );
    tasks.value = [...tasks.value, t];
    _queue.add(t);
    _pump();
  }

  void cancel(DownloadTask t) {
    _queue.remove(t);
    t.cancel?.cancel('用户取消');
    if (t.status == DlStatus.queued) {
      t.status = DlStatus.failed;
      t.error = '已取消';
      _notify();
    }
  }

  void clearDone() {
    tasks.value = tasks.value.where((t) => t.status != DlStatus.done).toList();
  }

  void _notify() => tasks.value = [...tasks.value];

  Future<void> _pump() async {
    if (_busy) return;
    _busy = true;
    try {
      while (_queue.isNotEmpty) {
        final t = _queue.removeAt(0);
        await _run(t);
      }
    } finally {
      _busy = false;
    }
  }

  /// 取直链：先问插件，网易云失败时走官方免费直链兜底
  Future<Map<String, dynamic>> _resolveUrl(DownloadTask t) async {
    final host = PluginHost.instance;

    if (t.source.isLx) {
      String? url;
      String? pluginError;

      try {
        url = await host.resolveLx(
          pluginId: t.source.pluginId,
          platform: t.source.platform,
          quality: t.quality,
          musicInfo: t.item,
        );
      } catch (e) {
        pluginError = '$e';
      }

      if (url != null && url.isNotEmpty) {
        return {'url': url, 'headers': const <String, dynamic>{}};
      }

      if (t.source.platform == 'wy') {
        final id = '${t.item['id'] ?? t.item['songmid'] ?? ''}';
        if (id.isNotEmpty) {
          return {
            'url': 'https://music.163.com/song/media/outer/url?id=$id.mp3',
            'headers': const {'Referer': 'https://music.163.com/'},
            'fallback': true,
          };
        }
      }

      throw Exception(pluginError ?? '音源没有返回下载地址');
    }

    final src = await host.invoke(
      t.source.pluginId,
      'getMediaSource',
      [t.item, t.quality],
    );

    if (src is String && src.isNotEmpty) {
      return {'url': src, 'headers': const <String, dynamic>{}};
    }
    if (src is Map) {
      final url = '${src['url'] ?? ''}';
      final headers = <String, dynamic>{};
      final h = src['headers'];
      if (h is Map) h.forEach((k, v) => headers['$k'] = '$v');
      if (url.isNotEmpty) return {'url': url, 'headers': headers};
    }
    throw Exception('插件没有返回下载地址（该音源可能只支持在线播放）');
  }

  Future<void> _run(DownloadTask t) async {
    t.status = DlStatus.running;
    t.progress = 0;
    t.error = null;
    _notify();

    final dio = Dio();
    final token = CancelToken();
    t.cancel = token;

    File? tmpFile;

    try {
      final resolved = await _resolveUrl(t);
      final url = '${resolved['url']}';
      final isFallback = resolved['fallback'] == true;

      final headers = <String, dynamic>{
        'User-Agent': 'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 '
            '(KHTML, like Gecko) Chrome/126.0 Mobile Safari/537.36',
      };
      final extra = resolved['headers'];
      if (extra is Map) extra.forEach((k, v) => headers['$k'] = '$v');

      final res = await dio.get<ResponseBody>(
        url,
        options: Options(
          responseType: ResponseType.stream,
          headers: headers,
          followRedirects: true,
          validateStatus: (_) => true,
          receiveTimeout: const Duration(minutes: 5),
        ),
        cancelToken: token,
      );

      final code = res.statusCode ?? 0;
      if (code >= 400) throw Exception('服务器返回 HTTP $code');

      final ct = (res.headers.value('content-type') ?? '').toLowerCase();
      if (ct.contains('text/html')) {
        throw Exception('服务器返回的是网页而不是音频（该歌曲可能需 VIP，或直链已失效）');
      }

      final total =
          int.tryParse(res.headers.value('content-length') ?? '') ?? -1;
      final ext = _extOf(ct, url);

      final dir = Directory(AppSettings.downloadDir.value);
      await dir.create(recursive: true);

      final base = _safeName(
          '${t.artist.isEmpty ? '' : '${t.artist} - '}${t.title}');
      var file = File('${dir.path}/$base.$ext');
      var i = 1;
      while (await file.exists()) {
        file = File('${dir.path}/$base (${i++}).$ext');
      }

      final tmp = File('${file.path}.part');
      tmpFile = tmp;
      final sink = tmp.openWrite();
      var got = 0;

      try {
        await for (final chunk in res.data!.stream) {
          sink.add(chunk);
          got += chunk.length;
          if (total > 0) t.progress = got / total;
          _notify();
        }
      } finally {
        await sink.flush();
        await sink.close();
      }

      // 官方兜底拿到的可能是极小的占位文件（VIP 歌曲）
      if (isFallback && got < 100 * 1024) {
        await _cleanup(tmp);
        throw Exception('该歌曲需要 VIP，网易云免费直链不可用');
      }

      await tmp.rename(file.path);

      t.filePath = file.path;
      t.progress = 1;
      t.status = DlStatus.done;
      _notify();

      // 下载完成通知
      try {
        final name = t.artist.isEmpty ? t.title : '${t.artist} - ${t.title}';
        await Notifications.instance.showDone(
          title: '下载完成',
          body: '$name（$ext）',
        );
      } catch (_) {}
    } on DioException catch (e) {
      await _cleanup(tmpFile);
      t.status = DlStatus.failed;
      t.error =
          e.type == DioExceptionType.cancel ? '已取消' : (e.message ?? '$e');
      _notify();
    } catch (e) {
      await _cleanup(tmpFile);
      t.status = DlStatus.failed;
      t.error = _friendly(e);
      _notify();
    } finally {
      t.cancel = null;
    }
  }

  static Future<void> _cleanup(File? f) async {
    try {
      if (f != null && await f.exists()) await f.delete();
    } catch (_) {}
  }

  static String _friendly(Object e) {
    final s = '$e';
    if (s.contains('PathAccessException') || s.contains('Permission denied')) {
      return '没有写入权限，请到「设置」页授予「所有文件访问权限」';
    }
    if (s.contains('ENOENT')) return '目录不存在，检查下载路径';
    return s;
  }

  static String _extOf(String contentType, String url) {
    if (contentType.contains('flac')) return 'flac';
    if (contentType.contains('mpeg') || contentType.contains('mp3')) {
      return 'mp3';
    }
    if (contentType.contains('mp4') || contentType.contains('m4a')) {
      return 'm4a';
    }
    if (contentType.contains('aac')) return 'aac';
    if (contentType.contains('ogg')) return 'ogg';
    if (contentType.contains('wav')) return 'wav';

    final path = Uri.tryParse(url)?.path ?? '';
    final dot = path.lastIndexOf('.');
    if (dot >= 0) {
      final e = path.substring(dot + 1).toLowerCase();
      const ok = {'mp3', 'flac', 'm4a', 'aac', 'ogg', 'wav', 'opus'};
      if (ok.contains(e)) return e;
    }
    return 'mp3';
  }

  static String _safeName(String s) {
    var n = s.replaceAll(RegExp(r'[\\/:*?"<>|\r\n\t]'), '_').trim();
    if (n.length > 100) n = n.substring(0, 100);
    return n.isEmpty ? '未命名' : n;
  }
}