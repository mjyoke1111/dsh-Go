// Pure-Canvas DSH Feather activity indicator (replaces the upstream whale-tail
// sprite sheets while preserving the public `WhaleTail` / `WhaleSprites` API).

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../shell/brand_glyph.g.dart';

/// DeepSeek 官方蓝。浅色玻璃上约 3.9–4.3:1(图形的 3:1 线以上)。
const deepSeekBlue = Color(0xFF4D6BFE);

/// 深色模式的提亮版:同色相,OKLCH(0.70, 0.15, 270),在深色页面和玻璃
/// (#14171E–#343944)上 4.2–6:1。只给图形用,文字仍用 onSurface。
const deepSeekBlueDark = Color(0xFF7A98FB);

/// 按亮度取指示器的默认颜色。
Color whaleColorFor(Brightness brightness) => brightness == Brightness.dark ? deepSeekBlueDark : deepSeekBlue;

/// 一档动画周期元数据:[frames] 帧,每帧 [frameMs] 毫秒(0 = 静止)。
class WhaleSheet {
  const WhaleSheet(this.image, this.frames, this.frameMs);
  final ui.Image? image;
  final int frames;
  final int frameMs;

  Duration get loop => Duration(milliseconds: frames * frameMs);
}

/// 四档矢量动画周期 + 共同的逻辑画幅比例。
class WhaleAtlas {
  const WhaleAtlas({required this.frameWidth, required this.frameHeight, required this.columns, required this.levels});

  final int frameWidth;
  final int frameHeight;
  final int columns;
  final Map<int, WhaleSheet> levels;

  double get aspect => frameWidth / frameHeight;

  WhaleSheet sheet(int level) => levels[level.clamp(1, 4)] ?? levels[1]!;

  /// 第 [frame] 帧在逻辑网格里的位置(保留公开接口兼容)。
  Rect frameRect(int frame) {
    final row = frame ~/ columns;
    final col = frame % columns;
    return Rect.fromLTWH(
      (col * frameWidth).toDouble(),
      (row * frameHeight).toDouble(),
      frameWidth.toDouble(),
      frameHeight.toDouble(),
    );
  }
}

/// 矢量羽毛指示器的轻量元数据缓存(无需加载任何位图资源)。
abstract final class WhaleSprites {
  static const manifest = 'assets/whale/whale.json';

  /// 指示器逻辑宽高比(5:4)。
  static const aspect = 120 / 96;

  static const _vectorAtlas = WhaleAtlas(
    frameWidth: 120,
    frameHeight: 96,
    columns: 6,
    levels: {
      1: WhaleSheet(null, 1, 0),
      2: WhaleSheet(null, 24, 50),
      3: WhaleSheet(null, 24, 42),
      4: WhaleSheet(null, 24, 34),
    },
  );

  static WhaleAtlas? _atlas;
  static Future<WhaleAtlas>? _loading;

  /// 已经加载好的;还没有为 null。
  static WhaleAtlas? get cached => _atlas;

  /// 就地返回纯矢量动画元数据(不触碰磁盘或 AssetBundle)。
  static Future<WhaleAtlas> load([AssetBundle? bundle]) =>
      _loading ??= Future<WhaleAtlas>.value(_atlas = _vectorAtlas);

  /// 测试用:回到还没加载的样子。
  @visibleForTesting
  static void reset() {
    _atlas = null;
    _loading = null;
  }
}

