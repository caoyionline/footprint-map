import 'dart:io';

import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class PhotoStore {
  static final PhotoStore _instance = PhotoStore._();
  factory PhotoStore() => _instance;
  PhotoStore._();

  Future<Directory> _photoDir() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, 'photos'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<Directory> photoDir() => _photoDir();

  Future<List<String>> pickAndSave() async {
    final picker = ImagePicker();
    final picked = await picker.pickMultiImage(imageQuality: 85);
    if (picked.isEmpty) return <String>[];

    final dir = await _photoDir();
    final saved = <String>[];
    for (final x in picked) {
      final name = '${DateTime.now().microsecondsSinceEpoch}.jpg';
      final dest = p.join(dir.path, name);
      await File(x.path).copy(dest);
      saved.add(dest);
    }
    return saved;
  }

  Future<void> remove(String path) async {
    final file = File(path);
    if (await file.exists()) await file.delete();
  }

  Future<Directory> exportDir() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, 'exports'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }
}
