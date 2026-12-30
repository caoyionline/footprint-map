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

  /// 按给定足迹列表去重统计国家与城市；沿用主页统计口径。
  ({int countries, int cities}) _coverageOf(List<Visit> visits) {
    final nations = <String>{};
    final cities = <String>{};
    for (final v in visits) {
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
      scope,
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
  /// 保持 0.3.5 已验证节拍，不做额外稳定等待或截图宽高比重试。
  Future<ui.Image> _snapshotMap(RegionScope scope) async {
    final needLandscape = scope.landscapeShot;
    if (needLandscape) onProgress?.call('正在横屏取景');
    try {
      if (needLandscape) {
        await SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
        await _waitForLandscape();
      }
      final live = _logicalSize();
      onProgress?.call('正在定位取景范围');
      final center = LatLng(
        (scope.bounds.southwest.latitude + scope.bounds.northeast.latitude) / 2,
        (scope.bounds.southwest.longitude + scope.bounds.northeast.longitude) / 2,
      );
      // 严格禁止用户手势旋转/倾斜带进导出图：先把朝向与俯仰归零。
      await controller.moveCamera(
        CameraUpdate.newCameraPosition(
          CameraPosition(target: center, zoom: 3, bearing: 0, tilt: 0),
        ),
        animated: false,
      );
      await Future<void>.delayed(const Duration(milliseconds: 250));
      if (scope.extremeZoom) {
        // 极宽国家（俄罗斯）：推到比例尺极值，固定横版，能放下多少算多少。
        await controller.moveCamera(
          CameraUpdate.newLatLngZoom(center, 3.0),
          animated: false,
        );
      } else {
        // 让 scope.bounds 精确铺满最终相框的中心裁切区（3:2 或 2:3）。
        final targetAspect = scope.wide ? 3 / 2 : 2 / 3;
        final safe = _centerAspectRect(live.width, live.height, targetAspect);
        await _fitBoundsToCrop(scope.bounds, center, safe);
      }
      // 等待相机移动、瓦片渲染与文字标注开关生效。
      await Future<void>.delayed(const Duration(milliseconds: 1700));
      onProgress?.call('正在截取地图底图');
      final bytes = await controller.takeSnapshot();
      if (bytes == null) throw StateError('地图截图失败，请稍后重试');

      final codec = await ui.instantiateImageCodec(bytes);
      final raw = (await codec.getNextFrame()).image;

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
      _drawCityBoundary(
        canvas,
        boundaryPts,
        scale,
        ui.Size(raw.width.toDouble(), raw.height.toDouble()),
      );
      _drawIcons(canvas, scope.visits, pts, icons, scale);
      final picture = recorder.endRecording();
      final composed = await picture.toImage(raw.width, raw.height);
      raw.dispose();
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

  /// 返回目标范围四角在当前地图视图上的屏幕包围盒（逻辑点）。
  Future<ui.Rect?> _boundsScreenRect(LatLngBounds bounds) async {
    final sw = bounds.southwest;
    final ne = bounds.northeast;
    final pts = await controller.getScreenCoordinates(<LatLng>[
      sw,
      LatLng(sw.latitude, ne.longitude),
      ne,
      LatLng(ne.latitude, sw.longitude),
    ]);
    if (pts.length != 4) return null;
    for (final pt in pts) {
      if (!pt.x.isFinite || !pt.y.isFinite) return null;
    }
    var left = pts[0].x;
    var right = pts[0].x;
    var top = pts[0].y;
    var bottom = pts[0].y;
    for (final pt in pts) {
      left = math.min(left, pt.x);
      right = math.max(right, pt.x);
      top = math.min(top, pt.y);
      bottom = math.max(bottom, pt.y);
    }
    return ui.Rect.fromLTRB(left, top, right, bottom);
  }

  /// 用实测屏幕坐标 + 解析缩放把 [bounds] 精确铺满最终裁切区 [safe]（中心即 [center]）。
  ///
  /// 不依赖原生 newLatLngBounds/setRegion:edgePadding:：iOS 插件用「线性经纬度跨度」
  /// 拟合范围，在高纬度国家（如新西兰约 -40°）与墨卡托投影偏差明显，会出现
  /// 标题是新西兰但地图取景错位、范围不对的问题。墨卡托下缩放 ±1 级屏幕跨度严格
  /// ×2，因此固定 zoom=6 标定一次 + 最多 4 轮收敛即可精确命中 3:2 / 2:3 裁切区。
  Future<void> _fitBoundsToCrop(
    LatLngBounds bounds,
    LatLng center,
    ui.Rect safe,
  ) async {
    const calibZoom = 6.0;
    await controller.moveCamera(
      CameraUpdate.newCameraPosition(
        CameraPosition(target: center, zoom: calibZoom, bearing: 0, tilt: 0),
      ),
      animated: false,
    );
    await Future<void>.delayed(const Duration(milliseconds: 350));
    final probe = await _boundsScreenRect(bounds);
    double zoom;
    if (probe == null || probe.width < 0.5 || probe.height < 0.5) {
      await controller.moveCamera(
        CameraUpdate.newLatLngZoom(center, 3.0),
        animated: false,
      );
      await Future<void>.delayed(const Duration(milliseconds: 350));
      zoom = 3.0;
    } else {
      final ratio = math.min(
        (safe.width * 0.88) / probe.width,
        (safe.height * 0.88) / probe.height,
      );
      zoom = (calibZoom + math.log(ratio) / math.ln2).clamp(3.0, 18.0).toDouble();
    }
    for (var i = 0; i < 4; i++) {
      await controller.moveCamera(
        CameraUpdate.newLatLngZoom(center, zoom),
        animated: false,
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final rect = await _boundsScreenRect(bounds);
      if (rect == null || rect.width < 0.5 || rect.height < 0.5) break;
      final ratio = math.min(
        (safe.width * 0.88) / rect.width,
        (safe.height * 0.88) / rect.height,
      );
      final delta = math.log(ratio) / math.ln2;
      if (delta.abs() < 0.08) break;
      final next =
          (zoom + delta.clamp(-3.0, 3.0)).clamp(3.0, 18.0).toDouble();
      if ((next - zoom).abs() < 0.02) break;
      zoom = next;
    }
    await controller.moveCamera(
      CameraUpdate.newLatLngZoom(center, zoom),
      animated: false,
    );
  }

  Future<void> _waitForLandscape() async {
    for (var i = 0; i < 30; i++) {
      final s = _logicalSize();
      if (s.width > s.height) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        return;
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

  /// 在导出图上贴合城市行政范围：轮廓外压暗约 40%，轮廓内保持原亮度，
  /// 再沿边界叠一条 1.2pt 极细暖金线收边（仅境内城市有轮廓）。
  /// 用 evenOdd 路径给整张图「挖出」城市区域，避免用粗线切割山地纹理。
  void _drawCityBoundary(
    ui.Canvas canvas,
    List<List<ScreenCoordinate>> rings,
    double scale,
    ui.Size canvasSize,
  ) {
    if (rings.isEmpty) return;
    final offsetRings = <List<ui.Offset>>[];
    for (final ring in rings) {
      if (ring.length < 3) continue;
      offsetRings.add([
        for (final pt in ring) ui.Offset(pt.x * scale, pt.y * scale),
      ]);
    }
    if (offsetRings.isEmpty) return;

    final mask = ui.Path()..fillType = ui.PathFillType.evenOdd;
    mask.addRect(
      ui.Rect.fromLTWH(0, 0, canvasSize.width, canvasSize.height),
    );
    for (final ring in offsetRings) {
      mask.addPolygon(ring, true);
    }
    canvas.drawPath(
      mask,
      ui.Paint()..color = const ui.Color(0x661E2C3A),
    );

    final line = ui.Paint()
      ..color = const ui.Color(0xFFE09A2E)
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 1.2 * scale
      ..strokeCap = ui.StrokeCap.round
      ..strokeJoin = ui.StrokeJoin.round;
    for (final ring in offsetRings) {
      final closed = <ui.Offset>[...ring, ring.first];
      for (var i = 0; i + 1 < closed.length; i++) {
        canvas.drawLine(closed[i], closed[i + 1], line);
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
    // 图标在屏幕逻辑上约 20pt；位置与尺寸共用同一换算倍率，避免错位。
    final size = (20.0 * scale).clamp(20.0, 80.0).toDouble();
    final posScale = size / 20.0;
    final haloPaint = ui.Paint()
      ..colorFilter = ui.ColorFilter.mode(
        const ui.Color(0xFFFFFFFF),
        ui.BlendMode.srcIn,
      );
    // 0.9pt 细白边，与主地图 20pt 标记一致（原 1.5pt 偏粗）。
    final haloR = 0.9 * posScale;
    for (var i = 0; i < visits.length && i < pts.length; i++) {
      final icon = icons[visits[i].placeCategory.key];
      if (icon == null) continue;
      final px = pts[i].x * posScale;
      final py = pts[i].y * posScale;
      final anchorY = py - size * 0.94;
      final srcRect =
          ui.Rect.fromLTWH(0, 0, icon.width.toDouble(), icon.height.toDouble());
      final dest = ui.Rect.fromLTWH(px - size / 2.0, anchorY, size, size);
      // 贴合水滴轮廓的白色描边，与主地图图标风格一致。
      for (final dx in <double>[-haloR, 0, haloR]) {
        for (final dy in <double>[-haloR, 0, haloR]) {
          canvas.drawImageRect(
            icon,
            srcRect,
            dest.shift(ui.Offset(dx, dy)),
            haloPaint,
          );
        }
      }
      canvas.drawImageRect(
        icon,
        srcRect,
        dest,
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
    RegionScope scope, {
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

    final cov = _coverageOf(scope.visits);
    final count = scope.visits.length;
    final String subtitle;
    if (scope.level == RegionLevel.city) {
      subtitle = '在这个城市中留下了$count个足迹';
    } else if (scope.level == RegionLevel.country) {
      subtitle = '$count个足迹，走过了${cov.cities}个城市';
    } else {
      subtitle = '$count个足迹，覆盖${cov.countries}个国家、${cov.cities}座城市';
    }
    final titlePainter = ui.ParagraphBuilder(
      ui.ParagraphStyle(
        textAlign: ui.TextAlign.center,
        fontSize: wide ? 50 : 44,
        fontWeight: ui.FontWeight.w700,
      ),
    )..pushStyle(ui.TextStyle(color: ui.Color(0xFF222222)));
    titlePainter.addText('足迹地图 · ${scope.label}');
    canvas.drawParagraph(
      titlePainter.build()..layout(ui.ParagraphConstraints(width: outW)),
      ui.Offset(0, 28),
    );

    final subPainter = ui.ParagraphBuilder(
      ui.ParagraphStyle(textAlign: ui.TextAlign.center, fontSize: 34),
    )..pushStyle(ui.TextStyle(color: ui.Color(0xFFE53935)));
    subPainter.addText(subtitle);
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
