import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;
import '../models/ballistic_record.dart';
import '../services/report_generator.dart';
import '../services/report_helper.dart';

// ─────────────────────────────────────────────────────────────────────────────
// TrendLineChart
//   SPC and Trend Analysis for Quality Inspection:
//   Extracts and displays Min, Max, Mean, and SD readings grouped by
//   Lot Number or Hopper No. across all ballistic records.
// ─────────────────────────────────────────────────────────────────────────────
class TrendLineChart extends StatefulWidget {
  final List<BallisticRecord> records;
  final String? selectedCaliber;
  final String? selectedTestType;
  final String currentModule;
  final Widget? extraAction;

  const TrendLineChart({
    Key? key,
    required this.records,
    this.selectedCaliber,
    this.selectedTestType,
    this.currentModule = 'Daily Test',
    this.extraAction,
  }) : super(key: key);

  @override
  State<TrendLineChart> createState() => _TrendLineChartState();
}

class _TrendLineChartState extends State<TrendLineChart> {
  String _selectedCaliber = 'All';
  String _selectedGroupBy = 'By Lot Number'; // 'By Lot Number' | 'By Hopper No.' | 'By Individual Test'
  String _selectedTemp = '21 °C'; // Default to 21 °C per Requirement 2
  static const List<String> _tempOptions = ['21 °C', '+52 °C', '-54 °C', 'All Temps'];

  List<String> _selectedTests = [];
  final Map<String, Set<String>> _testActiveParams = {};

  static const List<Color> _seriesColors = [
    Color(0xFF06B6D4), // Cyan
    Color(0xFFF59E0B), // Amber
    Color(0xFF10B981), // Emerald
    Color(0xFFA855F7), // Purple
    Color(0xFFEC4899), // Pink
    Color(0xFF3B82F6), // Blue
    Color(0xFFF97316), // Orange
    Color(0xFF14B8A6), // Teal
  ];

  Set<String> _getActiveParamsForTest(String testName) {
    if (_testActiveParams.containsKey(testName) && _testActiveParams[testName]!.isNotEmpty) {
      return _testActiveParams[testName]!;
    }
    final lower = testName.toLowerCase();
    if (lower.contains('accuracy') || lower.contains('bullet')) {
      // Default Accuracy / Bullet SPC view to SD X & SD Y instead of Velocity
      return {'SD X (mm)', 'SD Y (mm)'};
    }
    final pList = _getParamsForTestType(testName);
    return pList.isNotEmpty ? {pList.first} : {};
  }

  bool _showMean = true;
  bool _showMax = true;
  bool _showMin = true;
  bool _showSD = true;

  // Hero Master SPC + Sparkline Switcher state
  String? _focusedTest;
  bool _isGridView = false;
  int? _hoveredGroupIndex;

  bool get _isDailyTest => widget.currentModule == 'Daily Test' || widget.currentModule == 'Daily Test Report';

  List<String> get _groupByOptions {
    if (_isDailyTest) {
      return const [
        'By Hopper No.',
        'By Individual Test',
      ];
    }
    return const [
      'By Lot Number',
      'By Individual Test',
    ];
  }

  List<String> get _availableTests {
    if (widget.currentModule == 'Daily Test' || widget.currentModule == 'Daily Test Report') {
      return [
        'Waterproof Test',
        'Accuracy Test',
        'EPVAT test',
        'Residual Stress Test',
        'Function Test',
        'Extraction Force Test',
        'Firing Rate Cycle Test',
        'Terminal Effect Test',
      ];
    } else if (widget.currentModule == 'Component Test') {
      return [
        'Primer Sensitivity Test',
        'Propellant Test',
        'Bullet components',
      ];
    } else {
      return [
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
    }
  }

  bool _matchesTestName(String rTest, String target) {
    final rLower = rTest.trim().toLowerCase();
    final tLower = target.trim().toLowerCase();
    if (rLower == tLower) return true;
    if (rLower.contains('epvat') && tLower.contains('epvat')) return true;
    if (rLower.contains('waterproof') && tLower.contains('waterproof')) return true;
    if ((rLower.contains('accuracy') || rLower.contains('bullet')) &&
        (tLower.contains('accuracy') || tLower.contains('bullet'))) return true;
    if (rLower.contains('stress') && tLower.contains('stress')) return true;
    if (rLower.contains('primer') && tLower.contains('primer')) return true;
    if (rLower.contains('propellant') && tLower.contains('propellant')) return true;
    if (rLower.contains('function') && tLower.contains('function')) return true;
    if (rLower.contains('extraction') && tLower.contains('extraction')) return true;
    if (rLower.contains('terminal') && tLower.contains('terminal')) return true;
    if ((rLower.contains('firing rate') || rLower.contains('cyclic')) &&
        (tLower.contains('firing rate') || tLower.contains('cyclic'))) return true;
    return false;
  }

  bool _matchesTemperature(BallisticRecord r, String selectedTemp) {
    if (selectedTemp == 'All Temps') return true;
    final t = r.cartridgeTemp.trim();
    // Non-temperature conditioned tests remain included
    if (t.isEmpty || t == 'N/A' || t == '-') return true;
    if (selectedTemp.contains('21')) return t.contains('21');
    if (selectedTemp.contains('52')) return t.contains('52');
    if (selectedTemp.contains('54')) return t.contains('54');
    return t == selectedTemp;
  }

  String? _findMatchingTestName(String input) {
    for (final t in _availableTests) {
      if (_matchesTestName(input, t)) return t;
    }
    return null;
  }

  String get _selectedTestType {
    if (_selectedTests.isNotEmpty) return _selectedTests.first;
    return _availableTests.isNotEmpty ? _availableTests.first : 'EPVAT test';
  }

  String get _selectedParam {
    final t = _selectedTestType;
    final active = _getActiveParamsForTest(t);
    return active.isNotEmpty ? active.first : '';
  }

  List<String> _getParamsForTestType(String testType) {
    final lower = testType.toLowerCase();
    if (lower.contains('waterproof')) {
      return [
        'Total Fast Leaks',
        'Total Slow Leaks',
        'Total Leaks',
      ];
    } else if (lower.contains('accuracy') || lower.contains('bullet')) {
      return [
        'SD X (mm)',
        'SD Y (mm)',
        'Average SD (X & Y)',
        'Mean Radius (mm)',
        'Mean Velocity (m/s)',
      ];
    } else if (lower.contains('epvat')) {
      return [
        'P1 Chamber Pressure (bar)',
        'P1 Max Pressure (bar)',
        'P1 SD Pressure (bar)',
        'P2 Port Pressure (bar)',
        'P2 Max Pressure (bar)',
        'P2 SD Pressure (bar)',
        'Action Time (ms)',
      ];
    } else if (lower.contains('stress')) {
      return [
        'Number of Cracks (Total Splits)',
        'Neck Splits',
        'Shoulder Splits',
        'Body Splits',
        'Head Splits',
      ];
    } else if (lower.contains('primer')) {
      return [
        'HM + 5SD (All Fire, mm)',
        'HM - 2SD (No Fire, mm)',
        'Mean Height H̄ (mm)',
        'Std Deviation S (mm)',
      ];
    } else if (lower.contains('function')) {
      return [
        'Total Defects',
        'Level 1 Critical Defects',
        'Level 2 Major Defects',
        'Level 3 Minor Defects',
        'Level 4 Defects',
        'Defect Rate (%)',
      ];
    } else if (lower.contains('extraction')) {
      return [
        'Extraction Force (N)',
        'Min Force (N)',
        'Max Force (N)',
      ];
    } else if (lower.contains('firing rate') || lower.contains('cyclic')) {
      return [
        'Cyclic Rate (RPM)',
      ];
    } else if (lower.contains('terminal')) {
      return [
        'Terminal Velocity (m/s)',
      ];
    }
    return [];
  }

  @override
  void initState() {
    super.initState();
    if (_isDailyTest) {
      _selectedGroupBy = 'By Hopper No.';
    } else {
      _selectedGroupBy = 'By Lot Number';
    }
    if (widget.selectedCaliber != null && widget.selectedCaliber!.isNotEmpty) {
      _selectedCaliber = widget.selectedCaliber!;
    } else {
      _selectedCaliber = 'All';
    }

    _initSelectedTests();
  }

  void _initSelectedTests() {
    final available = _availableTests;
    _selectedTests = [];

    // Initialize default parameter for each available test
    for (final t in available) {
      final pList = _getParamsForTestType(t);
      if (pList.isNotEmpty) {
        _testActiveParams[t] = {pList.first};
      }
    }

    // 1. If incoming test matches an available test, put it first
    if (widget.selectedTestType != null &&
        widget.selectedTestType!.isNotEmpty &&
        widget.selectedTestType != 'All' &&
        widget.selectedTestType != 'Select Test Type') {
      final match = _findMatchingTestName(widget.selectedTestType!);
      if (match != null && available.contains(match)) {
        _selectedTests.add(match);
      }
    }

    // 2. Add tests that have records in widget.records
    for (final t in available) {
      if (_selectedTests.length >= 4) break;
      if (_selectedTests.contains(t)) continue;
      final hasData = widget.records.any((r) => _matchesTestName(r.testName, t));
      if (hasData) {
        _selectedTests.add(t);
      }
    }

    // 3. Fill remaining slots from available up to 4 (or available.length)
    for (final t in available) {
      if (_selectedTests.length >= 4) break;
      if (!_selectedTests.contains(t)) {
        _selectedTests.add(t);
      }
    }
  }

  @override
  void didUpdateWidget(TrendLineChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.currentModule != oldWidget.currentModule) {
      if (_isDailyTest && _selectedGroupBy == 'By Lot Number') {
        _selectedGroupBy = 'By Hopper No.';
      } else if (!_isDailyTest && _selectedGroupBy == 'By Hopper No.') {
        _selectedGroupBy = 'By Lot Number';
      }
      _initSelectedTests();
    }
    if (widget.selectedCaliber != null && widget.selectedCaliber != oldWidget.selectedCaliber) {
      if (widget.selectedCaliber != _selectedCaliber) {
        setState(() {
          _selectedCaliber = widget.selectedCaliber!;
        });
      }
    }
    if (widget.selectedTestType != null &&
        widget.selectedTestType != oldWidget.selectedTestType &&
        widget.selectedTestType!.isNotEmpty &&
        widget.selectedTestType != 'All' &&
        widget.selectedTestType != 'Select Test Type') {
      final match = _findMatchingTestName(widget.selectedTestType!);
      if (match != null && _availableTests.contains(match)) {
        setState(() {
          if (!_selectedTests.contains(match)) {
            if (_selectedTests.length >= 4) {
              _selectedTests.removeLast();
            }
            _selectedTests.insert(0, match);
          }
        });
      }
    }
  }

