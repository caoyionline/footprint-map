import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart'
    show DeviceOrientation, SystemChrome, rootBundle;
import 'package:flutter/widgets.dart' show WidgetsBinding;
import 'package:flutter_tencent_map/flutter_tencent_map.dart';
import 'package:gal/gal.dart';
import 'package:path/path.dart' as p;

import '../data/photo_store.dart';
import '../models/visit.dart';
import 'region_bounds.dart';
import 'tile_map_composer.dart';

/// 拍立得风格地图导出：
/// - 城市 / 国家：回归已验证的腾讯地图单屏截图，并按 getScreenCoordinates
///   把分类水滴图标精准投影到截图上（含俄罗斯比例尺极值横版）。
/// - 世界 / 自选区域：天地图官方 WMTS 瓦片按墨卡托严格拼接，
///   彻底摆脱手机一屏装不下的限制。
/// 两条链路共用同一相框、覆盖统计与 Memory Of Life 文案。
class MapExport {
  MapExport({
    required this.controller,
    required this.allVisits,
    required this.tileStyle,
    required this.viewLogicalWidth,
    this.onProgress,
  });

  final TencentMapController controller;
  final List<Visit> allVisits;
  final TileStyle tileStyle;

  /// 地图视图的逻辑点宽度（TencentMap 满宽显示，等于屏幕宽度）。
  /// 与 takeSnapshot 像素宽度相除即得截图倍率，用于把屏幕坐标换算到截图像素。
  final double viewLogicalWidth;
  final void Function(String)? onProgress;

  static final Map<String, ui.Image> _iconCache = {};

  ({int countries, int cities}) get _coverage {
    final nations = <String>{};
    final cities = <String>{};
    for (final v in allVisits) {
      final nation = v.nation.trim();
      final city = v.city.trim();
      if (nation.isNotEmpty) {
        nations.add(nation);
      } else if (v.isOverseas) {
        nations.add('境外');
      } else if (city.isNotEmpty) {
        nations.add('中国');
      }
      if (city.isNotEmpty) cities.add(city);
    }
    return (countries: nations.length, cities: cities.length);
  }

  Future<({File file, bool savedToGallery, bool wide})> exportScope(
    RegionScope scope,
  ) async {
    final wide = scope.wide;
    final aspect = wide ? 3 / 2 : 2 / 3;
    final outW = wide ? 1800.0 : 1200.0;
    final outH = wide ? 1200.0 : 1800.0;
    const pad = 40.0;
    final headerH = wide ? 146.0 : 168.0;
    final footerH = wide ? 108.0 : 126.0;
    final mapW = (outW - pad * 2).round();
    final mapH = (outH - headerH - footerH - pad).round();

    final isWorld = scope.worldCenterLng != null;
    // 世界 360° 经度按真实墨卡托纵横比输出，不人为补淡蓝色上下留白。
    final worldSpanY = isWorld
        ? TileProjection.nyOf(scope.bounds.southwest.latitude) -
            TileProjection.nyOf(scope.bounds.northeast.latitude)
        : 0.0;
    final tileOutH = isWorld ? (mapW * worldSpanY).round() : mapH;

    final ui.Image baseMap;
    if (scope.renderMode == RegionRenderMode.tiles) {
      onProgress?.call('正在准备${tileStyle == TileStyle.satellite ? '卫星' : '矢量'}底图');
      baseMap = await TileMapComposer(style: tileStyle).compose(
        bounds: scope.bounds,
        outW: mapW,
        outH: tileOutH,
        visits: scope.visits,
        worldCenterLng: scope.worldCenterLng,
        centerLng: scope.customCenterLng,
        background: isWorld ? null : const ui.Color(0xFFE8F1F5),
        onProgress: onProgress,
      );
    } else {
      baseMap = await _snapshotMap(scope);
    }

    final framed = await _buildPolaroid(
      baseMap,
      scope.label,
      wide: wide,
      aspect: aspect,
      outW: outW,
      outH: outH,
      pad: pad,
      headerH: headerH,
      footerH: footerH,
      contain: scope.renderMode == RegionRenderMode.screenshot,
      fitCenter: isWorld,
    );
    baseMap.dispose();

    final dir = await PhotoStore().exportDir();
    final fileName = '足迹地图-${scope.label}.png';
    final file = File(p.join(dir.path, fileName));
    await file.writeAsBytes(framed);
    var saved = true;
    try {
      await Gal.putImageBytes(framed, name: '足迹地图-${scope.label}');
    } on GalException {
      saved = false;
    }
    return (file: file, savedToGallery: saved, wide: wide);
  }

