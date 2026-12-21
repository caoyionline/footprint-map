import 'package:flutter_tencent_map/flutter_tencent_map.dart';

import '../models/visit.dart';

///按地点分类取对应的彩色水滴图标，进程内缓存避免重复解码。
class MarkerIcons {
  static final Map<String, BitmapDescriptor> _cache = {};

  static BitmapDescriptor icon(PlaceCategory category) {
    final key = category.key;
    return _cache.putIfAbsent(
      key,
      () => BitmapDescriptor.fromAsset('assets/markers/marker_$key.png'),
    );
  }

  static BitmapDescriptor iconFor(String categoryKey) =>
      icon(PlaceCategory.fromKey(categoryKey));

  ///新选点的临时标记沿用默认图标，与已保存足迹区分。
  static BitmapDescriptor get picked => BitmapDescriptor.defaultMarker;
}
