import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/ballistic_record.dart';
import '../widgets/custom_dashboard_charts.dart';
import '../widgets/trend_chart.dart';
import '../widgets/dashboard_modern_widgets.dart';
import '../services/report_helper.dart';
import '../services/report_generator.dart';
import '../services/svg_chart_generator.dart';
import '../services/date_parser_helper.dart';
import 'entry_tab.dart';

class DashboardTab extends StatefulWidget {
  final String currentModule;
  final List<BallisticRecord> records;
  final VoidCallback onGoToLogs;
  final Future<void> Function(String scope)? onClearAllRecords;

  const DashboardTab({
    Key? key,
    required this.currentModule,
    required this.records,
    required this.onGoToLogs,
    this.onClearAllRecords,
  }) : super(key: key);

  @override
  State<DashboardTab> createState() => _DashboardTabState();
}

class _CadenceStats {
  final int tests;
  final int rounds;
  final int passed;
  final Map<String, int> testTypeCounts;
  final Map<String, Map<String, int>> testCaliberCounts;

  const _CadenceStats({
    required this.tests,
    required this.rounds,
    required this.passed,
    this.testTypeCounts = const {},
    this.testCaliberCounts = const {},
  });

  double get passRate => tests > 0 ? (passed / tests) * 100.0 : 0.0;
}

class _DashboardTabState extends State<DashboardTab> {
  // Unified global filters controlling the entire dashboard workspace
  String _selectedTime = 'Overall';
  String _selectedShift = 'All Shifts';
  DateTimeRange? _customDateRange;
  String _selectedLot = 'Overall';
  String _selectedCaliber = 'All';
  String _selectedTestName = 'All';

  // Workspace segmented tab: 0 = Overview & Volume, 1 = SPC Matrix, 2 = Distribution & Logs
  int _activeWorkspaceTab = 0;
  bool _isSpcMaximized = false;

  int? _selectedLotYear;

  static final NumberFormat _intFmt = NumberFormat('#,###');

  static int? extractLotYear(String lotNo, [String? timestamp]) {
    final clean = lotNo.trim();
    // 1. Matches /26, /2026, -26, / 26
    final match = RegExp(r'[/\-](\d{2,4})\b').firstMatch(clean);
    if (match != null) {
      int yr = int.parse(match.group(1)!);
      if (yr < 100) yr += 2000;
      return yr;
    }
    // 2. Matches 202x
    final matchEnd = RegExp(r'\b(20\d{2})\b').firstMatch(clean);
    if (matchEnd != null) {
      return int.parse(matchEnd.group(1)!);
    }
    // 3. Fallback to timestamp if available
    if (timestamp != null && timestamp.isNotEmpty) {
      final t = timestamp.trim();
      try {
        if (t.contains('/')) {
          final parts = t.split(' ')[0].split('/');
          if (parts.length >= 3) {
            int y = int.parse(parts[2]);
            if (y < 100) y += 2000;
            return y;
          }
        }
        if (t.contains('-')) {
          final parts = t.split(' ')[0].split('-');
          if (parts.length >= 3) {
            int y = int.parse(parts[0]);
            return y;
          }
        }
      } catch (_) {}
    }
    return null;
  }

