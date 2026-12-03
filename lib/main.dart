import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await LiquidGlassWidgets.initialize();

  runApp(
    LiquidGlassWidgets.wrap(
      brightnessResolver: Theme.maybeBrightnessOf,
      child: const GlassMusicApp(),
    ),
  );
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
      body: IndexedStack(
        index: _index,
        children: const [
          _SearchPage(),
          _PlaceholderPage(title: '下载', icon: CupertinoIcons.arrow_down_circle),
          _PlaceholderPage(title: '文件', icon: CupertinoIcons.folder),
          _PlaceholderPage(title: '设置', icon: CupertinoIcons.settings),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 搜索页
// ---------------------------------------------------------------------------

class _SearchPage extends StatefulWidget {
  const _SearchPage();

  @override
  State<_SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<_SearchPage> {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  bool _hasText = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(() {
      final has = _controller.text.trim().isNotEmpty;
      if (has != _hasText) setState(() => _hasText = has);
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 关键修正：自己取状态栏高度，避免内容钻到状态栏底下
    final topInset = MediaQuery.paddingOf(context).top;

    return Column(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(16, topInset + 12, 16, 12),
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
                onClear: () {
                  _controller.clear();
                  _focus.requestFocus();
                },
              ),
            ],
          ),
        ),
        Expanded(
          child: _hasText
              ? ListView.separated(
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 120),
                  itemCount: 24,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (_, i) => _SongRow(index: i),
                )
              : const _EmptyHint(),
        ),
      ],
    );
  }
}

/// 搜索输入框：白底 + 极淡描边 + 柔和投影
class _SearchField extends StatelessWidget {
  const _SearchField({
    required this.controller,
    required this.focusNode,
    required this.showClear,
    required this.onClear,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool showClear;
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
            color: Color(0x0D000000),
            blurRadius: 20,
            offset: Offset(0, 6),
          ),
        ],
      ),
      child: Row(
        children: [
          const SizedBox(width: 14),
          const Icon(CupertinoIcons.search, size: 18, color: Color(0xFF9AA0A8)),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: controller,
              focusNode: focusNode,
              textInputAction: TextInputAction.search,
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
                padding: EdgeInsets.symmetric(horizontal: 12),
                child: Icon(
                  CupertinoIcons.clear_circled_solid,
                  size: 17,
                  color: Color(0xFFC2C7CF),
                ),
              ),
            )
          else
            const SizedBox(width: 12),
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
                    offset: Offset(0, 8),
                  ),
                ],
              ),
              child: const Icon(
                CupertinoIcons.music_note_list,
                size: 26,
                color: Color(0xFFB4BAC3),
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              '输入关键词开始搜索',
              style: TextStyle(fontSize: 13, color: Color(0xFF9AA0A8)),
            ),
          ],
        ),
      ),
    );
  }
}

/// 结果行：白卡片，标题深色，音质灰色
class _SongRow extends StatelessWidget {
  const _SongRow({required this.index});

  final int index;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 60,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0x0F000000)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '示例歌曲 ${index + 1}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                    color: Color(0xFF11151B),
                  ),
                ),
                const SizedBox(height: 3),
                const Text(
                  '示例歌手 · 示例专辑',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: Color(0xFF9AA0A8)),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: const Color(0xFFF2F4F8),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              index.isEven ? 'FLAC' : '320K',
              style: const TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.3,
                color: Color(0xFF6E7580),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 其它 tab 的占位页
// ---------------------------------------------------------------------------

class _PlaceholderPage extends StatelessWidget {
  const _PlaceholderPage({required this.title, required this.icon});

  final String title;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final topInset = MediaQuery.paddingOf(context).top;

    return Padding(
      padding: EdgeInsets.fromLTRB(16, topInset + 12, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 4),
            child: Text(
              title,
              style: const TextStyle(
                fontSize: 30,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.6,
                color: Color(0xFF0E1116),
              ),
            ),
          ),
          Expanded(
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 34, color: const Color(0xFFC8CDD5)),
                  const SizedBox(height: 12),
                  const Text(
                    '还没有内容',
                    style: TextStyle(fontSize: 13, color: Color(0xFF9AA0A8)),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 100),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 浅色背景：近白底 + 极淡色晕（纯白会让玻璃完全看不见）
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
          _SoftGlow(color: Color(0xFF6D8FFF), at: Alignment(-0.9, -0.85), size: 420, alpha: 0.10),
          _SoftGlow(color: Color(0xFF4DD0E1), at: Alignment(1.05, -0.25), size: 360, alpha: 0.09),
          _SoftGlow(color: Color(0xFFA78BFA), at: Alignment(-0.4, 0.95), size: 400, alpha: 0.08),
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