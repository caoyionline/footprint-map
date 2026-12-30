import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show DeviceOrientation, SystemChrome;
import 'package:flutter_tencent_map/flutter_tencent_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';

import 'config.dart';
import 'data/db.dart';
import 'data/locations.dart';
import 'data/photo_store.dart';
import 'models/visit.dart';
import 'pages/region_select_page.dart';
import 'pages/search_page.dart';
import 'services/backup.dart';
import 'services/location_service.dart';
import 'services/map_export.dart';
import 'services/marker_icons.dart';
import 'services/region_bounds.dart';
import 'services/tile_map_composer.dart' show TileStyle, wgs84ToGcj02;
import 'services/poi_search.dart';
import 'services/reverse_geocode.dart';
import 'widgets/date_picker.dart';
import 'widgets/option_picker.dart';

/// 粗判坐标是否在中国大陆范围外，用于默认切换境内/境外坐标模式。
/// 这只是默认值，用户在打卡页可手动切换。
bool looksOverseas(double lat, double lng) =>
    lat < 17 || lat > 54 || lng < 72 || lng > 136;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await TencentMapInitializer.setAgreePrivacy(true);
  await TencentMapInitializer.start();
  await LocationService.instance.load();
  try {
    await PhotoStore().init();
  } catch (_) {
    // 目录暂不可用时退化为按需解析，不阻断启动。
  }
  runApp(const FootprintApp());
}

class FootprintApp extends StatelessWidget {
  const FootprintApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '足迹地图',
      theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.red),
      home: const MapHomePage(),
    );
  }
}

class MapHomePage extends StatefulWidget {
  const MapHomePage({super.key});

  @override
  State<MapHomePage> createState() => _MapHomePageState();
}

class _MapHomePageState extends State<MapHomePage> {
  TencentMapController? _controller;
  List<Visit> _visits = <Visit>[];
  Map<int, BitmapDescriptor> _labeledIcons = <int, BitmapDescriptor>{};
  LatLng? _picked;
  String? _pickedTitle;
  String _pickedCity = '';
  String _pickedNation = '';
  String _pickedAddress = '';
  LatLng _center = const LatLng(31.2304, 121.4737);
  double _zoom = 12;
  MapType _mapType = MapType.satellite;
  bool _showTitles = true;
  bool _userInteracted = false;
  // 四级导出底图统一跟随主图当前类型：卫星→天地图影像，标准/暗色→天地图矢量。
  TileStyle get _tileStyle => _mapType == MapType.satellite
      ? TileStyle.satellite
      : TileStyle.vector;
  bool _exporting = false;
  String _exportProgress = '正在生成地图';
  TencentMapLocation? _pendingLocation;

  @override
  void initState() {
    super.initState();
    _reload();
    _locateOnStart();
  }

