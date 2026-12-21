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
  LatLng _center = const LatLng(31.2304, 121.4737);
  MapType _mapType = MapType.normal;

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
          onTap: () => _showVisit(v),
        ),
    };
    if (_picked != null) {
      set.add(Marker(id: 'picked', position: _picked!, icon: MarkerIcons.picked));
    }
    return set;
  }

  ///点击已保存足迹：弹出详情卡，展示打卡时上传的照片。
  void _showVisit(Visit visit) {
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
                '${visit.date} · ${visit.placeCategory.label}'
                '${visit.city.isEmpty ? '' : ' · ${visit.city}'}',
                style: const TextStyle(color: Colors.grey, fontSize: 13),
              ),
              if (visit.note.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(visit.note, style: const TextStyle(fontSize: 14)),
              ],
              const SizedBox(height: 16),
              if (visit.photos.isEmpty)
                const Text('这条足迹没有上传照片', style: TextStyle(color: Colors.grey))
              else
                ...visit.photos.map((path) {
                  final file = File(path);
                  if (!file.existsSync()) return const SizedBox.shrink();
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.file(
                        file,
                        width: double.infinity,
                        height: 220,
                        fit: BoxFit.cover,
                      ),
                    ),
                  );
                }),
            ],
          ),
        ),
      ),
    );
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
      });
    }
  }

  Future<void> _openRecords() async {
    final picked = await Navigator.of(context).push<Visit>(
      MaterialPageRoute<Visit>(builder: (_) => const RecordsPage()),
    );
    if (picked != null) {
      _controller?.moveCamera(
        CameraUpdate.newLatLngZoom(LatLng(picked.lat, picked.lng), 15),
        animated: true,
      );
    }
  }

  Future<void> _exportPng(String label, double zoom) async {
    final controller = _controller;
    if (controller == null) return;
    try {
      final result = await MapExport(controller: controller, visits: _visits)
          .exportPng(label, zoom);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(result.savedToGallery
            ? '已保存到相册：$label（拍立得样式）'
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
    final result = await Navigator.of(context).push<PoiResult>(
      MaterialPageRoute<PoiResult>(
        builder: (_) => SearchPage(
              lat: _center.latitude,
              lng: _center.longitude,
              overseas: looksOverseas(_center.latitude, _center.longitude),
            ),
      ),
    );
    if (result == null) return;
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
        title: const Text('足迹地图'),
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
            tooltip: '地点搜索',
            onPressed: _openSearch,
            icon: const Icon(Icons.search),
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
                _exportPng('城市', 13);
              } else if (value == 'region') {
                _exportPng('区域', 9);
              } else if (value == 'country') {
                _exportPng('全国', 5);
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'city', child: Text('导出城市地图')),
              PopupMenuItem(value: 'region', child: Text('导出区域地图')),
              PopupMenuItem(value: 'country', child: Text('导出全国地图')),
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
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _addVisit,
        icon: const Icon(Icons.add_location_alt),
        label: const Text('添加足迹'),
      ),
    );
  }
}

class AddVisitPage extends StatefulWidget {
  const AddVisitPage({
    super.key,
    required this.lat,
    required this.lng,
    this.initialTitle = '',
    this.initialCity = '',
    this.initialNation = '',
    this.initialOverseas = false,
  });

  final double lat;
  final double lng;
  final String initialTitle;
  final String initialCity;
  final String initialNation;
  final bool initialOverseas;

  @override
  State<AddVisitPage> createState() => _AddVisitPageState();
}

class _AddVisitPageState extends State<AddVisitPage> {
  final _title = TextEditingController();
  final _note = TextEditingController();
  late final TextEditingController _latCtl;
  late final TextEditingController _lngCtl;
  late String _date;
  late bool _overseas;
  PlaceCategory _category = PlaceCategory.scenic;
  late final TextEditingController _cityCtl;
  late final TextEditingController _nationCtl;
  final List<String> _photos = <String>[];
  bool _detecting = false;
  String _hint = '';

  @override
  void initState() {
    super.initState();
    _date = DateFormat('yyyy-MM-dd').format(DateTime.now());
    _title.text = widget.initialTitle;
    _overseas = widget.initialOverseas;
    _latCtl = TextEditingController(text: widget.lat.toStringAsFixed(6));
    _lngCtl = TextEditingController(text: widget.lng.toStringAsFixed(6));
    _cityCtl = TextEditingController(text: widget.initialCity);
    _nationCtl = TextEditingController(text: widget.initialNation);
    // 首屏异步反推国家/城市（境外/境内点选都适用），不阻塞页面展示。
    WidgetsBinding.instance.addPostFrameCallback((_) => _autoDetectPlace());
  }

