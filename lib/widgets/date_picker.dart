import 'package:flutter/material.dart';

/// 到访日期选择器：Material 风格弹窗。
/// 顶部年份/月份两个下拉（月份显示英文缩写），下方日历点选「日」。
Future<DateTime?> showVisitDatePicker({
  required BuildContext context,
  required DateTime initial,
}) {
  return showDialog<DateTime?>(
    context: context,
    builder: (_) => _VisitDateDialog(initial: initial),
  );
}

const List<String> _monthAbbr = <String>[
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

class _VisitDateDialog extends StatefulWidget {
  const _VisitDateDialog({required this.initial});

  final DateTime initial;

  @override
  State<_VisitDateDialog> createState() => _VisitDateDialogState();
}

class _VisitDateDialogState extends State<_VisitDateDialog> {
  late int _year;
  late int _month;
  late int _day;

  @override
  void initState() {
    super.initState();
    _year = widget.initial.year;
    _month = widget.initial.month;
    _day = widget.initial.day;
  }

  int get _daysInMonth => DateTime(_year, _month + 1, 0).day;
  int get _leading => DateTime(_year, _month, 1).weekday - 1; // 周一=0

  void _setYear(int? y) {
    if (y == null) return;
    setState(() {
      _year = y;
      if (_day > _daysInMonth) _day = _daysInMonth;
    });
  }

  void _setMonth(int? m) {
    if (m == null) return;
    setState(() {
      _month = m;
      if (_day > _daysInMonth) _day = _daysInMonth;
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final now = DateTime.now();
    final years = List<int>.generate(now.year - 2000 + 1, (i) => now.year - i);
    if (!years.contains(_year)) years.insert(0, _year);
    final total = _leading + _daysInMonth;
    const weekdays = ['一', '二', '三', '四', '五', '六', '日'];
    const dropdownStyle = TextStyle(fontSize: 16, fontWeight: FontWeight.w500);

    return AlertDialog(
      title: const Text('选择到访日期'),
      contentPadding: EdgeInsets.zero,
      content: SizedBox(
        width: 336,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 顶部选择区：年份 + 月份（英文缩写），与上一版日历的头部分区呼应。
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              color: cs.surfaceContainerHighest,
              child: Row(
                children: [
                  DropdownButton<int>(
                    value: _year,
                    style: dropdownStyle.copyWith(color: cs.onSurface),
                    underline: const SizedBox.shrink(),
                    items: [
                      for (final y in years)
                        DropdownMenuItem<int>(value: y, child: Text('$y 年')),
                    ],
                    onChanged: _setYear,
                  ),
                  const SizedBox(width: 12),
                  DropdownButton<int>(
                    value: _month,
                    style: dropdownStyle.copyWith(color: cs.onSurface),
                    underline: const SizedBox.shrink(),
                    items: [
                      for (var m = 1; m <= 12; m++)
                        DropdownMenuItem<int>(value: m, child: Text(_monthAbbr[m - 1])),
                    ],
                    onChanged: _setMonth,
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 14, 12, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      for (final w in weekdays)
                        Expanded(
                          child: Center(
                            child: Text(
                              w,
                              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  GridView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 7,
                      mainAxisSpacing: 2,
                      crossAxisSpacing: 2,
                      childAspectRatio: 1.15,
                    ),
                    itemCount: total,
                    itemBuilder: (ctx, i) {
                      if (i < _leading) return const SizedBox.shrink();
                      final day = i - _leading + 1;
                      final selected = day == _day;
                      return InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: () => setState(() => _day = day),
                        child: Container(
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: selected ? cs.primary : Colors.transparent,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            '$day',
                            style: TextStyle(
                              fontSize: 13,
                              color: selected ? cs.onPrimary : cs.onSurface,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(DateTime(_year, _month, _day)),
          child: const Text('确定'),
        ),
      ],
    );
  }
}
