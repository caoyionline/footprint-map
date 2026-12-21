import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_tencent_map/flutter_tencent_map.dart';
import 'package:gal/gal.dart';
import 'package:path/path.dart' as p;

import '../data/photo_store.dart';
import '../models/visit.dart';

/// 地图图片导出：固定 3:2 拍立得风格，覆盖统计 + 地图主体 + 日期。
/// 三类视图：城市（近景）、全国（中景）、世界（按四向最远打卡点自动取景）。
class MapExport {
  final TencentMapController controller;
  final List<Visit> visits;

  MapExport({required this.controller, required this.visits});

  LatLng get _center {
    if (visits.isEmpty) return const LatLng(31.2304, 121.4737);
    final lat = visits.map((v) => v.lat).reduce((a, b) => a + b) / visits.length;
    final lng = visits.map((v) => v.lng).reduce((a, b) => a + b) / visits.length;
    return LatLng(lat, lng);
  }

  /// 四向最远打卡点围成的范围，用于世界地图取景。
  LatLngBounds get _worldBounds {
    if (visits.isEmpty) {
      return LatLngBounds(
        southwest: const LatLng(-60, -170),
        northeast: const LatLng(80, 179),
      );
    }
    var minLat = visits.first.lat;
    var maxLat = visits.first.lat;
    var minLng = visits.first.lng;
    var maxLng = visits.first.lng;
    for (final v in visits) {
      if (v.lat < minLat) minLat = v.lat;
      if (v.lat > maxLat) maxLat = v.lat;
      if (v.lng < minLng) minLng = v.lng;
      if (v.lng > maxLng) maxLng = v.lng;
    }
    // 单点或范围过小时扩一圈，避免边界退化导致取景异常。
    if (maxLat - minLat < 1) {
      minLat -= 8;
      maxLat += 8;
    }
    if (maxLng - minLng < 1) {
      minLng -= 8;
      maxLng += 8;
    }
    return LatLngBounds(
      southwest: LatLng(minLat, minLng),
      northeast: LatLng(maxLat, maxLng),
    );
  }

  ({int countries, int cities}) get _coverage {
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

  /// [mode]: city=城市近景, country=全国中景, world=世界范围（四向最远点+留白）。
  /// 返回本地文件与是否成功写入相册（相册权限被拒时仍保留 App 内文件）。
  Future<({File file, bool savedToGallery})> exportPng(String label, String mode) async {
    if (mode == 'world') {
      controller.moveCamera(
        CameraUpdate.newLatLngBounds(_worldBounds, 60.0),
        animated: false,
      );
    } else {
      final zoom = mode == 'city' ? 13.0 : 5.0;
      controller.moveCamera(
        CameraUpdate.newLatLngZoom(_center, zoom),
        animated: false,
      );
    }
    // 等待相机移动与瓦片渲染完成。
    await Future<void>.delayed(const Duration(milliseconds: 1400));
    final bytes = await controller.takeSnapshot();
    if (bytes == null) throw StateError('地图截图失败，请稍后重试');

    final framed = await _buildPolaroid(bytes, label);
    final dir = await PhotoStore().exportDir();
    final file = File(p.join(dir.path, '足迹地图-$label.png'));
    await file.writeAsBytes(framed);
    var saved = true;
    try {
      await Gal.putImageBytes(framed, name: '足迹地图-$label');
    } on GalException {
      saved = false;
    }
    return (file: file, savedToGallery: saved);
  }

  Future<Uint8List> _buildPolaroid(Uint8List mapBytes, String label) async {
    final codec = await ui.instantiateImageCodec(mapBytes);
    final frame = await codec.getNextFrame();
    final map = frame.image;

    // 固定 3:2 输出画布。
    const outW = 1800.0;
    const outH = 1200.0;
    const pad = 44.0;
    const headerH = 150.0;
    const footerH = 110.0;

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);

    // 相纸底色（暖白）。
    final paper = ui.Paint()..color = const ui.Color(0xFFFDFBF6);
    canvas.drawRect(ui.Rect.fromLTWH(0, 0, outW, outH), paper);

    // 顶部标题：足迹地图 · 标注。
    final cov = _coverage;
    final titlePainter = ui.ParagraphBuilder(
      ui.ParagraphStyle(
        textAlign: ui.TextAlign.center,
        fontSize: 52,
        fontWeight: ui.FontWeight.w700,
      ),
    )..pushStyle(ui.TextStyle(color: ui.Color(0xFF222222)));
    titlePainter.addText('足迹地图 · $label');
    final titlePara = titlePainter.build()..layout(ui.ParagraphConstraints(width: outW));
    canvas.drawParagraph(titlePara, ui.Offset(0, 30));

    final subPainter = ui.ParagraphBuilder(
      ui.ParagraphStyle(textAlign: ui.TextAlign.center, fontSize: 36),
    )..pushStyle(ui.TextStyle(color: ui.Color(0xFFE53935)));
    subPainter.addText('覆盖 ${cov.countries} 个国家 · ${cov.cities} 座城市');
    final subPara = subPainter.build()..layout(ui.ParagraphConstraints(width: outW));
    canvas.drawParagraph(subPara, ui.Offset(0, 92));

    // 地图主体：按 cover 方式居中裁剪截图，铺满 3:2 地图区，不留黑边。
    final mapRect = ui.Rect.fromLTWH(
      pad,
      headerH,
      outW - pad * 2,
      outH - headerH - footerH - pad,
    );
    final srcRect = _coverSrcRect(
      map.width.toDouble(),
      map.height.toDouble(),
      mapRect.width,
      mapRect.height,
    );
    canvas.drawImageRect(map, srcRect, mapRect, ui.Paint());

    final border = ui.Paint()
      ..color = const ui.Color(0xFFDDD6C8)
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawRect(mapRect, border);

    // 底部标语 + 日期。
    final footPainter = ui.ParagraphBuilder(
      ui.ParagraphStyle(textAlign: ui.TextAlign.center, fontSize: 30),
    )..pushStyle(ui.TextStyle(color: ui.Color(0xFF8D8577)));
    footPainter.addText('用脚步丈量世界 · ${DateTime.now().toString().substring(0, 10)}');
    final footPara = footPainter.build()..layout(ui.ParagraphConstraints(width: outW));
    canvas.drawParagraph(
      footPara,
      ui.Offset(0, outH - footerH + 34),
    );

    final picture = recorder.endRecording();
    final image = await picture.toImage(outW.toInt(), outH.toInt());
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    if (byteData == null) throw StateError('合成图片失败');
    return byteData.buffer.asUint8List();
  }

  /// 居中裁剪源图，使裁剪区比例与目标区一致（cover）。
  ui.Rect _coverSrcRect(double sw, double sh, double dw, double dh) {
    final srcRatio = sw / sh;
    final dstRatio = dw / dh;
    if (srcRatio > dstRatio) {
      // 源图更宽：裁左右。
      final cw = sh * dstRatio;
      return ui.Rect.fromLTWH((sw - cw) / 2, 0, cw, sh);
    }
    // 源图更高：裁上下。
    final ch = sw / dstRatio;
    return ui.Rect.fromLTWH(0, (sh - ch) / 2, sw, ch);
  }
}
