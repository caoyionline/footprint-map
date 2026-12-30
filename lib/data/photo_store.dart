import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 照片本地存储：数据库只保存「相对文件名」，运行时统一按当前 App 沙盒解析。
///
/// 背景：iOS 覆盖安装 / Sideloadly 重签迁移容器目录后，Documents 里的照片文件
/// 会随数据一起迁到新容器，但旧版本把含旧容器 UUID 的绝对路径写进了 SQLite，
/// 导致所有 File(path).existsSync() 判为不存在、照片集体「消失」。
/// 改为相对文件名后，容器 UUID 变化不再影响照片读取。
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

  String? _docsPath;

  /// 在 main() 启动阶段缓存文档目录，供全 App 同步解析照片路径。
  Future<void> init() async {
    final docs = await getApplicationDocumentsDirectory();
    _docsPath = docs.path;
    if (!await Directory(p.join(docs.path, 'photos')).exists()) {
      await Directory(p.join(docs.path, 'photos')).create(recursive: true);
    }
  }

  Future<Directory> _photoDir() async {
    final docs = await getApplicationDocumentsDirectory();
    _docsPath = docs.path;
    final dir = Directory(p.join(docs.path, 'photos'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<Directory> photoDir() => _photoDir();

  /// 把数据库/备份里的引用（旧绝对路径或新相对文件名）解析为当前沙盒文件。
  File file(String ref) {
    final name = p.basename(ref.replaceAll('\\', '/'));
    final docs = _docsPath;
    if (docs == null || name.isEmpty) return File(ref);
    return File(p.join(docs, 'photos', name));
  }

  bool exists(String ref) => file(ref).existsSync();

  /// 将旧版绝对路径批量归一化为相对文件名；若当前 photos 目录找不到同名文件，
  /// 但旧绝对路径依然可读，则把文件复制进当前目录，保证跨容器迁移不丢照片。
  List<String> normalizeRefs(Iterable<String> refs) {
    final out = <String>[];
    final dir = _docsPath == null ? null : Directory(p.join(_docsPath!, 'photos'));
    for (final ref in refs) {
      if (ref.isEmpty) continue;
      final name = p.basename(ref.replaceAll('\\', '/'));
      if (name.isEmpty || dir == null) {
        out.add(ref);
        continue;
      }
      final target = File(p.join(dir.path, name));
      if (!target.existsSync() && p.isAbsolute(ref) && File(ref).existsSync()) {
        try {
          target.writeAsBytesSync(File(ref).readAsBytesSync());
        } catch (_) {
          // 复制失败时保留文件名，不阻断读取其余照片。
        }
      }
      out.add(name);
    }
    return out;
  }

  /// 写入压缩后的 JPEG，返回相对文件名（不含目录）。
  Future<String> saveBytes(Uint8List bytes) async {
    final dir = await _photoDir();
    final name = '${DateTime.now().microsecondsSinceEpoch}.jpg';
    final dest = File(p.join(dir.path, name));
    await dest.writeAsBytes(bytes, flush: true);
    return name;
  }

  ///iOS 首次调用系统多选图偶发返回空列表：仅本次进程内第一次选图自动重试一次，
  ///避免用户首次选图“点了等于没点”。后续不再重试，防止取消时反复弹相册。
  static bool _firstPickDone = false;

  Future<List<XFile>> _pickMulti(ImagePicker picker) => picker.pickMultiImage(
        maxWidth: 1280,
        maxHeight: 1280,
        imageQuality: 85,
      );

  /// 返回相对文件名列表，供写入 SQLite 的 photos 字段。
  Future<List<String>> pickAndSave() async {
    final picker = ImagePicker();
    // 选图阶段先让系统做一次尺寸/质量压缩，减少后续重复编码成本。
    var picked = await _pickMulti(picker);
    if (!_firstPickDone) {
      _firstPickDone = true;
      if (picked.isEmpty) picked = await _pickMulti(picker);
    }
    if (picked.isEmpty) return <String>[];

    final saved = <String>[];
    for (final x in picked) {
      final bytes = await _compressToLimit(File(x.path));
      saved.add(await saveBytes(bytes));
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

  Future<void> remove(String ref) async {
    final target = file(ref);
    if (await target.exists()) await target.delete();
  }

  Future<Directory> exportDir() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, 'exports'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }
}
