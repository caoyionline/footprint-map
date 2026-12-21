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

/// 根据经纬度反推所在国家与城市。
///
/// 腾讯 /ws/geocoder/v1 会自动判断坐标位置：境内用国内数据（返回省市区），
/// 境外自动切海外服务（返回 nation + ad_level_1~5）。统一用 language=cn 取中文。
/// 境内坐标按 GCJ-02 传入即可；境外是 WGS84，海外接口同样接受 WGS84。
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
    // 城市：境内用 city；境外海外接口 city 在 ad_level_3（市），逐级兜底。
    var city = (ac['city'] ?? '').toString().trim();
    if (city.isEmpty) {
      city = (ac['ad_level_3'] ?? ac['ad_level_2'] ?? ac['ad_level_1'] ?? '').toString().trim();
    }
    final address = (result['address'] ?? '').toString().trim();

    if (nation.isEmpty && !overseas) {
      nation = '中国';
      if (city.isEmpty) city = (ac['province'] ?? '').toString().trim();
    }
    return PlaceHint(nation: nation, city: city, address: address);
  }
}