  /// 启动自动定位到用户实际位置（仅本机，不上传）。
  /// 境内把 WGS84 转为腾讯 GCJ-02；无权限/超时则静默保留默认位置。
  Future<void> _locateOnStart() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return;
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        return;
      }
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.best,
          timeLimit: Duration(seconds: 8),
        ),
      );
      if (!mounted || _userInteracted) return;
      final target = wgs84ToGcj02(pos.latitude, pos.longitude);
      final loc = TencentMapLocation(latLng: target, accuracy: pos.accuracy);
      _pendingLocation = loc;
      _center = target;
      _zoom = 15;
      // 启动即以临时大头针落在当前位置（不显示系统定位蓝点）。
      _picked = target;
      _pickedTitle = null;
      _pickedCity = '';
      _pickedNation = '';
      _pickedAddress = '';
      final controller = _controller;
      if (controller != null) {
        await controller.moveCamera(
          CameraUpdate.newLatLngZoom(target, 15),
          animated: false,
        );
      }
      if (mounted) setState(() {});
    } catch (_) {
      // 定位失败时静默回退默认位置，不阻塞进入地图。
    }
  }

  Future<void> _reload() async {
    final list = await VisitDb().all();
    if (!mounted) return;
    final icons = <int, BitmapDescriptor>{};
    await Future.wait(list.map((v) async {
      final id = v.id;
      if (id == null) return;
      icons[id] = await MarkerIcons.labeled(v);
    }));
    if (!mounted) return;
    setState(() {
      _visits = list;
      _labeledIcons = icons;
    });
  }

  ///去重统计覆盖的国家与城市：境内按 city、境外按 nation（无城市时按 nation 兜底）。
  ({int countries, int cities}) get _coverage {
    final nations = <String>{};
    final cities = <String>{};
    for (final v in _visits) {
      final nation = v.nation.trim();
      final city = v.city.trim();
      if (nation.isNotEmpty) {
        nations.add(nation);
      } else if (v.isOverseas) {
        nations.add('境外');
      } else if (city.isNotEmpty) {
        nations.add('中国');
      }
      if (city.isNotEmpty) {
        cities.add(city);
      }
    }
    return (countries: nations.length, cities: cities.length);
  }

  Set<Marker> _markers() {
    final set = <Marker>{
      for (final v in _visits)
        Marker(
          // id 绑定分类与标题开关：改类型后 id 变化，插件走原生「移除+新增」，
          // 绕开 changeMarkers 原地更新对 QAnnotationView.image 刷新不稳定的问题。
          id: 'v${v.id}_${v.category}_${_showTitles ? 't' : 'n'}',
          position: LatLng(v.lat, v.lng),
          icon: !_showTitles
              ? MarkerIcons.iconFor(v.category)
              : (v.id != null ? _labeledIcons[v.id!] : null) ??
                  MarkerIcons.iconFor(v.category),
          infoWindow: InfoWindow(title: v.title, snippet: v.visitDates.join(' · ')),
          onTap: () => showVisitDetail(
            context,
            v,
            onEdit: () async {
              final edited = await Navigator.of(context).push<bool>(
                MaterialPageRoute<bool>(builder: (_) => AddVisitPage(editing: v)),
              );
              if (edited == true) _reload();
            },
          ),
        ),
    };
    if (_picked != null) {
      set.add(
        Marker(
          id: 'picked',
          position: _picked!,
          icon: MarkerIcons.picked,
          anchor: const Offset(0.5, 1.0),
          zIndex: 1000,
          collisionTypes: const <MarkerCollisionType>{},
        ),
      );
    }
    return set;
  }

  Future<void> _addVisit() async {
    _userInteracted = true;
    _pendingLocation = null;
    final target = _picked ?? _center;
    final result = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => AddVisitPage(
              lat: target.latitude,
              lng: target.longitude,
              initialTitle: _pickedTitle ?? '',
              initialCity: _pickedCity,
              initialNation: _pickedNation,
              initialAddress: _pickedAddress,
              initialOverseas: looksOverseas(target.latitude, target.longitude),
            ),
      ),
    );
    if (result == true) {
      await _reload();
      setState(() {
        _picked = null;
        _pickedTitle = null;
        _pickedCity = '';
        _pickedNation = '';
        _pickedAddress = '';
      });
    }
  }

  Future<void> _openRecords() async {
    final picked = await Navigator.of(context).push<Visit>(
      MaterialPageRoute<Visit>(builder: (_) => const RecordsPage()),
    );
    // 列表页可能增删过足迹，返回后必须重新读取并重建带标题的合成图标，
    // 否则地图 Marker 仍是旧快照（新增足迹会丢失文本框）。
    await _reload();
    if (!mounted) return;
    if (picked != null) {
      _controller?.moveCamera(
        CameraUpdate.newLatLngZoom(LatLng(picked.lat, picked.lng), 15),
        animated: true,
      );
    }
  }

  /// 导出锚点：手动点选大头针优先，否则取地图区域中心点。
  LatLng get _exportAnchor => _picked ?? _center;

  Future<void> _runExport(
    String name,
    Future<RegionScope> Function() scopeBuilder,
  ) async {
    if (!mounted) return;
    final controller = _controller;
    if (controller == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('地图尚未就绪，请稍后再试')),
      );
      return;
    }
    final savedCenter = _center;
    final savedZoom = _zoom;
    final viewLogicalWidth = MediaQuery.of(context).size.width;
    setState(() {
      _exporting = true;
      _exportProgress = '正在准备底图';
    });
    // 等原生层收到 myLocationStyleOptions=null 与手势关闭后再取景，
    // 避免定位蓝点或残留旋转进入截图。
    await WidgetsBinding.instance.endOfFrame;
    await Future<void>.delayed(const Duration(milliseconds: 200));
    try {
      final scope = await scopeBuilder();
      final result = await MapExport(
        controller: controller,
        allVisits: _visits,
        tileStyle: _tileStyle,
        viewLogicalWidth: viewLogicalWidth,
        onProgress: (msg) {
          if (mounted && msg != _exportProgress) {
            setState(() => _exportProgress = msg);
          }
        },
      ).exportScope(scope);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(result.savedToGallery
              ? '已保存到相册：$name（${result.wide ? '3:2 横版' : '2:3 竖版'}）'
              : '图片已存到 App 内：${result.file.path}\n保存到相册失败，请检查相册权限'),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('导出失败：$e')),
      );
    } finally {
      // 横屏取景链路结束后兜底恢复竖屏方向。
      try {
        await SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.portraitUp,
        ]);
      } catch (_) {}
      // 截图链路会移动相机；导出结束后回到临时大头针锚点（无锚点时回原位），
      // 避免导出新西兰后视图跳回旧位置、让人误以为大头针移不过去。
      final restoreTarget = _picked ?? savedCenter;
      try {
        controller.moveCamera(
          CameraUpdate.newLatLngZoom(restoreTarget, savedZoom),
          animated: false,
        );
      } catch (_) {}
      if (mounted) {
        setState(() {
          _center = restoreTarget;
          _zoom = savedZoom;
          _exporting = false;
        });
      }
    }
  }

  Future<void> _beginCustomExport() async {
    if (!mounted) return;
    final selected = await Navigator.of(context).push<CustomRegionSelection>(
      MaterialPageRoute<CustomRegionSelection>(
        builder: (_) => RegionSelectPage(
          visits: _visits,
          tileStyle: _tileStyle,
        ),
      ),
    );
    if (selected == null || !mounted) return;
    await _runExport(
      '自选区域',
      () async => RegionBounds.custom(
        selected.bounds,
        _visits,
        centerLng: selected.centerLng,
      ),
    );
  }

  Future<void> _openSearch() async {
    final outcome = await Navigator.of(context).push<SearchOutcome>(
      MaterialPageRoute<SearchOutcome>(
        builder: (_) => SearchPage(
              lat: _center.latitude,
              lng: _center.longitude,
              overseas: looksOverseas(_center.latitude, _center.longitude),
            ),
      ),
    );
    if (outcome == null) return;
    _userInteracted = true;
    _pendingLocation = null;
    final result = outcome.poi;
    // 境外：先即时移镜并落临时大头针（作为国家/城市导出锚点），
    // 再直接打开添加足迹页；取消添加时大头针仍留在该位置。
    if (outcome.addDirect) {
      final target = LatLng(result.lat, result.lng);
      final controller = _controller;
      if (controller != null) {
        await controller.moveCamera(
          CameraUpdate.newLatLngZoom(target, 12),
          animated: false,
        );
      }
      if (!mounted) return;
      setState(() {
        _picked = target;
        _pickedTitle = result.title;
        _pickedCity = result.city;
        _pickedNation = result.nation;
        _pickedAddress = result.address;
        _center = target;
      });
      final saved = await Navigator.of(context).push<bool>(
        MaterialPageRoute<bool>(
          builder: (_) => AddVisitPage(
                lat: result.lat,
                lng: result.lng,
                initialTitle: result.title,
                initialOverseas: true,
              ),
        ),
      );
      if (saved == true) {
        await _reload();
        setState(() {
          _picked = null;
          _pickedTitle = null;
        });
      }
      return;
    }
    // 境内：先即时移动相机到位，再落临时大头针。
    // 若在相机动画中直接添加 annotation，QMapKit 会沿用动画前的投影导致落点错误，
    // 只有下次缩放刷新才恢复，因此这里必须 await 且 animated:false。
    final target = LatLng(result.lat, result.lng);
    final controller = _controller;
    if (controller != null) {
      await controller.moveCamera(
        CameraUpdate.newLatLngZoom(target, 16),
        animated: false,
      );
    }
    if (!mounted) return;
    setState(() {
      _picked = target;
      _pickedTitle = result.title;
      _pickedCity = result.city;
      _pickedNation = result.nation;
      _pickedAddress = result.address;
      _center = target;
    });
  }

  Future<void> _exportBackup() async {
    try {
      final file = await BackupService().exportBackup();
      // 直接调起系统分享面板，把备份另存到「文件」（建议 iCloud Drive），
      // 避免只留在 App 沙盒里、卸载 App 时一并丢失。
      await Share.shareXFiles(
        [XFile(file.path, mimeType: 'application/json')],
        subject: '足迹地图完整备份',
        text: '足迹地图完整备份（含照片）。请在分享面板选择「存储到文件」保存到 iCloud Drive 或「我的 iPhone」中 App 以外的位置；换手机后在新机打开足迹地图，点「导入备份恢复」从「文件」中选中本文件即可。',
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          duration: Duration(seconds: 8),
          content: Text(
            '备份已生成。请在分享面板点「存储到文件」→ 选 iCloud Drive 保存；'
            '换机后点「导入备份恢复」从「文件」选择它。'
            '删除 App 会删除 App 内的备份副本，请务必另存一份。',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('备份失败：$e')),
      );
    }
  }

  Future<void> _restoreBackup() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const <String>['json'],
      );
      if (result == null || result.files.single.path == null) return;
      final file = File(result.files.single.path!);
      final count = await BackupService().importBackup(file);
      await _reload();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已恢复 $count 条足迹')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('恢复失败：$e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 36,
        title: Text.rich(
          TextSpan(
            text: '足迹地图',
            children: [
              TextSpan(
                text: ' · Memory of Life',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.normal,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        actions: [
          PopupMenuButton<String>(
            tooltip: '地图图层',
            onSelected: (value) {
              if (value == 'normal') {
                setState(() => _mapType = MapType.normal);
              } else if (value == 'satellite') {
                setState(() => _mapType = MapType.satellite);
              } else if (value == 'dark') {
                setState(() => _mapType = MapType.dark);
              }
            },
            icon: const Icon(Icons.layers_outlined),
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'normal', child: Text('标准地图')),
              const PopupMenuItem(value: 'satellite', child: Text('卫星地图')),
              const PopupMenuItem(value: 'dark', child: Text('暗色地图')),
              PopupMenuItem(
                // enabled:false 让开关本身可交互，而不会因点整行关闭菜单。
                enabled: false,
                child: StatefulBuilder(
                  builder: (context, setMenuState) => Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('显示位置标题'),
                      Switch(
                        value: _showTitles,
                        onChanged: (value) {
                          setState(() => _showTitles = value);
                          setMenuState(() {});
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          IconButton(
            tooltip: '足迹列表',
            onPressed: _openRecords,
            icon: const Icon(Icons.list_alt),
          ),
          PopupMenuButton<String>(
            onSelected: (value) {
              if (value == 'backup') {
                _exportBackup();
              } else if (value == 'restore') {
                _restoreBackup();
              } else if (value == 'city') {
                _runExport('城市', () => RegionBounds.city(_exportAnchor, _visits));
              } else if (value == 'country') {
                _runExport('国家', () => RegionBounds.country(_exportAnchor, _visits));
              } else if (value == 'world') {
                _runExport('世界', () async => RegionBounds.world(_visits));
              } else if (value == 'custom') {
                _beginCustomExport();
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'city', child: Text('导出城市地图')),
              PopupMenuItem(value: 'country', child: Text('导出国家地图')),
              PopupMenuItem(value: 'world', child: Text('导出世界地图')),
              PopupMenuItem(value: 'custom', child: Text('导出自选区域')),
              PopupMenuItem(value: 'backup', child: Text('导出完整备份')),
              PopupMenuItem(value: 'restore', child: Text('导入备份恢复')),
            ],
          ),
        ],
      ),
      body: Stack(
        children: [
          TencentMap(
            apiKey: const TencentMapApiKey(
              androidKey: appMapKey,
              iosKey: appMapKey,
            ),
            initialCameraPosition: CameraPosition(target: _center, zoom: 12),
            mapType: _mapType,
            // 全程不启用定位蓝点图层：启动当前位置以临时大头针表示。
            // 导出瞬间同时关闭旋转/倾斜手势，确保 takeSnapshot 不带用户手势转向。
            labelsEnabled: !_exporting,
            scrollGesturesEnabled: !_exporting,
            zoomGesturesEnabled: !_exporting,
            rotateGesturesEnabled: !_exporting,
            tiltGesturesEnabled: !_exporting,
            onMapCreated: (controller) {
              _controller = controller;
              final loc = _userInteracted ? null : _pendingLocation;
              if (loc != null) {
                _picked = loc.latLng;
                controller.moveCamera(
                  CameraUpdate.newLatLngZoom(loc.latLng, 15),
                  animated: false,
                );
                if (mounted) setState(() {});
              }
            },
            onCameraMoveEnd: (position) {
              _center = position.target;
              _zoom = position.zoom;
            },
            onTap: (latLng) => setState(() {
                  _userInteracted = true;
                  _pendingLocation = null;
                  _picked = latLng;
                  _pickedTitle = null;
                  _pickedCity = '';
                  _pickedNation = '';
                }),
            // 导出瞬间隐藏全部原生标记（含临时大头针），避免入画。
            markers: _exporting ? const <Marker>{} : _markers(),
          ),
          Positioned(
            top: 12,
            left: 12,
            child: _CoverageBadge(
              countries: _coverage.countries,
              cities: _coverage.cities,
              places: _visits.length,
            ),
          ),
          // 搜索与添加同权：左下角上下排列两个扩展按钮。
          Positioned(
            right: 16,
            bottom: 32,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                FloatingActionButton.extended(
                  heroTag: 'search-place',
                  onPressed: _openSearch,
                  icon: const Icon(Icons.search),
                  label: const Text('搜索地点'),
                ),
                const SizedBox(height: 12),
                FloatingActionButton.extended(
                  heroTag: 'add-visit',
                  onPressed: _addVisit,
                  icon: const Icon(Icons.add_location_alt),
                  label: const Text('添加足迹'),
                ),
              ],
            ),
          ),
          if (_exporting)
            Positioned.fill(
              child: Container(
                color: const Color(0x88000000),
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const CircularProgressIndicator(),
                      const SizedBox(height: 16),
                      Text(
                        _exportProgress,
                        style: const TextStyle(color: Colors.white, fontSize: 15),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

///足迹详情卡：地图点 Marker 与列表页点整行共用。
///行序：图标+名称 / 日期+城市 / 地址（缺则跳过）/ 位置记忆 / 照片。
void showVisitDetail(BuildContext context, Visit visit, {VoidCallback? onEdit}) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Image(
                  image: AssetImage(
                    'assets/markers/marker_${visit.placeCategory.key}.png',
                  ),
                  width: 34,
                  height: 34,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    visit.title,
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w500),
                  ),
                ),
                if (onEdit != null) ...[
                  const SizedBox(width: 8),
                  Tooltip(
                    message: '编辑足迹',
                    child: InkWell(
                      onTap: () {
                        Navigator.of(ctx).pop();
                        onEdit();
                      },
                      child: Container(
                        width: 36,
                        height: 36,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: Theme.of(ctx).colorScheme.outlineVariant,
                          ),
                        ),
                        child: CustomPaint(
                          size: const Size(18, 18),
                          painter: _PencilPainter(
                            color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 6),
            if (visit.visitCount > 1) ...[
              Text(
                '共 ${visit.visitCount} 次到访',
                style: const TextStyle(color: Colors.teal, fontSize: 13),
              ),
              const SizedBox(height: 2),
            ],
            Text(
              <String>[
                ...visit.visitDates,
                if (visit.city.isNotEmpty) visit.city,
              ].join(' · '),
              style: const TextStyle(color: Colors.grey, fontSize: 13),
            ),
            if (visit.address.isNotEmpty) ...[
              const SizedBox(height: 8),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.location_on_outlined, size: 16, color: Colors.grey),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      visit.address,
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                ],
              ),
            ],
            if (visit.note.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(visit.note, style: const TextStyle(fontSize: 14)),
            ],
            const SizedBox(height: 16),
            ...() {
              final existing = visit.photos
                  .where((p) => PhotoStore().exists(p))
                  .toList(growable: false);
              if (existing.isEmpty) {
                return const [
                  Text('这条足迹没有上传照片', style: TextStyle(color: Colors.grey)),
                ];
              }
              return [_PhotoGallery(paths: existing)];
            }(),
          ],
        ),
      ),
    ),
  );
}

class AddVisitPage extends StatefulWidget {
  const AddVisitPage({
    super.key,
    this.lat = 0,
    this.lng = 0,
    this.initialTitle = '',
    this.initialCity = '',
    this.initialNation = '',
    this.initialAddress = '',
    this.initialOverseas = false,
    this.editing,
  });

  final double lat;
  final double lng;
  final String initialTitle;
  final String initialCity;
  final String initialNation;
  final String initialAddress;
  final bool initialOverseas;
  ///非空时进入「编辑足迹」模式，所有输入框预填该记录内容。
  final Visit? editing;

  @override
  State<AddVisitPage> createState() => _AddVisitPageState();
}

class _AddVisitPageState extends State<AddVisitPage> {
  final _title = TextEditingController();
  final _note = TextEditingController();
  late final TextEditingController _coordCtl;
  late List<String> _dates;
  late bool _overseas;
  PlaceCategory _category = PlaceCategory.scenic;
  late final TextEditingController _cityCtl;
  late final TextEditingController _nationCtl;
  late final TextEditingController _addressCtl;
  bool _recordAddress = true;
  final List<String> _photos = <String>[];
  final List<String> _removedPhotos = <String>[];
  bool _detecting = false;
  String _hint = '';

  @override
  void initState() {
    super.initState();
    final editing = widget.editing;
    final today = DateFormat('yyyy-MM-dd').format(DateTime.now());
    _dates = editing == null
        ? <String>[today]
        : (editing.visitDates.isEmpty ? <String>[today] : List<String>.from(editing.visitDates));
    _title.text = editing?.title ?? widget.initialTitle;
    _overseas = editing != null ? editing.isOverseas : widget.initialOverseas;
    if (editing != null) _category = editing.placeCategory;
    _coordCtl = TextEditingController(
      text: '${(editing?.lat ?? widget.lat).toStringAsFixed(5)}, '
          '${(editing?.lng ?? widget.lng).toStringAsFixed(5)}',
    );
    _cityCtl = TextEditingController(text: editing?.city ?? widget.initialCity);
    _nationCtl = TextEditingController(text: editing?.nation ?? widget.initialNation);
    _addressCtl = TextEditingController(text: editing?.address ?? widget.initialAddress);
    _note.text = editing?.note ?? '';
    if (editing != null) {
      _photos.addAll(editing.photos.where((path) => PhotoStore().exists(path)));
    }
    _recordAddress = !_overseas;
    // 新增足迹首屏异步反推国家/城市；编辑模式保留已有内容，不自动覆盖。
    if (editing == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _autoDetectPlace());
    }
  }

  @override
  void dispose() {
    _title.dispose();
    _note.dispose();
    _coordCtl.dispose();
    _cityCtl.dispose();
    _nationCtl.dispose();
    _addressCtl.dispose();
    super.dispose();
  }

  /// 首个到访日期沿用 0.3.9 的可修改选择行；其下再「添加日期」追加多次到访。
  void _setPrimaryDate(String text) {
    final extra = _dates.skip(1).where((d) => d != text).toList()
      ..sort((a, b) => b.compareTo(a));
    _dates = <String>[text, ...extra];
  }

  Future<void> _pickPrimaryDate() async {
    final initial = _dates.isEmpty
        ? DateTime.now()
        : DateFormat('yyyy-MM-dd').parse(_dates.first);
    final picked = await showVisitDatePicker(context: context, initial: initial);
    if (picked == null) return;
    setState(() => _setPrimaryDate(DateFormat('yyyy-MM-dd').format(picked)));
  }

  Future<void> _addDate() async {
    final initial = _dates.isEmpty
        ? DateTime.now()
        : DateFormat('yyyy-MM-dd').parse(_dates.first);
    final picked = await showVisitDatePicker(context: context, initial: initial);
    if (picked == null) return;
    final text = DateFormat('yyyy-MM-dd').format(picked);
    setState(() {
      final extra = _dates.skip(1).toList();
      if (text != _dates.first && !extra.contains(text)) {
        extra.add(text);
      }
      extra.sort((a, b) => b.compareTo(a));
      _dates = <String>[
        _dates.isEmpty ? text : _dates.first,
        ...extra,
      ];
    });
  }

  void _removeDate(String date) {
    if (_dates.length <= 1) return;
    setState(() => _dates.remove(date));
  }

  void _removePhoto(int index) {
    if (index < 0 || index >= _photos.length) return;
    final path = _photos.removeAt(index);
    if (widget.editing?.photos.contains(path) != true) {
      _removedPhotos.add(path);
    }
  }

  void _reorderPhoto(int from, int to) {
    if (from == to ||
        from < 0 ||
        to < 0 ||
        from >= _photos.length ||
        to >= _photos.length) {
      return;
    }
    setState(() {
      final item = _photos.removeAt(from);
      _photos.insert(to, item);
    });
  }

  Future<void> _pickPhotos() async {
    try {
      final paths = await PhotoStore().pickAndSave();
      if (!mounted) return;
      if (paths.isEmpty) {
        // 首次调用系统选图偶发返回空列表：不再静默失败，明确提示用户重试。
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('未读取到照片，请重新选择')),
        );
        return;
      }
      setState(() => _photos.addAll(paths));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('选择照片失败：$e')),
      );
    }
  }

  /// 解析"纬度, 经度"输入框，兼容中英文逗号/顿号/空格分隔与方向文字。
  /// 支持：35.65861, 139.74556 / 北纬35.65 东经139.74 / 35.65°S, 139.74°W。
  ({double lat, double lng})? _parseCoord() {
    final text = _coordCtl.text.trim();
    // 分别提取纬度、经度两段（以逗号/顿号/空格分隔），保留负号。
    final parts = text.split(RegExp(r'[,，、\s]+')).where((p) => p.isNotEmpty).toList();
    if (parts.length < 2) return null;
    double? parse(String seg) {
      final neg = RegExp(r'^[-\-]|[SsWw南西]').hasMatch(seg);
      final numMatch = RegExp(r'\d+(\.\d+)?').firstMatch(seg);
      if (numMatch == null) return null;
      var value = double.tryParse(numMatch.group(0) ?? '');
      if (value == null) return null;
      if (neg && value > 0) value = -value;
      return value;
    }

    final lat = parse(parts[0]);
    final lng = parse(parts[1]);
    if (lat == null || lng == null) return null;
    if (lat < -90 || lat > 90 || lng < -180 || lng > 180) return null;
    return (lat: lat, lng: lng);
  }

  /// 根据国家/城市预填情况决定是否需要自动反推。
  /// 境内坐标：腾讯逆地址解析返回省市区，国家固定「中国」；
  /// 境外坐标：海外接口返回 nation + 市级，直接推荐「日本 / 东京」。
  /// 已有预填值（来自地点搜索）时不覆盖，避免覆盖用户已确认的结果。
  Future<void> _autoDetectPlace({bool force = false}) async {
    final coord = _parseCoord();
    if (coord == null) return;
    final lat = coord.lat;
    final lng = coord.lng;
    // 已有国家与城市，且不强制重识别，则不请求接口。
    if (!force && _nationCtl.text.isNotEmpty && _cityCtl.text.isNotEmpty) return;
    if (!force && _hint.isNotEmpty) return;
    setState(() => _detecting = true);
    try {
      final hint = await ReverseGeocoder.instance.lookup(
        lat: lat,
        lng: lng,
        overseas: _overseas,
      );
      if (!mounted) return;
      if (hint.isEmpty) {
        setState(() {
          _detecting = false;
          _hint = '未能识别位置，请手动填写国家/城市';
        });
        return;
      }
      setState(() {
        // 优先用识别结果自动填写国家/城市，无需用户手动填写。
        if (hint.nation.isNotEmpty) _nationCtl.text = hint.nation;
        if (hint.city.isNotEmpty) _cityCtl.text = hint.city;
        _detecting = false;
        // 只提示城市级结果，不再展示"XX区域"等过细地址。
        final where = <String>[
          if (hint.nation.isNotEmpty) hint.nation,
          if (hint.city.isNotEmpty) hint.city,
        ].join(' · ');
        _hint = '已根据坐标识别：$where（可手动修改）';
      });
    } catch (e) {
      if (!mounted) return;
      final msg = e.toString().replaceFirst('StateError: ', '');
      setState(() {
        _detecting = false;
        _hint = '位置识别失败（$msg），请手动填写';
      });
    }
  }

  /// 选择国家：内置标准列表，输入中文/拼音/国家码筛选。
  Future<void> _pickNation() async {
    final picked = await OptionPicker.show(
      context,
      title: '选择国家/地区',
      options: LocationService.instance.countries,
      selected: _nationCtl.text.isEmpty ? null : _nationCtl.text,
      hint: '输入中文或拼音，如 日本 / rb / JP',
    );
    if (picked != null) setState(() => _nationCtl.text = picked.name);
  }

  Future<void> _save() async {
    final title = _title.text.trim();
    if (title.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请填写地点名称')),
      );
      return;
    }
    double lat = widget.editing?.lat ?? widget.lat;
    double lng = widget.editing?.lng ?? widget.lng;
    if (_overseas) {
      final coord = _parseCoord();
      if (coord == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('坐标格式不正确，请用"纬度, 经度"')),
        );
        return;
      }
      lat = coord.lat;
      lng = coord.lng;
    }
    final visit = Visit(
      id: widget.editing?.id,
      title: title,
      date: _dates.isEmpty ? '' : _dates.first,
      dates: _dates,
      note: _note.text.trim(),
      lat: lat,
      lng: lng,
      coordSystem: _overseas ? 'wgs84' : 'gcj02',
      photos: _photos,
      category: _category.key,
      city: _cityCtl.text.trim(),
      nation: _nationCtl.text.trim(),
      // 境外地址是选填项，不受境内「记录地址」勾选框影响。
      address: _overseas || _recordAddress ? _addressCtl.text.trim() : '',
    );
    if (widget.editing == null) {
      await VisitDb().insert(visit);
    } else {
      await VisitDb().update(visit);
      // 只删除从记录里移除的 App 文档内照片副本，绝不触碰手机相册源文件。
      for (final path in widget.editing!.photos) {
        if (!_photos.contains(path)) await PhotoStore().remove(path);
      }
    }
    for (final path in _removedPhotos) {
      await PhotoStore().remove(path);
    }
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  Widget _photoTile(int i) => Stack(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: Image.file(
              PhotoStore().file(_photos[i]),
              width: 72,
              height: 72,
              fit: BoxFit.cover,
            ),
          ),
          Positioned(
            top: 2,
            right: 2,
            child: GestureDetector(
              onTap: () => _removePhoto(i),
              child: Container(
                width: 22,
                height: 22,
                decoration: const BoxDecoration(
                  color: Colors.black54,
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.close, size: 14, color: Colors.white),
              ),
            ),
          ),
        ],
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.editing == null ? '添加足迹' : '编辑足迹')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text('足迹图标', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final c in PlaceCategory.values)
                GestureDetector(
                  onTap: () => setState(() => _category = c),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 150),
                    padding: const EdgeInsets.all(5),
                    decoration: BoxDecoration(
                      color: _category == c ? Colors.teal.withOpacity(0.12) : Colors.transparent,
                      border: Border.all(
                        color: _category == c ? Colors.teal : Colors.grey.shade300,
                        width: _category == c ? 2 : 1,
                      ),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Image(
                      image: AssetImage('assets/markers/marker_${c.key}.png'),
                      width: 30,
                      height: 30,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 16),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _overseas,
            onChanged: (value) => setState(() {
              _overseas = value;
              if (!value) _recordAddress = true;
            }),
            title: Text(_overseas ? '境外地点' : '境内地点'),
            subtitle: Text(_overseas
                ? '可手动修改十进制经纬度'
                : '中国 · 可在全国范围内搜索'),
          ),
          const SizedBox(height: 8),
          if (_overseas) ...[
            TextField(
              controller: _coordCtl,
              keyboardType: TextInputType.text,
              decoration: const InputDecoration(
                labelText: '坐标（纬度, 经度）',
                hintText: '如 35.65861, 139.74556',
                helperText: '顺序为纬度在前、经度在后，支持"北纬xx 东经xx"',
                border: OutlineInputBorder(),
              ),
              onEditingComplete: () => _autoDetectPlace(force: true),
            ),
            Text(
              '输入坐标后自动识别并填写国家/城市（如东京塔 → 日本 · 东京）',
              style: const TextStyle(color: Colors.grey, fontSize: 12),
            ),
            const SizedBox(height: 8),
          ] else
            Text(
              '坐标：${widget.lat.toStringAsFixed(5)}, ${widget.lng.toStringAsFixed(5)}',
              style: const TextStyle(color: Colors.grey),
            ),
          const SizedBox(height: 12),
          TextField(
            controller: _title,
            decoration: const InputDecoration(labelText: '地点名称', border: OutlineInputBorder()),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _cityCtl,
                  decoration: const InputDecoration(
                    labelText: '城市',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: InkWell(
                  onTap: _pickNation,
                  child: InputDecorator(
                    decoration: const InputDecoration(
                      labelText: '国家',
                      border: OutlineInputBorder(),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            _nationCtl.text.isEmpty ? '点击选择' : _nationCtl.text,
                            style: TextStyle(
                              color: _nationCtl.text.isEmpty ? Colors.grey : null,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const Icon(Icons.expand_more, size: 18),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Text(
                  _hint.isEmpty
                      ? '城市已根据坐标自动识别，可手动修改；国家从标准列表选择'
                      : _hint,
                  style: TextStyle(
                    color: _hint.isEmpty ? Colors.grey : Colors.teal,
                    fontSize: 12,
                  ),
                ),
              ),
              if (_detecting)
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                IconButton(
                  tooltip: '根据坐标重新识别国家/城市',
                  icon: const Icon(Icons.my_location, size: 20, color: Colors.teal),
                  onPressed: () => _autoDetectPlace(force: true),
                ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _addressCtl,
            maxLines: 2,
            decoration: InputDecoration(
              labelText: '地址',
              hintText: _overseas ? '选填' : '搜索地点时自动带入，可修改',
              border: const OutlineInputBorder(),
            ),
          ),
          if (!_overseas)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: _recordAddress,
              onChanged: (value) =>
                  setState(() => _recordAddress = value ?? false),
              title: const Text('记录地址'),
              subtitle: const Text('取消勾选则保存足迹时不记录地址'),
            ),
          const SizedBox(height: 12),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('到访日期'),
            subtitle: Text(_dates.isEmpty ? '' : _dates.first),
            trailing: TextButton(
              onPressed: _pickPrimaryDate,
              child: const Text('选择'),
            ),
          ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final d in _dates.skip(1))
                InputChip(
                  label: Text(d),
                  onDeleted: () => _removeDate(d),
                  deleteIcon: const Icon(Icons.close, size: 16),
                ),
              ActionChip(
                avatar: const Icon(Icons.add, size: 16),
                label: const Text('添加日期'),
                onPressed: _addDate,
              ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _note,
            maxLines: 4,
            decoration: const InputDecoration(labelText: '位置记忆', border: OutlineInputBorder()),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: _pickPhotos,
            icon: const Icon(Icons.photo_library),
            label: Text('选择照片（${_photos.length}）'),
          ),
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text(
              '照片自动压缩（最长边 1280px，单张 ≤100 KB）；长按可拖动排序，点右上角叉删除',
              style: TextStyle(color: Colors.grey, fontSize: 12),
            ),
          ),
          if (_photos.isNotEmpty)
            SizedBox(
              height: 72,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: _photos.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (_, i) => DragTarget<int>(
                  onAccept: (from) => _reorderPhoto(from, i),
                  builder: (context, candidate, rejected) => LongPressDraggable<int>(
                    data: i,
                    feedback: Material(
                      color: Colors.transparent,
                      child: SizedBox(width: 72, height: 72, child: _photoTile(i)),
                    ),
                    childWhenDragging: Opacity(
                      opacity: 0.35,
                      child: _photoTile(i),
                    ),
                    child: _photoTile(i),
                  ),
                ),
              ),
            ),
          const SizedBox(height: 20),
          FilledButton(onPressed: _save, child: const Text('保存足迹')),
        ],
      ),
    );
  }
}

