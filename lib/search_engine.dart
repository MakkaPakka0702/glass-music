import 'dart:convert';

import 'package:dio/dio.dart';

/// App 内置搜索：洛雪源没有搜索能力，所以搜索必须由 App 完成。
/// 返回的 item 里带 songmid / id / hash，供 .js 源换取直链。
class SearchEngine {
  static const String _ua =
      'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) '
      'Chrome/126.0 Mobile Safari/537.36';

  /// 目前能用 App 内置接口搜索的平台
  static const Set<String> supported = {'tx', 'wy', 'kw', 'kg'};

  static const Map<String, String> platformNames = {
    'tx': 'QQ音乐',
    'wy': '网易云音乐',
    'kw': '酷我音乐',
    'kg': '酷狗音乐',
    'mg': '咪咕音乐',
    'qs': '汽水音乐',
    'bilibili': '哔哩哔哩',
    'local': '本地音乐',
  };

  static String nameOf(String key) => platformNames[key] ?? key;

  static final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 12),
    receiveTimeout: const Duration(seconds: 18),
    validateStatus: (_) => true,
    followRedirects: true,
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
      case 'kg':
        return _kg(keyword, page);
    }

    throw Exception(
      '「${nameOf(platform)}」暂不支持搜索。\n\n'
      '咪咕、汽水、哔哩哔哩等平台的搜索接口需要签名校验，App 无法直接调用。\n'
      '当前可搜索：QQ音乐、网易云音乐、酷我音乐、酷狗音乐。',
    );
  }

  // =================================================================== QQ 音乐
  static Future<List<Map<String, dynamic>>> _tx(String q, int page) async {
    final errors = <String>[];

    try {
      final res = await _dio.post<String>(
        'https://u.y.qq.com/cgi-bin/musicu.fcg?format=json',
        data: jsonEncode({
          'comm': {'ct': '19', 'cv': '1859', 'uin': '0'},
          'req_1': {
            'module': 'music.search.SearchCgiService',
            'method': 'DoSearchForQQMusicDesktop',
            'param': {
              'num_per_page': 30,
              'page_num': page,
              'query': q,
              'search_type': 0,
              'grp': 1,
            },
          },
        }),
        options: Options(
          responseType: ResponseType.plain,
          contentType: Headers.jsonContentType,
          headers: {
            'User-Agent': _ua,
            'Referer': 'https://y.qq.com/',
            'Origin': 'https://y.qq.com',
          },
        ),
      );

      final body = (res.data ?? '').trim();
      final json = _tryJson(body);

      if (json != null) {
        final list = _dig(json, ['req_1', 'data', 'body', 'song', 'list']) ??
            _dig(json, ['req_1', 'data', 'body', 'item_song']);
        if (list is List && list.isNotEmpty) {
          final out = _txMap(list);
          if (out.isNotEmpty) return out;
        }
        errors.add(
            'musicu code=${_dig(json, ['req_1', 'code'])} ${_snippet(body)}');
      } else {
        errors.add('musicu HTTP ${res.statusCode} 响应 ${_snippet(body)}');
      }
    } catch (e) {
      errors.add('musicu 异常：${_short(e)}');
    }

    try {
      final res = await _dio.get<String>(
        'https://c.y.qq.com/splcloud/fcgi-bin/smartbox_new.fcg',
        queryParameters: {
          'key': q,
          'format': 'json',
          'inCharset': 'utf-8',
          'outCharset': 'utf-8',
          'utf8': '1',
          'ct': '24',
          'qqmusic_ver': '1298',
          'platform': 'yqq.json',
          'needNewCode': '0',
        },
        options: Options(
          responseType: ResponseType.plain,
          headers: {'User-Agent': _ua, 'Referer': 'https://y.qq.com/'},
        ),
      );

      final body = (res.data ?? '').trim();
      final json = _tryJson(body);

      if (json != null) {
        final items = _dig(json, ['data', 'song', 'itemlist']);
        if (items is List && items.isNotEmpty) {
          final out = <Map<String, dynamic>>[];
          for (final e in items) {
            if (e is! Map) continue;
            final m = e.cast<String, dynamic>();
            final mid = '${m['mid'] ?? ''}';
            if (mid.isEmpty || mid == 'null') continue;
            final title = '${m['name'] ?? '未知歌曲'}';
            final singer = '${m['singer'] ?? '未知歌手'}';
            out.add({
              'title': title,
              'name': title,
              'artist': singer,
              'singer': singer,
              'album': '',
              'songmid': mid,
              'id': mid,
              'platform': 'tx',
            });
          }
          if (out.isNotEmpty) return out;
        }
      }
      errors.add('smartbox HTTP ${res.statusCode} 响应 ${_snippet(body)}');
    } catch (e) {
      errors.add('smartbox 异常：${_short(e)}');
    }

    try {
      final res = await _dio.get<String>(
        'https://c.y.qq.com/soso/fcgi-bin/client_search_cp',
        queryParameters: {
          'format': 'json',
          'new_json': '1',
          'p': '$page',
          'n': '30',
          'w': q,
          't': '0',
          'aggr': '1',
          'cr': '1',
          'catZhida': '1',
          'platform': 'yqq.json',
          'needNewCode': '0',
        },
        options: Options(
          responseType: ResponseType.plain,
          headers: {'User-Agent': _ua, 'Referer': 'https://y.qq.com/'},
        ),
      );

      final body = (res.data ?? '').trim();
      final json = _tryJson(body);
      if (json != null) {
        final list = _dig(json, ['data', 'song', 'list']);
        if (list is List && list.isNotEmpty) {
          final out = _txMap(list);
          if (out.isNotEmpty) return out;
        }
      }
      errors.add('client_search_cp HTTP ${res.statusCode} 响应 ${_snippet(body)}');
    } catch (e) {
      errors.add('client_search_cp 异常：${_short(e)}');
    }

    throw Exception('QQ音乐搜索失败\n${errors.map((e) => '· $e').join('\n')}');
  }

  static List<Map<String, dynamic>> _txMap(List<dynamic> list) {
    final out = <Map<String, dynamic>>[];
    for (final e in list) {
      if (e is! Map) continue;
      final m = e.cast<String, dynamic>();
      final mid = '${m['mid'] ?? m['songmid'] ?? ''}';
      if (mid.isEmpty || mid == 'null') continue;

      final singers = <String>[];
      final sr = m['singer'];
      if (sr is List) {
        for (final s in sr) {
          if (s is Map && s['name'] != null) singers.add('${s['name']}');
        }
      } else if (sr is String && sr.isNotEmpty) {
        singers.add(sr);
      }

      final albumRaw = m['album'];
      final album = albumRaw is Map
          ? '${albumRaw['name'] ?? albumRaw['title'] ?? ''}'
          : '';

      final title = '${m['name'] ?? m['title'] ?? '未知歌曲'}';

      out.add({
        'title': title,
        'name': title,
        'artist': singers.isEmpty ? '未知歌手' : singers.join(' / '),
        'singer': singers.isEmpty ? '未知歌手' : singers.join(' / '),
        'album': album,
        'songmid': mid,
        'id': mid,
        'platform': 'tx',
      });
    }
    return out;
  }

  // =================================================================== 网易云
  static Future<List<Map<String, dynamic>>> _wy(String q, int page) async {
    final errors = <String>[];

    try {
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
      final json = _tryJson(body);
      if (json != null) {
        final songs = _dig(json, ['result', 'songs']);
        if (songs is List && songs.isNotEmpty) {
          final out = _wyMap(songs);
          if (out.isNotEmpty) return out;
        }
      }
      errors.add('search/get HTTP ${res.statusCode} 响应 ${_snippet(body)}');
    } catch (e) {
      errors.add('search/get 异常：${_short(e)}');
    }

    try {
      final res = await _dio.get<String>(
        'https://music.163.com/api/search/get',
        queryParameters: {
          's': q,
          'type': '1',
          'offset': '${(page - 1) * 30}',
          'limit': '30',
        },
        options: Options(
          responseType: ResponseType.plain,
          headers: {
            'User-Agent': _ua,
            'Referer': 'https://music.163.com/',
            'Cookie': 'os=pc; appver=2.0.2',
          },
        ),
      );

      final body = (res.data ?? '').trim();
      final json = _tryJson(body);
      if (json != null) {
        final songs = _dig(json, ['result', 'songs']);
        if (songs is List && songs.isNotEmpty) {
          final out = _wyMap(songs);
          if (out.isNotEmpty) return out;
        }
      }
      errors.add('search/get(GET) HTTP ${res.statusCode} 响应 ${_snippet(body)}');
    } catch (e) {
      errors.add('search/get(GET) 异常：${_short(e)}');
    }

    throw Exception('网易云搜索失败\n${errors.map((e) => '· $e').join('\n')}');
  }

  static List<Map<String, dynamic>> _wyMap(List<dynamic> songs) {
    final out = <Map<String, dynamic>>[];
    for (final e in songs) {
      if (e is! Map) continue;
      final m = e.cast<String, dynamic>();
      final id = '${m['id'] ?? ''}';
      if (id.isEmpty || id == 'null') continue;

      final artists = <String>[];
      final arRaw = m['artists'] ?? m['ar'];
      if (arRaw is List) {
        for (final s in arRaw) {
          if (s is Map && s['name'] != null) artists.add('${s['name']}');
        }
      }

      final albumRaw = m['album'] ?? m['al'];
      final album = albumRaw is Map
          ? '${albumRaw['name'] ?? ''}'
          : '${m['albumName'] ?? ''}';

      final title = '${m['name'] ?? '未知歌曲'}';

      out.add({
        'title': title,
        'name': title,
        'artist': artists.isEmpty ? '未知歌手' : artists.join(' / '),
        'singer': artists.isEmpty ? '未知歌手' : artists.join(' / '),
        'album': album,
        'id': id,
        'songmid': id,
        'platform': 'wy',
      });
    }
    return out;
  }

  // =================================================================== 酷我
  static Future<List<Map<String, dynamic>>> _kw(String q, int page) async {
    final errors = <String>[];

    try {
      final res = await _dio.get<String>(
        'https://search.kuwo.cn/r.s',
        queryParameters: {
          'all': q,
          'ft': 'music',
          'itemset': 'web_2013',
          'client': 'kt',
          'pn': '${page - 1}',
          'rn': '30',
          'rformat': 'json',
          'encoding': 'utf8',
        },
        options: Options(
          responseType: ResponseType.plain,
          headers: {'User-Agent': _ua, 'Referer': 'https://www.kuwo.cn/'},
        ),
      );

      final body = (res.data ?? '').trim().replaceAll('&nbsp;', ' ');
      final json = _tryJson(body) ?? _tryJson(_singleToDoubleQuotes(body));

      if (json != null) {
        final list = _dig(json, ['abslist']) ?? _dig(json, ['data', 'list']);
        if (list is List && list.isNotEmpty) {
          final out = _kwMap(list);
          if (out.isNotEmpty) return out;
        }
      }
      errors.add('r.s HTTP ${res.statusCode} 响应 ${_snippet(body)}');
    } catch (e) {
      errors.add('r.s 异常：${_short(e)}');
    }

    throw Exception('酷我搜索失败\n${errors.map((e) => '· $e').join('\n')}');
  }

  static List<Map<String, dynamic>> _kwMap(List<dynamic> list) {
    final out = <Map<String, dynamic>>[];
    for (final e in list) {
      if (e is! Map) continue;
      final m = e.cast<String, dynamic>();

      var rid = '${m['MUSICRID'] ?? m['DC_TARGETID'] ?? m['rid'] ?? ''}';
      if (rid.startsWith('MUSIC_')) rid = rid.substring(6);
      if (rid.isEmpty || rid == 'null') continue;

      final title = '${m['SONGNAME'] ?? m['name'] ?? '未知歌曲'}'.trim();
      final artist = '${m['ARTIST'] ?? m['artist'] ?? '未知歌手'}'.trim();
      final album = '${m['ALBUM'] ?? m['album'] ?? ''}'.trim();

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

  // =================================================================== 酷狗
  static Future<List<Map<String, dynamic>>> _kg(String q, int page) async {
    final res = await _dio.get<String>(
      'https://mobilecdn.kugou.com/api/v3/search/song',
      queryParameters: {
        'format': 'json',
        'keyword': q,
        'page': '$page',
        'pagesize': '30',
        'showtype': '1',
      },
      options: Options(
        responseType: ResponseType.plain,
        headers: {'User-Agent': _ua, 'Referer': 'https://www.kugou.com/'},
      ),
    );

    final body = (res.data ?? '').trim();
    final json = _tryJson(body);

    if (json == null) {
      throw Exception('酷狗搜索失败：HTTP ${res.statusCode} 响应 ${_snippet(body)}');
    }

    final info = _dig(json, ['data', 'info']);
    if (info is! List || info.isEmpty) {
      throw Exception('酷狗没有搜到结果');
    }

    final out = <Map<String, dynamic>>[];
    for (final e in info) {
      if (e is! Map) continue;
      final m = e.cast<String, dynamic>();

      final hash = '${m['hash'] ?? ''}';
      if (hash.isEmpty) continue;

      var title = '${m['songname'] ?? ''}'.trim();
      var artist = '${m['singername'] ?? ''}'.trim();

      final filename = '${m['filename'] ?? ''}'.trim();
      if (title.isEmpty && filename.isNotEmpty) {
        final parts = filename.split(' - ');
        if (parts.length >= 2) {
          artist = artist.isEmpty ? parts.first : artist;
          title = parts.sublist(1).join(' - ');
        } else {
          title = filename;
        }
      }
      if (title.isEmpty) continue;

      out.add({
        'title': title,
        'name': title,
        'artist': artist.isEmpty ? '未知歌手' : artist,
        'singer': artist.isEmpty ? '未知歌手' : artist,
        'album': '${m['album_name'] ?? ''}',
        'hash': hash,
        'songmid': hash,
        'id': hash,
        'album_id': '${m['album_id'] ?? ''}',
        'platform': 'kg',
      });
    }

    if (out.isEmpty) throw Exception('酷狗没有搜到有效结果');
    return out;
  }

  // ================================================================ 解析工具

  static dynamic _dig(dynamic root, List<String> path) {
    dynamic cur = root;
    for (final key in path) {
      if (cur is Map) {
        cur = cur[key];
      } else {
        return null;
      }
      if (cur == null) return null;
    }
    return cur;
  }

  static Map<String, dynamic>? _tryJson(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return null;

    if (s.codeUnitAt(0) == 0xFEFF) s = s.substring(1).trim();

    final lparen = s.indexOf('(');
    if (lparen > 0 && s.endsWith(')')) {
      s = s.substring(lparen + 1, s.length - 1).trim();
    }

    final start = s.indexOf('{');
    final end = s.lastIndexOf('}');
    if (start < 0 || end <= start) return null;
    s = s.substring(start, end + 1);

    try {
      final v = jsonDecode(s);
      if (v is Map) return Map<String, dynamic>.from(v);
    } catch (_) {}
    return null;
  }

  /// 把酷我那种单引号 JSON 转成标准 JSON（正确处理 \' 与 \" 转义）
  static String _singleToDoubleQuotes(String s) {
    final sb = StringBuffer();
    var inSingle = false;
    var escaped = false;

    for (var i = 0; i < s.length; i++) {
      final c = s[i];

      if (escaped) {
        if (c == "'") {
          sb.write("'");
        } else if (c == '"') {
          sb.write(r'\"');
        } else if (c == r'\') {
          sb.write(r'\\');
        } else {
          sb.write(r'\');
          sb.write(c);
        }
        escaped = false;
        continue;
      }

      if (c == r'\') {
        escaped = true;
        continue;
      }

      if (inSingle) {
        if (c == '"') {
          sb.write(r'\"');
        } else if (c == "'") {
          sb.write('"');
          inSingle = false;
        } else {
          sb.write(c);
        }
      } else {
        if (c == "'") {
          sb.write('"');
          inSingle = true;
        } else {
          sb.write(c);
        }
      }
    }
    return sb.toString();
  }

  static String _snippet(String s) {
    final t = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (t.isEmpty) return '(空响应)';
    return t.length > 140 ? '${t.substring(0, 140)}…' : t;
  }

  static String _short(Object e) {
    final s = '$e';
    return s.length > 140 ? s.substring(0, 140) : s;
  }
}