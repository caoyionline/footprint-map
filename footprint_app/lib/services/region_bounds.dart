import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_tencent_map/flutter_tencent_map.dart';
import 'package:http/http.dart' as http;

import '../config.dart';
import '../data/bounds.dart';
import '../data/locations.dart';
import '../models/visit.dart';
import 'reverse_geocode.dart';

/// 导出渲染方式：城市/国家用已验证的单屏截图，世界/自选区域用天地图瓦片真导出。
enum RegionRenderMode { screenshot, tiles }

/// 导出级别：决定相框上方统计文案的措辞。
enum RegionLevel { city, country, world, custom }

/// 导出取景的地理范围解析结果。
class RegionScope {
  const RegionScope({
    required this.label,
    required this.level,
    required this.bounds,
    required this.visits,
    this.worldCenterLng,
    this.renderMode = RegionRenderMode.screenshot,
    this.extremeZoom = false,
    this.landscapeShot = false,
    this.cityBoundary = const [],
    this.customCenterLng,
    required this.wide,
  });

  /// 用于相框标题的范围名（如「温州」「日本」「世界」）。
  final String label;

  /// 导出级别，用于选择相框上方的统计文案。
  final RegionLevel level;
  final LatLngBounds bounds;

  /// 落在该范围内的足迹（用于统计文案与「全部标记」并集）。
  final List<Visit> visits;

  /// 非空时表示经度环绕 360° 的完整世界图，并以该经度为画面中心。
  final double? worldCenterLng;

  /// 底图渲染链路。
  final RegionRenderMode renderMode;

  /// 极宽国家（俄罗斯）专用：相机推到比例尺极值，固定 3:2 横版，
  /// 一张图内装下多少算多少，不做全境留白扩展。
  final bool extremeZoom;

  /// 横版取景（中国、美国、加拿大等）：导出时临时横屏单屏截图，
  /// 让 minZoom=3 下也能一屏装下「全境 + 四边约 10% 留白」。
  final bool landscapeShot;

  /// 境内城市的行政轮廓（GCJ-02），用于导出图轮廓外压暗与细金边线。
  final List<List<LatLng>> cityBoundary;

  /// 自选区域的展开经度中心（可落在 [-180,180] 之外，用于跨日界线框选）。
  final double? customCenterLng;

  /// 相框横竖：true = 3:2 横版，false = 2:3 竖版。
  /// 由行政范围本身形状一次判定，后续截图/瓦片与相框共用同一结果。
  final bool wide;
}

/// 自选区域框选结果：bounds 的经度允许展开到 [-180,180] 之外，
/// centerLng 为该展开范围的投影中心经度。
typedef CustomRegionSelection = ({LatLngBounds bounds, double centerLng});

/// 墨卡托 Y（弧度），与经度弧度同尺度，用于精确计算地图区域宽高比。
double mercY(double lat) {
  final clamped = lat.clamp(-85.0, 85.0).toDouble();
  return math.log(math.tan(math.pi / 4 + clamped * math.pi / 360));
}

double latFromMercY(double y) =>
    (2 * math.atan(math.exp(y)) - math.pi / 2) * 180 / math.pi;

/// 将经度展开到距 [near] 不超过 180° 的连续坐标，支持跨 ±180° 的框选。
double unwrapLngNear(double lng, double near) =>
    near + (((lng - near + 180.0) % 360.0 + 360.0) % 360.0 - 180.0);

/// 由四个边界值构造 LatLngBounds。
LatLngBounds makeBounds(double south, double west, double north, double east) =>
    LatLngBounds(
      southwest: LatLng(south, west),
      northeast: LatLng(north, east),
    );

