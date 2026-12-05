import 'dart:async';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import 'downloader.dart';
import 'lossless_check.dart';
import 'notifications.dart';
import 'plugin_host.dart';
import 'plugin_store.dart';
import 'search_engine.dart';
import 'search_history.dart';
import 'settings.dart';

final ValueNotifier<List<PluginFile>> pluginList =
    ValueNotifier<List<PluginFile>>(const <PluginFile>[]);
final ValueNotifier<List<SourceRef>> sourceList =
    ValueNotifier<List<SourceRef>>(const <SourceRef>[]);
final ValueNotifier<SourceRef?> selectedSource =
    ValueNotifier<SourceRef?>(null);

/// 是否在搜索页隐藏「检测为不可用」的平台
final ValueNotifier<bool> hideFailedSources = ValueNotifier<bool>(true);

/// 是否有检测正在进行
final ValueNotifier<bool> sourceTesting = ValueNotifier<bool>(false);

// ---------------------------------------------------------------------------
// 音源检测
// ---------------------------------------------------------------------------

enum TestState { idle, testing, ok, fail }

class SourceTest {
  const SourceTest(this.state, [this.message, this.chip]);

  final TestState state;
  final String? message;

  /// 搜索页芯片上的短标签，如「FLAC」「仅MP3」
  final String? chip;
}

final ValueNotifier<Map<String, SourceTest>> sourceTests =
    ValueNotifier<Map<String, SourceTest>>(<String, SourceTest>{});

String sourceKey(SourceRef r) => '${r.pluginId}|${r.platform}';

String _shortError(String s) {
  final t = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  return t.length > 220 ? '${t.substring(0, 220)}…' : t;
}

/// 根据探测结果给出芯片短标签
String _chipOf(LosslessResult r) {
  switch (r.verdict) {
    case LosslessVerdict.genuine:
      return r.container == 'FLAC Hi-Res' ? 'Hi-Res' : r.container;
    case LosslessVerdict.fake:
      return '假无损';
    case LosslessVerdict.suspicious:
      return '可疑';
    case LosslessVerdict.lossy:
      return r.container == 'MP3' ? '仅MP3' : '有损';
    case LosslessVerdict.unknown:
      return '可用';
  }
}

/// 搜索页实际显示的源：隐藏检测失败的平台
List<SourceRef> visibleSources() {
  final all = sourceList.value;
  if (!hideFailedSources.value) return all;

  final tests = sourceTests.value;
  if (tests.isEmpty) return all;

  final visible = all.where((r) {
    final t = tests[sourceKey(r)];
    return t == null || t.state != TestState.fail;
  }).toList();

  // 全被判为不可用时仍显示全部，避免搜索页变空白
  return visible.isEmpty ? all : visible;
}

/// 探测网易云官方免费直链是否真有音频
Future<bool> _probeFallback(String songId) async {
  final client = HttpClient();
  try {
    final req = await client.getUrl(Uri.parse(
      'https://music.163.com/song/media/outer/url?id=$songId.mp3',
    ));
    req.headers.set('Range', 'bytes=0-2047');
    req.headers.set('Referer', 'https://music.163.com/');
    final res = await req.close();
    if (res.statusCode >= 400) return false;

    var got = 0;
    await for (final chunk in res) {
      got += chunk.length;
      if (got > 2048) break;
    }
    return got > 512;
  } catch (_) {
    return false;
  } finally {
    client.close(force: true);
  }
}

/// 检测一个音源：搜索 → 请求最高档 → 读真实字节确认实际音质
Future<void> testSource(SourceRef ref) async {
  final key = sourceKey(ref);

  sourceTests.value = {
    ...sourceTests.value,
    key: const SourceTest(TestState.testing),
  };

  try {
    if (ref.kind == 'error') {
      throw Exception(ref.error ?? '该音源加载失败');
    }

    List<Map<String, dynamic>> items;

    if (ref.isLx) {
      items = await SearchEngine.search(ref.platform, '晴天', page: 1);
    } else {
      final res = await PluginHost.instance
          .invoke(ref.pluginId, 'search', ['晴天', 1, 'music']);
      final rawList = res is Map ? res['data'] : res;
      items = <Map<String, dynamic>>[];
      if (rawList is List) {
        for (final e in rawList) {
          if (e is Map) items.add(e.cast<String, dynamic>());
        }
      }
    }

    if (items.isEmpty) throw Exception('搜索「晴天」没有结果');

    final first = items.first;

    // 用声明里最高的一档去要 —— 插件会自行降级，
    // 返回的字节才代表它真正能给的最高音质
    const ladder = [
      'atmos',
      'hires',
      'flac24bit',
      'flac',
      '320k',
      '192k',
      '128k'
    ];
    final declared = ladder.where(ref.qualities.contains).toList();
    final askQuality = declared.isEmpty ? '128k' : declared.first;

    String? url;
    String? pluginError;

    if (ref.isLx) {
      try {
        url = await PluginHost.instance.resolveLx(
          pluginId: ref.pluginId,
          platform: ref.platform,
          quality: askQuality,
          musicInfo: first,
        );
        if (url.isEmpty) throw Exception('取到空地址');
      } catch (e) {
        pluginError = '$e';
      }
    } else {
      try {
        final src = await PluginHost.instance
            .invoke(ref.pluginId, 'getMediaSource', [first, askQuality]);
        if (src is String) url = src;
        if (src is Map) url = '${src['url'] ?? ''}';
        if (url == null || url.isEmpty) throw Exception('没有取到下载地址');
      } catch (e) {
        pluginError = '$e';
      }
    }

    // 插件失败时，网易云还有官方兜底
    if (url == null || url.isEmpty) {
      if (ref.platform == 'wy') {
        final id = '${first['id'] ?? first['songmid'] ?? ''}';
        if (id.isNotEmpty && await _probeFallback(id)) {
          sourceTests.value = {
            ...sourceTests.value,
            key: SourceTest(
              TestState.ok,
              '可用（仅 mp3 兜底）\n插件后端失败：${_shortError(pluginError ?? '')}',
              '仅MP3',
            ),
          };
          return;
        }
      }
      throw Exception(pluginError ?? '没有取到下载地址');
    }

    // 读真实字节，确认它到底给了什么
    final probe = await LosslessChecker.probeUrl(url);
    final chip = _chipOf(probe);

    String msg;
    if (probe.isLossless) {
      msg = '可用 · 实际 ${probe.specText}';
    } else if (probe.isLossy) {
      msg = '可用，但已降级\n请求 $askQuality，实际 ${probe.specText}';
    } else {
      msg = '可用 · 实际 ${probe.specText}\n${probe.detail}';
    }

    sourceTests.value = {
      ...sourceTests.value,
      key: SourceTest(TestState.ok, msg, chip),
    };
  } catch (e) {
    sourceTests.value = {
      ...sourceTests.value,
      key: SourceTest(TestState.fail, _shortError('$e')),
    };
  }
}

Future<void> testAllSources() async {
  if (sourceTesting.value) return;
  sourceTesting.value = true;
  try {
    for (final r in sourceList.value) {
      await testSource(r);
    }
  } finally {
    sourceTesting.value = false;
  }
}

// ---------------------------------------------------------------------------
// 载入音源
// ---------------------------------------------------------------------------

