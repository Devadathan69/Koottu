import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/language.dart';
import '../core/session.dart';
import '../core/theme.dart';
import '../shared/forms.dart';
import '../shared/ui.dart';

int indianFinancialYear(DateTime now) {
  final india = now.toUtc().add(const Duration(hours: 5, minutes: 30));
  return india.month < DateTime.april ? india.year - 1 : india.year;
}

class FinancialYearReport extends ConsumerWidget {
  const FinancialYearReport({super.key});

  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final session = ref.watch(sessionProvider);
    return PageFrame(
      'fyReport',
      session.role == 'leader' && session.token != null
          ? _YearBody(key: ValueKey(session.generation))
          : Notice(tr(c, 'role_forbidden'), error: true),
      subtitle: session.me?['group']?['name'],
    );
  }
}

class _YearBody extends ConsumerStatefulWidget {
  const _YearBody({super.key});
  @override
  ConsumerState<_YearBody> createState() => _YearBodyState();
}

class _YearBodyState extends ConsumerState<_YearBody> with ApiActions {
  Session get api => ref.read(sessionProvider);
  String t(String key) => tr(context, key);
  int year = indianFinancialYear(DateTime.now());
  String get path => '/finance/years/$year';
  // Finance reads and exports must never use the offline snapshot cache.
  Future<Json>? report;

  void select(int? value) {
    if (value == null || busy) return;
    setState(() {
      year = value;
      error = null;
      report = null;
    });
  }

  Future<void> export(bool sandbox) async {
    final generation = api.generation;
    final csv = await api.request('GET', '$path.csv');
    if (!mounted || generation != api.generation || api.role != 'leader') {
      return;
    }
    await FilePicker.saveFile(
      dialogTitle: t('fyCsv'),
      fileName: 'Koottu-${sandbox ? "sandbox-" : ""}FY-$year-${year + 1}.csv',
      type: FileType.custom,
      allowedExtensions: ['csv'],
      bytes: Uint8List.fromList(utf8.encode(csv['text'] as String)),
    );
  }

  Widget balances(Json data, {String? worker}) => Panel(
    StackList([
      Text(
        worker ?? t('fyGroupDues'),
        style: Theme.of(context).textTheme.titleMedium,
      ),
      for (final (label, key) in const [
        ('fyOpening', 'opening_paise'),
        ('fyEarned', 'earned_paise'),
        ('fyAdjustments', 'adjustments_paise'),
        ('fyPaid', 'paid_paise'),
      ])
        figure(context, t(label), money(data[key], api.language)),
      const Divider(),
      figure(
        context,
        t('fyClosing'),
        money(data['closing_paise'], api.language),
      ),
    ], gap: 4),
    color: worker == null ? KoottuColors.leaf : Colors.white,
  );

  Widget render(Json data) {
    final years = <int>{
      year,
      ...List<int>.from(data['available_years']),
    }.toList()..sort((a, b) => b.compareTo(a));
    final lastDay = DateTime.parse(
      "${data['end_exclusive']}T00:00:00Z",
    ).subtract(const Duration(days: 1)).toIso8601String().split('T').first;
    final gaps = data['gaps'] as List;
    final sandbox = data['sandbox'] as bool;
    return StackList([
      Row(
        children: [
          Expanded(
            child: DropdownButtonFormField<int>(
              initialValue: year,
              isExpanded: true,
              decoration: InputDecoration(labelText: t('fySelect')),
              items: [
                for (final y in years)
                  DropdownMenuItem(value: y, child: Text('$y–${y + 1}')),
              ],
              onChanged: busy ? null : select,
            ),
          ),
          IconButton(
            tooltip: t('fyRefresh'),
            onPressed: busy ? null : () => select(year),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      Text("${data['start']} – $lastDay · Asia/Kolkata"),
      if (sandbox) Notice(t('fySandbox')),
      if (gaps.isNotEmpty) Notice(t('fyPartial'), error: true),
      balances(data['totals']),
      Text(t('fyBalanceNote')),
      Text(t('fyWorkerDates')),
      Panel(
        StackList([
          figure(
            context,
            t('fyReceipts'),
            money(data['buyer_receipts_paise'], api.language),
          ),
          Text(t('fyCashDates')),
          if (data['excluded_payments'] > 0)
            figure(context, t('fyExcluded'), data['excluded_payments']),
        ], gap: 6),
        color: KoottuColors.sky,
      ),
      ActionButton(
        'fyCsv',
        Icons.file_download_outlined,
        busy ? null : () => act(() => export(sandbox)),
      ),
      ...feedback,
      if (gaps.isNotEmpty) ...[
        subheading(context, 'fyGaps'),
        for (final gap in gaps)
          Panel(
            StackList([
              Text('${t("fyReference")} · ${gap["ledger_id"]}'),
              figure(
                context,
                t('fy_${gap['reason']}'),
                money(gap['amount_paise'], api.language),
              ),
            ], gap: 3),
            color: KoottuColors.honey,
          ),
      ],
      subheading(context, 'fyBreakdown'),
      if ((data['workers'] as List).isEmpty) Text(t('fyNoWorkers')),
      for (final worker in data['workers'])
        balances(worker, worker: worker['name']),
    ]);
  }

  @override
  Widget build(BuildContext c) => FutureBuilder<Json>(
    future: report ??= api.request('GET', path),
    builder: (c, s) {
      if (s.connectionState != ConnectionState.done) {
        return const LinearProgressIndicator();
      }
      if (s.hasError) {
        return StackList([
          Notice(humanError(c, s.error), error: true),
          ActionButton('retry', Icons.refresh, () => select(year)),
        ]);
      }
      return render(s.requireData);
    },
  );
}
