import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_tencent_map/flutter_tencent_map.dart';

import '../models/visit.dart';
import 'region_bounds.dart';

/// 按地理范围分块取腾讯官方底图，在内存中按墨卡托投影无缝拼接成任意比例大图，
/// 再把足迹点按真实坐标投影到图上。完全不依赖手机屏幕一屏能装下多少。
class MapComposer {
  MapComposer({
    required this.controller,
    required this.devicePixelRatio,
  });

  final TencentMapController controller;
  final double devicePixelRatio;

  static const double _tileBase = 256.0;

  /// 将经度折算到与 [near] 最接近的等价经度（允许超出 ±180，用于世界环绕）。
  static double unwrapLng(double lng, double near) =>
      near + (((lng - near + 180.0) % 360.0 + 360.0) % 360.0 - 180.0);

  /// 归一化到 [-180, 180] 供原生相机使用。
  static double normalizeLng(double lng) =>
      (((lng + 180.0) % 360.0) + 360.0) % 360.0 - 180.0;

  static double _mercX(double lng) => lng * math.pi / 180.0;

  /// [worldCenterLng] 非空时表示经度环绕 360°、以该经度为画面中心（世界图）。
  Future<ui.Image> compose({
    required LatLngBounds bounds,
    required int outW,
    required int outH,
    required List<Visit> visits,
    double? worldCenterLng,
    void Function(String)? onProgress,
  }) async {
    final centerLng = worldCenterLng ??
        (bounds.southwest.longitude + bounds.northeast.longitude) / 2.0;
    final centerLat =
        (bounds.southwest.latitude + bounds.northeast.latitude) / 2.0;
    final leftLng = worldCenterLng != null
        ? worldCenterLng - 180.0
        : unwrapLng(bounds.southwest.longitude, centerLng);
    final rightLng = worldCenterLng != null
        ? worldCenterLng + 180.0
        : unwrapLng(bounds.northeast.longitude, centerLng);
    final topMerc = mercY(bounds.northeast.latitude);
    final bottomMerc = mercY(bounds.southwest.latitude);

    final leftRadX = _mercX(leftLng);
    final targetRadW = worldCenterLng != null
        ? 2.0 * math.pi
        : math.max(_mercX(rightLng) - leftRadX, 0.00002);
    final targetRadH = math.max(topMerc - bottomMerc, 0.00002);

    final sRad = math.min(outW / targetRadW, outH / targetRadH);
    final ox = (outW - targetRadW * sRad) / 2.0;
    final oy = (outH - targetRadH * sRad) / 2.0;

    // 选一个让单块视野约占目标宽度 40%~50% 的缩放级别，块数可控且足够清晰。
    final span = math.max(targetRadW, targetRadH);
    final rawZoom = math.log((360.0 * 2.0 * math.pi) /
            (_tileBase * (span / 2.2))) /
        math.log(2);
    final zoom = rawZoom.clamp(2.0, 14.0).roundToDouble();

    final centerCamera =
        LatLng(centerLat.clamp(-80.0, 80.0).toDouble(), normalizeLng(centerLng));

    onProgress?.call('正在准备底图');
    await _moveTo(centerCamera, zoom);
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    final probeBytes = await controller.takeSnapshot();
    if (probeBytes == null) throw StateError('地图底图获取失败，请稍后重试');
    final probe = await _decode(probeBytes);

    // 用原生投影接口标定「1 逻辑点 = 多少墨卡托弧度」及截图倍率，
    // 自适应任何缩放钳制、屏幕密度与原生截图倍率。
    var cal = await _calibrate(centerCamera, probe.width);
    var radPerPt = cal.radPerPt;
    if (radPerPt <= 0) {
      radPerPt = 2.0 * math.pi / (_tileBase * math.pow(2, zoom));
    }
    final imgScale = cal.imgScale;
    var tileRadW = probe.width / imgScale * radPerPt;
    var tileRadH = probe.height / imgScale * radPerPt;
    if (!tileRadW.isFinite || tileRadW <= 0) {
      radPerPt = 2.0 * math.pi / (_tileBase * math.pow(2, zoom));
      tileRadW = probe.width / imgScale * radPerPt;
      tileRadH = probe.height / imgScale * radPerPt;
    }
    probe.dispose();

    final destTileW = tileRadW * sRad;
    final destTileH = tileRadH * sRad;
    final stepW = math.max(destTileW * 0.78, 40.0);
    final stepH = math.max(destTileH * 0.78, 40.0);
    final cols = math.max(1, (outW / stepW).ceil());
    final rows = math.max(1, (outH / stepH).ceil());

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawRect(
      ui.Rect.fromLTWH(0, 0, outW.toDouble(), outH.toDouble()),
      ui.Paint()..color = const ui.Color(0xFFE8F1F5),
    );

    final total = cols * rows;
    var done = 0;
    for (var r = 0; r < rows; r++) {
      for (var c = 0; c < cols; c++) {
        done++;
        final cx = (c + 0.5) * outW / cols;
        final cy = (r + 0.5) * outH / rows;
        final dxRad = (cx - outW / 2.0) / sRad;
        final dyRad = (outH / 2.0 - cy) / sRad;
        final blockLng = unwrapLng(
          centerLng + dxRad * 180.0 / math.pi,
          centerLng,
        );
        final blockLat =
            latFromMercY(mercY(centerLat) - dyRad).clamp(-82.0, 82.0).toDouble();
        final blockCam =
            LatLng(blockLat, normalizeLng(blockLng));

        onProgress?.call('正在拼接底图 $done/$total');
        await _moveTo(blockCam, zoom);
        await Future<void>.delayed(const Duration(milliseconds: 1100));
        final bytes = await controller.takeSnapshot();
        if (bytes == null) continue;
        final tile = await _decode(bytes);
        var tileRadWCur = tileRadW;
        var tileRadHCur = tileRadH;
        final cal = await _calibrate(blockCam, tile.width);
        if (cal.radPerPt > 0) {
          tileRadWCur = tile.width / cal.imgScale * cal.radPerPt;
          tileRadHCur = tile.height / cal.imgScale * cal.radPerPt;
        }

        final dw = tileRadWCur * sRad;
        final dh = tileRadHCur * sRad;
        canvas.drawImageRect(
          tile,
          ui.Rect.fromLTWH(0, 0, tile.width.toDouble(), tile.height.toDouble()),
          ui.Rect.fromLTWH(cx - dw / 2.0, cy - dh / 2.0, dw, dh),
          ui.Paint()..filterQuality = ui.FilterQuality.medium,
        );
        tile.dispose();
      }
    }

    // 足迹点按同一墨卡托坐标直接投影到拼好的大图上。
    final dotR = math.max(5.0, math.min(outW, outH) / 150.0);
    final halo = ui.Paint()..color = const ui.Color(0xFFFFFFFF);
    final dot = ui.Paint()..color = const ui.Color(0xFFE53935);
    for (final v in visits) {
      final x = ox + (_mercX(unwrapLng(v.lng, centerLng)) - leftRadX) * sRad;
      final y = oy + (topMerc - mercY(v.lat)) * sRad;
      if (x < -20 || x > outW + 20 || y < -20 || y > outH + 20) continue;
      canvas.drawCircle(ui.Offset(x, y), dotR + 2.5, halo);
      canvas.drawCircle(ui.Offset(x, y), dotR, dot);
    }

    final picture = recorder.endRecording();
    return picture.toImage(outW, outH);
  }