///足迹详情里的照片浏览：左右手动滑动翻页，保留照片原始宽高比，不裁切不变形。
class _PhotoGallery extends StatefulWidget {
  const _PhotoGallery({required this.paths});

  final List<String> paths;

  @override
  State<_PhotoGallery> createState() => _PhotoGalleryState();
}

class _PhotoGalleryState extends State<_PhotoGallery> {
  final PageController _controller = PageController();
  int _current = 0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.paths.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: 320,
          child: PageView.builder(
            controller: _controller,
            itemCount: total,
            onPageChanged: (i) => setState(() => _current = i),
            itemBuilder: (_, i) => Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  color: Colors.black12,
                  alignment: Alignment.center,
                  // contain：完整显示照片，竖版保持竖版，不拉伸不裁切。
                  child: Image.file(
                    PhotoStore().file(widget.paths[i]),
                    fit: BoxFit.contain,
                    width: double.infinity,
                    height: double.infinity,
                  ),
                ),
              ),
            ),
          ),
        ),
        if (total > 1) ...[
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text('${_current + 1} / $total',
                  style: const TextStyle(fontSize: 12, color: Colors.grey)),
            ],
          ),
        ],
      ],
    );
  }
}

///列表页纸飞机：线条折纸造型，与垃圾桶同为描边风格。
class _PaperPlanePainter extends CustomPainter {
  const _PaperPlanePainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    final w = size.width;
    final h = size.height;
    // 路径包围盒以 (0.5, 0.5) 为中心，保证在圆圈正中心。
    final path = Path()
      ..moveTo(w * 0.94, h * 0.08)
      ..lineTo(w * 0.06, h * 0.42)
      ..lineTo(w * 0.42, h * 0.56)
      ..lineTo(w * 0.54, h * 0.92)
      ..lineTo(w * 0.94, h * 0.08)
      ..moveTo(w * 0.42, h * 0.56)
      ..lineTo(w * 0.94, h * 0.08);
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _PaperPlanePainter oldDelegate) =>
      oldDelegate.color != color;
}

