import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 预加载 shader 字节码，必须在 runApp() 之前
  await LiquidGlassWidgets.initialize();

  runApp(
    LiquidGlassWidgets.wrap(
      // 用了 MaterialApp 就必须传这一行，否则玻璃不跟随 ThemeMode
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
      brightness: Brightness.dark,
      scaffoldBackgroundColor: const Color(0xFF07070A),
      colorSchemeSeed: const Color(0xFF38BDF8),
    );

    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: base,
      darkTheme: base,
      themeMode: ThemeMode.dark,
      // 这个包是 Material-free 的，必须补一层透明 Material 当祖先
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
      // 玻璃必须有东西可折射，这里给一张"壁纸"
      background: const _ColorfulBackground(),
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
      body: ListView.separated(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        itemCount: 40,
        separatorBuilder: (_, __) => const SizedBox(height: 10),
        itemBuilder: (_, i) => _SongRow(index: i),
      ),
    );
  }
}

/// 纯黑底上是看不出玻璃的，所以铺三团彩色光斑当背景
class _ColorfulBackground extends StatelessWidget {
  const _ColorfulBackground();

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF0B1220), Color(0xFF111827), Color(0xFF0A0A0F)],
        ),
      ),
      child: const Stack(
        children: [
          _Blob(color: Color(0xFF2563EB), at: Alignment(-0.85, -0.9), size: 340),
          _Blob(color: Color(0xFF22D3EE), at: Alignment(1.0, -0.15), size: 280),
          _Blob(color: Color(0xFF7C3AED), at: Alignment(-0.35, 0.95), size: 320),
        ],
      ),
    );
  }
}

class _Blob extends StatelessWidget {
  const _Blob({required this.color, required this.at, required this.size});

  final Color color;
  final Alignment at;
  final double size;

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
                color.withValues(alpha: 0.55),
                color.withValues(alpha: 0.0),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 列表内容行保持实色卡片 —— 这个包的设计规则：
/// 玻璃只留给导航层，内容卡片用不透明底。
class _SongRow extends StatelessWidget {
  const _SongRow({required this.index});

  final int index;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 56,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '示例歌曲 ${index + 1}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white70, fontSize: 14),
            ),
          ),
          Text(
            index.isEven ? 'FLAC' : '320k',
            style: const TextStyle(color: Colors.white38, fontSize: 12),
          ),
        ],
      ),
    );
  }
}