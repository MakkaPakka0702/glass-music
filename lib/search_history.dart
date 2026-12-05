import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// 搜索历史，最多保存 12 条，最新的在最前
class SearchHistory {
  static const int maxItems = 12;

  static final ValueNotifier<List<String>> items =
      ValueNotifier<List<String>>(<String>[]);

  static Future<File> _file() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/search_history.json');
  }

  static Future<void> load() async {
    try {
      final f = await _file();
      if (!await f.exists()) return;
      final raw = jsonDecode(await f.readAsString());
      if (raw is List) {
        items.value = raw
            .map((e) => '$e')
            .where((e) => e.trim().isNotEmpty)
            .take(maxItems)
            .toList();
      }
    } catch (_) {}
  }

  static Future<void> add(String keyword) async {
    final k = keyword.trim();
    if (k.isEmpty) return;

    final list = List<String>.from(items.value)..remove(k);
    list.insert(0, k);
    if (list.length > maxItems) list.removeRange(maxItems, list.length);

    items.value = list;
    await _save();
  }

  static Future<void> remove(String keyword) async {
    final list = List<String>.from(items.value)..remove(keyword);
    items.value = list;
    await _save();
  }

  static Future<void> clear() async {
    items.value = const <String>[];
    await _save();
  }

  static Future<void> _save() async {
    try {
      final f = await _file();
      await f.writeAsString(jsonEncode(items.value));
    } catch (_) {}
  }
}