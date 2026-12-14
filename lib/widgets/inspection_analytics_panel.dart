import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/ballistic_record.dart';
import 'dashboard_modern_widgets.dart';

/// Ultra-compact analytical overview strip for the Inspection Log screen.
/// Shows key KPIs, lot certification %, and clickable test-type filter pills in a
/// single slim horizontal bar so maximum screen height stays dedicated to the log table.
/// Click "Details" to optionally expand the 4-card breakdown.
class InspectionAnalyticsPanel extends StatelessWidget {
  final List<BallisticRecord> records;
  final List<BallisticRecord> testTypeScopeRecords;
  final bool isLotAcceptance;
  final int underProcessLotsCount;
  final int completedLotsCount;
  final String activeTestNameFilter;
  final bool isExpanded;
  final VoidCallback onToggleExpanded;
  final ValueChanged<String> onSelectTestType;

  static final NumberFormat _intFmt = NumberFormat('#,###');

  const InspectionAnalyticsPanel({
    super.key,
    required this.records,
    required this.testTypeScopeRecords,
    required this.isLotAcceptance,
    required this.underProcessLotsCount,
    required this.completedLotsCount,
    required this.activeTestNameFilter,
    required this.isExpanded,
    required this.onToggleExpanded,
    required this.onSelectTestType,
  });

