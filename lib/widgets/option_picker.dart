import 'package:flutter/material.dart';

import '../data/locations.dart';

/// 通用「可搜索单选」底部弹层：支持中文/拼音/国家码筛选，按拼音首字母分组。
/// 用于国家、城市的下拉选择，避免手动输入造成名称口径不一致。
class OptionPicker extends StatefulWidget {
  const OptionPicker({
    super.key,
    required this.title,
    required this.options,
    this.selected,
    this.hint = '输入关键字，如 日本 / rb / JP',
    this.allowCustom = false,
  });

  final String title;
  final List<LocationOption> options;
  final String? selected;
  final String hint;
  /// 允许列表里没有时手动输入自定义值（城市长尾场景保留兜底）。
  final bool allowCustom;

  static Future<LocationOption?> show(
    BuildContext context, {
    required String title,
    required List<LocationOption> options,
    String? selected,
    String hint = '输入关键字，如 日本 / rb / JP',
    bool allowCustom = false,
  }) {
    return showModalBottomSheet<LocationOption?>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => OptionPicker(
        title: title,
        options: options,
        selected: selected,
        hint: hint,
        allowCustom: allowCustom,
      ),
    );
  }

  @override
  State<OptionPicker> createState() => _OptionPickerState();
}

class _OptionPickerState extends State<OptionPicker> {
  final _query = TextEditingController();
  List<LocationOption> _filtered = <LocationOption>[];

  @override
  void initState() {
    super.initState();
    _filtered = List<LocationOption>.from(widget.options);
    _query.addListener(() => _apply(_query.text));
  }

  void _apply(String q) {
    setState(() {
      _filtered = widget.options.where((o) => o.matches(q)).toList();
    });
  }

  void _pick(LocationOption option) => Navigator.of(context).pop(option);

  void _custom() {
    final q = _query.text.trim();
    if (q.isEmpty) return;
    _pick(LocationOption(q, '', ''));
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final canCustom = widget.allowCustom && _query.text.trim().isNotEmpty &&
        !_filtered.any((o) => o.name == _query.text.trim());
    return Container(
      height: MediaQuery.of(context).size.height * 0.72,
      decoration: BoxDecoration(
        color: theme.scaffoldBackgroundColor,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      ),
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Row(
                children: [
                  Text(widget.title, style: theme.textTheme.titleMedium),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                controller: _query,
                autofocus: true,
                decoration: InputDecoration(
                  hintText: widget.hint,
                  prefixIcon: const Icon(Icons.search),
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: ListView.separated(
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                itemCount: _filtered.length + (canCustom ? 1 : 0),
                separatorBuilder: (_, __) => const Divider(height: 1, indent: 16),
                itemBuilder: (context, i) {
                  if (canCustom && i == _filtered.length) {
                    return ListTile(
                      leading: const Icon(Icons.add, color: Colors.teal),
                      title: Text('使用「${_query.text.trim()}」',
                          style: const TextStyle(color: Colors.teal)),
                      subtitle: const Text('列表中未找到，手动输入该名称'),
                      onTap: _custom,
                    );
                  }
                  final o = _filtered[i];
                  final isSelected = widget.selected == o.name;
                  return ListTile(
                    title: Text(o.name,
                        style: TextStyle(
                          fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                          color: isSelected ? Colors.teal : null,
                        )),
                    subtitle: o.pinyin.isEmpty
                        ? null
                        : Text(o.pinyin.toUpperCase() +
                            (o.code.isNotEmpty ? '  ·  ${o.code}' : '')),
                    trailing: isSelected
                        ? const Icon(Icons.check, color: Colors.teal)
                        : null,
                    onTap: () => _pick(o),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
