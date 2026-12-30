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
    final title = _ellipsis(visit.title, dates.length > 1 ? 8 : 10);
    final titleLine = dates.length > 1 ? '$title · ${dates.length}次' : title;
    final cacheKey = 'v3|${visit.category}|$titleLine|${dates.join(',')}';
    final cached = _labeledCache[cacheKey];
    if (cached != null) return cached;

    final lines = <({String text, bool isTitle})>[
      (text: titleLine, isTitle: true),
      for (final d in dates) (text: d, isTitle: false),
    ];
    const iconPt = mapSize;
    const haloPt = 0.9;
    const linePt = 12.5;
    const padX = 6.0;
    const padY = 3.5;
    const gapPt = 1.5;
    const outerPad = 3.0;

    // 第一遍：以足够宽约束测量每行真实宽度，据此决定文本框宽度。
    var maxLineW = 0.0;
    for (final line in lines) {
      final builder = ui.ParagraphBuilder(
        ui.ParagraphStyle(
          textAlign: ui.TextAlign.center,
          fontSize: (line.isTitle ? 10.0 : 9.0) * _scale,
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
      maxLineW = math.max(maxLineW, para.longestLine / _scale);
    }

    final boxW = math.min(
      math.max(maxLineW + padX * 2, iconPt + haloPt * 2 + 6),
      150.0,
    );

    // 第二遍：按文本框实际宽度重新排版，textAlign.center 才会真正居中，
    // 否则文字会被画在框右侧数百像素外（白框/裁切的根因）。
    final paragraphs = <ui.Paragraph>[];
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final builder = ui.ParagraphBuilder(
        ui.ParagraphStyle(
          textAlign: ui.TextAlign.center,
          fontSize: (line.isTitle ? 10.0 : 9.0) * _scale,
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
      paragraphs.add(
        builder.build()
          ..layout(ui.ParagraphConstraints(width: boxW * _scale)),
      );
    }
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

    // 用白色剪影沿水滴轮廓八个方向外扩，形成贴合形状的 0.9pt 细白边。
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

    // 文本框（背景 + 描边 + 文字）整体 30% 不透明度，水滴图标保持不透明。
    // saveLayer 的层 Paint 以 0x4D（30%）乘算整层 alpha，避免逐个元素手算出错。
    canvas.saveLayer(
      ui.Rect.fromLTWH(
        (boxLeft - 2) * _scale,
        (boxTop - 2) * _scale,
        (boxW + 4) * _scale,
        (boxH + 4) * _scale,
      ),
      ui.Paint()..color = const ui.Color(0x4DFFFFFF),
    );
    canvas.drawRRect(
      ui.RRect.fromRectAndRadius(
        ui.Rect.fromLTWH(
          boxLeft * _scale,
          boxTop * _scale,
          boxW * _scale,
          boxH * _scale,
        ),
        ui.Radius.circular(5 * _scale),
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
        ui.Radius.circular(5 * _scale),
      ),
      ui.Paint()
        ..color = const ui.Color(0x40888888)
        ..style = ui.PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
    for (var i = 0; i < paragraphs.length; i++) {
      final para = paragraphs[i];
      final rowTop = (boxTop + padY + i * linePt) * _scale;
      final rowH = linePt * _scale;
      canvas.drawParagraph(
        para,
        ui.Offset(
          boxLeft * _scale,
          rowTop + (rowH - para.height) / 2,
        ),
      );
    }
    canvas.restore();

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
