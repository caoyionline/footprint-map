import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_tencent_map/flutter_tencent_map.dart';
import 'package:intl/intl.dart';

import 'config.dart';
import 'data/db.dart';
import 'data/locations.dart';
import 'data/photo_store.dart';
import 'models/visit.dart';
import 'pages/search_page.dart';
import 'services/backup.dart';
import 'services/location_service.dart';
import 'services/map_export.dart';
import 'services/marker_icons.dart';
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
  LatLng? _picked;
  String? _pickedTitle;
  String _pickedCity = '';
  String _pickedNation = '';
  String _pickedAddress = '';
  LatLng _center = const LatLng(31.2304, 121.4737);
  MapType _mapType = MapType.satellite;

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
          id: 'v${v.id}',
          position: LatLng(v.lat, v.lng),
          icon: MarkerIcons.iconFor(v.category),
          infoWindow: InfoWindow(title: v.title, snippet: v.date),
          onTap: () => showVisitDetail(context, v),
        ),
    };
    if (_picked != null) {
      set.add(Marker(id: 'picked', position: _picked!, icon: MarkerIcons.picked));
    }
    return set;
  }

  Future<void> _addVisit() async {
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
    // 列表页可能删除过足迹，返回后必须重新读取，否则地图 Marker 仍是旧快照。
    final latest = await VisitDb().all();
    if (!mounted) return;
    setState(() => _visits = latest);
    if (picked != null) {
      _controller?.moveCamera(
        CameraUpdate.newLatLngZoom(LatLng(picked.lat, picked.lng), 15),
        animated: true,
      );
    }
  }

  Future<void> _exportPng(String label, String mode) async {
    final controller = _controller;
    if (controller == null) return;
    try {
      final result = await MapExport(controller: controller, visits: _visits)
          .exportPng(label, mode);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(result.savedToGallery
            ? '已保存到相册：$label地图（3:2）'
            : '图片已存到 App 内：${result.file.path}\n保存到相册失败，请检查相册权限')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('导出失败：$e')),
      );
    }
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
    final result = outcome.poi;
    // 境外：跳过地图选点（境外卫星图模糊），直接打开添加足迹页
    if (outcome.addDirect) {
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
      if (saved == true) await _reload();
      return;
    }
    // 境内：照旧移到选点位置并预填，由用户点「添加足迹」继续
    final target = LatLng(result.lat, result.lng);
    _controller?.moveCamera(
      CameraUpdate.newLatLngZoom(target, 16),
      animated: true,
    );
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
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('完整备份已导出：${file.path}')),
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
        toolbarHeight: 48,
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
          PopupMenuButton<MapType>(
            tooltip: '地图图层',
            onSelected: (type) => setState(() => _mapType = type),
            icon: const Icon(Icons.layers_outlined),
            itemBuilder: (_) => const [
              PopupMenuItem(value: MapType.normal, child: Text('标准地图')),
              PopupMenuItem(value: MapType.satellite, child: Text('卫星地图')),
              PopupMenuItem(value: MapType.dark, child: Text('暗色地图')),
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
                _exportPng('城市', 'city');
              } else if (value == 'country') {
                _exportPng('全国', 'country');
              } else if (value == 'world') {
                _exportPng('世界', 'world');
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'city', child: Text('导出城市地图')),
              PopupMenuItem(value: 'country', child: Text('导出全国地图')),
              PopupMenuItem(value: 'world', child: Text('导出世界地图')),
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
            onMapCreated: (controller) => _controller = controller,
            onCameraMoveEnd: (position) => _center = position.target,
            onTap: (latLng) => setState(() {
                  _picked = latLng;
                  _pickedTitle = null;
                  _pickedCity = '';
                  _pickedNation = '';
                }),
            markers: _markers(),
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
        ],
      ),
    );
  }
}

///足迹详情卡：地图点 Marker 与列表页点整行共用。
///行序：图标+名称 / 日期+城市 / 地址（缺则跳过）/ 位置记忆 / 照片。
void showVisitDetail(BuildContext context, Visit visit) {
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
              ],
            ),
            const SizedBox(height: 6),
            Text(
              <String>[
                visit.date,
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
                  .where((p) => File(p).existsSync())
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
    required this.lat,
    required this.lng,
    this.initialTitle = '',
    this.initialCity = '',
    this.initialNation = '',
    this.initialAddress = '',
    this.initialOverseas = false,
  });

  final double lat;
  final double lng;
  final String initialTitle;
  final String initialCity;
  final String initialNation;
  final String initialAddress;
  final bool initialOverseas;

  @override
  State<AddVisitPage> createState() => _AddVisitPageState();
}