  _RecordMetric? _extractRecordMetric(BallisticRecord r, {String? paramOverride}) {
    final param = paramOverride ?? '';
    switch (param) {
      case 'Mean Velocity (m/s)':
        final mean = double.tryParse(r.velMean);
        if (mean == null) return null;
        final min = double.tryParse(r.velMin) ?? mean;
        final max = double.tryParse(r.velMax) ?? mean;
        final sd = double.tryParse(r.velSD) ?? 0.0;
        return _RecordMetric(mean: mean, min: min, max: max, sd: sd);

      case 'P1 Chamber Pressure (bar)':
      case 'P1 Chamber Pressure':
        final mean = double.tryParse(r.epvatMeanPressure);
        if (mean == null) return null;
        final min = double.tryParse(r.epvatMinPressure) ?? mean;
        final max = double.tryParse(r.epvatMaxPressure) ?? mean;
        final sd = double.tryParse(r.epvatSDPressure) ?? 0.0;
        return _RecordMetric(mean: mean, min: min, max: max, sd: sd);

      case 'P2 Port Pressure (bar)':
      case 'P2 Port Pressure':
        final mean = double.tryParse(r.epvatP2MeanPressure);
        if (mean == null) return null;
        final min = double.tryParse(r.epvatP2MinPressure) ?? mean;
        final max = double.tryParse(r.epvatP2MaxPressure) ?? mean;
        final sd = double.tryParse(r.epvatP2SDPressure) ?? 0.0;
        return _RecordMetric(mean: mean, min: min, max: max, sd: sd);

      case 'Action Time (ms)':
        final mean = double.tryParse(r.actionTimeMean);
        if (mean == null) return null;
        final min = double.tryParse(r.actionTimeMin) ?? mean;
        final max = double.tryParse(r.actionTimeMax) ?? mean;
        final sd = double.tryParse(r.actionTimeSD) ?? 0.0;
        return _RecordMetric(mean: mean, min: min, max: max, sd: sd);

      case 'Extraction Force (N)':
        final min = double.tryParse(r.accMinX);
        final max = double.tryParse(r.accMaxX);
        final mean = double.tryParse(r.accMeanX);
        if (min == null && max == null && mean == null) return null;
        final effMean = mean ?? min ?? max!;
        final effMin = min ?? effMean;
        final effMax = max ?? effMean;
        final effSD = double.tryParse(r.accSDX) ?? 0.0;
        return _RecordMetric(mean: effMean, min: effMin, max: effMax, sd: effSD);

      case 'Mean Radius (mm)':
        final mean = double.tryParse(r.accMeanRadius);
        if (mean == null) return null;
        final sd = double.tryParse(r.accSDX) ?? 0.0;
        return _RecordMetric(mean: mean, min: mean, max: mean, sd: sd);

      case 'Extreme Spread X (mm)':
        final mean = double.tryParse(r.accMeanX);
        final max = double.tryParse(r.accMaxX);
        final min = double.tryParse(r.accMinX);
        final val = double.tryParse(r.accRangeX) ?? (max != null && min != null ? max - min : mean);
        if (val == null) return null;
        return _RecordMetric(mean: val, min: min ?? val, max: max ?? val, sd: double.tryParse(r.accSDX) ?? 0.0);

      case 'Extreme Spread Y (mm)':
        final mean = double.tryParse(r.accMeanY);
        final max = double.tryParse(r.accMaxY);
        final min = double.tryParse(r.accMinY);
        final val = double.tryParse(r.accRangeY) ?? (max != null && min != null ? max - min : mean);
        if (val == null) return null;
        return _RecordMetric(mean: val, min: min ?? val, max: max ?? val, sd: double.tryParse(r.accSDY) ?? 0.0);

      case 'SD Velocity (m/s)':
        final sd = double.tryParse(r.velSD);
        if (sd == null) return null;
        return _RecordMetric(mean: sd, min: sd, max: sd, sd: 0.0);

      case 'Defect Rate (%)':
        if (r.produced <= 0) return null;
        final rate = (r.defects / r.produced) * 100.0;
        return _RecordMetric(mean: rate, min: rate, max: rate, sd: 0.0);

      case 'Total Defects':
        return _RecordMetric(mean: r.defects.toDouble(), min: r.defects.toDouble(), max: r.defects.toDouble(), sd: 0.0);

      case 'Level 1 Critical Defects':
        final d = r.functionLevel1.toDouble();
        return _RecordMetric(mean: d, min: d, max: d, sd: 0.0);

      case 'Level 2 Major Defects':
        final d = r.functionLevel2.toDouble();
        return _RecordMetric(mean: d, min: d, max: d, sd: 0.0);

      case 'Level 3 Minor Defects':
        final d = r.functionLevel3.toDouble();
        return _RecordMetric(mean: d, min: d, max: d, sd: 0.0);

      case 'Level 4 Defects':
        final d = r.functionLevel4.toDouble();
        return _RecordMetric(mean: d, min: d, max: d, sd: 0.0);

      case 'Total Function Defects':
        final d = (r.functionLevel1 + r.functionLevel2 + r.functionLevel3 + r.functionLevel4).toDouble();
        return _RecordMetric(mean: d, min: d, max: d, sd: 0.0);

      case 'Total Fast Leaks':
        final fast = (r.mouthFast + r.primerFast).toDouble();
        return _RecordMetric(mean: fast, min: fast, max: fast, sd: 0.0);

      case 'Total Slow Leaks':
        final slow = (r.mouthSlow + r.primerSlow).toDouble();
        return _RecordMetric(mean: slow, min: slow, max: slow, sd: 0.0);

      case 'Total Leaks':
        final leaks = (r.mouthSlow + r.mouthFast + r.primerSlow + r.primerFast).toDouble();
        return _RecordMetric(mean: leaks, min: leaks, max: leaks, sd: 0.0);

      case 'Average SD (X & Y)':
        final sx = double.tryParse(r.accSDX);
        final sy = double.tryParse(r.accSDY);
        if (sx == null && sy == null) return null;
        final avg = (sx != null && sy != null) ? ((sx + sy) / 2.0) : (sx ?? sy!);
        return _RecordMetric(mean: avg, min: avg, max: avg, sd: 0.0);

      case 'SD X (mm)':
        final sx = double.tryParse(r.accSDX);
        if (sx == null) return null;
        return _RecordMetric(mean: sx, min: sx, max: sx, sd: 0.0);

      case 'SD Y (mm)':
        final sy = double.tryParse(r.accSDY);
        if (sy == null) return null;
        return _RecordMetric(mean: sy, min: sy, max: sy, sd: 0.0);

      case 'P1 Max Pressure (bar)':
        final p1Max = double.tryParse(r.epvatMaxPressure);
        if (p1Max == null) return null;
        return _RecordMetric(mean: p1Max, min: p1Max, max: p1Max, sd: 0.0);

      case 'P1 SD Pressure (bar)':
        final p1Sd = double.tryParse(r.epvatSDPressure);
        if (p1Sd == null) return null;
        return _RecordMetric(mean: p1Sd, min: p1Sd, max: p1Sd, sd: 0.0);

      case 'P2 Max Pressure (bar)':
        final p2Max = double.tryParse(r.epvatP2MaxPressure);
        if (p2Max == null) return null;
        return _RecordMetric(mean: p2Max, min: p2Max, max: p2Max, sd: 0.0);

      case 'P2 SD Pressure (bar)':
        final p2Sd = double.tryParse(r.epvatP2SDPressure);
        if (p2Sd == null) return null;
        return _RecordMetric(mean: p2Sd, min: p2Sd, max: p2Sd, sd: 0.0);

      case 'Velocity SD (m/s)':
        final sd = double.tryParse(r.velSD);
        if (sd == null) return null;
        return _RecordMetric(mean: sd, min: sd, max: sd, sd: 0.0);

      case 'Number of Cracks (Total Splits)':
      case 'Total Splits':
        final splits = (r.neckSlow + r.neckFast + r.shoulderSlow + r.shoulderFast + r.bodySlow + r.bodyFast + r.headSlow + r.headFast).toDouble();
        return _RecordMetric(mean: splits, min: splits, max: splits, sd: 0.0);

      case 'Neck Splits':
        final splits = (r.neckSlow + r.neckFast).toDouble();
        return _RecordMetric(mean: splits, min: splits, max: splits, sd: 0.0);

      case 'Shoulder Splits':
        final splits = (r.shoulderSlow + r.shoulderFast).toDouble();
        return _RecordMetric(mean: splits, min: splits, max: splits, sd: 0.0);

      case 'Body Splits':
        final splits = (r.bodySlow + r.bodyFast).toDouble();
        return _RecordMetric(mean: splits, min: splits, max: splits, sd: 0.0);

      case 'Head Splits':
        final splits = (r.headSlow + r.headFast).toDouble();
        return _RecordMetric(mean: splits, min: splits, max: splits, sd: 0.0);

      case 'HM + 5SD (All Fire, mm)':
      case 'All Fire H̄+5S (mm)':
        double? af = double.tryParse(r.primerAllFireH);
        if (af == null) {
          final hm = double.tryParse(r.primerHbar);
          final sd = double.tryParse(r.primerSD);
          if (hm != null && sd != null) af = hm + (5 * sd);
        }
        if (af == null) return null;
        return _RecordMetric(mean: af, min: af, max: af, sd: 0.0);

      case 'HM - 2SD (No Fire, mm)':
      case 'No Fire H̄-2S (mm)':
        double? nf = double.tryParse(r.primerNoFireH);
        if (nf == null) {
          final hm = double.tryParse(r.primerHbar);
          final sd = double.tryParse(r.primerSD);
          if (hm != null && sd != null) nf = hm - (2 * sd);
        }
        if (nf == null) return null;
        return _RecordMetric(mean: nf, min: nf, max: nf, sd: 0.0);

      case 'Min Force (N)':
        final minF = double.tryParse(r.accMinX);
        if (minF == null) return null;
        return _RecordMetric(mean: minF, min: minF, max: minF, sd: 0.0);

      case 'Max Force (N)':
        final maxF = double.tryParse(r.accMaxX);
        if (maxF == null) return null;
        return _RecordMetric(mean: maxF, min: maxF, max: maxF, sd: 0.0);

      case 'Terminal Velocity (m/s)':
        final tv = double.tryParse(r.terminalVelocity);
        if (tv == null) return null;
        return _RecordMetric(mean: tv, min: tv, max: tv, sd: 0.0);

      default:
        return null;
    }
  }

  List<_TrendGroupPoint> _buildGroupPoints(List<BallisticRecord> filtered, {String? paramOverride}) {
    final activeParam = paramOverride ?? _selectedParam;
    final distinctGroups = _isDailyTest
        ? filtered.map((r) => r.hopperNo.trim()).where((l) => l.isNotEmpty).toSet()
        : filtered.map((r) => r.lotNo.trim()).where((l) => l.isNotEmpty).toSet();
    final bool isSingleGroup = distinctGroups.length <= 1;
    final groupBy = (isSingleGroup && (_selectedGroupBy == 'By Lot Number' || _selectedGroupBy == 'By Hopper No.'))
        ? 'By Individual Test'
        : _selectedGroupBy;

    if (groupBy == 'By Individual Test') {
      final List<_TrendGroupPoint> pts = [];
      int testIndex = 1;
      for (int i = 0; i < filtered.length; i++) {
        final metric = _extractRecordMetric(filtered[i], paramOverride: activeParam);
        if (metric != null) {
          final lot = filtered[i].lotNo.trim();
          final hop = filtered[i].hopperNo.trim();
          final temp = filtered[i].cartridgeTemp.trim();
          final sub = temp.isNotEmpty && temp != 'N/A'
              ? temp
              : (_isDailyTest
                  ? (hop.isNotEmpty ? 'Hopper $hop' : filtered[i].timestamp.split(' ')[0])
                  : (lot.isNotEmpty ? 'Lot $lot' : filtered[i].timestamp.split(' ')[0]));
          pts.add(_TrendGroupPoint(
            index: pts.length,
            label: 'Test $testIndex',
            subLabel: sub,
            min: metric.min,
            max: metric.max,
            mean: metric.mean,
            sd: metric.sd,
            recordCount: 1,
          ));
          testIndex++;
        }
      }
      return pts;
    }

    // Grouping by Lot Number or Hopper No.
    final Map<String, List<_RecordMetric>> groups = {};
    for (var r in filtered) {
      final key = (_isDailyTest || groupBy == 'By Hopper No.')
          ? (r.hopperNo.trim().isNotEmpty ? r.hopperNo.trim() : (r.lotNo.trim().isNotEmpty ? r.lotNo.trim() : 'N/A'))
          : (r.lotNo.trim().isNotEmpty ? r.lotNo.trim() : 'Lot N/A');

      final metric = _extractRecordMetric(r, paramOverride: activeParam);
      if (metric != null) {
        groups.putIfAbsent(key, () => []).add(metric);
      }
    }

    int compareNatural(String a, String b) {
      final regA = RegExp(r'\d+').firstMatch(a);
      final regB = RegExp(r'\d+').firstMatch(b);
      if (regA != null && regB != null) {
        final prefixA = a.substring(0, regA.start);
        final prefixB = b.substring(0, regB.start);
        if (prefixA != prefixB) return prefixA.compareTo(prefixB);
        final numA = int.tryParse(regA.group(0)!);
        final numB = int.tryParse(regB.group(0)!);
        if (numA != null && numB != null && numA != numB) {
          return numA.compareTo(numB);
        }
      }
      return a.compareTo(b);
    }

    final sortedGroupKeys = groups.keys.toList()..sort(compareNatural);

    final List<_TrendGroupPoint> pts = [];
    int idx = 0;
    for (final groupKey in sortedGroupKeys) {
      final metricsList = groups[groupKey]!;
      if (metricsList.isEmpty) continue;

      final double overallMin = metricsList.map((m) => m.min).reduce(math.min);
      final double overallMax = metricsList.map((m) => m.max).reduce(math.max);
      final double overallMean = metricsList.map((m) => m.mean).reduce((a, b) => a + b) / metricsList.length;
      final double overallSD = metricsList.map((m) => m.sd).reduce((a, b) => a + b) / metricsList.length;

      final prefix = (_isDailyTest || groupBy == 'By Hopper No.') ? 'Hopper ' : 'Lot ';

      pts.add(_TrendGroupPoint(
        index: idx++,
        label: '$prefix$groupKey',
        subLabel: '${metricsList.length} test${metricsList.length > 1 ? 's' : ''}',
        min: overallMin,
        max: overallMax,
        mean: overallMean,
        sd: overallSD,
        recordCount: metricsList.length,
      ));
    }

    return pts;
  }