  Future<void> _moveTo(LatLng target, double zoom) async {
    await controller.moveCamera(
      CameraUpdate.newLatLngZoom(target, zoom),
      animated: false,
    );
  }

  Future<({double radPerPt, double imgScale})> _calibrate(
    LatLng cam,
    int imgWidth,
  ) async {
    final fallbackScale =
        devicePixelRatio > 0 ? devicePixelRatio : 2.0;
    try {
      final dLng = cam.longitude > 178 ? -0.5 : 0.5;
      final p0 = await controller.getScreenCoordinate(cam);
      final p1 = await controller
          .getScreenCoordinate(LatLng(cam.latitude, cam.longitude + dLng));
      final dx = (p1.x - p0.x).abs();
      if (dx < 2) return (radPerPt: 0.0, imgScale: fallbackScale);

      final radPerPt = (dLng.abs() * math.pi / 180.0) / dx;
      // 远离 ±180 经线时，用可见范围交叉校准截图倍率；
      // 跨日界线附近 getVisibleRegion 存在归一化二义性，退回设备倍率。
      var imgScale = fallbackScale;
      if (cam.longitude.abs() < 150) {
        final region = await controller.getVisibleRegion();
        final spanLng = region.northeast.longitude - region.southwest.longitude;
        if (spanLng > 1.0 && spanLng < 170.0) {
          final visWpt = spanLng * math.pi / 180.0 / radPerPt;
          if (visWpt > 60 && imgWidth > 0) {
            imgScale = (imgWidth / visWpt).clamp(0.5, 5.0).toDouble();
          }
        }
      }
      return (radPerPt: radPerPt, imgScale: imgScale);
    } catch (_) {
      return (radPerPt: 0.0, imgScale: fallbackScale);
    }
  }

  static Future<ui.Image> _decode(Uint8List bytes) async {
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    return frame.image;
  }
}
