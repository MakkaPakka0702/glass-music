import 'dart:convert';

import 'package:dio/dio.dart';

/// App 内置搜索：洛雪源没有搜索能力，所以搜索必须由 App 完成。
/// 返回的 item 里带 songmid / id / hash，供 .js 源换取直链。
class SearchEngine {
  static const String _ua =
      'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) '
      'Chrome/126.0 Mobile Safari/537.36';

  static final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 12),
    receiveTimeout: const Duration(seconds: 15),
    validateStatus: (_) => true,
  ));

  static Future<List<Map<String, dynamic>>> search(
    String platform,
    String keyword, {
    int page = 1,
  }) {
    switch (platform) {
      case 'tx':
        return _tx(keyword, page);
      case 'wy':
        return _wy(keyword, page);
      case 'kw':
        return _kw(keyword, page);
    }
    throw Exception('不支持的平台：$platform');
  }

  // ------------------------------------------------------------------ QQ 音乐
  static Future<List<Map<String, dynamic>>> _tx(String q, int page) async {
    final uri = Uri.https('c.y.qq.com', '/soso/fcgi-bin/client_search_cp', {
      'format': 'json',
      'new_json': '1',
      'p': '$page',
      'n': '30',
      'w': q,
      't': '0',
      'aggr': '1',
      'cr': '1',
      'lossless': '0',
      'catZhida': '1',
      'platform': 'yqq.json',
      'needNewCode': '0',
    });

    final res = await _dio.get<String>(
      uri.toString(),
      options: Options(
        responseType: ResponseType.plain,
        headers: {
          'User-Agent': _ua,
          'Referer': 'https://y.qq.com/',
        },
      ),
    );

    final body = (res.data ?? '').trim();
    if (!body.startsWith('{')) {
      throw Exception('QQ音乐搜索返回异常：${_head(body)}');
    }

    final json = jsonDecode(body) as Map<String, dynamic>;
    final list =
        ((json['data'] as Map?)?['song'] as Map?)?['list'] as List? ?? const [];

    final out = <Map<String, dynamic>>[];
    for (final e in list) {
      if (e is! Map) continue;
      final m = e.cast<String, dynamic>();
      final mid = '${m['songmid'] ?? m['mid'] ?? ''}';
      if (mid.isEmpty) continue;

      final singerRaw = m['singer'];
      final artists = <String>[];
      if (singerRaw is List) {
        for (final s in singerRaw) {
          if (s is Map && s['name'] != null) artists.add('${s['name']}');
        }
      } else if (singerRaw is String) {
        artists.add(singerRaw);
      }

      final albumRaw = m['album'];
      final album = albumRaw is Map
          ? '${albumRaw['name'] ?? albumRaw['title'] ?? ''}'
          : '${m['albumname'] ?? ''}';

      final title = '${m['title'] ?? m['songname'] ?? '未知歌曲'}';

      out.add({
        'title': title,
        'name': title,
        'artist': artists.isEmpty ? '未知歌手' : artists.join(' / '),
        'singer': artists.join(' / '),
        'album': album,
        'songmid': mid,
        'id': mid,
        'platform': 'tx',
      });
    }
    return out;
  }

  // ------------------------------------------------------------------ 网易云
  static Future<List<Map<String, dynamic>>> _wy(String q, int page) async {
    final res = await _dio.post<String>(
      'https://music.163.com/api/search/get/web',
      data: {
        's': q,
        'type': '1',
        'offset': '${(page - 1) * 30}',
        'total': 'true',
        'limit': '30',
      },
      options: Options(
        contentType: Headers.formUrlEncodedContentType,
        responseType: ResponseType.plain,
        headers: {
          'User-Agent': _ua,
          'Referer': 'https://music.163.com/',
          'Cookie': 'os=pc; appver=2.0.2',
        },
      ),
    );

    final body = (res.data ?? '').trim();
    if (!body.startsWith('{')) {
      throw Exception('网易云搜索返回异常：${_head(body)}');
    }

    final json = jsonDecode(body) as Map<String, dynamic>;
    final result = json['result'];
    if (result is! Map) {
      throw Exception('网易云搜索失败：${body.length > 160 ? body.substring(0, 160) : body}');
    }

    final songs = (result['songs'] as List?) ?? const [];
    final out = <Map<String, dynamic>>[];

    for (final e in songs) {
      if (e is! Map) continue;
      final m = e.cast<String, dynamic>();
      final id = '${m['id'] ?? ''}';
      if (id.isEmpty) continue;

      final artists = <String>[];
      final arRaw = m['artists'] ?? m['ar'];
      if (arRaw is List) {
        for (final s in arRaw) {
          if (s is Map && s['name'] != null) artists.add('${s['name']}');
        }
      }

      final albumRaw = m['album'] ?? m['al'];
      final album =
          albumRaw is Map ? '${albumRaw['name'] ?? ''}' : '${m['albumName'] ?? ''}';

      final title = '${m['name'] ?? '未知歌曲'}';

      out.add({
        'title': title,
        'name': title,
        'artist': artists.isEmpty ? '未知歌手' : artists.join(' / '),
        'singer': artists.join(' / '),
        'album': album,
        'id': id,
        'songmid': id,
        'platform': 'wy',
      });
    }
    return out;
  }

  // ------------------------------------------------------------------ 酷我
  static Future<List<Map<String, dynamic>>> _kw(String q, int page) async {
    final uri = Uri.https('search.kuwo.cn', '/r.s', {
      'all': q,
      'ft': 'music',
      'itemset': 'web_2013',
      'client': 'kt',
      'pn': '${page - 1}',
      'rn': '30',
      'rformat': 'json',
      'encoding': 'utf8',
    });

    final res = await _dio.get<String>(
      uri.toString(),
      options: Options(
        responseType: ResponseType.plain,
        headers: {
          'User-Agent': _ua,
          'Referer': 'https://www.kuwo.cn/',
        },
      ),
    );

    var body = (res.data ?? '').trim();
    if (!body.startsWith('{')) {
      throw Exception('酷我搜索返回异常：${_head(body)}');
    }
    body = body.replaceAll('&nbsp;', ' ');

    final json = jsonDecode(body) as Map<String, dynamic>;
    final list = (json['abslist'] as List?) ?? const [];

    final out = <Map<String, dynamic>>[];
    for (final e in list) {
      if (e is! Map) continue;
      final m = e.cast<String, dynamic>();

      var rid = '${m['MUSICRID'] ?? m['DC_TARGETID'] ?? ''}';
      if (rid.startsWith('MUSIC_')) rid = rid.substring(6);
      if (rid.isEmpty) continue;

      final title = '${m['SONGNAME'] ?? '未知歌曲'}'.trim();
      final artist = '${m['ARTIST'] ?? '未知歌手'}'.trim();
      final album = '${m['ALBUM'] ?? ''}'.trim();

      out.add({
        'title': title,
        'name': title,
        'artist': artist,
        'singer': artist,
        'album': album,
        'songmid': rid,
        'hash': rid,
        'id': rid,
        'platform': 'kw',
      });
    }
    return out;
  }

  static String _head(String s) {
    final t = s.replaceAll(RegExp(r'\s+'), ' ');
    return t.length > 120 ? t.substring(0, 120) : t;
  }
}