  @override
  void dispose() {
    _title.dispose();
    _note.dispose();
    _latCtl.dispose();
    _lngCtl.dispose();
    _cityCtl.dispose();
    _nationCtl.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final initial = DateFormat('yyyy-MM-dd').parse(_date);
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2000),
      lastDate: DateTime.now(),
    );
    if (picked != null) {
      setState(() => _date = DateFormat('yyyy-MM-dd').format(picked));
    }
  }

  Future<void> _pickPhotos() async {
    final paths = await PhotoStore().pickAndSave();
    if (paths.isNotEmpty && mounted) setState(() => _photos.addAll(paths));
  }

  /// 根据国家/城市预填情况决定是否需要自动反推。
  /// 境内坐标：腾讯逆地址解析返回省市区，国家固定「中国」；
  /// 境外坐标：海外接口返回 nation + 市级，直接推荐「日本 / 东京」。
  /// 已有预填值（来自地点搜索）时不覆盖，避免覆盖用户已确认的结果。
  Future<void> _autoDetectPlace({bool force = false}) async {
    final lat = double.tryParse(_latCtl.text.trim());
    final lng = double.tryParse(_lngCtl.text.trim());
    if (lat == null || lng == null) return;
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
        if (hint.nation.isNotEmpty) _nationCtl.text = hint.nation;
        if (hint.city.isNotEmpty) _cityCtl.text = hint.city;
        _detecting = false;
        final suffix = hint.address.isEmpty ? '' : '（${hint.address}）';
        _hint = '已根据坐标识别：${hint.nation} · ${hint.city}$suffix';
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
      final parsedLat = double.tryParse(_latCtl.text.trim());
      final parsedLng = double.tryParse(_lngCtl.text.trim());
      if (parsedLat == null || parsedLng == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('经纬度格式不正确')),
        );
        return;
      }
      lat = parsedLat;
      lng = parsedLng;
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
          const Text('足迹类型', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              for (final c in PlaceCategory.values)
                ChoiceChip(
                  avatar: Image(
                    image: AssetImage('assets/markers/marker_${c.key}.png'),
                    width: 20,
                    height: 20,
                  ),
                  label: Text(c.label),
                  selected: _category == c,
                  onSelected: (_) => setState(() => _category = c),
                ),
            ],
          ),
          const SizedBox(height: 16),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _overseas,
            onChanged: (value) => setState(() => _overseas = value),
            title: const Text('境外地点'),
            subtitle: Text(_overseas
                ? '按 WGS84 记录，可手动修改经纬度'
                : '按 GCJ-02 记录（中国大陆）'),
          ),
          const SizedBox(height: 8),
          if (_overseas) ...[
            TextField(
              controller: _latCtl,
              keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
              decoration: const InputDecoration(
                labelText: '纬度 latitude',
                border: OutlineInputBorder(),
              ),
              onEditingComplete: () => _autoDetectPlace(force: true),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _lngCtl,
              keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
              decoration: const InputDecoration(
                labelText: '经度 longitude',
                border: OutlineInputBorder(),
              ),
              onEditingComplete: () => _autoDetectPlace(force: true),
            ),
            Text(
              '输入经纬度后会自动识别国家/城市（如东京塔 → 日本 · 东京）',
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
                    labelText: '城市（统计用）',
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
                      labelText: '国家（统计用）',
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
            decoration: const InputDecoration(labelText: '备注', border: OutlineInputBorder()),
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
                return ListTile(
                  title: Text(v.title),
                  subtitle: Text(
                    '${v.date} · ${v.placeCategory.label}${v.note.isEmpty ? '' : ' · ${v.note}'}',
                  ),
                  onTap: () => Navigator.of(context).pop(v),
                  trailing: IconButton(
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () => _delete(v),
                  ),
                );
              },
            ),
    );
  }
}

///地图左上角的覆盖统计徽标：足迹覆盖多少个国家、多少个城市。
class _CoverageBadge extends StatelessWidget {
  const _CoverageBadge({required this.countries, required this.cities});

  final int countries;
  final int cities;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.92),
        borderRadius: BorderRadius.circular(20),
        boxShadow: const [
          BoxShadow(color: Color(0x22000000), blurRadius: 6, offset: Offset(0, 2)),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.public, size: 16, color: Colors.red),
          const SizedBox(width: 4),
          Text('$countries 国', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
          const SizedBox(width: 10),
          const Icon(Icons.location_city, size: 16, color: Colors.red),
          const SizedBox(width: 4),
          Text('$cities 城', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
        ],
      ),
    );
  }
}