  /// 单屏截图链路：相机一次性定位 → 等待渲染 → takeSnapshot → 投影边界与分类图标。
  /// 横屏国家会等待方向与原生 mapView 尺寸都稳定后再定位，并校验截屏宽高比，
  /// 避免首次导出因旋转过渡态导致取景偏小、四边裁切。
  Future<ui.Image> _snapshotMap(RegionScope scope) async {
    final needLandscape = scope.landscapeShot;
    if (needLandscape) onProgress?.call('正在横屏取景');
    try {
      ui.Size live = _logicalSize();
      if (needLandscape) {
        await SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
        live = await _waitForStableLandscape();
      }

      ui.Image? composed;
      for (var attempt = 0; attempt < 3; attempt++) {
        // 横屏单屏截图：让「整屏中心 3:2 裁切区」恰好对应 scope.bounds
        // （含四边约 10% 留白），从而绕开竖屏 minZoom=3 装不下宽国家的限制。
        final screenAspect = live.height > 0 ? live.width / live.height : 1.5;
        final shotBounds = needLandscape
            ? fitAspect(scope.bounds, aspect: screenAspect, margin: 0)
            : scope.bounds;
        onProgress?.call('正在定位取景范围');
        if (scope.extremeZoom) {
          // 极宽国家（俄罗斯）：推到比例尺极值，固定横版，能放下多少算多少。
          final center = LatLng(
            (scope.bounds.southwest.latitude + scope.bounds.northeast.latitude) / 2,
            (scope.bounds.southwest.longitude + scope.bounds.northeast.longitude) / 2,
          );
          await controller.moveCamera(
            CameraUpdate.newLatLngZoom(center, 3.0),
            animated: false,
          );
        } else {
          await controller.moveCamera(
            CameraUpdate.newLatLngBounds(shotBounds, 0.0),
            animated: false,
          );
        }
        // 等待相机移动、瓦片渲染与文字标注开关生效（0.3.1 已验证节拍）。
        await Future<void>.delayed(
          Duration(milliseconds: attempt == 0 ? 1700 : 1000),
        );
        final checked =
            needLandscape ? await _waitForStableLandscape() : _logicalSize();
        if (needLandscape &&
            ((checked.width - live.width).abs() > 1 ||
                (checked.height - live.height).abs() > 1)) {
          // 定位后视图尺寸仍发生漂移：按稳定尺寸重新定位，绝不使用旧视野截图。
          live = checked;
          continue;
        }
        onProgress?.call('正在截取地图底图');
        final bytes = await controller.takeSnapshot();
        if (bytes == null) throw StateError('地图截图失败，请稍后重试');

        final codec = await ui.instantiateImageCodec(bytes);
        final raw = (await codec.getNextFrame()).image;
        final expectedAspect = live.height > 0 ? live.width / live.height : 1.5;
        final actualAspect = raw.height > 0 ? raw.width / raw.height : 1.5;
        if (needLandscape &&
            expectedAspect > 0 &&
            (expectedAspect - actualAspect).abs() / expectedAspect > 0.04) {
          // 原生 mapView 仍停留在旋转过渡尺寸：丢弃该帧并重试。
          raw.dispose();
          continue;
        }

        // getScreenCoordinates 与 takeSnapshot 均基于同一 mapView，
        // 按 截图像素宽 / 当前方向逻辑宽 换算即可精准落点，无需自身墨卡托计算。
        final logicalW = needLandscape ? live.width : viewLogicalWidth;
        final scale = logicalW > 0 ? raw.width / logicalW : raw.width / 390.0;

        final boundaryPts = await _screenPointsForRings(scope.cityBoundary);
        final pts = <ScreenCoordinate>[];
        if (scope.visits.isNotEmpty) {
          pts.addAll(
            await controller.getScreenCoordinates(
              scope.visits
                  .map((v) => LatLng(v.lat, v.lng))
                  .toList(growable: false),
            ),
          );
        }
        final icons = <String, ui.Image>{};
        for (final key in scope.visits.map((v) => v.placeCategory.key).toSet()) {
          icons[key] = await _loadIcon(key);
        }

        final recorder = ui.PictureRecorder();
        final canvas = ui.Canvas(recorder);
        canvas.drawImage(raw, ui.Offset.zero, ui.Paint());
        _drawCityBoundary(canvas, boundaryPts, scale);
        _drawIcons(canvas, scope.visits, pts, icons, scale);
        final picture = recorder.endRecording();
        composed = await picture.toImage(raw.width, raw.height);
        raw.dispose();
        break;
      }
      if (composed == null) {
        throw StateError('横屏取景未稳定，请稍后重试');
      }
      return composed;
    } finally {
      if (needLandscape) {
        await SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.portraitUp,
        ]);
        // 恢复竖屏是收尾动作，即使设备旋转未完成也不覆盖原始错误。
        for (var i = 0; i < 20; i++) {
          final s = _logicalSize();
          if (s.width <= s.height) break;
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }
    }
  }

  ui.Size _logicalSize() {
    final view = WidgetsBinding.instance.platformDispatcher.views.first;
    return view.physicalSize / view.devicePixelRatio;
  }

  /// 等待系统旋转与 mapView 布局都稳定：横屏逻辑尺寸连续 4 次采样无变化才返回。
  Future<ui.Size> _waitForStableLandscape() async {
    ui.Size? last;
    var stable = 0;
    for (var i = 0; i < 60; i++) {
      final s = _logicalSize();
      if (s.width > s.height && s.height > 0) {
        if (last != null &&
            (s.width - last.width).abs() < 0.5 &&
            (s.height - last.height).abs() < 0.5) {
          stable++;
          if (stable >= 4) {
            await Future<void>.delayed(const Duration(milliseconds: 200));
            return _logicalSize();
          }
        } else {
          stable = 0;
        }
        last = s;
      } else {
        last = null;
        stable = 0;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    throw StateError('横屏取景未生效，请允许自动旋转后重试');
  }

  Future<List<List<ScreenCoordinate>>> _screenPointsForRings(
    List<List<LatLng>> rings,
  ) async {
    if (rings.isEmpty) return const [];
    final out = <List<ScreenCoordinate>>[];
    for (final ring in rings) {
      final pts = <ScreenCoordinate>[];
      for (var i = 0; i < ring.length; i += 150) {
        final end = i + 150 < ring.length ? i + 150 : ring.length;
        pts.addAll(await controller.getScreenCoordinates(ring.sublist(i, end)));
      }
      if (pts.length >= 3) out.add(pts);
    }
    return out;
  }

  /// 在导出图上叠加城市行政边界：极淡深色描边 + 暖金色细虚线（仅境内城市有轮廓）。
  /// 虚线相位按整条轮廓累计长度计算，跨相邻线段连续，不会在顶点处重置成实线。
  void _drawCityBoundary(
    ui.Canvas canvas,
    List<List<ScreenCoordinate>> rings,
    double scale,
  ) {
    if (rings.isEmpty) return;
    final halo = ui.Paint()
      ..color = const ui.Color(0x7A3A2F1A)
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 3.4 * scale
      ..strokeCap = ui.StrokeCap.round
      ..strokeJoin = ui.StrokeJoin.round;
    final line = ui.Paint()
      ..color = const ui.Color(0xFFD4A441)
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 1.6 * scale
      ..strokeCap = ui.StrokeCap.round
      ..strokeJoin = ui.StrokeJoin.round;
    final dash = 8.0 * scale;
    final gap = 6.0 * scale;
    final period = dash + gap;
    for (final ring in rings) {
      final offsetPts = <ui.Offset>[
        for (final pt in ring) ui.Offset(pt.x * scale, pt.y * scale),
        ui.Offset(ring.first.x * scale, ring.first.y * scale),
      ];
      var travelled = 0.0;
      for (var i = 0; i + 1 < offsetPts.length; i++) {
        final a = offsetPts[i];
        final b = offsetPts[i + 1];
        final dx = b.dx - a.dx;
        final dy = b.dy - a.dy;
        final len = math.sqrt(dx * dx + dy * dy);
        if (len < 0.001) continue;
        var t = 0.0;
        while (t < len) {
          final phase = (travelled + t) % period;
          if (phase < dash) {
            final seg = math.min(dash - phase, len - t);
            if (seg < 1e-6) {
              t = len;
              continue;
            }
            final p0 = ui.Offset(
              a.dx + dx * (t / len),
              a.dy + dy * (t / len),
            );
            final p1 = ui.Offset(
              a.dx + dx * ((t + seg) / len),
              a.dy + dy * ((t + seg) / len),
            );
            canvas.drawLine(p0, p1, halo);
            canvas.drawLine(p0, p1, line);
            t += seg;
          } else {
            final skip = math.min(period - phase, len - t);
            t = skip < 1e-6 ? len : t + skip;
          }
        }
        travelled += len;
      }
    }
  }

  void _drawIcons(
    ui.Canvas canvas,
    List<Visit> visits,
    List<ScreenCoordinate> pts,
    Map<String, ui.Image> icons,
    double scale,
  ) {
    // 图标在屏幕逻辑上约 28pt；位置与尺寸共用同一换算倍率，避免错位。
    final size = (28.0 * scale).clamp(28.0, 90.0).toDouble();
    final posScale = size / 28.0;
    final halo = ui.Paint()..color = const ui.Color(0xFFFFFFFF);
    for (var i = 0; i < visits.length && i < pts.length; i++) {
      final icon = icons[visits[i].placeCategory.key];
      if (icon == null) continue;
      final px = pts[i].x * posScale;
      final py = pts[i].y * posScale;
      final anchorY = py - size * 0.94;
      canvas.drawCircle(
        ui.Offset(px, anchorY + size * 0.42),
        size * 0.43,
        halo,
      );
      canvas.drawImageRect(
        icon,
        ui.Rect.fromLTWH(0, 0, icon.width.toDouble(), icon.height.toDouble()),
        ui.Rect.fromLTWH(px - size / 2.0, anchorY, size, size),
        ui.Paint()..filterQuality = ui.FilterQuality.high,
      );
    }
  }

  static Future<ui.Image> _loadIcon(String key) async {
    final cached = _iconCache[key];
    if (cached != null) return cached;
    final data = await rootBundle.load('assets/markers/marker_$key.png');
    final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    _iconCache[key] = frame.image;
    return frame.image;
  }

  Future<Uint8List> _buildPolaroid(
    ui.Image map,
    String label, {
    required bool wide,
    required double aspect,
    required double outW,
    required double outH,
    required double pad,
    required double headerH,
    required double footerH,
    required bool contain,
    bool fitCenter = false,
  }) async {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);

    final paper = ui.Paint()..color = const ui.Color(0xFFFDFBF6);
    canvas.drawRect(ui.Rect.fromLTWH(0, 0, outW, outH), paper);

    final cov = _coverage;
    final titlePainter = ui.ParagraphBuilder(
      ui.ParagraphStyle(
        textAlign: ui.TextAlign.center,
        fontSize: wide ? 50 : 44,
        fontWeight: ui.FontWeight.w700,
      ),
    )..pushStyle(ui.TextStyle(color: ui.Color(0xFF222222)));
    titlePainter.addText('足迹地图 · $label');
    canvas.drawParagraph(
      titlePainter.build()..layout(ui.ParagraphConstraints(width: outW)),
      ui.Offset(0, 28),
    );

    final subPainter = ui.ParagraphBuilder(
      ui.ParagraphStyle(textAlign: ui.TextAlign.center, fontSize: 34),
    )..pushStyle(ui.TextStyle(color: ui.Color(0xFFE53935)));
    subPainter.addText('覆盖 ${cov.countries} 个国家 · ${cov.cities} 座城市');
    canvas.drawParagraph(
      subPainter.build()..layout(ui.ParagraphConstraints(width: outW)),
      ui.Offset(0, wide ? 88 : 94),
    );

    final mapRect = ui.Rect.fromLTWH(
      pad,
      headerH,
      outW - pad * 2,
      outH - headerH - footerH - pad,
    );
    final ui.Rect srcRect;
    final ui.Rect drawRect;
    if (contain) {
      // 单屏截图按目标比例从中心裁出最大矩形，再 contain 居中，不裁掉边缘标记。
      srcRect = _centerAspectRect(
        map.width.toDouble(),
        map.height.toDouble(),
        aspect,
      );
      final fitScale = math.min(
        mapRect.width / srcRect.width,
        mapRect.height / srcRect.height,
      );
      final drawW = srcRect.width * fitScale;
      final drawH = srcRect.height * fitScale;
      drawRect = ui.Rect.fromLTWH(
        mapRect.left + (mapRect.width - drawW) / 2,
        mapRect.top + (mapRect.height - drawH) / 2,
        drawW,
        drawH,
      );
    } else {
      srcRect = ui.Rect.fromLTWH(
        0,
        0,
        map.width.toDouble(),
        map.height.toDouble(),
      );
      if (fitCenter) {
        // 世界地图按真实比例居中置于相框暖白底，不拉伸、不补淡蓝色块。
        final fitScale = math.min(
          mapRect.width / srcRect.width,
          mapRect.height / srcRect.height,
        );
        final drawW = srcRect.width * fitScale;
        final drawH = srcRect.height * fitScale;
        drawRect = ui.Rect.fromLTWH(
          mapRect.left + (mapRect.width - drawW) / 2,
          mapRect.top + (mapRect.height - drawH) / 2,
          drawW,
          drawH,
        );
      } else {
        drawRect = mapRect;
      }
    }
    canvas.drawImageRect(
      map,
      srcRect,
      drawRect,
      ui.Paint()..filterQuality = ui.FilterQuality.high,
    );

    final border = ui.Paint()
      ..color = const ui.Color(0xFFDDD6C8)
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawRect(drawRect, border);

    final footPainter = ui.ParagraphBuilder(
      ui.ParagraphStyle(textAlign: ui.TextAlign.center, fontSize: 28),
    )..pushStyle(ui.TextStyle(color: ui.Color(0xFF8D8577)));
    footPainter.addText('Memory Of Life · ${DateTime.now().toString().substring(0, 10)}');
    canvas.drawParagraph(
      footPainter.build()..layout(ui.ParagraphConstraints(width: outW)),
      ui.Offset(0, outH - footerH + (wide ? 32 : 44)),
    );

    final picture = recorder.endRecording();
    final image = await picture.toImage(outW.toInt(), outH.toInt());
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    if (byteData == null) throw StateError('合成图片失败');
    return byteData.buffer.asUint8List();
  }

  /// 在源图正中裁出指定宽高比的最大矩形。
  ui.Rect _centerAspectRect(double sw, double sh, double aspect) {
    if (sw / sh > aspect) {
      final cw = sh * aspect;
      return ui.Rect.fromLTWH((sw - cw) / 2, 0, cw, sh);
    }
    final ch = sw / aspect;
    return ui.Rect.fromLTWH(0, (sh - ch) / 2, sw, ch);
  }
}