/// 把范围按目标宽高比（3:2 或 2:3）扩展，并在四边留白。
/// [margin] 为单边留白比例（如 0.14 表示每边留 14%）。
LatLngBounds fitAspect(
  LatLngBounds b, {
  required double aspect,
  double margin = 0.14,
}) {
  final west = b.southwest.longitude * math.pi / 180;
  final east = b.northeast.longitude * math.pi / 180;
  final sy = mercY(b.southwest.latitude);
  final ny = mercY(b.northeast.latitude);
  var w = (east - west).abs();
  var h = (ny - sy).abs();
  if (w < 0.0005) w = 0.0005;
  if (h < 0.0005) h = 0.0005;
  if (w / h < aspect) {
    w = h * aspect;
  } else {
    h = w / aspect;
  }
  final factor = 1 + 2 * margin;
  w *= factor;
  h *= factor;
  final cx = (west + east) / 2;
  final cy = (sy + ny) / 2;
  return makeBounds(
    latFromMercY(cy - h / 2),
    (cx - w / 2) * 180 / math.pi,
    latFromMercY(cy + h / 2),
    (cx + w / 2) * 180 / math.pi,
  );
}

/// 合并多个矩形，并强制包含全部足迹点。
LatLngBounds unionBounds(LatLngBounds a, LatLngBounds b) => makeBounds(
      math.min(a.southwest.latitude, b.southwest.latitude),
      math.min(a.southwest.longitude, b.southwest.longitude),
      math.max(a.northeast.latitude, b.northeast.latitude),
      math.max(a.northeast.longitude, b.northeast.longitude),
    );

LatLngBounds boundsOfPoints(Iterable<LatLng> points) {
  var south = 90.0;
  var north = -90.0;
  var west = 180.0;
  var east = -180.0;
  var has = false;
  for (final p in points) {
    has = true;
    south = math.min(south, p.latitude);
    north = math.max(north, p.latitude);
    west = math.min(west, p.longitude);
    east = math.max(east, p.longitude);
  }
  if (!has) return makeBounds(28.0, 115.0, 32.0, 123.0);
  return makeBounds(south, west, north, east);
}

/// 把足迹点并入矩形，返回扩展后的矩形。
LatLngBounds includeVisits(LatLngBounds b, Iterable<Visit> visits) {
  var out = b;
  for (final v in visits) {
    out = unionBounds(out, makeBounds(v.lat, v.lng, v.lat, v.lng));
  }
  return out;
}

/// 根据位置反推结果与坐标范围，解析城市/国家/世界的取景边界。
class RegionBounds {
  static const double _aspectWide = 3 / 2;
  static const double _aspectTall = 2 / 3;

  /// 由行政范围本身的形状决定横版 3:2 还是竖版 2:3。
  /// 接近方形时倾向竖版（拍立得感），只有明显东西向延展才用横版；
  /// 这样新增远处足迹也不会把国家横竖比例带偏。
  static double aspectFor(LatLngBounds b) {
    final w = (b.northeast.longitude - b.southwest.longitude) * math.pi / 180;
    final h = mercY(b.northeast.latitude) - mercY(b.southwest.latitude);
    return h > 0 && w / h < 1.15 ? _aspectTall : _aspectWide;
  }

  /// 城市范围：以锚点所在城市为中心，境内用区县中心点推外接范围，
  /// 境外用锚点周边默认跨度，最后并入该城市所有足迹。
  static Future<RegionScope> city(LatLng anchor, List<Visit> visits) async {
    String nation = '';
    String city = '';
    try {
      final hint = await ReverseGeocoder.instance.lookup(
        lat: anchor.latitude,
        lng: anchor.longitude,
        overseas: _looksOverseas(anchor.latitude, anchor.longitude),
      );
      nation = hint.nation;
      city = normalizeCity(hint.city);
    } catch (_) {
      // 离线或额度不足时退化为锚点周边范围。
    }
    if (city.isEmpty) city = '当前位置';

    List<List<LatLng>> boundary = const [];
    LatLngBounds base;
    if (nation == '中国' || (!nation.isEmpty && _isChinaName(nation))) {
      final detail = await _chinaCityBounds(city, anchor);
      base = detail.bounds;
      boundary = detail.rings;
    } else {
      base = makeBounds(
        anchor.latitude - 0.45,
        anchor.longitude - 0.70,
        anchor.latitude + 0.45,
        anchor.longitude + 0.70,
      );
    }
    final inRegion = _visitsInBounds(visits, base, city: city);
    final raw = includeVisits(base, inRegion);
    final wide = aspectFor(base) >= _aspectWide;
    return RegionScope(
      label: city,
      level: RegionLevel.city,
      bounds: fitAspect(raw, aspect: wide ? _aspectWide : _aspectTall, margin: 0.14),
      visits: inRegion,
      renderMode: RegionRenderMode.screenshot,
      cityBoundary: boundary,
      wide: wide,
    );
  }

