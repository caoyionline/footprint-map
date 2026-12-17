import 'package:flutter/material.dart';

import '../services/poi_search.dart';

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
  List<PoiResult> _results = <PoiResult>[];
  bool _loading = false;
  String? _error;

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
      if (list.isEmpty && widget.overseas) {
        setState(() => _error = '境外地点搜索需开通腾讯海外服务，可用下方「手动输入坐标」打卡');
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _results = <PoiResult>[];
        _error = widget.overseas
            ? '境外地点搜索需开通腾讯海外服务，请用「手动输入坐标」打卡'
            : e.toString().replaceFirst('StateError: ', '');
      });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _manualInput() async {
    final titleCtl = TextEditingController();
    final latCtl = TextEditingController(text: widget.lat.toStringAsFixed(6));
    final lngCtl = TextEditingController(text: widget.lng.toStringAsFixed(6));
    String? message;

    final result = await showDialog<PoiResult>(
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
                  '可在当地地图 App 长按地点取经纬度后填入。境外坐标按 WGS84 记录。',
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
                  PoiResult(title: name, address: '手动输入 · WGS84', lat: lat, lng: lng),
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.overseas ? '添加境外地点' : '地点搜索')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _keyword,
                        decoration: const InputDecoration(
                          labelText: '关键词',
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
                  label: const Text('手动输入坐标（境外可用）'),
                ),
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
                ? const Center(child: Text('搜索地点，或手动输入坐标'))
                : ListView.builder(
                    itemCount: _results.length,
                    itemBuilder: (_, i) {
                      final r = _results[i];
                      return ListTile(
                        title: Text(r.title),
                        subtitle: Text(r.address),
                        onTap: () => Navigator.of(context).pop(r),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