Future<void> refreshSources() async {
  final files = await PluginStore.list();
  pluginList.value = files;

  final host = PluginHost.instance;
  final raw = <Map<String, dynamic>>[];

  for (final f in files) {
    try {
      var meta = host.metaOf(f.id);
      if (meta == null) {
        final code = await f.file.readAsString();
        meta = await host.load(f.id, code);
      }

      if (meta['kind'] == 'lx') {
        final srcs = (meta['sources'] as List?) ?? const [];
        for (final s in srcs) {
          if (s is! Map) continue;
          final m = s.cast<String, dynamic>();
          final key = '${m['key']}';
          final qs =
              ((m['qualitys'] as List?) ?? const []).map((e) => '$e').toList();
          raw.add({
            'pluginId': f.id,
            'kind': 'lx',
            'platform': key,
            'name': '${m['name'] ?? SearchEngine.nameOf(key)}',
            'qs': qs.isEmpty ? const ['128k', '320k'] : qs,
            'error': null,
          });
        }
      } else {
        raw.add({
          'pluginId': f.id,
          'kind': 'musicfree',
          'platform': '',
          'name': '${meta['platform'] ?? f.id}',
          'qs': const ['128k', '320k', 'flac'],
          'error': null,
        });
      }
    } catch (e) {
      raw.add({
        'pluginId': f.id,
        'kind': 'error',
        'platform': '',
        'name': '${f.id}（加载失败）',
        'qs': const <String>[],
        'error': '$e',
      });
    }
  }

  // 同一平台出现多次时，名字后面加插件简称，避免混淆
  final counts = <String, int>{};
  for (final r in raw) {
    final p = '${r['platform']}';
    if (p.isEmpty) continue;
    counts[p] = (counts[p] ?? 0) + 1;
  }

  String pluginShort(String id) {
    var base = id;
    final i = base.indexOf(RegExp(r'[Vv]\d'));
    if (i > 0) base = base.substring(0, i);
    base = base.trim();
    if (base.isEmpty) return '源';
    return base.length <= 4 ? base : base.substring(0, 4);
  }

  final refs = <SourceRef>[];
  for (final r in raw) {
    final platform = '${r['platform']}';
    final name = '${r['name']}';
    final dup = platform.isNotEmpty && (counts[platform] ?? 0) > 1;
    final label = dup ? '$name·${pluginShort('${r['pluginId']}')}' : name;

    refs.add(SourceRef(
      pluginId: '${r['pluginId']}',
      kind: '${r['kind']}',
      platform: platform,
      label: label,
      qualities: (r['qs'] as List).map((e) => '$e').toList(),
      error: r['error'] == null ? null : '${r['error']}',
    ));
  }

  sourceList.value = refs;

  // 清理已不存在音源的检测结果
  final keys = refs.map(sourceKey).toSet();
  final kept = <String, SourceTest>{};
  sourceTests.value.forEach((k, v) {
    if (keys.contains(k)) kept[k] = v;
  });
  sourceTests.value = kept;

  final cur = selectedSource.value;
  if (cur == null || !refs.contains(cur)) {
    selectedSource.value = refs.isEmpty ? null : refs.first;
  }
}

// ---------------------------------------------------------------------------
// 入口
// ---------------------------------------------------------------------------

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await LiquidGlassWidgets.initialize();
  await AppSettings.load();
  await SearchHistory.load();

  runApp(
    LiquidGlassWidgets.wrap(
      brightnessResolver: Theme.maybeBrightnessOf,
      child: const GlassMusicApp(),
    ),
  );

  // 通知初始化放在首帧之后，不拖慢启动
  WidgetsBinding.instance.addPostFrameCallback((_) {
    Notifications.instance.init();
  });
}

class GlassMusicApp extends StatelessWidget {
  const GlassMusicApp({super.key});

  @override
  Widget build(BuildContext context) {
    final base = ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      scaffoldBackgroundColor: const Color(0xFFF7F8FC),
      colorSchemeSeed: const Color(0xFF2F6BFF),
      splashFactory: NoSplash.splashFactory,
      textSelectionTheme: const TextSelectionThemeData(
        cursorColor: Color(0xFF2F6BFF),
        selectionColor: Color(0x332F6BFF),
        selectionHandleColor: Color(0xFF2F6BFF),
      ),
    );

    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: base,
      builder: (context, child) =>
          Material(type: MaterialType.transparency, child: child!),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int _index = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _bootstrap());
  }

  Future<void> _bootstrap() async {
    try {
      await PluginStore.seedDemoIfEmpty();
      await refreshSources();
    } catch (_) {
      return;
    }
    // 启动后自动检测一遍，后台进行，不阻塞界面
    unawaited(testAllSources());
  }

  @override
  Widget build(BuildContext context) {
    return GlassScaffold(
      background: const _LightBackground(),
      statusBarStyle: GlassStatusBarStyle.auto,
      bottomBar: GlassTabBar.bottom(
        selectedIndex: _index,
        onTabSelected: (i) => setState(() => _index = i),
        tabs: const [
          GlassTab(icon: Icon(CupertinoIcons.search), label: '搜索'),
          GlassTab(icon: Icon(CupertinoIcons.arrow_down_circle), label: '下载'),
          GlassTab(icon: Icon(CupertinoIcons.folder), label: '文件'),
          GlassTab(icon: Icon(CupertinoIcons.settings), label: '设置'),
        ],
      ),
      body: Stack(
        children: [
          IndexedStack(
            index: _index,
            children: [
              _SearchPage(onOpenSettings: () => setState(() => _index = 3)),
              const _DownloadsPage(),
              const _FilesPage(),
              const _SettingsPage(),
            ],
          ),
          const Positioned(
            left: -8,
            top: -8,
            width: 1,
            height: 1,
            child: _HostWebView(),
          ),
        ],
      ),
    );
  }
}

class _HostWebView extends StatelessWidget {
  const _HostWebView();

  @override
  Widget build(BuildContext context) {
    return InAppWebView(
      initialFile: 'assets/plugin_host.html',
      initialSettings: InAppWebViewSettings(
        javaScriptEnabled: true,
        transparentBackground: true,
        mediaPlaybackRequiresUserGesture: false,
      ),
      onWebViewCreated: (controller) => PluginHost.instance.attach(controller),
      onLoadStop: (controller, url) => PluginHost.instance.markReady(),
    );
  }
}

// ---------------------------------------------------------------------------
// 搜索页
// ---------------------------------------------------------------------------

class _SearchPage extends StatefulWidget {
  const _SearchPage({required this.onOpenSettings});

  final VoidCallback onOpenSettings;

