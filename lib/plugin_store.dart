import 'dart:io';

import 'package:dio/dio.dart';
import 'package:file_selector/file_selector.dart' as fs;
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';

class PluginFile {
  PluginFile({required this.id, required this.file, required this.size});

  final String id;
  final File file;
  final int size;

  String get sizeText =>
      size < 1024 ? '$size B' : '${(size / 1024).toStringAsFixed(1)} KB';
}

class PluginStore {
  static Future<Directory> _dir() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}/plugins');
    if (!dir.existsSync()) await dir.create(recursive: true);
    return dir;
  }

  static Future<List<PluginFile>> list() async {
    final dir = await _dir();
    final out = <PluginFile>[];
    await for (final entity in dir.list()) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.last;
      if (!name.toLowerCase().endsWith('.js')) continue;
      out.add(PluginFile(
        id: name.substring(0, name.length - 3),
        file: entity,
        size: await entity.length(),
      ));
    }
    out.sort((a, b) => a.id.compareTo(b.id));
    return out;
  }

  /// 首次启动放一个演示源，方便验证链路
  static Future<void> seedDemoIfEmpty() async {
    final dir = await _dir();
    var has = false;
    await for (final e in dir.list()) {
      if (e.path.toLowerCase().endsWith('.js')) {
        has = true;
        break;
      }
    }
    if (has) return;
    final code = await rootBundle.loadString('assets/demo_plugin.js');
    await File('${dir.path}/演示源.js').writeAsString(code);
  }

  /// 从手机文件管理器选 .js
  /// 不加类型过滤，避免某些文件管理器把 .js 识别成未知类型而变灰，选完再校验后缀
  static Future<String?> importFile() async {
    fs.XFile? picked;
    try {
      picked = await fs.openFile();
    } catch (e) {
      throw Exception('打开文件选择器失败：$e');
    }
    if (picked == null) return null;

    final name = picked.name;
    if (!name.toLowerCase().endsWith('.js')) {
      throw Exception('请选 .js 文件（你选的是 $name）');
    }

    String code;
    try {
      code = await picked.readAsString();
    } catch (e) {
      throw Exception('读取文件内容失败：$e');
    }
    return saveCode(code, name);
  }

  /// 从网址下载 .js
  static Future<String> importFromUrl(String input) async {
    final url = input.trim();
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      throw Exception('链接要以 http:// 或 https:// 开头');
    }
    final uri = Uri.parse(url);

    final res = await Dio().get<String>(
      url,
      options: Options(
        responseType: ResponseType.plain,
        followRedirects: true,
        validateStatus: (_) => true,
        receiveTimeout: const Duration(seconds: 30),
        headers: {'User-Agent': 'Mozilla/5.0'},
      ),
    );

    if ((res.statusCode ?? 0) >= 400) {
      throw Exception('下载失败：HTTP ${res.statusCode}');
    }

    final code = (res.data ?? '').trim();
    if (code.isEmpty) throw Exception('下载到的内容是空的');

    return saveCode(code, _nameFromUrl(uri));
  }

  /// 直接粘贴源码导入
  static Future<String> importFromText(String code, String name) async {
    final src = code.trim();
    if (!src.contains('module.exports') && !src.contains('exports.')) {
      throw Exception('这段代码里没有 module.exports，不像 MusicFree 插件');
    }
    return saveCode(src, name.trim().isEmpty ? '自定义音源' : name.trim());
  }

  static Future<String> saveCode(String code, String rawName) async {
    var name = rawName
        .replaceAll(RegExp(r'[\\/:*?"<>|\s]'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .trim();
    if (name.toLowerCase().endsWith('.js')) {
      name = name.substring(0, name.length - 3);
    }
    if (name.isEmpty || name == '_') name = 'plugin';

    final dir = await _dir();
    await File('${dir.path}/$name.js').writeAsString(code);
    return name;
  }

  static String _nameFromUrl(Uri uri) {
    final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segs.isEmpty) return '音源';
    var last = segs.last;
    if (last.toLowerCase().endsWith('.js')) {
      last = last.substring(0, last.length - 3);
    }
    return last.isEmpty ? '音源' : last;
  }

  static Future<void> delete(PluginFile p) async {
    if (await p.file.exists()) await p.file.delete();
  }
}