class _AddVisitPageState extends State<AddVisitPage> {
  final _title = TextEditingController();
  final _note = TextEditingController();
  late final TextEditingController _coordCtl;
  late String _date;
  late bool _overseas;
  PlaceCategory _category = PlaceCategory.scenic;
  late final TextEditingController _cityCtl;
  late final TextEditingController _nationCtl;
  late final TextEditingController _addressCtl;
  bool _recordAddress = true;
  final List<String> _photos = <String>[];
  bool _detecting = false;
  String _hint = '';

  @override
  void initState() {
    super.initState();
    _date = DateFormat('yyyy-MM-dd').format(DateTime.now());
    _title.text = widget.initialTitle;
    _overseas = widget.initialOverseas;
    _coordCtl = TextEditingController(
      text: '${widget.lat.toStringAsFixed(5)}, ${widget.lng.toStringAsFixed(5)}',
    );
    _cityCtl = TextEditingController(text: widget.initialCity);
    _nationCtl = TextEditingController(text: widget.initialNation);
    _addressCtl = TextEditingController(text: widget.initialAddress);
    _recordAddress = !widget.initialOverseas;
    // 首屏异步反推国家/城市（境外/境内点选都适用），不阻塞页面展示。
    WidgetsBinding.instance.addPostFrameCallback((_) => _autoDetectPlace());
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

  Future<void> _pickDate() async {
    final initial = DateFormat('yyyy-MM-dd').parse(_date);
    final picked = await showVisitDatePicker(context: context, initial: initial);
    if (picked != null) {
      setState(() => _date = DateFormat('yyyy-MM-dd').format(picked));
    }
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
    double lat = widget.lat;
    double lng = widget.lng;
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
    await VisitDb().insert(Visit(
      title: title,
      date: _date,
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
    ));
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('添加足迹')),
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
            title: const Text('境外地点'),
            subtitle: Text(_overseas
                ? '按 WGS84 记录，可手动修改经纬度'
                : '按 GCJ-02 记录（中国大陆）'),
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
            subtitle: Text(_date),
            trailing: TextButton(onPressed: _pickDate, child: const Text('选择')),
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
              '照片会自动压缩：最长边 1280px，单张不超过 100 KB',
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
                itemBuilder: (_, i) => ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: Image.file(File(_photos[i]), width: 72, height: 72, fit: BoxFit.cover),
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
                    File(widget.paths[i]),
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
    final path = Path()
      ..moveTo(w * 0.96, h * 0.06)
      ..lineTo(w * 0.06, h * 0.46)
      ..lineTo(w * 0.42, h * 0.62)
      ..lineTo(w * 0.60, h * 0.96)
      ..lineTo(w * 0.96, h * 0.06)
      ..moveTo(w * 0.42, h * 0.62)
      ..lineTo(w * 0.96, h * 0.06);
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _PaperPlanePainter oldDelegate) =>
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('足迹列表')),
      body: _visits.isEmpty
          ? const Center(child: Text('还没有足迹'))
          : ListView.builder(
              itemCount: _visits.length,
              itemBuilder: (_, i) {
                final v = _visits[i];
                final photos = v.photos
                    .where((path) => File(path).existsSync())
                    .take(3)
                    .toList(growable: false);
                final cs = Theme.of(context).colorScheme;
                return ListTile(
                  contentPadding: const EdgeInsets.only(left: 16, right: 8),
                  horizontalTitleGap: 8,
                  leading: Image(
                    image: AssetImage(
                      'assets/markers/marker_${v.placeCategory.key}.png',
                    ),
                    width: 30,
                    height: 30,
                  ),
                  title: Row(
                    children: [
                      Expanded(
                        child: Text(
                          v.title,
                          style: const TextStyle(fontSize: 15),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (photos.isNotEmpty) ...[
                        const SizedBox(width: 6),
                        SizedBox(
                          width: 86,
                          height: 30,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            itemCount: photos.length,
                            separatorBuilder: (_, __) => const SizedBox(width: 4),
                            itemBuilder: (_, p) => ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: Image.file(
                                File(photos[p]),
                                width: 26,
                                height: 30,
                                fit: BoxFit.cover,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  subtitle: Text(v.date, style: const TextStyle(fontSize: 11)),
                  onTap: () => showVisitDetail(context, v),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Tooltip(
                        message: '在地图中查看',
                        child: InkWell(
                          onTap: () => Navigator.of(context).pop(v),
                          child: Container(
                            width: 36,
                            height: 36,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(color: cs.outlineVariant),
                            ),
                            child: CustomPaint(
                              size: const Size(20, 20),
                              painter: _PaperPlanePainter(color: cs.onSurfaceVariant),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Tooltip(
                        message: '删除',
                        child: InkWell(
                          onTap: () => _delete(v),
                          child: Container(
                            width: 36,
                            height: 36,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(color: cs.outlineVariant),
                            ),
                            child: Icon(Icons.delete_outline, size: 20, color: cs.onSurfaceVariant),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
    );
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
