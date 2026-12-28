import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_tencent_map/flutter_tencent_map.dart';

import '../models/visit.dart';

///按地点分类取对应的彩色水滴图标，进程内缓存避免重复解码。
class MarkerIcons {
  static final Map<String, BitmapDescriptor> _cache = {};
  static final Map<String, ui.Image> _sourceCache = {};
  static final Map<String, BitmapDescriptor> _labeledCache = {};

  ///主地图上分类水滴的尺寸（逻辑点）：28pt → 22pt，外圈另加白边。
  static const double mapSize = 22;

  ///合成标记位图的像素倍率，保证高清屏上中文与图标清晰。
  static const double _scale = 3.0;

  static BitmapDescriptor icon(PlaceCategory category) {
    final key = category.key;
    return _cache.putIfAbsent(
      key,
      () => BitmapDescriptor.fromAsset(
        'assets/markers/marker_$key.png',
        width: mapSize,
        height: mapSize,
      ),
    );
  }

  static BitmapDescriptor iconFor(String categoryKey) =>
      icon(PlaceCategory.fromKey(categoryKey));

  ///新选点的临时标记沿用默认图标，与已保存足迹区分。
  static BitmapDescriptor get picked => BitmapDescriptor.defaultMarker;

  ///主地图常驻标记：22pt 带白边水滴 + 图标上方的白色圆角文本框。
  /// - 单次到访：「地点名称 / 日期」，不显示次数
  /// - 多次到访：「地点名称 · N次」+ 全部日期逐行倒序
  static Future<BitmapDescriptor> labeled(Visit visit) async {
    final dates = visit.visitDates;
    final title = _ellipsis(visit.title, dates.length > 1 ? 11 : 14);
    final titleLine = dates.length > 1 ? '$title · ${dates.length}次' : title;
    final cacheKey = '${visit.category}|$titleLine|${dates.join(',')}';
    final cached = _labeledCache[cacheKey];
    if (cached != null) return cached;

    final lines = <({String text, bool isTitle})>[
      (text: titleLine, isTitle: true),
      for (final d in dates) (text: d, isTitle: false),
    ];
    const iconPt = mapSize;
    const haloPt = 1.8;
    const linePt = 15.0;
    const padX = 8.0;
    const padY = 5.0;
    const gapPt = 2.0;
    const outerPad = 4.0;

    var maxLineW = 0.0;
    final paragraphs = <ui.Paragraph>[];
    for (final line in lines) {
      final builder = ui.ParagraphBuilder(
        ui.ParagraphStyle(
          textAlign: ui.TextAlign.center,
          fontSize: (line.isTitle ? 12.0 : 11.0) * _scale,
          fontWeight: line.isTitle ? ui.FontWeight.w500 : ui.FontWeight.w400,
        ),
      )..pushStyle(
          ui.TextStyle(
            color: line.isTitle
                ? const ui.Color(0xFF222222)
                : const ui.Color(0xFF555555),
          ),
        );
      builder.addText(line.text);
      final para = builder.build()..layout(ui.ParagraphConstraints(width: 1000));
      paragraphs.add(para);
      maxLineW = math.max(maxLineW, para.longestLine / _scale);
    }

    final boxW = math.min(
      math.max(maxLineW + padX * 2, iconPt + haloPt * 2 + 8),
      190.0,
    );
    final boxH = lines.length * linePt + padY * 2;
    final totalW = math.max(boxW, iconPt + haloPt * 2) + outerPad * 2;
    final totalH = outerPad + boxH + gapPt + haloPt * 2 + iconPt + outerPad;
    final boxLeft = (totalW - boxW) / 2;
    final boxTop = outerPad;
    final iconLeft = (totalW - iconPt) / 2;
    final iconTop = boxTop + boxH + gapPt + haloPt;

    final src = await _sourceImage(visit.placeCategory.key);
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    final srcRect = ui.Rect.fromLTWH(
      0,
      0,
      src.width.toDouble(),
      src.height.toDouble(),
    );
    final destRect = ui.Rect.fromLTWH(
      iconLeft * _scale,
      iconTop * _scale,
      iconPt * _scale,
      iconPt * _scale,
    );

    // 用白色剪影沿水滴轮廓八个方向外扩，形成贴合形状的 1.8pt 白边。
    final haloPaint = ui.Paint()
      ..colorFilter = ui.ColorFilter.mode(
        const ui.Color(0xFFFFFFFF),
        ui.BlendMode.srcIn,
      );
    final r = haloPt * _scale;
    for (final dx in <double>[-r, 0, r]) {
      for (final dy in <double>[-r, 0, r]) {
        canvas.drawImageRect(
          src,
          srcRect,
          destRect.shift(ui.Offset(dx, dy)),
          haloPaint,
        );
      }
    }
    canvas.drawImageRect(
      src,
      srcRect,
      destRect,
      ui.Paint()..filterQuality = ui.FilterQuality.high,
    );

    canvas.drawRRect(
      ui.RRect.fromRectAndRadius(
        ui.Rect.fromLTWH(
          boxLeft * _scale,
          boxTop * _scale,
          boxW * _scale,
          boxH * _scale,
        ),
        ui.Radius.circular(6 * _scale),
      ),
      ui.Paint()..color = const ui.Color(0xF5FFFFFF),
    );
    canvas.drawRRect(
      ui.RRect.fromRectAndRadius(
        ui.Rect.fromLTWH(
          boxLeft * _scale,
          boxTop * _scale,
          boxW * _scale,
          boxH * _scale,
        ),
        ui.Radius.circular(6 * _scale),
      ),
      ui.Paint()
        ..color = const ui.Color(0x40888888)
        ..style = ui.PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
    for (var i = 0; i < paragraphs.length; i++) {
      canvas.drawParagraph(
        paragraphs[i],
        ui.Offset(
          boxLeft * _scale,
          (boxTop + padY + i * linePt - 1.0) * _scale,
        ),
      );
    }

    final picture = recorder.endRecording();
    final image = await picture.toImage(
      (totalW * _scale).round(),
      (totalH * _scale).round(),
    );
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (bytes == null) return iconFor(visit.category);
    final descriptor = BitmapDescriptor.fromBytes(
      bytes.buffer.asUint8List(),
      imagePixelRatio: _scale,
    );
    _labeledCache[cacheKey] = descriptor;
    return descriptor;
  }

  static Future<ui.Image> _sourceImage(String key) async {
    final cached = _sourceCache[key];
    if (cached != null) return cached;
    final data = await rootBundle.load('assets/markers/marker_$key.png');
    final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    _sourceCache[key] = frame.image;
    return frame.image;
  }

  static String _ellipsis(String s, int maxChars) =>
      s.length <= maxChars ? s : '${s.substring(0, maxChars - 1)}…';
}