  @override
  State<_SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<_SearchPage> {
  final _controller = TextEditingController();
  final _focus = FocusNode();

  bool _hasText = false;
  bool _loading = false;
  bool _searched = false;
  bool _sourcesExpanded = false;
  String? _error;
  List<Map<String, dynamic>> _results = [];

  @override
  void initState() {
    super.initState();
    _controller.addListener(() {
      final has = _controller.text.trim().isNotEmpty;
      if (has != _hasText) setState(() => _hasText = has);
    });
    sourceList.addListener(_onChanged);
    selectedSource.addListener(_onChanged);
    sourceTests.addListener(_onChanged);
    hideFailedSources.addListener(_onChanged);
    sourceTesting.addListener(_onChanged);
  }

  void _onChanged() {
    if (!mounted) return;
    final vis = visibleSources();
    final cur = selectedSource.value;
    if (vis.isNotEmpty && (cur == null || !vis.contains(cur))) {
      selectedSource.value = vis.first;
    }
    setState(() {});
  }

  @override
  void dispose() {
    sourceList.removeListener(_onChanged);
    selectedSource.removeListener(_onChanged);
    sourceTests.removeListener(_onChanged);
    hideFailedSources.removeListener(_onChanged);
    sourceTesting.removeListener(_onChanged);
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<List<Map<String, dynamic>>> _doSearch(SourceRef ref, String q) async {
    if (ref.kind == 'error') {
      throw Exception(ref.error ?? '该音源加载失败');
    }

    var items = <Map<String, dynamic>>[];

    if (ref.isLx) {
      items = await SearchEngine.search(ref.platform, q, page: 1);
    } else {
      final res = await PluginHost.instance
          .invoke(ref.pluginId, 'search', [q, 1, 'music']);
      final rawList = res is Map ? res['data'] : res;
      if (rawList is List) {
        for (final e in rawList) {
          if (e is Map) items.add(e.cast<String, dynamic>());
        }
      }
    }

    for (final it in items) {
      it['_source'] = ref.platform;
      final rawQ = it['qualities'];
      if (rawQ == null || (rawQ is List && rawQ.isEmpty)) {
        it['qualities'] = ref.qualities.map((t) => {'type': t}).toList();
      }
    }
    return items;
  }

  Future<void> _runSearch() async {
    FocusScope.of(context).unfocus();
    final q = _controller.text.trim();
    if (q.isEmpty) return;

    final vis = visibleSources();
    if (vis.isEmpty) {
      setState(() {
        _error = '还没有可用音源，去「设置」页导入 .js 插件并检测';
        _searched = true;
      });
      return;
    }

    final ref = selectedSource.value ?? vis.first;

    setState(() {
      _loading = true;
      _error = null;
      _results = [];
      _searched = true;
    });

    try {
      final items = await _doSearch(ref, q);
      if (!mounted) return;
      setState(() {
        _results = items;
        _loading = false;
      });
      // 搜索成功才记历史
      SearchHistory.add(q);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _openQualitySheet(Map<String, dynamic> item) async {
    final ref = selectedSource.value;
    if (ref == null) return;

    var qs = <String>[];
    final raw = item['qualities'];
    if (raw is List) {
      for (final q in raw) {
        if (q is Map && q['type'] != null) {
          qs.add('${q['type']}');
        } else if (q is String) {
          qs.add(q);
        }
      }
    }
    if (qs.isEmpty) qs = List<String>.from(ref.qualities);
    if (qs.isEmpty) qs = ['128k'];

    const order = [
      'atmos',
      'hires',
      'flac24bit',
      'flac',
      '320k',
      '192k',
      '128k'
    ];
    qs.sort((a, b) {
      final ia = order.indexOf(a);
      final ib = order.indexOf(b);
      return (ia < 0 ? 99 : ia).compareTo(ib < 0 ? 99 : ib);
    });

    const labels = {
      '128k': '标准 128k',
      '192k': '较高 192k',
      '320k': '高品质 320k',
      'flac': '无损 FLAC',
      'flac24bit': 'Hi-Res 24bit',
      'hires': 'Hi-Res',
      'atmos': '全景声 Atmos',
    };

    // 该源的真实上限，用于提醒
    final probeChip = sourceTests.value[sourceKey(ref)]?.chip;

    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 18, 20, 4),
              child: Text(
                '选择音质下载',
                style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF11151B)),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                probeChip == null
                    ? '该音质取不到时会自动降级到更低一档'
                    : '检测结果：${ref.label} 实际最高 $probeChip；取不到会自动降级',
                style:
                    const TextStyle(fontSize: 11.5, color: Color(0xFF9AA0A8)),
              ),
            ),
            for (final q in qs)
              ListTile(
                dense: true,
                title: Text(labels[q] ?? q,
                    style: const TextStyle(
                        fontSize: 14, color: Color(0xFF11151B))),
                trailing: const Icon(CupertinoIcons.chevron_down,
                    size: 14, color: Color(0xFFC2C7CF)),
                onTap: () => Navigator.pop(ctx, q),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );

    if (picked != null) {
      DownloadManager.instance.add(ref, item, picked);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已加入下载：${item['title'] ?? ''} · $picked'),
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  // ------------------------------------------------------------------ 音源选择

  Widget _sourceTile(SourceRef r, {bool compact = false}) {
    final on = r == selectedSource.value;
    final broken = r.kind == 'error';
    final t = sourceTests.value[sourceKey(r)];
    final testing = t?.state == TestState.testing;
    final chip = t?.chip;

    final Color bg;
    if (on) {
      bg = broken ? const Color(0xFFC0392B) : const Color(0xFF2F6BFF);
    } else {
      bg = const Color(0xFFF4F6FA);
    }

    return GestureDetector(
      onTap: () {
        selectedSource.value = r;
        setState(() => _sourcesExpanded = false);
      },
      child: Container(
        margin: const EdgeInsets.only(right: 8, bottom: 8),
        padding: EdgeInsets.symmetric(
            horizontal: compact ? 10 : 11, vertical: compact ? 6 : 7),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(
            color: on
                ? bg
                : (broken ? const Color(0x33C0392B) : const Color(0x14000000)),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (testing)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: SizedBox(
                  width: 11,
                  height: 11,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.6,
                    valueColor: AlwaysStoppedAnimation<Color>(
                      on ? Colors.white70 : const Color(0xFF9AA0A8),
                    ),
                  ),
                ),
              ),
            Flexible(
              child: Text(
                r.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: compact ? 12 : 12.5,
                  fontWeight: on ? FontWeight.w600 : FontWeight.w500,
                  color: on ? Colors.white : const Color(0xFF5B6472),
                ),
              ),
            ),
            if (!testing && chip != null)
              Padding(
                padding: const EdgeInsets.only(left: 5),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                  decoration: BoxDecoration(
                    color: on
                        ? Colors.white.withValues(alpha: 0.22)
                        : const Color(0xFFE9EDF4),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    chip,
                    style: TextStyle(
                      fontSize: 9.5,
                      fontWeight: FontWeight.w600,
                      color: on ? Colors.white : const Color(0xFF6E7580),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _sourceSelector() {
    final all = sourceList.value;

    if (all.isEmpty) {
      return GestureDetector(
        onTap: widget.onOpenSettings,
        behavior: HitTestBehavior.opaque,
        child: Container(
          height: 34,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          alignment: Alignment.centerLeft,
          decoration: BoxDecoration(
            color: const Color(0xFFFFF3E0),
            borderRadius: BorderRadius.circular(10),
          ),
          child: const Text(
            '还没有音源，点这里去设置页导入 .js 插件',
            style: TextStyle(fontSize: 12, color: Color(0xFFB26A00)),
          ),
        ),
      );
    }

    final vis = visibleSources();
    final sel = selectedSource.value;
    final expanded = _sourcesExpanded;

    // 按插件分组
    final groups = <String, List<SourceRef>>{};
    for (final r in vis) {
      groups.putIfAbsent(r.pluginId, () => []).add(r);
    }

    final showToggler = vis.length > 1;

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0x0F000000)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 折叠行：当前选中 + 展开按钮
          GestureDetector(
            onTap: showToggler
                ? () => setState(() => _sourcesExpanded = !expanded)
                : null,
            behavior: HitTestBehavior.opaque,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: sel == null
                          ? const Text('未选择音源',
                              style: TextStyle(
                                  fontSize: 12.5, color: Color(0xFF9AA0A8)))
                          : _sourceTile(sel, compact: true),
                    ),
                  ),
                  if (sourceTesting.value)
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 6),
                      child: SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(strokeWidth: 1.8),
                      ),
                    ),
                  if (showToggler)
                    Padding(
                      padding: const EdgeInsets.only(left: 4),
                      child: Icon(
                        expanded
                            ? CupertinoIcons.chevron_up
                            : CupertinoIcons.chevron_down,
                        size: 15,
                        color: const Color(0xFF9AA0A8),
                      ),
                    ),
                ],
              ),
            ),
          ),

          // 展开：按插件分组，一个插件一行标题，下面放平台
          if (expanded) ...[
            const Divider(height: 1, color: Color(0x0F000000)),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 8, 2),
              child: Row(
                children: [
                  const Text('音源',
                      style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF8B93A1))),
                  const Spacer(),
                  GestureDetector(
                    onTap: sourceTesting.value ? null : testAllSources,
                    behavior: HitTestBehavior.opaque,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 4),
                      child: Text(
                        sourceTesting.value ? '检测中…' : '重新检测',
                        style: const TextStyle(
                            fontSize: 11.5, color: Color(0xFF2F6BFF)),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            for (final entry in groups.entries)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.key,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 10.5, color: Color(0xFFA8AEB8)),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      children: [
                        for (final r in entry.value) _sourceTile(r),
                      ],
                    ),
                  ],
                ),
              ),
            if (groups.isEmpty)
              const Padding(
                padding: EdgeInsets.fromLTRB(12, 10, 12, 12),
                child: Text('所有平台都检测失败，已临时全部显示',
                    style: TextStyle(fontSize: 11.5, color: Color(0xFFC0392B))),
              ),
            const SizedBox(height: 6),
          ],
        ],
      ),
    );
  }

  // ------------------------------------------------------------------ 历史

  Widget _historyView(List<String> hist) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 120),
      children: [
        Row(
          children: [
            const Padding(
              padding: EdgeInsets.only(left: 4),
              child: Text(
                '搜索历史',
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF8B93A1)),
              ),
            ),
            const Spacer(),
            GestureDetector(
              onTap: SearchHistory.clear,
              behavior: HitTestBehavior.opaque,
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                child: Text('清空',
                    style: TextStyle(fontSize: 12, color: Color(0xFF9AA0A8))),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final k in hist)
              GestureDetector(
                onTap: () {
                  _controller.text = k;
                  _runSearch();
                },
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0x14000000)),
                  ),
                  child: Text(
                    k,
                    style: const TextStyle(
                        fontSize: 12.5, color: Color(0xFF5B6472)),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }

  // ------------------------------------------------------------------ 结果

  Widget _body() {
    if (_loading) {
      return const Center(
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }

    if (_error != null) {
      return SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 120),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: const Color(0xFFFFF1F0),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0x22FF3B30)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('出错了',
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFFC0392B))),
              const SizedBox(height: 6),
              SelectableText(
                _error!,
                style: const TextStyle(
                    fontSize: 12, height: 1.5, color: Color(0xFF8B4B45)),
              ),
            ],
          ),
        ),
      );
    }

    if (!_searched) {
      return ValueListenableBuilder<List<String>>(
        valueListenable: SearchHistory.items,
        builder: (context, hist, _) =>
            hist.isEmpty ? const _EmptyHint() : _historyView(hist),
      );
    }

    if (_results.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.only(bottom: 100),
          child: Text('没有搜到结果',
              style: TextStyle(fontSize: 13, color: Color(0xFF9AA0A8))),
        ),
      );
    }

    return ListView.separated(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 120),
      itemCount: _results.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (_, i) => _ResultRow(
        item: _results[i],
        onTap: () => _openQualitySheet(_results[i]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final topInset = MediaQuery.paddingOf(context).top;

    return Column(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(16, topInset + 12, 16, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.only(left: 4, bottom: 14),
                child: Text(
                  '音乐',
                  style: TextStyle(
                    fontSize: 30,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.6,
                    color: Color(0xFF0E1116),
                  ),
                ),
              ),
              _SearchField(
                controller: _controller,
                focusNode: _focus,
                showClear: _hasText,
                onSubmit: _runSearch,
                onClear: () {
                  _controller.clear();
                  setState(() {
                    _results = [];
                    _error = null;
                    _searched = false;
                  });
                  _focus.requestFocus();
                },
              ),
              const SizedBox(height: 10),
              _sourceSelector(),
            ],
          ),
        ),
        Expanded(child: _body()),
      ],
    );
  }
}

