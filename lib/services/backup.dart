import 'dart:convert';
import 'dart:io';

import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;

import '../data/db.dart';
import '../data/photo_store.dart';
import '../models/visit.dart';

class BackupService {
  Future<File> exportBackup() async {
    final visits = await VisitDb().all();
    final payload = <Map<String, dynamic>>[];

    for (final v in visits) {
      final map = v.toMap();
      final files = <Map<String, dynamic>>[];
      for (final path in v.photos) {
        final file = PhotoStore().file(path);
        if (await file.exists()) {
          files.add(<String, dynamic>{
            'name': p.basename(path),
            'base64': base64Encode(await file.readAsBytes()),
          });
        }
      }
      map['photoFiles'] = files;
      payload.add(map);
    }

    final dir = await PhotoStore().exportDir();
    final stamp = DateFormat('yyyyMMddHHmm').format(DateTime.now());
    final file = File(p.join(dir.path, '足迹完整备份$stamp.json'));
    await file.writeAsString(
      jsonEncode(<String, dynamic>{'version': 3, 'visits': payload}),
      flush: true,
    );
    return file;
  }

  Future<int> importBackup(File file) async {
    final decoded = jsonDecode(await file.readAsString());
    final rows = <dynamic>[];

    if (decoded is Map && decoded['visits'] is List) {
      rows.addAll(decoded['visits'] as List<dynamic>);
    } else if (decoded is List) {
      rows.addAll(decoded);
    } else {
      throw StateError('备份格式不正确');
    }

    final photoDir = await PhotoStore().photoDir();
    var count = 0;

    for (final row in rows) {
      final map = Map<String, dynamic>.from(row as Map);
      final rawFiles = map.remove('photoFiles');
      final restoredPaths = <String>[];

      if (rawFiles is List) {
        for (final item in rawFiles) {
          final fileMap = Map<String, dynamic>.from(item as Map);
          final bytes = base64Decode(fileMap['base64'] as String);
          final name = '${DateTime.now().microsecondsSinceEpoch}_${restoredPaths.length}.jpg';
          final target = File(p.join(photoDir.path, name));
          await target.writeAsBytes(bytes);
          // 只存相对文件名，避免换机/重签后容器 UUID 变化导致路径失效。
          restoredPaths.add(name);
        }
      }

      final base = Visit.fromMap(Map<String, Object?>.from(map));
      // 新格式备份已内嵌照片，不再复用 JSON 里的旧绝对路径，避免同机恢复时照片重复。
      final kept = rawFiles is List
          ? <String>[]
          : PhotoStore().normalizeRefs(
              base.photos.where((path) => PhotoStore().exists(path)),
            );
      // 不带 id 插入：备份里的 id 与目标库现有主键可能冲突。
      final allDates = base.visitDates;
      await VisitDb().insert(Visit(
            title: base.title,
            date: allDates.isEmpty ? base.date : allDates.first,
            dates: allDates,
            note: base.note,
            lat: base.lat,
            lng: base.lng,
            coordSystem: base.coordSystem,
            photos: <String>[...kept, ...restoredPaths],
            category: base.category,
            city: base.city,
            nation: base.nation,
            address: base.address,
          ));
      count++;
    }

    return count;
  }
}