///木头铅笔简笔画：带橡皮头与笔芯线，与纸飞机/垃圾桶同为描边风格。
class _PencilPainter extends CustomPainter {
  const _PencilPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.45
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(size.width / 18.0);
    canvas.rotate(-math.pi / 4);
    // 橡皮头
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(-2.0, -7.0, 4.0, 1.8),
        const Radius.circular(0.4),
      ),
      paint,
    );
    // 笔身与削尖木头
    final body = Path()
      ..moveTo(-2.0, -5.2)
      ..lineTo(-2.0, 3.3)
      ..lineTo(0, 6.6)
      ..lineTo(2.0, 3.3)
      ..lineTo(2.0, -5.2);
    canvas.drawPath(body, paint);
    canvas.drawLine(const Offset(-2.0, 3.3), const Offset(2.0, 3.3), paint);
    // 笔芯
    final tip = Path()
      ..moveTo(-0.65, 5.0)
      ..lineTo(0, 6.6)
      ..lineTo(0.65, 5.0);
    canvas.drawPath(tip, paint);
    // 笔身木纹
    canvas.drawLine(const Offset(-0.5, -5.2), const Offset(-0.5, 2.0), paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _PencilPainter oldDelegate) =>
      oldDelegate.color != color;
}

class RecordsPage extends StatefulWidget {
  const RecordsPage({super.key});