class _SearchField extends StatelessWidget {
  const _SearchField({
    required this.controller,
    required this.focusNode,
    required this.showClear,
    required this.onSubmit,
    required this.onClear,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool showClear;
  final VoidCallback onSubmit;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 50,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0x14000000)),
        boxShadow: const [
          BoxShadow(
              color: Color(0x0D000000), blurRadius: 20, offset: Offset(0, 6)),
        ],
      ),
      child: Row(
        children: [
          const SizedBox(width: 14),
          const Icon(CupertinoIcons.search,
              size: 18, color: Color(0xFF9AA0A8)),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: controller,
              focusNode: focusNode,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => onSubmit(),
              style: const TextStyle(fontSize: 15, color: Color(0xFF11151B)),
              cursorHeight: 18,
              decoration: const InputDecoration(
                isDense: true,
                border: InputBorder.none,
                hintText: '搜索歌曲、歌手、专辑',
                hintStyle: TextStyle(fontSize: 15, color: Color(0xFFA8AEB8)),
                contentPadding: EdgeInsets.zero,
              ),
            ),
          ),
          if (showClear)
            GestureDetector(
              onTap: onClear,
              behavior: HitTestBehavior.opaque,
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 8),
                child: Icon(CupertinoIcons.clear_circled_solid,
                    size: 17, color: Color(0xFFC2C7CF)),
              ),
            ),
          GestureDetector(
            onTap: onSubmit,
            behavior: HitTestBehavior.opaque,
            child: Container(
              margin: const EdgeInsets.all(6),
              padding: const EdgeInsets.symmetric(horizontal: 14),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: const Color(0xFF2F6BFF),
                borderRadius: BorderRadius.circular(11),
              ),
              child: const Text('搜索',
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Colors.white)),
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyHint extends StatelessWidget {
  const _EmptyHint();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 100),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.white,
                boxShadow: [
                  BoxShadow(
                      color: Color(0x0A000000),
                      blurRadius: 24,
                      offset: Offset(0, 8)),
                ],
              ),
              child: const Icon(CupertinoIcons.music_note_list,
                  size: 26, color: Color(0xFFB4BAC3)),
            ),
            const SizedBox(height: 16),
            const Text('输入关键词开始搜索',
                style: TextStyle(fontSize: 13, color: Color(0xFF9AA0A8))),
          ],
        ),
      ),
    );
  }
}

class _ResultRow extends StatelessWidget {
  const _ResultRow({required this.item, required this.onTap});

  final Map<String, dynamic> item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final title = '${item['title'] ?? item['name'] ?? '未知歌曲'}';
    final artist = '${item['artist'] ?? item['singer'] ?? ''}';
    final album = '${item['album'] ?? item['albumName'] ?? ''}';

