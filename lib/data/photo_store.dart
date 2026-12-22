import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class PhotoStore {
  static final PhotoStore _instance = PhotoStore._();
  factory PhotoStore() => _instance;
  PhotoStore._();

  ///单张照片目标上限：100 KB。
  static const int maxBytes = 100 * 1024;

  ///最长边先压到 1280px，放不下再逐级缩小。
  ///1280px 在手机详情卡（约 220px 高）和相册里都足够清晰。
  static const List<int> _sideSteps = <int>[1280, 1024, 800, 640, 480, 320];
  static const List<int> _qualitySteps = <int>[82, 70, 58, 46, 34, 24];

  Future<Directory> _photoDir() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, 'photos'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<Directory> photoDir() => _photoDir();

  ///iOS 首次调用系统多选图偶发返回空列表：仅本次进程内第一次选图自动重试一次，
  ///避免用户首次选图“点了等于没点”。后续不再重试，防止取消时反复弹相册。
  static bool _firstPickDone = false;

  Future<List<XFile>> _pickMulti(ImagePicker picker) => picker.pickMultiImage(
        maxWidth: 1280,
        maxHeight: 1280,
        imageQuality: 85,
      );

  Future<List<String>> pickAndSave() async {
    final picker = ImagePicker();
    // 选图阶段先让系统做一次尺寸/质量压缩，减少后续重复编码成本。
    var picked = await _pickMulti(picker);
    if (!_firstPickDone) {
      _firstPickDone = true;
      if (picked.isEmpty) picked = await _pickMulti(picker);
    }
    if (picked.isEmpty) return <String>[];

    final dir = await _photoDir();
    final saved = <String>[];
    for (final x in picked) {
      final bytes = await _compressToLimit(File(x.path));
      final name = '${DateTime.now().microsecondsSinceEpoch}.jpg';
      final dest = p.join(dir.path, name);
      await File(dest).writeAsBytes(bytes, flush: true);
      saved.add(dest);
    }
    return saved;
  }

  ///用 iOS 原生 ImageIO 解码/编码，兼容 HEIC，转成 JPEG 并循环降质降尺寸，
  ///直到小于 100 KB。极端情况下返回能拿到的最小结果。
  Future<Uint8List> _compressToLimit(File source) async {
    Uint8List? smallest;
    for (final side in _sideSteps) {
      for (final quality in _qualitySteps) {
        try {
          final result = await FlutterImageCompress.compressWithFile(
            source.path,
            minWidth: side,
            minHeight: side,
            quality: quality,
            format: CompressFormat.jpeg,
            autoCorrectionAngle: true,
            keepExif: false,
          );
          if (result == null || result.isEmpty) continue;
          if (smallest == null || result.length < smallest.length) {
            smallest = result;
          }
          if (result.lengthInBytes <= maxBytes) return result;
        } catch (_) {
          // 某一档失败就继续下一档，不让整次选图失败。
        }
      }
    }
    if (smallest != null) return smallest;
    return source.readAsBytes();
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
