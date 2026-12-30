import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_tencent_map/flutter_tencent_map.dart';
import 'package:http/http.dart' as http;

import '../config.dart';
import '../models/visit.dart';
import 'region_bounds.dart';

/// 天地图底图风格：卫星影像或矢量底图。
enum TileStyle { satellite, vector }

/// 球面墨卡托归一化坐标投影：与天地图 WMTS（TILEMATRIXSET=w）严格一致。
/// 负责把经纬度映射到输出图像素，以及把自选框选的像素反算回经纬度。
class TileProjection {
  const TileProjection({
    required this.nxLeft,
    required this.nyTop,
    required this.spanX,
    required this.spanY,
    required this.scale,
    required this.ox,
    required this.oy,
    required this.centerLng,
  });

  final double nxLeft;
  final double nyTop;
  final double spanX;
  final double spanY;
  final double scale;
  final double ox;
  final double oy;
  final double centerLng;

  static double unwrapLng(double lng, double near) =>
      near + (((lng - near + 180.0) % 360.0 + 360.0) % 360.0 - 180.0);

  static double normalizeLng(double lng) =>
      (((lng + 180.0) % 360.0) + 360.0) % 360.0 - 180.0;

  static double nxOf(double lng) => (lng + 180.0) / 360.0;

  static double nyOf(double lat) =>
      (math.pi - mercY(lat)) / (2.0 * math.pi);

  static TileProjection forBounds({
    required LatLngBounds bounds,
    required int outW,
    required int outH,
    double? worldCenterLng,
    double? centerLng,
  }) {
    final refLng = centerLng ??
        worldCenterLng ??
        (bounds.southwest.longitude + bounds.northeast.longitude) / 2.0;
    final leftLng = worldCenterLng != null
        ? worldCenterLng - 180.0
        : unwrapLng(bounds.southwest.longitude, refLng);
    final rightLng = worldCenterLng != null
        ? worldCenterLng + 180.0
        : unwrapLng(bounds.northeast.longitude, refLng);
    final nxLeft = nxOf(leftLng);
    final spanX = nxOf(rightLng) - nxLeft;
    final nyTop = nyOf(bounds.northeast.latitude);
    final spanY = nyOf(bounds.southwest.latitude) - nyTop;
    if (outW <= 0 ||
        outH <= 0 ||
        !spanX.isFinite ||
        !spanY.isFinite ||
        spanX <= 0 ||
        spanY <= 0) {
      throw StateError('导出范围无效，请重新框选');
    }
    final scale = math.min(outW / spanX, outH / spanY);
    return TileProjection(
      nxLeft: nxLeft,
      nyTop: nyTop,
      spanX: spanX,
      spanY: spanY,
      scale: scale,
      ox: (outW - spanX * scale) / 2.0,
      oy: (outH - spanY * scale) / 2.0,
      centerLng: refLng,
    );
  }

  ui.Offset project(double lat, double lng) => ui.Offset(
        ox + (nxOf(unwrapLng(lng, centerLng)) - nxLeft) * scale,
        oy + (nyOf(lat) - nyTop) * scale,
      );

  LatLng unproject(ui.Offset pt) {
    final nx = nxLeft + (pt.dx - ox) / scale;
    final ny = nyTop + (pt.dy - oy) / scale;
    return LatLng(
      latFromMercY(math.pi - ny * 2.0 * math.pi),
      normalizeLng(nx * 360.0 - 180.0),
    );
  }
}

/// 天地图官方 WMTS 瓦片直连拼接器。
/// 不依赖手机屏幕、相机缩放或 takeSnapshot：按标准 z/x/y 网格下载瓦片后
/// 用同一投影无缝绘制，并把足迹按分类映射为现有的水滴图标。
class TileMapComposer {
  TileMapComposer({
    required this.style,
    this.maxConcurrency = 3,
  });

  final TileStyle style;
  final int maxConcurrency;

  static final Map<String, ui.Image> _iconCache = {};

