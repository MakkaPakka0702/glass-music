import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

class AppSettings {
  static const String defaultDownloadDir = '/storage/emulated/0/Music/GlassMusic';

  static final ValueNotifier<String> downloadDir =
      ValueNotifier<String>(defaultDownloadDir);

  static final ValueNotifier<String?> defaultQuality =
      ValueNotifier<String?>(null);

  static Future<File> _file() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/settings.json');
  }

  static Future<void> load() async {
    try {
      final f = await _file();
      if (!await f.exists()) return;
      final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      final d = (j['downloadDir'] as String?)?.trim();
      if (d != null && d.isNotEmpty) downloadDir.value = d;
      defaultQuality.value = j['defaultQuality'] as String?;
    } catch (_) {}
  }

  static Future<void> save() async {
    try {
      final f = await _file();
      await f.writeAsString(jsonEncode({
        'downloadDir': downloadDir.value,
        'defaultQuality': defaultQuality.value,
      }));
    } catch (_) {}
  }

  static Future<void> setDownloadDir(String dir) async {
    final d = dir.trim();
    if (d.isEmpty) return;
    downloadDir.value = d;
    await save();
  }
}