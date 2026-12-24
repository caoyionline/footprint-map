import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_tencent_map/flutter_tencent_map.dart';
import 'package:gal/gal.dart';
import 'package:path/path.dart' as p;

import '../data/photo_store.dart';
import '../models/visit.dart';
import 'region_bounds.dart';

/// 地图图片导出：拍立得风格，按取景范围自动采用 3:2 横版或 2:3 竖版。
/// 取景由 RegionScope 提供（行政范围 ∪ 区域内全部足迹 ＋ 四边留白），
/// 导出瞬间由主页切换为「卫星纯净层＋关闭文字标注」，避免底图大字入画。
class MapExport {
  MapExport({required this.controller, required this.allVisits});

  final TencentMapController controller;
  final List<Visit> allVisits;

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
    final wide = scope.bounds.southwest.longitude != scope.bounds.northeast.longitude &&
        (scope.bounds.northeast.longitude - scope.bounds.southwest.longitude) *
                mathPi /
                180 >=
            (mercY(scope.bounds.northeast.latitude) -
                mercY(scope.bounds.southwest.latitude));
    final aspect = wide ? 3 / 2 : 2 / 3;

    // 让原生相机把最终取景范围完整放进视口（contain）。
    controller.moveCamera(
      CameraUpdate.newLatLngBounds(scope.bounds, 0.0),
      animated: false,
    );
    // 等待相机移动、卫星瓦片渲染与标注开关生效。
    await Future<void>.delayed(const Duration(milliseconds: 1700));
    final bytes = await controller.takeSnapshot();
    if (bytes == null) throw StateError('地图截图失败，请稍后重试');

    final framed = await _buildPolaroid(bytes, scope.label, aspect: aspect);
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

  Future<Uint8List> _buildPolaroid(
    Uint8List mapBytes,
    String label, {
    required double aspect,
  }) async {
    final codec = await ui.instantiateImageCodec(mapBytes);
    final frame = await codec.getNextFrame();
    final map = frame.image;

    final outW = aspect >= 1 ? 1800.0 : 1200.0;
    final outH = aspect >= 1 ? 1200.0 : 1800.0;
    const pad = 40.0;
    final headerH = aspect >= 1 ? 146.0 : 168.0;
    final footerH = aspect >= 1 ? 108.0 : 126.0;

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);

    final paper = ui.Paint()..color = const ui.Color(0xFFFDFBF6);
    canvas.drawRect(ui.Rect.fromLTWH(0, 0, outW, outH), paper);

    final cov = _coverage;
    final titlePainter = ui.ParagraphBuilder(
      ui.ParagraphStyle(
        textAlign: ui.TextAlign.center,
        fontSize: aspect >= 1 ? 50 : 44,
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
      ui.Offset(0, aspect >= 1 ? 88 : 94),
    );

    // 地图区：先按目标比例从源图中心裁出（完整包含取景范围），
    // 再以 contain 方式居中绘入相框，绝不二次裁掉边缘标记。
    final mapRect = ui.Rect.fromLTWH(
      pad,
      headerH,
      outW - pad * 2,
      outH - headerH - footerH - pad,
    );
    final targetRect = _centerAspectRect(
      map.width.toDouble(),
      map.height.toDouble(),
      aspect,
    );
    final fitScale = mathMin(
      mapRect.width / targetRect.width,
      mapRect.height / targetRect.height,
    );
    final drawW = targetRect.width * fitScale;
    final drawH = targetRect.height * fitScale;
    final drawRect = ui.Rect.fromLTWH(
      mapRect.left + (mapRect.width - drawW) / 2,
      mapRect.top + (mapRect.height - drawH) / 2,
      drawW,
      drawH,
    );
    canvas.drawImageRect(map, targetRect, drawRect, ui.Paint());

    final border = ui.Paint()
      ..color = const ui.Color(0xFFDDD6C8)
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawRect(drawRect, border);

    final footPainter = ui.ParagraphBuilder(
      ui.ParagraphStyle(textAlign: ui.TextAlign.center, fontSize: 28),
    )..pushStyle(ui.TextStyle(color: ui.Color(0xFF8D8577)));
    footPainter.addText('用脚步丈量世界 · ${DateTime.now().toString().substring(0, 10)}');
    canvas.drawParagraph(
      footPainter.build()..layout(ui.ParagraphConstraints(width: outW)),
      ui.Offset(0, outH - footerH + (aspect >= 1 ? 32 : 44)),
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

const double mathPi = 3.1415926535897932;

double mathMin(double a, double b) => a < b ? a : b;