  /// 国家范围：以锚点所在国家为准，使用内置 ISO 外接框；
  /// 未收录国家退化为锚点周边＋该国足迹范围。
  static Future<RegionScope> country(LatLng anchor, List<Visit> visits) async {
    String nation = '';
    try {
      final hint = await ReverseGeocoder.instance.lookup(
        lat: anchor.latitude,
        lng: anchor.longitude,
        overseas: _looksOverseas(anchor.latitude, anchor.longitude),
      );
      nation = hint.nation;
    } catch (_) {}
    if (nation.isEmpty) {
      nation = _looksOverseas(anchor.latitude, anchor.longitude) ? '境外' : '中国';
    }
    final code = _countryCode(nation);
    final box = code == null ? null : countryBBoxes[code];
    final base = box == null
        ? makeBounds(
            anchor.latitude - 4,
            anchor.longitude - 6,
            anchor.latitude + 4,
            anchor.longitude + 6,
          )
        : makeBounds(box[1], box[0], box[3], box[2]);
    // 国家导出只纳入「国家字段」确属目标国家的足迹：中国外接框覆盖冲绳，
    // 不能再用矩形命中把日本冲绳算进中国。字段缺失的旧数据按坐标反推国家。
    final inRegion = await _countryVisits(nation, visits);
    // 俄罗斯东西跨度过大，缩放极值下仍无法一屏装下全境：
    // 按用户约定仍走截图，固定横版、比例尺极值，能放下多少算多少。
    if (code == 'RU') {
      return RegionScope(
        label: nation,
        level: RegionLevel.country,
        bounds: base,
        visits: inRegion,
        renderMode: RegionRenderMode.screenshot,
        extremeZoom: true,
        wide: true,
      );
    }
    final wide = aspectFor(base) >= _aspectWide;
    return RegionScope(
      label: nation,
      level: RegionLevel.country,
      bounds: fitAspect(base, aspect: wide ? _aspectWide : _aspectTall, margin: 0.10),
      visits: inRegion,
      renderMode: RegionRenderMode.screenshot,
      // 横版国家（中国、美国、加拿大等）临时横屏截图；竖版国家维持竖屏。
      landscapeShot: wide,
      wide: wide,
    );
  }

  /// 世界范围：完整 360° 经度，太平洋居中（中心 150°E，接缝在大西洋），
  /// 3:2 横版相框，1.4:1 世界图完整居中、左右留白；全部足迹按真实坐标投影。
  static RegionScope world(List<Visit> visits) {
    return RegionScope(
      label: '世界',
      level: RegionLevel.world,
      bounds: makeBounds(-78, -180, 78, 180),
      visits: visits,
      worldCenterLng: 150.0,
      renderMode: RegionRenderMode.tiles,
      wide: true,
    );
  }

  /// 用户手框区域：横竖严格按选框本身的墨卡托宽高比决定（宽 ≥ 高即横版 3:2，
  /// 高 > 宽即竖版 2:3），并入框内全部足迹并留白。
  /// [selected] 的经度允许展开到 [-180,180] 之外，[centerLng] 为其展开中心经度。
  static RegionScope custom(
    LatLngBounds selected,
    List<Visit> visits, {
    double? centerLng,
  }) {
    final refLng = centerLng ??
        (selected.southwest.longitude + selected.northeast.longitude) / 2.0;
    final inRegion = _visitsInBounds(visits, selected, centerLng: refLng);
    final spanX =
        (selected.northeast.longitude - selected.southwest.longitude) * math.pi / 180;
    final spanY =
        mercY(selected.northeast.latitude) - mercY(selected.southwest.latitude);
    final wide = spanX >= spanY;
    final raw = includeVisits(selected, inRegion);
    return RegionScope(
      label: '自选区域',
      level: RegionLevel.custom,
      bounds: fitAspect(raw, aspect: wide ? _aspectWide : _aspectTall, margin: 0.14),
      visits: inRegion,
      renderMode: RegionRenderMode.tiles,
      customCenterLng: refLng,
      wide: wide,
    );
  }