  @override
  Widget build(BuildContext context) {
    int totalRounds = 0;
    int totalDefects = 0;
    int approvedCount = 0;
    int condCount = 0;
    int rejectedCount = 0;
    int retestCount = 0;
    int pendingCount = 0;
    final Set<String> activeCalibers = {};
    final Set<String> activeLots = {};

    for (final r in records) {
      totalRounds += r.produced;
      totalDefects += r.defects;
      if (r.caliber.trim().isNotEmpty) activeCalibers.add(r.caliber.trim());
      if (r.lotNo.trim().isNotEmpty) activeLots.add('${r.caliber.trim()}|${r.lotNo.trim()}');

      final st = r.status.trim().toLowerCase();
      if (st == 'approved') {
        approvedCount++;
      } else if (st.contains('condition')) {
        condCount++;
      } else if (st == 'rejected') {
        rejectedCount++;
      } else if (st == 'retest') {
        retestCount++;
      } else {
        pendingCount++;
      }
    }

    final double yieldRate = totalRounds > 0
        ? (((totalRounds - totalDefects) / totalRounds) * 100.0)
        : (records.isEmpty ? 100.0 : ((approvedCount + condCount) / records.length) * 100.0);

    final double passPct = records.isEmpty
        ? 100.0
        : ((approvedCount + condCount) / records.length) * 100.0;

    final Map<String, int> testTypeCounts = {};
    for (final r in testTypeScopeRecords) {
      final t = r.testName.trim().isNotEmpty ? r.testName.trim() : 'Other';
      testTypeCounts[t] = (testTypeCounts[t] ?? 0) + 1;
    }
    final sortedTypes = testTypeCounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    final int totalLots = underProcessLotsCount + completedLotsCount;
    final double completionPct = totalLots > 0 ? (completedLotsCount / totalLots) * 100.0 : 0.0;

    final Color yieldColor = yieldRate >= 95.0
        ? const Color(0xFF059669)
        : (yieldRate >= 85.0 ? const Color(0xFFD97706) : const Color(0xFFDC2626));

    return Container(
      width: double.infinity,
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
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Single Ultra-Compact Telemetry + Clickable Test-Type Strip
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 7.0),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.insights_rounded, size: 15.0, color: Color(0xFF0284C7)),
                        const SizedBox(width: 6.0),
                        _miniPill('${_intFmt.format(records.length)} tests', const Color(0xFF0284C7)),
                        const SizedBox(width: 5.0),
                        _miniPill('${_intFmt.format(totalRounds)} rds', const Color(0xFF6366F1)),
                        const SizedBox(width: 5.0),
                        _miniPill('${passPct.toStringAsFixed(0)}% pass', yieldColor),
                        if (rejectedCount > 0) ...[
                          const SizedBox(width: 5.0),
                          _miniPill('$rejectedCount rejected', const Color(0xFFDC2626)),
                        ],
                        if (retestCount > 0) ...[
                          const SizedBox(width: 5.0),
                          _miniPill('$retestCount retest', const Color(0xFFD97706)),
                        ],
                        if (isLotAcceptance && totalLots > 0) ...[
                          const SizedBox(width: 5.0),
                          _miniPill(
                            '${completionPct.toStringAsFixed(0)}% certified ($completedLotsCount/$totalLots)',
                            const Color(0xFF059669),
                          ),
                        ],
                        if (sortedTypes.isNotEmpty) ...[
                          Container(
                            height: 16.0,
                            width: 1.0,
                            margin: const EdgeInsets.symmetric(horizontal: 10.0),
                            color: const Color(0xFFE2E8F0),
                          ),
                          _testTypeFilterChip(
                            label: 'All',
                            count: testTypeScopeRecords.length,
                            color: const Color(0xFF0F172A),
                            isSelected: activeTestNameFilter == 'All',
                            onTap: () => onSelectTestType('All'),
                          ),
                          ...sortedTypes.map((e) {
                            final isSelected = activeTestNameFilter == e.key;
                            final color = TestTypeVisuals.colorFor(e.key);
                            return Padding(
                              padding: const EdgeInsets.only(left: 5.0),
                              child: _testTypeFilterChip(
                                label: TestTypeVisuals.shortName(e.key),
                                count: e.value,
                                color: color,
                                isSelected: isSelected,
                                onTap: () => onSelectTestType(isSelected ? 'All' : e.key),
                              ),
                            );
                          }),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8.0),
                InkWell(
                  onTap: onToggleExpanded,
                  borderRadius: BorderRadius.circular(6.0),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6.0, vertical: 3.0),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          isExpanded ? 'Compact' : 'Details',
                          style: const TextStyle(
                            fontSize: 11.0,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF0284C7),
                          ),
                        ),
                        const SizedBox(width: 2.0),
                        Icon(
                          isExpanded ? Icons.keyboard_arrow_up_rounded : Icons.keyboard_arrow_down_rounded,
                          size: 16.0,
                          color: const Color(0xFF0284C7),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),

          // Optional Expanded 4-Card Analytical Breakdown (slim height)
          if (isExpanded) ...[
            const Divider(height: 1.0, color: Color(0xFFF1F5F9)),
            Padding(
              padding: const EdgeInsets.fromLTRB(12.0, 9.0, 12.0, 10.0),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final double w = constraints.maxWidth;
                  final int cols = w >= 920 ? 4 : (w >= 540 ? 2 : 1);
                  const double gap = 10.0;
                  final double tileW = (w - gap * (cols - 1)) / cols;

                  return Wrap(
                    spacing: gap,
                    runSpacing: gap,
                    children: [
                      _metricCard(
                        width: tileW,
                        label: 'MATCHING INSPECTIONS',
                        value: _intFmt.format(records.length),
                        unit: 'tests',
                        subtitle: isLotAcceptance
                            ? '${activeLots.length} lots • ${_intFmt.format(totalRounds)} rds'
                            : '${_intFmt.format(totalRounds)} rds • ${activeCalibers.length} calibers',
                        accent: const Color(0xFF0284C7),
                        icon: Icons.fact_check_outlined,
                      ),
                      _metricCard(
                        width: tileW,
                        label: 'CONFORMANCE & YIELD',
                        value: '${yieldRate.toStringAsFixed(1)}%',
                        unit: 'yield',
                        subtitle: condCount > 0
                            ? '$approvedCount Approved • $condCount Cond.'
                            : '$approvedCount Approved (${passPct.toStringAsFixed(0)}% pass)',
                        accent: yieldColor,
                        icon: Icons.verified_outlined,
                      ),
                      _metricCard(
                        width: tileW,
                        label: 'EXCEPTIONS & ACTION',
                        value: '${rejectedCount + retestCount}',
                        unit: 'flagged',
                        subtitle: (rejectedCount + retestCount + pendingCount) == 0
                            ? 'All matching tests conforming'
                            : '$rejectedCount Reject • $retestCount Retest • $pendingCount Pending',
                        accent: rejectedCount > 0
                            ? const Color(0xFFDC2626)
                            : (retestCount > 0 ? const Color(0xFFD97706) : const Color(0xFF10B981)),
                        icon: Icons.warning_amber_rounded,
                      ),
                      if (isLotAcceptance)
                        _lotProgressCard(
                          width: tileW,
                          completed: completedLotsCount,
                          underProcess: underProcessLotsCount,
                          pct: completionPct,
                        )
                      else
                        _metricCard(
                          width: tileW,
                          label: 'ACTIVE SPECIFICATIONS',
                          value: '${activeCalibers.length}',
                          unit: 'calibers',
                          subtitle: '$totalDefects total defects logged',
                          accent: const Color(0xFF6366F1),
                          icon: Icons.tune_rounded,
                        ),
                    ],
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _miniPill(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7.5, vertical: 2.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(16.0),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }

  Widget _metricCard({
    required double width,
    required String label,
    required String value,
    required String unit,
    required String subtitle,
    required Color accent,
    required IconData icon,
  }) {
    return Container(
      width: width,
      padding: const EdgeInsets.symmetric(horizontal: 11.0, vertical: 8.0),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(9.0),
        border: Border.all(color: const Color(0xFFE2E8F0)),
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
                    fontSize: 9.0,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF64748B),
                    letterSpacing: 0.4,
                  ),
                ),
              ),
              Icon(icon, size: 13.5, color: accent),
            ],
          ),
          const SizedBox(height: 4.0),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                value,
                style: const TextStyle(
                  fontSize: 17.5,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF0F172A),
                  height: 1.0,
                ),
              ),
              const SizedBox(width: 4.0),
              Text(
                unit,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  color: accent,
                ),
              ),
              const SizedBox(width: 8.0),
              Expanded(
                child: Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                    fontSize: 10.5,
                    color: Color(0xFF64748B),
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _lotProgressCard({
    required double width,
    required int completed,
    required int underProcess,
    required double pct,
  }) {
    return Container(
      width: width,
      padding: const EdgeInsets.symmetric(horizontal: 11.0, vertical: 8.0),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(9.0),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'LOT CERTIFICATION',
                style: TextStyle(
                  fontSize: 9.0,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF64748B),
                  letterSpacing: 0.4,
                ),
              ),
              Text(
                '${pct.toStringAsFixed(0)}% ($completed/${completed + underProcess})',
                style: const TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF059669),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6.0),
          ClipRRect(
            borderRadius: BorderRadius.circular(5.0),
            child: LinearProgressIndicator(
              value: (pct / 100.0).clamp(0.0, 1.0),
              minHeight: 6.0,
              backgroundColor: const Color(0xFFE2E8F0),
              valueColor: const AlwaysStoppedAnimation<Color>(Color(0xFF10B981)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _testTypeFilterChip({
    required String label,
    required int count,
    required Color color,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16.0),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 3.0),
        decoration: BoxDecoration(
          color: isSelected ? color : Colors.white,
          borderRadius: BorderRadius.circular(16.0),
          border: Border.all(
            color: isSelected ? color : color.withValues(alpha: 0.35),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                color: isSelected ? Colors.white : color,
              ),
            ),
            const SizedBox(width: 4.0),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 4.5, vertical: 0.5),
              decoration: BoxDecoration(
                color: isSelected
                    ? Colors.white.withValues(alpha: 0.22)
                    : color.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8.0),
              ),
              child: Text(
                '$count',
                style: TextStyle(
                  fontSize: 9.5,
                  fontWeight: FontWeight.w800,
                  color: isSelected ? Colors.white : color,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
