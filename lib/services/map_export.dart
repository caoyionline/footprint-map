import 'dart:io';

import 'package:flutter_tencent_map/flutter_tencent_map.dart';
import 'package:path/path.dart' as p;

import '../data/photo_store.dart';
import '../models/visit.dart';

class MapExport {
  final TencentMapController controller;
  final List<Visit> visits;

  MapExport({required this.controller, required this.visits});

  LatLng get _center {
    if (visits.isEmpty) return const LatLng(31.2304, 121.4737);
    final lat = visits.map((v) => v.lat).reduce((a, b) => a + b) / visits.length;
    final lng = visits.map((v) => v.lng).reduce((a, b) => a + b) / visits.length;
    return LatLng(lat, lng);
  }

  Future<File> exportPng(String label, double zoom) async {
    controller.moveCamera(
      CameraUpdate.newLatLngZoom(_center, zoom),
      animated: false,
    );
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    final bytes = await controller.takeSnapshot();
    if (bytes == null) throw StateError('地图截图失败，请稍后重试');

    final dir = await PhotoStore().exportDir();
    final file = File(p.join(dir.path, '足迹地图-$label.png'));
    await file.writeAsBytes(bytes);
    return file;
  }
}