  static bool _looksOverseas(double lat, double lng) =>
      lat < 17 || lat > 54 || lng < 72 || lng > 136;

  static bool _isChinaName(String s) =>
      s.contains('中国') || s.contains('中华人民共和国');

  static String? _countryCode(String name) {
    // 精确匹配优先：否则「中国」会先命中按拼音排序在前的「澳门（中国）→MO」，
    // 而 bounds.dart 没有 MO 的外接框，导致中国退化成锚点附近小框。
    for (final o in builtInCountries) {
      if (o.name == name) return o.code;
    }
    for (final o in builtInCountries) {
      if (name.contains(o.name) || o.name.contains(name)) {
        return o.code;
      }
    }
    return null;
  }

  static List<Visit> _visitsInBounds(
    List<Visit> visits,
    LatLngBounds b, {
    String? city,
    String? nation,
    double? centerLng,
  }) {
    return visits.where((v) {
      final lng = centerLng == null ? v.lng : unwrapLngNear(v.lng, centerLng);
      final hit = b.contains(LatLng(v.lat, lng));
      if (hit) return true;
      if (city != null && city != '当前位置' && v.city.trim() == city) return true;
      if (nation != null && nation != '境外' && v.nation.trim() == nation) return true;
      return false;
    }).toList(growable: false);
  }

  /// 国家级足迹筛选：严格按 nation 字段匹配目标国家，字段为空时按坐标反推。
  /// 不再用外接矩形命中，避免中国外接框把冲绳（日本）等邻国足迹纳入。
  static Future<List<Visit>> _countryVisits(
    String nation,
    List<Visit> visits,
  ) async {
    final target = nation.trim();
    final out = <Visit>[];
    for (final v in visits) {
      var vn = v.nation.trim();
      if (vn.isEmpty) {
        try {
          final hint = await ReverseGeocoder.instance.lookup(
            lat: v.lat,
            lng: v.lng,
            overseas: _looksOverseas(v.lat, v.lng),
          );
          vn = hint.nation.trim();
        } catch (_) {
          vn = '';
        }
      }
      if (vn.isNotEmpty && _nationMatches(vn, target)) out.add(v);
    }
    return out;
  }

  static bool _nationMatches(String a, String b) {
    if (a == b) return true;
    // 中国香港/中国澳门/中国台湾均为中国的一部分，导出「中国」时一并计入。
    const chinaNames = <String>{
      '中国',
      '中华人民共和国',
      '中国香港',
      '香港(中国)',
      '香港（中国）',
      '香港',
      '中国澳门',
      '澳门(中国)',
      '澳门（中国）',
      '澳门',
      '中国台湾',
      '台湾(中国)',
      '台湾（中国）',
      '台湾',
    };
    if (b == '中国' && chinaNames.contains(a)) return true;
    if (a == '中国' && chinaNames.contains(b)) return true;
    return false;
  }