  List<_TrendGroupPoint> _buildGroupPointsForTest(String testName, String activeParam) {
    final filtered = widget.records.where((r) {
      final matchesCal = _selectedCaliber == 'All' ||
          r.caliber == _selectedCaliber ||
          ReportGenerator.isSameCaliberGroup(r.caliber, _selectedCaliber);
      final matchesTest = _matchesTestName(r.testName, testName);
      final matchesTemp = _matchesTemperature(r, _selectedTemp);
      return matchesCal && matchesTest && matchesTemp;
    }).toList();

    return _buildGroupPoints(filtered, paramOverride: activeParam);
  }

  @override
  Widget build(BuildContext context) {
    // Caliber filter list (normalizing M80 and SS109 variants)
    final calibers = [
      'All',
      ...widget.records
          .map((r) => ReportGenerator.normalizeCaliberGroup(r.caliber))
          .where((c) => c.isNotEmpty)
          .toSet()
          .toList()
        ..sort()
    ];
    if (_selectedCaliber != 'All') {
      final normSel = ReportGenerator.normalizeCaliberGroup(_selectedCaliber);
      if (calibers.contains(normSel)) {
        _selectedCaliber = normSel;
      } else if (!calibers.contains(_selectedCaliber)) {
        _selectedCaliber = 'All';
      }
    }

    // Total groups across selected tests
    int totalEvaluatedGroups = 0;
    for (final t in _selectedTests) {
      final activeParams = _getActiveParamsForTest(t);
      final activeP = activeParams.isNotEmpty ? activeParams.first : '';
      totalEvaluatedGroups += _buildGroupPointsForTest(t, activeP).length;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // ─── Ultra-Compact Row 1: Title, Group By, Temp Pills, Metric Toggles & Actions ─
        Wrap(
          spacing: 8.0,
          runSpacing: 6.0,
          crossAxisAlignment: WrapCrossAlignment.center,
          alignment: WrapAlignment.spaceBetween,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 3.5,
                  height: 16.0,
                  decoration: BoxDecoration(
                    color: const Color(0xFF0284C7),
                    borderRadius: BorderRadius.circular(2.0),
                  ),
                ),
                const SizedBox(width: 7.0),
                Text(
                  _isDailyTest ? 'SPC Matrix' : 'Lot SPC Matrix',
                  style: const TextStyle(
                    fontSize: 14.0,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF0F172A),
                  ),
                ),
                const SizedBox(width: 7.0),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7.5, vertical: 2.5),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE0F2FE),
                    borderRadius: BorderRadius.circular(14.0),
                    border: Border.all(color: const Color(0xFFBAE6FD)),
                  ),
                  child: Text(
                    '${_selectedTests.length} Tests • $totalEvaluatedGroups ${_isDailyTest ? "Hoppers" : "Lots"}',
                    style: const TextStyle(color: Color(0xFF0369A1), fontSize: 10.5, fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
            // Inline Compact Controls: Group By + Temp Pills + Metric Pills
            _buildDropdown(
              label: '',
              value: _groupByOptions.contains(_selectedGroupBy) ? _selectedGroupBy : _groupByOptions.first,
              items: _groupByOptions,
              onChanged: (v) => setState(() => _selectedGroupBy = v!),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: _tempOptions.map((temp) {
                final isSel = _selectedTemp == temp;
                return Padding(
                  padding: const EdgeInsets.only(right: 4.0),
                  child: InkWell(
                    onTap: () => setState(() => _selectedTemp = temp),
                    borderRadius: BorderRadius.circular(6.0),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7.5, vertical: 4.0),
                      decoration: BoxDecoration(
                        color: isSel ? const Color(0xFF0284C7) : const Color(0xFFF1F5F9),
                        borderRadius: BorderRadius.circular(6.0),
                        border: Border.all(
                          color: isSel ? const Color(0xFF0284C7) : const Color(0xFFCBD5E1),
                        ),
                      ),
                      child: Text(
                        temp == 'All Temps' ? 'All' : temp,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          color: isSel ? Colors.white : const Color(0xFF475569),
                        ),
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildMetricChip('Mean', _showMean, const Color(0xFF0284C7), () => setState(() => _showMean = !_showMean)),
                const SizedBox(width: 4.0),
                _buildMetricChip('Max', _showMax, const Color(0xFFD97706), () => setState(() => _showMax = !_showMax)),
                const SizedBox(width: 4.0),
                _buildMetricChip('Min', _showMin, const Color(0xFF059669), () => setState(() => _showMin = !_showMin)),
                const SizedBox(width: 4.0),
                _buildMetricChip('SD', _showSD, const Color(0xFF9333EA), () => setState(() => _showSD = !_showSD)),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // View Mode Toggle: Hero Focus vs 2x2 Grid
                Container(
                  padding: const EdgeInsets.all(2.0),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF1F5F9),
                    borderRadius: BorderRadius.circular(7.0),
                    border: Border.all(color: const Color(0xFFCBD5E1)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _buildViewModeButton(
                        icon: Icons.view_sidebar_rounded,
                        label: 'Hero',
                        selected: !_isGridView,
                        onTap: () => setState(() => _isGridView = false),
                      ),
                      _buildViewModeButton(
                        icon: Icons.grid_view_rounded,
                        label: 'Grid',
                        selected: _isGridView,
                        onTap: () => setState(() => _isGridView = true),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6.0),
                ElevatedButton.icon(
                  onPressed: totalEvaluatedGroups == 0 ? null : () => _exportTrendReport(),
                  icon: const Icon(Icons.print_outlined, size: 13.5),
                  label: const Text('Export', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11.0)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF0284C7),
                    foregroundColor: Colors.white,
                    elevation: 0,
                    minimumSize: const Size(0, 28.0),
                    padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 5.0),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6.0)),
                  ),
                ),
                if (widget.extraAction != null) ...[
                  const SizedBox(width: 6.0),
                  widget.extraAction!,
                ],
              ],
            ),
          ],
        ),
        const SizedBox(height: 6.0),

        // ─── Ultra-Compact Row 2: Single-Line Test Selector Strip (up to 4 tests) ─
        _buildTestSelectorChips(),
        const SizedBox(height: 8.0),

        // ─── Chart area: 1 chart per selected test (Up to 4) ───────────
        Expanded(
          child: _buildTestsGrid(),
        ),

        // ─── Bottom Legend ────────────────────────────────────────────
        const SizedBox(height: 6.0),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 14.0,
          runSpacing: 4.0,
          children: [
            _buildLegendItem('Mean (x̄)', const Color(0xFF0284C7)),
            _buildLegendItem('Max', const Color(0xFFD97706)),
            _buildLegendItem('Min', const Color(0xFF059669)),
            _buildLegendItem('SD', const Color(0xFF9333EA)),
            _buildLegendItem('Control Limits (UCL/LCL)', const Color(0xFFDC2626)),
          ],
        ),
      ],
    );
  }

  Widget _buildTestSelectorChips() {
    final available = _availableTests;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 9.0, vertical: 5.0),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(8.0),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'TESTS (${_selectedTests.length}/4):',
              style: const TextStyle(
                fontSize: 9.5,
                fontWeight: FontWeight.w800,
                color: Color(0xFF64748B),
                letterSpacing: 0.4,
              ),
            ),
            const SizedBox(width: 7.0),
            ...available.map((test) {
              final isSelected = _selectedTests.contains(test);
              return Padding(
                padding: const EdgeInsets.only(right: 5.0),
                child: InkWell(
                  onTap: () {
                    setState(() {
                      _hoveredGroupIndex = null;
                      if (isSelected) {
                        if (_selectedTests.length > 1) {
                          _selectedTests.remove(test);
                          if (_focusedTest == test) {
                            _focusedTest = _selectedTests.first;
                          }
                        }
                      } else {
                        if (_selectedTests.length < 4) {
                          _selectedTests.add(test);
                        } else {
                          _selectedTests.removeLast();
                          _selectedTests.add(test);
                        }
                        _focusedTest = test;
                      }
                    });
                  },
                  borderRadius: BorderRadius.circular(6.0),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 3.5),
                    decoration: BoxDecoration(
                      color: isSelected ? const Color(0xFF0284C7) : Colors.white,
                      borderRadius: BorderRadius.circular(6.0),
                      border: Border.all(
                        color: isSelected ? const Color(0xFF0284C7) : const Color(0xFFCBD5E1),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          isSelected ? Icons.check_circle_rounded : Icons.add_circle_outline_rounded,
                          size: 12.0,
                          color: isSelected ? Colors.white : const Color(0xFF64748B),
                        ),
                        const SizedBox(width: 4.5),
                        Text(
                          test,
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: isSelected ? FontWeight.w700 : FontWeight.w600,
                            color: isSelected ? Colors.white : const Color(0xFF334155),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }),
          ],
        ),
      ),
    );
  }

  Widget _buildViewModeButton({
    required IconData icon,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(5.0),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 3.5),
        decoration: BoxDecoration(
          color: selected ? Colors.white : Colors.transparent,
          borderRadius: BorderRadius.circular(5.0),
          boxShadow: selected
              ? const [BoxShadow(color: Color(0x140F172A), blurRadius: 3, offset: Offset(0, 1))]
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 12.5, color: selected ? const Color(0xFF0284C7) : const Color(0xFF64748B)),
            const SizedBox(width: 4.0),
            Text(
              label,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                color: selected ? const Color(0xFF0F172A) : const Color(0xFF64748B),
              ),
            ),
          ],
        ),
      ),
    );
  }

  _SpcHealth _evaluateSpcHealth(List<_TrendGroupPoint> pts) {
    if (pts.isEmpty) {
      return const _SpcHealth(
        label: 'No Data',
        color: Color(0xFF64748B),
        bgColor: Color(0xFFF1F5F9),
        borderColor: Color(0xFFCBD5E1),
        icon: Icons.remove_circle_outline_rounded,
      );
    }
    if (pts.length == 1) {
      return const _SpcHealth(
        label: 'Baseline',
        color: Color(0xFF0284C7),
        bgColor: Color(0xFFE0F2FE),
        borderColor: Color(0xFFBAE6FD),
        icon: Icons.radio_button_checked_rounded,
      );
    }
    final means = pts.map((p) => p.mean).toList();
    final cl = means.reduce((a, b) => a + b) / means.length;
    double varSum = 0.0;
    for (final v in means) {
      varSum += math.pow(v - cl, 2);
    }
    final spcSd = math.sqrt(varSum / (means.length - 1));
    if (spcSd < 1e-6) {
      return const _SpcHealth(
        label: 'In Control',
        color: Color(0xFF059669),
        bgColor: Color(0xFFECFDF5),
        borderColor: Color(0xFFA7F3D0),
        icon: Icons.check_circle_rounded,
      );
    }
    final ucl = cl + 3.0 * spcSd;
    final lcl = math.max(0.0, cl - 3.0 * spcSd);
    final warnHigh = cl + 2.0 * spcSd;
    final warnLow = math.max(0.0, cl - 2.0 * spcSd);

    int outOfControl = 0;
    int watchCount = 0;
    for (final m in means) {
      if (m > ucl || m < lcl) {
        outOfControl++;
      } else if (m > warnHigh || m < warnLow) {
        watchCount++;
      }
    }
    if (outOfControl > 0) {
      return _SpcHealth(
        label: 'Out of Control ($outOfControl)',
        color: const Color(0xFFDC2626),
        bgColor: const Color(0xFFFEF2F2),
        borderColor: const Color(0xFFFECACA),
        icon: Icons.error_rounded,
      );
    }
    if (watchCount > 0) {
      return const _SpcHealth(
        label: 'Watch Drift',
        color: Color(0xFFD97706),
        bgColor: Color(0xFFFFFBEB),
        borderColor: Color(0xFFFDE68A),
        icon: Icons.warning_amber_rounded,
      );
    }
    return const _SpcHealth(
      label: 'In Control',
      color: Color(0xFF059669),
      bgColor: Color(0xFFECFDF5),
      borderColor: Color(0xFFA7F3D0),
      icon: Icons.check_circle_rounded,
    );
  }

  String _fmtStat(double v) {
    if (v.abs() >= 1000) return NumberFormat('#,##0.0').format(v);
    if (v.abs() >= 10) return v.toStringAsFixed(1);
    return v.toStringAsFixed(2);
  }

  Widget _buildStatPill(String label, String value, Color accent) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9.0, vertical: 4.5),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(7.0),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 3.0,
            height: 16.0,
            decoration: BoxDecoration(
              color: accent,
              borderRadius: BorderRadius.circular(2.0),
            ),
          ),
          const SizedBox(width: 6.0),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: const TextStyle(
                  fontSize: 8.5,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF64748B),
                  letterSpacing: 0.3,
                ),
              ),
              Text(
                value,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                  color: accent == const Color(0xFF0284C7) ? const Color(0xFF0F172A) : accent,
                  fontFamily: 'JetBrainsMono',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSingleTestSpcCard(String testName, {bool isHero = false}) {
    final availableParams = _getParamsForTestType(testName);
    final activeParams = _getActiveParamsForTest(testName);
    final primaryParam = activeParams.isNotEmpty
        ? activeParams.first
        : (availableParams.isNotEmpty ? availableParams.first : '');

    final List<_MultiParamSeries> multiSeries = [];
    int sIdx = 0;
    for (final p in activeParams) {
      final sPts = _buildGroupPointsForTest(testName, p);
      final sColor = _seriesColors[sIdx % _seriesColors.length];
      multiSeries.add(_MultiParamSeries(
        paramName: p,
        color: sColor,
        points: sPts,
      ));
      sIdx++;
    }

    final pts = multiSeries.isNotEmpty ? multiSeries.first.points : <_TrendGroupPoint>[];
    final health = _evaluateSpcHealth(pts);

    double grandMean = 0;
    double grandSD = 0;
    double ucl = 0;
    double lcl = 0;
    if (pts.isNotEmpty) {
      final means = pts.map((p) => p.mean).toList();
      grandMean = means.reduce((a, b) => a + b) / means.length;
      grandSD = pts.map((p) => p.sd).reduce((a, b) => a + b) / pts.length;
      double varSum = 0.0;
      if (means.length > 1) {
        for (final v in means) {
          varSum += math.pow(v - grandMean, 2);
        }
        varSum /= (means.length - 1);
      }
      final spcSd = math.sqrt(varSum);
      ucl = grandMean + (3.0 * spcSd);
      lcl = math.max(0.0, grandMean - (3.0 * spcSd));
    }

    final isMulti = activeParams.length > 1;
    final int? activeHoverIdx = (isHero && _hoveredGroupIndex != null && _hoveredGroupIndex! < pts.length)
        ? _hoveredGroupIndex
        : null;
    final _TrendGroupPoint? hoveredPt = activeHoverIdx != null ? pts[activeHoverIdx] : null;

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: isHero ? 14.0 : 11.0,
        vertical: isHero ? 11.0 : 9.0,
      ),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12.0),
        border: Border.all(
          color: isHero ? const Color(0xFFBAE6FD) : const Color(0xFFE2E8F0),
          width: isHero ? 1.4 : 1.0,
        ),
        boxShadow: const [
          BoxShadow(color: Color(0x0D0F172A), blurRadius: 10, offset: Offset(0, 3)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Row 1: Test Name + Health Pill + Temp & Group Badges
          Row(
            children: [
              Container(
                padding: EdgeInsets.all(isHero ? 6.0 : 4.5),
                decoration: BoxDecoration(
                  color: const Color(0xFFE0F2FE),
                  borderRadius: BorderRadius.circular(7.0),
                ),
                child: Icon(Icons.show_chart_rounded, size: isHero ? 16.0 : 13.5, color: const Color(0xFF0284C7)),
              ),
              const SizedBox(width: 8.0),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      testName,
                      style: TextStyle(
                        color: const Color(0xFF0F172A),
                        fontSize: isHero ? 14.0 : 12.0,
                        fontWeight: FontWeight.w800,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (isHero && primaryParam.isNotEmpty)
                      Text(
                        isMulti
                            ? 'Comparing ${activeParams.length} metrics • $_selectedGroupBy'
                            : '$primaryParam • $_selectedGroupBy',
                        style: const TextStyle(
                          color: Color(0xFF64748B),
                          fontSize: 10.5,
                          fontWeight: FontWeight.w500,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
              ),
              // Plain-language Process Health Badge
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 3.0),
                decoration: BoxDecoration(
                  color: health.bgColor,
                  borderRadius: BorderRadius.circular(12.0),
                  border: Border.all(color: health.borderColor),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(health.icon, size: 12.0, color: health.color),
                    const SizedBox(width: 4.0),
                    Text(
                      health.label,
                      style: TextStyle(
                        color: health.color,
                        fontSize: 10.0,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6.0),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 3.0),
                decoration: BoxDecoration(
                  color: const Color(0xFFF1F5F9),
                  borderRadius: BorderRadius.circular(6.0),
                  border: Border.all(color: const Color(0xFFCBD5E1)),
                ),
                child: Text(
                  _selectedTemp == 'All Temps' ? 'All Temps' : _selectedTemp,
                  style: const TextStyle(
                    color: Color(0xFF334155),
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 6.0),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 3.0),
                decoration: BoxDecoration(
                  color: const Color(0xFFE0F2FE),
                  borderRadius: BorderRadius.circular(6.0),
                ),
                child: Text(
                  '${pts.length} ${_isDailyTest ? "grp" : "lots"}',
                  style: const TextStyle(
                    color: Color(0xFF0369A1),
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 7.0),

          // Row 2: Parameter selection chips (clean light style)
          if (availableParams.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 7.0),
              child: Wrap(
                spacing: 5.0,
                runSpacing: 4.0,
                children: availableParams.map((p) {
                  final isSelected = activeParams.contains(p);
                  final idx = activeParams.toList().indexOf(p);
                  final seriesColor = isSelected ? _seriesColors[idx % _seriesColors.length] : const Color(0xFF64748B);
                  return InkWell(
                    onTap: () {
                      setState(() {
                        _hoveredGroupIndex = null;
                        final currentSet = Set<String>.from(_getActiveParamsForTest(testName));
                        if (isSelected) {
                          if (currentSet.length > 1) {
                            currentSet.remove(p);
                          }
                        } else {
                          currentSet.add(p);
                        }
                        _testActiveParams[testName] = currentSet;
                      });
                    },
                    borderRadius: BorderRadius.circular(6.0),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7.5, vertical: 3.0),
                      decoration: BoxDecoration(
                        color: isSelected ? seriesColor.withOpacity(0.12) : const Color(0xFFF8FAFC),
                        borderRadius: BorderRadius.circular(6.0),
                        border: Border.all(
                          color: isSelected ? seriesColor : const Color(0xFFCBD5E1),
                          width: isSelected ? 1.2 : 0.9,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 6.5,
                            height: 6.5,
                            decoration: BoxDecoration(
                              color: isSelected ? seriesColor : Colors.transparent,
                              shape: BoxShape.circle,
                              border: Border.all(color: seriesColor, width: 1.2),
                            ),
                          ),
                          const SizedBox(width: 4.5),
                          Text(
                            p,
                            style: TextStyle(
                              color: isSelected ? const Color(0xFF0F172A) : const Color(0xFF475569),
                              fontSize: 10.0,
                              fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                            ),
                          ),
                          if (isSelected && activeParams.length > 1) ...[
                            const SizedBox(width: 3.5),
                            Icon(Icons.close, size: 10.0, color: seriesColor),
                          ],
                        ],
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),

          // Row 3: Executive Telemetry Strip (Hero) or Compact Stats Line (Grid)
          if (isHero && isMulti && multiSeries.any((s) => s.points.isNotEmpty))
            Padding(
              padding: const EdgeInsets.only(bottom: 8.0),
              child: Wrap(
                spacing: 8.0,
                runSpacing: 6.0,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: multiSeries.where((s) => s.points.isNotEmpty).map((s) {
                  final avg = s.points.map((p) => p.mean).reduce((a, b) => a + b) / s.points.length;
                  return _buildStatPill(s.paramName.toUpperCase(), _fmtStat(avg), s.color);
                }).toList(),
              ),
            )
          else if (isHero && !isMulti && pts.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8.0),
              child: Wrap(
                spacing: 8.0,
                runSpacing: 6.0,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _buildStatPill('MEAN (x̄)', _fmtStat(grandMean), const Color(0xFF0284C7)),
                  _buildStatPill('UCL (+3σ)', _fmtStat(ucl), const Color(0xFFDC2626)),
                  _buildStatPill('LCL (−3σ)', _fmtStat(lcl), const Color(0xFFDC2626)),
                  _buildStatPill('AVG SD (σ)', _fmtStat(grandSD), const Color(0xFF7C3AED)),
                  if (hoveredPt != null)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 5.0),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0F172A),
                        borderRadius: BorderRadius.circular(7.0),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.my_location_rounded, size: 12.0, color: Color(0xFF38BDF8)),
                          const SizedBox(width: 6.0),
                          Text(
                            '${hoveredPt.label}:  Mean ${_fmtStat(hoveredPt.mean)}  •  Range ${_fmtStat(hoveredPt.min)}–${_fmtStat(hoveredPt.max)}  •  SD ${_fmtStat(hoveredPt.sd)}  (${hoveredPt.subLabel})',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                              fontFamily: 'JetBrainsMono',
                            ),
                          ),
                        ],
                      ),
                    )
                  else
                    const Text(
                      'Hover or click any point to inspect exact values',
                      style: TextStyle(color: Color(0xFF94A3B8), fontSize: 10.0, fontStyle: FontStyle.italic),
                    ),
                ],
              ),
            )
          else if (!isMulti && pts.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 4.0),
              child: Row(
                children: [
                  Text(
                    'x̄ ${_fmtStat(grandMean)}',
                    style: const TextStyle(color: Color(0xFF0284C7), fontSize: 10.0, fontWeight: FontWeight.w800, fontFamily: 'JetBrainsMono'),
                  ),
                  const SizedBox(width: 8.0),
                  Text(
                    'UCL ${_fmtStat(ucl)}',
                    style: const TextStyle(color: Color(0xFFDC2626), fontSize: 9.5, fontWeight: FontWeight.w600, fontFamily: 'JetBrainsMono'),
                  ),
                  const SizedBox(width: 6.0),
                  Text(
                    'LCL ${_fmtStat(lcl)}',
                    style: const TextStyle(color: Color(0xFFDC2626), fontSize: 9.5, fontWeight: FontWeight.w600, fontFamily: 'JetBrainsMono'),
                  ),
                  const SizedBox(width: 6.0),
                  Text(
                    'SD ${_fmtStat(grandSD)}',
                    style: const TextStyle(color: Color(0xFF7C3AED), fontSize: 9.5, fontWeight: FontWeight.w700, fontFamily: 'JetBrainsMono'),
                  ),
                ],
              ),
            ),

          // Main Interactive Chart Area (Split Mean/Control-Zone + Dedicated SD Bar Strip)
          Expanded(
            child: pts.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.insert_chart_outlined_rounded, size: 32.0, color: Color(0xFFCBD5E1)),
                        const SizedBox(height: 6.0),
                        Text(
                          'No readings for "$primaryParam"\nunder $_selectedGroupBy (${_selectedCaliber == 'All' ? 'All Calibers' : _selectedCaliber})',
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Color(0xFF64748B), fontSize: 11.0),
                        ),
                      ],
                    ),
                  )
                : LayoutBuilder(
                    builder: (context, chartConstraints) {
                      void updateHover(Offset localPos) {
                        if (!isHero || pts.isEmpty) return;
                        const double padLeft = 58.0;
                        const double padRight = 96.0;
                        final double xInset = pts.length == 1 ? 0.0 : 24.0;
                        final double plotW = math.max(1.0, chartConstraints.maxWidth - padLeft - padRight - xInset * 2);
                        final double rel = ((localPos.dx - (padLeft + xInset)) / plotW).clamp(0.0, 1.0);
                        final int idx = pts.length == 1 ? 0 : (rel * (pts.length - 1)).round().clamp(0, pts.length - 1);
                        if (_hoveredGroupIndex != idx) {
                          setState(() => _hoveredGroupIndex = idx);
                        }
                      }

                      return MouseRegion(
                        onHover: (ev) => updateHover(ev.localPosition),
                        onExit: (_) {
                          if (_hoveredGroupIndex != null) {
                            setState(() => _hoveredGroupIndex = null);
                          }
                        },
                        child: GestureDetector(
                          onTapDown: (d) => updateHover(d.localPosition),
                          child: CustomPaint(
                            size: Size(chartConstraints.maxWidth, chartConstraints.maxHeight),
                            painter: _MultiMetricTrendPainter(
                              points: pts,
                              paramLabel: primaryParam,
                              showMean: _showMean,
                              showMax: _showMax,
                              showMin: _showMin,
                              showSD: _showSD,
                              multiSeries: multiSeries,
                              hoveredIndex: activeHoverIdx,
                              isHero: isHero,
                            ),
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

  Widget _buildSparklineSwitcherCard(String testName, {required bool isActive, bool compact = false}) {
    final availableParams = _getParamsForTestType(testName);
    final activeParams = _getActiveParamsForTest(testName);
    final primaryParam = activeParams.isNotEmpty
        ? activeParams.first
        : (availableParams.isNotEmpty ? availableParams.first : '');
    final pts = primaryParam.isNotEmpty ? _buildGroupPointsForTest(testName, primaryParam) : <_TrendGroupPoint>[];
    final health = _evaluateSpcHealth(pts);

    double grandMean = 0;
    double grandSD = 0;
    if (pts.isNotEmpty) {
      grandMean = pts.map((p) => p.mean).reduce((a, b) => a + b) / pts.length;
      grandSD = pts.map((p) => p.sd).reduce((a, b) => a + b) / pts.length;
    }

    return InkWell(
      onTap: () {
        setState(() {
          _focusedTest = testName;
          _hoveredGroupIndex = null;
        });
      },
      borderRadius: BorderRadius.circular(11.0),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 11.0, vertical: 9.0),
        decoration: BoxDecoration(
          color: isActive ? const Color(0xFFF0F9FF) : Colors.white,
          borderRadius: BorderRadius.circular(11.0),
          border: Border.all(
            color: isActive ? const Color(0xFF0284C7) : const Color(0xFFE2E8F0),
            width: isActive ? 1.8 : 1.0,
          ),
          boxShadow: isActive
              ? const [BoxShadow(color: Color(0x180284C7), blurRadius: 8, offset: Offset(0, 2))]
              : const [BoxShadow(color: Color(0x080F172A), blurRadius: 4, offset: Offset(0, 1))],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 3.5,
                  height: 15.0,
                  decoration: BoxDecoration(
                    color: isActive ? const Color(0xFF0284C7) : health.color,
                    borderRadius: BorderRadius.circular(2.0),
                  ),
                ),
                const SizedBox(width: 6.0),
                Expanded(
                  child: Text(
                    testName,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                      color: isActive ? const Color(0xFF0369A1) : const Color(0xFF0F172A),
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6.0, vertical: 2.0),
                  decoration: BoxDecoration(
                    color: health.bgColor,
                    borderRadius: BorderRadius.circular(10.0),
                    border: Border.all(color: health.borderColor),
                  ),
                  child: Text(
                    health.label.startsWith('Out of Control') ? 'Alert' : health.label,
                    style: TextStyle(
                      fontSize: 8.5,
                      fontWeight: FontWeight.w800,
                      color: health.color,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 2.0),
            Text(
              primaryParam,
              style: const TextStyle(fontSize: 9.5, color: Color(0xFF64748B), fontWeight: FontWeight.w500),
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 5.0),
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(
                  pts.isEmpty ? '—' : _fmtStat(grandMean),
                  style: const TextStyle(
                    fontSize: 15.0,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF0F172A),
                    fontFamily: 'JetBrainsMono',
                  ),
                ),
                const SizedBox(width: 6.0),
                if (pts.isNotEmpty)
                  Text(
                    'SD ${_fmtStat(grandSD)}',
                    style: const TextStyle(
                      fontSize: 9.5,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF7C3AED),
                      fontFamily: 'JetBrainsMono',
                    ),
                  ),
                const Spacer(),
                Text(
                  '${pts.length} grp',
                  style: const TextStyle(fontSize: 9.0, color: Color(0xFF94A3B8), fontWeight: FontWeight.w600),
                ),
              ],
            ),
            const SizedBox(height: 6.0),
            Expanded(
              child: pts.isEmpty
                  ? const Center(
                      child: Text(
                        'No readings',
                        style: TextStyle(fontSize: 9.5, color: Color(0xFF94A3B8)),
                      ),
                    )
                  : CustomPaint(
                      size: Size.infinite,
                      painter: _MiniSparklinePainter(
                        points: pts,
                        accentColor: isActive ? const Color(0xFF0284C7) : health.color,
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeroMasterLayout() {
    final String activeTest = (_focusedTest != null && _selectedTests.contains(_focusedTest))
        ? _focusedTest!
        : _selectedTests.first;

    if (_selectedTests.length == 1) {
      return _buildSingleTestSpcCard(activeTest, isHero: true);
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final bool useSideRail = constraints.maxWidth >= 900;

        if (useSideRail) {
          final double railWidth = (constraints.maxWidth * 0.25).clamp(245.0, 315.0);
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: _buildSingleTestSpcCard(activeTest, isHero: true),
              ),
              const SizedBox(width: 12.0),
              SizedBox(
                width: railWidth,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(left: 2.0, bottom: 6.0),
                      child: Row(
                        children: [
                          const Icon(Icons.touch_app_rounded, size: 13.0, color: Color(0xFF0284C7)),
                          const SizedBox(width: 5.0),
                          Text(
                            'SWITCH TEST (${_selectedTests.length})',
                            style: const TextStyle(
                              fontSize: 10.0,
                              fontWeight: FontWeight.w800,
                              color: Color(0xFF475569),
                              letterSpacing: 0.45,
                            ),
                          ),
                        ],
                      ),
                    ),
                    for (int i = 0; i < _selectedTests.length; i++) ...[
                      if (i > 0) const SizedBox(height: 8.0),
                      Expanded(
                        child: _buildSparklineSwitcherCard(
                          _selectedTests[i],
                          isActive: _selectedTests[i] == activeTest,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          );
        }

        // Narrower screens: compact horizontal sparkline strip above Hero Master chart
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: 118.0,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: _selectedTests.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8.0),
                itemBuilder: (_, i) => SizedBox(
                  width: 220.0,
                  child: _buildSparklineSwitcherCard(
                    _selectedTests[i],
                    isActive: _selectedTests[i] == activeTest,
                    compact: true,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10.0),
            Expanded(
              child: _buildSingleTestSpcCard(activeTest, isHero: true),
            ),
          ],
        );
      },
    );
  }

  Widget _buildTestsGrid() {
    if (_selectedTests.isEmpty) {
      return const Center(
        child: Text(
          'No test selected. Please select up to 4 tests above.',
          style: TextStyle(color: Color(0xFF64748B)),
        ),
      );
    }

    if (!_isGridView) {
      return _buildHeroMasterLayout();
    }

    if (_selectedTests.length == 1) {
      return _buildSingleTestSpcCard(_selectedTests[0], isHero: true);
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final double availableHeight = constraints.maxHeight;
        final double availableWidth = constraints.maxWidth;
        final int count = _selectedTests.length;

        final bool isHeightConstrained = availableHeight.isFinite && (availableHeight / count < 260.0);
        final bool canUse2Cols = availableWidth >= 800 && count >= 2;

        if (canUse2Cols) {
          final rows = <Widget>[];
          for (int i = 0; i < count; i += 2) {
            final card1 = _buildSingleTestSpcCard(_selectedTests[i]);
            Widget? card2;
            if (i + 1 < count) {
              card2 = _buildSingleTestSpcCard(_selectedTests[i + 1]);
            }
            if (rows.isNotEmpty) rows.add(const SizedBox(height: 10.0));

            if (isHeightConstrained) {
              rows.add(
                SizedBox(
                  height: 310.0,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: card1),
                      const SizedBox(width: 10.0),
                      Expanded(child: card2 ?? const SizedBox.shrink()),
                    ],
                  ),
                ),
              );
            } else {
              rows.add(
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: card1),
                      const SizedBox(width: 10.0),
                      Expanded(child: card2 ?? const SizedBox.shrink()),
                    ],
                  ),
                ),
              );
            }
          }

          if (isHeightConstrained) {
            return SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: rows,
              ),
            );
          } else {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: rows,
            );
          }
        }

        if (isHeightConstrained) {
          return SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (int i = 0; i < count; i++) ...[
                  if (i > 0) const SizedBox(height: 10.0),
                  SizedBox(
                    height: 290.0,
                    child: _buildSingleTestSpcCard(_selectedTests[i]),
                  ),
                ],
              ],
            ),
          );
        }

        final children = <Widget>[];
        for (int i = 0; i < count; i++) {
          if (i > 0) children.add(const SizedBox(height: 10.0));
          children.add(Expanded(child: _buildSingleTestSpcCard(_selectedTests[i])));
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        );
      },
    );
  }

  String get selectedCaliberLabel => _selectedCaliber == 'All' ? 'All Calibers' : _selectedCaliber;

  void _exportTrendReport([List<_TrendGroupPoint>? customPoints]) {
    final points = customPoints ?? () {
      final List<_TrendGroupPoint> all = [];
      for (final t in _selectedTests) {
        final activeParams = _getActiveParamsForTest(t);
        final activeP = activeParams.isNotEmpty ? activeParams.first : '';
        all.addAll(_buildGroupPointsForTest(t, activeP));
      }
      return all;
    }();

    final double overallMin = points.map((p) => p.min).reduce(math.min);
    final double overallMax = points.map((p) => p.max).reduce(math.max);
    final double grandMean = points.map((p) => p.mean).reduce((a, b) => a + b) / points.length;
    final double grandSD = points.map((p) => p.sd).reduce((a, b) => a + b) / points.length;
    final double ucl = grandMean + (3 * grandSD);
    final double lcl = math.max(0.0, grandMean - (3 * grandSD));
    final String genDate = DateFormat('yyyy-MM-dd HH:mm:ss').format(DateTime.now());

    final tableRows = StringBuffer();
    for (var p in points) {
      final range = p.max - p.min;

      tableRows.write('''
        <tr>
          <td style="font-weight: bold; color: #1e293b;">${p.label}</td>
          <td>${p.subLabel}</td>
          <td style="font-family: monospace;">${p.min.toStringAsFixed(2)}</td>
          <td style="font-family: monospace;">${p.max.toStringAsFixed(2)}</td>
          <td style="font-family: monospace; font-weight: bold; color: #0284c7;">${p.mean.toStringAsFixed(2)}</td>
          <td style="font-family: monospace;">${range.toStringAsFixed(2)}</td>
          <td style="font-family: monospace; color: #8b5cf6;">${p.sd.toStringAsFixed(2)}</td>
        </tr>
      ''');
    }

    final html = '''
<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8">
  <title>SPC Statistical Trend Report - $_selectedParam</title>
  <style>
    body { font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Arial, sans-serif; margin: 24px; color: #1e293b; background: #ffffff; }
    .header-box { border-bottom: 2px solid #0284c7; padding-bottom: 16px; margin-bottom: 20px; }
    .title { font-size: 22px; font-weight: 800; color: #0f172a; margin: 0; }
    .subtitle { font-size: 13px; color: #64748b; margin-top: 4px; }
    .meta-grid { display: grid; grid-template-columns: repeat(4, 1fr); gap: 12px; margin-bottom: 24px; background: #f8fafc; padding: 14px; border-radius: 8px; border: 1px solid #e2e8f0; }
    .meta-item { font-size: 12px; }
    .meta-label { color: #64748b; font-weight: 600; text-transform: uppercase; font-size: 10px; }
    .meta-value { color: #0f172a; font-weight: bold; font-size: 14px; margin-top: 2px; }
    .kpi-cards { display: grid; grid-template-columns: repeat(4, 1fr); gap: 14px; margin-bottom: 24px; }
    .kpi-card { background: #f0f9ff; border: 1px solid #bae6fd; border-radius: 8px; padding: 12px 16px; text-align: center; }
    .kpi-val { font-size: 20px; font-weight: 800; color: #0284c7; }
    .kpi-lbl { font-size: 11px; font-weight: 600; color: #0369a1; text-transform: uppercase; margin-top: 2px; }
    table { width: 100%; border-collapse: collapse; font-size: 12px; margin-top: 10px; }
    th { background: #0f172a; color: #ffffff; text-align: left; padding: 10px 12px; font-weight: 600; font-size: 11px; text-transform: uppercase; }
    td { padding: 8px 12px; border-bottom: 1px solid #e2e8f0; }
    tr:nth-child(even) { background-color: #f8fafc; }
    .footer { margin-top: 30px; border-top: 1px solid #e2e8f0; padding-top: 12px; font-size: 11px; color: #94a3b8; display: flex; justify-content: space-between; }
    @media print {
      body { margin: 10mm; }
      .no-print { display: none; }
    }
  </style>
</head>
<body>
  <div class="header-box">
    <div class="title">OMPC BALLISTIC AERODATA - STATISTICAL PROCESS CONTROL (SPC)</div>
    <div class="subtitle">${_isDailyTest ? 'Hopper' : 'Lot'} Trend Analysis Report • Parameter: <strong>$_selectedParam</strong></div>
  </div>

  <div class="meta-grid">
    <div class="meta-item">
      <div class="meta-label">Caliber Specification</div>
      <div class="meta-value">$_selectedCaliber</div>
    </div>
    <div class="meta-item">
      <div class="meta-label">Test Type</div>
      <div class="meta-value">$_selectedTestType</div>
    </div>
    <div class="meta-item">
      <div class="meta-label">Grouping Mode</div>
      <div class="meta-value">$_selectedGroupBy</div>
    </div>
    <div class="meta-item">
      <div class="meta-label">Report Generated</div>
      <div class="meta-value">$genDate</div>
    </div>
  </div>

  <div class="kpi-cards">
    <div class="kpi-card">
      <div class="kpi-val">${grandMean.toStringAsFixed(2)}</div>
      <div class="kpi-lbl">Grand Process Mean</div>
    </div>
    <div class="kpi-card">
      <div class="kpi-val">${grandSD.toStringAsFixed(2)}</div>
      <div class="kpi-lbl">Average Std Deviation (SD)</div>
    </div>
    <div class="kpi-card">
      <div class="kpi-val">${overallMin.toStringAsFixed(2)} - ${overallMax.toStringAsFixed(2)}</div>
      <div class="kpi-lbl">Extreme Min / Max</div>
    </div>
    <div class="kpi-card">
      <div class="kpi-val">${lcl.toStringAsFixed(2)} / ${ucl.toStringAsFixed(2)}</div>
      <div class="kpi-lbl">Control Limits (LCL / UCL)</div>
    </div>
  </div>

  <table>
    <thead>
      <tr>
        <th>Group Identifier</th>
        <th>Sample Detail</th>
        <th>Min</th>
        <th>Max</th>
        <th>Mean</th>
        <th>Range</th>
        <th>SD</th>
      </tr>
    </thead>
    <tbody>
      ${tableRows.toString()}
    </tbody>
  </table>

  <div class="footer">
    <span>Confidential Quality Assurance Document • OMPC Ballistic Metrology</span>
    <span>Total Groups Evaluated: ${points.length}</span>
  </div>
</body>
</html>
''';

    ReportHelper.instance.printHtml(htmlContent: html);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Exported SPC Trend Report for "$_selectedCaliber" - "$_selectedParam" (${points.length} groups).'),
        backgroundColor: const Color(0xFF0284C7),
      ),
    );
  }

  Widget _buildMetricChip(String label, bool isSelected, Color color, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6.0),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7.0, vertical: 4.0),
        decoration: BoxDecoration(
          color: isSelected ? color.withValues(alpha: 0.12) : const Color(0xFFF8FAFC),
          borderRadius: BorderRadius.circular(6.0),
          border: Border.all(
            color: isSelected ? color : const Color(0xFFCBD5E1),
            width: isSelected ? 1.3 : 1.0,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 6.5,
              height: 6.5,
              decoration: BoxDecoration(
                color: isSelected ? color : const Color(0xFF94A3B8),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 4.5),
            Text(
              label,
              style: TextStyle(
                color: isSelected ? color : const Color(0xFF64748B),
                fontSize: 10.5,
                fontWeight: isSelected ? FontWeight.w800 : FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLegendItem(String label, Color color) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 11.0,
          height: 3.0,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(1.5),
          ),
        ),
        const SizedBox(width: 4.5),
        Text(
          label,
          style: const TextStyle(color: Color(0xFF475569), fontSize: 10.5, fontWeight: FontWeight.w600),
        ),
      ],
    );
  }

  Widget _buildDropdown({
    required String label,
    required String value,
    required List<String> items,
    required ValueChanged<String?> onChanged,
  }) {
    final safeValue = items.contains(value) ? value : items.first;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (label.isNotEmpty) ...[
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
        ],
        Container(
          height: 28.0,
          padding: const EdgeInsets.symmetric(horizontal: 8.0),
          decoration: BoxDecoration(
            color: const Color(0xFFF8FAFC),
            borderRadius: BorderRadius.circular(6.0),
            border: Border.all(color: const Color(0xFFCBD5E1)),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: safeValue,
              dropdownColor: Colors.white,
              icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 15.0, color: Color(0xFF475569)),
              style: const TextStyle(color: Color(0xFF0F172A), fontSize: 11.0, fontWeight: FontWeight.w700),
              isDense: true,
              items: items
                  .map((i) => DropdownMenuItem<String>(
                        value: i,
                        child: Text(i, overflow: TextOverflow.ellipsis),
                      ))
                  .toList(),
              onChanged: onChanged,
            ),
          ),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Data models
