import 'dart:convert';

import 'package:http/http.dart' as http;

import '../config.dart';

/// 逆地址解析结果（坐标 -> 国家/城市/地址）。
class PlaceHint {
  const PlaceHint({this.nation = '', this.city = '', this.address = ''});

  final String nation;
  final String city;
  final String address;

  bool get isEmpty => nation.isEmpty && city.isEmpty && address.isEmpty;
}

/// 将接口返回的行政名归一化为"城市级"，去掉区/町/区域等过细层级与行政后缀。
/// 返回空串表示这一级太细、应继续从上一级里找，避免把"东京港区域"当成城市。
String normalizeCity(String raw) {
  var c = raw.trim();
  if (c.isEmpty) return '';
  // 过细的区域级：港区 / XX区域 / 町 / 丁目 等，视为非城市，交给上一级。
  if (RegExp(r'(区域|港区|区$|町$|丁目$|街道$)').hasMatch(c)) return '';
  // 去掉行政区后缀，保留城市主名：东京都->东京、首尔特别市->首尔、温州市->温州。
  c = c.replaceAll(RegExp(r'(特别行政区|自治区|特别市|省|市|都|府|县|州)$'), '');
  // 去掉"港/湾"等方位尾缀：东京港->东京。
  c = c.replaceAll(RegExp(r'(港|湾)$'), '');
  return c.trim();
}

/// 按境内/境外挑选最合适的城市级字段。
String pickCity(Map<String, dynamic> ac, {required bool overseas}) {
  final keys = overseas
      ? <String>['city', 'ad_level_2', 'ad_level_1', 'province']
      : <String>['city', 'ad_level_1', 'province'];
  for (final k in keys) {
    final raw = (ac[k] ?? '').toString().trim();
    if (raw.isEmpty) continue;
    final city = normalizeCity(raw);
    if (city.isNotEmpty) return city;
  }
  return '';
}

/// 根据经纬度反推所在国家与城市。
///
/// 腾讯 /ws/geocoder/v1 会自动判断坐标位置：境内用国内数据（返回省市区），
/// 境外自动切海外服务（返回 nation + ad_level_1~5）。统一用 language=cn 取中文。
/// 境内坐标按 GCJ-02 传入即可；境外是 WGS84，海外接口同样接受 WGS84。
/// 城市一律归一化到"市级"（如东京），不返回"东京港区域"这类过细区域。
class ReverseGeocoder {
  ReverseGeocoder._();
  static final instance = ReverseGeocoder._();

  static const _endpoint = 'https://apis.map.qq.com/ws/geocoder/v1/';

  /// [lat]/[lng] 为该点实际坐标系的经纬度。
  /// [overseas] 仅用于境内兜底：反推不到国家时，境内固定填「中国」，境外留空让用户选。
  Future<PlaceHint> lookup({
    required double lat,
    required double lng,
    required bool overseas,
  }) async {
    if (appMapKey.isEmpty || appMapKey.startsWith('Please apply')) {
      throw StateError('未配置地图 Key，无法反推位置');
    }
    final uri = Uri.https(
      'apis.map.qq.com',
      '/ws/geocoder/v1/',
      <String, String>{
        'location': '${lat.toStringAsFixed(6)},${lng.toStringAsFixed(6)}',
        'key': appMapKey,
        'language': 'cn',
        'output': 'json',
      },
    );
    final response = await http.get(uri).timeout(const Duration(seconds: 8));
    final body = jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    if (body['status'] != 0) {
      throw StateError(body['message']?.toString() ?? '位置反推失败');
    }
    final result = body['result'] as Map<String, dynamic>? ?? <String, dynamic>{};
    final ac = result['address_component'] as Map<String, dynamic>? ?? <String, dynamic>{};
    final adInfo = result['ad_info'] as Map<String, dynamic>? ?? <String, dynamic>{};

    // 国家：海外接口在 address_component.nation / ad_info.nation；境内默认中国。
    var nation = (ac['nation'] ?? adInfo['nation'] ?? '').toString().trim();
    // 城市：统一取"市级"，不返回区/町/区域等过细层级。
    var city = pickCity(ac, overseas: overseas);
    final address = (result['address'] ?? '').toString().trim();

    if (nation.isEmpty && !overseas) {
      nation = '中国';
      if (city.isEmpty) city = normalizeCity((ac['province'] ?? '').toString());
    }
    return PlaceHint(nation: nation, city: city, address: address);
  }
}