/// 活动指示器(纯 Canvas DSH Feather 矢量羽毛)。运行中一刻不停,只是律动档位和快慢在变:
///
/// | [level] | 什么时候 | 律动档位 | 速度 |
/// |---|---|---|---|
/// | 0 | 等你确认 / 回答 | 第 2 档 | 0.3× |
/// | 1 | 在跑工具、等首字(没有字在流) | 第 2 档 | 0.5× |
/// | 2 | 慢慢吐字 | 第 2 档 | 1× |
/// | 3 | 正常速度 | 第 3 档 | 1× |
/// | 4 | 飞快 | 第 4 档 | 1× |
///
/// - 速度不跳:每一帧朝目标速度缓过去(时间常数约 0.35 秒)。
/// - 档位不硬切:新旧两档同时继续律动,交叉淡变 [_blend]。
/// - [still] 时(空状态的品牌图形)画静止羽毛,没有计时器;系统关闭动画时也是。
class WhaleTail extends StatefulWidget {
  const WhaleTail({super.key, this.level = 1, required this.color, this.height = 20, this.still = false});

  final int level;
  final Color color;

  /// 画幅高度;宽度按 [WhaleSprites.aspect] (5:4)。
  final double height;

  /// 不动:静止羽毛,没有计时器。
  final bool still;

  @override
  State<WhaleTail> createState() => WhaleTailState();
}

class WhaleTailState extends State<WhaleTail> with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_onTick);
  final _repaint = ValueNotifier<int>(0);
  final WhaleAtlas _atlas = WhaleSprites._vectorAtlas;
  bool _reduced = false;

  /// 交叉淡变的时长。
  static const _blend = Duration(milliseconds: 320);

  /// 速度追向目标的时间常数(秒)。
  static const _ease = 0.35;

  /// 正在律动的那一档([_from] 是淡出中的上一档,淡完为 null)。
  int _form = 2;
  int? _from;
  double _mix = 1;

  /// 每一档各自的进度(帧,含小数):淡变时两档都在走。
  final _phase = <int, double>{};

  double _rate = 0;
  Duration _last = Duration.zero;

  static int formOf(int level) => level <= 2 ? 2 : level.clamp(2, 4);

  static double rateOf(int level) => switch (level) {
    <= 0 => 0.3,
    1 => 0.5,
    _ => 1.0,
  };

  @override
  void initState() {
    super.initState();
    _form = formOf(widget.level);
    _rate = rateOf(widget.level);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    _sync();
  }

  @override
  void didUpdateWidget(WhaleTail oldWidget) {
    super.didUpdateWidget(oldWidget);
    final form = formOf(widget.level);
    if (form != _form) {
      // Mid-blend: the fading one goes, the shown one becomes the old one.
      _from = _form;
      _form = form;
      _mix = 0;
    }
    _sync();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _repaint.dispose();
    super.dispose();
  }

  bool get _moving => !widget.still && !_reduced;

  /// 正在律动的那一档;静止时为 1(静止态)。
  @visibleForTesting
  int get shownForm => _moving ? _form : 1;

  /// 当前速度倍数(朝 [WhaleTail.level] 的目标缓过去)。
  @visibleForTesting
  double get rate => _rate;

  /// 当前这一档走到第几帧(取整)。
  @visibleForTesting
  int get frame => (_phase[_form] ?? 0).floor();

  /// Ticks whenever it moves.
  void _sync() {
    final moving = _moving;
    if (moving && !_ticker.isActive) {
      _last = Duration.zero;
      _ticker.start();
    } else if (!moving && _ticker.isActive) {
      _ticker.stop();
      _repaint.value++;
    }
  }

  void _onTick(Duration elapsed) {
    final dt = (elapsed - _last).inMicroseconds / 1e6;
    _last = elapsed;
    if (dt <= 0) return;
    final target = rateOf(widget.level);
    _rate += (target - _rate) * (1 - math.exp(-dt / _ease));
    for (final form in [_form, ?_from]) {
      final sheet = _atlas.sheet(form);
      if (sheet.frameMs <= 0) continue;
      final step = dt * 1000 / sheet.frameMs * _rate;
      _phase[form] = ((_phase[form] ?? 0) + step) % sheet.frames;
    }
    if (_from != null) {
      _mix += dt * 1e6 / _blend.inMicroseconds;
      if (_mix >= 1) {
        _mix = 1;
        _phase.remove(_from);
        _from = null;
      }
    }
    _repaint.value++;
  }

  @override
  Widget build(BuildContext context) {
    final size = Size(widget.height * WhaleSprites.aspect, widget.height);
    return ExcludeSemantics(
      child: SizedBox.fromSize(
        size: size,
        child: CustomPaint(
          painter: _FeatherActivityPainter(atlas: _atlas, state: this, repaint: _repaint, color: widget.color),
        ),
      ),
    );
  }

  /// (档, 进度, 权重):淡变时两档,其余一档;静止时是静止态。
  List<(int, double, double)> _layers() {
    if (!_moving) return const [(1, 0, 1)];
    return [
      if (_from case final from?) (from, _phase[from] ?? 0, 1 - _mix),
      (_form, _phase[_form] ?? 0, _from == null ? 1 : _mix),
    ];
  }
}