  Future<({ui.Image image, TileProjection projection})> composeWithProjection({
    required LatLngBounds bounds,
    required int outW,
    required int outH,
    required List<Visit> visits,
    double? worldCenterLng,
    double? centerLng,
    ui.Color? background = const ui.Color(0xFFE8F1F5),
    void Function(String)? onProgress,
  }) async {
    if (tdMapKey.isEmpty || tdMapKey.startsWith('Please apply')) {
      throw StateError('未配置天地图 Key：需在 GitHub Secrets 添加 TD_MAP_KEY 后重新构建');
    }
    final proj = TileProjection.forBounds(
      bounds: bounds,
      outW: outW,
      outH: outH,
      worldCenterLng: worldCenterLng,
      centerLng: centerLng,
    );

    // 选择使单块瓦片在成品中约为 220~300px 的层级，兼顾清晰度与下载量。
    if (!proj.scale.isFinite || proj.scale <= 0) {
      throw StateError('导出范围无效，请重新框选');
    }
    final rawZ = math.log(proj.scale / 256.0) / math.log(2.0);
    if (!rawZ.isFinite) throw StateError('导出范围无效，请重新框选');
    final int z = rawZ.round().clamp(1, 18).toInt();
    final int n = 1 << z;

    final xMin = (proj.nxLeft * n).floor();
    final xMax = (proj.nxLeft + proj.spanX) * n;
    final xLast = xMax.ceil() - 1;
    final yMin = math.max(0, (proj.nyTop * n).floor());
    final yLast = math.min(n - 1, ((proj.nyTop + proj.spanY) * n).ceil() - 1);

    // 世界 360° 环绕时同一块瓦片会出现在接缝两侧：按 (x,y) 去重下载，
    // 避免重复消耗天地图配额与触发频控；绘制时仍按展开索引落位两处。
    final tiles = <({int ux, int y})>[];
    final unique = <({int x, int y})>[];
    final seen = <(int, int)>{};
    for (var ux = xMin; ux <= xLast; ux++) {
      final x = ux % n;
      for (var y = yMin; y <= yLast; y++) {
        tiles.add((ux: ux, y: y));
        if (seen.add((x, y))) unique.add((x: x, y: y));
      }
    }
    if (tiles.isEmpty) throw StateError('瓦片范围为空，请检查导出区域');

    // 录制前预加载全部需要的分类图标，避免 PictureRecorder 生命周期内 await。
    final icons = <String, ui.Image>{};
    for (final key in visits.map((v) => v.placeCategory.key).toSet()) {
      icons[key] = await _loadIcon(key);
    }

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    final bg = background;
    if (bg != null) {
      canvas.drawRect(
        ui.Rect.fromLTWH(0, 0, outW.toDouble(), outH.toDouble()),
        ui.Paint()..color = bg,
      );
    }

    final tileW = proj.scale / n;
    final cache = <(int, int), ui.Image>{};
    var done = 0;
    final total = unique.length;

    try {
      // 低并发分批下载，全部按展开索引精确落位；任一块失败直接报错，绝不静默留白。
      for (var i = 0; i < unique.length; i += maxConcurrency) {
        final end = math.min(i + maxConcurrency, unique.length);
        final batch = unique.sublist(i, end);
        final images = await Future.wait<ui.Image>(
          batch.map((t) => _fetchTile(z, t.y, t.x)),
        );
        for (var k = 0; k < batch.length; k++) {
          cache[(batch[k].x, batch[k].y)] = images[k];
          done++;
          onProgress?.call('正在拼接底图 $done/$total');
        }
      }
      for (final t in tiles) {
        final img = cache[(t.ux % n, t.y)];
        if (img == null) {
          throw StateError('底图瓦片 z=$z x=${t.ux % n} y=${t.y} 获取失败');
        }
        final dx = proj.ox + (t.ux / n - proj.nxLeft) * proj.scale;
        final dy = proj.oy + (t.y / n - proj.nyTop) * proj.scale;
        canvas.drawImageRect(
          img,
          ui.Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
          ui.Rect.fromLTWH(dx, dy, tileW + 0.6, tileW + 0.6),
          ui.Paint()..filterQuality = ui.FilterQuality.medium,
        );
      }

      _drawVisitIcons(canvas, proj, visits, icons, outW: outW, outH: outH);
    } finally {
      for (final img in cache.values) {
        img.dispose();
      }
    }

    final picture = recorder.endRecording();
    return (
      image: await picture.toImage(outW, outH),
      projection: proj,
    );
  }

