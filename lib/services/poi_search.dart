import 'dart:convert';

import 'package:http/http.dart' as http;

import '../config.dart';

class PoiResult {
  final String title;
  final String address;
  final double lat;
  final double lng;
  final String city; // ad_info.city
  final String nation; // ad_info.nation

  const PoiResult({
    required this.title,
    required this.address,
    required this.lat,
    required this.lng,
    this.city = '',
    this.nation = '',
  });
}

class PoiSearch {
  ///境内搜索：默认全国范围 region(全国)。腾讯地点搜索接口只覆盖中国大陆 POI，
  ///输入带城市名的关键词（如「温州博物馆」）即可直接命中目标城市，无需范围开关。
  ///nearby 只用于逆地理编码失败时按坐标兜底，已不再作为主搜索方式。
  Future<List<PoiResult>> search({
    required String keyword,
    required double lat,
    required double lng,
  }) async {
    if (appMapKey.isEmpty || appMapKey.startsWith('Please apply')) {
      throw StateError(
        '请先配置腾讯地图 Key：本地用 --dart-define=TMAP_KEY=你的Key；CI 用 GitHub Secrets',
      );
    }
    final uri = Uri.https(
      'apis.map.qq.com',
      '/ws/place/v1/search',
      <String, String>{
        'key': appMapKey,
        'keyword': keyword,
        'boundary': 'region(全国)',
        'page_size': '10',
        'output': 'json',
      },
    );
    final response = await http.get(uri).timeout(const Duration(seconds: 10));
    // 不依赖服务器 Content-Type：腾讯接口有时不带 charset，直接用 utf8 解原始字节。
    final body = jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    if (body['status'] != 0) {
      throw StateError(body['message']?.toString() ?? '搜索失败');
    }
    final raw = body['data'];
    // region(全国) 在无高权重结果时会返回各城市统计 cluster 而非 POI 列表。
    // 这种情况提示用户把城市名写进关键词，避免看起来像"没结果"。
    if ((raw == null || (raw as List<dynamic>).isEmpty) &&
        body['cluster'] is List && (body['cluster'] as List<dynamic>).isNotEmpty) {
      throw StateError('结果太多，请在关键词前加上城市名，例如「温州博物馆」再搜');
    }
    final data = raw as List<dynamic>? ?? <dynamic>[];
    return data.map((item) {
      final m = item as Map<String, dynamic>;
      final location = m['location'] as Map<String, dynamic>;
      final ad = m['ad_info'] as Map<String, dynamic>?;
      return PoiResult(
        title: m['title']?.toString() ?? '',
        address: m['address']?.toString() ?? '',
        lat: (location['lat'] as num).toDouble(),
        lng: (location['lng'] as num).toDouble(),
        city: ad?['city']?.toString() ?? '',
        nation: ad?['nation']?.toString() ?? '',
      );
    }).toList();
  }
}