  /// 境内城市：通过腾讯行政区划接口取该市所有区县中心，得出近似城市外接范围；
  /// 同时取该市行政轮廓点串，供导出图叠加暖金边界与外侧柔暗蒙版。
  static Future<({LatLngBounds bounds, List<List<LatLng>> rings})>
      _chinaCityBounds(
    String city,
    LatLng anchor,
  ) async {
    final fallback = makeBounds(
      anchor.latitude - 0.35,
      anchor.longitude - 0.45,
      anchor.latitude + 0.35,
      anchor.longitude + 0.45,
    );
    const empty = <List<LatLng>>[];
    if (appMapKey.isEmpty || appMapKey.startsWith('Please apply')) {
      return (bounds: fallback, rings: empty);
    }
    try {
      final uri = Uri.https('apis.map.qq.com', '/ws/district/v1/search', <String, String>{
        'keyword': city,
        'key': appMapKey,
        'output': 'json',
      });
      final resp = await http.get(uri).timeout(const Duration(seconds: 6));
      final body = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
      if (body['status'] != 0) return (bounds: fallback, rings: empty);
      final outer = body['result'] as List<dynamic>?;
      if (outer == null || outer.isEmpty) {
        return (bounds: fallback, rings: empty);
      }
      final firstGroup = outer.first as List<dynamic>?;
      if (firstGroup == null || firstGroup.isEmpty) {
        return (bounds: fallback, rings: empty);
      }
      String? districtId;
      for (final item in firstGroup) {
        final m = item as Map<String, dynamic>;
        if ((m['level'] ?? 2) == 2 || districtId == null) {
          districtId = m['id']?.toString();
          if (m['level'] == 2) break;
        }
      }
      if (districtId == null) return (bounds: fallback, rings: empty);

      // 轮廓接口仅支持 keyword 为单个 adcode，因此用上一步得到的区划代码再查一次。
      final rings = await _cityBoundary(districtId);

      final childUri = Uri.https(
        'apis.map.qq.com',
        '/ws/district/v1/getchildren',
        <String, String>{
          'id': districtId,
          'key': appMapKey,
          'output': 'json',
        },
      );
      final childResp = await http.get(childUri).timeout(const Duration(seconds: 6));
      final childBody =
          jsonDecode(utf8.decode(childResp.bodyBytes)) as Map<String, dynamic>;
      if (childBody['status'] != 0) return (bounds: fallback, rings: rings);
      final groups = childBody['result'] as List<dynamic>?;
      final children = groups == null || groups.isEmpty
          ? <dynamic>[]
          : (groups.first as List<dynamic>? ?? <dynamic>[]);
      final pts = <LatLng>[];
      for (final item in children) {
        final loc = (item as Map<String, dynamic>)['location'] as Map<String, dynamic>?;
        if (loc == null) continue;
        pts.add(LatLng((loc['lat'] as num).toDouble(), (loc['lng'] as num).toDouble()));
      }
      if (pts.isEmpty) return (bounds: fallback, rings: rings);
      var b = boundsOfPoints(pts);
      // 区县中心到行政边界仍有距离，四边补 0.25° 缓冲。
      b = makeBounds(
        b.southwest.latitude - 0.25,
        b.southwest.longitude - 0.25,
        b.northeast.latitude + 0.25,
        b.northeast.longitude + 0.25,
      );
      return (bounds: unionBounds(b, fallback), rings: rings);
    } catch (_) {
      return (bounds: fallback, rings: empty);
    }
  }

  /// 腾讯行政区划轮廓：polygon 为数组，每项一个多边形，
  /// 点串格式 `[经度, 纬度, 经度, 纬度, ...]`（或 `[[经度, 纬度], ...]`）。
  static Future<List<List<LatLng>>> _cityBoundary(String adcode) async {
    try {
      final uri = Uri.https('apis.map.qq.com', '/ws/district/v1/search', <String, String>{
        'keyword': adcode,
        'get_polygon': '1',
        'key': appMapKey,
        'output': 'json',
      });
      final resp = await http.get(uri).timeout(const Duration(seconds: 6));
      final body = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
      if (body['status'] != 0) return const [];
      final outer = body['result'] as List<dynamic>?;
      if (outer == null || outer.isEmpty) return const [];
      final firstGroup = outer.first as List<dynamic>?;
      if (firstGroup == null || firstGroup.isEmpty) return const [];
      final first = firstGroup.first as Map<String, dynamic>?;
      final raw = first?['polygon'] as List<dynamic>?;
      if (raw == null || raw.isEmpty) return const [];
      final rings = <List<LatLng>>[];
      for (final part in raw) {
        if (part is! List) continue;
        final pts = <LatLng>[];
        if (part.isNotEmpty && part.first is num) {
          for (var i = 0; i + 1 < part.length; i += 2) {
            pts.add(LatLng((part[i + 1] as num).toDouble(), (part[i] as num).toDouble()));
          }
        } else {
          for (final pair in part) {
            if (pair is List && pair.length >= 2 && pair[0] is num && pair[1] is num) {
              pts.add(LatLng((pair[1] as num).toDouble(), (pair[0] as num).toDouble()));
            }
          }
        }
        if (pts.length >= 3) rings.add(pts);
      }
      return rings;
    } catch (_) {
      return const [];
    }
  }
}