  Future<ui.Image> compose({
    required LatLngBounds bounds,
    required int outW,
    required int outH,
    required List<Visit> visits,
    double? worldCenterLng,
    double? centerLng,
    ui.Color? background = const ui.Color(0xFFE8F1F5),
    void Function(String)? onProgress,
  }) async {
    final r = await composeWithProjection(
      bounds: bounds,
      outW: outW,
      outH: outH,
      visits: visits,
      worldCenterLng: worldCenterLng,
      centerLng: centerLng,
      background: background,
      onProgress: onProgress,
    );
    return r.image;
  }

  // 天地图「浏览器端」Key 会校验 User-Agent：Dart http 默认的 Dart/3.x (dart:io)
  // 会被 WAF 以 403 / 301012「请使用浏览器访问」拦截，必须用浏览器样式请求头。
  static const String _browserUa =
      'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) '
      'AppleWebKit/605.1.15 (KHTML, like Gecko) '
      'Version/17.0 Mobile/15E148 Safari/604.1';

  Future<ui.Image> _fetchTile(int z, int y, int x) async {
    final layer = style == TileStyle.satellite ? 'img' : 'vec';
    Object? lastError;
    for (var attempt = 0; attempt < 3; attempt++) {
      // 重试时轮换节点，避免单节点抖动或频控。
      final server = (x + y + attempt * 3) % 8;
      final uri = Uri.parse(
        'https://t$server.tianditu.gov.cn/${layer}_w/wmts'
        '?SERVICE=WMTS&REQUEST=GetTile&VERSION=1.0.0'
        '&LAYER=$layer&STYLE=default&TILEMATRIXSET=w&FORMAT=tiles'
        '&TILEMATRIX=$z&TILEROW=$y&TILECOL=$x'
        '&tk=$tdMapKey',
      );
      try {
        final resp = await http
            .get(uri, headers: <String, String>{'User-Agent': _browserUa})
            .timeout(const Duration(seconds: 15));
        if (resp.statusCode != 200) {
          final detail = utf8
              .decode(resp.bodyBytes, allowMalformed: true)
              .replaceAll(RegExp(r'\s+'), ' ')
              .trim();
          final snippet = detail.substring(0, math.min(detail.length, 160));
          lastError = StateError(
            'HTTP ${resp.statusCode} ${snippet.isEmpty ? '-' : snippet}',
          );
        } else {
          final ct = resp.headers['content-type']?.toLowerCase() ?? '';
          if (ct.contains('json') || ct.contains('text/') || ct.contains('xml')) {
            throw StateError(
              '天地图返回错误：${utf8.decode(resp.bodyBytes, allowMalformed: true)}',
            );
          }
          final codec = await ui.instantiateImageCodec(resp.bodyBytes);
          final frame = await codec.getNextFrame();
          return frame.image;
        }
      } on StateError catch (e) {
        if (e.toString().contains('天地图返回错误')) rethrow;
        lastError = e;
      } catch (e) {
        lastError = e;
      }
      if (attempt < 2) {
        await Future<void>.delayed(Duration(milliseconds: 400 * (attempt + 1)));
      }
    }
    throw StateError('瓦片 z=$z x=$x y=$y 下载失败：$lastError（请检查 TD_MAP_KEY 与网络）');
  }

