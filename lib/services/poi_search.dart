import 'dart:convert';

import 'package:http/http.dart' as http;

import '../config.dart';

class PoiResult {
  final String title;
  final String address;
  final double lat;
  final double lng;

  const PoiResult({
    required this.title,
    required this.address,
    required this.lat,
    required this.lng,
  });
}

class PoiSearch {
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
        'boundary': 'nearby($lat,$lng,3000,1)',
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
    final data = body['data'] as List<dynamic>? ?? <dynamic>[];
    return data.map((item) {
      final m = item as Map<String, dynamic>;
      final location = m['location'] as Map<String, dynamic>;
      return PoiResult(
        title: m['title']?.toString() ?? '',
        address: m['address']?.toString() ?? '',
        lat: (location['lat'] as num).toDouble(),
        lng: (location['lng'] as num).toDouble(),
      );
    }).toList();
  }
}
