import 'package:flutter/material.dart';

/// 到访日期选择器：年份下拉 + 月份点选 + 该月小日历选日。
/// 返回选中的日期，取消返回 null。
Future<DateTime?> showVisitDatePicker({
  required BuildContext context,
  required DateTime initial,
}) {
  return showDialog<DateTime?>(
    context: context,
    builder: (_) => _VisitDateDialog(initial: initial),
  );
}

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

  void _setMonth(int m) {
    setState(() {
      _month = m;
      if (_day > _daysInMonth) _day = _daysInMonth;
    });
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final years = List<int>.generate(now.year - 2000 + 1, (i) => now.year - i);
    if (!years.contains(_year)) years.insert(0, _year);
    final total = _leading + _daysInMonth;
    const weekdays = ['一', '二', '三', '四', '五', '六', '日'];

    return AlertDialog(
      title: const Text('选择到访日期'),
      contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
      content: SizedBox(
        width: 336,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Text('年份', style: TextStyle(fontSize: 14)),
                  const SizedBox(width: 12),
                  DropdownButton<int>(
                    value: _year,
                    items: [
                      for (final y in years)
                        DropdownMenuItem<int>(value: y, child: Text('$y 年')),
                    ],
                    onChanged: _setYear,
                  ),
                ],
              ),
              const SizedBox(height: 10),
              const Text('月份', style: TextStyle(fontSize: 14)),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (var m = 1; m <= 12; m++)
                    SizedBox(
                      width: 48,
                      child: ChoiceChip(
                        label: Text('$m月'),
                        labelPadding: const EdgeInsets.symmetric(horizontal: 0),
                        padding: EdgeInsets.zero,
                        selected: _month == m,
                        onSelected: (_) => _setMonth(m),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Text('$_month 月', style: const TextStyle(fontSize: 14)),
              const SizedBox(height: 4),
              Row(
                children: [
                  for (final w in weekdays)
                    Expanded(
                      child: Center(
                        child: Text(w, style: const TextStyle(fontSize: 12, color: Colors.grey)),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 2),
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
                        color: selected ? Colors.red : Colors.transparent,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        '$day',
                        style: TextStyle(
                          fontSize: 13,
                          color: selected ? Colors.white : Colors.black87,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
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