  void _drawVisitIcons(
    ui.Canvas canvas,
    TileProjection proj,
    List<Visit> visits,
    Map<String, ui.Image> icons, {
    required int outW,
    required int outH,
  }) {
    if (visits.isEmpty) return;
    // 相对 24pt 口径同比缩至 20pt（35 → 42），并加贴合水滴轮廓的白边。
    final size = (math.min(outW, outH) / 42.0).clamp(20.0, 42.0).toDouble();
    final haloPaint = ui.Paint()
      ..colorFilter = ui.ColorFilter.mode(
        const ui.Color(0xFFFFFFFF),
        ui.BlendMode.srcIn,
      );
    // 0.9pt（按 20pt 基准折算）细白边，与主地图 / 截图导出链路一致。
    final haloR = size * (0.9 / 20.0);
    for (final v in visits) {
      // 天地图 _w 为 CGCS2000/WGS84；境内足迹在腾讯地图记录为 GCJ-02，先反算回来。
      final wgs = v.isOverseas ? LatLng(v.lat, v.lng) : gcj02ToWgs84(v.lat, v.lng);
      final pt = proj.project(wgs.latitude, wgs.longitude);
      if (pt.dx < -size || pt.dx > outW + size || pt.dy < -size || pt.dy > outH + size) {
        continue;
      }
      final icon = icons[v.placeCategory.key];
      if (icon == null) continue;
      final anchorY = pt.dy - size * 0.94;
      final srcRect =
          ui.Rect.fromLTWH(0, 0, icon.width.toDouble(), icon.height.toDouble());
      final dest =
          ui.Rect.fromLTWH(pt.dx - size / 2.0, anchorY, size, size);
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
}

const double _gcjA = 6378245.0;
const double _gcjEe = 0.00669342162296594323;

bool _outOfChina(double lat, double lng) =>
    lng < 72.004 || lng > 137.8347 || lat < 0.8293 || lat > 55.8271;

double _transformLat(double x, double y) {
  var ret = -100.0 + 2.0 * x + 3.0 * y + 0.2 * y * y +
      0.1 * x * y + 0.2 * math.sqrt(x.abs());
  ret += (20.0 * math.sin(6.0 * x * math.pi) +
          20.0 * math.sin(2.0 * x * math.pi)) *
      2.0 / 3.0;
  ret += (20.0 * math.sin(y * math.pi) +
          40.0 * math.sin(y / 3.0 * math.pi)) *
      2.0 / 3.0;
  ret += (160.0 * math.sin(y / 12.0 * math.pi) +
          320 * math.sin(y * math.pi / 30.0)) *
      2.0 / 3.0;
  return ret;
}

double _transformLng(double x, double y) {
  var ret = 300.0 + x + 2.0 * y + 0.1 * x * x +
      0.1 * x * y + 0.1 * math.sqrt(x.abs());
  ret += (20.0 * math.sin(6.0 * x * math.pi) +
          20.0 * math.sin(2.0 * x * math.pi)) *
      2.0 / 3.0;
  ret += (20.0 * math.sin(x * math.pi) +
          40.0 * math.sin(x / 3.0 * math.pi)) *
      2.0 / 3.0;
  ret += (150.0 * math.sin(x / 12.0 * math.pi) +
          300.0 * math.sin(x / 30.0 * math.pi)) *
      2.0 / 3.0;
  return ret;
}

/// 境内腾讯 GCJ-02 坐标反算为天地图使用的 CGCS2000/WGS84 坐标。
LatLng gcj02ToWgs84(double lat, double lng) {
  if (_outOfChina(lat, lng)) return LatLng(lat, lng);
  var dLat = _transformLat(lng - 105.0, lat - 35.0);
  var dLng = _transformLng(lng - 105.0, lat - 35.0);
  final radLat = lat / 180.0 * math.pi;
  var magic = math.sin(radLat);
  magic = 1 - _gcjEe * magic * magic;
  final sqrtMagic = math.sqrt(magic);
  dLat = (dLat * 180.0) /
      ((_gcjA * (1 - _gcjEe)) / (magic * sqrtMagic) * math.pi);
  dLng = (dLng * 180.0) / (_gcjA / sqrtMagic * math.cos(radLat) * math.pi);
  return LatLng(lat - dLat, lng - dLng);
}

/// WGS84（系统定位）转境内腾讯地图使用的 GCJ-02；境外原样返回。
LatLng wgs84ToGcj02(double lat, double lng) {
  if (_outOfChina(lat, lng)) return LatLng(lat, lng);
  var dLat = _transformLat(lng - 105.0, lat - 35.0);
  var dLng = _transformLng(lng - 105.0, lat - 35.0);
  final radLat = lat / 180.0 * math.pi;
  var magic = math.sin(radLat);
  magic = 1 - _gcjEe * magic * magic;
  final sqrtMagic = math.sqrt(magic);
  dLat = (dLat * 180.0) /
      ((_gcjA * (1 - _gcjEe)) / (magic * sqrtMagic) * math.pi);
  dLng = (dLng * 180.0) / (_gcjA / sqrtMagic * math.cos(radLat) * math.pi);
  return LatLng(lat + dLat, lng + dLng);
}