// ─────────────────────────────────────────────────────────────────────────────
class _RecordMetric {
  final double mean;
  final double min;
  final double max;
  final double sd;

  _RecordMetric({
    required this.mean,
    required this.min,
    required this.max,
    required this.sd,
  });
}

class _TrendGroupPoint {
  final int index;
  final String label;
  final String subLabel;
  final double min;
  final double max;
  final double mean;
  final double sd;
  final int recordCount;

  _TrendGroupPoint({
    required this.index,
    required this.label,
    required this.subLabel,
    required this.min,
    required this.max,
    required this.mean,
    required this.sd,
    required this.recordCount,
  });
}

class _MultiParamSeries {
  final String paramName;
  final Color color;
  final List<_TrendGroupPoint> points;

  _MultiParamSeries({
    required this.paramName,
    required this.color,
    required this.points,
  });
}


class _SpcHealth {
  final String label;
  final Color color;
  final Color bgColor;
  final Color borderColor;
  final IconData icon;

  const _SpcHealth({
    required this.label,
    required this.color,
    required this.bgColor,
    required this.borderColor,
    required this.icon,
  });
}

// ─────────────────────────────────────────────────────────────────────────────
// Executive Light Split-Axis SPC CustomPainter
//   Top Panel: Mean, Min–Max Dispersion Ribbon, Soft ±3σ Safe Control Zone,
//              Non-Overlapping Right-Edge Control Limit Badges, Hover Callout
//   Bottom Panel (when SD enabled): Dedicated Std Deviation (σ) Bar Sub-Chart
//              with its own independent 0 → maxSD scale so SD NEVER flattens
//              Pressure / Velocity / Force trends.
// ─────────────────────────────────────────────────────────────────────────────
class _MultiMetricTrendPainter extends CustomPainter {
  final List<_TrendGroupPoint> points;
  final String paramLabel;
  final bool showMean;
  final bool showMax;
  final bool showMin;
  final bool showSD;
  final List<_MultiParamSeries>? multiSeries;
  final int? hoveredIndex;
  final bool isHero;