  @override
  void didUpdateWidget(DashboardTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.currentModule != oldWidget.currentModule) {
      setState(() {
        _selectedTestName = 'All';
        _selectedCaliber = 'All';
        _selectedLot = 'Overall';
        _activeWorkspaceTab = 0;
      });
    }
  }

  String _formatDate(DateTime d) {
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  /// Parses only strings that contain an explicit calendar date (never falls back to today for time-only strings).
  DateTime? parseExplicitDate(String raw, {bool preferDayFirst = true}) {
    final d = BallisticDateParser.parseDate(raw, preferDayFirst: preferDayFirst);
    if (d == null) return null;
    return DateTime(d.year, d.month, d.day);
  }

  DateTime? parseTimestamp(String timestamp) {
    final explicit = parseExplicitDate(timestamp, preferDayFirst: false);
    if (explicit != null) return explicit;
    final t = timestamp.trim();
    if (t.isEmpty) return null;
    if (t.toLowerCase().contains('am') || t.toLowerCase().contains('pm') || t.contains(':')) {
      final now = DateTime.now();
      return DateTime(now.year, now.month, now.day);
    }
    return null;
  }

  /// Strictly prioritize the user-filled / report-extracted test date (`testTime`) over submission `timestamp`.
  DateTime? _resolveRecordDate(BallisticRecord r) {
    return BallisticDateParser.resolveRecordDay(r) ?? parseTimestamp(r.timestamp);
  }

  bool _matchesTimePeriod(DateTime? d, String time, DateTime now, DateTimeRange? customRange) {
    if (time == 'Overall') return true;
    if (d == null) return false;
    final today = DateTime(now.year, now.month, now.day);
    final recDay = DateTime(d.year, d.month, d.day);
    if (time == 'Daily') {
      return recDay.year == today.year && recDay.month == today.month && recDay.day == today.day;
    } else if (time == 'Weekly') {
      final diff = today.difference(recDay).inDays;
      return diff >= 0 && diff <= 6;
    } else if (time == 'Monthly') {
      return recDay.year == today.year && recDay.month == today.month;
    } else if (time == 'Yearly') {
      return recDay.year == today.year;
    } else if (time == 'Custom Range' && customRange != null) {
      final start = DateTime(customRange.start.year, customRange.start.month, customRange.start.day);
      final end = DateTime(customRange.end.year, customRange.end.month, customRange.end.day, 23, 59, 59);
      return (recDay.isAfter(start) || recDay.isAtSameMomentAs(start)) &&
          (recDay.isBefore(end) || recDay.isAtSameMomentAs(end));
    }
    return true;
  }

  _CadenceStats _computeCadenceStats(List<BallisticRecord> source, String period, DateTime now) {
    int tests = 0;
    int rounds = 0;
    int passed = 0;
    final Map<String, int> typeCounts = {};
    final Map<String, Map<String, int>> testCalCounts = {};
    for (final r in source) {
      final d = _resolveRecordDate(r);
      if (_matchesTimePeriod(d, period, now, null)) {
        tests++;
        rounds += r.produced;
        if (r.status == 'Approved' || r.status == 'Approved with condition') {
          passed++;
        }
        final tName = r.testName.trim().isNotEmpty ? r.testName.trim() : 'Other';
        typeCounts[tName] = (typeCounts[tName] ?? 0) + 1;
        final rawCal = r.caliber.trim();
        final calKey = rawCal.isNotEmpty
            ? ReportGenerator.normalizeCaliberGroup(rawCal)
            : 'Unspecified';
        final calMap = testCalCounts.putIfAbsent(tName, () => <String, int>{});
        calMap[calKey] = (calMap[calKey] ?? 0) + 1;
      }
    }
    return _CadenceStats(
      tests: tests,
      rounds: rounds,
      passed: passed,
      testTypeCounts: typeCounts,
      testCaliberCounts: testCalCounts,
    );
  }

  List<BallisticRecord> _applyRecordFilters({
    required List<BallisticRecord> source,
    String shift = 'All Shifts',
    String time = 'Overall',
    DateTimeRange? customRange,
    String lot = 'Overall',
    String caliber = 'All',
    String testName = 'All',
  }) {
    List<BallisticRecord> res = source;

    if (shift == 'Morning' || shift == 'Day Shift') {
      res = res.where((r) => r.shift.trim().toLowerCase() == 'morning' || r.shift.trim().toLowerCase() == 'day').toList();
    } else if (shift == 'Afternoon' || shift == 'Night Shift') {
      res = res.where((r) => r.shift.trim().toLowerCase() == 'afternoon' || r.shift.trim().toLowerCase() == 'night').toList();
    }

    final now = DateTime.now();
    if (time != 'Overall') {
      res = res.where((r) => _matchesTimePeriod(_resolveRecordDate(r), time, now, customRange)).toList();
    }

    if (lot != 'Overall' && lot != 'All') {
      if (widget.currentModule == 'Lot Acceptance Test' || widget.currentModule == 'Lot Acceptance') {
        res = res.where((r) => r.lotNo.trim() == lot).toList();
      } else if (widget.currentModule == 'Daily Test' || widget.currentModule == 'Daily Test Report') {
        res = res.where((r) => r.hopperNo.trim() == lot || r.lotNo.trim() == lot).toList();
      } else {
        res = res.where((r) =>
          r.lotNo.trim() == lot ||
          r.primerLot.trim() == lot ||
          r.propellantLot.trim() == lot ||
          r.hopperNo.trim() == lot
        ).toList();
      }
    }

    if (caliber != 'All') {
      res = res.where((r) => r.caliber == caliber || ReportGenerator.isSameCaliberGroup(r.caliber, caliber)).toList();
    }

    if (testName != 'All') {
      res = res.where((r) {
        final rTest = r.testName.trim().toLowerCase();
        final sTest = testName.trim().toLowerCase();
        return rTest == sTest ||
            (rTest.contains('epvat') && sTest.contains('epvat')) ||
            (rTest.contains('waterproof') && sTest.contains('waterproof')) ||
            (rTest.contains('accuracy') && (sTest.contains('accuracy') || sTest.contains('bullet'))) ||
            (rTest.contains('bullet') && (sTest.contains('bullet') || sTest.contains('accuracy'))) ||
            (rTest.contains('stress') && sTest.contains('stress')) ||
            (rTest.contains('primer') && sTest.contains('primer')) ||
            (rTest.contains('propellant') && sTest.contains('propellant')) ||
            (rTest.contains('function') && sTest.contains('function')) ||
            (rTest.contains('extraction') && sTest.contains('extraction')) ||
            (rTest.contains('terminal') && sTest.contains('terminal')) ||
            ((rTest.contains('firing rate') || rTest.contains('cyclic')) && (sTest.contains('firing rate') || sTest.contains('cyclic')));
      }).toList();
    }

    return res;
  }

  @override
  Widget build(BuildContext context) {
    final bool isLotAcceptance = widget.currentModule == 'Lot Acceptance Test' || widget.currentModule == 'Lot Acceptance';

    // Extract available production years for Lot Acceptance (Req 7)
    final availableLotYears = widget.records
        .map((r) => extractLotYear(r.lotNo, r.testTime.trim().isNotEmpty ? r.testTime : r.timestamp))
        .whereType<int>()
        .toSet()
        .toList()
      ..sort((a, b) => b.compareTo(a));
    if (availableLotYears.isEmpty) {
      availableLotYears.add(DateTime.now().year);
    }
    final effectiveLotYear = (_selectedLotYear != null && availableLotYears.contains(_selectedLotYear))
        ? _selectedLotYear!
        : availableLotYears.first;

    // Isolate Lot Acceptance records to the selected year alone
    final List<BallisticRecord> baseRecords = isLotAcceptance
        ? widget.records.where((r) => extractLotYear(r.lotNo, r.testTime.trim().isNotEmpty ? r.testTime : r.timestamp) == effectiveLotYear).toList()
        : widget.records;

    // Extract unique lots and calibers from baseRecords
    // For Lot Acceptance, strictly isolate to product ammunition lot numbers (exclude component primer/propellant lots)
    final uniqueLots = isLotAcceptance
        ? baseRecords
            .map((r) => r.lotNo.trim())
            .where((l) => l.isNotEmpty)
            .toSet()
            .toList()
        : (widget.currentModule == 'Daily Test' || widget.currentModule == 'Daily Test Report')
            ? baseRecords
                .expand((r) => [r.hopperNo.trim(), r.lotNo.trim()])
                .where((l) => l.isNotEmpty)
                .toSet()
                .toList()
            : baseRecords
                .expand((r) => [r.lotNo.trim(), r.primerLot.trim(), r.propellantLot.trim(), r.hopperNo.trim()])
                .where((l) => l.isNotEmpty)
                .toSet()
                .toList();
    uniqueLots.sort();

    final uniqueCalibers = widget.currentModule == 'Component Test'
        ? {
            '5.56',
            '5.45',
            '7.62',
            '9mm',
            ...baseRecords.map((r) => ReportGenerator.normalizeCaliberGroup(r.caliber)).where((c) => c.isNotEmpty),
          }.toList()
        : {
            ...baseRecords.map((r) => ReportGenerator.normalizeCaliberGroup(r.caliber)).where((c) => c.isNotEmpty),
            ...allCaliberSpecifications.map((c) => ReportGenerator.normalizeCaliberGroup(c)),
            ...EntryTab.calibers.map((c) => ReportGenerator.normalizeCaliberGroup(c)),
          }.toList();
    uniqueCalibers.sort();

    final List<String> availableTestTypes = widget.currentModule == 'Component Test'
        ? const [
            'Primer Sensitivity Test',
            'Propellant Test',
            'Bullet components',
          ]
        : (widget.currentModule == 'Daily Test' || widget.currentModule == 'Daily Test Report')
            ? const [
                'Waterproof Test',
                'Accuracy Test',
                'EPVAT test',
                'Residual Stress Test',
                'Function Test',
                'Extraction Force Test',
                'Firing Rate Cycle Test',
                'Terminal Effect Test',
              ]
            : const [
                'EPVAT test',
                'Accuracy Test',
                'Waterproof Test',
                'Residual Stress Test',
                'Function Test',
                'Extraction Force Test',
                'Primer Sensitivity Test',
                'Firing Rate Cycle Test',
                'Terminal Effect Test',
              ];

    // Dynamically adjust dropdown selections if values are no longer in list
    if (_selectedLot != 'Overall' && !uniqueLots.contains(_selectedLot)) {
      _selectedLot = 'Overall';
    }
    if (_selectedCaliber != 'All' && !uniqueCalibers.contains(_selectedCaliber)) {
      _selectedCaliber = 'All';
    }
    if (_selectedTestName != 'All' && !availableTestTypes.contains(_selectedTestName)) {
      _selectedTestName = 'All';
    }

    const timeOptions = [
      'Overall',
      'Daily',
      'Weekly',
      'Monthly',
      'Yearly',
      'Custom Range',
    ];

    const shiftOptions = [
      'All Shifts',
      'Morning',
      'Afternoon',
    ];

    if (!timeOptions.contains(_selectedTime)) {
      _selectedTime = 'Overall';
    }
    if (!shiftOptions.contains(_selectedShift)) {
      _selectedShift = 'All Shifts';
    }

    final now = DateTime.now();

    // Base records filtered by Shift, Lot, Caliber, and Test Type (excluding Time Range)
    // Used to compute the live Day / Week / Month / Year Activity Cadence cards
    final List<BallisticRecord> cadenceBase = _applyRecordFilters(
      source: baseRecords,
      shift: _selectedShift,
      time: 'Overall',
      lot: _selectedLot,
      caliber: _selectedCaliber,
      testName: _selectedTestName,
    );

    // Base records filtered by Shift & Lot (keeping all calibers & tests visible in the drill-down drawer)
    final List<BallisticRecord> cadenceDrawerBase = _applyRecordFilters(
      source: baseRecords,
      shift: _selectedShift,
      time: 'Overall',
      lot: _selectedLot,
      caliber: 'All',
      testName: 'All',
    );

    final dailyStats = _computeCadenceStats(cadenceBase, 'Daily', now);
    final weeklyStats = _computeCadenceStats(cadenceBase, 'Weekly', now);
    final monthlyStats = _computeCadenceStats(cadenceBase, 'Monthly', now);
    final yearlyStats = _computeCadenceStats(cadenceBase, 'Yearly', now);

    final dailyDrawer = _computeCadenceStats(cadenceDrawerBase, 'Daily', now);
    final weeklyDrawer = _computeCadenceStats(cadenceDrawerBase, 'Weekly', now);
    final monthlyDrawer = _computeCadenceStats(cadenceDrawerBase, 'Monthly', now);
    final yearlyDrawer = _computeCadenceStats(cadenceDrawerBase, 'Yearly', now);

    final List<CadencePeriodData> cadencePeriods = [
      CadencePeriodData(
        timeFilterKey: 'Daily',
        label: 'TODAY',
        sublabel: DateFormat('MMM d').format(now),
        testsCount: dailyStats.tests,
        roundsCount: dailyStats.rounds,
        passedCount: dailyStats.passed,
        accentColor: const Color(0xFF0284C7),
        icon: Icons.today_rounded,
        testTypeBreakdown: dailyStats.testTypeCounts,
        testCaliberBreakdown: dailyDrawer.testCaliberCounts,
      ),
      CadencePeriodData(
        timeFilterKey: 'Weekly',
        label: 'THIS WEEK',
        sublabel: '7d',
        testsCount: weeklyStats.tests,
        roundsCount: weeklyStats.rounds,
        passedCount: weeklyStats.passed,
        accentColor: const Color(0xFF6366F1),
        icon: Icons.date_range_rounded,
        testTypeBreakdown: weeklyStats.testTypeCounts,
        testCaliberBreakdown: weeklyDrawer.testCaliberCounts,
      ),
      CadencePeriodData(
        timeFilterKey: 'Monthly',
        label: 'THIS MONTH',
        sublabel: DateFormat('MMM yyyy').format(now),
        testsCount: monthlyStats.tests,
        roundsCount: monthlyStats.rounds,
        passedCount: monthlyStats.passed,
        accentColor: const Color(0xFF0D9488),
        icon: Icons.calendar_month_rounded,
        testTypeBreakdown: monthlyStats.testTypeCounts,
        testCaliberBreakdown: monthlyDrawer.testCaliberCounts,
      ),
      CadencePeriodData(
        timeFilterKey: 'Yearly',
        label: 'THIS YEAR',
        sublabel: '${now.year}',
        testsCount: yearlyStats.tests,
        roundsCount: yearlyStats.rounds,
        passedCount: yearlyStats.passed,
        accentColor: const Color(0xFFD97706),
        icon: Icons.event_note_rounded,
        testTypeBreakdown: yearlyStats.testTypeCounts,
        testCaliberBreakdown: yearlyDrawer.testCaliberCounts,
      ),
    ];

    // Unified filtered dataset driving KPIs, charts, SPC Matrix, Box Plot, and Recent Logs
    final List<BallisticRecord> filtered = _applyRecordFilters(
      source: baseRecords,
      shift: _selectedShift,
      time: _selectedTime,
      customRange: _customDateRange,
      lot: _selectedLot,
      caliber: _selectedCaliber,
      testName: _selectedTestName,
    );

    int totalRounds = 0;
    int totalDefects = 0;
    int passCount = 0;
    int condCount = 0;
    int rejectCount = 0;
    int retestCount = 0;
    final Map<String, int> caliberCounts = {};
    final Map<String, int> statusCounts = {
      'Approved': 0,
      'Pending Review': 0,
      'Rejected': 0,
      'Retest': 0,
      'Approved with condition': 0,
    };

    for (final r in filtered) {
      totalRounds += r.produced;
      totalDefects += r.defects;

      final calKey = widget.currentModule == 'Component Test'
          ? ReportGenerator.resolveCaliberVolumeName(r, widget.currentModule)
          : ReportGenerator.normalizeCaliberGroup(r.caliber);
      caliberCounts[calKey] = (caliberCounts[calKey] ?? 0) + r.produced;

      if (statusCounts.containsKey(r.status)) {
        statusCounts[r.status] = (statusCounts[r.status] ?? 0) + 1;
      } else {
        statusCounts[r.status] = 1;
      }

      if (r.status == 'Approved') {
        passCount++;
      } else if (r.status == 'Approved with condition') {
        condCount++;
      } else if (r.status == 'Rejected') {
        rejectCount++;
      } else if (r.status == 'Retest') {
        retestCount++;
      }
    }

    final double yieldRate = totalRounds > 0
        ? (((totalRounds - totalDefects) / totalRounds) * 100.0)
        : 100.0;

    String topCaliber = '';
    int topCaliberRounds = 0;
    for (final entry in caliberCounts.entries) {
      if (entry.value > topCaliberRounds) {
        topCaliberRounds = entry.value;
        topCaliber = entry.key;
      }
    }

    // Lot Acceptance: count unique production lots per caliber specification
    String resolveMajorCaliber(String cal) {
      final lower = cal.toLowerCase();
      if (lower.contains('5.45')) return '5.45';
      if (lower.contains('5.56') || lower.contains('223') || lower.contains('ss109') || lower.contains('m193') || lower.contains('m200')) return '5.56';
      if (lower.contains('7.62') || lower.contains('308') || lower.contains('m80') || lower.contains('m82')) return '7.62';
      if (lower.contains('9x19') || lower.contains('9mm') || lower.contains('para') || lower.contains('luger')) return '9mm';
      return 'Other';
    }

    final Map<String, int> caliberLotCounts = {};
    final List<CaliberLotSummary> lotByCaliberSummaries = [];
    if (isLotAcceptance) {
      // Filtered lot counts for the Tested Caliber Volume list
      final Map<String, Set<String>> filteredLotsByCal = {};
      for (final r in filtered) {
        final lot = r.lotNo.trim();
        if (lot.isEmpty) continue;
        final calKey = ReportGenerator.normalizeCaliberGroup(r.caliber);
        filteredLotsByCal.putIfAbsent(calKey, () => <String>{}).add(lot);
      }
      for (final entry in filteredLotsByCal.entries) {
        caliberLotCounts[entry.key] = entry.value.length;
      }

      // Breakdown across all calibers (excluding _selectedCaliber so clicking a card lets you switch)
      final lotBreakdownBase = _applyRecordFilters(
        source: baseRecords,
        shift: _selectedShift,
        time: _selectedTime,
        customRange: _customDateRange,
        lot: _selectedLot,
        caliber: 'All',
        testName: _selectedTestName,
      );
      final Map<String, Set<String>> lotsMap = {};
      final Map<String, int> testsMap = {};
      final Map<String, int> roundsMap = {};
      final Map<String, Map<String, int>> testTypesByCal = {};
      for (final r in lotBreakdownBase) {
        final lot = r.lotNo.trim();
        if (lot.isEmpty) continue;
        final calKey = ReportGenerator.normalizeCaliberGroup(r.caliber);
        lotsMap.putIfAbsent(calKey, () => <String>{}).add(lot);
        testsMap[calKey] = (testsMap[calKey] ?? 0) + 1;
        roundsMap[calKey] = (roundsMap[calKey] ?? 0) + r.produced;
        final tName = r.testName.trim().isNotEmpty ? r.testName.trim() : 'Other';
        final calTypes = testTypesByCal.putIfAbsent(calKey, () => <String, int>{});
        calTypes[tName] = (calTypes[tName] ?? 0) + 1;
      }
      const majorOrder = {'5.56': 0, '5.45': 1, '7.62': 2, '9mm': 3, 'Other': 4};
      for (final entry in lotsMap.entries) {
        final sortedLots = entry.value.toList()..sort();
        lotByCaliberSummaries.add(
          CaliberLotSummary(
            caliberSpec: entry.key,
            majorCaliber: resolveMajorCaliber(entry.key),
            lotCount: sortedLots.length,
            testsCount: testsMap[entry.key] ?? 0,
            roundsCount: roundsMap[entry.key] ?? 0,
            lotNumbers: sortedLots,
            testTypeBreakdown: testTypesByCal[entry.key] ?? const {},
          ),
        );
      }
      lotByCaliberSummaries.sort((a, b) {
        final ma = majorOrder[a.majorCaliber] ?? 99;
        final mb = majorOrder[b.majorCaliber] ?? 99;
        if (ma != mb) return ma.compareTo(mb);
        final byCount = b.lotCount.compareTo(a.lotCount);
        if (byCount != 0) return byCount;
        return a.caliberSpec.compareTo(b.caliberSpec);
      });
    }

    // Active filters counter for clean Reset badge
    int activeFilterCount = 0;
    if (_selectedShift != 'All Shifts') activeFilterCount++;
    if (_selectedTime != 'Overall') activeFilterCount++;
    if (_selectedCaliber != 'All') activeFilterCount++;
    if (_selectedTestName != 'All') activeFilterCount++;
    if (_selectedLot != 'Overall') activeFilterCount++;

    // Recent logs sorted newest first by user-filled test date (falling back to submission timestamp)
    final sortedFiltered = List<BallisticRecord>.from(filtered)
      ..sort((a, b) {
        final da = _resolveRecordDate(a);
        final db = _resolveRecordDate(b);
        if (da != null && db != null) {
          final cmp = db.compareTo(da);
          if (cmp != 0) return cmp;
        }
        final ta = a.testTime.trim().isNotEmpty ? a.testTime.trim() : a.timestamp.trim();
        final tb = b.testTime.trim().isNotEmpty ? b.testTime.trim() : b.timestamp.trim();
        return tb.compareTo(ta);
      });
    final recentRecords = _selectedLot != 'Overall'
        ? sortedFiltered
        : sortedFiltered.take(10).toList();

    final String dashboardTitle = widget.currentModule == 'Daily Test'
        ? 'Daily Test Dashboard'
        : (widget.currentModule == 'Component Test'
            ? 'Component Test Dashboard'
            : 'Lot Acceptance Dashboard');

    return Container(
      color: const Color(0xFFF4F7FB), // Crisp executive slate-white canvas
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(4.0, 2.0, 4.0, 16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── 1. Compact Combined Header + Inline Workspace Tabs + Actions ─
            LayoutBuilder(
              builder: (context, headerConstraints) {
                final bool isNarrow = headerConstraints.maxWidth < 1120;

                final titleGroup = Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(7.0),
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [Color(0xFF0284C7), Color(0xFF0EA5E9)],
                        ),
                        borderRadius: BorderRadius.circular(9.0),
                      ),
                      child: const Icon(Icons.analytics_rounded, color: Colors.white, size: 17.0),
                    ),
                    const SizedBox(width: 9.0),
                    Flexible(
                      child: Text(
                        dashboardTitle,
                        style: const TextStyle(
                          fontSize: 17.5,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFF0F172A),
                          letterSpacing: -0.3,
                        ),
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1,
                      ),
                    ),
                    const SizedBox(width: 8.0),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7.5, vertical: 2.5),
                      decoration: BoxDecoration(
                        color: const Color(0xFFE0F2FE),
                        borderRadius: BorderRadius.circular(16.0),
                        border: Border.all(color: const Color(0xFFBAE6FD)),
                      ),
                      child: Text(
                        isLotAcceptance
                            ? '$effectiveLotYear • ${_intFmt.format(filtered.length)}'
                            : '${_intFmt.format(filtered.length)} tests',
                        style: const TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF0369A1),
                        ),
                      ),
                    ),
                  ],
                );

                final tabsWidget = DashboardSegmentedTabBar(
                  activeIndex: _activeWorkspaceTab,
                  totalTestsCount: filtered.length,
                  recentLogsCount: recentRecords.length,
                  onTabChanged: (idx) => setState(() => _activeWorkspaceTab = idx),
                );

                final actionsWidget = Wrap(
                  spacing: 7.0,
                  runSpacing: 6.0,
                  alignment: WrapAlignment.end,
                  children: [
                    ElevatedButton.icon(
                      onPressed: () => _showExportScopeDialog(context, widget.records, uniqueCalibers),
                      icon: const Icon(Icons.download_rounded, size: 14.5),
                      label: const Text(
                        'Export',
                        style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11.5),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF0284C7),
                        foregroundColor: Colors.white,
                        elevation: 0,
                        minimumSize: const Size(0, 32.0),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8.0)),
                        padding: const EdgeInsets.symmetric(horizontal: 11.0, vertical: 6.0),
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _showLotHopperComparisonDialog(context, uniqueLots, baseRecords),
                      icon: const Icon(Icons.compare_arrows_rounded, size: 14.5, color: Color(0xFF0F172A)),
                      label: Text(
                        widget.currentModule == 'Daily Test' ? 'Compare' : 'Compare Lots',
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 11.5,
                          color: Color(0xFF0F172A),
                        ),
                      ),
                      style: OutlinedButton.styleFrom(
                        backgroundColor: Colors.white,
                        side: const BorderSide(color: Color(0xFFCBD5E1)),
                        minimumSize: const Size(0, 32.0),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8.0)),
                        padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 6.0),
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _showClearAllConfirmationDialog(context),
                      icon: const Icon(Icons.delete_outline_rounded, size: 14.5, color: Color(0xFFDC2626)),
                      label: const Text(
                        'Clear',
                        style: TextStyle(
                          color: Color(0xFFDC2626),
                          fontWeight: FontWeight.w700,
                          fontSize: 11.5,
                        ),
                      ),
                      style: OutlinedButton.styleFrom(
                        backgroundColor: Colors.white,
                        side: BorderSide(color: const Color(0xFFEF4444).withValues(alpha: 0.35)),
                        minimumSize: const Size(0, 32.0),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8.0)),
                        padding: const EdgeInsets.symmetric(horizontal: 9.0, vertical: 6.0),
                      ),
                    ),
                  ],
                );

                if (isNarrow) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(child: titleGroup),
                          const SizedBox(width: 8.0),
                          actionsWidget,
                        ],
                      ),
                      const SizedBox(height: 8.0),
                      tabsWidget,
                    ],
                  );
                }

                return Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Flexible(child: titleGroup),
                    const SizedBox(width: 12.0),
                    tabsWidget,
                    const SizedBox(width: 12.0),
                    actionsWidget,
                  ],
                );
              },
            ),
            const SizedBox(height: 8.0),

            // ── 2. Ultra-Compact 4-Period Test Activity Cadence Strip ────────
            TestActivityCadenceSection(
              periods: cadencePeriods,
              activeTimeFilter: _selectedTime,
              activeTestFilter: _selectedTestName,
              activeCaliberFilter: _selectedCaliber,
              totalOverallTests: cadenceBase.length,
              onSelectTimeFilter: (newTime) {
                setState(() {
                  _selectedTime = newTime;
                });
              },
              onSelectPeriodTestType: (periodKey, testName) {
                setState(() {
                  _selectedTime = periodKey;
                  final matched = availableTestTypes.firstWhere(
                    (t) => t.toLowerCase() == testName.toLowerCase() ||
                        t.toLowerCase().contains(testName.toLowerCase()) ||
                        testName.toLowerCase().contains(t.toLowerCase()),
                    orElse: () => 'All',
                  );
                  _selectedTestName = (_selectedTestName == matched && matched != 'All') ? 'All' : matched;
                });
              },
              onSelectPeriodTestCaliber: (periodKey, testName, caliberName) {
                setState(() {
                  _selectedTime = periodKey;
                  final matchedTest = availableTestTypes.firstWhere(
                    (t) => t.toLowerCase() == testName.toLowerCase() ||
                        t.toLowerCase().contains(testName.toLowerCase()) ||
                        testName.toLowerCase().contains(t.toLowerCase()),
                    orElse: () => 'All',
                  );
                  final matchedCal = uniqueCalibers.firstWhere(
                    (c) => c.toLowerCase() == caliberName.toLowerCase() ||
                        ReportGenerator.isSameCaliberGroup(c, caliberName),
                    orElse: () => 'All',
                  );
                  final bool isSameSelection =
                      _selectedTestName == matchedTest && _selectedCaliber == matchedCal;
                  if (isSameSelection) {
                    _selectedCaliber = 'All';
                  } else {
                    _selectedTestName = matchedTest;
                    _selectedCaliber = matchedCal;
                  }
                });
              },
            ),
            const SizedBox(height: 8.0),

            // ── 3. Slim Single-Row Unified Filter Bar ────────────────────────
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 7.0),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(11.0),
                border: Border.all(color: const Color(0xFFE2E8F0)),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x060F172A),
                    blurRadius: 6.0,
                    offset: Offset(0, 2),
                  ),
                ],
              ),
              child: Wrap(
                spacing: 10.0,
                runSpacing: 8.0,
                crossAxisAlignment: WrapCrossAlignment.end,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(bottom: 7.0, right: 2.0),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.tune_rounded, size: 14.5, color: Color(0xFF0284C7)),
                        const SizedBox(width: 5.0),
                        const Text(
                          'Filters',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFF0F172A),
                          ),
                        ),
                      ],
                    ),
                  ),
                  _buildFilterDropdown(
                    label: 'TIME',
                    value: _selectedTime,
                    items: timeOptions,
                    width: 125.0,
                    onChanged: (val) => setState(() => _selectedTime = val!),
                  ),
                  if (_selectedTime == 'Custom Range')
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text(
                          'DATES',
                          style: TextStyle(
                            color: Color(0xFF64748B),
                            fontSize: 9.0,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.4,
                          ),
                        ),
                        const SizedBox(height: 3.0),
                        InkWell(
                          onTap: () async {
                            final initialRange = _customDateRange ??
                                DateTimeRange(
                                  start: DateTime.now().subtract(const Duration(days: 7)),
                                  end: DateTime.now(),
                                );
                            final picked = await showDateRangePicker(
                              context: context,
                              firstDate: DateTime(2020),
                              lastDate: DateTime(2035),
                              initialDateRange: initialRange,
                              builder: (context, child) => Theme(
                                data: ThemeData.light().copyWith(
                                  colorScheme: const ColorScheme.light(
                                    primary: Color(0xFF0284C7),
                                    onPrimary: Colors.white,
                                    surface: Colors.white,
                                    onSurface: Color(0xFF0F172A),
                                  ),
                                ),
                                child: child!,
                              ),
                            );
                            if (picked != null) {
                              setState(() => _customDateRange = picked);
                            }
                          },
                          borderRadius: BorderRadius.circular(7.0),
                          child: Container(
                            height: 32.0,
                            padding: const EdgeInsets.symmetric(horizontal: 10.0),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF8FAFC),
                              borderRadius: BorderRadius.circular(7.0),
                              border: Border.all(color: const Color(0xFFCBD5E1)),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.date_range_rounded, size: 14.0, color: Color(0xFF0284C7)),
                                const SizedBox(width: 5.0),
                                Text(
                                  _customDateRange != null
                                      ? '${_formatDate(_customDateRange!.start)} → ${_formatDate(_customDateRange!.end)}'
                                      : 'Pick Dates',
                                  style: const TextStyle(
                                    color: Color(0xFF0F172A),
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  _buildFilterDropdown(
                    label: 'SHIFT',
                    value: _selectedShift,
                    items: shiftOptions,
                    width: 115.0,
                    onChanged: (val) => setState(() => _selectedShift = val!),
                  ),
                  _buildFilterDropdown(
                    label: 'CALIBER',
                    value: _selectedCaliber,
                    items: ['All', ...uniqueCalibers],
                    width: 155.0,
                    onChanged: (val) => setState(() => _selectedCaliber = val!),
                  ),
                  _buildFilterDropdown(
                    label: 'TEST TYPE',
                    value: _selectedTestName,
                    items: ['All', ...availableTestTypes],
                    width: 165.0,
                    onChanged: (val) => setState(() => _selectedTestName = val!),
                  ),
                  if (isLotAcceptance) ...[
                    _buildFilterDropdown(
                      label: 'YEAR',
                      value: '$effectiveLotYear',
                      items: availableLotYears.map((y) => '$y').toList(),
                      width: 100.0,
                      onChanged: (val) {
                        if (val != null) {
                          final parsed = int.tryParse(val.trim());
                          if (parsed != null) {
                            setState(() {
                              _selectedLotYear = parsed;
                              _selectedLot = 'Overall';
                            });
                          }
                        }
                      },
                    ),
                    _buildFilterDropdown(
                      label: 'LOT NO.',
                      value: _selectedLot,
                      items: ['Overall', ...uniqueLots],
                      width: 150.0,
                      onChanged: (val) => setState(() => _selectedLot = val!),
                    ),
                  ] else if (widget.currentModule == 'Component Test')
                    _buildFilterDropdown(
                      label: 'COMP. LOT',
                      value: _selectedLot,
                      items: ['Overall', ...uniqueLots],
                      width: 150.0,
                      onChanged: (val) => setState(() => _selectedLot = val!),
                    )
                  else if (uniqueLots.isNotEmpty)
                    _buildFilterDropdown(
                      label: 'HOPPER / LOT',
                      value: _selectedLot,
                      items: ['Overall', ...uniqueLots],
                      width: 145.0,
                      onChanged: (val) => setState(() => _selectedLot = val!),
                    ),
                  if (activeFilterCount > 0)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 1.0),
                      child: TextButton.icon(
                        onPressed: () {
                          setState(() {
                            _selectedShift = 'All Shifts';
                            _selectedTime = 'Overall';
                            _customDateRange = null;
                            _selectedCaliber = 'All';
                            _selectedTestName = 'All';
                            _selectedLot = 'Overall';
                          });
                        },
                        icon: const Icon(Icons.restart_alt_rounded, size: 14.0, color: Color(0xFF0284C7)),
                        label: Text(
                          'Reset ($activeFilterCount)',
                          style: const TextStyle(
                            fontSize: 11.0,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF0284C7),
                          ),
                        ),
                        style: TextButton.styleFrom(
                          backgroundColor: const Color(0xFFF0F9FF),
                          padding: const EdgeInsets.symmetric(horizontal: 9.0, vertical: 7.0),
                          minimumSize: const Size(0, 32.0),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7.0)),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 10.0),

            // ── 4. Active Workspace View (Maximized Charts & SPC Matrix) ─────
            if (_activeWorkspaceTab == 0) ...[
              // TAB 0: OVERVIEW & VOLUME
              ModernDashboardKpiGrid(
                totalTests: filtered.length,
                totalRounds: totalRounds,
                totalDefects: totalDefects,
                yieldRate: yieldRate,
                passCount: passCount,
                condCount: condCount,
                rejectCount: rejectCount,
                retestCount: retestCount,
                topCaliber: topCaliber,
                periodLabel: _selectedTime,
                onTapRejectedCard: () => _showRejectedTestsDialog(filtered),
              ),
              if (isLotAcceptance) ...[
                const SizedBox(height: 10.0),
                LotsByCaliberSection(
                  summaries: lotByCaliberSummaries,
                  productionYear: effectiveLotYear,
                  activeCaliberFilter: _selectedCaliber,
                  onSelectCaliber: (cal) {
                    setState(() {
                      _selectedCaliber = cal;
                    });
                  },
                ),
              ],
              const SizedBox(height: 10.0),

              // Large Responsive Charts Bento Grid
              LayoutBuilder(
                builder: (context, constraints) {
                  final double maxW = constraints.maxWidth;
                  final bool isUltraWide = maxW >= 1200;
                  final bool isMedium = maxW >= 780 && !isUltraWide;

                  final trendCard = _buildChartCard(
                    title: _selectedCaliber != 'All'
                        ? '$_selectedCaliber Test Breakdown'
                        : (_selectedTestName != 'All'
                            ? '$_selectedTestName Metrics'
                            : 'Performance & Defect Trend'),
                    subtitle: 'Quality trend across active filters',
                    height: 430.0,
                    width: isUltraWide ? (maxW - 24.0) * 0.45 : maxW,
                    child: _selectedCaliber != 'All'
                        ? CaliberIndividualChart(records: filtered, caliber: _selectedCaliber)
                        : TestMetricChart(filteredRecords: filtered, selectedTestName: _selectedTestName),
                  );

                  final volumeCard = _buildChartCard(
                    title: widget.currentModule == 'Component Test'
                        ? 'Component Caliber Volume'
                        : 'Tested Caliber Volume',
                    subtitle: '${_intFmt.format(totalRounds)} rounds distributed',
                    height: 430.0,
                    width: isUltraWide
                        ? (maxW - 24.0) * 0.30
                        : (isMedium ? (maxW - 12.0) * 0.56 : maxW),
                    action: TextButton.icon(
                      onPressed: () => _exportCaliberVolumeAlone(context, caliberCounts, records: filtered),
                      icon: const Icon(Icons.bar_chart_rounded, size: 14.5, color: Color(0xFF0284C7)),
                      label: const Text(
                        'Export',
                        style: TextStyle(
                          fontSize: 11.0,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF0284C7),
                        ),
                      ),
                      style: TextButton.styleFrom(
                        backgroundColor: const Color(0xFFF0F9FF),
                        padding: const EdgeInsets.symmetric(horizontal: 9.0, vertical: 5.0),
                        minimumSize: Size.zero,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7.0)),
                      ),
                    ),
                    child: SingleChildScrollView(
                      child: CaliberVolumeList(
                        caliberCounts: caliberCounts,
                        caliberLotCounts: isLotAcceptance ? caliberLotCounts : null,
                        currentModule: widget.currentModule,
                        selectedTestName: _selectedTestName,
                      ),
                    ),
                  );

                  final statusCard = _buildChartCard(
                    title: 'Status Distribution',
                    subtitle: 'Approval & rejection split',
                    height: 430.0,
                    width: isUltraWide
                        ? (maxW - 24.0) * 0.25
                        : (isMedium ? (maxW - 12.0) * 0.44 : maxW),
                    child: StatusDoughnutChart(
                      statusCounts: statusCounts,
                      yieldRate: yieldRate,
                    ),
                  );

                  if (isUltraWide) {
                    return Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [trendCard, volumeCard, statusCard],
                    );
                  } else if (isMedium) {
                    return Column(
                      children: [
                        trendCard,
                        const SizedBox(height: 12.0),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [volumeCard, statusCard],
                        ),
                      ],
                    );
                  } else {
                    return Column(
                      children: [
                        trendCard,
                        const SizedBox(height: 12.0),
                        volumeCard,
                        const SizedBox(height: 12.0),
                        statusCard,
                      ],
                    );
                  }
                },
              ),
            ] else if (_activeWorkspaceTab == 1) ...[
              // TAB 1: LARGE SPC CONTROL MATRIX (Single Compact Toolbar + Full-Height Charts)
              Container(
                width: double.infinity,
                height: _isSpcMaximized ? 1280.0 : 900.0,
                padding: const EdgeInsets.fromLTRB(12.0, 10.0, 12.0, 10.0),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14.0),
                  border: Border.all(color: const Color(0xFFE2E8F0)),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x080F172A),
                      blurRadius: 10.0,
                      offset: Offset(0, 3),
                    ),
                  ],
                ),
                child: TrendLineChart(
                  records: filtered,
                  selectedCaliber: _selectedCaliber,
                  selectedTestType: _selectedTestName,
                  currentModule: widget.currentModule,
                  extraAction: OutlinedButton.icon(
                    onPressed: () => setState(() => _isSpcMaximized = !_isSpcMaximized),
                    icon: Icon(
                      _isSpcMaximized ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded,
                      size: 14.0,
                      color: const Color(0xFF0284C7),
                    ),
                    label: Text(
                      _isSpcMaximized ? 'Standard' : 'Expand',
                      style: const TextStyle(
                        fontSize: 11.0,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF0284C7),
                      ),
                    ),
                    style: OutlinedButton.styleFrom(
                      side: const BorderSide(color: Color(0xFFBAE6FD)),
                      backgroundColor: const Color(0xFFF0F9FF),
                      minimumSize: const Size(0, 28.0),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6.0)),
                      padding: const EdgeInsets.symmetric(horizontal: 9.0, vertical: 5.0),
                    ),
                  ),
                ),
              ),
            ] else ...[
              // TAB 2: DISTRIBUTION & RECENT LOGS
              Container(
                width: double.infinity,
                height: 390.0,
                padding: const EdgeInsets.all(20.0),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16.0),
                  border: Border.all(color: const Color(0xFFE2E8F0)),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x080F172A),
                      blurRadius: 12.0,
                      offset: Offset(0, 4),
                    ),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 4.0,
                          height: 20.0,
                          decoration: BoxDecoration(
                            color: const Color(0xFF6366F1),
                            borderRadius: BorderRadius.circular(2.0),
                          ),
                        ),
                        const SizedBox(width: 10.0),
                        const Text(
                          'Box & Whisker Distribution Analysis',
                          style: TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFF0F172A),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14.0),
                    Expanded(child: BoxPlotChart(records: filtered)),
                  ],
                ),
              ),
              const SizedBox(height: 18.0),

              // Recent Lab Logs Table Card
              Container(
                width: double.infinity,
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16.0),
                  border: Border.all(color: const Color(0xFFE2E8F0)),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x080F172A),
                      blurRadius: 12.0,
                      offset: Offset(0, 4),
                    ),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20.0, vertical: 16.0),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Row(
                            children: [
                              Container(
                                width: 4.0,
                                height: 20.0,
                                decoration: BoxDecoration(
                                  color: const Color(0xFF0284C7),
                                  borderRadius: BorderRadius.circular(2.0),
                                ),
                              ),
                              const SizedBox(width: 10.0),
                              Text(
                                _selectedLot != 'Overall'
                                    ? 'Submitted Reports for Lot: $_selectedLot'
                                    : 'Recent Lab Logs (${recentRecords.length} shown)',
                                style: const TextStyle(
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w800,
                                  color: Color(0xFF0F172A),
                                ),
                              ),
                            ],
                          ),
                          TextButton.icon(
                            onPressed: widget.onGoToLogs,
                            icon: const Icon(Icons.open_in_new_rounded, size: 15.0, color: Color(0xFF0284C7)),
                            label: const Text(
                              'View Full Inspection Log',
                              style: TextStyle(
                                color: Color(0xFF0284C7),
                                fontWeight: FontWeight.w700,
                                fontSize: 12.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1.0, color: Color(0xFFE2E8F0)),
                    if (recentRecords.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 40.0),
                        child: Center(
                          child: Text(
                            'No test entries matched the current filters.',
                            style: TextStyle(color: Color(0xFF64748B), fontSize: 13.5),
                          ),
                        ),
                      )
                    else
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: DataTable(
                          headingRowColor: WidgetStateProperty.all(const Color(0xFFF8FAFC)),
                          dataRowMinHeight: 46.0,
                          dataRowMaxHeight: 58.0,
                          columns: [
                            const DataColumn(label: Text('DATE / TIME', style: TextStyle(color: Color(0xFF475569), fontSize: 10.5, fontWeight: FontWeight.w800))),
                            const DataColumn(label: Text('TEST TYPE', style: TextStyle(color: Color(0xFF475569), fontSize: 10.5, fontWeight: FontWeight.w800))),
                            const DataColumn(label: Text('INSPECTORS', style: TextStyle(color: Color(0xFF475569), fontSize: 10.5, fontWeight: FontWeight.w800))),
                            const DataColumn(label: Text('SHIFT', style: TextStyle(color: Color(0xFF475569), fontSize: 10.5, fontWeight: FontWeight.w800))),
                            const DataColumn(label: Text('CALIBER', style: TextStyle(color: Color(0xFF475569), fontSize: 10.5, fontWeight: FontWeight.w800))),
                            DataColumn(
                              label: Text(
                                widget.currentModule == 'Daily Test' ? 'HOPPER / LOT' : 'LOT',
                                style: const TextStyle(color: Color(0xFF475569), fontSize: 10.5, fontWeight: FontWeight.w800),
                              ),
                            ),
                            const DataColumn(label: Text('ROUNDS', style: TextStyle(color: Color(0xFF475569), fontSize: 10.5, fontWeight: FontWeight.w800))),
                            const DataColumn(label: Text('RESULTS', style: TextStyle(color: Color(0xFF475569), fontSize: 10.5, fontWeight: FontWeight.w800))),
                            const DataColumn(label: Text('STATUS', style: TextStyle(color: Color(0xFF475569), fontSize: 10.5, fontWeight: FontWeight.w800))),
                          ],
                          rows: recentRecords.map((r) {
                            return DataRow(
                              cells: [
                                DataCell(Text(
                                  r.testTime.trim().isNotEmpty ? r.testTime.trim() : r.timestamp,
                                  style: const TextStyle(fontSize: 11.5, color: Color(0xFF64748B)),
                                )),
                                DataCell(Text(r.testName, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.0, color: Color(0xFF0F172A)))),
                                DataCell(Text(r.operators, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12.0, color: Color(0xFF334155)))),
                                DataCell(Text(r.shift, style: const TextStyle(fontSize: 12.0, color: Color(0xFF475569)))),
                                DataCell(
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 4.0),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFF0F9FF),
                                      borderRadius: BorderRadius.circular(6.0),
                                      border: Border.all(color: const Color(0xFFBAE6FD)),
                                    ),
                                    child: Text(
                                      ReportGenerator.normalizeCaliberGroup(r.caliber).replaceAll(' NATO', '').replaceAll(' Parabellum', ''),
                                      style: const TextStyle(color: Color(0xFF0369A1), fontSize: 11.0, fontWeight: FontWeight.w700),
                                    ),
                                  ),
                                ),
                                DataCell(Text(r.lotNo.isNotEmpty ? r.lotNo : r.hopperNo, style: const TextStyle(fontSize: 12.0, fontWeight: FontWeight.w600, color: Color(0xFF0F172A)))),
                                DataCell(Text(_intFmt.format(r.produced), style: const TextStyle(fontSize: 12.0, fontWeight: FontWeight.w600, color: Color(0xFF0F172A)))),
                                DataCell(
                                  ConstrainedBox(
                                    constraints: const BoxConstraints(maxWidth: 300),
                                    child: Text(
                                      ReportGenerator.getRecordResultsSummaryText(r),
                                      style: const TextStyle(
                                        color: Color(0xFF334155),
                                        fontWeight: FontWeight.w500,
                                        fontSize: 11.5,
                                      ),
                                      overflow: TextOverflow.ellipsis,
                                      maxLines: 2,
                                    ),
                                  ),
                                ),
                                DataCell(_buildStatusBadge(r.status)),
                              ],
                            );
                          }).toList(),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildFilterDropdown({
    required String label,
    required String value,
    required List<String> items,
    required void Function(String?) onChanged,
    double width = 160.0,
  }) {
    final safeValue = items.contains(value) ? value : items.first;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: const TextStyle(
            color: Color(0xFF64748B),
            fontSize: 9.0,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.4,
          ),
        ),
        const SizedBox(height: 3.0),
        Container(
          width: width,
          height: 32.0,
          padding: const EdgeInsets.symmetric(horizontal: 9.0),
          decoration: BoxDecoration(
            color: const Color(0xFFF8FAFC),
            borderRadius: BorderRadius.circular(7.0),
            border: Border.all(color: const Color(0xFFCBD5E1)),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: safeValue,
              isExpanded: true,
              isDense: true,
              dropdownColor: Colors.white,
              icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 16.0, color: Color(0xFF475569)),
              style: const TextStyle(
                color: Color(0xFF0F172A),
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
              items: items.map((String val) {
                return DropdownMenuItem<String>(
                  value: val,
                  child: Text(val, overflow: TextOverflow.ellipsis),
                );
              }).toList(),
              onChanged: onChanged,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildChartCard({
    required String title,
    String? subtitle,
    required Widget child,
    required double width,
    double height = 340.0,
    Widget? action,
  }) {
    return Container(
      width: width,
      height: height,
      padding: const EdgeInsets.all(20.0),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16.0),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x080F172A),
            blurRadius: 12.0,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 3.5,
                          height: 16.0,
                          decoration: BoxDecoration(
                            color: const Color(0xFF0284C7),
                            borderRadius: BorderRadius.circular(2.0),
                          ),
                        ),
                        const SizedBox(width: 8.0),
                        Expanded(
                          child: Text(
                            title,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w800,
                              color: Color(0xFF0F172A),
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 3.0),
                      Padding(
                        padding: const EdgeInsets.only(left: 11.5),
                        child: Text(
                          subtitle,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: Color(0xFF64748B),
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (action != null) ...[
                const SizedBox(width: 8.0),
                action,
              ],
            ],
          ),
          const SizedBox(height: 14.0),
          Expanded(child: child),
        ],
      ),
    );
  }

  Widget _buildStatusBadge(String status) {
    Color bg = const Color(0xFFECFDF5);
    Color fg = const Color(0xFF059669);
    Color border = const Color(0xFFA7F3D0);

    if (status == 'Pending Review') {
      bg = const Color(0xFFFFFBEB);
      fg = const Color(0xFFD97706);
      border = const Color(0xFFFDE68A);
    } else if (status == 'Rejected') {
      bg = const Color(0xFFFEF2F2);
      fg = const Color(0xFFDC2626);
      border = const Color(0xFFFECACA);
    } else if (status == 'Retest') {
      bg = const Color(0xFFFFFBEB);
      fg = const Color(0xFFD97706);
      border = const Color(0xFFFDE68A);
    } else if (status.trim().toLowerCase().contains('condition')) {
      bg = const Color(0xFFF0F9FF);
      fg = const Color(0xFF0284C7);
      border = const Color(0xFFBAE6FD);
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9.0, vertical: 4.0),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(20.0),
        border: Border.all(color: border),
      ),
      child: Text(
        status.toUpperCase(),
        style: TextStyle(
          color: fg,
          fontSize: 9.5,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.3,
        ),
      ),
    );
  }

  String _buildParameterTrendAnalysisHtml(String testName, String caliber, List<BallisticRecord> records) {
    if (records.isEmpty) return '';

    final buffer = StringBuffer();
    buffer.writeln('''
      <div style="margin-top: 25px; margin-bottom: 25px; padding: 18px; background-color: #f8fafc; border: 1.5px solid #cbd5e1; border-radius: 10px; page-break-inside: avoid;">
        <div style="display: flex; align-items: center; justify-content: space-between; margin-bottom: 14px; border-bottom: 2px solid #0284c7; padding-bottom: 8px;">
          <div>
            <div style="font-size: 13.5px; font-weight: 800; color: #0f172a; text-transform: uppercase; letter-spacing: 0.5px;">
              📈 Parameters Trend & Quality Specification Analysis: $caliber — $testName
            </div>
            <div style="font-size: 10.5px; color: #64748b; margin-top: 2px;">
              Evaluation strictly against standardized engineering test requirements &amp; tolerances
            </div>
          </div>
          <div style="font-size: 11px; color: #0284c7; font-weight: 700; background: #e0f2fe; padding: 4px 10px; border-radius: 6px;">
            Total Records Analyzed: ${records.length}
          </div>
        </div>
    ''');

    double avg(List<double> list) => list.isEmpty ? 0.0 : list.reduce((a, b) => a + b) / list.length;
    double minV(List<double> list) => list.isEmpty ? 0.0 : list.reduce((a, b) => a < b ? a : b);
    double maxV(List<double> list) => list.isEmpty ? 0.0 : list.reduce((a, b) => a > b ? a : b);

    String getProcessStateBadge(String status) {
      final s = status.trim().toLowerCase();
      if (s == 'approved' || s == 'passed') {
        return '<span style="background-color: #dcfce7; color: #15803d; padding: 3px 8px; border-radius: 4px; font-weight: bold; font-size: 10px;">Conforming / In-Control</span>';
      } else if (s.contains('condition')) {
        return '<span style="background-color: #e0f2fe; color: #0284c7; padding: 3px 8px; border-radius: 4px; font-weight: bold; font-size: 10px;">Conditional Conformance</span>';
      } else if (s == 'retest' || s.contains('pending')) {
        return '<span style="background-color: #fef3c7; color: #b45309; padding: 3px 8px; border-radius: 4px; font-weight: bold; font-size: 10px;">Retest Required</span>';
      } else {
        return '<span style="background-color: #fee2e2; color: #b91c1c; padding: 3px 8px; border-radius: 4px; font-weight: bold; font-size: 10px;">Non-Conforming (Out-of-Spec)</span>';
      }
    }

    if (testName == 'EPVAT test') {
      final p1Means = records.map((r) => double.tryParse(r.epvatMeanPressure)).whereType<double>().toList();
      final p1Maxs = records.map((r) => double.tryParse(r.epvatMaxPressure)).whereType<double>().toList();
      final p1Mins = records.map((r) => double.tryParse(r.epvatMinPressure)).whereType<double>().toList();

      final p2Means = records.map((r) => double.tryParse(r.epvatP2MeanPressure)).whereType<double>().toList();
      final p2Maxs = records.map((r) => double.tryParse(r.epvatP2MaxPressure)).whereType<double>().toList();
      final p2Mins = records.map((r) => double.tryParse(r.epvatP2MinPressure)).whereType<double>().toList();

      final vMeans = records.map((r) => double.tryParse(r.velMean)).whereType<double>().toList();
      final vMaxs = records.map((r) => double.tryParse(r.velMax)).whereType<double>().toList();
      final vMins = records.map((r) => double.tryParse(r.velMin)).whereType<double>().toList();

      final unit = records.firstWhere((r) => r.epvatPressureUnit.isNotEmpty, orElse: () => records[0]).epvatPressureUnit;
      final pUnit = unit.isNotEmpty ? unit : 'bar';

      final hasReject = records.any((r) => r.status.toLowerCase().contains('reject'));
      final overallStatus = hasReject ? 'Rejected' : 'Approved';

      // Caliber specific requirements
      final bool isSS109 = caliber.contains('5.56') || caliber.contains('SS109');
      final bool is9mm = caliber.contains('9mm') || caliber.contains('9x19');
      final String p1Req = is9mm ? '&le; 2600.0 $pUnit' : (isSS109 ? '&le; 3800.0 $pUnit' : '&le; 3600.0 $pUnit');
      final String p2Req = is9mm ? 'N/A' : '&ge; 1100.0 $pUnit';
      final String vReq = is9mm ? '375.0 &plusmn; 15.0 m/s [360 - 390]' : (isSS109 ? '915.0 &plusmn; 12.0 m/s [903 - 927]' : '825.0 &plusmn; 15.0 m/s [810 - 840]');

      final chartSvg = SvgChartGenerator.generateEpvatChartSvg(records, width: 780, height: 210);

      buffer.writeln('''
        <div style="font-size: 11.5px; font-weight: bold; color: #334155; margin-bottom: 8px;">1. Engineering Test Requirements &amp; Performance Trend:</div>
        <table class="data-table" style="margin-bottom: 16px;">
          <thead>
            <tr>
              <th>Ballistic Parameter</th>
              <th>Test Requirement (Spec Limit)</th>
              <th>Trend Average (Mean)</th>
              <th>Recorded Range (Min - Max)</th>
              <th>Test Quality Status</th>
              <th>Process State</th>
            </tr>
          </thead>
          <tbody>
            <tr>
              <td style="font-weight: bold; color: #0f172a;">Chamber Pressure (P1)</td>
              <td style="font-family: monospace; font-weight: 600; color: #475569;">$p1Req</td>
              <td style="font-weight: bold; color: #0284c7;">${avg(p1Means).toStringAsFixed(1)} $pUnit</td>
              <td>${minV(p1Mins).toStringAsFixed(1)} - ${maxV(p1Maxs).toStringAsFixed(1)} $pUnit</td>
              <td><span class="badge badge-approved">SPEC-CHECKED</span></td>
              <td>${getProcessStateBadge(overallStatus)}</td>
            </tr>
            <tr>
              <td style="font-weight: bold; color: #0f172a;">Port Pressure (P2)</td>
              <td style="font-family: monospace; font-weight: 600; color: #475569;">$p2Req</td>
              <td style="font-weight: bold; color: #0284c7;">${avg(p2Means).toStringAsFixed(1)} $pUnit</td>
              <td>${minV(p2Mins).toStringAsFixed(1)} - ${maxV(p2Maxs).toStringAsFixed(1)} $pUnit</td>
              <td><span class="badge badge-approved">SPEC-CHECKED</span></td>
              <td>${getProcessStateBadge(overallStatus)}</td>
            </tr>
            <tr>
              <td style="font-weight: bold; color: #0f172a;">Muzzle Velocity</td>
              <td style="font-family: monospace; font-weight: 600; color: #475569;">$vReq</td>
              <td style="font-weight: bold; color: #15803d;">${avg(vMeans).toStringAsFixed(1)} m/s</td>
              <td>${minV(vMins).toStringAsFixed(1)} - ${maxV(vMaxs).toStringAsFixed(1)} m/s</td>
              <td><span class="badge badge-approved">SPEC-CHECKED</span></td>
              <td>${getProcessStateBadge(overallStatus)}</td>
            </tr>
          </tbody>
        </table>

        <!-- Visual Trend Chart Embedded Directly -->
        <div style="margin-top: 14px; margin-bottom: 16px; background: #ffffff; padding: 12px; border: 1px solid #e2e8f0; border-radius: 8px;">
          <div style="font-size: 11px; font-weight: bold; color: #0284c7; margin-bottom: 6px;">2. Visual Trend Profile Chart:</div>
          $chartSvg
        </div>

        <div style="margin-top: 14px;">
          <div style="font-size: 11.5px; font-weight: bold; color: #334155; margin-bottom: 8px;">3. Test-by-Test Progression &amp; Compliance Log:</div>
          <table class="data-table" style="font-size: 11px; margin-bottom: 0;">
            <thead>
              <tr style="background-color: #f1f5f9;">
                <th>Trial #</th>
                <th>Lot / Projectile</th>
                <th>Temp</th>
                <th>Chamber P1 ($pUnit)</th>
                <th>Port P2 ($pUnit)</th>
                <th>Velocity (m/s)</th>
                <th>Quality Status</th>
                <th>Process State</th>
              </tr>
            </thead>
            <tbody>
      ''');
      for (int tIdx = 0; tIdx < records.length; tIdx++) {
        final r = records[tIdx];
        final statusClass = r.status.toLowerCase().replaceAll(' ', '-');
        buffer.writeln('''
              <tr>
                <td style="font-weight: bold; color: #0f172a;">Test ${tIdx + 1}</td>
                <td>${r.lotNo.isNotEmpty ? r.lotNo : '-'}</td>
                <td>${r.cartridgeTemp.isNotEmpty ? r.cartridgeTemp : '+21°C'}</td>
                <td style="font-family: monospace; font-weight: 600; color: #0284c7;">${r.epvatMeanPressure.isNotEmpty ? r.epvatMeanPressure : '-'}</td>
                <td style="font-family: monospace; color: #0284c7;">${r.epvatP2MeanPressure.isNotEmpty ? r.epvatP2MeanPressure : '-'}</td>
                <td style="font-family: monospace; font-weight: bold; color: #15803d;">${r.velMean.isNotEmpty ? '${r.velMean} m/s' : '-'}</td>
                <td><span class="badge badge-$statusClass">${r.status.toUpperCase()}</span></td>
                <td>${getProcessStateBadge(r.status)}</td>
              </tr>
        ''');
      }
      buffer.writeln('''
            </tbody>
          </table>
        </div>
      ''');
    } else if (testName == 'Accuracy Test') {
      final vMeans = records.map((r) => double.tryParse(r.velMean)).whereType<double>().toList();
      final vMaxs = records.map((r) => double.tryParse(r.velMax)).whereType<double>().toList();
      final vMins = records.map((r) => double.tryParse(r.velMin)).whereType<double>().toList();

      final sdXs = records.map((r) => double.tryParse(r.accSDX)).whereType<double>().toList();
      final sdYs = records.map((r) => double.tryParse(r.accSDY)).whereType<double>().toList();
      final meanRadii = records.map((r) => double.tryParse(r.accMeanRadius)).whereType<double>().toList();

      final bool isSS109 = caliber.contains('5.56') || caliber.contains('SS109');
      final bool is9mm = caliber.contains('9mm') || caliber.contains('9x19');
      final String vReq = is9mm ? '375.0 &plusmn; 15.0 m/s [360 - 390]' : (isSS109 ? '915.0 &plusmn; 12.0 m/s [903 - 927]' : '825.0 &plusmn; 15.0 m/s [810 - 840]');
      final String rReq = isSS109 ? '&le; 76.0 mm' : '&le; 60.0 mm';
      final String sdReq = isSS109 ? '&le; 25.0 mm' : '&le; 20.0 mm';

      final hasReject = records.any((r) => r.status.toLowerCase().contains('reject'));
      final overallStatus = hasReject ? 'Rejected' : 'Approved';

      final chartSvg = SvgChartGenerator.generateVelocityTrendSvg(records, width: 780, height: 210);

      buffer.writeln('''
        <div style="font-size: 11.5px; font-weight: bold; color: #334155; margin-bottom: 8px;">1. Engineering Test Requirements &amp; Performance Trend:</div>
        <table class="data-table" style="margin-bottom: 16px;">
          <thead>
            <tr>
              <th>Accuracy Parameter</th>
              <th>Test Requirement (Spec Limit)</th>
              <th>Trend Average (Mean)</th>
              <th>Recorded Range (Min - Max)</th>
              <th>Test Quality Status</th>
              <th>Process State</th>
            </tr>
          </thead>
          <tbody>
            <tr>
              <td style="font-weight: bold; color: #0f172a;">Mean Velocity</td>
              <td style="font-family: monospace; font-weight: 600; color: #475569;">$vReq</td>
              <td style="font-weight: bold; color: #15803d;">${avg(vMeans).toStringAsFixed(1)} m/s</td>
              <td>${minV(vMins).toStringAsFixed(1)} - ${maxV(vMaxs).toStringAsFixed(1)} m/s</td>
              <td><span class="badge badge-approved">SPEC-CHECKED</span></td>
              <td>${getProcessStateBadge(overallStatus)}</td>
            </tr>
            <tr>
              <td style="font-weight: bold; color: #0f172a;">Horizontal Dispersion (SD X)</td>
              <td style="font-family: monospace; font-weight: 600; color: #475569;">$sdReq</td>
              <td style="font-weight: bold; color: #0284c7;">${avg(sdXs).toStringAsFixed(1)} mm</td>
              <td>${minV(sdXs).toStringAsFixed(1)} - ${maxV(sdXs).toStringAsFixed(1)} mm</td>
              <td><span class="badge badge-approved">SPEC-CHECKED</span></td>
              <td>${getProcessStateBadge(overallStatus)}</td>
            </tr>
            <tr>
              <td style="font-weight: bold; color: #0f172a;">Vertical Dispersion (SD Y)</td>
              <td style="font-family: monospace; font-weight: 600; color: #475569;">$sdReq</td>
              <td style="font-weight: bold; color: #0284c7;">${avg(sdYs).toStringAsFixed(1)} mm</td>
              <td>${minV(sdYs).toStringAsFixed(1)} - ${maxV(sdYs).toStringAsFixed(1)} mm</td>
              <td><span class="badge badge-approved">SPEC-CHECKED</span></td>
              <td>${getProcessStateBadge(overallStatus)}</td>
            </tr>
            ${meanRadii.isNotEmpty ? '''
            <tr>
              <td style="font-weight: bold; color: #0f172a;">Mean Radius</td>
              <td style="font-family: monospace; font-weight: 600; color: #475569;">$rReq</td>
              <td style="font-weight: bold; color: #4f46e5;">${avg(meanRadii).toStringAsFixed(1)} mm</td>
              <td>${minV(meanRadii).toStringAsFixed(1)} - ${maxV(meanRadii).toStringAsFixed(1)} mm</td>
              <td><span class="badge badge-approved">SPEC-CHECKED</span></td>
              <td>${getProcessStateBadge(overallStatus)}</td>
            </tr>''' : ''}
          </tbody>
        </table>

        <!-- Visual Trend Chart Embedded Directly -->
        <div style="margin-top: 14px; margin-bottom: 16px; background: #ffffff; padding: 12px; border: 1px solid #e2e8f0; border-radius: 8px;">
          <div style="font-size: 11px; font-weight: bold; color: #0284c7; margin-bottom: 6px;">2. Visual Velocity &amp; Dispersion Trend Chart:</div>
          $chartSvg
        </div>

        <div style="margin-top: 14px;">
          <div style="font-size: 11.5px; font-weight: bold; color: #334155; margin-bottom: 8px;">3. Test-by-Test Progression &amp; Compliance Log:</div>
          <table class="data-table" style="font-size: 11px; margin-bottom: 0;">
            <thead>
              <tr style="background-color: #f1f5f9;">
                <th>Trial #</th>
                <th>Lot / Projectile</th>
                <th>Velocity (m/s)</th>
                <th>SD X (mm)</th>
                <th>SD Y (mm)</th>
                <th>Mean Radius (mm)</th>
                <th>Quality Status</th>
                <th>Process State</th>
              </tr>
            </thead>
            <tbody>
      ''');
      for (int tIdx = 0; tIdx < records.length; tIdx++) {
        final r = records[tIdx];
        final statusClass = r.status.toLowerCase().replaceAll(' ', '-');
        buffer.writeln('''
              <tr>
                <td style="font-weight: bold; color: #0f172a;">Test ${tIdx + 1}</td>
                <td>${r.lotNo.isNotEmpty ? r.lotNo : '-'}</td>
                <td style="font-family: monospace; font-weight: bold; color: #15803d;">${r.velMean.isNotEmpty ? '${r.velMean} m/s' : '-'}</td>
                <td style="font-family: monospace; color: #0284c7;">${r.accSDX.isNotEmpty ? r.accSDX : '-'}</td>
                <td style="font-family: monospace; color: #0284c7;">${r.accSDY.isNotEmpty ? r.accSDY : '-'}</td>
                <td style="font-family: monospace; font-weight: 600; color: #4f46e5;">${r.accMeanRadius.isNotEmpty ? r.accMeanRadius : '-'}</td>
                <td><span class="badge badge-$statusClass">${r.status.toUpperCase()}</span></td>
                <td>${getProcessStateBadge(r.status)}</td>
              </tr>
        ''');
      }
      buffer.writeln('''
            </tbody>
          </table>
        </div>
      ''');
    } else if (testName == 'Waterproof Test') {
      int totalMouthSlow = 0;
      int totalMouthFast = 0;
      int totalPrimerSlow = 0;
      int totalPrimerFast = 0;
      final pressures = <double>[];

      for (var r in records) {
        totalMouthSlow += r.mouthSlow;
        totalMouthFast += r.mouthFast;
        totalPrimerSlow += r.primerSlow;
        totalPrimerFast += r.primerFast;
        final p = double.tryParse(r.pressureBar);
        if (p != null) pressures.add(p);
      }
      final totalMouth = totalMouthSlow + totalMouthFast;
      final totalPrimer = totalPrimerSlow + totalPrimerFast;
      final totalLeaks = totalMouth + totalPrimer;
      final avgPressure = pressures.isEmpty ? 0.0 : pressures.reduce((a, b) => a + b) / pressures.length;
      final chartSvg = SvgChartGenerator.generateTrendLineSvg(records, width: 780, height: 180);

      buffer.writeln('''
        <div style="font-size: 11.5px; font-weight: bold; color: #334155; margin-bottom: 8px;">1. Waterproof Seal Integrity Requirements &amp; Results:</div>
        <table class="data-table" style="margin-bottom: 16px;">
          <thead>
            <tr>
              <th>Inspection Area</th>
              <th>Test Requirement (Spec Limit)</th>
              <th>Slow Leaks</th>
              <th>Fast Leaks</th>
              <th>Total Leaks</th>
              <th>Process State</th>
            </tr>
          </thead>
          <tbody>
            <tr>
              <td style="font-weight: bold; color: #0f172a;">Mouth Seal (Projectile Joint)</td>
              <td style="font-family: monospace; font-weight: 600; color: #475569;">Zero Leaks (0)</td>
              <td>$totalMouthSlow</td>
              <td>$totalMouthFast</td>
              <td style="font-weight: bold; color: ${totalMouth > 0 ? '#b91c1c' : '#15803d'};">$totalMouth</td>
              <td>${getProcessStateBadge(totalMouth == 0 ? 'Approved' : 'Rejected')}</td>
            </tr>
            <tr>
              <td style="font-weight: bold; color: #0f172a;">Primer Seal (Pocket Joint)</td>
              <td style="font-family: monospace; font-weight: 600; color: #475569;">Zero Leaks (0)</td>
              <td>$totalPrimerSlow</td>
              <td>$totalPrimerFast</td>
              <td style="font-weight: bold; color: ${totalPrimer > 0 ? '#b91c1c' : '#15803d'};">$totalPrimer</td>
              <td>${getProcessStateBadge(totalPrimer == 0 ? 'Approved' : 'Rejected')}</td>
            </tr>
            <tr style="background-color: #f1f5f9; font-weight: bold;">
              <td>Cumulative Total (Avg ${avgPressure.toStringAsFixed(1)} bar)</td>
              <td style="font-family: monospace; font-weight: 600; color: #475569;">Zero Leaks Across All</td>
              <td>${totalMouthSlow + totalPrimerSlow}</td>
              <td>${totalMouthFast + totalPrimerFast}</td>
              <td style="color: ${totalLeaks > 0 ? '#b91c1c' : '#15803d'}; font-size: 12px;">$totalLeaks leaks</td>
              <td>${getProcessStateBadge(totalLeaks == 0 ? 'Approved' : 'Rejected')}</td>
            </tr>
          </tbody>
        </table>

        <!-- Visual Trend Chart Embedded Directly -->
        <div style="margin-top: 14px; margin-bottom: 16px; background: #ffffff; padding: 12px; border: 1px solid #e2e8f0; border-radius: 8px;">
          <div style="font-size: 11px; font-weight: bold; color: #0284c7; margin-bottom: 6px;">2. Visual Yield &amp; Leak Progression Chart:</div>
          $chartSvg
        </div>
      ''');
    } else if (testName == 'Extraction Force Test') {
      final forces = records.map((r) => double.tryParse(r.accMeanX)).whereType<double>().toList();
      final minForces = records.map((r) => double.tryParse(r.accMinX)).whereType<double>().toList();
      final maxForces = records.map((r) => double.tryParse(r.accMaxX)).whereType<double>().toList();

      final hasReject = records.any((r) => r.status.toLowerCase().contains('reject'));
      final overallStatus = hasReject ? 'Rejected' : 'Approved';
      final chartSvg = SvgChartGenerator.generateTrendLineSvg(records, width: 780, height: 180);

      buffer.writeln('''
        <div style="font-size: 11.5px; font-weight: bold; color: #334155; margin-bottom: 8px;">1. Extraction Force Requirements &amp; Trend:</div>
        <table class="data-table" style="margin-bottom: 16px;">
          <thead>
            <tr>
              <th>Parameter</th>
              <th>Test Requirement (Spec Limit)</th>
              <th>Trend Average</th>
              <th>Lowest Recorded (Min)</th>
              <th>Highest Recorded (Max)</th>
              <th>Process State</th>
            </tr>
          </thead>
          <tbody>
            <tr>
              <td style="font-weight: bold; color: #0f172a;">Bullet Extraction Force</td>
              <td style="font-family: monospace; font-weight: 600; color: #475569;">&ge; 200.0 N</td>
              <td style="font-weight: bold; color: #0284c7;">${avg(forces).toStringAsFixed(1)} N</td>
              <td>${minV(minForces).toStringAsFixed(1)} N</td>
              <td>${maxV(maxForces).toStringAsFixed(1)} N</td>
              <td>${getProcessStateBadge(overallStatus)}</td>
            </tr>
          </tbody>
        </table>

        <!-- Visual Trend Chart Embedded Directly -->
        <div style="margin-top: 14px; margin-bottom: 16px; background: #ffffff; padding: 12px; border: 1px solid #e2e8f0; border-radius: 8px;">
          <div style="font-size: 11px; font-weight: bold; color: #0284c7; margin-bottom: 6px;">2. Visual Extraction Force Trend Chart:</div>
          $chartSvg
        </div>
      ''');
    } else if (testName == 'Residual Stress Test') {
      int totalNeck = 0;
      int totalShoulder = 0;
      int totalBody = 0;
      int totalHead = 0;

      for (var r in records) {
        totalNeck += (r.neckSlow + r.neckFast);
        totalShoulder += (r.shoulderSlow + r.shoulderFast);
        totalBody += (r.bodySlow + r.bodyFast);
        totalHead += (r.headSlow + r.headFast);
      }
      final grandTotal = totalNeck + totalShoulder + totalBody + totalHead;
      final chartSvg = SvgChartGenerator.generateTrendLineSvg(records, width: 780, height: 180);

      buffer.writeln('''
        <div style="font-size: 11.5px; font-weight: bold; color: #334155; margin-bottom: 8px;">1. Residual Stress Requirements &amp; Crack Examination:</div>
        <table class="data-table" style="margin-bottom: 16px;">
          <thead>
            <tr>
              <th>Zone Examined</th>
              <th>Test Requirement (Spec Limit)</th>
              <th>Observed Splits / Cracks</th>
              <th>Assessment Status</th>
              <th>Process State</th>
            </tr>
          </thead>
          <tbody>
            <tr>
              <td>Neck (Zone I)</td>
              <td style="font-family: monospace; font-weight: 600; color: #475569;">Zero Cracks (0)</td>
              <td style="font-weight: bold; color: ${totalNeck > 0 ? '#b91c1c' : '#15803d'};">$totalNeck</td>
              <td>${totalNeck == 0 ? 'No Defects' : '$totalNeck splits detected'}</td>
              <td>${getProcessStateBadge(totalNeck == 0 ? 'Approved' : 'Rejected')}</td>
            </tr>
            <tr>
              <td>Shoulder (Zone S)</td>
              <td style="font-family: monospace; font-weight: 600; color: #475569;">Zero Cracks (0)</td>
              <td style="font-weight: bold; color: ${totalShoulder > 0 ? '#b91c1c' : '#15803d'};">$totalShoulder</td>
              <td>${totalShoulder == 0 ? 'No Defects' : '$totalShoulder splits detected'}</td>
              <td>${getProcessStateBadge(totalShoulder == 0 ? 'Approved' : 'Rejected')}</td>
            </tr>
            <tr>
              <td>Body (Zones J &amp; K)</td>
              <td style="font-family: monospace; font-weight: 600; color: #475569;">Zero Cracks (0)</td>
              <td style="font-weight: bold; color: ${totalBody > 0 ? '#b91c1c' : '#15803d'};">$totalBody</td>
              <td>${totalBody == 0 ? 'No Defects' : '$totalBody splits detected'}</td>
              <td>${getProcessStateBadge(totalBody == 0 ? 'Approved' : 'Rejected')}</td>
            </tr>
            <tr>
              <td>Head (Zones L &amp; M)</td>
              <td style="font-family: monospace; font-weight: 600; color: #475569;">Zero Cracks (0)</td>
              <td style="font-weight: bold; color: ${totalHead > 0 ? '#b91c1c' : '#15803d'};">$totalHead</td>
              <td>${totalHead == 0 ? 'No Defects' : '$totalHead splits detected'}</td>
              <td>${getProcessStateBadge(totalHead == 0 ? 'Approved' : 'Rejected')}</td>
            </tr>
            <tr style="background-color: #f1f5f9; font-weight: bold;">
              <td>Cumulative Assessment Across All Zones</td>
              <td style="font-family: monospace; font-weight: 600; color: #475569;">Zero Cracks Across All</td>
              <td style="color: ${grandTotal > 0 ? '#b91c1c' : '#15803d'}; font-size: 12px;">$grandTotal</td>
              <td>${grandTotal == 0 ? 'PASSED (Zero Cracks)' : 'Cracks Observed'}</td>
              <td>${getProcessStateBadge(grandTotal == 0 ? 'Approved' : 'Rejected')}</td>
            </tr>
          </tbody>
        </table>

        <!-- Visual Trend Chart Embedded Directly -->
        <div style="margin-top: 14px; margin-bottom: 16px; background: #ffffff; padding: 12px; border: 1px solid #e2e8f0; border-radius: 8px;">
          <div style="font-size: 11px; font-weight: bold; color: #0284c7; margin-bottom: 6px;">2. Visual Crack Progression Trend Chart:</div>
          $chartSvg
        </div>
      ''');
    } else if (testName == 'Function Test') {
      int totalL1 = 0;
      int totalL2 = 0;
      int totalL3 = 0;
      int totalL4 = 0;
      int totalDefects = 0;
      int totalProduced = 0;

      for (var r in records) {
        totalL1 += r.functionLevel1;
        totalL2 += r.functionLevel2;
        totalL3 += r.functionLevel3;
        totalL4 += r.functionLevel4;
        totalDefects += r.defects;
        totalProduced += r.produced;
      }

      final defectRate = totalProduced > 0 ? (totalDefects / totalProduced * 100.0) : 0.0;
      final chartSvg = SvgChartGenerator.generateFunctionTestChartSvg(records, width: 780, height: 210);

      buffer.writeln('''
        <div style="font-size: 11.5px; font-weight: bold; color: #334155; margin-bottom: 8px;">1. Defect Classification Requirements &amp; Severity Assessment:</div>
        <table class="data-table" style="margin-bottom: 16px;">
          <thead>
            <tr>
              <th>Defect Classification Level</th>
              <th>Severity Description</th>
              <th>Test Requirement (Spec Limit)</th>
              <th>Observed Count</th>
              <th>Test Quality Status</th>
              <th>Process State</th>
            </tr>
          </thead>
          <tbody>
            <tr>
              <td style="font-weight: bold; color: #ef4444;">Level 1 Defect</td>
              <td>Critical (Hazardous / Inoperable)</td>
              <td style="font-family: monospace; font-weight: 600; color: #475569;">Zero Tolerance (0)</td>
              <td style="font-weight: bold; color: ${totalL1 > 0 ? '#b91c1c' : '#15803d'}; font-size: 13px;">$totalL1</td>
              <td>${totalL1 == 0 ? '<span class="badge badge-approved">PASSED</span>' : '<span class="badge badge-rejected">REJECTED</span>'}</td>
              <td>${getProcessStateBadge(totalL1 == 0 ? 'Approved' : 'Rejected')}</td>
            </tr>
            <tr>
              <td style="font-weight: bold; color: #f59e0b;">Level 2 Defect</td>
              <td>Major (Failure to Feed/Extract/Stop)</td>
              <td style="font-family: monospace; font-weight: 600; color: #475569;">Zero Allowed (0)</td>
              <td style="font-weight: bold; color: ${totalL2 > 0 ? '#b91c1c' : '#15803d'}; font-size: 13px;">$totalL2</td>
              <td>${totalL2 == 0 ? '<span class="badge badge-approved">PASSED</span>' : '<span class="badge badge-rejected">REJECTED</span>'}</td>
              <td>${getProcessStateBadge(totalL2 == 0 ? 'Approved' : 'Rejected')}</td>
            </tr>
            <tr>
              <td style="font-weight: bold; color: #3b82f6;">Level 3 Defect</td>
              <td>Minor (Sluggish action / minor denting)</td>
              <td style="font-family: monospace; font-weight: 600; color: #475569;">&le; 2 Defects Allowed</td>
              <td style="font-weight: bold; color: ${totalL3 > 2 ? '#b45309' : '#15803d'}; font-size: 13px;">$totalL3</td>
              <td>${totalL3 <= 2 ? '<span class="badge badge-approved">PASSED</span>' : '<span class="badge badge-retest">RETEST</span>'}</td>
              <td>${getProcessStateBadge(totalL3 <= 2 ? 'Approved' : 'Retest')}</td>
            </tr>
            <tr>
              <td style="font-weight: bold; color: #10b981;">Level 4 Defect</td>
              <td>Level 4 (Cosmetic / slight marking)</td>
              <td style="font-family: monospace; font-weight: 600; color: #475569;">&le; 5 Defects Allowed</td>
              <td style="font-weight: bold; color: ${totalL4 > 5 ? '#b45309' : '#15803d'}; font-size: 13px;">$totalL4</td>
              <td>${totalL4 <= 5 ? '<span class="badge badge-approved">PASSED</span>' : '<span class="badge badge-retest">RETEST</span>'}</td>
              <td>${getProcessStateBadge(totalL4 <= 5 ? 'Approved' : 'Retest')}</td>
            </tr>
            <tr style="background-color: #f1f5f9; font-weight: bold;">
              <td>Cumulative Defect Assessment</td>
              <td colspan="2">$totalDefects defects across $totalProduced rounds (${defectRate.toStringAsFixed(2)}% defect rate)</td>
              <td style="color: ${totalDefects > 0 ? '#b91c1c' : '#15803d'}; font-size: 12px;">$totalDefects</td>
              <td>${(totalL1 == 0 && totalL2 == 0 && totalL3 <= 2 && totalL4 <= 5) ? '<span class="badge badge-approved">PASSED</span>' : '<span class="badge badge-rejected">NON-CONFORMING</span>'}</td>
              <td>${getProcessStateBadge((totalL1 == 0 && totalL2 == 0 && totalL3 <= 2 && totalL4 <= 5) ? 'Approved' : 'Rejected')}</td>
            </tr>
          </tbody>
        </table>

        <!-- Visual Trend Chart Embedded Directly -->
        <div style="margin-top: 14px; margin-bottom: 16px; background: #ffffff; padding: 12px; border: 1px solid #e2e8f0; border-radius: 8px;">
          <div style="font-size: 11px; font-weight: bold; color: #0284c7; margin-bottom: 6px;">2. Visual Defect Severity Profile Chart:</div>
          $chartSvg
        </div>
      ''');
    } else {
      final chartSvg = SvgChartGenerator.generateTrendLineSvg(records, width: 780, height: 180);
      final hasReject = records.any((r) => r.status.toLowerCase().contains('reject'));
      final overallStatus = hasReject ? 'Rejected' : 'Approved';

      buffer.writeln('''
        <div style="font-size: 11.5px; font-weight: bold; color: #334155; margin-bottom: 8px;">1. Test Requirements &amp; Performance Summary:</div>
        <table class="data-table" style="margin-bottom: 16px;">
          <thead>
            <tr>
              <th>Evaluation Metric</th>
              <th>Test Requirement (Spec Limit)</th>
              <th>Result Recorded</th>
              <th>Test Quality Status</th>
              <th>Process State</th>
            </tr>
          </thead>
          <tbody>
            <tr>
              <td style="font-weight: bold; color: #0f172a;">Quality Conformance</td>
              <td style="font-family: monospace; font-weight: 600; color: #475569;">Zero Critical Defects</td>
              <td>${records.length} Tests Logged</td>
              <td><span class="badge badge-approved">COMPLIANT</span></td>
              <td>${getProcessStateBadge(overallStatus)}</td>
            </tr>
          </tbody>
        </table>

        <!-- Visual Trend Chart Embedded Directly -->
        <div style="margin-top: 14px; margin-bottom: 16px; background: #ffffff; padding: 12px; border: 1px solid #e2e8f0; border-radius: 8px;">
          <div style="font-size: 11px; font-weight: bold; color: #0284c7; margin-bottom: 6px;">2. Visual Trend Chart:</div>
          $chartSvg
        </div>
      ''');
    }

    buffer.writeln('</div>');
    return buffer.toString();
  }

  void _showClearAllConfirmationDialog(BuildContext context) {
    String clearScope = 'current'; // 'current' or 'all'

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          backgroundColor: const Color(0xFF344D6E),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14.0),
            side: const BorderSide(color: Color(0xFF1E3A8A)),
          ),
          title: Row(
            children: const [
              Icon(Icons.warning_amber_rounded, color: Color(0xFFEF4444), size: 24.0),
              SizedBox(width: 10.0),
              Text(
                'Clear All Test Records',
                style: TextStyle(color: Colors.white, fontSize: 17.0, fontWeight: FontWeight.bold),
              ),
            ],
          ),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Are you sure you want to clear test records? This will make the app completely empty so you can input new test data.',
                  style: TextStyle(color: Color(0xFF8E96A3), fontSize: 13.0),
                ),
                const SizedBox(height: 16.0),
                Container(
                  padding: const EdgeInsets.all(12.0),
                  decoration: BoxDecoration(
                    color: const Color(0xFFEF4444).withOpacity(0.08),
                    borderRadius: BorderRadius.circular(8.0),
                    border: Border.all(color: const Color(0xFFEF4444).withOpacity(0.2)),
                  ),
                  child: Column(
                    children: [
                      RadioListTile<String>(
                        value: 'current',
                        groupValue: clearScope,
                        onChanged: (v) => setDialogState(() => clearScope = v!),
                        activeColor: const Color(0xFFEF4444),
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          'Clear Current Module (${widget.currentModule})',
                          style: const TextStyle(color: Colors.white, fontSize: 13.0, fontWeight: FontWeight.w600),
                        ),
                        subtitle: const Text(
                          'Empties only records logged under this module.',
                          style: TextStyle(color: Color(0xFF8E96A3), fontSize: 11.5),
                        ),
                      ),
                      const Divider(color: Colors.white10),
                      RadioListTile<String>(
                        value: 'all',
                        groupValue: clearScope,
                        onChanged: (v) => setDialogState(() => clearScope = v!),
                        activeColor: const Color(0xFFEF4444),
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text(
                          'Clear All Modules (Lot Acceptance + Daily Test)',
                          style: TextStyle(color: Colors.white, fontSize: 13.0, fontWeight: FontWeight.w600),
                        ),
                        subtitle: const Text(
                          'Completely empties all records in the application.',
                          style: TextStyle(color: Color(0xFF8E96A3), fontSize: 11.5),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel', style: TextStyle(color: Color(0xFF8E96A3))),
            ),
            ElevatedButton.icon(
              onPressed: () async {
                Navigator.pop(ctx);
                if (widget.onClearAllRecords != null) {
                  await widget.onClearAllRecords!(clearScope);
                }
              },
              icon: const Icon(Icons.delete_forever, size: 16.0),
              label: const Text('Clear & Empty App'),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFEF4444),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8.0)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showExportScopeDialog(BuildContext context, List<BallisticRecord> recordsToExport, List<String> uniqueCalibers) {
    String exportScope = 'All'; // 'All' | 'TestType' | 'Caliber' | 'Lot'
    String targetTest = _selectedTestName != 'All' ? _selectedTestName : 'EPVAT test';
    String targetCaliber = _selectedCaliber != 'All' ? _selectedCaliber : (uniqueCalibers.isNotEmpty ? uniqueCalibers.first : '5.56x45 M193');
    String targetLotCaliber = targetCaliber;
    String targetTestCaliber = targetCaliber;
    final uniqueLots = widget.records
        .map((r) => r.lotNo.trim())
        .where((l) => l.isNotEmpty)
        .toSet()
        .toList();
    uniqueLots.sort();
    final initialCalLots = widget.records
        .where((r) => r.caliber == targetLotCaliber)
        .map((r) => r.lotNo.trim())
        .where((l) => l.isNotEmpty)
        .toSet()
        .toList()..sort();
    String targetLot = initialCalLots.isNotEmpty
        ? initialCalLots.first
        : (_selectedLot != 'Overall' && _selectedLot.isNotEmpty
            ? _selectedLot
            : (uniqueLots.isNotEmpty ? uniqueLots.first : ''));
    String exportTime = _selectedTime;
    DateTimeRange? exportDateRange = _customDateRange;
    String exportShift = (_selectedShift == 'Morning' || _selectedShift == 'Afternoon') ? _selectedShift : 'All Shifts';
    String exportFormat = 'pdf'; // 'pdf' | 'doc' | 'excel'
    bool incKpis = true;
    bool incVolume = true;
    bool incCharts = true;
    bool incEvaluations = true;
    bool incParameterTrends = true;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          backgroundColor: const Color(0xFF344D6E),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14.0),
            side: const BorderSide(color: Color(0xFF1E3A8A)),
          ),
          title: Row(
            children: const [
              Icon(Icons.download_for_offline_outlined, color: Color(0xFF10B981)),
              SizedBox(width: 10.0),
              Text(
                'Export Quality Report',
                style: TextStyle(color: Colors.white, fontSize: 16.5, fontWeight: FontWeight.bold),
              ),
            ],
          ),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Configure export parameters, time & shift filters, and select output format (Word, Excel, or PDF).',
                    style: TextStyle(color: Color(0xFF8E96A3), fontSize: 12.5),
                  ),
                  const SizedBox(height: 16.0),

                  // Section 1: Scope
                  const Text('1. REPORT SCOPE', style: TextStyle(color: Color(0xFF06B6D4), fontSize: 11.5, fontWeight: FontWeight.bold, letterSpacing: 0.5)),
                  const SizedBox(height: 8.0),
                  _buildExportScopeTile(
                    title: '📊 Comprehensive Report (All Tests & Calibers)',
                    subtitle: 'Consolidates charts, statistics, and results for all test types and calibers.',
                    value: 'All',
                    groupValue: exportScope,
                    onChanged: (v) => setDialogState(() => exportScope = v!),
                  ),
                  const SizedBox(height: 8.0),
                  _buildExportScopeTile(
                    title: '📦 Consolidated Lot Acceptance Dossier (By Lot Number)',
                    subtitle: 'Consolidates all tests sharing the same Lot Number into a unified acceptance dossier.',
                    value: 'Lot',
                    groupValue: exportScope,
                    onChanged: (v) => setDialogState(() => exportScope = v!),
                  ),
                  if (exportScope == 'Lot') ...[
                    Padding(
                      padding: const EdgeInsets.only(left: 36.0, top: 8.0, bottom: 4.0),
                      child: DropdownButtonFormField<String>(
                        value: uniqueCalibers.contains(targetLotCaliber) ? targetLotCaliber : (uniqueCalibers.isNotEmpty ? uniqueCalibers.first : null),
                        dropdownColor: const Color(0xFF1A1F36),
                        style: const TextStyle(color: Colors.white, fontSize: 13.0),
                        decoration: InputDecoration(
                          labelText: '1. Select Caliber Specification First',
                          labelStyle: const TextStyle(color: Color(0xFF06B6D4), fontSize: 12.0),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 8.0),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8.0), borderSide: BorderSide(color: Colors.white.withOpacity(0.1))),
                        ),
                        items: uniqueCalibers.map((c) => DropdownMenuItem(value: c, child: Text(c))).toList(),
                        onChanged: (v) {
                          if (v != null) {
                            setDialogState(() {
                              targetLotCaliber = v;
                              final calLots = widget.records
                                  .where((r) => r.caliber == targetLotCaliber)
                                  .map((r) => r.lotNo.trim())
                                  .where((l) => l.isNotEmpty)
                                  .toSet()
                                  .toList()..sort();
                              targetLot = calLots.isNotEmpty ? calLots.first : '';
                            });
                          }
                        },
                      ),
                    ),
                    Builder(
                      builder: (ctx) {
                        final calLots = widget.records
                            .where((r) => r.caliber == targetLotCaliber)
                            .map((r) => r.lotNo.trim())
                            .where((l) => l.isNotEmpty)
                            .toSet()
                            .toList()..sort();
                        final currentLotVal = calLots.contains(targetLot) ? targetLot : (calLots.isNotEmpty ? calLots.first : null);
                        return Padding(
                          padding: const EdgeInsets.only(left: 36.0, top: 4.0, bottom: 8.0),
                          child: DropdownButtonFormField<String>(
                            value: currentLotVal,
                            dropdownColor: const Color(0xFF1A1F36),
                            style: const TextStyle(color: Colors.white, fontSize: 13.0),
                            decoration: InputDecoration(
                              labelText: '2. Select Lot Number for $targetLotCaliber',
                              labelStyle: const TextStyle(color: Color(0xFF06B6D4), fontSize: 12.0),
                              contentPadding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 8.0),
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8.0), borderSide: BorderSide(color: Colors.white.withOpacity(0.1))),
                            ),
                            items: calLots.isNotEmpty
                                ? calLots.map((l) => DropdownMenuItem(value: l, child: Text('Lot # $l'))).toList()
                                : [const DropdownMenuItem(value: '', child: Text('No lots found for this caliber', style: TextStyle(color: Colors.grey)))],
                            onChanged: (v) => setDialogState(() => targetLot = v ?? ''),
                          ),
                        );
                      },
                    ),
                  ],
                  const SizedBox(height: 8.0),
                  _buildExportScopeTile(
                    title: '🔬 Individual Test Type Report',
                    subtitle: 'Export charts, statistics, and results for a single specific test type.',
                    value: 'TestType',
                    groupValue: exportScope,
                    onChanged: (v) => setDialogState(() => exportScope = v!),
                  ),
                  if (exportScope == 'TestType') ...[
                    Padding(
                      padding: const EdgeInsets.only(left: 36.0, top: 8.0, bottom: 4.0),
                      child: DropdownButtonFormField<String>(
                        value: uniqueCalibers.contains(targetTestCaliber) ? targetTestCaliber : (uniqueCalibers.isNotEmpty ? uniqueCalibers.first : null),
                        dropdownColor: const Color(0xFF1A1F36),
                        style: const TextStyle(color: Colors.white, fontSize: 13.0),
                        decoration: InputDecoration(
                          labelText: '1. Select Caliber Specification First',
                          labelStyle: const TextStyle(color: Color(0xFF06B6D4), fontSize: 12.0),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 8.0),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8.0), borderSide: BorderSide(color: Colors.white.withOpacity(0.1))),
                        ),
                        items: uniqueCalibers.map((c) => DropdownMenuItem(value: c, child: Text(c))).toList(),
                        onChanged: (v) {
                          if (v != null) {
                            setDialogState(() {
                              targetTestCaliber = v;
                            });
                          }
                        },
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(left: 36.0, top: 4.0, bottom: 8.0),
                      child: DropdownButtonFormField<String>(
                        value: targetTest,
                        dropdownColor: const Color(0xFF1A1F36),
                        style: const TextStyle(color: Colors.white, fontSize: 13.0),
                        decoration: InputDecoration(
                          labelText: '2. Select Test Type for $targetTestCaliber',
                          labelStyle: const TextStyle(color: Color(0xFF06B6D4), fontSize: 12.0),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 8.0),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8.0), borderSide: BorderSide(color: Colors.white.withOpacity(0.1))),
                        ),
                        items: (widget.currentModule == 'Component Test'
                            ? const [
                                'Primer Sensitivity Test',
                                'Propellant Test',
                                'Bullet components',
                              ]
                            : (widget.currentModule == 'Daily Test' || widget.currentModule == 'Daily Test Report')
                                ? const [
                                    'EPVAT test',
                                    'Accuracy Test',
                                    'Function Test',
                                    'Waterproof Test',
                                    'Residual Stress Test',
                                    'Extraction Force Test',
                                    'Firing Rate Cycle Test',
                                    'Terminal Effect Test',
                                  ]
                                : const [
                                    'EPVAT test',
                                    'Accuracy Test',
                                    'Function Test',
                                    'Waterproof Test',
                                    'Residual Stress Test',
                                    'Extraction Force Test',
                                    'Primer Sensitivity Test',
                                    'Firing Rate Cycle Test',
                                    'Terminal Effect Test',
                                  ]).map((t) => DropdownMenuItem(value: t, child: Text(t))).toList(),
                        onChanged: (v) => setDialogState(() => targetTest = v!),
                      ),
                    ),
                  ],
                  const SizedBox(height: 8.0),
                  _buildExportScopeTile(
                    title: '🎯 Individual Caliber Report',
                    subtitle: 'Export performance charts, test breakdown, and results for a single caliber.',
                    value: 'Caliber',
                    groupValue: exportScope,
                    onChanged: (v) => setDialogState(() => exportScope = v!),
                  ),
                  if (exportScope == 'Caliber') ...[
                    Padding(
                      padding: const EdgeInsets.only(left: 36.0, top: 8.0, bottom: 8.0),
                      child: DropdownButtonFormField<String>(
                        value: targetCaliber,
                        dropdownColor: const Color(0xFF1A1F36),
                        style: const TextStyle(color: Colors.white, fontSize: 13.0),
                        decoration: InputDecoration(
                          labelText: 'Select Caliber to Export',
                          labelStyle: const TextStyle(color: Color(0xFF06B6D4), fontSize: 12.0),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 8.0),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8.0), borderSide: BorderSide(color: Colors.white.withOpacity(0.1))),
                        ),
                        items: uniqueCalibers.map((c) => DropdownMenuItem(value: c, child: Text(c))).toList(),
                        onChanged: (v) => setDialogState(() => targetCaliber = v!),
                      ),
                    ),
                  ],
                  const SizedBox(height: 8.0),
                  _buildExportScopeTile(
                    title: '📈 Tested Caliber Volume Breakdown Alone',
                    subtitle: 'Export caliber testing volume breakdown, percentage shares, and distribution chart alone.',
                    value: 'CaliberVolume',
                    groupValue: exportScope,
                    onChanged: (v) => setDialogState(() => exportScope = v!),
                  ),
                  const SizedBox(height: 18.0),

                  // Section 2: Time & Shift Filter
                  const Text('2. TIME RANGE & SHIFT FILTER', style: TextStyle(color: Color(0xFF06B6D4), fontSize: 11.5, fontWeight: FontWeight.bold, letterSpacing: 0.5)),
                  const SizedBox(height: 8.0),
                  Container(
                    padding: const EdgeInsets.all(12.0),
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.02),
                      borderRadius: BorderRadius.circular(8.0),
                      border: Border.all(color: Colors.white.withOpacity(0.06)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: DropdownButtonFormField<String>(
                                value: exportTime,
                                dropdownColor: const Color(0xFF1A1F36),
                                style: const TextStyle(color: Colors.white, fontSize: 12.5),
                                decoration: InputDecoration(
                                  labelText: 'Time Period',
                                  labelStyle: const TextStyle(color: Color(0xFF8E96A3), fontSize: 11.0),
                                  contentPadding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 8.0),
                                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(8.0), borderSide: BorderSide(color: Colors.white.withOpacity(0.1))),
                                ),
                                items: const [
                                  DropdownMenuItem(value: 'Overall', child: Text('Overall (All Time)')),
                                  DropdownMenuItem(value: 'Daily', child: Text('Daily (Today)')),
                                  DropdownMenuItem(value: 'Weekly', child: Text('Weekly (Last 7 Days)')),
                                  DropdownMenuItem(value: 'Monthly', child: Text('Monthly (Last 30 Days)')),
                                  DropdownMenuItem(value: 'Yearly', child: Text('Yearly (Current Year)')),
                                  DropdownMenuItem(value: 'Custom Range', child: Text('Custom Day-to-Day Range')),
                                ],
                                onChanged: (v) => setDialogState(() => exportTime = v!),
                              ),
                            ),
                            const SizedBox(width: 10.0),
                            Expanded(
                              child: DropdownButtonFormField<String>(
                                value: exportShift,
                                dropdownColor: const Color(0xFF1A1F36),
                                style: const TextStyle(color: Colors.white, fontSize: 12.5),
                                decoration: InputDecoration(
                                  labelText: 'Shift Filter',
                                  labelStyle: const TextStyle(color: Color(0xFF8E96A3), fontSize: 11.0),
                                  contentPadding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 8.0),
                                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(8.0), borderSide: BorderSide(color: Colors.white.withOpacity(0.1))),
                                ),
                                items: const [
                                  DropdownMenuItem(value: 'All Shifts', child: Text('All Shifts')),
                                  DropdownMenuItem(value: 'Morning', child: Text('Morning Shift')),
                                  DropdownMenuItem(value: 'Afternoon', child: Text('Afternoon Shift')),
                                ],
                                onChanged: (v) => setDialogState(() => exportShift = v!),
                              ),
                            ),
                          ],
                        ),
                        if (exportTime == 'Custom Range') ...[
                          const SizedBox(height: 10.0),
                          InkWell(
                            onTap: () async {
                              final initial = exportDateRange ??
                                  DateTimeRange(
                                    start: DateTime.now().subtract(const Duration(days: 7)),
                                    end: DateTime.now(),
                                  );
                              final picked = await showDateRangePicker(
                                context: context,
                                firstDate: DateTime(2020),
                                lastDate: DateTime(2035),
                                initialDateRange: initial,
                                builder: (context, child) => Theme(
                                  data: ThemeData.dark().copyWith(
                                    colorScheme: const ColorScheme.dark(
                                      primary: Color(0xFF10B981),
                                      onPrimary: Colors.white,
                                      surface: Color(0xFF344D6E),
                                      onSurface: Colors.white,
                                    ),
                                    dialogBackgroundColor: const Color(0xFF344D6E),
                                  ),
                                  child: child!,
                                ),
                              );
                              if (picked != null) {
                                setDialogState(() => exportDateRange = picked);
                              }
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 8.0),
                              decoration: BoxDecoration(
                                color: const Color(0xFF2C415E),
                                borderRadius: BorderRadius.circular(6.0),
                                border: Border.all(color: const Color(0xFF1E3A8A)),
                              ),
                              child: Row(
                                children: [
                                  const Icon(Icons.calendar_month, size: 16.0, color: Color(0xFF10B981)),
                                  const SizedBox(width: 8.0),
                                  Text(
                                    exportDateRange != null
                                        ? '${_formatDate(exportDateRange!.start)} to ${_formatDate(exportDateRange!.end)}'
                                        : 'Click to select Day-to-Day Date Range',
                                    style: const TextStyle(color: Colors.white, fontSize: 12.5),
                                  ),
                                  const Spacer(),
                                  const Text('Change', style: TextStyle(color: Color(0xFF06B6D4), fontSize: 11.0, fontWeight: FontWeight.bold)),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 18.0),

                  // Section 2.5: Report Section Selection
                  const Text('2.5 REPORT SECTIONS TO INCLUDE', style: TextStyle(color: Color(0xFF06B6D4), fontSize: 11.5, fontWeight: FontWeight.bold, letterSpacing: 0.5)),
                  const SizedBox(height: 8.0),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 4.0),
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.02),
                      borderRadius: BorderRadius.circular(8.0),
                      border: Border.all(color: Colors.white.withOpacity(0.06)),
                    ),
                    child: Column(
                      children: [
                        CheckboxListTile(
                          title: const Text('Key Executive KPIs & Yield Summary', style: TextStyle(color: Colors.white, fontSize: 12.0)),
                          value: incKpis,
                          activeColor: const Color(0xFF0284C7),
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          onChanged: (v) => setDialogState(() => incKpis = v ?? true),
                        ),
                        CheckboxListTile(
                          title: const Text('Tested Caliber Volume Breakdown', style: TextStyle(color: Colors.white, fontSize: 12.0)),
                          value: incVolume,
                          activeColor: const Color(0xFF0284C7),
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          onChanged: (v) => setDialogState(() => incVolume = v ?? true),
                        ),
                        CheckboxListTile(
                          title: const Text('Visual Performance Charts (Donut, SPC, Velocity, Box Plot)', style: TextStyle(color: Colors.white, fontSize: 12.0)),
                          value: incCharts,
                          activeColor: const Color(0xFF0284C7),
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          onChanged: (v) => setDialogState(() => incCharts = v ?? true),
                        ),
                        CheckboxListTile(
                          title: const Text('Detailed Test Evaluations & Record Tables', style: TextStyle(color: Colors.white, fontSize: 12.0)),
                          value: incEvaluations,
                          activeColor: const Color(0xFF0284C7),
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          onChanged: (v) => setDialogState(() => incEvaluations = v ?? true),
                        ),
                        CheckboxListTile(
                          title: const Text('Parameters Trend & Specifications Analysis (Embedded Charts)', style: TextStyle(color: Colors.white, fontSize: 12.0)),
                          value: incParameterTrends,
                          activeColor: const Color(0xFF0284C7),
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          onChanged: (v) => setDialogState(() => incParameterTrends = v ?? true),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 18.0),

                  // Section 3: File Format
                  const Text('3. EXPORT FILE FORMAT', style: TextStyle(color: Color(0xFF06B6D4), fontSize: 11.5, fontWeight: FontWeight.bold, letterSpacing: 0.5)),
                  const SizedBox(height: 8.0),
                  Row(
                    children: [
                      Expanded(
                        child: _buildExportFormatTile(
                          icon: Icons.description_outlined,
                          title: 'Word (.doc)',
                          subtitle: 'Formatted Doc',
                          format: 'doc',
                          selectedFormat: exportFormat,
                          onSelect: (f) => setDialogState(() => exportFormat = f),
                        ),
                      ),
                      const SizedBox(width: 8.0),
                      Expanded(
                        child: _buildExportFormatTile(
                          icon: Icons.table_chart_outlined,
                          title: 'Excel (.csv)',
                          subtitle: 'Spreadsheet',
                          format: 'excel',
                          selectedFormat: exportFormat,
                          onSelect: (f) => setDialogState(() => exportFormat = f),
                        ),
                      ),
                      const SizedBox(width: 8.0),
                      Expanded(
                        child: _buildExportFormatTile(
                          icon: Icons.picture_as_pdf_outlined,
                          title: 'PDF (.pdf)',
                          subtitle: 'Print / PDF Preview',
                          format: 'pdf',
                          selectedFormat: exportFormat,
                          onSelect: (f) => setDialogState(() => exportFormat = f),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel', style: TextStyle(color: Color(0xFF8E96A3))),
            ),
            ElevatedButton.icon(
              onPressed: () {
                Navigator.pop(ctx);
                _exportDashboardWithScope(
                  records: recordsToExport,
                  scope: exportScope,
                  timePeriod: exportTime,
                  customRange: exportDateRange,
                  shift: exportShift,
                  format: exportFormat,
                  selectedTest: targetTest,
                  selectedCaliber: exportScope == 'Lot'
                      ? targetLotCaliber
                      : (exportScope == 'TestType' ? targetTestCaliber : targetCaliber),
                  selectedLot: targetLot,
                  incKpis: incKpis,
                  incVolume: incVolume,
                  incCharts: incCharts,
                  incEvaluations: incEvaluations,
                  incParameterTrends: incParameterTrends,
                );
              },
              icon: Icon(
                exportFormat == 'doc'
                    ? Icons.description
                    : exportFormat == 'excel'
                        ? Icons.table_chart
                        : Icons.print,
                size: 16.0,
              ),
              label: Text(
                exportFormat == 'doc'
                    ? 'Export to Word (.doc)'
                    : exportFormat == 'excel'
                        ? 'Export to Excel (.csv)'
                        : 'Generate PDF Report',
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: exportFormat == 'doc'
                    ? const Color(0xFF2563EB)
                    : exportFormat == 'excel'
                        ? const Color(0xFF059669)
                        : const Color(0xFF10B981),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8.0)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildExportFormatTile({
    required IconData icon,
    required String title,
    required String subtitle,
    required String format,
    required String selectedFormat,
    required ValueChanged<String> onSelect,
  }) {
    final isSelected = format == selectedFormat;
    final color = format == 'pdf'
        ? const Color(0xFF10B981)
        : format == 'doc'
            ? const Color(0xFF3B82F6)
            : const Color(0xFF059669);

    return InkWell(
      onTap: () => onSelect(format),
      borderRadius: BorderRadius.circular(8.0),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 10.0),
        decoration: BoxDecoration(
          color: isSelected ? color.withOpacity(0.15) : Colors.white.withOpacity(0.02),
          borderRadius: BorderRadius.circular(8.0),
          border: Border.all(color: isSelected ? color : Colors.white.withOpacity(0.08), width: isSelected ? 1.5 : 1.0),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Icon(icon, color: isSelected ? color : const Color(0xFF8E96A3), size: 24.0),
            const SizedBox(height: 6.0),
            Text(
              title,
              style: TextStyle(
                color: isSelected ? Colors.white : const Color(0xFF8E96A3),
                fontSize: 12.0,
                fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
              ),
            ),
            const SizedBox(height: 2.0),
            Text(
              subtitle,
              style: TextStyle(
                color: isSelected ? color : const Color(0xFF64748B),
                fontSize: 10.0,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildExportScopeTile({
    required String title,
    required String subtitle,
    required String value,
    required String groupValue,
    required ValueChanged<String?> onChanged,
  }) {
    final isSelected = value == groupValue;
    return InkWell(
      onTap: () => onChanged(value),
      borderRadius: BorderRadius.circular(8.0),
      child: Container(
        padding: const EdgeInsets.all(12.0),
        decoration: BoxDecoration(
          color: isSelected ? const Color(0xFF10B981).withOpacity(0.1) : Colors.white.withOpacity(0.02),
          borderRadius: BorderRadius.circular(8.0),
          border: Border.all(color: isSelected ? const Color(0xFF10B981) : Colors.white.withOpacity(0.06)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Radio<String>(
              value: value,
              groupValue: groupValue,
              onChanged: onChanged,
              activeColor: const Color(0xFF10B981),
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            const SizedBox(width: 8.0),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: TextStyle(color: isSelected ? Colors.white : Colors.white70, fontSize: 13.0, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 3.0),
                  Text(subtitle, style: const TextStyle(color: Color(0xFF8E96A3), fontSize: 11.0)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _exportDashboardWithScope({
    required List<BallisticRecord> records,
    required String scope,
    String timePeriod = 'Overall',
    DateTimeRange? customRange,
    String shift = 'All Shifts',
    String format = 'pdf', // 'pdf' | 'doc' | 'excel'
    String? selectedTest,
    String? selectedCaliber,
    String? selectedLot,
    bool incKpis = true,
    bool incVolume = true,
    bool incCharts = true,
    bool incEvaluations = true,
    bool incParameterTrends = true,
  }) async {
    List<BallisticRecord> exportRecords = records;

    // 1. Shift Filter
    if (shift == 'Morning' || shift == 'Day Shift') {
      exportRecords = exportRecords.where((r) => r.shift.trim().toLowerCase() == 'morning' || r.shift.trim().toLowerCase() == 'day').toList();
    } else if (shift == 'Afternoon' || shift == 'Night Shift') {
      exportRecords = exportRecords.where((r) => r.shift.trim().toLowerCase() == 'afternoon' || r.shift.trim().toLowerCase() == 'night').toList();
    }

    // 2. Time Filter
    final now = DateTime.now();
    String timeLabel = 'All Time (Overall)';
    if (timePeriod == 'Daily') {
      timeLabel = 'Daily (${_formatDate(now)})';
      exportRecords = exportRecords.where((r) {
        final d = _resolveRecordDate(r);
        if (d == null) return false;
        return d.year == now.year && d.month == now.month && d.day == now.day;
      }).toList();
    } else if (timePeriod == 'Weekly') {
      timeLabel = 'Weekly (Last 7 Days)';
      exportRecords = exportRecords.where((r) {
        final d = _resolveRecordDate(r);
        if (d == null) return false;
        final diff = DateTime(now.year, now.month, now.day).difference(DateTime(d.year, d.month, d.day)).inDays;
        return diff >= 0 && diff <= 6;
      }).toList();
    } else if (timePeriod == 'Monthly') {
      timeLabel = 'Monthly (Last 30 Days)';
      exportRecords = exportRecords.where((r) {
        final d = _resolveRecordDate(r);
        if (d == null) return false;
        final diff = DateTime(now.year, now.month, now.day).difference(DateTime(d.year, d.month, d.day)).inDays;
        return diff >= 0 && diff <= 30;
      }).toList();
    } else if (timePeriod == 'Yearly') {
      timeLabel = 'Yearly (${now.year})';
      exportRecords = exportRecords.where((r) {
        final d = _resolveRecordDate(r);
        if (d == null) return false;
        return d.year == now.year;
      }).toList();
    } else if (timePeriod == 'Custom Range' && customRange != null) {
      final start = DateTime(customRange.start.year, customRange.start.month, customRange.start.day);
      final end = DateTime(customRange.end.year, customRange.end.month, customRange.end.day, 23, 59, 59);
      timeLabel = '${_formatDate(start)} to ${_formatDate(end)}';
      exportRecords = exportRecords.where((r) {
        final d = _resolveRecordDate(r);
        if (d == null) return false;
        return (d.isAfter(start) || d.isAtSameMomentAs(start)) &&
               (d.isBefore(end) || d.isAtSameMomentAs(end));
      }).toList();
    }

    // 3. Scope Filter
    String reportTitle = '${widget.currentModule} Quality Dashboard Report';
    String scopeLabel = 'All Tests & All Calibers';

    if (scope == 'TestType' && selectedTest != null) {
      exportRecords = records.where((r) => r.testName == selectedTest).toList();
      if (selectedCaliber != null && selectedCaliber.isNotEmpty && selectedCaliber != 'All') {
        exportRecords = exportRecords.where((r) => r.caliber == selectedCaliber).toList();
      }
      reportTitle = selectedCaliber != null && selectedCaliber.isNotEmpty && selectedCaliber != 'All'
          ? '$selectedCaliber - $selectedTest Report'
          : '$selectedTest Report';
      scopeLabel = selectedCaliber != null && selectedCaliber.isNotEmpty && selectedCaliber != 'All'
          ? 'Individual Test: $selectedTest ($selectedCaliber)'
          : 'Individual Test: $selectedTest';
    } else if (scope == 'Caliber' && selectedCaliber != null) {
      exportRecords = records.where((r) => r.caliber == selectedCaliber).toList();
      reportTitle = '$selectedCaliber Performance Report';
      scopeLabel = 'Individual Caliber: $selectedCaliber';
    } else if (scope == 'Lot' && selectedLot != null) {
      exportRecords = widget.records.where((r) => r.lotNo.trim() == selectedLot.trim()).toList();
      if (selectedCaliber != null && selectedCaliber.isNotEmpty && selectedCaliber != 'All') {
        final filteredByCal = exportRecords.where((r) => r.caliber == selectedCaliber).toList();
        if (filteredByCal.isNotEmpty) {
          exportRecords = filteredByCal;
        }
      }
      reportTitle = 'Lot $selectedLot Acceptance Dossier';
      scopeLabel = 'Consolidated Lot: $selectedLot ${selectedCaliber != null && selectedCaliber.isNotEmpty ? "($selectedCaliber)" : ""} (${exportRecords.length} Tests)';
    } else if (scope == 'CaliberVolume') {
      final Map<String, int> counts = {};
      for (var r in exportRecords) {
        final normCal = ReportGenerator.normalizeCaliberGroup(r.caliber);
        counts[normCal] = (counts[normCal] ?? 0) + r.produced;
      }
      await _exportCaliberVolumeAlone(
        context,
        counts,
        records: exportRecords,
        formatOverride: format,
      );
      return;
    }

    final buffer = StringBuffer();

    // Summary calculations
    int totalRounds = 0;
    int totalDefects = 0;
    int passCount = 0;
    int rejectCount = 0;
    int retestCount = 0;
    final Map<String, int> caliberCounts = {};
    final Map<String, int> statusCounts = {
      'Approved': 0,
      'Pending Review': 0,
      'Rejected': 0,
      'Retest': 0,
      'Approved with condition': 0,
    };

    for (var r in exportRecords) {
      totalRounds += r.produced;
      totalDefects += r.defects;
      final normCal = ReportGenerator.normalizeCaliberGroup(r.caliber);
      caliberCounts[normCal] = (caliberCounts[normCal] ?? 0) + r.produced;
      statusCounts[r.status] = (statusCounts[r.status] ?? 0) + 1;

      if (r.status == 'Approved' || r.status == 'Approved with condition') {
        passCount++;
      } else if (r.status == 'Rejected') {
        rejectCount++;
      } else if (r.status == 'Retest') {
        retestCount++;
      }
    }

    final double yieldRate = totalRounds > 0
        ? (((totalRounds - totalDefects) / totalRounds) * 100.0)
        : 100.0;

    // Handle Excel (.csv) export immediately
    if (format == 'excel') {
      final csvContent = _buildDashboardCsvContent(
        title: reportTitle,
        scopeLabel: scopeLabel,
        timeLabel: timeLabel,
        shiftLabel: shift,
        records: exportRecords,
        totalRounds: totalRounds,
        totalDefects: totalDefects,
        yieldRate: yieldRate,
        passCount: passCount,
        rejectCount: rejectCount,
        retestCount: retestCount,
      );
      final filename = '${reportTitle.toLowerCase().replaceAll(RegExp(r'[^a-z0-9_]'), '_')}_${DateTime.now().millisecondsSinceEpoch}.csv';
      await ReportHelper.instance.downloadCsv(content: csvContent, filename: filename);
      return;
    }

    final donutSvg = SvgChartGenerator.generateStatusDonutSvg(statusCounts, yieldRate, width: 340, height: 210);
    final caliberVolumeSvg = SvgChartGenerator.generateCaliberVolumeSvg(caliberCounts, width: 440, height: 210);
    final trendLineSvg = SvgChartGenerator.generateTrendLineSvg(exportRecords, width: 800, height: 180);
    final velocityTrendSvg = SvgChartGenerator.generateVelocityTrendSvg(exportRecords, width: 800, height: 240);
    final spcChartSvg = SvgChartGenerator.generateSpcChartSvg(exportRecords, width: 800, height: 230);
    final boxPlotSvg = SvgChartGenerator.generateBoxPlotSvg(exportRecords, width: 800, height: 230);

    final bool includeEpvatChart = scope == 'All' || scope == 'Lot' || (scope == 'TestType' && selectedTest == 'EPVAT test') || (scope == 'Caliber' && exportRecords.any((r) => r.testName == 'EPVAT test'));
    final String epvatChartSvg = includeEpvatChart ? SvgChartGenerator.generateEpvatChartSvg(exportRecords, width: 800, height: 210) : '';

    final bool includeFnChart = scope == 'All' || scope == 'Lot' || (scope == 'TestType' && selectedTest == 'Function Test') || (scope == 'Caliber' && exportRecords.any((r) => r.testName == 'Function Test'));
    final String fnChartSvg = includeFnChart ? SvgChartGenerator.generateFunctionTestChartSvg(exportRecords, width: 800, height: 210) : '';

    buffer.writeln('''<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8">
  <title>$reportTitle</title>
  <style>
    body {
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif;
      color: #1e293b;
      padding: 30px 40px;
      margin: 0;
      background-color: #ffffff;
    }
    .header-table {
      width: 100%;
      border-collapse: collapse;
      margin-bottom: 20px;
      border-bottom: 3px solid #06b6d4;
      padding-bottom: 12px;
    }
    .header-table td {
      border: none !important;
      background: none !important;
      padding: 0 !important;
    }
    .title-section {
      text-align: center;
      margin-top: 10px;
      margin-bottom: 20px;
    }
    .title-section h2 {
      margin: 0;
      font-size: 19px;
      font-weight: 700;
      color: #0f172a;
      text-transform: uppercase;
      letter-spacing: 0.5px;
    }
    .title-line {
      height: 2px;
      width: 100%;
      background-color: #06b6d4;
      margin-top: 8px;
    }
    .summary-grid {
      display: flex;
      justify-content: space-between;
      gap: 12px;
      margin-bottom: 22px;
      flex-wrap: wrap;
    }
    .summary-card {
      flex: 1;
      min-width: 110px;
      background-color: #f8fafc;
      border: 1px solid #e2e8f0;
      border-radius: 8px;
      padding: 10px 14px;
      text-align: center;
    }
    .summary-card .label {
      font-size: 9.5px;
      font-weight: 700;
      color: #64748b;
      text-transform: uppercase;
      letter-spacing: 0.5px;
    }
    .summary-card .val {
      font-size: 17px;
      font-weight: 700;
      color: #0f172a;
      margin-top: 4px;
    }
    .section-title {
      font-size: 12.5px;
      font-weight: 700;
      color: #0f172a;
      border-bottom: 2px solid #cbd5e1;
      padding-bottom: 5px;
      margin-top: 24px;
      margin-bottom: 14px;
      text-transform: uppercase;
      letter-spacing: 0.5px;
    }
    .charts-grid {
      display: flex;
      gap: 16px;
      margin-bottom: 22px;
      flex-wrap: wrap;
    }
    .chart-box {
      flex: 1;
      min-width: 320px;
      background: #ffffff;
      border: 1px solid #e2e8f0;
      border-radius: 8px;
      padding: 12px;
      box-sizing: border-box;
    }
    .chart-box h4 {
      margin: 0 0 10px 0;
      font-size: 11px;
      font-weight: 700;
      color: #334155;
      text-transform: uppercase;
    }
    table.data-table {
      width: 100%;
      table-layout: fixed;
      border-collapse: collapse;
      font-size: 10.5px;
      margin-top: 10px;
      margin-bottom: 18px;
      word-wrap: break-word;
      overflow-wrap: break-word;
    }
    table.data-table th {
      background-color: #f1f5f9;
      color: #334155;
      font-weight: 600;
      text-align: left;
      padding: 6px 8px;
      border: 1px solid #cbd5e1;
      text-transform: uppercase;
      font-size: 9.5px;
      letter-spacing: 0.3px;
    }
    table.data-table td {
      padding: 6px 8px;
      border: 1px solid #e2e8f0;
      color: #334155;
      vertical-align: middle;
    }
    table.data-table tr:nth-child(even) {
      background-color: #f8fafc;
    }
    .badge {
      display: inline-block;
      padding: 2px 7px;
      border-radius: 4px;
      font-size: 9px;
      font-weight: 700;
      text-transform: uppercase;
    }
    .badge-approved { background-color: #dcfce7; color: #15803d; }
    .badge-rejected { background-color: #fee2e2; color: #b91c1c; }
    .badge-retest { background-color: #fef3c7; color: #b45309; }
    .badge-pending-review { background-color: #e0e7ff; color: #4338ca; }
    .badge-approved-with-condition { background-color: #cffafe; color: #0e7490; }
    .page-break { page-break-after: always; }
    @media print {
      @page { margin: 10mm; }
      body { padding: 0; }
      .no-print { display: none; }
    }
  </style>
</head>
<body>
  <!-- Header -->
  <table class="header-table">
    <tr>
      <td style="width: 70%; text-align: left; vertical-align: middle;">
        <div style="font-size: 16px; font-weight: bold; color: #0f172a; font-family: Arial, sans-serif;">Oman Munition Production Company</div>
        <div style="font-size: 12px; font-weight: bold; color: #475569; margin-top: 2px;">QC And Engineering Department</div>
        <div style="font-size: 11px; color: #64748b; margin-top: 1px;">Ballistic Lab Section</div>
        <div style="font-size: 11px; font-style: italic; color: #64748b; margin-top: 1px;">Quality Dashboard Export: ${widget.currentModule}</div>
      </td>
      <td style="width: 30%; text-align: right; vertical-align: middle;">
        <div style="display: inline-block; background: #f0fdf4; border: 1px solid #86efac; border-radius: 6px; padding: 6px 12px; text-align: right;">
          <div style="font-size: 9.5px; font-weight: bold; color: #166534; text-transform: uppercase;">Export Scope</div>
          <div style="font-size: 11.5px; font-weight: bold; color: #15803d;">$scopeLabel</div>
        </div>
      </td>
    </tr>
  </table>

  <div class="title-section">
    <h2>$reportTitle</h2>
    <div style="font-size: 11px; color: #06b6d4; margin-top: 4px; font-weight: bold;">
      Scope: [$scopeLabel] | Period: [$timeLabel] | Shift: [$shift] | Records: [${exportRecords.length}]
    </div>
    <div class="title-line"></div>
  </div>

  ${incKpis ? '''<!-- Executive KPIs -->
  <div class="summary-grid">
    <div class="summary-card">
      <div class="label">Total Rounds Tested</div>
      <div class="val">$totalRounds</div>
    </div>
    <div class="summary-card">
      <div class="label">Defects Found</div>
      <div class="val" style="color: ${totalDefects > 0 ? '#ef4444' : '#10b981'};">$totalDefects</div>
    </div>
    <div class="summary-card">
      <div class="label">Conforming Tests</div>
      <div class="val" style="color: #10b981;">$passCount</div>
    </div>
    <div class="summary-card">
      <div class="label">Retest Required</div>
      <div class="val" style="color: #f59e0b;">$retestCount</div>
    </div>
    <div class="summary-card">
      <div class="label">Rejected Tests</div>
      <div class="val" style="color: #ef4444;">$rejectCount</div>
    </div>
    <div class="summary-card">
      <div class="label">Overall Yield Rate</div>
      <div class="val" style="color: #6366f1;">${yieldRate.toStringAsFixed(2)}%</div>
    </div>
  </div>''' : ''}

  ${(incCharts || incVolume) ? '''<!-- Visual Charts Section -->
  <h3 class="section-title">Visual Performance & Analytics Charts</h3>
  <div class="charts-grid">
    ${incCharts ? '''<div class="chart-box">
      <h4>Quality Status & Yield Distribution</h4>
      $donutSvg
    </div>''' : ''}
    ${incVolume ? '''<div class="chart-box">
      <h4>Tested Caliber Volume Breakdown</h4>
      $caliberVolumeSvg
    </div>''' : ''}
  </div>

  ${incCharts ? '''<div class="chart-box" style="margin-bottom: 22px;">
    <h4>Chronological Yield Rate Trend Line</h4>
    $trendLineSvg
  </div>

  <div class="chart-box" style="margin-bottom: 22px;">
    <h4>Muzzle Velocity Trend Across Tests (m/s) — Test 1, Test 2, Test 3...</h4>
    $velocityTrendSvg
  </div>

  <div class="chart-box" style="margin-bottom: 22px;">
    <h4>Statistical Process Control (SPC) Chart (UCL / CL / LCL Analysis)</h4>
    $spcChartSvg
  </div>

  <div class="chart-box" style="margin-bottom: 22px;">
    <h4>Box & Whisker Distribution Analysis Chart (Min, Q1, Median, Q3, Max)</h4>
    $boxPlotSvg
  </div>''' : ''}''' : ''}
''');

    if (incCharts && includeEpvatChart && epvatChartSvg.isNotEmpty) {
      buffer.writeln('''
  <div class="chart-box" style="margin-bottom: 22px;">
    <h4>EPVAT Ballistic Parameters (Chamber P1, Port P2, Velocity)</h4>
    $epvatChartSvg
  </div>
''');
    }

    if (incCharts && includeFnChart && fnChartSvg.isNotEmpty) {
      buffer.writeln('''
  <div class="chart-box" style="margin-bottom: 22px;">
    <h4>Function Test Defect Breakdown (4 Severity Levels)</h4>
    $fnChartSvg
  </div>
''');
    }

    // Grouping by Caliber and Test Type (normalizing M80 and SS109 variants)
    final Map<String, List<BallisticRecord>> groups = {};
    for (var r in exportRecords) {
      final normCal = ReportGenerator.normalizeCaliberGroup(r.caliber);
      final key = '$normCal - ${r.testName}';
      groups.putIfAbsent(key, () => []).add(r);
    }

    final sortedKeys = groups.keys.toList()..sort();

    if (incEvaluations || incParameterTrends) {
      buffer.writeln('<h3 class="section-title">Detailed Evaluations By Test & Caliber</h3>');
    }

    for (int i = 0; i < sortedKeys.length; i++) {
      final keyName = sortedKeys[i];
      final list = groups[keyName]!;
      final parts = keyName.split(' - ');
      final caliberName = parts[0];
      final testTypeName = parts.length > 1 ? parts[1] : 'Unknown Test';

      int grpRounds = 0;
      int grpDefects = 0;
      final Map<String, int> grpStatusCounts = {
        'Approved': 0,
        'Pending Review': 0,
        'Rejected': 0,
        'Retest': 0,
        'Approved with condition': 0,
      };

      for (var r in list) {
        grpRounds += r.produced;
        grpDefects += r.defects;
        grpStatusCounts[r.status] = (grpStatusCounts[r.status] ?? 0) + 1;
      }

      final double grpYield = grpRounds > 0 ? (((grpRounds - grpDefects) / grpRounds) * 100.0) : 100.0;
      final totalGrpStatus = grpStatusCounts.values.fold<int>(0, (sum, val) => sum + val);
      final approvedPct = totalGrpStatus > 0 ? (grpStatusCounts['Approved']! / totalGrpStatus) * 100 : 0.0;
      final retestPct = totalGrpStatus > 0 ? (grpStatusCounts['Retest']! / totalGrpStatus) * 100 : 0.0;
      final rejectedPct = totalGrpStatus > 0 ? (grpStatusCounts['Rejected']! / totalGrpStatus) * 100 : 0.0;
      final condPct = totalGrpStatus > 0 ? (grpStatusCounts['Approved with condition']! / totalGrpStatus) * 100 : 0.0;

      final statusGraphRow = StringBuffer();
      if (approvedPct > 0) {
        statusGraphRow.write('<td style="width: ${approvedPct.toStringAsFixed(1)}%; background-color: #10b981; color: white; text-align: center; font-size: 10px; font-weight: bold; height: 22px;">Approved (${approvedPct.toStringAsFixed(0)}%)</td>');
      }
      if (condPct > 0) {
        statusGraphRow.write('<td style="width: ${condPct.toStringAsFixed(1)}%; background-color: #06b6d4; color: white; text-align: center; font-size: 10px; font-weight: bold; height: 22px;">Cond. (${condPct.toStringAsFixed(0)}%)</td>');
      }
      if (retestPct > 0) {
        statusGraphRow.write('<td style="width: ${retestPct.toStringAsFixed(1)}%; background-color: #f59e0b; color: white; text-align: center; font-size: 10px; font-weight: bold; height: 22px;">Retest (${retestPct.toStringAsFixed(0)}%)</td>');
      }
      if (rejectedPct > 0) {
        statusGraphRow.write('<td style="width: ${rejectedPct.toStringAsFixed(1)}%; background-color: #ef4444; color: white; text-align: center; font-size: 10px; font-weight: bold; height: 22px;">Rejected (${rejectedPct.toStringAsFixed(0)}%)</td>');
      }

      if (incEvaluations || incParameterTrends) {
        buffer.writeln('''
  <div style="margin-top: 24px; padding: 16px; border: 1px solid #e2e8f0; border-radius: 8px; background: #ffffff;">
    <div style="display: flex; justify-content: space-between; align-items: center; margin-bottom: 12px;">
      <div>
        <span style="font-size: 15px; font-weight: bold; color: #0f172a;">$caliberName &nbsp;—&nbsp; <span style="color: #6366f1;">$testTypeName</span></span>
      </div>
      <div style="font-size: 12px; color: #64748b;">
        Tested: <strong>$grpRounds rounds</strong> &nbsp;|&nbsp; Defects: <strong>$grpDefects</strong> &nbsp;|&nbsp; Yield: <strong style="color: #10b981;">${grpYield.toStringAsFixed(1)}%</strong>
      </div>
    </div>

    <!-- Status Bar -->
    <table style="width: 100%; height: 22px; border-collapse: collapse; border: 1px solid #cbd5e1; border-radius: 4px; overflow: hidden; margin-bottom: 14px;">
      <tr>
        ${statusGraphRow.toString()}
      </tr>
    </table>
''');

        if (incEvaluations) {
          buffer.writeln('''
    <!-- Submitted Records Table -->
    <table class="data-table">
      <colgroup>
        <col style="width: 14%;">
        <col style="width: 13%;">
        <col style="width: 8%;">
        <col style="width: 13%;">
        <col style="width: 7%;">
        <col style="width: 33%;">
        <col style="width: 12%;">
      </colgroup>
      <thead>
        <tr>
          <th>Timestamp</th>
          <th>Inspectors</th>
          <th>Shift</th>
          <th>Lot No / Hopper</th>
          <th>Qty</th>
          <th>Results</th>
          <th>Quality Status</th>
        </tr>
      </thead>
      <tbody>
''');

          for (var r in list) {
            final statusClass = r.status.toLowerCase().replaceAll(' ', '-');
            buffer.writeln('''
        <tr>
          <td>${r.testTime.trim().isNotEmpty ? r.testTime.trim() : r.timestamp}</td>
          <td>${r.operators}</td>
          <td>${r.shift}</td>
          <td>${r.lotNo}</td>
          <td>${r.produced}</td>
          <td>${ReportGenerator.getRecordResultsSummaryHtml(r)}</td>
          <td><span class="badge badge-$statusClass">${r.status.toUpperCase()}</span></td>
        </tr>
''');
          }

          buffer.writeln('''
      </tbody>
    </table>
''');
        }

        // Parameter Trend Analysis section (EPVAT, Function Test, Waterproof, etc.)
        if (incParameterTrends) {
          buffer.writeln(_buildParameterTrendAnalysisHtml(testTypeName, caliberName, list));
        }

        buffer.writeln('  </div>');
      }
    }

    buffer.writeln('''
</body>
</html>
''');

    if (format == 'doc') {
      final filename = '${reportTitle.toLowerCase().replaceAll(RegExp(r'[^a-z0-9_]'), '_')}_${DateTime.now().millisecondsSinceEpoch}.doc';
      await ReportHelper.instance.downloadDoc(content: buffer.toString(), filename: filename);
    } else {
      await ReportHelper.instance.printHtml(htmlContent: buffer.toString());
    }
  }

  void _showLotHopperComparisonDialog(
    BuildContext context,
    List<String> availableLots,
    List<BallisticRecord> records,
  ) {
    if (availableLots.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No lots or hoppers recorded to compare.'),
          backgroundColor: Color(0xFFF59E0B),
        ),
      );
      return;
    }

    final Set<String> selectedLots = {};
    if (availableLots.length >= 2) {
      selectedLots.add(availableLots[0]);
      selectedLots.add(availableLots[1]);
    } else {
      selectedLots.addAll(availableLots);
    }

    String lotSearch = '';

    showDialog(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => StatefulBuilder(
        builder: (dialogCtx, setStateDialog) {
          final isDaily = widget.currentModule == 'Daily Test' || widget.currentModule == 'Daily Test Report';
          final entityLabel = isDaily ? 'Hopper' : 'Lot';

          final displayedLots = availableLots.where((l) {
            if (lotSearch.isEmpty) return true;
            return l.toLowerCase().contains(lotSearch.toLowerCase());
          }).toList();

          // Build comparison metrics for each selected lot
          final List<Map<String, dynamic>> compData = [];
          for (final lot in selectedLots) {
            final lotRecs = records.where((r) =>
              r.lotNo.trim() == lot ||
              r.hopperNo.trim() == lot ||
              r.primerLot.trim() == lot ||
              r.propellantLot.trim() == lot
            ).toList();

            final totalRounds = lotRecs.fold<int>(0, (s, r) => s + r.produced);
            final totalDefects = lotRecs.fold<int>(0, (s, r) => s + r.defects);
            final yieldRate = totalRounds > 0 ? (((totalRounds - totalDefects) / totalRounds) * 100.0) : 100.0;
            final cal = lotRecs.isNotEmpty ? lotRecs.first.caliber : 'N/A';
            final hasReject = lotRecs.any((r) => r.status.toLowerCase().contains('reject') || r.status.toLowerCase() == 'fail');
            final status = hasReject ? 'Rejected' : (lotRecs.isEmpty ? 'Pending' : 'Approved');

            BallisticRecord? findTest(String kw) {
              for (final r in lotRecs) {
                if (r.testName.toLowerCase().contains(kw.toLowerCase())) return r;
              }
              return null;
            }

            final wp = findTest('waterproof');
            final ext = findTest('extraction');
            final acc = findTest('accuracy');
            final epv = findTest('epvat');
            final func = findTest('function');
            final rs = findTest('stress');
            final term = findTest('terminal');
            final primer = findTest('primer');

            compData.add({
              'lot': lot,
              'caliber': cal,
              'rounds': '$totalRounds rounds',
              'defects': '$totalDefects defects',
              'yield': '${yieldRate.toStringAsFixed(1)}%',
              'status': status,
              'testsCount': '${lotRecs.length} tests',
              'wp': wp != null ? 'Mouth: S${wp.mouthSlow}/F${wp.mouthFast} | Primer: S${wp.primerSlow}/F${wp.primerFast}' : '-',
              'ext': ext != null ? (ext.accMinX.isNotEmpty ? '${ext.accMinX} N' : (ext.accMeanX.isNotEmpty ? '${ext.accMeanX} N' : '-')) : '-',
              'accRadius': acc != null && acc.accMeanRadius.isNotEmpty ? '${acc.accMeanRadius} mm' : '-',
              'accSD': acc != null && (acc.accSDX.isNotEmpty || acc.accSDY.isNotEmpty) ? 'X: ${acc.accSDX} / Y: ${acc.accSDY}' : '-',
              'accVel': acc != null && acc.velMean.isNotEmpty ? '${acc.velMean} m/s' : (epv != null && epv.velMean.isNotEmpty ? '${epv.velMean} m/s' : '-'),
              'epvP1': epv != null && epv.epvatPressureRounds.isNotEmpty ? '${epv.epvatPressureRounds} bar' : '-',
              'func': func != null ? 'L1: ${func.functionLevel1} | L2: ${func.functionLevel2} | L3: ${func.functionLevel3}' : '-',
              'rs': rs != null ? 'Neck: ${rs.neckSlow + rs.neckFast} | Total: ${rs.neckSlow + rs.neckFast + rs.shoulderSlow + rs.shoulderFast + rs.bodySlow + rs.bodyFast + rs.headSlow + rs.headFast}' : '-',
              'term': term != null && term.terminalHoleDiameter.isNotEmpty ? '${term.terminalHoleDiameter} mm' : '-',
              'primer': primer != null && primer.primerHbar.isNotEmpty ? 'H̄: ${primer.primerHbar} cm' : '-',
            });
          }

          final List<Map<String, String>> metricsList = [
            {'key': 'caliber', 'name': 'Caliber Specification'},
            {'key': 'rounds', 'name': 'Total Rounds Tested'},
            {'key': 'yield', 'name': 'Yield Rate (%)'},
            {'key': 'status', 'name': 'Overall Compliance Status'},
            {'key': 'testsCount', 'name': 'Tests Performed Count'},
            {'key': 'wp', 'name': 'Waterproof Test (Leaks)'},
            {'key': 'ext', 'name': 'Bullet Extraction Force'},
            {'key': 'accRadius', 'name': 'Accuracy (Mean Radius)'},
            {'key': 'accSD', 'name': 'Accuracy Dispersion (SD X/Y)'},
            {'key': 'accVel', 'name': 'Mean Velocity (m/s)'},
            {'key': 'epvP1', 'name': 'EPVAT Chamber Pressure'},
            {'key': 'func', 'name': 'Function Test Defects'},
            {'key': 'rs', 'name': 'Residual Stress Splits'},
            {'key': 'term', 'name': 'Terminal Effect Hole'},
            {'key': 'primer', 'name': 'Primer Sensitivity (Mean H̄)'},
          ];

          Future<void> exportComparisonCsv() async {
            if (compData.length < 2) return;
            final buf = StringBuffer();
            buf.write('Evaluation Parameter');
            for (final d in compData) {
              buf.write(',"${d['lot']}"');
            }
            buf.writeln('');
            for (final m in metricsList) {
              buf.write('"${m['name']}"');
              for (final d in compData) {
                final v = d[m['key']]?.toString() ?? '-';
                buf.write(',"${v.replaceAll('"', '""')}"');
              }
              buf.writeln('');
            }
            final fname = 'ompc_${entityLabel.toLowerCase()}_comparison_${DateTime.now().millisecondsSinceEpoch}.csv';
            await ReportHelper.instance.downloadCsv(content: buf.toString(), filename: fname);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('Downloaded comparison CSV: $fname'), backgroundColor: const Color(0xFF10B981)),
            );
          }

          Future<void> exportComparisonPdf() async {
            if (compData.length < 2) return;
            final buf = StringBuffer();
            buf.writeln('''<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8">
  <title>OMPC Ballistic AeroData - $entityLabel Comparison Matrix</title>
  <style>
    body { font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; color: #0f172a; padding: 24px 36px; background: #ffffff; }
    h1 { color: #0c2a4d; text-transform: uppercase; margin-bottom: 4px; font-size: 20px; }
    p { color: #64748b; font-size: 13px; margin-top: 0; margin-bottom: 16px; }
    table { width: 100%; border-collapse: collapse; font-size: 12px; margin-top: 10px; }
    th { background: #1e3a8a; color: #ffffff; padding: 10px 12px; border: 1px solid #1e3a8a; text-align: left; }
    td { padding: 8px 12px; border: 1px solid #cbd5e1; }
    tr:nth-child(even) td { background-color: #f8fafc; }
    .metric-name { font-weight: bold; color: #0284c7; width: 220px; }
    @media print { .no-print { display: none !important; } }
  </style>
</head>
<body>
  <div class="no-print" style="margin-bottom: 16px;">
    <button onclick="window.print()" style="padding: 8px 16px; background: #0284c7; color: white; border: none; border-radius: 6px; font-weight: bold; cursor: pointer;">🖨️ Print / Save as PDF</button>
  </div>
  <h1>OMPC Ballistic AeroData — $entityLabel Comparison Matrix</h1>
  <p>Side-by-side ballistic test comparison for ${compData.map((d) => d['lot']).join(', ')} • Generated ${DateFormat('yyyy-MM-dd HH:mm').format(DateTime.now())}</p>
  <table>
    <thead>
      <tr>
        <th>Test / Inspection Metric</th>''');
            for (final d in compData) {
              buf.writeln('<th>${d['lot']} (${d['caliber']})</th>');
            }
            buf.writeln('''
      </tr>
    </thead>
    <tbody>''');
            for (final m in metricsList) {
              buf.writeln('<tr><td class="metric-name">${m['name']}</td>');
              for (final d in compData) {
                final v = d[m['key']]?.toString() ?? '-';
                buf.writeln('<td>$v</td>');
              }
              buf.writeln('</tr>');
            }
            buf.writeln('''
    </tbody>
  </table>
</body>
</html>''');
            await ReportHelper.instance.printHtml(htmlContent: buf.toString());
          }

          return Dialog(
            backgroundColor: const Color(0xFF1E293B),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16.0)),
            insetPadding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 24.0),
            child: Container(
              width: 1100,
              height: 720,
              padding: const EdgeInsets.all(22.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Dialog Header
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(8.0),
                            decoration: BoxDecoration(
                              color: const Color(0xFF0284C7).withOpacity(0.18),
                              borderRadius: BorderRadius.circular(8.0),
                            ),
                            child: const Icon(Icons.compare_arrows_rounded, color: Color(0xFF38BDF8), size: 24.0),
                          ),
                          const SizedBox(width: 12.0),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Compare ${isDaily ? "Hoppers" : "Lots"} Side-by-Side',
                                style: const TextStyle(fontSize: 19.0, fontWeight: FontWeight.bold, color: Colors.white),
                              ),
                              const SizedBox(height: 2.0),
                              Text(
                                'Select 2 or more $entityLabel to benchmark ballistic metrics across all performed tests',
                                style: const TextStyle(fontSize: 12.0, color: Color(0xFF94A3B8)),
                              ),
                            ],
                          ),
                        ],
                      ),
                      Row(
                        children: [
                          OutlinedButton.icon(
                            onPressed: selectedLots.length >= 2 ? exportComparisonCsv : null,
                            icon: const Icon(Icons.table_chart, size: 15),
                            label: const Text('Export CSV'),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: const Color(0xFF10B981),
                              side: BorderSide(color: selectedLots.length >= 2 ? const Color(0xFF10B981) : Colors.grey),
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                            ),
                          ),
                          const SizedBox(width: 8),
                          ElevatedButton.icon(
                            onPressed: selectedLots.length >= 2 ? exportComparisonPdf : null,
                            icon: const Icon(Icons.print, size: 15),
                            label: const Text('Print / PDF'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF0284C7),
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                            ),
                          ),
                          const SizedBox(width: 8),
                          IconButton(
                            onPressed: () => Navigator.pop(dialogCtx),
                            icon: const Icon(Icons.close, color: Colors.white70),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 16.0),

                  // Selection & Filter Bar
                  Container(
                    padding: const EdgeInsets.all(12.0),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0F172A),
                      borderRadius: BorderRadius.circular(10.0),
                      border: Border.all(color: const Color(0xFF334155)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              flex: 2,
                              child: TextField(
                                style: const TextStyle(color: Colors.white, fontSize: 13.0),
                                decoration: InputDecoration(
                                  hintText: 'Search $entityLabel identifier...',
                                  hintStyle: const TextStyle(color: Color(0xFF64748b), fontSize: 13.0),
                                  prefixIcon: const Icon(Icons.search, size: 18, color: Color(0xFF94A3B8)),
                                  filled: true,
                                  fillColor: const Color(0xFF1E293B),
                                  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                  isDense: true,
                                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
                                ),
                                onChanged: (v) => setStateDialog(() => lotSearch = v.trim()),
                              ),
                            ),
                            const SizedBox(width: 12),
                            TextButton.icon(
                              onPressed: () => setStateDialog(() => selectedLots.addAll(availableLots)),
                              icon: const Icon(Icons.select_all, size: 16),
                              label: const Text('Select All'),
                              style: TextButton.styleFrom(foregroundColor: const Color(0xFF38BDF8)),
                            ),
                            TextButton.icon(
                              onPressed: () => setStateDialog(() => selectedLots.clear()),
                              icon: const Icon(Icons.clear_all, size: 16),
                              label: const Text('Clear'),
                              style: TextButton.styleFrom(foregroundColor: const Color(0xFF94A3B8)),
                            ),
                            const Spacer(),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                              decoration: BoxDecoration(
                                color: selectedLots.length >= 2 ? const Color(0xFF0284C7).withOpacity(0.2) : const Color(0xFFEF4444).withOpacity(0.18),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: selectedLots.length >= 2 ? const Color(0xFF38BDF8) : const Color(0xFFEF4444)),
                              ),
                              child: Text(
                                '${selectedLots.length} Selected ${selectedLots.length < 2 ? "(Min 2 required)" : ""}',
                                style: TextStyle(
                                  color: selectedLots.length >= 2 ? const Color(0xFF38BDF8) : const Color(0xFFFCA5A5),
                                  fontWeight: FontWeight.bold,
                                  fontSize: 11.5,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10.0),
                        // Lot Chips Bar
                        SizedBox(
                          height: 38,
                          child: ListView.builder(
                            scrollDirection: Axis.horizontal,
                            itemCount: displayedLots.length,
                            itemBuilder: (c, idx) {
                              final l = displayedLots[idx];
                              final isSel = selectedLots.contains(l);
                              return Padding(
                                padding: const EdgeInsets.only(right: 6.0),
                                child: FilterChip(
                                  label: Text(l, style: TextStyle(color: isSel ? Colors.white : const Color(0xFF94A3B8), fontSize: 11.5, fontWeight: isSel ? FontWeight.bold : FontWeight.normal)),
                                  selected: isSel,
                                  onSelected: (val) {
                                    setStateDialog(() {
                                      if (val) {
                                        selectedLots.add(l);
                                      } else {
                                        selectedLots.remove(l);
                                      }
                                    });
                                  },
                                  backgroundColor: const Color(0xFF1E293B),
                                  selectedColor: const Color(0xFF0284C7),
                                  checkmarkColor: Colors.white,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(6),
                                    side: BorderSide(color: isSel ? const Color(0xFF38BDF8) : const Color(0xFF334155)),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14.0),

                  // Comparison Area
                  Expanded(
                    child: selectedLots.length < 2
                        ? Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.touch_app_outlined, size: 48, color: Color(0xFF64748B)),
                                const SizedBox(height: 12),
                                Text(
                                  'Please select at least 2 $entityLabel to display side-by-side comparison matrix.',
                                  style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 14),
                                ),
                              ],
                            ),
                          )
                        : Container(
                            decoration: BoxDecoration(
                              color: const Color(0xFF0F172A),
                              borderRadius: BorderRadius.circular(10.0),
                              border: Border.all(color: const Color(0xFF334155)),
                            ),
                            child: SingleChildScrollView(
                              scrollDirection: Axis.vertical,
                              child: SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                child: DataTable(
                                  columnSpacing: 20.0,
                                  horizontalMargin: 16.0,
                                  headingRowHeight: 52.0,
                                  dataRowMinHeight: 40.0,
                                  dataRowMaxHeight: 54.0,
                                  headingRowColor: MaterialStateProperty.all(const Color(0xFF1E293B)),
                                  columns: [
                                    const DataColumn(
                                      label: Text(
                                        'EVALUATION PARAMETER',
                                        style: TextStyle(color: Color(0xFF38BDF8), fontWeight: FontWeight.bold, fontSize: 11.5),
                                      ),
                                    ),
                                    ...compData.map((d) {
                                      final isApproved = (d['status'] as String).toLowerCase().contains('approved');
                                      return DataColumn(
                                        label: Column(
                                          mainAxisAlignment: MainAxisAlignment.center,
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              d['lot'] as String,
                                              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12.5),
                                            ),
                                            Text(
                                              '${d['caliber']} • ${d['status']}',
                                              style: TextStyle(color: isApproved ? const Color(0xFF10B981) : const Color(0xFFEF4444), fontSize: 10.5),
                                            ),
                                          ],
                                        ),
                                      );
                                    }).toList(),
                                  ],
                                  rows: metricsList.map((m) {
                                    return DataRow(
                                      cells: [
                                        DataCell(
                                          Text(
                                            m['name']!,
                                            style: const TextStyle(color: Color(0xFFE2E8F0), fontWeight: FontWeight.w600, fontSize: 11.5),
                                          ),
                                        ),
                                        ...compData.map((d) {
                                          final val = d[m['key']]?.toString() ?? '-';
                                          return DataCell(
                                            Text(
                                              val,
                                              style: const TextStyle(color: Colors.white70, fontSize: 11.5, fontFamily: 'monospace'),
                                            ),
                                          );
                                        }).toList(),
                                      ],
                                    );
                                  }).toList(),
                                ),
                              ),
                            ),
                          ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _exportCaliberVolumeAlone(
    BuildContext context,
    Map<String, int> caliberCounts, {
    List<BallisticRecord>? records,
    String? formatOverride,
  }) async {
    String? choice = formatOverride;
    if (choice == null) {
      choice = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF1C3351),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14.0)),
          title: Row(
            children: const [
              Icon(Icons.bar_chart_rounded, color: Color(0xFF4D99DB), size: 24),
              SizedBox(width: 10),
              Text(
                'Export Caliber Volume Alone',
                style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold),
              ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: const [
              Text(
                'Export tested caliber volume breakdown and share percentages as a standalone report.',
                style: TextStyle(color: Color(0xFF94A3B8), fontSize: 13, height: 1.4),
              ),
              SizedBox(height: 16),
              Text(
                'Select export format:',
                style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel', style: TextStyle(color: Color(0xFF94A3B8))),
            ),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                side: const BorderSide(color: Color(0xFF059669)),
                foregroundColor: const Color(0xFF34D399),
              ),
              onPressed: () => Navigator.pop(ctx, 'csv'),
              icon: const Icon(Icons.table_chart, size: 16),
              label: const Text('Excel (.csv)'),
            ),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF4D99DB),
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(ctx, 'pdf'),
              icon: const Icon(Icons.print, size: 16),
              label: const Text('Print / PDF'),
            ),
          ],
        ),
      );
    }

    if (choice == null) return;

    final sourceRecords = (records != null && records.isNotEmpty) ? records : widget.records;

    // Aggregate pure totals per caliber specification only (Req 2 & Req 5)
    final Map<String, int> caliberTotals = {};
    if (sourceRecords.isNotEmpty) {
      for (final r in sourceRecords) {
        final cal = ReportGenerator.resolveCaliberVolumeName(r, widget.currentModule);
        final rounds = r.produced;
        caliberTotals[cal] = (caliberTotals[cal] ?? 0) + rounds;
      }
    } else {
      for (final entry in caliberCounts.entries) {
        final calName = entry.key.trim().isNotEmpty ? entry.key.trim() : 'Unspecified Caliber';
        caliberTotals[calName] = entry.value;
      }
    }

    // Sort calibers by total volume descending
    final sortedCalibers = caliberTotals.keys.toList()
      ..sort((a, b) => caliberTotals[b]!.compareTo(caliberTotals[a]!));

    final int grandTotalRounds = caliberTotals.values.fold<int>(0, (s, v) => s + v);

    if (choice == 'csv' || choice == 'excel') {
      final buffer = StringBuffer();
      buffer.writeln('Caliber Specification,Total Rounds / Units Tested,Percentage Share (%)');

      for (final cal in sortedCalibers) {
        final calSum = caliberTotals[cal]!;
        final share = grandTotalRounds > 0 ? ((calSum / grandTotalRounds) * 100.0).toStringAsFixed(1) : '0.0';
        final cleanCal = cal.replaceAll('"', '""');
        buffer.writeln('"$cleanCal",$calSum,$share%');
      }
      buffer.writeln('"GRAND TOTAL ACROSS ALL CALIBERS",$grandTotalRounds,100.0%');

      final filename = 'ompc_caliber_volume_total_${DateTime.now().millisecondsSinceEpoch}.csv';
      await ReportHelper.instance.downloadCsv(content: buffer.toString(), filename: filename);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Exported Caliber Volume Total CSV: $filename'),
            backgroundColor: const Color(0xFF10B981),
          ),
        );
      }
      return;
    }

    // PDF / HTML Print preview
    final html = StringBuffer();
    html.writeln('''<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8">
  <title>OMPC Ballistic AeroData - Tested Caliber Volume Summary</title>
  <style>
    body {
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Arial, sans-serif;
      color: #0f172a;
      padding: 36px 48px;
      margin: 0;
      background-color: #f8fafc;
    }
    .container {
      max-width: 820px;
      margin: 0 auto;
      background: #ffffff;
      padding: 32px;
      border-radius: 12px;
      box-shadow: 0 4px 20px rgba(0,0,0,0.06);
      border: 1px solid #e2e8f0;
    }
    .header-bar {
      display: flex;
      justify-content: space-between;
      align-items: center;
      border-bottom: 2px solid #4d99db;
      padding-bottom: 12px;
      margin-bottom: 20px;
    }
    .header-title h1 {
      margin: 0;
      font-size: 20px;
      color: #0c2a4d;
      text-transform: uppercase;
      letter-spacing: 0.5px;
    }
    .header-title p {
      margin: 3px 0 0 0;
      font-size: 13px;
      color: #64748b;
    }
    .badge {
      background-color: #edf4fc;
      color: #1e6091;
      border: 1px solid #4d99db;
      padding: 5px 12px;
      border-radius: 16px;
      font-size: 12px;
      font-weight: 700;
    }
    .no-print {
      margin-bottom: 18px;
      display: flex;
      gap: 10px;
    }
    .btn {
      padding: 8px 16px;
      border-radius: 6px;
      font-size: 13px;
      font-weight: bold;
      cursor: pointer;
      border: none;
    }
    .btn-primary {
      background-color: #4d99db;
      color: #ffffff;
    }
    table {
      width: 100%;
      border-collapse: collapse;
      margin-top: 12px;
      font-size: 13px;
    }
    th {
      background: #1e3a8a;
      color: #ffffff;
      padding: 10px 14px;
      border: 1px solid #1e3a8a;
      text-align: left;
      font-weight: 700;
      font-size: 13px;
    }
    th.num {
      text-align: right;
    }
    td {
      padding: 10px 14px;
      border: 1px solid #e2e8f0;
      font-size: 13px;
    }
    td.num {
      text-align: right;
      font-family: monospace;
      font-weight: 600;
      color: #0c2a4d;
      font-size: 13.5px;
    }
    tr:nth-child(even) td {
      background-color: #f8fafc;
    }
    tr.grand-total td {
      background-color: #dbeafe !important;
      font-weight: bold;
      border-top: 3px solid #1e3a8a;
      border-bottom: 3px solid #1e3a8a;
      font-size: 14px;
      font-weight: 800;
      color: #0c2a4d;
    }
    @media print {
      body {
        padding: 0;
        background: #ffffff;
      }
      .container {
        border: none;
        box-shadow: none;
        padding: 0;
        max-width: 100%;
      }
      .no-print {
        display: none !important;
      }
    }
  </style>
</head>
<body>
  <div class="container">
    <div class="no-print">
      <button class="btn btn-primary" onclick="window.print()">🖨️ Print / Save as PDF</button>
    </div>
    <div class="header-bar">
      <div class="header-title">
        <h1>OMPC Ballistic AeroData</h1>
        <p>Tested Caliber Volume Summary (Total Rounds per Caliber)</p>
      </div>
      <div class="badge">${widget.currentModule.toUpperCase()}</div>
    </div>

    <table>
      <thead>
        <tr>
          <th>Caliber Specification</th>
          <th class="num">Total Tested Rounds</th>
          <th class="num">Volume Share (%)</th>
        </tr>
      </thead>
      <tbody>''');

    for (final cal in sortedCalibers) {
      final rounds = caliberTotals[cal]!;
      final share = grandTotalRounds > 0 ? ((rounds / grandTotalRounds) * 100.0).toStringAsFixed(1) : '0.0';
      html.writeln('''
        <tr>
          <td>🏷️ <strong>$cal</strong></td>
          <td class="num">$rounds rounds</td>
          <td class="num" style="color: #0284c7;">$share%</td>
        </tr>''');
    }

    html.writeln('''
        <tr class="grand-total">
          <td>🏆 <strong>GRAND TOTAL ACROSS ALL CALIBERS</strong></td>
          <td class="num"><strong>$grandTotalRounds rounds</strong></td>
          <td class="num"><strong>100.0%</strong></td>
        </tr>
      </tbody>
    </table>
    <div style="margin-top: 24px; font-size: 11px; color: #94a3b8; text-align: center; border-top: 1px solid #e2e8f0; padding-top: 12px;">
      OMPC Ballistic AeroData • Generated on ${DateFormat('yyyy-MM-dd HH:mm').format(DateTime.now())}
    </div>
  </div>
</body>
</html>''');

    await ReportHelper.instance.printHtml(htmlContent: html.toString());
  }

  String _csvEscape(dynamic val) {
    if (val == null) return '';
    final s = val.toString().replaceAll('"', '""');
    if (s.contains(',') || s.contains('"') || s.contains('\n') || s.contains('\r')) {
      return '"$s"';
    }
    return s;
  }

  String _buildDashboardCsvContent({
    required String title,
    required String scopeLabel,
    required String timeLabel,
    required String shiftLabel,
    required List<BallisticRecord> records,
    required int totalRounds,
    required int totalDefects,
    required double yieldRate,
    required int passCount,
    required int rejectCount,
    required int retestCount,
  }) {
    final buffer = StringBuffer();
    final nowStr = DateTime.now().toString().split('.')[0];

    buffer.writeln('QUALITY DASHBOARD REPORT - EXCEL DATA EXPORT');
    buffer.writeln('Report Title,${_csvEscape(title)}');
    buffer.writeln('Module,${_csvEscape(widget.currentModule)}');
    buffer.writeln('Generated At,${_csvEscape(nowStr)}');
    buffer.writeln('Scope,${_csvEscape(scopeLabel)}');
    buffer.writeln('Time Range,${_csvEscape(timeLabel)}');
    buffer.writeln('Shift,${_csvEscape(shiftLabel)}');
    buffer.writeln('');
    buffer.writeln('EXECUTIVE SUMMARY METRICS');
    buffer.writeln('Total Rounds Tested,Total Defects,Quality Yield Rate,Approved / Passed,Rejected,Pending / Retest');
    buffer.writeln('$totalRounds,$totalDefects,${yieldRate.toStringAsFixed(1)}%,$passCount,$rejectCount,$retestCount');
    buffer.writeln('');
    buffer.writeln('DETAILED TEST RECORDS');
    buffer.writeln('Timestamp,Operator,Shift,Caliber,Lot Number,Test Type,Tested Rounds,Results,Quality Status,Pressure (Bar),Viscosity,Test Time,Location,EPVAT Chamber P1 Mean,EPVAT P1 Max,EPVAT P1 Min,EPVAT P1 SD,EPVAT Port P2 Mean,EPVAT Temp,Mean Velocity (m/s),Min Velocity,Max Velocity,SD Velocity,Mean Radius (mm),Terminal Hole,Terminal Steel,Cyclic Rate Weapon,Cyclic RPM,Notes / Remarks');

    for (var r in records) {
      buffer.writeln([
        _csvEscape(r.timestamp),
        _csvEscape(r.operators),
        _csvEscape(r.shift),
        _csvEscape(ReportGenerator.normalizeCaliberGroup(r.caliber)),
        _csvEscape(r.lotNo),
        _csvEscape(r.testName),
        r.produced,
        _csvEscape(ReportGenerator.getRecordResultsSummaryText(r)),
        _csvEscape(r.status),
        _csvEscape(r.pressureBar),
        _csvEscape(r.viscosity),
        _csvEscape(r.testTime),
        _csvEscape(r.samplingLocation),
        _csvEscape(r.epvatMeanPressure),
        _csvEscape(r.epvatMaxPressure),
        _csvEscape(r.epvatMinPressure),
        _csvEscape(r.epvatSDPressure),
        _csvEscape(r.epvatP2MeanPressure),
        _csvEscape(r.cartridgeTemp),
        _csvEscape(r.velMean),
        _csvEscape(r.velMin),
        _csvEscape(r.velMax),
        _csvEscape(r.velSD),
        _csvEscape(r.accMeanRadius),
        _csvEscape(r.terminalHoleDiameter),
        _csvEscape(r.terminalSteelPenetration),
        _csvEscape(r.cyclicRateWeaponType),
        _csvEscape(r.cyclicRateValue),
        _csvEscape(r.notes),
      ].join(','));
    }

    return buffer.toString();
  }

  /// Opens a detailed interactive dialog listing all Rejected & Retest inspections
  /// in the currently filtered dashboard view, with search, status filter chips,
  /// key results summary, remarks, and 1-click official report preview.
  void _showRejectedTestsDialog(List<BallisticRecord> sourceRecords) {
    final flagged = sourceRecords.where((r) {
      final st = r.status.trim().toLowerCase();
      return st == 'rejected' || st == 'retest' || st.contains('reject') || st.contains('fail') || st.contains('retest');
    }).toList()
      ..sort((a, b) {
        final da = _resolveRecordDate(a);
        final db = _resolveRecordDate(b);
        if (da != null && db != null) {
          final cmp = db.compareTo(da);
          if (cmp != 0) return cmp;
        }
        final ta = a.testTime.trim().isNotEmpty ? a.testTime.trim() : a.timestamp.trim();
        final tb = b.testTime.trim().isNotEmpty ? b.testTime.trim() : b.timestamp.trim();
        return tb.compareTo(ta);
      });

    final int rejectedTotal = flagged.where((r) => r.status.toLowerCase().contains('reject') || r.status.toLowerCase().contains('fail')).length;
    final int retestTotal = flagged.where((r) => r.status.toLowerCase().contains('retest')).length;

    String statusFilter = 'All'; // 'All' | 'Rejected' | 'Retest'
    String searchQuery = '';

    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setDlgState) {
            final visible = flagged.where((r) {
              final st = r.status.toLowerCase();
              if (statusFilter == 'Rejected' && !(st.contains('reject') || st.contains('fail'))) return false;
              if (statusFilter == 'Retest' && !st.contains('retest')) return false;
              if (searchQuery.isNotEmpty) {
                final q = searchQuery.toLowerCase();
                final match = r.lotNo.toLowerCase().contains(q) ||
                    r.hopperNo.toLowerCase().contains(q) ||
                    r.caliber.toLowerCase().contains(q) ||
                    r.testName.toLowerCase().contains(q) ||
                    r.operators.toLowerCase().contains(q) ||
                    r.notes.toLowerCase().contains(q);
                if (!match) return false;
              }
              return true;
            }).toList();

            Widget buildFilterChip(String key, String label, int count, Color color) {
              final active = statusFilter == key;
              return InkWell(
                onTap: () => setDlgState(() => statusFilter = key),
                borderRadius: BorderRadius.circular(7.0),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9.0, vertical: 5.0),
                  decoration: BoxDecoration(
                    color: active ? color : Colors.white,
                    borderRadius: BorderRadius.circular(7.0),
                    border: Border.all(color: active ? color : const Color(0xFFCBD5E1)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        label,
                        style: TextStyle(
                          fontSize: 11.0,
                          fontWeight: FontWeight.w700,
                          color: active ? Colors.white : const Color(0xFF334155),
                        ),
                      ),
                      const SizedBox(width: 5.0),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5.0, vertical: 0.5),
                        decoration: BoxDecoration(
                          color: active ? Colors.white.withValues(alpha: 0.22) : color.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(8.0),
                        ),
                        child: Text(
                          '$count',
                          style: TextStyle(
                            fontSize: 10.0,
                            fontWeight: FontWeight.w800,
                            color: active ? Colors.white : color,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }

            return Dialog(
              backgroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14.0)),
              insetPadding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 24.0),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 960.0, maxHeight: 680.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Dialog Header
                    Container(
                      padding: const EdgeInsets.fromLTRB(18.0, 14.0, 14.0, 12.0),
                      decoration: const BoxDecoration(
                        color: Color(0xFFFEF2F2),
                        borderRadius: BorderRadius.vertical(top: Radius.circular(14.0)),
                        border: Border(bottom: BorderSide(color: Color(0xFFFECACA))),
                      ),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(7.0),
                            decoration: BoxDecoration(
                              color: const Color(0xFFEF4444).withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(8.0),
                            ),
                            child: const Icon(Icons.report_problem_rounded, color: Color(0xFFDC2626), size: 19.0),
                          ),
                          const SizedBox(width: 10.0),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Rejected & Retest Inspection Details',
                                  style: TextStyle(
                                    fontSize: 15.5,
                                    fontWeight: FontWeight.w800,
                                    color: Color(0xFF0F172A),
                                  ),
                                ),
                                Text(
                                  '${widget.currentModule} • $rejectedTotal rejected, $retestTotal retest in current dashboard scope',
                                  style: const TextStyle(fontSize: 11.5, color: Color(0xFF64748B)),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            onPressed: () => Navigator.of(ctx).pop(),
                            icon: const Icon(Icons.close_rounded, color: Color(0xFF475569)),
                            tooltip: 'Close',
                          ),
                        ],
                      ),
                    ),

                    // Filter & Search Bar
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 10.0),
                      decoration: const BoxDecoration(
                        color: Color(0xFFF8FAFC),
                        border: Border(bottom: BorderSide(color: Color(0xFFE2E8F0))),
                      ),
                      child: Wrap(
                        spacing: 8.0,
                        runSpacing: 8.0,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          buildFilterChip('All', 'All Flagged', flagged.length, const Color(0xFF0F172A)),
                          buildFilterChip('Rejected', 'Rejected', rejectedTotal, const Color(0xFFDC2626)),
                          buildFilterChip('Retest', 'Retest', retestTotal, const Color(0xFFD97706)),
                          SizedBox(
                            width: 240.0,
                            height: 32.0,
                            child: TextField(
                              onChanged: (v) => setDlgState(() => searchQuery = v.trim()),
                              style: const TextStyle(fontSize: 11.5, color: Color(0xFF0F172A)),
                              decoration: InputDecoration(
                                hintText: 'Search lot, caliber, test, inspector...',
                                hintStyle: const TextStyle(fontSize: 11.0, color: Color(0xFF94A3B8)),
                                prefixIcon: const Icon(Icons.search_rounded, size: 15.0, color: Color(0xFF64748B)),
                                filled: true,
                                fillColor: Colors.white,
                                contentPadding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 0),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(7.0),
                                  borderSide: const BorderSide(color: Color(0xFFCBD5E1)),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(7.0),
                                  borderSide: const BorderSide(color: Color(0xFFCBD5E1)),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),

                    // Flagged Tests List
                    Expanded(
                      child: visible.isEmpty
                          ? Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    flagged.isEmpty ? Icons.verified_rounded : Icons.search_off_rounded,
                                    size: 40.0,
                                    color: flagged.isEmpty ? const Color(0xFF10B981) : const Color(0xFF94A3B8),
                                  ),
                                  const SizedBox(height: 8.0),
                                  Text(
                                    flagged.isEmpty
                                        ? 'No rejected or retest inspections in the current filter scope.'
                                        : 'No flagged tests match your search.',
                                    style: const TextStyle(fontSize: 13.0, color: Color(0xFF64748B), fontWeight: FontWeight.w600),
                                  ),
                                ],
                              ),
                            )
                          : ListView.separated(
                              padding: const EdgeInsets.all(14.0),
                              itemCount: visible.length,
                              separatorBuilder: (_, __) => const SizedBox(height: 8.0),
                              itemBuilder: (context, idx) {
                                final r = visible[idx];
                                final bool isRejected = r.status.toLowerCase().contains('reject') || r.status.toLowerCase().contains('fail');
                                final Color statusColor = isRejected ? const Color(0xFFDC2626) : const Color(0xFFD97706);
                                final Color testColor = TestTypeVisuals.colorFor(r.testName);
                                final String dateDisplay = r.testTime.trim().isNotEmpty ? r.testTime.trim() : r.timestamp.trim();
                                final String lotDisplay = r.lotNo.trim().isNotEmpty
                                    ? r.lotNo.trim()
                                    : (r.hopperNo.trim().isNotEmpty ? r.hopperNo.trim() : '-');
                                final String summary = ReportGenerator.getRecordResultsSummaryText(r).trim();
                                final String cleanRemarks = ReportGenerator.cleanRemarks(r.notes);

                                return Container(
                                  decoration: BoxDecoration(
                                    color: Colors.white,
                                    borderRadius: BorderRadius.circular(10.0),
                                    border: Border.all(color: statusColor.withValues(alpha: 0.28)),
                                    boxShadow: const [
                                      BoxShadow(color: Color(0x060F172A), blurRadius: 5, offset: Offset(0, 2)),
                                    ],
                                  ),
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(9.5),
                                    child: Container(
                                      decoration: BoxDecoration(
                                        border: Border(left: BorderSide(color: statusColor, width: 4.0)),
                                      ),
                                      padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 10.0),
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          // Top Row: Test Pill, Caliber, Lot, Status Badge, Open Report Button
                                          Row(
                                            children: [
                                              Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 7.5, vertical: 3.0),
                                                decoration: BoxDecoration(
                                                  color: testColor.withValues(alpha: 0.11),
                                                  borderRadius: BorderRadius.circular(6.0),
                                                  border: Border.all(color: testColor.withValues(alpha: 0.3)),
                                                ),
                                                child: Text(
                                                  r.testName,
                                                  style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: testColor),
                                                ),
                                              ),
                                              const SizedBox(width: 7.0),
                                              Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 7.0, vertical: 3.0),
                                                decoration: BoxDecoration(
                                                  color: const Color(0xFFF1F5F9),
                                                  borderRadius: BorderRadius.circular(6.0),
                                                ),
                                                child: Text(
                                                  r.caliber,
                                                  style: const TextStyle(
                                                    fontSize: 10.5,
                                                    fontWeight: FontWeight.w700,
                                                    color: Color(0xFF0F172A),
                                                    fontFamily: 'JetBrainsMono',
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 7.0),
                                              Text(
                                                'Lot/Hopper: $lotDisplay',
                                                style: const TextStyle(
                                                  fontSize: 11.0,
                                                  fontWeight: FontWeight.w700,
                                                  color: Color(0xFF334155),
                                                ),
                                              ),
                                              const Spacer(),
                                              Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 3.0),
                                                decoration: BoxDecoration(
                                                  color: statusColor.withValues(alpha: 0.12),
                                                  borderRadius: BorderRadius.circular(12.0),
                                                  border: Border.all(color: statusColor.withValues(alpha: 0.4)),
                                                ),
                                                child: Text(
                                                  r.status.toUpperCase(),
                                                  style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w800, color: statusColor),
                                                ),
                                              ),
                                              const SizedBox(width: 8.0),
                                              OutlinedButton.icon(
                                                onPressed: () {
                                                  final html = ReportGenerator.generateHtml(
                                                    [r],
                                                    r.testName,
                                                    widget.currentModule,
                                                  );
                                                  final safeName = '${r.caliber}_${r.testName}_$lotDisplay'
                                                      .replaceAll(RegExp(r'[\\/:*?"<>| ]'), '_');
                                                  ReportHelper.instance.openReport(htmlContent: html, title: safeName);
                                                },
                                                icon: const Icon(Icons.open_in_new_rounded, size: 13.0),
                                                label: const Text('Report', style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700)),
                                                style: OutlinedButton.styleFrom(
                                                  foregroundColor: const Color(0xFF0284C7),
                                                  side: const BorderSide(color: Color(0xFFBAE6FD)),
                                                  padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 4.0),
                                                  minimumSize: const Size(0, 26.0),
                                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6.0)),
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 6.0),
                                          // Metadata Row
                                          Wrap(
                                            spacing: 14.0,
                                            runSpacing: 4.0,
                                            children: [
                                              Text(
                                                'Date: $dateDisplay',
                                                style: const TextStyle(fontSize: 10.5, color: Color(0xFF64748B), fontFamily: 'JetBrainsMono'),
                                              ),
                                              Text(
                                                'Inspector: ${r.operators.isNotEmpty ? r.operators : "-"} (${r.shift.isNotEmpty ? r.shift : "-"})',
                                                style: const TextStyle(fontSize: 10.5, color: Color(0xFF475569), fontWeight: FontWeight.w600),
                                              ),
                                              Text(
                                                'Qty: ${r.produced} rds • Defects: ${r.defects}',
                                                style: const TextStyle(fontSize: 10.5, color: Color(0xFF475569), fontWeight: FontWeight.w600),
                                              ),
                                            ],
                                          ),
                                          if (summary.isNotEmpty) ...[
                                            const SizedBox(height: 6.0),
                                            Container(
                                              width: double.infinity,
                                              padding: const EdgeInsets.symmetric(horizontal: 9.0, vertical: 5.5),
                                              decoration: BoxDecoration(
                                                color: const Color(0xFFF8FAFC),
                                                borderRadius: BorderRadius.circular(6.0),
                                                border: Border.all(color: const Color(0xFFE2E8F0)),
                                              ),
                                              child: Text(
                                                'Results: $summary',
                                                style: const TextStyle(
                                                  fontSize: 11.0,
                                                  color: Color(0xFF0F172A),
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            ),
                                          ],
                                          if (cleanRemarks.isNotEmpty) ...[
                                            const SizedBox(height: 4.0),
                                            Text(
                                              'Remarks: $cleanRemarks',
                                              style: const TextStyle(fontSize: 10.5, color: Color(0xFF64748B), fontStyle: FontStyle.italic),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                    ),

                    // Footer
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 10.0),
                      decoration: const BoxDecoration(
                        color: Color(0xFFF8FAFC),
                        borderRadius: BorderRadius.vertical(bottom: Radius.circular(14.0)),
                        border: Border(top: BorderSide(color: Color(0xFFE2E8F0))),
                      ),
                      child: Row(
                        children: [
                          Text(
                            'Showing ${visible.length} of ${flagged.length} flagged inspections',
                            style: const TextStyle(fontSize: 11.0, color: Color(0xFF64748B), fontWeight: FontWeight.w600),
                          ),
                          const Spacer(),
                          TextButton.icon(
                            onPressed: () {
                              Navigator.of(ctx).pop();
                              widget.onGoToLogs();
                            },
                            icon: const Icon(Icons.list_alt_rounded, size: 15.0),
                            label: const Text('Open Inspection Logs', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                          ),
                          const SizedBox(width: 8.0),
                          ElevatedButton(
                            onPressed: () => Navigator.of(ctx).pop(),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF0F172A),
                              foregroundColor: Colors.white,
                              elevation: 0,
                              padding: const EdgeInsets.symmetric(horizontal: 14.0, vertical: 8.0),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7.0)),
                            ),
                            child: const Text('Close', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}