class _FeatherActivityPainter extends CustomPainter {
  _FeatherActivityPainter({
    required this.atlas,
    required this.state,
    required Listenable repaint,
    required this.color,
  }) : super(repaint: repaint);

  final WhaleAtlas atlas;
  final WhaleTailState state;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final box = BrandGlyph.box;
    final scale = (size.height * 0.86) / box.height;
    final cx = size.width / 2;
    final cy = size.height / 2;
    final gx = BrandGlyph.centroid.dx;
    final gy = BrandGlyph.centroid.dy;

    for (final (form, phase, weight) in state._layers()) {
      if (weight <= 0) continue;
      final frames = atlas.sheet(form).frames;
      final theta = frames > 1 ? (phase / frames) * math.pi * 2 : 0.0;

      // Pure-Canvas harmonic feather motion tuned per speed form (1=still, 2=calm, 3=brisk, 4=burst).
      final (dx, dy, angle, pulse, trail) = switch (form) {
        1 => (0.0, 0.0, 0.0, 1.0, 0.0),
        2 => (
          0.0,
          math.sin(theta) * size.height * 0.06,
          math.sin(theta - 0.6) * 0.11,
          1.0 + 0.04 * math.cos(theta),
          0.0,
        ),
        3 => (
          math.cos(theta) * size.width * 0.04,
          math.sin(theta) * size.height * 0.09,
          math.sin(theta - 0.5) * 0.19,
          1.0 + 0.08 * math.cos(theta * 2),
          0.25,
        ),
        _ => (
          math.cos(theta) * size.width * 0.06,
          math.sin(theta) * size.height * 0.11,
          math.sin(theta - 0.4) * 0.25,
          1.0 + 0.14 * math.sin(theta * 2),
          0.55,
        ),
      };

      final alpha = (color.a * weight).clamp(0.0, 1.0);
      final bodyPaint = Paint()..color = color.withValues(alpha: alpha);
      final sparkPaint = Paint()..color = color.withValues(alpha: (alpha * (0.72 + 0.28 * pulse)).clamp(0.0, 1.0));

      canvas
        ..save()
        ..translate(cx + dx, cy + dy)
        ..rotate(angle)
        ..scale(scale)
        ..translate(-gx, -gy)
        ..drawPath(BrandGlyph.body, bodyPaint);

      // Gently pulsing ink-drop spark
      canvas
        ..save()
        ..translate(77.2, 72.0)
        ..scale(pulse)
        ..translate(-77.2, -72.0)
        ..drawPath(BrandGlyph.bubble, sparkPaint)
        ..restore();

      // Subtle motion wake arc on faster forms (3 & 4)
      if (trail > 0) {
        final wake = Path()
          ..moveTo(22, 66)
          ..cubicTo(19, 58, 21, 48, 27, 41);
        canvas.drawPath(
          wake,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeCap = StrokeCap.round
            ..strokeWidth = 2.6
            ..color = color.withValues(alpha: (alpha * trail * (0.5 + 0.5 * math.sin(theta))).clamp(0.0, 1.0)),
        );
      }

      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_FeatherActivityPainter old) => old.atlas != atlas || old.state != state || old.color != color;
}
