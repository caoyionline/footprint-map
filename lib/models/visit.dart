class Visit {
  final int? id;
  final String title;
  final String date;
  final String note;
  final double lat;
  final double lng;
  final String coordSystem; // 'gcj02'（国内）或 'wgs84'（境外）
  final List<String> photos;

  const Visit({
    this.id,
    required this.title,
    required this.date,
    required this.note,
    required this.lat,
    required this.lng,
    this.coordSystem = 'gcj02',
    this.photos = const <String>[],
  });

  bool get isOverseas => coordSystem == 'wgs84';

  Visit copyWith({
    int? id,
    String? title,
    String? date,
    String? note,
    double? lat,
    double? lng,
    String? coordSystem,
    List<String>? photos,
  }) =>
      Visit(
        id: id ?? this.id,
        title: title ?? this.title,
        date: date ?? this.date,
        note: note ?? this.note,
        lat: lat ?? this.lat,
        lng: lng ?? this.lng,
        coordSystem: coordSystem ?? this.coordSystem,
        photos: photos ?? this.photos,
      );

  Map<String, Object?> toMap() => {
        'id': id,
        'title': title,
        'date': date,
        'note': note,
        'lat': lat,
        'lng': lng,
        'coordSystem': coordSystem,
        'photos': photos.join(','),
      };

  factory Visit.fromMap(Map<String, Object?> map) => Visit(
        id: map['id'] as int?,
        title: map['title'] as String? ?? '',
        date: map['date'] as String? ?? '',
        note: map['note'] as String? ?? '',
        lat: (map['lat'] as num?)?.toDouble() ?? 0,
        lng: (map['lng'] as num?)?.toDouble() ?? 0,
        coordSystem: map['coordSystem'] as String? ?? 'gcj02',
        photos: (map['photos'] as String? ?? '')
            .split(',')
            .where((s) => s.isNotEmpty)
            .toList(),
      );
}
