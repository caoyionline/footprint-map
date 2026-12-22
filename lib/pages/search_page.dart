import 'package:flutter/material.dart';

import '../services/poi_search.dart';

/// 搜索页返回给主页的结果。
/// addDirect=false：境内选点，主页把地图移到该点；
/// addDirect=true：境外直接打卡，主页直接打开添加足迹页，不经过地图选点。
class SearchOutcome {
  const SearchOutcome(this.poi, {this.addDirect = false});

  final PoiResult poi;
  final bool addDirect;
}

class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.lat,
    required this.lng,
    this.overseas = false,
  });

  final double lat;
  final double lng;
  final bool overseas;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final _keyword = TextEditingController();
  // 境外内嵌输入：地点名称 + 纬度 + 经度（不再弹小框）
  final _overseasTitle = TextEditingController();
  final _overseasLat = TextEditingController();
  final _overseasLng = TextEditingController();
  String? _overseasError;
  List<PoiResult> _results = <PoiResult>[];
  bool _loading = false;
  String? _error;
  // 境内走腾讯全国 POI 搜索；境外接口不覆盖，走手动坐标。默认跟随进入时的位置判断。
  late bool _overseas;

  @override
  void initState() {
    super.initState();
    _overseas = widget.overseas;
    // 预填当前位置坐标，境外时可直接修改
    _overseasLat.text = widget.lat.toStringAsFixed(6);
    _overseasLng.text = widget.lng.toStringAsFixed(6);
  }

  @override
  void dispose() {
    _keyword.dispose();
    _overseasTitle.dispose();
    _overseasLat.dispose();
    _overseasLng.dispose();
    super.dispose();
  }

  Future<void> _doSearch() async {
    final text = _keyword.text.trim();
    if (text.isEmpty) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await PoiSearch().search(
        keyword: text,
        lat: widget.lat,
        lng: widget.lng,
      );
      if (!mounted) return;
      setState(() => _results = list);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _results = <PoiResult>[];
        _error = e.toString().replaceFirst('StateError: ', '');
      });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// 境内：手动输入坐标弹框（保留原逻辑）
  Future<void> _manualInput() async {
    final titleCtl = TextEditingController();
    final latCtl = TextEditingController(text: widget.lat.toStringAsFixed(6));
    final lngCtl = TextEditingController(text: widget.lng.toStringAsFixed(6));
    String? message;

    final result = await showDialog<SearchOutcome>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('手动输入地点'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  '可在当地地图 App 长按地点取经纬度后填入。',
                  style: TextStyle(fontSize: 12, color: Colors.grey),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: titleCtl,
                  decoration: const InputDecoration(
                    labelText: '地点名称',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: latCtl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                  decoration: const InputDecoration(
                    labelText: '纬度 latitude',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: lngCtl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                  decoration: const InputDecoration(
                    labelText: '经度 longitude',
                    border: OutlineInputBorder(),
                  ),
                ),
                if (message != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(message!, style: const TextStyle(color: Colors.red, fontSize: 12)),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
            FilledButton(
              onPressed: () {
                final lat = double.tryParse(latCtl.text.trim());
                final lng = double.tryParse(lngCtl.text.trim());
                final name = titleCtl.text.trim();
                if (name.isEmpty) {
                  setDialogState(() => message = '请填写地点名称');
                  return;
                }
                if (lat == null || lng == null) {
                  setDialogState(() => message = '经纬度格式不正确');
                  return;
                }
                Navigator.pop(
                  ctx,
                  SearchOutcome(PoiResult(title: name, address: '手动输入', lat: lat, lng: lng)),
                );
              },
              child: const Text('使用此坐标'),
            ),
          ],
        ),
      ),
    );

    if (result != null && mounted) Navigator.of(context).pop(result);
  }

  /// 境外：内嵌输入后点「添加足迹」，直接带着名称/坐标进添加页
  void _directAdd() {
    final name = _overseasTitle.text.trim();
    final lat = double.tryParse(_overseasLat.text.trim());
    final lng = double.tryParse(_overseasLng.text.trim());
    if (name.isEmpty) {
      setState(() => _overseasError = '请填写地点名称');
      return;
    }
    if (lat == null || lng == null) {
      setState(() => _overseasError = '经纬度格式不正确');
      return;
    }
    setState(() => _overseasError = null);
    Navigator.of(context).pop(
      SearchOutcome(
        PoiResult(title: name, address: '手动输入 · WGS84', lat: lat, lng: lng),
        addDirect: true,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('搜索地点')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _overseas,
                  onChanged: (value) => setState(() {
                    _overseas = value;
                    _results = <PoiResult>[];
                    _error = null;
                    _overseasError = null;
                  }),
                  title: Text(_overseas ? '境外地点' : '境内地点'),
                  subtitle: Text(_overseas
                      ? '用下方（手动输入坐标）添加足迹'
                      : '可在全国范围内搜索地点'),
                ),
                const SizedBox(height: 8),
                if (!_overseas) ...[
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _keyword,
                          decoration: const InputDecoration(
                            labelText: '输入地点关键词',
                            border: OutlineInputBorder(),
                          ),
                          onSubmitted: (_) => _doSearch(),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: _loading ? null : _doSearch,
                        child: const Text('搜索'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: _manualInput,
                    icon: const Icon(Icons.edit_location_alt_outlined),
                    label: const Text('手动输入坐标'),
                  ),
                ] else ...[
                  // 境外：名称 + 坐标直接融进页面
                  const Text(
                    '可在当地地图 App 长按地点取经纬度后填入。境外坐标按 WGS84 记录。',
                    style: TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _overseasTitle,
                    decoration: const InputDecoration(
                      labelText: '地点名称',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _overseasLat,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                          decoration: const InputDecoration(
                            labelText: '纬度 latitude',
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _overseasLng,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                          decoration: const InputDecoration(
                            labelText: '经度 longitude',
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (_overseasError != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(_overseasError!,
                          style: const TextStyle(color: Colors.red, fontSize: 12)),
                    ),
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        onPressed: () => Navigator.of(context).pop(),
                        child: const Text('取消'),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: _directAdd,
                        child: const Text('添加足迹'),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          if (_loading) const LinearProgressIndicator(),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Text(_error!, style: const TextStyle(color: Colors.red)),
            ),
          Expanded(
            child: _results.isEmpty
                ? Center(child: Text(_overseas ? '填写名称与坐标后添加足迹' : '搜索地点，或手动输入坐标'))
                : ListView.separated(
                    itemCount: _results.length,
                    separatorBuilder: (_, __) => const Divider(height: 1, indent: 12),
                    itemBuilder: (_, i) {
                      final r = _results[i];
                      return InkWell(
                        onTap: () => Navigator.of(context).pop(SearchOutcome(r)),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Expanded(
                                flex: 3,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(r.title, style: const TextStyle(fontSize: 15)),
                                    if (r.address.isNotEmpty)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 3),
                                        child: Text(
                                          r.address,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontSize: 12, color: Colors.grey),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 12),
                              SizedBox(
                                width: 76,
                                child: Text(
                                  r.city.isEmpty ? '—' : r.city,
                                  textAlign: TextAlign.right,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 13, color: Colors.teal),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