  _MultiMetricTrendPainter({
    required this.points,
    required this.paramLabel,
    required this.showMean,
    required this.showMax,
    required this.showMin,
    required this.showSD,
    this.multiSeries,
    this.hoveredIndex,
    this.isHero = false,
  });

  static const _gridColor = Color(0xFFE2E8F0);
  static const _axisLabelColor = Color(0xFF64748B);
  static const _colorMean = Color(0xFF0284C7); // Executive Sky Blue
  static const _colorMax = Color(0xFFD97706); // Warm Amber
  static const _colorMin = Color(0xFF059669); // Emerald
  static const _colorSD = Color(0xFF7C3AED); // Vivid Violet
  static const _colorLimit = Color(0xFFDC2626); // Crimson

  @override
  void paint(Canvas canvas, Size size) {
    if (multiSeries != null && multiSeries!.length > 1) {
      _paintMultiSeries(canvas, size);
      return;
    }

    if (points.isEmpty) return;

    final double padLeft = isHero ? 58.0 : 48.0;
    final double padRight = isHero ? 96.0 : 76.0;
    final double padTop = isHero ? 18.0 : 14.0;
    final double padBottom = isHero ? 36.0 : 30.0;

    final bool drawSdPanel = showSD && size.height >= 170.0;
    final double totalInnerH = size.height - padTop - padBottom;
    if (totalInnerH <= 24.0 || size.width - padLeft - padRight <= 24.0) return;

    final double sdGap = drawSdPanel ? (isHero ? 22.0 : 16.0) : 0.0;
    final double sdHeight = drawSdPanel ? (totalInnerH * (isHero ? 0.24 : 0.22)).clamp(42.0, 96.0) : 0.0;
    final double mainHeight = totalInnerH - sdHeight - sdGap;

    final chartRect = Rect.fromLTWH(
      padLeft,
      padTop,
      size.width - padLeft - padRight,
      mainHeight,
    );
    final Rect? sdRect = drawSdPanel
        ? Rect.fromLTWH(
            padLeft,
            chartRect.bottom + sdGap,
            chartRect.width,
            sdHeight,
          )
        : null;

    // ─── Statistical Process Control Limits (CL, UCL, LCL) ───────────
    final meanValues = points.map((p) => p.mean).toList();
    final clVal = meanValues.reduce((a, b) => a + b) / meanValues.length;
    double varSum = 0.0;
    if (meanValues.length > 1) {
      for (final v in meanValues) {
        varSum += math.pow(v - clVal, 2);
      }
      varSum /= (meanValues.length - 1);
    }
    final spcSd = math.sqrt(varSum);
    final uclVal = clVal + (3.0 * spcSd);
    final lclVal = math.max(0.0, clVal - (3.0 * spcSd));

    // ─── Primary Y-Axis Scale (STRICTLY excludes SD so variation is crystal clear!) ──
    final List<double> mainValues = [];
    for (final p in points) {
      if (showMean) mainValues.add(p.mean);
      if (showMax) mainValues.add(p.max);
      if (showMin) mainValues.add(p.min);
    }
    if (mainValues.isEmpty) {
      for (final p in points) {
        mainValues.add(p.mean);
      }
    }
    if (points.length > 1 && spcSd > 0) {
      mainValues.add(uclVal);
      mainValues.add(lclVal);
    }

    double minVal = mainValues.reduce(math.min);
    double maxVal = mainValues.reduce(math.max);
    if ((maxVal - minVal).abs() < 1e-6) {
      final delta = maxVal.abs() > 10 ? maxVal.abs() * 0.05 : 1.0;
      minVal -= delta;
      maxVal += delta;
    }
    final valRange = maxVal - minVal;
    final paddedMin = minVal - valRange * 0.14;
    final paddedMax = maxVal + valRange * 0.16;
    final paddedRange = paddedMax - paddedMin;

    double toY(double v) =>
        chartRect.bottom - ((v - paddedMin) / paddedRange) * chartRect.height;
    final double xInset = points.length == 1 ? 0.0 : (isHero ? 24.0 : 16.0);
    double toX(int i) => points.length == 1
        ? chartRect.center.dx
        : (chartRect.left + xInset) + (i / (points.length - 1)) * math.max(1.0, chartRect.width - xInset * 2);

    // ─── Light Plot Canvas Frame & Horizontal Grid ───────────────────
    canvas.drawRRect(
      RRect.fromRectAndRadius(chartRect, const Radius.circular(6.0)),
      Paint()..color = const Color(0xFFFAFCFF),
    );

    final gridPaint = Paint()
      ..color = _gridColor
      ..strokeWidth = 0.9;
    final int gridLines = isHero ? 5 : 4;
    final axisStyle = TextStyle(
      color: _axisLabelColor,
      fontSize: isHero ? 9.5 : 8.5,
      fontWeight: FontWeight.w500,
      fontFamily: 'JetBrainsMono',
    );
    final tp = TextPainter(textDirection: TextDirection.ltr);

    for (int g = 0; g <= gridLines; g++) {
      final frac = g / gridLines;
      final y = chartRect.top + frac * chartRect.height;
      canvas.drawLine(Offset(chartRect.left, y), Offset(chartRect.right, y), gridPaint);
      final labelVal = paddedMax - frac * paddedRange;
      tp.text = TextSpan(text: _formatVal(labelVal), style: axisStyle);
      tp.layout();
      tp.paint(canvas, Offset(chartRect.left - tp.width - 7.0, y - tp.height / 2));
    }

    // ─── Soft Emerald Safe Control Zone (±3σ Band) ───────────────────
    if (points.length > 1 && spcSd > 0) {
      final yUcl = toY(uclVal).clamp(chartRect.top, chartRect.bottom);
      final yLcl = toY(lclVal).clamp(chartRect.top, chartRect.bottom);
      if ((yLcl - yUcl).abs() > 2.0) {
        canvas.drawRect(
          Rect.fromLTRB(chartRect.left, math.min(yUcl, yLcl), chartRect.right, math.max(yUcl, yLcl)),
          Paint()..color = const Color(0xFF10B981).withOpacity(0.065),
        );
      }

      // Subtle ±2σ warning lines
      void drawSubtleDash(double val, Color color) {
        final y = toY(val);
        if (y < chartRect.top || y > chartRect.bottom) return;
        double x = chartRect.left;
        final p = Paint()
          ..color = color
          ..strokeWidth = 0.8;
        while (x < chartRect.right) {
          canvas.drawLine(Offset(x, y), Offset(math.min(x + 3.0, chartRect.right), y), p);
          x += 7.0;
        }
      }

      drawSubtleDash(clVal + 2.0 * spcSd, const Color(0xFFF59E0B).withOpacity(0.32));
      drawSubtleDash(math.max(0.0, clVal - 2.0 * spcSd), const Color(0xFFF59E0B).withOpacity(0.32));
    }

    // ─── Smooth Min–Max Dispersion Ribbon ────────────────────────────
    if (showMin && showMax && points.length > 1) {
      final bandPath = Path();
      for (int i = 0; i < points.length; i++) {
        final pt = Offset(toX(i), toY(points[i].max));
        if (i == 0) {
          bandPath.moveTo(pt.dx, pt.dy);
        } else {
          final prev = Offset(toX(i - 1), toY(points[i - 1].max));
          bandPath.cubicTo(
            prev.dx + (pt.dx - prev.dx) / 3,
            prev.dy,
            pt.dx - (pt.dx - prev.dx) / 3,
            pt.dy,
            pt.dx,
            pt.dy,
          );
        }
      }
      for (int i = points.length - 1; i >= 0; i--) {
        final pt = Offset(toX(i), toY(points[i].min));
        if (i == points.length - 1) {
          bandPath.lineTo(pt.dx, pt.dy);
        } else {
          final prev = Offset(toX(i + 1), toY(points[i + 1].min));
          bandPath.cubicTo(
            prev.dx + (pt.dx - prev.dx) / 3,
            prev.dy,
            pt.dx - (pt.dx - prev.dx) / 3,
            pt.dy,
            pt.dx,
            pt.dy,
          );
        }
      }
      bandPath.close();
      canvas.drawPath(
        bandPath,
        Paint()..color = const Color(0xFF0284C7).withOpacity(0.09),
      );
    }

    // ─── Dashed Control Lines + Clean Right-Margin Non-Overlapping Badges ──
    if (points.length > 1) {
      final List<_LimitBadge> badges = [];
      void drawControlLine(double val, Color color, String shortLabel) {
        final y = toY(val);
        if (y < chartRect.top - 1 || y > chartRect.bottom + 1) return;
        double x = chartRect.left;
        final paint = Paint()
          ..color = color.withOpacity(0.8)
          ..strokeWidth = shortLabel == 'CL' ? 1.3 : 1.15;
        while (x < chartRect.right) {
          canvas.drawLine(Offset(x, y), Offset(math.min(x + 5.0, chartRect.right), y), paint);
          x += 9.0;
        }
        badges.add(_LimitBadge(y: y, color: color, text: '$shortLabel ${_formatVal(val)}'));
      }

      if (spcSd > 0) {
        drawControlLine(uclVal, _colorLimit, 'UCL');
        drawControlLine(clVal, _colorMean, 'CL');
        drawControlLine(lclVal, _colorLimit, 'LCL');
      } else {
        drawControlLine(clVal, _colorMean, 'CL');
      }

      // Prevent vertical badge overlap in the right margin
      badges.sort((a, b) => a.y.compareTo(b.y));
      double lastBottom = chartRect.top - 6.0;
      for (final b in badges) {
        final tpBadge = TextPainter(
          text: TextSpan(
            text: b.text,
            style: TextStyle(
              color: b.color,
              fontSize: isHero ? 8.8 : 7.8,
              fontWeight: FontWeight.w800,
              fontFamily: 'JetBrainsMono',
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();

        final pillH = tpBadge.height + 4.0;
        double drawTop = b.y - pillH / 2;
        if (drawTop < lastBottom + 2.0) {
          drawTop = lastBottom + 2.0;
        }
        if (drawTop + pillH > chartRect.bottom + 4.0) {
          drawTop = chartRect.bottom + 4.0 - pillH;
        }
        lastBottom = drawTop + pillH;

        final pillRect = RRect.fromRectAndRadius(
          Rect.fromLTWH(chartRect.right + 6.0, drawTop, tpBadge.width + 8.0, pillH),
          const Radius.circular(4.0),
        );
        canvas.drawRRect(pillRect, Paint()..color = b.color.withOpacity(0.10));
        canvas.drawRRect(
          pillRect,
          Paint()
            ..color = b.color.withOpacity(0.45)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 0.8,
        );
        tpBadge.paint(canvas, Offset(chartRect.right + 10.0, drawTop + 2.0));
      }
    }

    // ─── Draw Series Curves ──────────────────────────────────────────
    void drawSeries(
      List<double> values,
      Color color, {
      double strokeWidth = 2.0,
      bool showDots = true,
      bool showValueLabels = false,
      bool highlightOutOfControl = false,
    }) {
      if (values.isEmpty) return;
      final pts = [for (int i = 0; i < values.length; i++) Offset(toX(i), toY(values[i]))];

      final linePaint = Paint()
        ..color = color
        ..strokeWidth = strokeWidth
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;

      final linePath = Path();
      for (int i = 0; i < pts.length; i++) {
        if (i == 0) {
          linePath.moveTo(pts[0].dx, pts[0].dy);
        } else {
          final prev = pts[i - 1];
          final curr = pts[i];
          linePath.cubicTo(
            prev.dx + (curr.dx - prev.dx) / 3,
            prev.dy,
            curr.dx - (curr.dx - prev.dx) / 3,
            curr.dy,
            curr.dx,
            curr.dy,
          );
        }
      }
      canvas.drawPath(linePath, linePaint);

      if (!showDots) return;

      final int labelStep = math.max(1, (pts.length / (isHero ? 12 : 6)).ceil());
      for (int i = 0; i < pts.length; i++) {
        final pt = pts[i];
        final bool isOoc = highlightOutOfControl &&
            points.length > 1 &&
            spcSd > 0 &&
            (values[i] > uclVal || values[i] < lclVal);
        final bool isHovered = hoveredIndex == i;

        if (isOoc) {
          canvas.drawCircle(pt, 9.0, Paint()..color = _colorLimit.withOpacity(0.18));
        }
        if (isHovered) {
          canvas.drawCircle(pt, 8.5, Paint()..color = color.withOpacity(0.18));
        }

        final dotColor = isOoc ? _colorLimit : color;
        final double radius = isHovered ? 5.2 : (isHero ? 4.2 : 3.4);
        canvas.drawCircle(pt, radius + 1.6, Paint()..color = Colors.white);
        canvas.drawCircle(pt, radius, Paint()..color = dotColor);

        if (showValueLabels && (i % labelStep == 0 || i == pts.length - 1 || isOoc)) {
          final tpVal = TextPainter(
            text: TextSpan(
              text: _formatVal(values[i]),
              style: TextStyle(
                color: isOoc ? _colorLimit : const Color(0xFF0F172A),
                fontSize: isHero ? 8.8 : 7.8,
                fontWeight: FontWeight.w700,
                fontFamily: 'JetBrainsMono',
              ),
            ),
            textDirection: TextDirection.ltr,
          )..layout();

          final pillRect = RRect.fromRectAndRadius(
            Rect.fromCenter(
              center: Offset(pt.dx, math.max(chartRect.top + 8.0, pt.dy - 14.0)),
              width: tpVal.width + 7.0,
              height: tpVal.height + 3.0,
            ),
            const Radius.circular(4.0),
          );
          canvas.drawRRect(pillRect, Paint()..color = Colors.white.withOpacity(0.92));
          canvas.drawRRect(
            pillRect,
            Paint()
              ..color = (isOoc ? _colorLimit : color).withOpacity(0.35)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 0.8,
          );
          tpVal.paint(
            canvas,
            Offset(pillRect.center.dx - tpVal.width / 2, pillRect.center.dy - tpVal.height / 2),
          );
        }
      }
    }

    if (showMin) {
      drawSeries(
        points.map((p) => p.min).toList(),
        _colorMin.withOpacity(0.85),
        strokeWidth: 1.4,
        showDots: !showMean,
        showValueLabels: !showMean && !showMax,
      );
    }
    if (showMax) {
      drawSeries(
        points.map((p) => p.max).toList(),
        _colorMax.withOpacity(0.85),
        strokeWidth: 1.4,
        showDots: !showMean,
        showValueLabels: !showMean,
      );
    }
    if (showMean) {
      drawSeries(
        points.map((p) => p.mean).toList(),
        _colorMean,
        strokeWidth: isHero ? 2.6 : 2.1,
        showDots: true,
        showValueLabels: true,
        highlightOutOfControl: true,
      );
    }

    // ─── Dedicated Bottom SD (σ) Bar Sub-Chart ───────────────────────
    if (sdRect != null) {
      // Section mini label
      tp.text = const TextSpan(
        text: 'STD DEVIATION (σ)',
        style: TextStyle(
          color: _colorSD,
          fontSize: 8.5,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.4,
          fontFamily: 'Outfit',
        ),
      );
      tp.layout();
      tp.paint(canvas, Offset(sdRect.left, sdRect.top - tp.height - 4.0));

      canvas.drawRRect(
        RRect.fromRectAndRadius(sdRect, const Radius.circular(5.0)),
        Paint()..color = const Color(0xFFF5F3FF).withOpacity(0.55),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(sdRect, const Radius.circular(5.0)),
        Paint()
          ..color = const Color(0xFFE2E8F0)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.8,
      );

      final sdValues = points.map((p) => p.sd).toList();
      final double maxSdRaw = sdValues.reduce(math.max);
      final double maxSd = maxSdRaw <= 1e-6 ? 1.0 : maxSdRaw * 1.25;
      final double avgSd = sdValues.reduce((a, b) => a + b) / sdValues.length;

      // SD Y-axis min/max labels
      tp.text = TextSpan(text: _formatVal(maxSd), style: axisStyle.copyWith(fontSize: 8.0, color: _colorSD));
      tp.layout();
      tp.paint(canvas, Offset(sdRect.left - tp.width - 7.0, sdRect.top));

      tp.text = TextSpan(text: '0', style: axisStyle.copyWith(fontSize: 8.0));
      tp.layout();
      tp.paint(canvas, Offset(sdRect.left - tp.width - 7.0, sdRect.bottom - tp.height));

      // Avg SD dashed reference line
      final avgY = sdRect.bottom - (avgSd / maxSd) * sdRect.height;
      double dx = sdRect.left;
      final avgPaint = Paint()
        ..color = _colorSD.withOpacity(0.45)
        ..strokeWidth = 1.0;
      while (dx < sdRect.right) {
        canvas.drawLine(Offset(dx, avgY), Offset(math.min(dx + 4.0, sdRect.right), avgY), avgPaint);
        dx += 7.0;
      }

      // Avg SD pill in right margin
      final tpAvgSd = TextPainter(
        text: TextSpan(
          text: 'Avg ${_formatVal(avgSd)}',
          style: const TextStyle(
            color: _colorSD,
            fontSize: 8.2,
            fontWeight: FontWeight.w800,
            fontFamily: 'JetBrainsMono',
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tpAvgSd.paint(canvas, Offset(sdRect.right + 8.0, avgY - tpAvgSd.height / 2));

      // Rounded vertical bars aligned 1:1 with top points
      final double barWidth = points.length == 1
          ? 24.0
          : ((sdRect.width / points.length) * 0.42).clamp(6.0, 26.0);
      for (int i = 0; i < points.length; i++) {
        final double x = toX(i);
        final double frac = (points[i].sd / maxSd).clamp(0.0, 1.0);
        final double barH = math.max(2.0, frac * (sdRect.height - 6.0));
        final bool isHov = hoveredIndex == i;
        final barRect = RRect.fromRectAndCorners(
          Rect.fromLTWH(x - barWidth / 2, sdRect.bottom - barH, barWidth, barH),
          topLeft: const Radius.circular(3.5),
          topRight: const Radius.circular(3.5),
        );
        canvas.drawRRect(
          barRect,
          Paint()..color = isHov ? _colorSD : _colorSD.withOpacity(0.55),
        );
      }
    }

    // ─── Interactive Hover Crosshair + Floating Tooltip Card ─────────
    final double xAxisBottom = (sdRect ?? chartRect).bottom;
    if (hoveredIndex != null && hoveredIndex! >= 0 && hoveredIndex! < points.length) {
      final int hi = hoveredIndex!;
      final double hx = toX(hi);
      final pt = points[hi];

      canvas.drawLine(
        Offset(hx, chartRect.top),
        Offset(hx, xAxisBottom),
        Paint()
          ..color = const Color(0xFF0284C7).withOpacity(0.45)
          ..strokeWidth = 1.2,
      );

      // Compact floating callout inside main chart area
      final String line1 = '${pt.label}  (${pt.subLabel})';
      final String line2 = 'Mean: ${_formatVal(pt.mean)}   SD: ${_formatVal(pt.sd)}';
      final String line3 = 'Min: ${_formatVal(pt.min)}   Max: ${_formatVal(pt.max)}';
      final tpTip = TextPainter(
        text: TextSpan(
          children: [
            TextSpan(
              text: '$line1\n',
              style: const TextStyle(color: Colors.white, fontSize: 9.5, fontWeight: FontWeight.w800),
            ),
            TextSpan(
              text: '$line2\n',
              style: const TextStyle(color: Color(0xFF38BDF8), fontSize: 9.0, fontWeight: FontWeight.w700, fontFamily: 'JetBrainsMono'),
            ),
            TextSpan(
              text: line3,
              style: const TextStyle(color: Color(0xFFCBD5E1), fontSize: 8.8, fontWeight: FontWeight.w600, fontFamily: 'JetBrainsMono'),
            ),
          ],
        ),
        textDirection: TextDirection.ltr,
      )..layout();

      final double boxW = tpTip.width + 18.0;
      final double boxH = tpTip.height + 12.0;
      double bx = hx + 12.0;
      if (bx + boxW > chartRect.right) {
        bx = math.max(chartRect.left + 4.0, hx - boxW - 12.0);
      }
      final double by = chartRect.top + 8.0;

      final tipRect = RRect.fromRectAndRadius(Rect.fromLTWH(bx, by, boxW, boxH), const Radius.circular(8.0));
      canvas.drawRRect(tipRect, Paint()..color = const Color(0xFF0F172A).withOpacity(0.94));
      tpTip.paint(canvas, Offset(bx + 9.0, by + 6.0));
    }

    // ─── X-Axis Labels (Aligned beneath main chart or SD panel) ──────
    final int step = math.max(1, (points.length / (isHero ? 10 : 6)).ceil());
    for (int i = 0; i < points.length; i += step) {
      final double x = toX(i);
      final pt = points[i];

      tp.text = TextSpan(
        text: pt.label,
        style: axisStyle.copyWith(
          fontSize: isHero ? 9.5 : 8.5,
          fontWeight: FontWeight.w700,
          color: hoveredIndex == i ? _colorMean : const Color(0xFF1E293B),
        ),
      );
      tp.layout();
      tp.paint(canvas, Offset(x - tp.width / 2, xAxisBottom + 5.0));

      tp.text = TextSpan(
        text: pt.subLabel,
        style: axisStyle.copyWith(fontSize: 8.0, color: const Color(0xFF94A3B8)),
      );
      tp.layout();
      tp.paint(canvas, Offset(x - tp.width / 2, xAxisBottom + 17.0));
    }
  }

  void _paintMultiSeries(Canvas canvas, Size size) {
    final double padLeft = isHero ? 58.0 : 48.0;
    final double padRight = 24.0;
    final double padTop = 30.0;
    final double padBottom = 34.0;

    final chartRect = Rect.fromLTRB(
      padLeft,
      padTop,
      size.width - padRight,
      size.height - padBottom,
    );
    if (chartRect.width <= 0 || chartRect.height <= 0) return;

    final List<double> allActiveValues = [];
    for (final s in multiSeries!) {
      for (final p in s.points) {
        allActiveValues.add(p.mean);
      }
    }
    if (allActiveValues.isEmpty) return;

    double minVal = allActiveValues.reduce(math.min);
    double maxVal = allActiveValues.reduce(math.max);
    if ((maxVal - minVal).abs() < 1e-6) {
      minVal -= 1.0;
      maxVal += 1.0;
    }
    final valRange = maxVal - minVal;
    final paddedMin = minVal - valRange * 0.14;
    final paddedMax = maxVal + valRange * 0.18;
    final paddedRange = paddedMax - paddedMin;

    double toY(double v) =>
        chartRect.bottom - ((v - paddedMin) / paddedRange) * chartRect.height;

    final refSeries = multiSeries!.firstWhere((s) => s.points.isNotEmpty, orElse: () => multiSeries!.first);
    final refPoints = refSeries.points;
    if (refPoints.isEmpty) return;

    double toX(int i) => refPoints.length == 1
        ? chartRect.center.dx
        : chartRect.left + (i / (refPoints.length - 1)) * chartRect.width;

    canvas.drawRRect(
      RRect.fromRectAndRadius(chartRect, const Radius.circular(6.0)),
      Paint()..color = const Color(0xFFFAFCFF),
    );

    final gridPaint = Paint()
      ..color = _gridColor
      ..strokeWidth = 0.9;
    const gridLines = 5;
    final axisStyle = const TextStyle(color: _axisLabelColor, fontSize: 9.0, fontFamily: 'JetBrainsMono');
    final tp = TextPainter(textDirection: TextDirection.ltr);

    for (int g = 0; g <= gridLines; g++) {
      final frac = g / gridLines;
      final y = chartRect.top + frac * chartRect.height;
      canvas.drawLine(Offset(chartRect.left, y), Offset(chartRect.right, y), gridPaint);
      final labelVal = paddedMax - frac * paddedRange;
      tp.text = TextSpan(text: _formatVal(labelVal), style: axisStyle);
      tp.layout();
      tp.paint(canvas, Offset(chartRect.left - tp.width - 7.0, y - tp.height / 2));
    }

    // Top Legend
    double legendX = chartRect.left;
    final legendY = chartRect.top - 20.0;
    for (final s in multiSeries!) {
      canvas.drawCircle(Offset(legendX + 4.0, legendY + 5.5), 3.5, Paint()..color = s.color);
      tp.text = TextSpan(
        text: s.paramName,
        style: TextStyle(color: const Color(0xFF0F172A), fontSize: 9.5, fontWeight: FontWeight.w700),
      );
      tp.layout();
      tp.paint(canvas, Offset(legendX + 11.0, legendY));
      legendX += tp.width + 18.0;
    }

    for (final s in multiSeries!) {
      final sPoints = s.points;
      if (sPoints.isEmpty) continue;

      final pts = [for (int i = 0; i < sPoints.length; i++) Offset(toX(i), toY(sPoints[i].mean))];
      final linePaint = Paint()
        ..color = s.color
        ..strokeWidth = 2.3
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;

      final linePath = Path();
      for (int i = 0; i < pts.length; i++) {
        if (i == 0) {
          linePath.moveTo(pts[0].dx, pts[0].dy);
        } else {
          final prev = pts[i - 1];
          final curr = pts[i];
          linePath.cubicTo(
            prev.dx + (curr.dx - prev.dx) / 3,
            prev.dy,
            curr.dx - (curr.dx - prev.dx) / 3,
            curr.dy,
            curr.dx,
            curr.dy,
          );
        }
      }
      canvas.drawPath(linePath, linePaint);

      for (int i = 0; i < pts.length; i++) {
        final pt = pts[i];
        canvas.drawCircle(pt, 5.0, Paint()..color = Colors.white);
        canvas.drawCircle(pt, 3.5, Paint()..color = s.color);

        final tpVal = TextPainter(
          text: TextSpan(
            text: _formatVal(sPoints[i].mean),
            style: TextStyle(
              color: s.color,
              fontSize: 8.2,
              fontWeight: FontWeight.w800,
              fontFamily: 'JetBrainsMono',
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();

        final pillRect = RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset(pt.dx, pt.dy - 12.0),
            width: tpVal.width + 6.0,
            height: tpVal.height + 3.0,
          ),
          const Radius.circular(3.5),
        );
        canvas.drawRRect(pillRect, Paint()..color = Colors.white.withOpacity(0.92));
        canvas.drawRRect(
          pillRect,
          Paint()
            ..color = s.color.withOpacity(0.45)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 0.8,
        );
        tpVal.paint(canvas, Offset(pt.dx - tpVal.width / 2, pt.dy - 12.0 - tpVal.height / 2));
      }
    }

    final step = math.max(1, (refPoints.length / 10).ceil());
    for (int i = 0; i < refPoints.length; i += step) {
      final x = toX(i);
      final pt = refPoints[i];
      tp.text = TextSpan(
        text: pt.label,
        style: axisStyle.copyWith(fontSize: 9.0, fontWeight: FontWeight.w700, color: const Color(0xFF1E293B)),
      );
      tp.layout();
      tp.paint(canvas, Offset(x - tp.width / 2, chartRect.bottom + 5.0));

      tp.text = TextSpan(
        text: pt.subLabel,
        style: axisStyle.copyWith(fontSize: 8.0, color: const Color(0xFF94A3B8)),
      );
      tp.layout();
      tp.paint(canvas, Offset(x - tp.width / 2, chartRect.bottom + 17.0));
    }
  }

  String _formatVal(double v) {
    if (v.abs() >= 1000) return NumberFormat('#,##0').format(v);
    if (v.abs() >= 100) return v.toStringAsFixed(1);
    if (v.abs() >= 10) return v.toStringAsFixed(1);
    return v.toStringAsFixed(2);
  }

  @override
  bool shouldRepaint(covariant _MultiMetricTrendPainter old) =>
      old.points != points ||
      old.paramLabel != paramLabel ||
      old.showMean != showMean ||
      old.showMax != showMax ||
      old.showMin != showMin ||
      old.showSD != showSD ||
      old.multiSeries != multiSeries ||
      old.hoveredIndex != hoveredIndex ||
      old.isHero != isHero;
}

class _LimitBadge {
  final double y;
  final Color color;
  final String text;

  const _LimitBadge({required this.y, required this.color, required this.text});
}

// ─────────────────────────────────────────────────────────────────────────────
// Compact Mini Sparkline Painter for Hero Switcher Rail Cards
// ─────────────────────────────────────────────────────────────────────────────
class _MiniSparklinePainter extends CustomPainter {
  final List<_TrendGroupPoint> points;
  final Color accentColor;

  _MiniSparklinePainter({required this.points, required this.accentColor});

  @override
  void paint(Canvas canvas, Size size) {
    if (points.isEmpty || size.width <= 4 || size.height <= 4) return;
    final rect = Rect.fromLTRB(4.0, 4.0, size.width - 4.0, size.height - 4.0);

    final means = points.map((p) => p.mean).toList();
    double minVal = means.reduce(math.min);
    double maxVal = means.reduce(math.max);
    if ((maxVal - minVal).abs() < 1e-6) {
      minVal -= 1.0;
      maxVal += 1.0;
    }
    final range = maxVal - minVal;
    final pMin = minVal - range * 0.18;
    final pMax = maxVal + range * 0.18;
    final pRange = pMax - pMin;

    double toX(int i) => points.length == 1
        ? rect.center.dx
        : rect.left + (i / (points.length - 1)) * rect.width;
    double toY(double v) => rect.bottom - ((v - pMin) / pRange) * rect.height;

    // Soft control zone background
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(4.0)),
      Paint()..color = accentColor.withOpacity(0.05),
    );

    // Center mean reference line
    final cl = means.reduce((a, b) => a + b) / means.length;
    final clY = toY(cl);
    canvas.drawLine(
      Offset(rect.left, clY),
      Offset(rect.right, clY),
      Paint()
        ..color = accentColor.withOpacity(0.28)
        ..strokeWidth = 0.8,
    );

    if (points.length == 1) {
      canvas.drawCircle(Offset(toX(0), toY(means[0])), 3.5, Paint()..color = accentColor);
      return;
    }

    final pts = [for (int i = 0; i < means.length; i++) Offset(toX(i), toY(means[i]))];
    final path = Path()..moveTo(pts.first.dx, pts.first.dy);
    for (int i = 1; i < pts.length; i++) {
      final prev = pts[i - 1];
      final curr = pts[i];
      path.cubicTo(
        prev.dx + (curr.dx - prev.dx) / 3,
        prev.dy,
        curr.dx - (curr.dx - prev.dx) / 3,
        curr.dy,
        curr.dx,
        curr.dy,
      );
    }

    // Subtle gradient fill beneath sparkline
    final fillPath = Path.from(path)
      ..lineTo(pts.last.dx, rect.bottom)
      ..lineTo(pts.first.dx, rect.bottom)
      ..close();
    canvas.drawPath(
      fillPath,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [accentColor.withOpacity(0.18), accentColor.withOpacity(0.0)],
        ).createShader(rect),
    );

    canvas.drawPath(
      path,
      Paint()
        ..color = accentColor
        ..strokeWidth = 1.9
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round,
    );

    // Latest point dot
    canvas.drawCircle(pts.last, 4.0, Paint()..color = Colors.white);
    canvas.drawCircle(pts.last, 2.8, Paint()..color = accentColor);
  }

  @override
  bool shouldRepaint(covariant _MiniSparklinePainter old) =>
      old.points != points || old.accentColor != accentColor;
}
