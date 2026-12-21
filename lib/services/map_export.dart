import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_tencent_map/flutter_tencent_map.dart';
import 'package:gal/gal.dart';
import 'package:path/path.dart' as p;

import '../data/photo_store.dart';
import '../models/visit.dart';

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

  ///生成拍立得风格图片：白边 + 地图 + 顶部覆盖统计，保存到相册。
  ///返回本地文件与是否成功写入相册（相册权限被拒时仍保留 App 内文件）。
  Future<({File file, bool savedToGallery})> exportPng(String label, double zoom) async {
    controller.moveCamera(
      CameraUpdate.newLatLngZoom(_center, zoom),
      animated: false,
    );
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    final bytes = await controller.takeSnapshot();
    if (bytes == null) throw StateError('地图截图失败，请稍后重试');

    final framed = await _buildPolaroid(bytes, label);
    final dir = await PhotoStore().exportDir();
    final file = File(p.join(dir.path, '足迹地图-$label.png'));
    await file.writeAsBytes(framed);
    // 保存到系统相册；权限被拒时仍保留 App 内文件，不让整个导出失败。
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
    final mw = map.width;
    final mh = map.height;

    const pad = 40.0;
    const headerH = 150.0;
    const footerH = 130.0;
    final outW = mw + pad * 2;
    final outH = mh + pad * 2 + headerH + footerH;

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);

    // 相纸底色
    final paper = ui.Paint()..color = const ui.Color(0xFFFFFFFF);
    canvas.drawRect(ui.Rect.fromLTWH(0, 0, outW, outH), paper);

    // 顶部标题：足迹覆盖 N 国 · M 城
    final cov = _coverage;
    final titlePainter = ui.ParagraphBuilder(
      ui.ParagraphStyle(
        textAlign: ui.TextAlign.center,
        fontSize: 54,
        fontWeight: ui.FontWeight.w700,
      ),
    )..pushStyle(const ui.TextStyle(color: ui.Color(0xFF222222)));
    titlePainter.addText('足迹地图 · $label');
    final titlePara = titlePainter.build()..layout(ui.ParagraphConstraints(width: outW));
    canvas.drawParagraph(titlePara, ui.Offset(0, 34));

    final subPainter = ui.ParagraphBuilder(
      ui.ParagraphStyle(textAlign: ui.TextAlign.center, fontSize: 42),
    )..pushStyle(const ui.TextStyle(color: ui.Color(0xFFE53935)));
    subPainter.addText('覆盖 ${cov.countries} 个国家 · ${cov.cities} 座城市');
    final subPara = subPainter.build()..layout(ui.ParagraphConstraints(width: outW));
    canvas.drawParagraph(subPara, ui.Offset(0, 96));

    // 地图主体
    final mapRect = ui.Rect.fromLTWH(pad, headerH + pad, mw.toDouble(), mh.toDouble());
    canvas.drawImageRect(
      map,
      ui.Rect.fromLTWH(0, 0, mw.toDouble(), mh.toDouble()),
      mapRect,
      ui.Paint(),
    );
    // 细边框
    final border = ui.Paint()
      ..color = const ui.Color(0xFFE0E0E0)
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawRect(mapRect, border);

    // 底部留白（拍立得下沿）+ 日期
    final footPainter = ui.ParagraphBuilder(
      ui.ParagraphStyle(textAlign: ui.TextAlign.center, fontSize: 32),
    )..pushStyle(const ui.TextStyle(color: ui.Color(0xFF9E9E9E)));
    footPainter.addText('用脚步丈量世界 · ${DateTime.now().toString().substring(0, 10)}');
    final footPara = footPainter.build()..layout(ui.ParagraphConstraints(width: outW));
    canvas.drawParagraph(footPara, ui.Offset(0, headerH + pad * 2 + mh + 40));

    final picture = recorder.endRecording();
    final image = await picture.toImage(outW.toInt(), outH.toInt());
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    if (byteData == null) throw StateError('合成图片失败');
    return byteData.buffer.asUint8List();
  }
}
