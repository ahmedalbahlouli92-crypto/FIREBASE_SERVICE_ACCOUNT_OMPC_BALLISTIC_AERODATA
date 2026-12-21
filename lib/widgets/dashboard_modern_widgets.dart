import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

/// Shared visual helper for short display labels and semantic accent colors per test type.
class TestTypeVisuals {
  static String shortName(String raw) {
    final t = raw.trim().toLowerCase();
    if (t.contains('epvat')) return 'EPVAT';
    if (t.contains('accuracy')) return 'Accuracy';
    if (t.contains('function')) return 'Function';
    if (t.contains('waterproof')) return 'Waterproof';
    if (t.contains('extraction')) return 'Extraction';
    if (t.contains('stress') || t.contains('residual')) return 'Stress';
    if (t.contains('primer')) return 'Primer';
    if (t.contains('terminal')) return 'Terminal';
    if (t.contains('firing rate') || t.contains('cyclic')) return 'Cyclic Rate';
    if (t.contains('propellant')) return 'Propellant';
    if (t.contains('experiment')) return 'Experiment';
    if (t.contains('bullet')) return 'Bullet';
    return raw.trim().isEmpty ? 'Other' : raw.trim();
  }

  static Color colorFor(String raw) {
    final t = raw.trim().toLowerCase();
    if (t.contains('epvat')) return const Color(0xFF0284C7);
    if (t.contains('accuracy')) return const Color(0xFF6366F1);
    if (t.contains('function')) return const Color(0xFF0D9488);
    if (t.contains('waterproof')) return const Color(0xFF0891B2);
    if (t.contains('extraction')) return const Color(0xFF7C3AED);
    if (t.contains('stress') || t.contains('residual')) return const Color(0xFFD97706);
    if (t.contains('primer')) return const Color(0xFFEA580C);
    if (t.contains('terminal')) return const Color(0xFFDC2626);
    if (t.contains('firing rate') || t.contains('cyclic')) return const Color(0xFF2563EB);
    if (t.contains('propellant')) return const Color(0xFF059669);
    if (t.contains('experiment')) return const Color(0xFF7C3AED);
    if (t.contains('bullet')) return const Color(0xFF0284C7);
    return const Color(0xFF475569);
  }
}

/// Data transfer model for a single time period in the Test Activity Cadence strip.
class CadencePeriodData {
  final String timeFilterKey; // 'Daily', 'Weekly', 'Monthly', 'Yearly'
  final String label;         // 'TODAY', 'THIS WEEK', 'THIS MONTH', 'THIS YEAR'
  final String sublabel;      // e.g. 'Dec 13', '7d', 'Dec 2026', '2026'
  final int testsCount;
  final int roundsCount;
  final int passedCount;
  final Color accentColor;
  final IconData icon;
  final Map<String, int> testTypeBreakdown;
  /// Maps `testName` -> `{ caliberSpec: count }` so clicking any period card
  /// reveals which calibers each test type was performed on.
  final Map<String, Map<String, int>> testCaliberBreakdown;

  const CadencePeriodData({
    required this.timeFilterKey,
    required this.label,
    required this.sublabel,
    required this.testsCount,
    required this.roundsCount,
    required this.passedCount,
    required this.accentColor,
    required this.icon,
    this.testTypeBreakdown = const {},
    this.testCaliberBreakdown = const {},
  });

  double get passRate => testsCount > 0 ? (passedCount / testsCount) * 100.0 : 0.0;
}

/// Ultra-compact interactive 4-Period Test Activity Cadence Strip (Day / Week / Month / Year).
/// Designed to stay slim (~74px tall) so Graphs and SPC Matrix dominate the viewport,
/// and expands a compact Test -> Caliber breakdown drawer when a specific period is selected.
class TestActivityCadenceSection extends StatelessWidget {
  final List<CadencePeriodData> periods;
  final String activeTimeFilter;
  final String activeTestFilter;
  final String activeCaliberFilter;
  final int totalOverallTests;
  final ValueChanged<String> onSelectTimeFilter;
  final void Function(String timeFilter, String testName)? onSelectPeriodTestType;
  final void Function(String timeFilter, String testName, String caliber)? onSelectPeriodTestCaliber;

  static final NumberFormat _intFmt = NumberFormat('#,###');

