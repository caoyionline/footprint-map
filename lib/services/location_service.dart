import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../data/locations.dart';

/// 国家/城市选项服务。
///
/// 设计：内置数据优先（离线立即可用，拼音排序），后台静默联网拉取线上最新
/// 国家列表并缓存到 App 文档目录；拉取成功则合并更新，失败保留内置数据。
/// 这样既满足「联网更新」，又不牺牲本地优先、无自建服务器的核心定位。
class LocationService {
  LocationService._();
  static final instance = LocationService._();

  static const _remoteCountryUrl =
      'https://raw.githubusercontent.com/dengliyan/country-list/master/countryList.json';
  static const _cacheFile = 'countries_cache.json';

  List<LocationOption> _countries = builtInCountries;

  /// 当前国家列表（内置 + 已成功缓存/联网更新的结果）。
  List<LocationOption> get countries => _countries;

  /// 从缓存或内置数据初始化，不阻塞 UI。
  Future<void> load() async {
    final cached = await _readCache();
    if (cached != null && cached.isNotEmpty) _countries = cached;
  }

  /// 后台联网刷新国家列表。成功返回 true 并更新内存 + 缓存；失败返回 false。
  Future<bool> refreshCountries() async {
    try {
      final response =
          await http.get(Uri.parse(_remoteCountryUrl)).timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) return false;
      final body = jsonDecode(utf8.decode(response.bodyBytes)) as List<dynamic>;
      final list = <LocationOption>[];
      for (final item in body) {
        final m = item as Map<String, dynamic>;
        final name = (m['name_zh'] ?? '').toString().trim();
        if (name.isEmpty) continue;
        list.add(LocationOption(
          name,
          (m['pinyin'] ?? '').toString().trim(),
          (m['short_upper'] ?? '').toString().trim(),
        ));
      }
      if (list.isEmpty) return false;
      list.sort((a, b) => a.pinyin.compareTo(b.pinyin));
      _countries = list;
      await _writeCache(list);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<File> _cachePath() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/$_cacheFile');
  }

  Future<List<LocationOption>?> _readCache() async {
    try {
      final file = await _cachePath();
      if (!await file.exists()) return null;
      final body = jsonDecode(await file.readAsString()) as List<dynamic>;
      return body
          .map((e) => LocationOption(
                e['name'] as String,
                e['pinyin'] as String? ?? '',
                e['code'] as String? ?? '',
              ))
          .toList();
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeCache(List<LocationOption> list) async {
    try {
      final file = await _cachePath();
      await file.writeAsString(jsonEncode(
        list
            .map((e) => {'name': e.name, 'pinyin': e.pinyin, 'code': e.code})
            .toList(),
      ));
    } catch (_) {
      // 缓存失败不影响内存中的结果
    }
  }
}
