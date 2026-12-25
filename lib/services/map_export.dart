import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_tencent_map/flutter_tencent_map.dart';
import 'package:gal/gal.dart';
import 'package:path/path.dart' as p;

import '../data/photo_store.dart';
import '../models/visit.dart';
import 'map_composer.dart';
import 'region_bounds.dart';

/// 拍立得风格地图导出：按地理范围分块取腾讯官方底图、墨卡托拼接、
/// 投影足迹点，最后装入 2:3 竖版或 3:2 横版相框。不再依赖单屏截图。
class MapExport {
  MapExport({
    required this.controller,
    required this.allVisits,
    required this.devicePixelRatio,
    this.onProgress,
  });

  final TencentMapController controller;
  final List<Visit> allVisits;
  final double devicePixelRatio;
  final void Function(String)? onProgress;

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
    final wide = scope.worldCenterLng == null &&
        (scope.bounds.northeast.longitude - scope.bounds.southwest.longitude) *
                mathPi /
                180 >=
            (mercY(scope.bounds.northeast.latitude) -
                mercY(scope.bounds.southwest.latitude)) /
                1.15;
    final aspect = wide ? 3 / 2 : 2 / 3;
    final outW = wide ? 1800.0 : 1200.0;
    final outH = wide ? 1200.0 : 1800.0;
    const pad = 40.0;
    final headerH = wide ? 146.0 : 168.0;
    final footerH = wide ? 108.0 : 126.0;
    final mapW = (outW - pad * 2).round();
    final mapH = (outH - headerH - footerH - pad).round();

    final baseMap = await MapComposer(
      controller: controller,
      devicePixelRatio: devicePixelRatio,
    ).compose(
      bounds: scope.bounds,
      outW: mapW,
      outH: mapH,
      visits: scope.visits,
      worldCenterLng: scope.worldCenterLng,
      onProgress: onProgress,
    );

    final framed = await _buildPolaroid(
      baseMap,
      scope.label,
      aspect: aspect,
      outW: outW,
      outH: outH,
      pad: pad,
      headerH: headerH,
      footerH: footerH,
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

  Future<Uint8List> _buildPolaroid(
    ui.Image map,
    String label, {
    required double aspect,
    required double outW,
    required double outH,
    required double pad,
    required double headerH,
    required double footerH,
  }) async {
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

    final drawRect = ui.Rect.fromLTWH(
      pad,
      headerH,
      outW - pad * 2,
      outH - headerH - footerH - pad,
    );
    canvas.drawImageRect(
      map,
      ui.Rect.fromLTWH(0, 0, map.width.toDouble(), map.height.toDouble()),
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
      ui.Offset(0, outH - footerH + (aspect >= 1 ? 32 : 44)),
    );

    final picture = recorder.endRecording();
    final image = await picture.toImage(outW.toInt(), outH.toInt());
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    if (byteData == null) throw StateError('合成图片失败');
    return byteData.buffer.asUint8List();
  }
}

const double mathPi = 3.1415926535897932;
