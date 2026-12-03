import 'dart:io';

import 'package:file_picker/file_picker.dart';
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
    if (!dir.existsSync()) {
      await dir.create(recursive: true);
    }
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

  static Future<String?> import() async {
    final picked = await FilePicker.platform.pickFiles(withData: true);
    if (picked == null || picked.files.isEmpty) return null;

    final f = picked.files.first;
    var name = f.name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
    if (name.isEmpty) name = 'plugin';
    if (!name.toLowerCase().endsWith('.js')) name = '$name.js';

    final dir = await _dir();
    final target = File('${dir.path}/$name');

    if (f.bytes != null) {
      await target.writeAsBytes(f.bytes!);
    } else if (f.path != null) {
      await File(f.path!).copy(target.path);
    } else {
      return null;
    }
    return name;
  }

  static Future<void> delete(PluginFile p) async {
    if (await p.file.exists()) await p.file.delete();
  }
}