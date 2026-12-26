import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_tencent_map/flutter_tencent_map.dart';

import '../models/visit.dart';
import '../services/region_bounds.dart';
import '../services/tile_map_composer.dart';

/// 自选区域导出：先展示完整世界总览（可双指缩放、单指拖框），
/// 底图由天地图官方全球瓦片拼接，框选坐标由同一投影精确反算。
class RegionSelectPage extends StatefulWidget {
  const RegionSelectPage({
    super.key,
    required this.visits,
    required this.tileStyle,
  });

  final List<Visit> visits;
  final TileStyle tileStyle;

  @override
  State<RegionSelectPage> createState() => _RegionSelectPageState();
}

class _RegionSelectPageState extends State<RegionSelectPage> {
  static const double _worldCenterLng = 150.0;
  static const double _northLat = 78.0;
  static const double _southLat = -78.0;
  static const int _imgW = 900;
  static const int _imgH = 645;

  ui.Image? _world;
  TileProjection? _projection;
  String? _error;
  String _progress = '正在准备世界地图';
  double _scale = 1.0;
  Offset _offset = Offset.zero;
  double _baseScale = 1.0;
  Offset? _start;
  Offset? _end;

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  Future<void> _prepare() async {
    try {
      final r = await TileMapComposer(style: widget.tileStyle)
          .composeWithProjection(
        bounds: makeBounds(_southLat, -180, _northLat, 180),
        outW: _imgW,
        outH: _imgH,
        visits: widget.visits,
        worldCenterLng: _worldCenterLng,
        onProgress: (s) {
          if (mounted) setState(() => _progress = s);
        },
      );
      if (!mounted) {
        r.image.dispose();
        return;
      }
      setState(() {
        _world = r.image;
        _projection = r.projection;
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  void dispose() {
    _world?.dispose();
    super.dispose();
  }

  Rect _displayRect(Size size) {
    final img = _world;
    if (img == null) return Offset.zero & size;
    final br = ui.Rect.fromLTWH(0, 0, size.width, size.height);
    final s = math.min(size.width / img.width, size.height / img.height);
    final w = img.width * s;
    final h = img.height * s;
    final bx = br.left + (br.width - w) / 2;
    final by = br.top + (br.height - h) / 2;
    final cx = br.center.dx;
    final cy = br.center.dy;
    final left = cx + (bx - cx) * _scale + _offset.dx;
    final top = cy + (by - cy) * _scale + _offset.dy;
    return ui.Rect.fromLTWH(left, top, w * _scale, h * _scale);
  }

  Offset _toUv(Offset point, Size size) {
    final r = _displayRect(size);
    return Offset(
      ((point.dx - r.left) / r.width).clamp(0.0, 1.0).toDouble(),
      ((point.dy - r.top) / r.height).clamp(0.0, 1.0).toDouble(),
    );
  }

  void _onScaleStart(ScaleStartDetails d, Size size) {
    _baseScale = _scale;
    if (d.pointerCount == 1) {
      final uv = _toUv(d.localFocalPoint, size);
      _start = uv;
      _end = uv;
    }
  }

  void _onScaleUpdate(ScaleUpdateDetails d, Size size) {
    if (d.pointerCount >= 2) {
      setState(() {
        _scale = (_baseScale * d.scale).clamp(1.0, 8.0).toDouble();
        _offset = _offset + d.focalPointDelta;
      });
    } else if (_start != null) {
      setState(() => _end = _toUv(d.localFocalPoint, size));
    }
  }

  void _finish(Size size) {
    final a = _start;
    final b = _end;
    final proj = _projection;
    if (a == null || b == null || proj == null || (a - b).distance < 0.04) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请先在地图上拖出一个导出区域')),
      );
      return;
    }
    Offset imagePt(Offset uv) => Offset(uv.dx * _imgW, uv.dy * _imgH);
    // 纬度由同一墨卡托投影精确反算；经度直接用总览图的展开坐标
    // （中心 150°E、左 -30°、右 330°），跨 ±180° 日界线不折返、不退化为全球。
    final p0 = proj.unproject(imagePt(a));
    final p1 = proj.unproject(imagePt(b));
    final leftLng = _worldCenterLng - 180.0 + a.dx * 360.0;
    final rightLng = _worldCenterLng - 180.0 + b.dx * 360.0;
    final west = math.min(leftLng, rightLng);
    final east = math.max(leftLng, rightLng);
    final selected = makeBounds(
      math.min(p0.latitude, p1.latitude),
      west,
      math.max(p0.latitude, p1.latitude),
      east,
    );
    Navigator.of(context).pop<CustomRegionSelection>(
      (bounds: selected, centerLng: (west + east) / 2.0),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('选择导出区域')),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final size = Size(constraints.maxWidth, constraints.maxHeight);
          final rect = _displayRect(size);
          final startPx = _start == null
              ? null
              : Offset(
                  rect.left + _start!.dx * rect.width,
                  rect.top + _start!.dy * rect.height,
                );
          final endPx = _end == null
              ? null
              : Offset(
                  rect.left + _end!.dx * rect.width,
                  rect.top + _end!.dy * rect.height,
                );
          return Stack(
            children: [
              if (_world == null && _error == null)
                Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const CircularProgressIndicator(),
                      const SizedBox(height: 14),
                      Text(_progress, style: const TextStyle(fontSize: 14)),
                    ],
                  ),
                ),
              if (_error != null)
                Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text('世界底图准备失败：$_error'),
                  ),
                ),
              if (_world != null)
                Positioned.fill(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onScaleStart: (d) => _onScaleStart(d, size),
                    onScaleUpdate: (d) => _onScaleUpdate(d, size),
                    child: CustomPaint(
                      painter: _WorldSelectPainter(
                        image: _world!,
                        rect: rect,
                        start: startPx,
                        end: endPx,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    ),
                  ),
                ),
              Positioned(
                left: 16,
                top: 16,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surface,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Text(
                    '单指拖动画框 · 双指缩放查看世界',
                    style: TextStyle(fontSize: 13),
                  ),
                ),
              ),
              Positioned(
                left: 16,
                right: 16,
                bottom: 24,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('取消'),
                    ),
                    const SizedBox(width: 12),
                    FilledButton(
                      onPressed: _world == null ? null : () => _finish(size),
                      child: const Text('完成框选'),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _WorldSelectPainter extends CustomPainter {
  _WorldSelectPainter({
    required this.image,
    required this.rect,
    required this.start,
    required this.end,
    required this.color,
  });

  final ui.Image image;
  final Rect rect;
  final Offset? start;
  final Offset? end;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFFDCE8EE),
    );
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      rect,
      Paint(),
    );
    canvas.drawRect(rect, Paint()..style = PaintingStyle.stroke..strokeWidth = 1);
    if (start == null || end == null) return;
    final box = Rect.fromPoints(start!, end!);
    canvas.drawRect(
      box,
      Paint()..color = color.withOpacity(0.14)..style = PaintingStyle.fill,
    );
    canvas.drawRect(
      box,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
    for (final c in [
      box.topLeft,
      box.topRight,
      box.bottomLeft,
      box.bottomRight,
    ]) {
      canvas.drawCircle(c, 5, Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(covariant _WorldSelectPainter old) =>
      old.rect != rect || old.start != start || old.end != end;
}