  const TestActivityCadenceSection({
    super.key,
    required this.periods,
    required this.activeTimeFilter,
    this.activeTestFilter = 'All',
    this.activeCaliberFilter = 'All',
    required this.totalOverallTests,
    required this.onSelectTimeFilter,
    this.onSelectPeriodTestType,
    this.onSelectPeriodTestCaliber,
  });

  @override
  Widget build(BuildContext context) {
    CadencePeriodData? selectedPeriod;
    for (final p in periods) {
      if (p.timeFilterKey == activeTimeFilter) {
        selectedPeriod = p;
        break;
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final double width = constraints.maxWidth;
            final int cols = width >= 920 ? 4 : (width >= 520 ? 2 : 1);
            const double spacing = 10.0;
            final double cardWidth = (width - spacing * (cols - 1)) / cols;

            return Wrap(
              spacing: spacing,
              runSpacing: spacing,
              children: periods.map((p) {
                final bool isSelected = activeTimeFilter == p.timeFilterKey;
                return _buildCompactCadenceCard(p, isSelected, cardWidth);
              }).toList(),
            );
          },
        ),
        if (selectedPeriod != null) ...[
          const SizedBox(height: 8.0),
          _buildSelectedPeriodCaliberDrawer(selectedPeriod),
        ],
      ],
    );
  }

  Widget _buildSelectedPeriodCaliberDrawer(CadencePeriodData p) {
    final sortedTests = p.testCaliberBreakdown.entries.toList()
      ..sort((a, b) {
        final sumA = a.value.values.fold<int>(0, (s, v) => s + v);
        final sumB = b.value.values.fold<int>(0, (s, v) => s + v);
        final cmp = sumB.compareTo(sumA);
        return cmp != 0 ? cmp : a.key.compareTo(b.key);
      });

    final Set<String> allPeriodCalibers = {};
    int totalPeriodTests = 0;
    for (final e in sortedTests) {
      allPeriodCalibers.addAll(e.value.keys);
      totalPeriodTests += e.value.values.fold<int>(0, (s, v) => s + v);
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12.0, 9.0, 12.0, 10.0),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(11.0),
        border: Border.all(color: p.accentColor.withValues(alpha: 0.45), width: 1.2),
        boxShadow: [
          BoxShadow(
            color: p.accentColor.withValues(alpha: 0.08),
            blurRadius: 8.0,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header strip
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(4.5),
                decoration: BoxDecoration(
                  color: p.accentColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(6.0),
                ),
                child: Icon(p.icon, size: 13.5, color: p.accentColor),
              ),
              const SizedBox(width: 7.0),
              Text(
                '${p.label} (${p.sublabel}) — Tests by Caliber',
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF0F172A),
                ),
              ),
              const SizedBox(width: 8.0),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7.0, vertical: 2.0),
                decoration: BoxDecoration(
                  color: p.accentColor.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(12.0),
                ),
                child: Text(
                  '${_intFmt.format(totalPeriodTests)} ${totalPeriodTests == 1 ? "test" : "tests"} • ${allPeriodCalibers.length} ${allPeriodCalibers.length == 1 ? "caliber" : "calibers"}',
                  style: TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w800,
                    color: p.accentColor,
                  ),
                ),
              ),
              const Spacer(),
              InkWell(
                onTap: () => onSelectTimeFilter('Overall'),
                borderRadius: BorderRadius.circular(6.0),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7.5, vertical: 3.0),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF1F5F9),
                    borderRadius: BorderRadius.circular(6.0),
                    border: Border.all(color: const Color(0xFFCBD5E1)),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.close_rounded, size: 12.0, color: Color(0xFF475569)),
                      SizedBox(width: 3.0),
                      Text(
                        'Show Overall',
                        style: TextStyle(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF475569),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8.0),
          if (sortedTests.isEmpty)
            Text(
              'No tests recorded for ${p.label.toLowerCase()} (${p.sublabel}).',
              style: const TextStyle(
                fontSize: 11.0,
                color: Color(0xFF94A3B8),
                fontStyle: FontStyle.italic,
              ),
            )
          else
            Wrap(
              spacing: 8.0,
              runSpacing: 7.0,
              children: sortedTests.map((entry) {
                final testName = entry.key;
                final calMap = entry.value;
                final testTotal = calMap.values.fold<int>(0, (s, v) => s + v);
                final tColor = TestTypeVisuals.colorFor(testName);
                final shortTest = TestTypeVisuals.shortName(testName);
                final bool isTestActive = activeTestFilter != 'All' &&
                    (activeTestFilter.toLowerCase() == testName.toLowerCase() ||
                        activeTestFilter.toLowerCase().contains(testName.toLowerCase()) ||
                        testName.toLowerCase().contains(activeTestFilter.toLowerCase()));

                final sortedCals = calMap.entries.toList()
                  ..sort((a, b) {
                    final cmp = b.value.compareTo(a.value);
                    return cmp != 0 ? cmp : a.key.compareTo(b.key);
                  });

                return Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9.0, vertical: 6.0),
                  decoration: BoxDecoration(
                    color: isTestActive ? tColor.withValues(alpha: 0.06) : const Color(0xFFF8FAFC),
                    borderRadius: BorderRadius.circular(8.0),
                    border: Border.all(
                      color: isTestActive ? tColor : const Color(0xFFE2E8F0),
                      width: isTestActive ? 1.3 : 1.0,
                    ),
                  ),
                  child: Wrap(
                    spacing: 5.0,
                    runSpacing: 4.0,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      // Test Name + Total Count Pill
                      InkWell(
                        onTap: onSelectPeriodTestType != null
                            ? () => onSelectPeriodTestType!(p.timeFilterKey, testName)
                            : null,
                        borderRadius: BorderRadius.circular(5.0),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 3.0,
                              height: 13.0,
                              decoration: BoxDecoration(
                                color: tColor,
                                borderRadius: BorderRadius.circular(2.0),
                              ),
                            ),
                            const SizedBox(width: 5.0),
                            Text(
                              shortTest,
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w800,
                                color: tColor,
                              ),
                            ),
                            const SizedBox(width: 4.0),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 5.0, vertical: 1.0),
                              decoration: BoxDecoration(
                                color: tColor.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(10.0),
                              ),
                              child: Text(
                                '$testTotal',
                                style: TextStyle(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w800,
                                  color: tColor,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Icon(Icons.chevron_right_rounded, size: 13.0, color: Color(0xFF94A3B8)),
                      // Per-Caliber Breakdown Pills
                      ...sortedCals.map((calEntry) {
                        final calName = calEntry.key;
                        final calCount = calEntry.value;
                        final bool isCalSelected = isTestActive &&
                            activeCaliberFilter != 'All' &&
                            activeCaliberFilter.toLowerCase() == calName.toLowerCase();
                        return Tooltip(
                          message: '$testName on $calName: $calCount ${calCount == 1 ? "test" : "tests"} (click to filter)',
                          child: InkWell(
                            onTap: onSelectPeriodTestCaliber != null
                                ? () => onSelectPeriodTestCaliber!(p.timeFilterKey, testName, calName)
                                : null,
                            borderRadius: BorderRadius.circular(6.0),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 2.5),
                              decoration: BoxDecoration(
                                color: isCalSelected ? tColor : Colors.white,
                                borderRadius: BorderRadius.circular(6.0),
                                border: Border.all(
                                  color: isCalSelected ? tColor : const Color(0xFFCBD5E1),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    calName,
                                    style: TextStyle(
                                      fontSize: 10.0,
                                      fontWeight: FontWeight.w700,
                                      color: isCalSelected ? Colors.white : const Color(0xFF1E293B),
                                    ),
                                  ),
                                  const SizedBox(width: 4.0),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 4.5, vertical: 0.5),
                                    decoration: BoxDecoration(
                                      color: isCalSelected
                                          ? Colors.white.withValues(alpha: 0.22)
                                          : tColor.withValues(alpha: 0.10),
                                      borderRadius: BorderRadius.circular(8.0),
                                    ),
                                    child: Text(
                                      '×$calCount',
                                      style: TextStyle(
                                        fontSize: 9.5,
                                        fontWeight: FontWeight.w800,
                                        color: isCalSelected ? Colors.white : tColor,
                                      ),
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
                );
              }).toList(),
            ),
        ],
      ),
    );
  }

  Widget _buildCompactCadenceCard(CadencePeriodData p, bool isSelected, double width) {
    final Color passBg;
    final Color passFg;
    final String passText;
    if (p.testsCount == 0) {
      passBg = const Color(0xFFF1F5F9);
      passFg = const Color(0xFF94A3B8);
      passText = '—';
    } else if (p.passRate >= 90.0) {
      passBg = const Color(0xFFECFDF5);
      passFg = const Color(0xFF059669);
      passText = '${p.passRate.toStringAsFixed(0)}%';
    } else if (p.passRate >= 75.0) {
      passBg = const Color(0xFFFFFBEB);
      passFg = const Color(0xFFD97706);
      passText = '${p.passRate.toStringAsFixed(0)}%';
    } else {
      passBg = const Color(0xFFFEF2F2);
      passFg = const Color(0xFFDC2626);
      passText = '${p.passRate.toStringAsFixed(0)}%';
    }

    final sortedTypes = p.testTypeBreakdown.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    return SizedBox(
      width: width,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => onSelectTimeFilter(isSelected ? 'Overall' : p.timeFilterKey),
          borderRadius: BorderRadius.circular(11.0),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            decoration: BoxDecoration(
              color: isSelected ? p.accentColor.withValues(alpha: 0.05) : Colors.white,
              borderRadius: BorderRadius.circular(11.0),
              border: Border.all(
                color: isSelected ? p.accentColor : const Color(0xFFE2E8F0),
                width: isSelected ? 1.6 : 1.0,
              ),
              boxShadow: [
                BoxShadow(
                  color: isSelected
                      ? p.accentColor.withValues(alpha: 0.12)
                      : const Color(0x060F172A),
                  blurRadius: 6.0,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    height: 2.5,
                    width: double.infinity,
                    color: isSelected ? p.accentColor : p.accentColor.withValues(alpha: 0.55),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(11.0, 8.0, 11.0, 8.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Row 1: Period label + Test count + Rounds + Pass %
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Expanded(
                              child: Row(
                                children: [
                                  Icon(p.icon, size: 13.5, color: p.accentColor),
                                  const SizedBox(width: 5.0),
                                  Flexible(
                                    child: Text(
                                      p.label,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 10.0,
                                        fontWeight: FontWeight.w800,
                                        color: isSelected ? p.accentColor : const Color(0xFF475569),
                                        letterSpacing: 0.4,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 4.0),
                                  Text(
                                    '· ${p.sublabel}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 9.5,
                                      color: Color(0xFF94A3B8),
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 6.0),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6.0, vertical: 1.5),
                              decoration: BoxDecoration(
                                color: passBg,
                                borderRadius: BorderRadius.circular(12.0),
                              ),
                              child: Text(
                                p.testsCount > 0 ? '$passText pass' : '0%',
                                style: TextStyle(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w800,
                                  color: passFg,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 5.0),

                        // Row 2: Big Count + Rounds + Inline Scrollable Test-Type Chips
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Text(
                              _intFmt.format(p.testsCount),
                              style: const TextStyle(
                                fontSize: 20.0,
                                fontWeight: FontWeight.w800,
                                color: Color(0xFF0F172A),
                                letterSpacing: -0.5,
                                height: 1.0,
                              ),
                            ),
                            const SizedBox(width: 4.0),
                            Text(
                              p.testsCount == 1 ? 'test' : 'tests',
                              style: const TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFF64748B),
                              ),
                            ),
                            const SizedBox(width: 7.0),
                            Text(
                              '(${_intFmt.format(p.roundsCount)} rds)',
                              style: const TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFF64748B),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6.0),

                        // Row 3: Ultra-slim single-line scrollable test-type breakdown pills
                        SizedBox(
                          height: 20.0,
                          child: sortedTypes.isEmpty
                              ? const Align(
                                  alignment: Alignment.centerLeft,
                                  child: Text(
                                    'No tests in period',
                                    style: TextStyle(
                                      fontSize: 9.5,
                                      color: Color(0xFF94A3B8),
                                      fontStyle: FontStyle.italic,
                                    ),
                                  ),
                                )
                              : ListView.separated(
                                  scrollDirection: Axis.horizontal,
                                  itemCount: sortedTypes.length,
                                  separatorBuilder: (_, __) => const SizedBox(width: 4.0),
                                  itemBuilder: (context, idx) {
                                    final entry = sortedTypes[idx];
                                    final tColor = TestTypeVisuals.colorFor(entry.key);
                                    final shortLabel = TestTypeVisuals.shortName(entry.key);
                                    return Tooltip(
                                      message: '${entry.key}: ${entry.value} (click to filter)',
                                      child: InkWell(
                                        onTap: onSelectPeriodTestType != null
                                            ? () => onSelectPeriodTestType!(p.timeFilterKey, entry.key)
                                            : null,
                                        borderRadius: BorderRadius.circular(5.0),
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 2.0),
                                          alignment: Alignment.center,
                                          decoration: BoxDecoration(
                                            color: tColor.withValues(alpha: 0.09),
                                            borderRadius: BorderRadius.circular(5.0),
                                            border: Border.all(color: tColor.withValues(alpha: 0.25)),
                                          ),
                                          child: Text(
                                            '$shortLabel ×${entry.value}',
                                            style: TextStyle(
                                              fontSize: 9.5,
                                              fontWeight: FontWeight.w700,
                                              color: tColor,
                                              height: 1.0,
                                            ),
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Compact segmented pill navigation bar that sits inline inside the Dashboard header.
class DashboardSegmentedTabBar extends StatelessWidget {
  final int activeIndex;
  final int totalTestsCount;
  final int recentLogsCount;
  final ValueChanged<int> onTabChanged;

  const DashboardSegmentedTabBar({
    super.key,
    required this.activeIndex,
    required this.totalTestsCount,
    required this.recentLogsCount,
    required this.onTabChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3.0),
      decoration: BoxDecoration(
        color: const Color(0xFFE8EFF7),
        borderRadius: BorderRadius.circular(10.0),
        border: Border.all(color: const Color(0xFFD6E2F0)),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildTabPill(
              index: 0,
              icon: Icons.dashboard_rounded,
              label: 'Overview',
              badge: '$totalTestsCount',
            ),
            const SizedBox(width: 3.0),
            _buildTabPill(
              index: 1,
              icon: Icons.show_chart_rounded,
              label: 'SPC Matrix',
            ),
            const SizedBox(width: 3.0),
            _buildTabPill(
              index: 2,
              icon: Icons.table_chart_rounded,
              label: 'Distribution & Logs',
              badge: '$recentLogsCount',
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTabPill({
    required int index,
    required IconData icon,
    required String label,
    String? badge,
  }) {
    final bool isSelected = activeIndex == index;
    return InkWell(
      onTap: () => onTabChanged(index),
      borderRadius: BorderRadius.circular(7.0),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 11.0, vertical: 6.0),
        decoration: BoxDecoration(
          color: isSelected ? Colors.white : Colors.transparent,
          borderRadius: BorderRadius.circular(7.0),
          boxShadow: isSelected
              ? const [
                  BoxShadow(
                    color: Color(0x140F172A),
                    blurRadius: 5.0,
                    offset: Offset(0, 1),
                  ),
                ]
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 14.5,
              color: isSelected ? const Color(0xFF0284C7) : const Color(0xFF64748B),
            ),
            const SizedBox(width: 5.5),
            Text(
              label,
              style: TextStyle(
                fontSize: 12.0,
                fontWeight: isSelected ? FontWeight.w800 : FontWeight.w600,
                color: isSelected ? const Color(0xFF0F172A) : const Color(0xFF475569),
              ),
            ),
            if (badge != null) ...[
              const SizedBox(width: 5.0),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 1.0),
                decoration: BoxDecoration(
                  color: isSelected
                      ? const Color(0xFFE0F2FE)
                      : const Color(0xFFDCE6F2),
                  borderRadius: BorderRadius.circular(10.0),
                ),
                child: Text(
                  badge,
                  style: TextStyle(
                    fontSize: 10.0,
                    fontWeight: FontWeight.w800,
                    color: isSelected ? const Color(0xFF0369A1) : const Color(0xFF475569),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Sleek compact 5-Card Executive KPI Strip (~64px tall so charts start high on the screen).
class ModernDashboardKpiGrid extends StatelessWidget {
  final int totalTests;
  final int totalRounds;
  final int totalDefects;
  final double yieldRate;
  final int passCount;
  final int condCount;
  final int rejectCount;
  final int retestCount;
  final String topCaliber;
  final String periodLabel;
  final VoidCallback? onTapRejectedCard;

  static final NumberFormat _intFmt = NumberFormat('#,###');

  const ModernDashboardKpiGrid({
    super.key,
    required this.totalTests,
    required this.totalRounds,
    required this.totalDefects,
    required this.yieldRate,
    required this.passCount,
    required this.condCount,
    required this.rejectCount,
    required this.retestCount,
    required this.topCaliber,
    required this.periodLabel,
    this.onTapRejectedCard,
  });

  @override
  Widget build(BuildContext context) {
    final String yieldStatus = yieldRate >= 95.0
        ? 'Optimal'
        : (yieldRate >= 85.0 ? 'Watch' : 'Action');
    final Color yieldColor = yieldRate >= 95.0
        ? const Color(0xFF059669)
        : (yieldRate >= 85.0 ? const Color(0xFFD97706) : const Color(0xFFDC2626));

    return LayoutBuilder(
      builder: (context, constraints) {
        final double w = constraints.maxWidth;
        final int cols = w >= 1100 ? 5 : (w >= 700 ? 3 : (w >= 460 ? 2 : 1));
        const double gap = 10.0;
        final double cardW = (w - gap * (cols - 1)) / cols;

        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            _buildKpiTile(
              width: cardW,
              label: 'TESTS PERFORMED',
              value: _intFmt.format(totalTests),
              subtitle: totalTests > 0
                  ? 'Avg ${(totalRounds / totalTests).toStringAsFixed(0)} rds/test'
                  : 'None in scope',
              pillText: periodLabel,
              accent: const Color(0xFF0284C7),
              icon: Icons.assignment_turned_in_outlined,
            ),
            _buildKpiTile(
              width: cardW,
              label: 'ROUNDS TESTED',
              value: _intFmt.format(totalRounds),
              subtitle: topCaliber.isNotEmpty ? 'Lead: $topCaliber' : 'All calibers',
              pillText: 'Volume',
              accent: const Color(0xFF6366F1),
              icon: Icons.layers_rounded,
            ),
            _buildKpiTile(
              width: cardW,
              label: 'QUALITY YIELD',
              value: '${yieldRate.toStringAsFixed(1)}%',
              subtitle: '$totalDefects defect${totalDefects == 1 ? '' : 's'}',
              pillText: yieldStatus,
              accent: yieldColor,
              icon: Icons.verified_outlined,
            ),
            _buildKpiTile(
              width: cardW,
              label: 'PASSED / COND.',
              value: _intFmt.format(passCount),
              subtitle: condCount > 0 ? '+$condCount cond.' : 'Spec compliant',
              pillText: 'Approved',
              accent: const Color(0xFF10B981),
              icon: Icons.check_circle_outline_rounded,
            ),
            _buildKpiTile(
              width: cardW,
              label: 'REJECTED / RETEST',
              value: _intFmt.format(rejectCount),
              subtitle: retestCount > 0 ? '$retestCount retest' : '0 retests',
              pillText: rejectCount > 0 ? 'Flagged' : 'Clear',
              accent: rejectCount > 0
                  ? const Color(0xFFEF4444)
                  : (retestCount > 0 ? const Color(0xFFF59E0B) : const Color(0xFF64748B)),
              icon: Icons.report_problem_outlined,
              onTap: onTapRejectedCard,
              tooltip: (rejectCount + retestCount) > 0
                  ? 'Click to view details of rejected & retest inspections'
                  : 'Click to view flagged tests',
            ),
          ],
        );
      },
    );
  }

  Widget _buildKpiTile({
    required double width,
    required String label,
    required String value,
    required String subtitle,
    required String pillText,
    required Color accent,
    required IconData icon,
    VoidCallback? onTap,
    String? tooltip,
  }) {
    final bool isInteractive = onTap != null;
    Widget card = Container(
      width: width,
      padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 9.0),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(11.0),
        border: Border.all(
          color: isInteractive ? accent.withValues(alpha: 0.35) : const Color(0xFFE2E8F0),
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x060F172A),
            blurRadius: 6.0,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF64748B),
                    letterSpacing: 0.4,
                  ),
                ),
              ),
              if (isInteractive) ...[
                Text(
                  'Details',
                  style: TextStyle(
                    fontSize: 9.0,
                    fontWeight: FontWeight.w700,
                    color: accent,
                  ),
                ),
                const SizedBox(width: 2.0),
                Icon(Icons.chevron_right_rounded, size: 13.0, color: accent),
                const SizedBox(width: 3.0),
              ],
              Icon(icon, size: 14.0, color: accent),
            ],
          ),
          const SizedBox(height: 5.0),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                value,
                style: const TextStyle(
                  fontSize: 19.5,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF0F172A),
                  letterSpacing: -0.4,
                  height: 1.0,
                ),
              ),
              const SizedBox(width: 6.0),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6.0, vertical: 1.5),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(12.0),
                ),
                child: Text(
                  pillText,
                  style: TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                    color: accent,
                  ),
                ),
              ),
              const SizedBox(width: 6.0),
              Expanded(
                child: Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                    fontSize: 10.0,
                    fontWeight: FontWeight.w500,
                    color: Color(0xFF64748B),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
    if (onTap == null) return card;
    final clickable = Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(11.0),
        hoverColor: accent.withValues(alpha: 0.05),
        child: card,
      ),
    );
    return tooltip != null ? Tooltip(message: tooltip, child: clickable) : clickable;
  }
}

/// Per-caliber summary of unique lots tested in the Lot Acceptance module.
class CaliberLotSummary {
  final String caliberSpec;   // Exact specification, e.g. '5.56x45 SS109', '5.56x45 .223 69 grains'
  final String majorCaliber;  // Family label: '5.56', '5.45', '7.62', '9mm', or 'Other'
  final int lotCount;
  final int testsCount;
  final int roundsCount;
  final List<String> lotNumbers;
  final Map<String, int> testTypeBreakdown;

  const CaliberLotSummary({
    required this.caliberSpec,
    required this.majorCaliber,
    required this.lotCount,
    required this.testsCount,
    required this.roundsCount,
    required this.lotNumbers,
    this.testTypeBreakdown = const {},
  });
}

/// Compact modern Lot Acceptance section showing unique lots in each caliber
/// (both major caliber pills and sleek compact per-specification cards).
class LotsByCaliberSection extends StatelessWidget {
  final List<CaliberLotSummary> summaries;
  final int productionYear;
  final String activeCaliberFilter;
  final ValueChanged<String> onSelectCaliber;

  static final NumberFormat _intFmt = NumberFormat('#,###');

  const LotsByCaliberSection({
    super.key,
    required this.summaries,
    required this.productionYear,
    required this.activeCaliberFilter,
    required this.onSelectCaliber,
  });

  static Color _colorForMajor(String major) {
    switch (major) {
      case '5.56':
        return const Color(0xFF0284C7);
      case '5.45':
        return const Color(0xFF6366F1);
      case '7.62':
        return const Color(0xFF0D9488);
      case '9mm':
        return const Color(0xFFD97706);
      default:
        return const Color(0xFF64748B);
    }
  }

  @override
  Widget build(BuildContext context) {
    final int totalLots = summaries.fold<int>(0, (sum, s) => sum + s.lotCount);
    final Map<String, int> majorTotals = {};
    for (final s in summaries) {
      majorTotals[s.majorCaliber] = (majorTotals[s.majorCaliber] ?? 0) + s.lotCount;
    }
    const orderedMajors = ['5.56', '5.45', '7.62', '9mm', 'Other'];
    final activeMajors = orderedMajors.where((m) => (majorTotals[m] ?? 0) > 0).toList();

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14.0, vertical: 10.0),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12.0),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x060F172A),
            blurRadius: 6.0,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 10.0,
            runSpacing: 6.0,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.inventory_2_rounded, size: 15.0, color: Color(0xFF0284C7)),
                  const SizedBox(width: 7.0),
                  const Text(
                    'Lots Tested by Caliber',
                    style: TextStyle(
                      fontSize: 13.0,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF0F172A),
                    ),
                  ),
                  const SizedBox(width: 7.0),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7.5, vertical: 2.0),
                    decoration: BoxDecoration(
                      color: const Color(0xFFE0F2FE),
                      borderRadius: BorderRadius.circular(16.0),
                    ),
                    child: Text(
                      '$totalLots ${totalLots == 1 ? 'Lot' : 'Lots'} • $productionYear',
                      style: const TextStyle(
                        fontSize: 10.0,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF0369A1),
                      ),
                    ),
                  ),
                ],
              ),
              if (activeMajors.isNotEmpty)
                Wrap(
                  spacing: 6.0,
                  runSpacing: 5.0,
                  children: activeMajors.map((major) {
                    final color = _colorForMajor(major);
                    final count = majorTotals[major] ?? 0;
                    return Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 3.0),
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(16.0),
                        border: Border.all(color: color.withValues(alpha: 0.28)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 6.0,
                            height: 6.0,
                            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                          ),
                          const SizedBox(width: 5.0),
                          Text(
                            '$major: $count ${count == 1 ? 'lot' : 'lots'}',
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: color,
                            ),
                          ),
                        ],
                      ),
                    );
                  }).toList(),
                ),
            ],
          ),
          const SizedBox(height: 8.0),

          if (summaries.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8.0),
              child: Text(
                'No production lots recorded for the current filters.',
                style: TextStyle(fontSize: 11.5, color: Color(0xFF64748B)),
              ),
            )
          else
            LayoutBuilder(
              builder: (context, constraints) {
                final double maxW = constraints.maxWidth;
                final int cols = maxW >= 1120 ? 4 : (maxW >= 740 ? 3 : (maxW >= 460 ? 2 : 1));
                const double gap = 8.0;
                final double cardW = (maxW - gap * (cols - 1)) / cols;

                return Wrap(
                  spacing: gap,
                  runSpacing: gap,
                  children: summaries.map((s) {
                    final bool isSelected =
                        activeCaliberFilter != 'All' &&
                        activeCaliberFilter.toLowerCase() == s.caliberSpec.toLowerCase();
                    final Color accent = _colorForMajor(s.majorCaliber);
                    final sortedTypes = s.testTypeBreakdown.entries.toList()
                      ..sort((a, b) => b.value.compareTo(a.value));

                    return SizedBox(
                      width: cardW,
                      child: Material(
                        color: Colors.transparent,
                        child: InkWell(
                          onTap: () => onSelectCaliber(isSelected ? 'All' : s.caliberSpec),
                          borderRadius: BorderRadius.circular(9.0),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 140),
                            padding: const EdgeInsets.symmetric(horizontal: 11.0, vertical: 8.0),
                            decoration: BoxDecoration(
                              color: isSelected
                                  ? accent.withValues(alpha: 0.06)
                                  : const Color(0xFFF8FAFC),
                              borderRadius: BorderRadius.circular(9.0),
                              border: Border.all(
                                color: isSelected ? accent : const Color(0xFFE2E8F0),
                                width: isSelected ? 1.6 : 1.0,
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Expanded(
                                      child: Text(
                                        s.caliberSpec,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w700,
                                          color: Color(0xFF0F172A),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 6.0),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 1.5),
                                      decoration: BoxDecoration(
                                        color: accent.withValues(alpha: 0.12),
                                        borderRadius: BorderRadius.circular(6.0),
                                      ),
                                      child: Text(
                                        '${s.lotCount} ${s.lotCount == 1 ? 'lot' : 'lots'}',
                                        style: TextStyle(
                                          fontSize: 11.0,
                                          fontWeight: FontWeight.w800,
                                          color: accent,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 5.0),
                                SizedBox(
                                  height: 19.0,
                                  child: Row(
                                    children: [
                                      Text(
                                        '${s.testsCount} tests • ${_intFmt.format(s.roundsCount)} rds',
                                        style: const TextStyle(
                                          fontSize: 10.0,
                                          fontWeight: FontWeight.w600,
                                          color: Color(0xFF64748B),
                                        ),
                                      ),
                                      if (sortedTypes.isNotEmpty) ...[
                                        const SizedBox(width: 6.0),
                                        Expanded(
                                          child: ListView.separated(
                                            scrollDirection: Axis.horizontal,
                                            itemCount: sortedTypes.length,
                                            separatorBuilder: (_, __) => const SizedBox(width: 3.5),
                                            itemBuilder: (_, idx) {
                                              final entry = sortedTypes[idx];
                                              final tColor = TestTypeVisuals.colorFor(entry.key);
                                              return Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 5.0, vertical: 1.5),
                                                alignment: Alignment.center,
                                                decoration: BoxDecoration(
                                                  color: tColor.withValues(alpha: 0.08),
                                                  borderRadius: BorderRadius.circular(4.0),
                                                ),
                                                child: Text(
                                                  '${TestTypeVisuals.shortName(entry.key)} ×${entry.value}',
                                                  style: TextStyle(
                                                    fontSize: 9.0,
                                                    fontWeight: FontWeight.w700,
                                                    color: tColor,
                                                    height: 1.0,
                                                  ),
                                                ),
                                              );
                                            },
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                );
              },
            ),
        ],
      ),
    );
  }
}