    final qualities = <String>[];
    final raw = item['qualities'];
    if (raw is List) {
      for (final q in raw) {
        if (q is Map && q['type'] != null) {
          qualities.add('${q['type']}');
        } else if (q is String) {
          qualities.add(q);
        }
      }
    }

    final sub = [artist, album].where((s) => s.isNotEmpty).join(' · ');

    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0x0F000000)),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w500,
                        color: Color(0xFF11151B)),
                  ),
                  if (sub.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(
                      sub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 12, color: Color(0xFF9AA0A8)),
                    ),
                  ],
                ],
              ),
            ),
            if (qualities.isNotEmpty) ...[
              const SizedBox(width: 10),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: qualities
                    .take(3)
                    .map((q) => Container(
                          margin: const EdgeInsets.only(bottom: 3),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF2F4F8),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Text(
                            q.toUpperCase(),
                            style: const TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w600,
                                letterSpacing: 0.3,
                                color: Color(0xFF6E7580)),
                          ),
                        ))
                    .toList(),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 下载页
// ---------------------------------------------------------------------------

class _DownloadsPage extends StatelessWidget {
  const _DownloadsPage();

  @override
  Widget build(BuildContext context) {
    final topInset = MediaQuery.paddingOf(context).top;

    return ValueListenableBuilder<List<DownloadTask>>(
      valueListenable: DownloadManager.instance.tasks,
      builder: (context, tasks, _) {
        return Padding(
          padding: EdgeInsets.fromLTRB(16, topInset + 12, 16, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Padding(
                    padding: EdgeInsets.only(left: 4),
                    child: Text(
                      '下载',
                      style: TextStyle(
                        fontSize: 30,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.6,
                        color: Color(0xFF0E1116),
                      ),
                    ),
                  ),
                  const Spacer(),
                  if (tasks.any((t) => t.status == DlStatus.done))
                    GestureDetector(
                      onTap: DownloadManager.instance.clearDone,
                      child: const Padding(
                        padding: EdgeInsets.only(top: 12, right: 4),
                        child: Text('清除已完成',
                            style: TextStyle(
                                fontSize: 12.5, color: Color(0xFF6E7580))),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Expanded(
                child: tasks.isEmpty
                    ? const Center(
                        child: Padding(
                          padding: EdgeInsets.only(bottom: 100),
                          child: Text('还没有下载任务\n在搜索页点一首歌即可下载',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  fontSize: 13, color: Color(0xFF9AA0A8))),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.only(bottom: 120),
                        itemCount: tasks.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 8),
                        itemBuilder: (_, i) => _TaskRow(task: tasks[i]),
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _TaskRow extends StatelessWidget {
  const _TaskRow({required this.task});

  final DownloadTask task;

  @override
  Widget build(BuildContext context) {
    final t = task;
    final failed = t.status == DlStatus.failed;

    final statusText = switch (t.status) {
      DlStatus.failed => t.error ?? '失败',
      DlStatus.done => '已保存：${t.filePath ?? ''}',
      DlStatus.queued => '等待中',
      DlStatus.running => '下载中 ${(t.progress * 100).toStringAsFixed(0)}%',
    };

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0x0F000000)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  t.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w500,
                      color: Color(0xFF11151B)),
                ),
              ),
              if (t.status == DlStatus.running)
                GestureDetector(
                  onTap: () => DownloadManager.instance.cancel(t),
                  behavior: HitTestBehavior.opaque,
                  child: const Padding(
                    padding: EdgeInsets.all(4),
                    child: Icon(CupertinoIcons.xmark_circle_fill,
                        size: 18, color: Color(0xFFAAB0B8)),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            '${t.artist} · ${t.quality} · ${t.source.label}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12, color: Color(0xFF9AA0A8)),
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: t.progress.clamp(0.0, 1.0),
              minHeight: 4,
              backgroundColor: const Color(0xFFF0F2F6),
              valueColor: AlwaysStoppedAnimation<Color>(
                failed ? const Color(0xFFE05B4B) : const Color(0xFF2F6BFF),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            statusText,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              height: 1.4,
              color: failed ? const Color(0xFFC0392B) : const Color(0xFF9AA0A8),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 文件页
// ---------------------------------------------------------------------------

class _FilesPage extends StatefulWidget {
  const _FilesPage();

  @override
  State<_FilesPage> createState() => _FilesPageState();
}

class _FilesPageState extends State<_FilesPage> {
  List<File> _files = [];
  final Map<String, LosslessResult> _results = {};
  final Set<String> _checking = {};
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final dir = Directory(AppSettings.downloadDir.value);
      if (!await dir.exists()) {
        if (!mounted) return;
        setState(() {
          _files = [];
          _busy = false;
          _error = '目录还不存在：${AppSettings.downloadDir.value}';
        });
        return;
      }
      final out = <File>[];
      await for (final e in dir.list()) {
        if (e is File && !e.path.endsWith('.part')) out.add(e);
      }
      out.sort((a, b) => b.path.compareTo(a.path));
      if (!mounted) return;
      setState(() {
        _files = out;
        _busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      final s = '$e';
      setState(() {
        _error = s.contains('Permission') || s.contains('Access')
            ? '没有读取权限，请到「设置」页授予「所有文件访问权限」'
            : s;
        _busy = false;
      });
    }
  }

  Future<void> _check(File f) async {
    setState(() => _checking.add(f.path));
    try {
      final r = await LosslessChecker.check(f);
      if (!mounted) return;
      setState(() => _results[f.path] = r);
    } finally {
      if (mounted) setState(() => _checking.remove(f.path));
    }
  }

  Future<void> _checkAll() async {
    for (final f in _files) {
      if (!mounted) return;
      await _check(f);
    }
  }

  Future<void> _delete(File f) async {
    final name = f.uri.pathSegments.last;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除文件', style: TextStyle(fontSize: 16)),
        content: Text(name,
            style: const TextStyle(fontSize: 13, color: Color(0xFF5B6472))),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child:
                const Text('删除', style: TextStyle(color: Color(0xFFC0392B))),
          ),
        ],
      ),
    );
    if (ok != true) return;

    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}

    if (!mounted) return;
    setState(() => _results.remove(f.path));
    await _load();
  }

  String _sizeText(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }

  Color _verdictColor(LosslessResult r) => switch (r.verdict) {
        LosslessVerdict.genuine => const Color(0xFF2E9E6B),
        LosslessVerdict.fake => const Color(0xFFC0392B),
        LosslessVerdict.suspicious => const Color(0xFFB26A00),
        LosslessVerdict.lossy => const Color(0xFF6E7580),
        LosslessVerdict.unknown => const Color(0xFF9AA0A8),
      };

  Widget _fileCard(File f) {
    final name = f.uri.pathSegments.last;
    final size = f.lengthSync();
    final result = _results[f.path];
    final checking = _checking.contains(f.path);

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0x0F000000)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style:
                      const TextStyle(fontSize: 13.5, color: Color(0xFF11151B)),
                ),
              ),
              GestureDetector(
                onTap: () => _delete(f),
                behavior: HitTestBehavior.opaque,
                child: const Padding(
                  padding: EdgeInsets.all(6),
                  child: Icon(CupertinoIcons.trash,
                      size: 17, color: Color(0xFFC0392B)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(_sizeText(size),
              style: const TextStyle(fontSize: 11.5, color: Color(0xFF9AA0A8))),
          const SizedBox(height: 8),
          if (checking)
            const Row(
              children: [
                SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                SizedBox(width: 8),
                Text('正在校验…',
                    style: TextStyle(fontSize: 11.5, color: Color(0xFF9AA0A8))),
              ],
            )
          else if (result == null)
            GestureDetector(
              onTap: () => _check(f),
              behavior: HitTestBehavior.opaque,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: const Color(0xFFF2F4F8),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Text('检测是否真无损',
                    style:
                        TextStyle(fontSize: 11.5, color: Color(0xFF5B6472))),
              ),
            )
          else
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: _verdictColor(result).withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Text(
                        result.verdict.text,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: _verdictColor(result),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        result.specText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 11.5, color: Color(0xFF5B6472)),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  result.detail,
                  style: TextStyle(
                      fontSize: 11, height: 1.4, color: _verdictColor(result)),
                ),
              ],
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final topInset = MediaQuery.paddingOf(context).top;

    return Padding(
      padding: EdgeInsets.fromLTRB(16, topInset + 12, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Padding(
                padding: EdgeInsets.only(left: 4),
                child: Text(
                  '文件',
                  style: TextStyle(
                    fontSize: 30,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.6,
                    color: Color(0xFF0E1116),
                  ),
                ),
              ),
              const Spacer(),
              GestureDetector(
                onTap: _busy || _files.isEmpty ? null : _checkAll,
                child: const Padding(
                  padding: EdgeInsets.only(top: 12, right: 10),
                  child: Text('全部检测',
                      style: TextStyle(
                          fontSize: 12.5, color: Color(0xFF6E7580))),
                ),
              ),
              GestureDetector(
                onTap: _busy ? null : _load,
                child: const Padding(
                  padding: EdgeInsets.only(top: 12, right: 4),
                  child: Text('刷新',
                      style: TextStyle(
                          fontSize: 12.5, color: Color(0xFF6E7580))),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 12),
            child: Text(
              AppSettings.downloadDir.value,
              style: const TextStyle(fontSize: 11.5, color: Color(0xFF9AA0A8)),
            ),
          ),
          Expanded(
            child: _busy
                ? const Center(
                    child: SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                : _error != null
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 100),
                          child: Text(
                            _error!,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                                fontSize: 12.5, color: Color(0xFFC0392B)),
                          ),
                        ),
                      )
                    : _files.isEmpty
                        ? const Center(
                            child: Padding(
                              padding: EdgeInsets.only(bottom: 100),
                              child: Text('这个目录里还没有文件',
                                  style: TextStyle(
                                      fontSize: 13,
                                      color: Color(0xFF9AA0A8))),
                            ),
                          )
                        : ListView.builder(
                            padding: const EdgeInsets.only(bottom: 120),
                            itemCount: _files.length,
                            itemBuilder: (_, i) => _fileCard(_files[i]),
                          ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 文件夹浏览器
// ---------------------------------------------------------------------------

class _FolderPicker extends StatefulWidget {
  const _FolderPicker({required this.initial});

  final String initial;

  @override
  State<_FolderPicker> createState() => _FolderPickerState();
}

class _FolderPickerState extends State<_FolderPicker> {
  String _path = '';
  List<Directory> _dirs = [];
  bool _busy = true;
  String? _error;
  final _newNameCtl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _boot();
  }

  @override
  void dispose() {
    _newNameCtl.dispose();
    super.dispose();
  }

  Future<void> _boot() async {
    final candidates = <String>[
      widget.initial,
      '/storage/emulated/0/Music',
      '/storage/emulated/0/Download',
      '/storage/emulated/0',
      '/sdcard',
    ];

    for (final c in candidates) {
      if (c.trim().isEmpty) continue;
      if (await Directory(c).exists()) {
        await _open(c);
        return;
      }
    }

    try {
      final ext = await getExternalStorageDirectory();
      if (ext != null && await Directory(ext.path).exists()) {
        await _open(ext.path);
        return;
      }
    } catch (_) {}

    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = '无法访问存储，请先到设置页授予「所有文件访问权限」';
    });
  }

  Future<void> _open(String p) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final dir = Directory(p);
      if (!await dir.exists()) {
        throw Exception('目录不存在：$p');
      }

      final out = <Directory>[];
      await for (final e in dir.list(followLinks: false)) {
        if (e is Directory) {
          final name = e.path.split('/').last;
          if (name.isEmpty || name.startsWith('.')) continue;
          out.add(e);
        }
      }
      out.sort((a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase()));

      if (!mounted) return;
      setState(() {
        _path = p;
        _dirs = out;
        _busy = false;
      });
    } catch (e) {
      final s = '$e';
      if (!mounted) return;
      setState(() {
        _error = s.contains('Permission') || s.contains('Access')
            ? '没有权限读取该目录，请先授予「所有文件访问权限」'
            : s;
        _busy = false;
      });
    }
  }

