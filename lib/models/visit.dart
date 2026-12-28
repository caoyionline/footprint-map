import 'dart:convert';

///足迹地点分类：景点 / 酒店 / 饭店 / 机场 / 火车站 / 学校。
///以字符串持久化，兼容旧数据（默认 scenic）。
enum PlaceCategory {
  scenic('scenic', '景点'),
  hotel('hotel', '酒店'),
  restaurant('restaurant', '饭店'),
  airport('airport', '机场'),
  station('station', '火车站'),
  school('school', '学校');

  const PlaceCategory(this.key, this.label);

  final String key;
  final String label;

  static PlaceCategory fromKey(String? key) =>
      PlaceCategory.values.firstWhere(
        (c) => c.key == key,
        orElse: () => PlaceCategory.scenic,
      );
}

class Visit {
  final int? id;
  final String title;
  /// 最近一次到访日期（用于列表排序与旧版兼容），等于 visitDates.first。
  final String date;
  /// 全部到访日期（JSON 数组持久化）；旧记录为空时自动退化为单条 [date]。
  final List<String> dates;
  final String note;
  final double lat;
  final double lng;
  final String coordSystem; // 'gcj02'（国内）或 'wgs84'（境外）
  final List<String> photos;
  final String category; // PlaceCategory.key
  final String city; // 来自腾讯搜索结果 ad_info.city，用于统计覆盖城市
  final String nation; // 来自腾讯搜索结果 ad_info.nation，用于统计覆盖国家
  final String address; // 详细地址，境内默认带入可勾选是否记录，境外选填

  const Visit({
    this.id,
    required this.title,
    required this.date,
    this.dates = const <String>[],
    required this.note,
    required this.lat,
    required this.lng,
    this.coordSystem = 'gcj02',
    this.photos = const <String>[],
    this.category = 'scenic',
    this.city = '',
    this.nation = '',
    this.address = '',
  });

  bool get isOverseas => coordSystem == 'wgs84';

  PlaceCategory get placeCategory => PlaceCategory.fromKey(category);

  /// 去重并按日期倒序排列的全部到访日期。
  List<String> get visitDates {
    final set = <String>{
      for (final d in [...dates, date])
        if (d.trim().isNotEmpty) d.trim(),
    };
    final list = set.toList()..sort((a, b) => b.compareTo(a));
    return list;
  }

  int get visitCount => visitDates.length;

  Visit copyWith({
    int? id,
    String? title,
    String? date,
    List<String>? dates,
    String? note,
    double? lat,
    double? lng,
    String? coordSystem,
    List<String>? photos,
    String? category,
    String? city,
    String? nation,
    String? address,
  }) =>
      Visit(
        id: id ?? this.id,
        title: title ?? this.title,
        date: date ?? this.date,
        dates: dates ?? this.dates,
        note: note ?? this.note,
        lat: lat ?? this.lat,
        lng: lng ?? this.lng,
        coordSystem: coordSystem ?? this.coordSystem,
        photos: photos ?? this.photos,
        category: category ?? this.category,
        city: city ?? this.city,
        nation: nation ?? this.nation,
        address: address ?? this.address,
      );

  Map<String, Object?> toMap() => {
        'id': id,
        'title': title,
        'date': visitDates.isEmpty ? date : visitDates.first,
        'dates': jsonEncode(visitDates),
        'note': note,
        'lat': lat,
        'lng': lng,
        'coordSystem': coordSystem,
        'photos': photos.join(','),
        'category': category,
        'city': city,
        'nation': nation,
        'address': address,
      };

  factory Visit.fromMap(Map<String, Object?> map) => Visit(
        id: map['id'] as int?,
        title: map['title'] as String? ?? '',
        date: map['date'] as String? ?? '',
        dates: _parseDates(map['dates']),
        note: map['note'] as String? ?? '',
        lat: (map['lat'] as num?)?.toDouble() ?? 0,
        lng: (map['lng'] as num?)?.toDouble() ?? 0,
        coordSystem: map['coordSystem'] as String? ?? 'gcj02',
        photos: (map['photos'] as String? ?? '')
            .split(',')
            .where((s) => s.isNotEmpty)
            .toList(),
        category: map['category'] as String? ?? 'scenic',
        city: map['city'] as String? ?? '',
        nation: map['nation'] as String? ?? '',
        address: map['address'] as String? ?? '',
      );

  static List<String> _parseDates(Object? raw) {
    if (raw is List) {
      return raw
          .map((e) => e.toString().trim())
          .where((s) => s.isNotEmpty)
          .toList();
    }
    if (raw is String && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          return decoded
              .map((e) => e.toString().trim())
              .where((s) => s.isNotEmpty)
              .toList();
        }
      } catch (_) {}
    }
    return const <String>[];
  }
}