  @override
  State<RecordsPage> createState() => _RecordsPageState();
}

class _RecordsPageState extends State<RecordsPage> {
  List<Visit> _visits = <Visit>[];

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final list = await VisitDb().all();
    if (!mounted) return;
    setState(() => _visits = list);
  }

  Future<void> _delete(Visit visit) async {
    await VisitDb().delete(visit.id!);
    for (final path in visit.photos) {
      await PhotoStore().remove(path);
    }
    await _reload();
  }

  /// 在垃圾桶左侧弹出二次确认小框，避免误删。
  Future<void> _confirmDelete(BuildContext buttonCtx, Visit visit) async {
    final box = buttonCtx.findRenderObject() as RenderBox?;
    if (box == null) return;
    final overlayBox =
        Overlay.of(buttonCtx).context.findRenderObject() as RenderBox;
    final offset = box.localToGlobal(Offset.zero, ancestor: overlayBox);
    final right = offset.dx - 4;
    final centerY = offset.dy + box.size.height / 2;
    final confirmed = await showMenu<bool>(
      context: buttonCtx,
      position: RelativeRect.fromLTRB(
        right - 132,
        centerY - 52,
        right,
        centerY + 52,
      ),
      color: Theme.of(buttonCtx).colorScheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      items: const [
        PopupMenuItem<bool>(
          value: true,
          height: 40,
          child: Text(
            '确认删除',
            style: TextStyle(color: Colors.red, fontSize: 14),
          ),
        ),
        PopupMenuItem<bool>(
          value: false,
          height: 40,
          child: Text('取消', style: TextStyle(fontSize: 14)),
        ),
      ],
    );
    if (confirmed == true) await _delete(visit);
  }

  Future<void> _edit(Visit visit) async {
    final edited = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(builder: (_) => AddVisitPage(editing: visit)),
    );
    if (edited == true) await _reload();
  }

  Widget _circleAction({
    required BuildContext context,
    required String tooltip,
    required VoidCallback onTap,
    required Widget child,
    double size = 36,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        child: Container(
          width: size,
          height: size,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: cs.outlineVariant),
          ),
          child: child,
        ),
      ),
    );
  }

  /// 横屏行：严格三等分（图标+标题 / 缩略图最多8张可滑 / 三按钮水平居中）。
  Widget _landscapeRow(
    BuildContext context,
    Visit v,
    List<String> photos,
    ColorScheme cs,
  ) {
    return Row(
      children: [
        Expanded(
          child: Row(
            children: [
              Image(
                image: AssetImage(
                  'assets/markers/marker_${v.placeCategory.key}.png',
                ),
                width: 26,
                height: 26,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      v.title,
                      style: const TextStyle(fontSize: 14),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      v.visitCount > 1
                          ? '${v.date} · 共 ${v.visitCount} 次'
                          : v.date,
                      style: const TextStyle(fontSize: 11),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: photos.isEmpty
              ? const SizedBox.shrink()
              : SizedBox(
                  height: 28,
                  // 26pt + 3pt 间距：8 张共 229pt，在横屏 1/3 区内可同屏展示并继续横滑。
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: photos.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 3),
                    itemBuilder: (_, p) => ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: Image.file(
                        PhotoStore().file(photos[p]),
                        width: 26,
                        height: 26,
                        fit: BoxFit.cover,
                      ),
                    ),
                  ),
                ),
        ),
        Expanded(
          child: Center(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _circleAction(
                  context: context,
                  tooltip: '在地图中查看',
                  size: 32,
                  onTap: () => Navigator.of(context).pop(v),
                  child: Transform.translate(
                    offset: const Offset(-2, 0),
                    child: CustomPaint(
                      size: const Size(18, 18),
                      painter: _PaperPlanePainter(color: cs.onSurfaceVariant),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                _circleAction(
                  context: context,
                  tooltip: '编辑足迹',
                  size: 32,
                  onTap: () => _edit(v),
                  child: CustomPaint(
                    size: const Size(20, 20),
                    painter: _PencilPainter(color: cs.onSurfaceVariant),
                  ),
                ),
                const SizedBox(width: 8),
                Builder(
                  builder: (btnCtx) => _circleAction(
                    context: context,
                    tooltip: '删除',
                    size: 32,
                    onTap: () => _confirmDelete(btnCtx, v),
                    child: Icon(
                      Icons.delete_outline,
                      size: 18,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final landscape = media.size.width > media.size.height;
    // 横屏背景整页铺满：不把 Scaffold 包在 SafeArea 里（那会露出无背景的留白边），
    // 只把安全区边距加在标题、行内容与底部，三个功能按钮仍避开灵动岛。
    final rowPad = landscape
        ? EdgeInsets.fromLTRB(
            media.padding.left + 12,
            10,
            media.padding.right + 12,
            10,
          )
        : const EdgeInsets.fromLTRB(16, 10, 16, 10);
    final scaffold = Scaffold(
      appBar: AppBar(
        toolbarHeight: landscape ? 38 : kToolbarHeight,
        centerTitle: false,
        titleSpacing: landscape ? media.padding.left + 16 : null,
        title: Text(
          '我的足迹',
          style: landscape ? const TextStyle(fontSize: 16) : null,
        ),
      ),
      body: _visits.isEmpty
          ? const Center(child: Text('还没有足迹'))
          : ListView.builder(
              padding: EdgeInsets.only(
                bottom: landscape ? media.padding.bottom : 0,
              ),
              itemCount: _visits.length,
              itemBuilder: (_, i) {
                final v = _visits[i];
                final photos = v.photos
                    .where((path) => PhotoStore().exists(path))
                    .toList(growable: false);
                final cs = Theme.of(context).colorScheme;
                return InkWell(
                  onTap: () => showVisitDetail(
                    context,
                    v,
                    onEdit: () => _edit(v),
                  ),
                  child: Padding(
                    padding: rowPad,
                    child: landscape
                        ? _landscapeRow(context, v, photos, cs)
                        : Row(
                      children: [
                        Image(
                          image: AssetImage(
                            'assets/markers/marker_${v.placeCategory.key}.png',
                          ),
                          width: 30,
                          height: 30,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    SizedBox(
                                      height: 18,
                                      child: Text(
                                        v.title,
                                        style: const TextStyle(fontSize: 15),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    SizedBox(
                                      height: 16,
                                      child: Text(
                                        v.visitCount > 1
                                            ? '${v.date} · 共 ${v.visitCount} 次'
                                            : v.date,
                                        style: const TextStyle(fontSize: 11),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (photos.isNotEmpty) ...[
                                const SizedBox(width: 2),
                                SizedBox(
                                  // 34×34 方形：上沿齐标题上沿、下沿齐日期下沿（18+16）。
                                  width: 110, // 3×34 + 2×4
                                  height: 34,
                                  child: ListView.separated(
                                    scrollDirection: Axis.horizontal,
                                    itemCount: photos.length,
                                    separatorBuilder: (_, __) => const SizedBox(width: 4),
                                    itemBuilder: (_, p) => ClipRRect(
                                      borderRadius: BorderRadius.circular(4),
                                      child: Image.file(
                                        PhotoStore().file(photos[p]),
                                        width: 34,
                                        height: 34,
                                        fit: BoxFit.cover,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: 4),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _circleAction(
                              context: context,
                              tooltip: '在地图中查看',
                              onTap: () => Navigator.of(context).pop(v),
                              child: Transform.translate(
                                offset: const Offset(-2, 0),
                                child: CustomPaint(
                                  size: const Size(20, 20),
                                  painter: _PaperPlanePainter(color: cs.onSurfaceVariant),
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                            _circleAction(
                              context: context,
                              tooltip: '编辑足迹',
                              onTap: () => _edit(v),
                              child: CustomPaint(
                                size: const Size(22, 22),
                                painter: _PencilPainter(color: cs.onSurfaceVariant),
                              ),
                            ),
                            const SizedBox(width: 4),
                            Builder(
                              builder: (btnCtx) => _circleAction(
                                context: context,
                                tooltip: '删除',
                                onTap: () => _confirmDelete(btnCtx, v),
                                child: Icon(
                                  Icons.delete_outline,
                                  size: 20,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
    );
    return scaffold;
  }
}

///地图左上角的统计徽标：地点总数 + 覆盖国家/城市数。
class _CoverageBadge extends StatelessWidget {
  const _CoverageBadge({
    required this.countries,
    required this.cities,
    required this.places,
  });

  final int countries;
  final int cities;
  final int places;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.92),
        borderRadius: BorderRadius.circular(16),
        boxShadow: const [
          BoxShadow(color: Color(0x22000000), blurRadius: 6, offset: Offset(0, 2)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.place, size: 16, color: Colors.red),
              const SizedBox(width: 4),
              Text('$places 个地点',
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.public, size: 14, color: Colors.red),
              const SizedBox(width: 3),
              Text('$countries 国', style: const TextStyle(fontSize: 12, color: Colors.black54)),
              const SizedBox(width: 8),
              const Icon(Icons.location_city, size: 14, color: Colors.red),
              const SizedBox(width: 3),
              Text('$cities 城', style: const TextStyle(fontSize: 12, color: Colors.black54)),
            ],
          ),
        ],
      ),
    );
  }
}