  String get _parent {
    if (_path.isEmpty) return _path;
    final trimmed = _path.endsWith('/') && _path.length > 1
        ? _path.substring(0, _path.length - 1)
        : _path;
    final idx = trimmed.lastIndexOf('/');
    if (idx <= 0) return '/';
    return trimmed.substring(0, idx);
  }

  bool get _canGoUp => _path.isNotEmpty && _path != '/';

  Future<void> _createFolder() async {
    final name = _newNameCtl.text.trim();
    if (name.isEmpty) return;
    final safe = name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final target = '$_path/$safe';
    try {
      await Directory(target).create(recursive: true);
      _newNameCtl.clear();
      await _open(target);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '创建失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final maxH = MediaQuery.of(context).size.height * 0.78;

    return SafeArea(
      child: Container(
        height: maxH,
        decoration: const BoxDecoration(
          color: Color(0xFFF7F8FC),
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 8, 8),
              child: Row(
                children: [
                  const Text('选择下载文件夹',
                      style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF11151B))),
                  const Spacer(),
                  GestureDetector(
                    onTap: () => Navigator.pop(context),
                    behavior: HitTestBehavior.opaque,
                    child: const Padding(
                      padding: EdgeInsets.all(8),
                      child: Icon(CupertinoIcons.xmark,
                          size: 18, color: Color(0xFF9AA0A8)),
                    ),
                  ),
                ],
              ),
            ),
            Container(
              width: double.infinity,
              margin: const EdgeInsets.symmetric(horizontal: 16),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0x14000000)),
              ),
              child: Text(
                _path.isEmpty ? '…' : _path,
                maxLines: 2,
                style: const TextStyle(
                    fontSize: 11.5, height: 1.35, color: Color(0xFF5B6472)),
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                child: Text(_error!,
                    style: const TextStyle(
                        fontSize: 11.5, color: Color(0xFFC0392B))),
              ),
            Expanded(
              child: _busy
                  ? const Center(
                      child: SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  : ListView(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                      children: [
                        if (_canGoUp)
                          _row(
                            icon: CupertinoIcons.arrow_up_left,
                            label: '上一级',
                            onTap: () => _open(_parent),
                          ),
                        for (final d in _dirs)
                          _row(
                            icon: CupertinoIcons.folder,
                            label: d.path.split('/').last,
                            onTap: () => _open(d.path),
                          ),
                        if (_dirs.isEmpty)
                          const Padding(
                            padding: EdgeInsets.only(top: 20),
                            child: Center(
                              child: Text('这里没有子文件夹',
                                  style: TextStyle(
                                      fontSize: 12,
                                      color: Color(0xFF9AA0A8))),
                            ),
                          ),
                      ],
                    ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _newNameCtl,
                          style: const TextStyle(fontSize: 12.5),
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: '新建文件夹名称',
                            hintStyle: const TextStyle(fontSize: 12),
                            contentPadding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 10),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      GestureDetector(
                        onTap: _createFolder,
                        child: Container(
                          height: 38,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: const Color(0xFFF2F4F8),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Text('新建',
                              style: TextStyle(
                                  fontSize: 12.5, color: Color(0xFF5B6472))),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  GestureDetector(
                    onTap: _path.isEmpty
                        ? null
                        : () => Navigator.pop(context, _path),
                    child: Container(
                      height: 46,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: const Color(0xFF2F6BFF),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Text('使用这个文件夹',
                          style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: Colors.white)),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: const Color(0x0F000000)),
        ),
        child: Row(
          children: [
            Icon(icon, size: 16, color: const Color(0xFF9AA0A8)),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13, color: Color(0xFF11151B)),
              ),
            ),
            const Icon(CupertinoIcons.chevron_forward,
                size: 14, color: Color(0xFFC8CDD5)),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 设置页
// ---------------------------------------------------------------------------

class _SettingsPage extends StatefulWidget {
  const _SettingsPage();

  @override
  State<_SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<_SettingsPage> {
  late final TextEditingController _dirCtl;
  String _perm = '检查中…';
  bool _busy = false;
  bool _testingAll = false;
  String? _tip;

  @override
  void initState() {
    super.initState();
    _dirCtl = TextEditingController(text: AppSettings.downloadDir.value);
    _checkPerm();
  }

  @override
  void dispose() {
    _dirCtl.dispose();
    super.dispose();
  }

  Future<void> _checkPerm() async {
    PermissionStatus s;
    try {
      s = await Permission.manageExternalStorage.status;
    } catch (_) {
      s = await Permission.storage.status;
    }
    if (!mounted) return;
    setState(() => _perm = s.isGranted ? '已授予' : '未授予');
  }

  Future<void> _requestPerm() async {
    try {
      final s = await Permission.manageExternalStorage.request();
      if (s.isGranted) {
        if (mounted) setState(() => _perm = '已授予');
        return;
      }
      final s2 = await Permission.storage.request();
      if (mounted) {
        setState(() => _perm = s2.isGranted
            ? '已授予'
            : '未授予 — 请在弹出的系统页里开启「允许管理所有文件」');
      }
    } catch (e) {
      if (mounted) setState(() => _perm = '授权失败：$e');
    }
  }

  Future<void> _saveDir() async {
    await AppSettings.setDownloadDir(_dirCtl.text);
    if (mounted) {
      setState(() => _tip = '下载目录已保存：${AppSettings.downloadDir.value}');
    }
  }

  Future<void> _browseDir() async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _FolderPicker(initial: _dirCtl.text.trim()),
    );

    if (picked == null || picked.isEmpty) return;

    _dirCtl.text = picked;
    await AppSettings.setDownloadDir(picked);
    if (mounted) {
      setState(() => _tip = '下载目录已切换：$picked');
    }
  }

  Future<void> _run(Future<void> Function() fn) async {
    setState(() => _busy = true);
    try {
      await fn();
    } catch (e) {
      if (mounted) setState(() => _tip = '失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _detectAll() async {
    setState(() => _testingAll = true);
    try {
      await testAllSources();
    } finally {
      if (mounted) setState(() => _testingAll = false);
    }
  }

  Future<void> _importFile() => _run(() async {
        final name = await PluginStore.importFile();
        await refreshSources();
        if (mounted) {
          setState(() => _tip = name == null ? '没有选择文件' : '已导入 $name');
        }
      });

  Future<void> _importByUrl() async {
    final controller = TextEditingController();
    final url = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('从链接导入', style: TextStyle(fontSize: 16)),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.url,
          maxLines: 3,
          minLines: 1,
          style: const TextStyle(fontSize: 13),
          decoration: const InputDecoration(
            hintText: 'https://raw.githubusercontent.com/.../plugin.js',
            hintStyle: TextStyle(fontSize: 12),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, controller.text),
              child: const Text('导入')),
        ],
      ),
    );
    if (url == null || url.trim().isEmpty) return;

    await _run(() async {
      final name = await PluginStore.importFromUrl(url);
      await refreshSources();
      if (mounted) setState(() => _tip = '已导入 $name');
    });
  }

  Future<void> _importByPaste() async {
    final nameCtl = TextEditingController();
    final codeCtl = TextEditingController();

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('粘贴插件代码', style: TextStyle(fontSize: 16)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameCtl,
              style: const TextStyle(fontSize: 13),
              decoration: const InputDecoration(
                labelText: '名称',
                hintText: '例如 我的音源',
                hintStyle: TextStyle(fontSize: 12),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: codeCtl,
              maxLines: 6,
              minLines: 3,
              style: const TextStyle(fontSize: 12),
              decoration: const InputDecoration(
                labelText: '插件代码',
                hintText: 'module.exports = { ... } 或 洛雪源',
                hintStyle: TextStyle(fontSize: 12),
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('导入')),
        ],
      ),
    );
    if (ok != true) return;

    final name = nameCtl.text;
    final code = codeCtl.text;

    await _run(() async {
      final saved = await PluginStore.importFromText(code, name);
      await refreshSources();
      if (mounted) setState(() => _tip = '已导入 $saved');
    });
  }

  Future<void> _delete(PluginFile p) async {
    await PluginStore.delete(p);
    PluginHost.instance.forget(p.id);
    await refreshSources();
    if (mounted) setState(() => _tip = '已删除 ${p.id}');
  }

  Widget _sectionTitle(String t) => Padding(
        padding: const EdgeInsets.only(left: 4, top: 18, bottom: 8),
        child: Text(
          t,
          style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: Color(0xFF8B93A1)),
        ),
      );

  Widget _card({required Widget child}) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0x0F000000)),
        ),
        child: child,
      );

  Widget _downloadCard() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('下载目录',
            style: TextStyle(fontSize: 13.5, color: Color(0xFF11151B))),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _dirCtl,
                style: const TextStyle(fontSize: 12.5),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: AppSettings.defaultDownloadDir,
                  hintStyle: const TextStyle(fontSize: 12),
                  contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12, vertical: 10),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            GestureDetector(
              onTap: _browseDir,
              child: Container(
                height: 40,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: const Color(0xFFF2F4F8),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Row(
                  children: [
                    Icon(CupertinoIcons.folder,
                        size: 14, color: Color(0xFF5B6472)),
                    SizedBox(width: 5),
                    Text('浏览',
                        style: TextStyle(
                            fontSize: 12.5, color: Color(0xFF5B6472))),
                  ],
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        const Text('可指定手机任意可写目录，例如 /storage/emulated/0/Music',
            style: TextStyle(fontSize: 11, color: Color(0xFF9AA0A8))),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: Text(
                '存储权限：$_perm',
                style: TextStyle(
                  fontSize: 12,
                  color: _perm.startsWith('已授予')
                      ? const Color(0xFF2E9E6B)
                      : const Color(0xFFC0392B),
                ),
              ),
            ),
            GestureDetector(
              onTap: _requestPerm,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                decoration: BoxDecoration(
                  color: const Color(0xFFF2F4F8),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Text('授予权限',
                    style: TextStyle(fontSize: 12, color: Color(0xFF11151B))),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        GestureDetector(
          onTap: _saveDir,
          child: Container(
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: const Color(0xFF2F6BFF),
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Text('保存下载目录',
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Colors.white)),
          ),
        ),
      ],
    );
  }

  Widget _hideFailedRow() {
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        children: [
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('隐藏不可用平台',
                    style: TextStyle(fontSize: 13, color: Color(0xFF11151B))),
                SizedBox(height: 2),
                Text('关闭后，检测失败的平台在搜索页也会显示',
                    style: TextStyle(fontSize: 11, color: Color(0xFF9AA0A8))),
              ],
            ),
          ),
          CupertinoSwitch(
            value: hideFailedSources.value,
            activeColor: const Color(0xFF2F6BFF),
            onChanged: (v) => setState(() => hideFailedSources.value = v),
          ),
        ],
      ),
    );
  }

  Widget _sourceRow(SourceRef r) {
    final t = sourceTests.value[sourceKey(r)];
    final state = t?.state ?? TestState.idle;

    final (IconData icon, Color color) = switch (state) {
      TestState.idle => (CupertinoIcons.circle, const Color(0xFFC8CDD5)),
      TestState.testing => (CupertinoIcons.clock, const Color(0xFF9AA0A8)),
      TestState.ok => (
          CupertinoIcons.checkmark_circle_fill,
          const Color(0xFF2E9E6B)
        ),
      TestState.fail => (
          CupertinoIcons.xmark_circle_fill,
          const Color(0xFFC0392B)
        ),
    };

    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: color),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  r.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style:
                      const TextStyle(fontSize: 13, color: Color(0xFF11151B)),
                ),
              ),
              if (t?.chip != null && state == TestState.ok)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Text(
                    t!.chip!,
                    style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        color: color),
                  ),
                ),
              if (state == TestState.testing)
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                GestureDetector(
                  onTap: () => testSource(r),
                  behavior: HitTestBehavior.opaque,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF2F4F8),
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: const Text('检测',
                        style: TextStyle(
                            fontSize: 11.5, color: Color(0xFF5B6472))),
                  ),
                ),
            ],
          ),
          if (t?.message != null && state != TestState.testing)
            Padding(
              padding: const EdgeInsets.only(left: 24, top: 4),
              child: Text(
                t!.message!,
                style: TextStyle(fontSize: 11, height: 1.4, color: color),
              ),
            ),
        ],
      ),
    );
  }

  Widget _pluginCard(PluginFile p) {
    final refs = sourceList.value.where((r) => r.pluginId == p.id).toList();

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0x0F000000)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  p.id,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                      color: Color(0xFF11151B)),
                ),
              ),
              GestureDetector(
                onTap: () => _delete(p),
                behavior: HitTestBehavior.opaque,
                child: const Padding(
                  padding: EdgeInsets.all(6),
                  child: Icon(CupertinoIcons.trash,
                      size: 18, color: Color(0xFFC0392B)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(p.sizeText,
              style: const TextStyle(fontSize: 11.5, color: Color(0xFF9AA0A8))),
          if (refs.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('未识别到可用音源',
                  style: TextStyle(fontSize: 11.5, color: Color(0xFF9AA0A8))),
            )
          else
            for (final r in refs) _sourceRow(r),
        ],
      ),
    );
  }

  Widget _detectAllButton() {
    return GestureDetector(
      onTap: (_busy || _testingAll) ? null : _detectAll,
      child: Container(
        height: 42,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: const Color(0xFFF2F4F8),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          _testingAll ? '正在检测…' : '检测全部音源',
          style: const TextStyle(fontSize: 13, color: Color(0xFF5B6472)),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final topInset = MediaQuery.paddingOf(context).top;

    return Padding(
      padding: EdgeInsets.fromLTRB(16, topInset + 12, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(left: 4),
            child: Text(
              '设置',
              style: TextStyle(
                fontSize: 30,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.6,
                color: Color(0xFF0E1116),
              ),
            ),
          ),
          Expanded(
            child: ValueListenableBuilder<Map<String, SourceTest>>(
              valueListenable: sourceTests,
              builder: (context, tests, _) {
                return ListView(
                  padding: const EdgeInsets.only(bottom: 120),
                  children: [
                    _sectionTitle('下载'),
                    _card(child: _downloadCard()),
                    _sectionTitle('音源插件'),
                    ValueListenableBuilder<List<PluginFile>>(
                      valueListenable: pluginList,
                      builder: (context, plugins, _) {
                        return Column(
                          children: [
                            if (plugins.isEmpty)
                              _card(
                                child: const Text('还没有插件',
                                    style: TextStyle(
                                        fontSize: 12.5,
                                        color: Color(0xFF9AA0A8))),
                              )
                            else ...[
                              for (final p in plugins) _pluginCard(p),
                              _detectAllButton(),
                            ],
                            const SizedBox(height: 8),
                            _card(child: _hideFailedRow()),
                            const SizedBox(height: 10),
                            GestureDetector(
                              onTap: _busy ? null : _importFile,
                              child: Container(
                                height: 48,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: const Color(0xFF2F6BFF),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Text(_busy ? '处理中…' : '从文件导入 .js',
                                    style: const TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                        color: Colors.white)),
                              ),
                            ),
                            const SizedBox(height: 8),
                            GestureDetector(
                              onTap: _busy ? null : _importByUrl,
                              child: Container(
                                height: 44,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                      color: const Color(0x14000000)),
                                ),
                                child: const Text('从链接导入 .js',
                                    style: TextStyle(
                                        fontSize: 13.5,
                                        color: Color(0xFF11151B))),
                              ),
                            ),
                            const SizedBox(height: 8),
                            GestureDetector(
                              onTap: _busy ? null : _importByPaste,
                              child: Container(
                                height: 44,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                      color: const Color(0x14000000)),
                                ),
                                child: const Text('粘贴代码导入',
                                    style: TextStyle(
                                        fontSize: 13.5,
                                        color: Color(0xFF11151B))),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                    if (_tip != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 12, left: 4),
                        child: SelectableText(_tip!,
                            style: const TextStyle(
                                fontSize: 12, color: Color(0xFF6E7580))),
                      ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 背景
// ---------------------------------------------------------------------------

class _LightBackground extends StatelessWidget {
  const _LightBackground();

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFFDFDFF), Color(0xFFF4F6FB)],
        ),
      ),
      child: const Stack(
        children: [
          _SoftGlow(
              color: Color(0xFF6D8FFF),
              at: Alignment(-0.9, -0.85),
              size: 420,
              alpha: 0.10),
          _SoftGlow(
              color: Color(0xFF4DD0E1),
              at: Alignment(1.05, -0.25),
              size: 360,
              alpha: 0.09),
          _SoftGlow(
              color: Color(0xFFA78BFA),
              at: Alignment(-0.4, 0.95),
              size: 400,
              alpha: 0.08),
        ],
      ),
    );
  }
}

class _SoftGlow extends StatelessWidget {
  const _SoftGlow({
    required this.color,
    required this.at,
    required this.size,
    required this.alpha,
  });

  final Color color;
  final Alignment at;
  final double size;
  final double alpha;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: at,
      child: IgnorePointer(
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: RadialGradient(
              colors: [
                color.withValues(alpha: alpha),
                color.withValues(alpha: 0),
              ],
            ),
          ),
        ),
      ),
    );
  }
}