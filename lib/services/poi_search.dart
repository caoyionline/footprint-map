import 'dart:convert';

import 'package:http/http.dart' as http;

import '../config.dart';

class PoiResult {
  final String title;
  final String address;
  final double lat;
  final double lng;
  final String city; //  suggestion.city（为空时用 district 兜底）
  final String nation; // 境内接口固定中国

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
  ///境内全国关键词搜索。
  ///用 suggestion 接口而不是 region(全国) 的 search：后者在结果分散于多城时
  ///只返回城市 cluster，会逼用户先输城市名；suggestion 默认全国范围，
  ///直接返回候选 POI，且每条自带 city，正好用于结果列表右列。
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
      '/ws/place/v1/suggestion',
      <String, String>{
        'key': appMapKey,
        'keyword': keyword,
        'page_size': '20',
        'page_index': '1',
        'address_format': 'short',
        'output': 'json',
      },
    );
    final response = await http.get(uri).timeout(const Duration(seconds: 10));
    // 腾讯接口有时不写 charset，直接解原始字节更稳。
    final body = jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    if (body['status'] != 0) {
      throw StateError(body['message']?.toString() ?? '搜索失败');
    }
    final raw = body['data'] as List<dynamic>? ?? <dynamic>[];
    final results = <PoiResult>[];
    final seen = <String>{};
    for (final item in raw) {
      final m = item as Map<String, dynamic>;
      // type=4 是行政区划，不是具体地点，结果列表里不展示。
      if (m['type'] == 4) continue;
      final location = m['location'] as Map<String, dynamic>?;
      if (location == null) continue;
      final title = m['title']?.toString().trim() ?? '';
      if (title.isEmpty) continue;
      final city = (m['city']?.toString() ?? m['district']?.toString() ?? '').trim();
      final dedupeKey = '$title|$city';
      if (!seen.add(dedupeKey)) continue;
      results.add(PoiResult(
        title: title,
        address: m['address']?.toString() ?? '',
        lat: (location['lat'] as num).toDouble(),
        lng: (location['lng'] as num).toDouble(),
        city: city,
        nation: '中国',
      ));
    }
    return results;
  }
}
