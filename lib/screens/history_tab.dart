import 'dart:math' as math;
import 'dart:io';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import '../models/ballistic_record.dart';
import '../services/report_helper.dart';
import '../services/report_generator.dart';
import '../services/ai_analysis_service.dart';
import '../services/epvat_formula_helper.dart';
import '../services/date_parser_helper.dart';
import '../widgets/inspection_analytics_panel.dart';
import '../widgets/dashboard_modern_widgets.dart';
import 'entry_tab.dart';

class HistoryTab extends StatefulWidget {
  final String currentModule;
  final List<BallisticRecord> records;
  final VoidCallback onOpenFolder;
  final bool isAdmin;
  final String userRole;
  final bool canEditRecords;
  final bool canDeleteRecords;
  final bool canExportReports;
  final Function(BallisticRecord) onDeleteRecord;
  final Future<void> Function(BallisticRecord original, BallisticRecord updated)? onEditRecord;
  final String base64Logo;
  final Map<String, dynamic> adminRules;
  final VoidCallback? onClearDailyTestLogs;
  final String loggedInUser;
  final Future<void> Function(Map<String, dynamic> updatedRules)? onSaveRules;

  const HistoryTab({
    Key? key,
    required this.currentModule,
    required this.records,
    required this.onOpenFolder,
    required this.isAdmin,
    this.userRole = 'operator',
    this.canEditRecords = false,
    this.canDeleteRecords = false,
    this.canExportReports = true,
    required this.onDeleteRecord,
    this.onEditRecord,
    required this.base64Logo,
    this.adminRules = const {},
    this.onClearDailyTestLogs,
    this.loggedInUser = '',
    this.onSaveRules,
  }) : super(key: key);

  @override
  _HistoryTabState createState() => _HistoryTabState();
}

class _HistoryTabState extends State<HistoryTab> {
  bool get _isAdmin => widget.isAdmin || widget.userRole.toLowerCase() == 'admin';
  bool get _isTechnician => widget.userRole.toLowerCase() == 'technician';
  bool get _isOperator => !_isAdmin && !_isTechnician;
  final Set<String> _expandedCalibers = {};
  final _searchController = TextEditingController();
  final ScrollController _verticalScrollController = ScrollController();
  final ScrollController _horizontalScrollController = ScrollController();
  String _caliberFilter = 'All';
  String _caliberFamilyTab = 'All'; // Quick caliber family tabs: All | 5.56 | 5.45 | 7.62 | 9mm
  String _testNameFilter = 'All';
  String _statusFilter = 'All';
  String _lotFilter = 'All';
  String _hopperFilter = 'All';
  String _yearFilter = DateTime.now().year.toString();
  String _sortByFilter = 'Date of Inspection';
  int _lotAcceptanceTab = 0; // 0 = Lots Under Process, 1 = Completed Lots
  bool _showAnalyticsPanel = false;

  static const List<String> _majorCalibers = ['5.56', '5.45', '7.62', '9mm'];

  String _getMajorCaliber(String rawCaliber) {
    final c = rawCaliber.trim().toLowerCase();
    if (c.contains('5.45')) {
      return '5.45';
    }
    if (c.contains('5.56') || c.contains('.223') || c.contains('ss109') || c.contains('m193') || c.contains('m200')) {
      return '5.56';
    }
    if (c.contains('7.62') || c.contains('.308') || c.contains('m80') || c.contains('m82')) {
      return '7.62';
    }
    if (c.contains('9mm') || c.contains('9x19') || c.contains('para') || c.contains('luger') || c.contains('match') || c.contains('cmj')) {
      return '9mm';
    }
    return rawCaliber.trim().isNotEmpty ? rawCaliber.trim() : '5.56';
  }

  String _getRecordYear(BallisticRecord r) {
    // In Component Test, ALWAYS derive year strictly from Date & Time (never from supplier lot number)
    if (widget.currentModule == 'Component Test') {
      final dt = _parseRecordUserTime(r);
      if (dt.year > 1970) return dt.year.toString();
      final parsed = BallisticDateParser.resolveRecordDate(r);
      if (parsed != null && parsed.year > 1970) return parsed.year.toString();
      final ts = DateTime.tryParse(r.timestamp.trim());
      if (ts != null && ts.year > 1970) return ts.year.toString();
      return DateTime.now().year.toString();
    }
    final lotCandidate = r.lotNo.trim().isNotEmpty ? r.lotNo.trim() : r.hopperNo.trim();
    if (lotCandidate.isNotEmpty) {
      // Check /YY or -YY at end or after OMPC (e.g. "010 OMPC/26" -> 2026)
      final slashMatch = RegExp(r'[/\-](\d{2,4})\b').allMatches(lotCandidate).lastOrNull;
      if (slashMatch != null) {
        final yr = int.tryParse(slashMatch.group(1)!);
        if (yr != null) {
          final fullYr = yr < 100 ? 2000 + yr : yr;
          if (fullYr >= 2015 && fullYr <= 2050) return fullYr.toString();
        }
      }
      final yr4Match = RegExp(r'\b(20\d{2})\b').firstMatch(lotCandidate);
      if (yr4Match != null) {
        return yr4Match.group(1)!;
      }
    }
    final dt = _parseRecordUserTime(r);
    if (dt.year > 1970) return dt.year.toString();
    final ts = DateTime.tryParse(r.timestamp.trim());
    if (ts != null && ts.year > 1970) return ts.year.toString();
    return DateTime.now().year.toString();
  }

  List<String> _getRequiredTestsForCaliber(String caliber) {
    final reqMap = widget.adminRules['lot_acceptance_required_tests'];
    if (reqMap is Map) {
      for (final entry in reqMap.entries) {
        if (caliber.toLowerCase().contains(entry.key.toString().toLowerCase())) {
          final list = entry.value;
          if (list is List && list.isNotEmpty) {
            return list.map((e) => e.toString().trim()).toList();
          }
        }
      }
    }
    return const [
      'Waterproof Test',
      'Extraction Force Test',
      'Accuracy Test',
      'EPVAT test',
      'Function Test',
      'Residual Stress Test',
      'Primer Sensitivity Test',
      'Terminal Effect Test',
    ];
  }

  int _compareLotNumbers(String a, String b) {
    final sA = a.trim();
    final sB = b.trim();
    if (sA == sB) return 0;
    final regA = RegExp(r'(\d+)\s*(?:OMPC[/\s]*)?(\d+)?', caseSensitive: false).firstMatch(sA);
    final regB = RegExp(r'(\d+)\s*(?:OMPC[/\s]*)?(\d+)?', caseSensitive: false).firstMatch(sB);

    if (regA != null && regB != null) {
      final yrA = int.tryParse(regA.group(2) ?? '') ?? 0;
      final yrB = int.tryParse(regB.group(2) ?? '') ?? 0;
      if (yrA != yrB) {
        return yrB.compareTo(yrA);
      }
      final numA = int.tryParse(regA.group(1) ?? '') ?? 0;
      final numB = int.tryParse(regB.group(1) ?? '') ?? 0;
      if (numA != numB) {
        return numB.compareTo(numA);
      }
    }
    return sB.compareTo(sA);
  }

  int _compareLotNumbersAscending(String a, String b) {
    final sA = a.trim();
    final sB = b.trim();
    if (sA == sB) return 0;
    final regA = RegExp(r'(\d+)\s*(?:OMPC[/\s]*)?(\d+)?', caseSensitive: false).firstMatch(sA);
    final regB = RegExp(r'(\d+)\s*(?:OMPC[/\s]*)?(\d+)?', caseSensitive: false).firstMatch(sB);

    if (regA != null && regB != null) {
      final yrA = int.tryParse(regA.group(2) ?? '') ?? 0;
      final yrB = int.tryParse(regB.group(2) ?? '') ?? 0;
      if (yrA != yrB) {
        return yrA.compareTo(yrB);
      }
      final numA = int.tryParse(regA.group(1) ?? '') ?? 0;
      final numB = int.tryParse(regB.group(1) ?? '') ?? 0;
      if (numA != numB) {
        return numA.compareTo(numB);
      }
    }
    return sA.compareTo(sB);
  }

  bool _isLotCompleted(String caliber, String lotNo) {
    final completed = widget.adminRules['completed_lots'];
    if (completed is Map) {
      final k1 = '${caliber.trim()}|${lotNo.trim()}';
      final k2 = lotNo.trim();
      return completed.containsKey(k1) || completed.containsKey(k2);
    } else if (completed is List) {
      final k1 = '${caliber.trim()}|${lotNo.trim()}';
      final k2 = lotNo.trim();
      return completed.contains(k1) || completed.contains(k2);
    }
    return false;
  }

  Future<void> _markLotCompleted(String caliber, String lotNo) async {
    if (_isOperator) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Access restricted: Operators cannot mark lots completed. Only Ballistic Technicians can finalize lots.'),
          backgroundColor: Color(0xFFEF4444),
        ),
      );
      return;
    }

    final lotRecords = widget.records.where((rec) {
      return rec.caliber.trim().toLowerCase() == caliber.toLowerCase().trim() &&
             rec.lotNo.trim().toLowerCase() == lotNo.toLowerCase().trim();
    }).toList();
    final reqTests = _getRequiredTestsForCaliber(caliber);
    final missingTests = <String>[];
    for (final test in reqTests) {
      final testLower = test.toLowerCase();
      final matched = lotRecords.any((rec) {
        final t = rec.testName.toLowerCase();
        if (testLower.contains('waterproof') && t.contains('waterproof')) return true;
        if (testLower.contains('extraction') && t.contains('extraction')) return true;
        if (testLower.contains('accuracy') && t.contains('accuracy')) return true;
        if ((testLower.contains('epvat') || testLower.contains('pressure') || testLower.contains('velocity')) &&
            (t.contains('epvat') || t.contains('propellant'))) return true;
        if (testLower.contains('function') && t.contains('function')) return true;
        if ((testLower.contains('residual') || testLower.contains('stress')) &&
            (t.contains('residual') || t.contains('stress'))) return true;
        if (testLower.contains('primer') && t.contains('primer')) return true;
        if (testLower.contains('terminal') && t.contains('terminal')) return true;
        return t.contains(testLower) || testLower.contains(t);
      });
      if (!matched) {
        missingTests.add(test);
      }
    }

    if (missingTests.isNotEmpty && !_isAdmin) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Cannot mark completed: Tests are missing (${missingTests.join(", ")}). Only Admin can override and mark completed.'),
          backgroundColor: const Color(0xFFEF4444),
        ),
      );
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: missingTests.isNotEmpty ? const Color(0xFFF59E0B) : const Color(0xFF10B981), width: 1.5)),
        title: Row(
          children: [
            Icon(missingTests.isNotEmpty ? Icons.warning_amber_rounded : Icons.verified_rounded, color: missingTests.isNotEmpty ? const Color(0xFFF59E0B) : const Color(0xFF10B981), size: 24),
            const SizedBox(width: 8),
            Text(missingTests.isNotEmpty ? 'Admin Override: Finalize Lot' : 'Complete & Finalize Lot', style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Are you sure you want to finalize and transfer Lot $lotNo ($caliber) plus its certificate to "Completed Lots"?\n\nAll inspection reports will be sealed as reviewed and completed.',
              style: const TextStyle(color: Color(0xFFCBD5E1), fontSize: 13.5, height: 1.4),
            ),
            if (missingTests.isNotEmpty) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFFF59E0B).withOpacity(0.15),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: const Color(0xFFF59E0B).withOpacity(0.4)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.info_outline, color: Color(0xFFF59E0B), size: 16),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Admin Note: Missing tests: ${missingTests.join(", ")}. Overriding as Admin.',
                        style: const TextStyle(color: Color(0xFFFDE68A), fontSize: 11.5, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel', style: TextStyle(color: Color(0xFF94A3B8))),
          ),
          ElevatedButton.icon(
            onPressed: () => Navigator.of(ctx).pop(true),
            icon: const Icon(Icons.check_circle_outline, size: 16),
            label: Text(missingTests.isNotEmpty ? 'Confirm Admin Override' : 'Confirm Completed'),
            style: ElevatedButton.styleFrom(backgroundColor: missingTests.isNotEmpty ? const Color(0xFFF59E0B) : const Color(0xFF10B981)),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      final updatedRules = Map<String, dynamic>.from(widget.adminRules);
      final completedMap = Map<String, dynamic>.from(updatedRules['completed_lots'] as Map? ?? {});
      final lotKey = '${caliber.trim()}|${lotNo.trim()}';
      completedMap[lotKey] = {
        'completedAt': DateTime.now().toIso8601String(),
        'completedBy': widget.loggedInUser.isNotEmpty ? widget.loggedInUser : 'Technical Reviewer',
      };
      updatedRules['completed_lots'] = completedMap;
      if (widget.onSaveRules != null) {
        await widget.onSaveRules!(updatedRules);
      }
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Lot $lotNo ($caliber) finalized and transferred to Completed Lots!'),
          backgroundColor: const Color(0xFF10B981),
        ),
      );
    }
  }

  Future<void> _reopenLot(String caliber, String lotNo) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: const BorderSide(color: Color(0xFFF59E0B), width: 1.5)),
        title: Row(
          children: const [
            Icon(Icons.restart_alt_rounded, color: Color(0xFFF59E0B), size: 24),
            SizedBox(width: 8),
            Text('Reopen Lot', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
          ],
        ),
        content: Text(
          'Do you want to reopen Lot $lotNo ($caliber) and return it to "Lots Under Process" for additional testing or review?',
          style: const TextStyle(color: Color(0xFFCBD5E1), fontSize: 13.5, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel', style: TextStyle(color: Color(0xFF94A3B8))),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFF59E0B)),
            child: const Text('Reopen Lot'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      final updatedRules = Map<String, dynamic>.from(widget.adminRules);
      final completedMap = Map<String, dynamic>.from(updatedRules['completed_lots'] as Map? ?? {});
      final lotKey = '${caliber.trim()}|${lotNo.trim()}';
      completedMap.remove(lotKey);
      completedMap.remove(lotNo.trim());
      updatedRules['completed_lots'] = completedMap;
      if (widget.onSaveRules != null) {
        await widget.onSaveRules!(updatedRules);
      }
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Lot $lotNo returned to Lots Under Process.'),
          backgroundColor: const Color(0xFFF59E0B),
        ),
      );
    }
  }

  Future<void> _generateCertificateDirect(String caliber, String lotNo, {required bool isPdf}) async {
    if (_isOperator) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Access restricted: Only Ballistic Technicians or Admins can generate final lot certificates.'),
          backgroundColor: Color(0xFFEF4444),
        ),
      );
      return;
    }

    final lotRecords = widget.records.where((r) {
      return r.caliber.trim().toLowerCase() == caliber.trim().toLowerCase() &&
             r.lotNo.trim().toLowerCase() == lotNo.trim().toLowerCase();
    }).toList();
    if (lotRecords.isEmpty) return;

    final cleanCal = caliber.replaceAll(';', ' ').trim();
    final exportFilename = '${cleanCal}_Final_Lot_Acceptance_Certificate_$lotNo'.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');

    if (isPdf) {
      final htmlContent = ReportGenerator.generateHtml(
        lotRecords,
        'All',
        widget.currentModule,
        base64Logo: widget.base64Logo,
        adminRules: widget.adminRules,
        loggedInUser: widget.loggedInUser,
      );
      await ReportHelper.instance.printHtml(htmlContent: htmlContent, filename: exportFilename);
    } else {
      final docContent = ReportGenerator.generateWordHtml(
        lotRecords,
        'All',
        widget.currentModule,
        base64Logo: widget.base64Logo,
        adminRules: widget.adminRules,
        loggedInUser: widget.loggedInUser,
      );
      await ReportHelper.instance.downloadDoc(content: docContent, filename: '$exportFilename.doc');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Final Acceptance Certificate Word document downloaded: $exportFilename.doc'), backgroundColor: const Color(0xFF0284C7)),
      );
    }
  }

  Future<void> _generateDossierDirect(String caliber, String lotNo, {required bool isPdf}) async {
    if (_isOperator) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Access restricted: Only Ballistic Technicians or Admins can generate complete dossiers.'),
          backgroundColor: Color(0xFFEF4444),
        ),
      );
      return;
    }

    final lotRecords = widget.records.where((r) {
      return r.caliber.trim().toLowerCase() == caliber.trim().toLowerCase() &&
             r.lotNo.trim().toLowerCase() == lotNo.trim().toLowerCase();
    }).toList();
    if (lotRecords.isEmpty) return;

    final cleanCal = caliber.replaceAll(';', ' ').trim();
    final exportFilename = '${cleanCal}_Complete_Lot_Dossier_$lotNo'.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');

    if (isPdf) {
      final htmlContent = ReportGenerator.generateLotDossierHtml(
        lotRecords,
        widget.currentModule,
        base64Logo: widget.base64Logo,
        adminRules: widget.adminRules,
        loggedInUser: widget.loggedInUser,
      );
      await ReportHelper.instance.printHtml(htmlContent: htmlContent, filename: exportFilename);
    } else {
      final docContent = ReportGenerator.generateLotDossierWord(
        lotRecords,
        widget.currentModule,
        base64Logo: widget.base64Logo,
        adminRules: widget.adminRules,
        loggedInUser: widget.loggedInUser,
      );
      await ReportHelper.instance.downloadDoc(content: docContent, filename: '$exportFilename.doc');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Complete Dossier Word document downloaded: $exportFilename.doc'), backgroundColor: const Color(0xFF8B5CF6)),
      );
    }
  }

  static const List<String> defaultCalibers = [
    '5.56x45 SS109',
    '5.56x45 M193',
    '5.56x45 .223 69 grains',
    '5.56x45 .223 55 grains',
    '5.56x45 .223 77 grains',
    '5.56x45 M200 Blank',
    '7.62x51 M80',
    '7.62x51 .308',
    '7.62x51 M82',
    '9x19mm Para',
    '9x19mm Luger',
    '9x19mm Match',
    '9x19mm 124 grains CMJ',
  ];

  List<String> get calibers {
    final adminCalsRaw = widget.adminRules['calibers_list'];
    final List<String> adminCals = adminCalsRaw is List
        ? adminCalsRaw.map((e) => e.toString().trim()).where((s) => s.isNotEmpty).toList()
        : <String>[];

    if (widget.currentModule == 'Component Test') {
      final compCals = <String>[
        '5.56',
        '5.45',
        '7.62',
        '9mm',
        '5.56x45 .223 55 grains',
        '5.56x45 .223 69 grains',
        '5.56x45 .223 77 grains',
        '7.62x51 .308',
        '9x19mm 124 grains CMJ',
      ];
      for (final r in widget.records) {
        final rc = r.caliber.trim();
        if (rc.isNotEmpty && !compCals.contains(rc)) compCals.add(rc);
      }
      return compCals;
    }

    final merged = <String>[...defaultCalibers];
    for (final c in EntryTab.calibers) {
      if (c.trim().isNotEmpty && !merged.contains(c.trim())) merged.add(c.trim());
    }
    for (final c in adminCals) {
      if (!merged.contains(c)) merged.add(c);
    }
    for (final r in widget.records) {
      final rc = r.caliber.trim();
      if (rc.isNotEmpty && !merged.contains(rc)) merged.add(rc);
    }
    return merged;
  }

  static const List<String> _baseTestNames = [
    'Waterproof Test',
    'Extraction Force Test',
    'Accuracy Test',
    'EPVAT test',
    'Function Test',
    'Residual Stress Test',
    'Terminal Effect Test',
    'Firing Rate Cycle Test',
    'Primer Sensitivity Test',
    'Propellant Test',
    'Bullet components',
    'Component Experiment',
  ];

  @override
  void dispose() {
    _searchController.dispose();
    _verticalScrollController.dispose();
    _horizontalScrollController.dispose();
    super.dispose();
  }

  void _showRetestDialog(BallisticRecord r) {
    final bool canPerformRetest = widget.isAdmin ||
        widget.loggedInUser.isEmpty ||
        r.status.toLowerCase().contains('reject') ||
        r.status.toLowerCase().contains('retest') ||
        widget.canEditRecords ||
        r.operators.toLowerCase().contains(widget.loggedInUser.toLowerCase()) ||
        widget.loggedInUser.toLowerCase().contains(r.operators.toLowerCase());

    if (!canPerformRetest) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Access restricted: Only the original submitter (${r.operators}) or an Admin can perform this retest.'),
          backgroundColor: const Color(0xFFEF4444),
        ),
      );
      return;
    }

    final retestOpCtrl = TextEditingController(text: widget.loggedInUser.isNotEmpty ? widget.loggedInUser : r.operators);
    final retestShiftCtrl = TextEditingController(text: r.shift);
    final retestProducedCtrl = TextEditingController(text: '${r.produced}');
    final retestDefectsCtrl = TextEditingController(text: '${r.defects}');
    final retestNotesCtrl = TextEditingController();
    final retestLocationCtrl = TextEditingController(text: r.samplingLocation);
    String primerActionTaken = 'None / Retest Only';
    final primerNewInsertionDepthCtrl = TextEditingController(text: r.primerInsertionDepth);
    String selectedOutcome = 'Approved';

    // Test-specific parameter controllers pre-filled from r:
    final mouthSlowCtrl = TextEditingController(text: '${r.mouthSlow}');
    final mouthFastCtrl = TextEditingController(text: '${r.mouthFast}');
    final primerSlowCtrl = TextEditingController(text: '${r.primerSlow}');
    final primerFastCtrl = TextEditingController(text: '${r.primerFast}');

    final neckSlowCtrl = TextEditingController(text: '${r.neckSlow}');
    final neckFastCtrl = TextEditingController(text: '${r.neckFast}');
    final shoulderSlowCtrl = TextEditingController(text: '${r.shoulderSlow}');
    final shoulderFastCtrl = TextEditingController(text: '${r.shoulderFast}');
    final bodySlowCtrl = TextEditingController(text: '${r.bodySlow}');
    final bodyFastCtrl = TextEditingController(text: '${r.bodyFast}');
    final headSlowCtrl = TextEditingController(text: '${r.headSlow}');
    final headFastCtrl = TextEditingController(text: '${r.headFast}');
    final roomTempCtrl = TextEditingController(text: r.roomTemp);

    final extMinForceCtrl = TextEditingController(text: r.accMinX.isNotEmpty ? r.accMinX : (r.pressureBar.isNotEmpty ? r.pressureBar : ''));
    final extTypeCtrl = TextEditingController(text: r.extractionForceType);

    final accRadiusCtrl = TextEditingController(text: r.accMeanRadius);
    final accSDXCtrl = TextEditingController(text: r.accSDX);
    final accSDYCtrl = TextEditingController(text: r.accSDY);
    final accMaxDistCtrl = TextEditingController(text: r.accLargestDistance);
    final velMeanCtrl = TextEditingController(text: r.velMean);
    final velMinCtrl = TextEditingController(text: r.velMin);
    final velMaxCtrl = TextEditingController(text: r.velMax);
    final velSDCtrl = TextEditingController(text: r.velSD);

    final epvCartridgeTempCtrl = TextEditingController(text: r.cartridgeTemp);
    final epvMeanP1Ctrl = TextEditingController(text: r.epvatMeanPressure);
    final epvMaxP1Ctrl = TextEditingController(text: r.epvatMaxPressure);
    final epvMinP1Ctrl = TextEditingController(text: r.epvatMinPressure);
    final epvSDP1Ctrl = TextEditingController(text: r.epvatSDPressure);
    final epvMeanP2Ctrl = TextEditingController(text: r.epvatP2MeanPressure);
    final epvMaxP2Ctrl = TextEditingController(text: r.epvatP2MaxPressure);
    final epvActionTimeMeanCtrl = TextEditingController(text: r.actionTimeMean);

    final funcL1Ctrl = TextEditingController(text: '${r.functionLevel1}');
    final funcL2Ctrl = TextEditingController(text: '${r.functionLevel2}');
    final funcL3Ctrl = TextEditingController(text: '${r.functionLevel3}');
    final funcL4Ctrl = TextEditingController(text: '${r.functionLevel4}');
    final funcDetailsCtrl = TextEditingController(text: r.functionDefectDetails);

    final primerHbarCtrl = TextEditingController(text: r.primerHbar);
    final primerSDCtrl = TextEditingController(text: r.primerSD);
    final primerAllFireCtrl = TextEditingController(text: r.primerAllFireH);
    final primerNoFireCtrl = TextEditingController(text: r.primerNoFireH);

    final cyclicWeaponCtrl = TextEditingController(text: r.cyclicRateWeaponType);
    final cyclicRateValCtrl = TextEditingController(text: r.cyclicRateValue);

    final termHoleCtrl = TextEditingController(text: r.terminalHoleDiameter);
    final termSteelCtrl = TextEditingController(text: r.terminalSteelPenetration);
    final termVelCtrl = TextEditingController(text: r.terminalVelocity);

    Widget buildParamField(String label, TextEditingController ctrl, {bool isNumber = true, int flex = 1, Widget? suffixIcon}) {
      return Expanded(
        flex: flex,
        child: Padding(
          padding: const EdgeInsets.only(right: 8.0, bottom: 8.0),
          child: TextFormField(
            controller: ctrl,
            keyboardType: isNumber ? const TextInputType.numberWithOptions(decimal: true) : TextInputType.text,
            style: const TextStyle(color: Colors.white, fontSize: 12.0, fontFamily: 'JetBrainsMono'),
            decoration: InputDecoration(
              labelText: label,
              labelStyle: const TextStyle(color: Color(0xFF94A3B8), fontSize: 10.5),
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 8.0),
              filled: true,
              fillColor: const Color(0xFF0F172A),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(6.0), borderSide: const BorderSide(color: Color(0xFF334155))),
              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(6.0), borderSide: const BorderSide(color: Color(0xFF334155))),
              focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(6.0), borderSide: const BorderSide(color: Color(0xFFF59E0B))),
              suffixIcon: suffixIcon,
            ),
          ),
        ),
      );
    }

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            Color outcomeColor = const Color(0xFF10B981);
            if (selectedOutcome == 'Rejected') outcomeColor = const Color(0xFFEF4444);
            if (selectedOutcome == 'Approved with condition') outcomeColor = const Color(0xFF0284C7);

            return AlertDialog(
              backgroundColor: const Color(0xFF1E293B),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16.0),
                side: const BorderSide(color: Color(0xFFF59E0B), width: 1.5),
              ),
              title: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8.0),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF59E0B).withOpacity(0.2),
                      borderRadius: BorderRadius.circular(8.0),
                    ),
                    child: const Icon(Icons.replay_circle_filled_rounded, color: Color(0xFFF59E0B), size: 24.0),
                  ),
                  const SizedBox(width: 12.0),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Execute Retest Verification',
                          style: TextStyle(color: Colors.white, fontSize: 16.0, fontWeight: FontWeight.bold),
                        ),
                        Text(
                          'Original Test: ${r.testName} | ${r.caliber} | Lot: ${r.lotNo}',
                          style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 12.0),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              content: SizedBox(
                width: 640.0,
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // 1. Original Summary Box
                      Container(
                        padding: const EdgeInsets.all(12.0),
                        decoration: BoxDecoration(
                          color: const Color(0xFF0F172A),
                          borderRadius: BorderRadius.circular(8.0),
                          border: Border.all(color: const Color(0xFF334155)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Row(
                              children: [
                                Icon(Icons.info_outline, color: Color(0xFF38BDF8), size: 16.0),
                                SizedBox(width: 6.0),
                                Text(
                                  'ORIGINAL INSPECTION SUMMARY',
                                  style: TextStyle(color: Color(0xFF38BDF8), fontSize: 11.0, fontWeight: FontWeight.bold, letterSpacing: 0.5),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8.0),
                            Row(
                              children: [
                                Expanded(child: Text('Submitter: ${r.operators}', style: const TextStyle(color: Colors.white70, fontSize: 12.0))),
                                Expanded(child: Text('Date: ${r.testTime.isNotEmpty ? r.testTime : r.timestamp}', style: const TextStyle(color: Colors.white70, fontSize: 12.0))),
                              ],
                            ),
                            const SizedBox(height: 4.0),
                            Row(
                              children: [
                                Expanded(child: Text('Original Qty: ${r.produced} rounds', style: const TextStyle(color: Colors.white70, fontSize: 12.0))),
                                Expanded(child: Text('Original Defects: ${r.defects}', style: const TextStyle(color: Colors.white70, fontSize: 12.0))),
                              ],
                            ),
                            Builder(
                              builder: (_) {
                                final origRemarks = ReportGenerator.cleanRemarks(r.notes);
                                if (origRemarks.isNotEmpty) {
                                  return Padding(
                                    padding: const EdgeInsets.only(top: 4.0),
                                    child: Text('Original Remarks: $origRemarks', style: const TextStyle(color: Color(0xFFFBBF24), fontSize: 11.5)),
                                  );
                                }
                                return const SizedBox.shrink();
                              },
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 16.0),

                      // 2. Pre-filled Parameters Card
                      Container(
                        padding: const EdgeInsets.all(12.0),
                        decoration: BoxDecoration(
                          color: const Color(0xFF0F172A).withOpacity(0.6),
                          borderRadius: BorderRadius.circular(8.0),
                          border: Border.all(color: const Color(0xFF334155)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                const Text(
                                  'RETEST PARAMETERS (PRE-FILLED)',
                                  style: TextStyle(color: Color(0xFF38BDF8), fontSize: 11.0, fontWeight: FontWeight.bold, letterSpacing: 0.5),
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF0284C7).withOpacity(0.15),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: const Text('Adjust if retest measurements differ', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0)),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10.0),

                            // Fields according to test type
                            if (r.testName == 'Waterproof Test') ...[
                              Row(
                                children: [
                                  buildParamField('Retest Sample Qty', retestProducedCtrl),
                                  buildParamField('Total Leaks / Defects', retestDefectsCtrl),
                                  Expanded(
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(horizontal: 4.0, vertical: 4.0),
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          const Text(
                                            'Sampling Location',
                                            style: TextStyle(color: Color(0xFF8E96A3), fontSize: 10.5, fontWeight: FontWeight.bold),
                                          ),
                                          const SizedBox(height: 4.0),
                                          Builder(builder: (context) {
                                            final adminLocs = widget.adminRules['sample_locations'];
                                            final locList = <String>{};
                                            if (adminLocs is List && adminLocs.isNotEmpty) {
                                              for (final l in adminLocs) {
                                                if (l != null && l.toString().trim().isNotEmpty) {
                                                  locList.add(l.toString().trim());
                                                }
                                              }
                                            } else {
                                              locList.addAll([
                                                'After Packing machine',
                                                'Priming machine',
                                                'PC530',
                                                'PB31/14',
                                                'PD26',
                                                'After visual inspection',
                                                'After link machine',
                                              ]);
                                            }
                                            if (r.samplingLocation.isNotEmpty) locList.add(r.samplingLocation);
                                            final currentVal = retestLocationCtrl.text.trim();
                                            final effectiveVal = currentVal.isNotEmpty && locList.contains(currentVal)
                                                ? currentVal
                                                : (locList.isNotEmpty ? locList.first : '');
                                            if (currentVal.isEmpty && effectiveVal.isNotEmpty) {
                                              retestLocationCtrl.text = effectiveVal;
                                            }
                                            return DropdownButtonFormField<String>(
                                              value: effectiveVal.isNotEmpty ? effectiveVal : null,
                                              dropdownColor: const Color(0xFF1E293B),
                                              isExpanded: true,
                                              style: const TextStyle(color: Colors.white, fontSize: 12.0),
                                              decoration: InputDecoration(
                                                isDense: true,
                                                filled: true,
                                                fillColor: Colors.black.withOpacity(0.2),
                                                contentPadding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 8.0),
                                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(6.0), borderSide: BorderSide(color: Colors.white.withOpacity(0.06))),
                                                enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(6.0), borderSide: BorderSide(color: Colors.white.withOpacity(0.06))),
                                                focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(6.0), borderSide: const BorderSide(color: Color(0xFF38BDF8))),
                                              ),
                                              items: locList.map((loc) => DropdownMenuItem<String>(
                                                value: loc,
                                                child: Text(loc, overflow: TextOverflow.ellipsis),
                                              )).toList(),
                                              onChanged: (val) {
                                                if (val != null) {
                                                  setDialogState(() {
                                                    retestLocationCtrl.text = val;
                                                  });
                                                }
                                              },
                                            );
                                          }),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              Row(
                                children: [
                                  buildParamField('Mouth Slow', mouthSlowCtrl),
                                  buildParamField('Mouth Fast', mouthFastCtrl),
                                  buildParamField('Primer Slow', primerSlowCtrl),
                                  buildParamField('Primer Fast', primerFastCtrl),
                                ],
                              ),
                            ] else if (r.testName == 'Residual Stress Test') ...[
                              Row(
                                children: [
                                  buildParamField('Retest Sample Qty', retestProducedCtrl),
                                  buildParamField('Total Cracks / Splits', retestDefectsCtrl),
                                  buildParamField('Room Temp °C', roomTempCtrl, isNumber: false),
                                ],
                              ),
                              Row(
                                children: [
                                  buildParamField('Neck Slow', neckSlowCtrl),
                                  buildParamField('Neck Fast', neckFastCtrl),
                                  buildParamField('Shoulder Slow', shoulderSlowCtrl),
                                  buildParamField('Shoulder Fast', shoulderFastCtrl),
                                ],
                              ),
                              Row(
                                children: [
                                  buildParamField('Body Slow', bodySlowCtrl),
                                  buildParamField('Body Fast', bodyFastCtrl),
                                  buildParamField('Head Slow', headSlowCtrl),
                                  buildParamField('Head Fast', headFastCtrl),
                                ],
                              ),
                            ] else if (r.testName == 'Extraction Force Test') ...[
                              Row(
                                children: [
                                  buildParamField('Retest Sample Qty', retestProducedCtrl),
                                  buildParamField('Min Extraction Force (N)', extMinForceCtrl),
                                  buildParamField('Force Type', extTypeCtrl, isNumber: false),
                                ],
                              ),
                            ] else if (r.testName == 'Accuracy Test') ...[
                              Row(
                                children: [
                                  buildParamField('Retest Sample Qty', retestProducedCtrl),
                                  buildParamField('Mean Radius (mm)', accRadiusCtrl),
                                  buildParamField('Largest Distance (mm)', accMaxDistCtrl),
                                ],
                              ),
                              Row(
                                children: [
                                  buildParamField('SD X (mm)', accSDXCtrl),
                                  buildParamField('SD Y (mm)', accSDYCtrl),
                                ],
                              ),
                              Row(
                                children: [
                                  buildParamField('Mean Velocity (m/s)', velMeanCtrl),
                                  buildParamField('Min Velocity (m/s)', velMinCtrl),
                                  buildParamField('Max Velocity (m/s)', velMaxCtrl),
                                  buildParamField('SD Velocity (m/s)', velSDCtrl),
                                ],
                              ),
                            ] else if (r.testName == 'EPVAT test' || r.testName == 'Propellant Test') ...[
                              Row(
                                children: [
                                  buildParamField('Retest Sample Qty', retestProducedCtrl),
                                  buildParamField('Cartridge Temp °C', epvCartridgeTempCtrl, isNumber: false),
                                ],
                              ),
                              Row(
                                children: [
                                  buildParamField('P1 Mean (bar)', epvMeanP1Ctrl),
                                  buildParamField('P1 Max (bar)', epvMaxP1Ctrl),
                                  buildParamField('P1 Min (bar)', epvMinP1Ctrl),
                                  buildParamField('P1 SD (bar)', epvSDP1Ctrl),
                                ],
                              ),
                              Row(
                                children: [
                                  buildParamField('P2 Mean (bar)', epvMeanP2Ctrl),
                                  buildParamField('P2 Max (bar)', epvMaxP2Ctrl),
                                ],
                              ),
                              Row(
                                children: [
                                  buildParamField('Action Time Mean (ms)', epvActionTimeMeanCtrl),
                                  buildParamField('Mean Vel (m/s)', velMeanCtrl),
                                  buildParamField('SD Vel (m/s)', velSDCtrl),
                                ],
                              ),
                            ] else if (r.testName == 'Function Test') ...[
                              Row(
                                children: [
                                  buildParamField('Retest Sample Qty', retestProducedCtrl),
                                  buildParamField('Cartridge Temp °C', epvCartridgeTempCtrl, isNumber: false),
                                  buildParamField('Defect Details', funcDetailsCtrl, isNumber: false, flex: 2),
                                ],
                              ),
                              Row(
                                children: [
                                  buildParamField('Level 1 Critical', funcL1Ctrl),
                                  buildParamField('Level 2 Major', funcL2Ctrl),
                                  buildParamField('Level 3 Minor', funcL3Ctrl),
                                  buildParamField('Level 4 Minor', funcL4Ctrl),
                                ],
                              ),
                            ] else if (r.testName == 'Primer Sensitivity Test') ...[
                              Row(
                                children: [
                                  buildParamField('Retest Sample Qty', retestProducedCtrl),
                                  buildParamField('Mean Height H̄ (mm)', primerHbarCtrl),
                                  buildParamField('SD S (mm)', primerSDCtrl),
                                ],
                              ),
                              Row(
                                children: [
                                  buildParamField('Min All-Fire H (mm)', primerAllFireCtrl),
                                  buildParamField('Max No-Fire H (mm)', primerNoFireCtrl),
                                ],
                              ),
                            ] else if (r.testName == 'Firing Rate Cycle Test') ...[
                              Row(
                                children: [
                                  buildParamField('Retest Sample Qty', retestProducedCtrl),
                                  buildParamField('Weapon Category', cyclicWeaponCtrl, isNumber: false),
                                  buildParamField('Cyclic Rate (rpm)', cyclicRateValCtrl),
                                ],
                              ),
                            ] else if (r.testName == 'Terminal Effect Test') ...[
                              Row(
                                children: [
                                  buildParamField('Retest Sample Qty', retestProducedCtrl),
                                  buildParamField('Hole Diameter (mm)', termHoleCtrl, isNumber: false),
                                  buildParamField('Steel Penetration', termSteelCtrl, isNumber: false),
                                  buildParamField('Terminal Vel (m/s)', termVelCtrl),
                                ],
                              ),
                            ] else ...[
                              Row(
                                children: [
                                  buildParamField('Retest Sample Qty', retestProducedCtrl),
                                  buildParamField('Defects Count', retestDefectsCtrl),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: 16.0),

                      // 3. Retest Inspector & Outcome
                      const Text(
                        'RETEST VERIFICATION & DISPOSITION',
                        style: TextStyle(color: Color(0xFFF59E0B), fontSize: 11.5, fontWeight: FontWeight.bold, letterSpacing: 0.5),
                      ),
                      const SizedBox(height: 10.0),
                      Row(
                        children: [
                          Expanded(
                            flex: 3,
                            child: TextFormField(
                              controller: retestOpCtrl,
                              style: const TextStyle(color: Colors.white, fontSize: 13.0),
                              decoration: InputDecoration(
                                labelText: 'Retest Inspector',
                                labelStyle: const TextStyle(color: Color(0xFF94A3B8), fontSize: 12.0),
                                filled: true,
                                fillColor: const Color(0xFF0F172A),
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8.0), borderSide: const BorderSide(color: Color(0xFF334155))),
                                enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8.0), borderSide: const BorderSide(color: Color(0xFF334155))),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10.0),
                          Expanded(
                            flex: 2,
                            child: TextFormField(
                              controller: retestShiftCtrl,
                              style: const TextStyle(color: Colors.white, fontSize: 13.0),
                              decoration: InputDecoration(
                                labelText: 'Shift',
                                labelStyle: const TextStyle(color: Color(0xFF94A3B8), fontSize: 12.0),
                                filled: true,
                                fillColor: const Color(0xFF0F172A),
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8.0), borderSide: const BorderSide(color: Color(0xFF334155))),
                                enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8.0), borderSide: const BorderSide(color: Color(0xFF334155))),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12.0),

                      // Retest Outcome Dropdown
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 4.0),
                        decoration: BoxDecoration(
                          color: const Color(0xFF0F172A),
                          borderRadius: BorderRadius.circular(8.0),
                          border: Border.all(color: outcomeColor),
                        ),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<String>(
                            value: selectedOutcome,
                            isExpanded: true,
                            dropdownColor: const Color(0xFF1E293B),
                            style: TextStyle(
                              color: outcomeColor,
                              fontSize: 13.5,
                              fontWeight: FontWeight.bold,
                            ),
                            items: const [
                              DropdownMenuItem(
                                value: 'Approved',
                                child: Row(
                                  children: [
                                    Icon(Icons.check_circle_rounded, color: Color(0xFF10B981), size: 18.0),
                                    SizedBox(width: 8.0),
                                    Text('Approved (Retest Passed)', style: TextStyle(color: Color(0xFF10B981))),
                                  ],
                                ),
                              ),
                              DropdownMenuItem(
                                value: 'Approved with condition',
                                child: Row(
                                  children: [
                                    Icon(Icons.verified_user_rounded, color: Color(0xFF0284C7), size: 18.0),
                                    SizedBox(width: 8.0),
                                    Text('Approved with condition', style: TextStyle(color: Color(0xFF0284C7))),
                                  ],
                                ),
                              ),
                              DropdownMenuItem(
                                value: 'Rejected',
                                child: Row(
                                  children: [
                                    Icon(Icons.cancel_rounded, color: Color(0xFFEF4444), size: 18.0),
                                    SizedBox(width: 8.0),
                                    Text('Rejected (Retest Failed)', style: TextStyle(color: Color(0xFFEF4444))),
                                  ],
                                ),
                              ),
                            ],
                            onChanged: (v) {
                              if (v != null) {
                                setDialogState(() => selectedOutcome = v);
                              }
                            },
                          ),
                        ),
                      ),
                      const SizedBox(height: 12.0),

                      // 4. Retest Findings & Remarks
                      TextFormField(
                        controller: retestNotesCtrl,
                        maxLines: 3,
                        style: const TextStyle(color: Colors.white, fontSize: 13.0),
                        decoration: InputDecoration(
                          labelText: 'Retest Findings & Remarks',
                          labelStyle: const TextStyle(color: Color(0xFF94A3B8), fontSize: 12.0),
                          hintText: 'Enter specific retest measurements, conditions observed, and reason for disposition...',
                          hintStyle: const TextStyle(color: Color(0xFF64748B), fontSize: 12.0),
                          filled: true,
                          fillColor: const Color(0xFF0F172A),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8.0), borderSide: const BorderSide(color: Color(0xFF334155))),
                          enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8.0), borderSide: const BorderSide(color: Color(0xFF334155))),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('Cancel', style: TextStyle(color: Color(0xFF94A3B8))),
                ),
                ElevatedButton.icon(
                  onPressed: () async {
                    String? statsErr;
                    if (r.testName == 'Accuracy Test') {
                      statsErr ??= ReportGenerator.validateStatsNotIdentical(
                        'Retest Velocity',
                        maxStr: velMaxCtrl.text,
                        minStr: velMinCtrl.text,
                        meanStr: velMeanCtrl.text,
                        sdStr: velSDCtrl.text,
                      );
                    } else if (r.testName == 'EPVAT test' || r.testName == 'Propellant Test') {
                      statsErr ??= ReportGenerator.validateStatsNotIdentical(
                        'Retest Chamber P1',
                        maxStr: epvMaxP1Ctrl.text,
                        minStr: epvMinP1Ctrl.text,
                        meanStr: epvMeanP1Ctrl.text,
                        sdStr: epvSDP1Ctrl.text,
                      );
                      statsErr ??= ReportGenerator.validateStatsNotIdentical(
                        'Retest Port P2',
                        maxStr: epvMaxP2Ctrl.text,
                        meanStr: epvMeanP2Ctrl.text,
                      );
                      statsErr ??= ReportGenerator.validateStatsNotIdentical(
                        'Retest Velocity',
                        meanStr: velMeanCtrl.text,
                        sdStr: velSDCtrl.text,
                      );
                    }
                    if (statsErr != null) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(statsErr), backgroundColor: const Color(0xFFEF4444)),
                      );
                      return;
                    }

                    final op = retestOpCtrl.text.trim().isNotEmpty ? retestOpCtrl.text.trim() : r.operators;
                    final shift = retestShiftCtrl.text.trim().isNotEmpty ? retestShiftCtrl.text.trim() : r.shift;
                    String newRemarks = retestNotesCtrl.text.trim();
                    final timestamp = DateFormat('yyyy-MM-dd HH:mm').format(DateTime.now());

                    String finalStatus;
                    if (selectedOutcome == 'Approved') {
                      finalStatus = 'Approved (Retest Passed)';
                    } else if (selectedOutcome == 'Approved with condition') {
                      finalStatus = 'Approved with condition';
                    } else {
                      finalStatus = 'Rejected (Retest Failed)';
                    }

                    final remarksHeader = '[RETEST by $op on $timestamp - Outcome: $finalStatus]';
                    if (r.testName == 'Waterproof Test') {
                      final isPC110 = retestLocationCtrl.text.trim().contains('PC110');
                      final isPassed = selectedOutcome.toLowerCase().contains('approved') || selectedOutcome.toLowerCase().contains('pass');
                      if (isPC110 && isPassed && !newRemarks.toLowerCase().contains('sealant applied')) {
                        newRemarks = newRemarks.isEmpty ? 'sealant applied' : '$newRemarks (sealant applied)';
                      }
                    }
                    final updatedNotes = r.notes.isNotEmpty
                        ? (newRemarks.isNotEmpty ? '${r.notes}\n$remarksHeader: $newRemarks' : '${r.notes}\n$remarksHeader')
                        : (newRemarks.isNotEmpty ? '$remarksHeader: $newRemarks' : remarksHeader);

                    final retestMetricsMap = <String, dynamic>{
                      if (r.testName == 'Waterproof Test') ...{
                        'samplingLocation': retestLocationCtrl.text.trim(),
                        'mouthSlow': int.tryParse(mouthSlowCtrl.text.trim()) ?? 0,
                        'mouthFast': int.tryParse(mouthFastCtrl.text.trim()) ?? 0,
                        'primerSlow': int.tryParse(primerSlowCtrl.text.trim()) ?? 0,
                        'primerFast': int.tryParse(primerFastCtrl.text.trim()) ?? 0,
                      } else if (r.testName == 'Function Test') ...{
                        'functionLevel1': int.tryParse(funcL1Ctrl.text.trim()) ?? 0,
                        'functionLevel2': int.tryParse(funcL2Ctrl.text.trim()) ?? 0,
                        'functionLevel3': int.tryParse(funcL3Ctrl.text.trim()) ?? 0,
                        'functionLevel4': int.tryParse(funcL4Ctrl.text.trim()) ?? 0,
                        'functionDefectDetails': funcDetailsCtrl.text.trim(),
                        'cartridgeTemp': epvCartridgeTempCtrl.text.trim(),
                      } else if (r.testName == 'Residual Stress Test') ...{
                        'neckSlow': int.tryParse(neckSlowCtrl.text.trim()) ?? 0,
                        'neckFast': int.tryParse(neckFastCtrl.text.trim()) ?? 0,
                        'shoulderSlow': int.tryParse(shoulderSlowCtrl.text.trim()) ?? 0,
                        'shoulderFast': int.tryParse(shoulderFastCtrl.text.trim()) ?? 0,
                        'bodySlow': int.tryParse(bodySlowCtrl.text.trim()) ?? 0,
                        'bodyFast': int.tryParse(bodyFastCtrl.text.trim()) ?? 0,
                        'headSlow': int.tryParse(headSlowCtrl.text.trim()) ?? 0,
                        'headFast': int.tryParse(headFastCtrl.text.trim()) ?? 0,
                        'roomTemp': roomTempCtrl.text.trim(),
                      } else if (r.testName == 'Accuracy Test') ...{
                        'accMeanRadius': accRadiusCtrl.text.trim(),
                        'accSDX': accSDXCtrl.text.trim(),
                        'accSDY': accSDYCtrl.text.trim(),
                        'accLargestDistance': accMaxDistCtrl.text.trim(),
                        'velMean': velMeanCtrl.text.trim(),
                        'velMin': velMinCtrl.text.trim(),
                        'velMax': velMaxCtrl.text.trim(),
                        'velSD': velSDCtrl.text.trim(),
                      } else if (r.testName == 'EPVAT test' || r.testName == 'Propellant Test') ...{
                        'epvatMeanPressure': epvMeanP1Ctrl.text.trim(),
                        'epvatMaxPressure': epvMaxP1Ctrl.text.trim(),
                        'epvatMinPressure': epvMinP1Ctrl.text.trim(),
                        'epvatSDPressure': epvSDP1Ctrl.text.trim(),
                        'epvatP2MeanPressure': epvMeanP2Ctrl.text.trim(),
                        'epvatP2MaxPressure': epvMaxP2Ctrl.text.trim(),
                        'actionTimeMean': epvActionTimeMeanCtrl.text.trim(),
                        'velMean': velMeanCtrl.text.trim(),
                        'velSD': velSDCtrl.text.trim(),
                        'cartridgeTemp': epvCartridgeTempCtrl.text.trim(),
                      } else if (r.testName == 'Primer Sensitivity Test') ...{
                        'primerHbar': primerHbarCtrl.text.trim(),
                        'primerSD': primerSDCtrl.text.trim(),
                        'primerAllFireH': primerAllFireCtrl.text.trim(),
                        'primerNoFireH': primerNoFireCtrl.text.trim(),
                      } else if (r.testName == 'Extraction Force Test') ...{
                        'accMinX': extMinForceCtrl.text.trim(),
                        'extractionForceType': extTypeCtrl.text.trim(),
                      } else if (r.testName == 'Firing Rate Cycle Test') ...{
                        'cyclicRateWeaponType': cyclicWeaponCtrl.text.trim(),
                        'cyclicRateValue': cyclicRateValCtrl.text.trim(),
                      } else if (r.testName == 'Terminal Effect Test') ...{
                        'terminalHoleDiameter': termHoleCtrl.text.trim(),
                        'terminalSteelPenetration': termSteelCtrl.text.trim(),
                        'terminalVelocity': termVelCtrl.text.trim(),
                      }
                    };
                    final retestMetricsJson = jsonEncode(retestMetricsMap);

                    final parsedRetestProduced = int.tryParse(retestProducedCtrl.text.trim()) ?? (r.retestProduced > 0 ? r.retestProduced : r.produced);
                    final int calculatedRetestDefects;
                    if (r.testName == 'Waterproof Test') {
                      calculatedRetestDefects = (retestMetricsMap['mouthSlow'] as int? ?? 0) +
                          (retestMetricsMap['mouthFast'] as int? ?? 0) +
                          (retestMetricsMap['primerSlow'] as int? ?? 0) +
                          (retestMetricsMap['primerFast'] as int? ?? 0);
                    } else if (r.testName == 'Function Test') {
                      calculatedRetestDefects = (retestMetricsMap['functionLevel1'] as int? ?? 0) +
                          (retestMetricsMap['functionLevel2'] as int? ?? 0) +
                          (retestMetricsMap['functionLevel3'] as int? ?? 0) +
                          (retestMetricsMap['functionLevel4'] as int? ?? 0);
                    } else if (r.testName == 'Residual Stress Test') {
                      calculatedRetestDefects = (retestMetricsMap['neckSlow'] as int? ?? 0) +
                          (retestMetricsMap['neckFast'] as int? ?? 0) +
                          (retestMetricsMap['shoulderSlow'] as int? ?? 0) +
                          (retestMetricsMap['shoulderFast'] as int? ?? 0) +
                          (retestMetricsMap['bodySlow'] as int? ?? 0) +
                          (retestMetricsMap['bodyFast'] as int? ?? 0) +
                          (retestMetricsMap['headSlow'] as int? ?? 0) +
                          (retestMetricsMap['headFast'] as int? ?? 0);
                    } else {
                      calculatedRetestDefects = int.tryParse(retestDefectsCtrl.text.trim()) ?? 0;
                    }

                    final updatedRecord = r.copyWith(
                      isRetest: true,
                      retestTimestamp: timestamp,
                      retestOperator: op,
                      retestNotes: newRemarks,
                      retestStatus: selectedOutcome,
                      originalStatus: r.originalStatus.isNotEmpty ? r.originalStatus : r.status,
                      status: finalStatus,
                      notes: updatedNotes,
                      samplingLocation: retestLocationCtrl.text.trim().isNotEmpty
                          ? retestLocationCtrl.text.trim()
                          : r.samplingLocation,
                      retestProduced: parsedRetestProduced,
                      retestDefects: calculatedRetestDefects,
                      retestMetrics: retestMetricsJson,
                    );

                    Navigator.of(ctx).pop();

                    if (widget.onEditRecord != null) {
                      await widget.onEditRecord!(r, updatedRecord);
                    }

                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text('Retest submitted successfully for lot "${r.lotNo}". Final status: $finalStatus'),
                          backgroundColor: selectedOutcome == 'Rejected' ? const Color(0xFFEF4444) : (selectedOutcome == 'Approved with condition' ? const Color(0xFF0284C7) : const Color(0xFF10B981)),
                        ),
                      );
                    }
                  },
                  icon: const Icon(Icons.check, size: 16.0),
                  label: const Text('Save Retest Report', style: TextStyle(fontWeight: FontWeight.bold)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFF59E0B),
                    foregroundColor: Colors.black,
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  void _showAiAnalysisDialog(BallisticRecord r) {
    final rec = AiAnalysisService.instance.analyzeRecord(r, adminRules: widget.adminRules);

    showDialog(
      context: context,
      builder: (BuildContext ctx) {
        return AlertDialog(
          backgroundColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16.0),
            side: const BorderSide(color: Color(0xFFBAE6FD), width: 1.5),
          ),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8.0),
                decoration: BoxDecoration(
                  color: const Color(0xFFE0F2FE),
                  borderRadius: BorderRadius.circular(8.0),
                ),
                child: const Icon(Icons.auto_awesome, color: Color(0xFF0284C7), size: 22.0),
              ),
              const SizedBox(width: 12.0),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'AI Advisory: ${rec.testName}',
                      style: const TextStyle(color: Color(0xFF0F172A), fontSize: 16.0, fontWeight: FontWeight.bold),
                    ),
                    Text(
                      'Lot: ${r.lotNo} • Caliber: ${r.caliber} • ${r.testTime.isNotEmpty ? r.testTime : r.timestamp}',
                      style: const TextStyle(color: Color(0xFF0284C7), fontSize: 11.5, fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 4.0),
                decoration: BoxDecoration(
                  color: rec.statusColor.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(6.0),
                  border: Border.all(color: rec.statusColor.withOpacity(0.3)),
                ),
                child: Text(
                  rec.status,
                  style: TextStyle(color: rec.statusColor, fontSize: 11.0, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620.0, maxHeight: 520.0),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Summary Banner
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12.0),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF0F9FF),
                      borderRadius: BorderRadius.circular(8.0),
                      border: Border.all(color: const Color(0xFFBAE6FD)),
                    ),
                    child: Text(
                      rec.summary,
                      style: const TextStyle(color: Color(0xFF0F172A), fontSize: 13.0, height: 1.4),
                    ),
                  ),
                  const SizedBox(height: 16.0),

                  // Key Metrics
                  if (rec.keyMetrics.isNotEmpty) ...[
                    const Text('KEY METRICS', style: TextStyle(color: Color(0xFF0369A1), fontSize: 10.5, fontWeight: FontWeight.bold, letterSpacing: 0.5)),
                    const SizedBox(height: 8.0),
                    Wrap(
                      spacing: 8.0,
                      runSpacing: 8.0,
                      children: rec.keyMetrics.entries.map((e) {
                        return Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 6.0),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF8FAFC),
                            borderRadius: BorderRadius.circular(6.0),
                            border: Border.all(color: const Color(0xFFE2E8F0)),
                          ),
                          child: RichText(
                            text: TextSpan(
                              style: const TextStyle(fontSize: 11.5),
                              children: [
                                TextSpan(text: '${e.key}: ', style: const TextStyle(color: Color(0xFF64748B))),
                                TextSpan(text: e.value, style: const TextStyle(color: Color(0xFF0F172A), fontWeight: FontWeight.bold, fontFamily: 'JetBrainsMono')),
                              ],
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 16.0),
                  ],

                  // Diagnostic Findings
                  const Text('DIAGNOSTIC FINDINGS', style: TextStyle(color: Color(0xFF0369A1), fontSize: 10.5, fontWeight: FontWeight.bold, letterSpacing: 0.5)),
                  const SizedBox(height: 8.0),
                  ...rec.findings.map((f) => Padding(
                    padding: const EdgeInsets.only(bottom: 6.0),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.fiber_manual_record, color: Color(0xFF0284C7), size: 8.0),
                        const SizedBox(width: 8.0),
                        Expanded(child: Text(f, style: const TextStyle(color: Color(0xFF334155), fontSize: 12.0, height: 1.35))),
                      ],
                    ),
                  )),
                  const SizedBox(height: 16.0),

                  // Actionable Recommendations
                  const Text('RECOMMENDATIONS', style: TextStyle(color: Color(0xFF059669), fontSize: 10.5, fontWeight: FontWeight.bold, letterSpacing: 0.5)),
                  const SizedBox(height: 8.0),
                  ...rec.recommendations.map((rc) => Container(
                    margin: const EdgeInsets.only(bottom: 8.0),
                    padding: const EdgeInsets.all(10.0),
                    decoration: BoxDecoration(
                      color: const Color(0xFFECFDF5),
                      borderRadius: BorderRadius.circular(6.0),
                      border: Border.all(color: const Color(0xFFA7F3D0)),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.check_circle_outline, color: Color(0xFF059669), size: 15.0),
                        const SizedBox(width: 8.0),
                        Expanded(child: Text(rc, style: const TextStyle(color: Color(0xFF065F46), fontSize: 12.0, height: 1.35))),
                      ],
                    ),
                  )),
                ],
              ),
            ),
          ),
          actions: [
            ElevatedButton(
              onPressed: () => Navigator.of(ctx).pop(),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF0284C7),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6.0)),
              ),
              child: const Text('Close'),
            ),
          ],
        );
      },
    );
  }

  void _confirmDelete(BallisticRecord record) {
    showDialog(
      context: context,
      builder: (BuildContext ctx) {
        return AlertDialog(
          backgroundColor: const Color(0xFF344D6E),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12.0),
            side: const BorderSide(color: Color(0xFF1E3A8A)),
          ),
          title: Row(
            children: const [
              Icon(Icons.warning_amber_rounded, color: Color(0xFFEF4444)),
              SizedBox(width: 8.0),
              Text('Confirm Deletion', style: TextStyle(color: Colors.white, fontSize: 18.0, fontWeight: FontWeight.bold)),
            ],
          ),
          content: const Text(
            'are you sure want to delete the report',
            style: TextStyle(color: Color(0xFF94A3B8), fontSize: 14.0),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel', style: TextStyle(color: Color(0xFF64748B))),
            ),
            ElevatedButton(
              onPressed: () {
                Navigator.of(ctx).pop();
                widget.onDeleteRecord(record);
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFEF4444),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6.0)),
              ),
              child: const Text('Delete'),
            ),
          ],
        );
      },
    );
  }

  void _showEditRecordDialog(BallisticRecord r) {
    // 1. Basic Metadata Controllers
    final operatorsController = TextEditingController(text: r.operators);
    final lotNoController = TextEditingController(text: r.lotNo);
    final producedController = TextEditingController(text: '${r.produced}');
    final defectsController = TextEditingController(text: '${r.defects}');
    final notesController = TextEditingController(text: ReportGenerator.cleanRemarks(r.notes));

    // 2. Waterproof Test
    final pressureController = TextEditingController(text: r.pressureBar);
    final viscosityController = TextEditingController(text: r.viscosity);
    final locationController = TextEditingController(text: r.samplingLocation);
    final mouthSlowController = TextEditingController(text: '${r.mouthSlow}');
    final mouthFastController = TextEditingController(text: '${r.mouthFast}');
    final primerSlowController = TextEditingController(text: '${r.primerSlow}');
    final primerFastController = TextEditingController(text: '${r.primerFast}');

    // 3. Residual Stress Test
    final roomTempController = TextEditingController(text: r.roomTemp);
    final neckSlowController = TextEditingController(text: '${r.neckSlow}');
    final neckFastController = TextEditingController(text: '${r.neckFast}');
    final shoulderSlowController = TextEditingController(text: '${r.shoulderSlow}');
    final shoulderFastController = TextEditingController(text: '${r.shoulderFast}');
    final bodySlowController = TextEditingController(text: '${r.bodySlow}');
    final bodyFastController = TextEditingController(text: '${r.bodyFast}');
    final headSlowController = TextEditingController(text: '${r.headSlow}');
    final headFastController = TextEditingController(text: '${r.headFast}');

    // 4. Accuracy Test
    final barrelSNController = TextEditingController(text: r.barrelSN);
    final barrelTypeController = TextEditingController(text: r.barrelType);
    final velocityDistanceController = TextEditingController(text: r.velocityDistance);
    final accRadiusController = TextEditingController(text: r.accMeanRadius);
    final accMaxDistController = TextEditingController(text: r.accLargestDistance);
    final accMeanXController = TextEditingController(text: r.accMeanX);
    final accMaxXController = TextEditingController(text: r.accMaxX);
    final accMinXController = TextEditingController(text: r.accMinX);
    final accRangeXController = TextEditingController(text: r.accRangeX);
    final accSDXController = TextEditingController(text: r.accSDX);
    final accMeanYController = TextEditingController(text: r.accMeanY);
    final accMaxYController = TextEditingController(text: r.accMaxY);
    final accMinYController = TextEditingController(text: r.accMinY);
    final accRangeYController = TextEditingController(text: r.accRangeY);
    final accSDYController = TextEditingController(text: r.accSDY);
    final velMeanController = TextEditingController(text: r.velMean);
    final velMinController = TextEditingController(text: r.velMin);
    final velMaxController = TextEditingController(text: r.velMax);
    final velRangeController = TextEditingController(text: r.velRange);
    final velSDController = TextEditingController(text: r.velSD);

    // 5. EPVAT Test Multi-Temperature Setup
    final relatedEpvRecords = widget.records.where((rec) =>
      (rec.testName == 'EPVAT test' || rec.testName == 'Propellant Test' || rec.testName.toLowerCase().contains('epvat')) &&
      rec.lotNo.trim() == r.lotNo.trim() &&
      rec.caliber.trim() == r.caliber.trim()
    ).toList();
    final epvVars = EpvatFormulaHelper.extractVariablesFromRecords(
      relatedEpvRecords.isNotEmpty ? relatedEpvRecords : [r]
    );
    String epvFmt(double? val) {
      if (val == null || val == 0.0) return '';
      return (val % 1 == 0) ? val.toInt().toString() : val.toStringAsFixed(1);
    }

    String epvActiveTempTab = '+21';
    final rTemp = r.cartridgeTemp;
    if (rTemp.contains('52') && !rTemp.contains('21')) {
      epvActiveTempTab = '+52';
    } else if ((rTemp.contains('54') || rTemp.contains('32')) && !rTemp.contains('21')) {
      epvActiveTempTab = '-54';
    }

    // Helper to find recorded values from related records if current record r is for a specific temperature
    BallisticRecord findTempRec(String t) {
      return relatedEpvRecords.firstWhere(
        (rec) => rec.cartridgeTemp.contains(t),
        orElse: () => r,
      );
    }
    final r21 = findTempRec('21');
    final r52 = findTempRec('52');
    final r54 = relatedEpvRecords.firstWhere(
      (rec) => rec.cartridgeTemp.contains('54') || rec.cartridgeTemp.contains('32'),
      orElse: () => r,
    );

    // +21 °C (Ambient)
    final epv21MeanP1 = TextEditingController(text: (r21.cartridgeTemp.contains('21') && r21.epvatMeanPressure.isNotEmpty) ? r21.epvatMeanPressure : epvFmt(epvVars['p1_mean_21']));
    final epv21MaxP1 = TextEditingController(text: (r21.cartridgeTemp.contains('21') && r21.epvatMaxPressure.isNotEmpty) ? r21.epvatMaxPressure : epvFmt(epvVars['p1_max_21']));
    final epv21MinP1 = TextEditingController(text: (r21.cartridgeTemp.contains('21') && r21.epvatMinPressure.isNotEmpty) ? r21.epvatMinPressure : epvFmt(epvVars['p1_min_21']));
    final epv21SDP1 = TextEditingController(text: (r21.cartridgeTemp.contains('21') && r21.epvatSDPressure.isNotEmpty) ? r21.epvatSDPressure : epvFmt(epvVars['p1_sd_21']));
    final epv21MeanP2 = TextEditingController(text: (r21.cartridgeTemp.contains('21') && r21.epvatP2MeanPressure.isNotEmpty) ? r21.epvatP2MeanPressure : epvFmt(epvVars['p2_mean_21']));
    final epv21MaxP2 = TextEditingController(text: (r21.cartridgeTemp.contains('21') && r21.epvatP2MaxPressure.isNotEmpty) ? r21.epvatP2MaxPressure : epvFmt(epvVars['p2_max_21']));
    final epv21MinP2 = TextEditingController(text: (r21.cartridgeTemp.contains('21') && r21.epvatP2MinPressure.isNotEmpty) ? r21.epvatP2MinPressure : epvFmt(epvVars['p2_min_21']));
    final epv21SDP2 = TextEditingController(text: (r21.cartridgeTemp.contains('21') && r21.epvatP2SDPressure.isNotEmpty) ? r21.epvatP2SDPressure : epvFmt(epvVars['p2_sd_21']));
    final epv21VelMean = TextEditingController(text: (r21.cartridgeTemp.contains('21') && r21.velMean.isNotEmpty) ? r21.velMean : epvFmt(epvVars['vel_mean_21']));
    final epv21VelMax = TextEditingController(text: (r21.cartridgeTemp.contains('21') && r21.velMax.isNotEmpty) ? r21.velMax : epvFmt(epvVars['vel_max_21']));
    final epv21VelMin = TextEditingController(text: (r21.cartridgeTemp.contains('21') && r21.velMin.isNotEmpty) ? r21.velMin : epvFmt(epvVars['vel_min_21']));
    final epv21VelSD = TextEditingController(text: (r21.cartridgeTemp.contains('21') && r21.velSD.isNotEmpty) ? r21.velSD : epvFmt(epvVars['vel_sd_21']));
    final epv21ActMean = TextEditingController(text: (r21.cartridgeTemp.contains('21') && r21.actionTimeMean.isNotEmpty) ? r21.actionTimeMean : epvFmt(epvVars['action_time_mean_21']));
    final epv21ActSD = TextEditingController(text: (r21.cartridgeTemp.contains('21') && r21.actionTimeSD.isNotEmpty) ? r21.actionTimeSD : epvFmt(epvVars['action_time_sd_21']));

    // +52 °C (Hot)
    final epv52MeanP1 = TextEditingController(text: (r52.cartridgeTemp.contains('52') && r52.epvatMeanPressure.isNotEmpty) ? r52.epvatMeanPressure : epvFmt(epvVars['p1_mean_52']));
    final epv52MaxP1 = TextEditingController(text: (r52.cartridgeTemp.contains('52') && r52.epvatMaxPressure.isNotEmpty) ? r52.epvatMaxPressure : epvFmt(epvVars['p1_max_52']));
    final epv52MinP1 = TextEditingController(text: (r52.cartridgeTemp.contains('52') && r52.epvatMinPressure.isNotEmpty) ? r52.epvatMinPressure : epvFmt(epvVars['p1_min_52']));
    final epv52SDP1 = TextEditingController(text: (r52.cartridgeTemp.contains('52') && r52.epvatSDPressure.isNotEmpty) ? r52.epvatSDPressure : epvFmt(epvVars['p1_sd_52']));
    final epv52MeanP2 = TextEditingController(text: (r52.cartridgeTemp.contains('52') && r52.epvatP2MeanPressure.isNotEmpty) ? r52.epvatP2MeanPressure : epvFmt(epvVars['p2_mean_52']));
    final epv52MaxP2 = TextEditingController(text: (r52.cartridgeTemp.contains('52') && r52.epvatP2MaxPressure.isNotEmpty) ? r52.epvatP2MaxPressure : epvFmt(epvVars['p2_max_52']));
    final epv52MinP2 = TextEditingController(text: (r52.cartridgeTemp.contains('52') && r52.epvatP2MinPressure.isNotEmpty) ? r52.epvatP2MinPressure : epvFmt(epvVars['p2_min_52']));
    final epv52SDP2 = TextEditingController(text: (r52.cartridgeTemp.contains('52') && r52.epvatP2SDPressure.isNotEmpty) ? r52.epvatP2SDPressure : epvFmt(epvVars['p2_sd_52']));
    final epv52VelMean = TextEditingController(text: (r52.cartridgeTemp.contains('52') && r52.velMean.isNotEmpty) ? r52.velMean : epvFmt(epvVars['vel_mean_52']));
    final epv52VelMax = TextEditingController(text: (r52.cartridgeTemp.contains('52') && r52.velMax.isNotEmpty) ? r52.velMax : epvFmt(epvVars['vel_max_52']));
    final epv52VelMin = TextEditingController(text: (r52.cartridgeTemp.contains('52') && r52.velMin.isNotEmpty) ? r52.velMin : epvFmt(epvVars['vel_min_52']));
    final epv52VelSD = TextEditingController(text: (r52.cartridgeTemp.contains('52') && r52.velSD.isNotEmpty) ? r52.velSD : epvFmt(epvVars['vel_sd_52']));
    final epv52ActMean = TextEditingController(text: (r52.cartridgeTemp.contains('52') && r52.actionTimeMean.isNotEmpty) ? r52.actionTimeMean : epvFmt(epvVars['action_time_mean_52']));
    final epv52ActSD = TextEditingController(text: (r52.cartridgeTemp.contains('52') && r52.actionTimeSD.isNotEmpty) ? r52.actionTimeSD : epvFmt(epvVars['action_time_sd_52']));

    // -54 °C (Cold)
    final epv54MeanP1 = TextEditingController(text: ((r54.cartridgeTemp.contains('54') || r54.cartridgeTemp.contains('32')) && r54.epvatMeanPressure.isNotEmpty) ? r54.epvatMeanPressure : epvFmt(epvVars['p1_mean_54'] ?? epvVars['p1_mean_32']));
    final epv54MaxP1 = TextEditingController(text: ((r54.cartridgeTemp.contains('54') || r54.cartridgeTemp.contains('32')) && r54.epvatMaxPressure.isNotEmpty) ? r54.epvatMaxPressure : epvFmt(epvVars['p1_max_54'] ?? epvVars['p1_max_32']));
    final epv54MinP1 = TextEditingController(text: ((r54.cartridgeTemp.contains('54') || r54.cartridgeTemp.contains('32')) && r54.epvatMinPressure.isNotEmpty) ? r54.epvatMinPressure : epvFmt(epvVars['p1_min_54'] ?? epvVars['p1_min_32']));
    final epv54SDP1 = TextEditingController(text: ((r54.cartridgeTemp.contains('54') || r54.cartridgeTemp.contains('32')) && r54.epvatSDPressure.isNotEmpty) ? r54.epvatSDPressure : epvFmt(epvVars['p1_sd_54'] ?? epvVars['p1_sd_32']));
    final epv54MeanP2 = TextEditingController(text: ((r54.cartridgeTemp.contains('54') || r54.cartridgeTemp.contains('32')) && r54.epvatP2MeanPressure.isNotEmpty) ? r54.epvatP2MeanPressure : epvFmt(epvVars['p2_mean_54'] ?? epvVars['p2_mean_32']));
    final epv54MaxP2 = TextEditingController(text: ((r54.cartridgeTemp.contains('54') || r54.cartridgeTemp.contains('32')) && r54.epvatP2MaxPressure.isNotEmpty) ? r54.epvatP2MaxPressure : epvFmt(epvVars['p2_max_54'] ?? epvVars['p2_max_32']));
    final epv54MinP2 = TextEditingController(text: ((r54.cartridgeTemp.contains('54') || r54.cartridgeTemp.contains('32')) && r54.epvatP2MinPressure.isNotEmpty) ? r54.epvatP2MinPressure : epvFmt(epvVars['p2_min_54'] ?? epvVars['p2_min_32']));
    final epv54SDP2 = TextEditingController(text: ((r54.cartridgeTemp.contains('54') || r54.cartridgeTemp.contains('32')) && r54.epvatP2SDPressure.isNotEmpty) ? r54.epvatP2SDPressure : epvFmt(epvVars['p2_sd_54'] ?? epvVars['p2_sd_32']));
    final epv54VelMean = TextEditingController(text: ((r54.cartridgeTemp.contains('54') || r54.cartridgeTemp.contains('32')) && r54.velMean.isNotEmpty) ? r54.velMean : epvFmt(epvVars['vel_mean_54'] ?? epvVars['vel_mean_32']));
    final epv54VelMax = TextEditingController(text: ((r54.cartridgeTemp.contains('54') || r54.cartridgeTemp.contains('32')) && r54.velMax.isNotEmpty) ? r54.velMax : epvFmt(epvVars['vel_max_54'] ?? epvVars['vel_max_32']));
    final epv54VelMin = TextEditingController(text: ((r54.cartridgeTemp.contains('54') || r54.cartridgeTemp.contains('32')) && r54.velMin.isNotEmpty) ? r54.velMin : epvFmt(epvVars['vel_min_54'] ?? epvVars['vel_min_32']));
    final epv54VelSD = TextEditingController(text: ((r54.cartridgeTemp.contains('54') || r54.cartridgeTemp.contains('32')) && r54.velSD.isNotEmpty) ? r54.velSD : epvFmt(epvVars['vel_sd_54'] ?? epvVars['vel_sd_32']));
    final epv54ActMean = TextEditingController(text: ((r54.cartridgeTemp.contains('54') || r54.cartridgeTemp.contains('32')) && r54.actionTimeMean.isNotEmpty) ? r54.actionTimeMean : epvFmt(epvVars['action_time_mean_54'] ?? epvVars['action_time_mean_32']));
    final epv54ActSD = TextEditingController(text: ((r54.cartridgeTemp.contains('54') || r54.cartridgeTemp.contains('32')) && r54.actionTimeSD.isNotEmpty) ? r54.actionTimeSD : epvFmt(epvVars['action_time_sd_54'] ?? epvVars['action_time_sd_32']));

    final epvCartridgeTempController = TextEditingController(text: r.cartridgeTemp.isNotEmpty ? r.cartridgeTemp : '+21');
    final epvPressureUnitController = TextEditingController(text: r.epvatPressureUnit.isNotEmpty ? r.epvatPressureUnit : 'bar');
    final epvPressureTypeController = TextEditingController(text: r.epvatPressureType);
    final epvSensor1Controller = TextEditingController(text: r.epvatSensor1);
    final epvSensor2Controller = TextEditingController(text: r.epvatSensor2);

    // 6. Function Test
    final funcL1Controller = TextEditingController(text: '${r.functionLevel1}');
    final funcL2Controller = TextEditingController(text: '${r.functionLevel2}');
    final funcL3Controller = TextEditingController(text: '${r.functionLevel3}');
    final funcL4Controller = TextEditingController(text: '${r.functionLevel4}');
    final funcDetailsController = TextEditingController(text: r.functionDefectDetails);

    // 7. Extraction Force Test
    final extTypeController = TextEditingController(text: r.extractionForceType.isNotEmpty ? r.extractionForceType : 'Bullet');
    final extMinForceController = TextEditingController(text: r.accMinX);
    final extMeanForceController = TextEditingController(text: r.accMeanX);
    final extMaxForceController = TextEditingController(text: r.accMaxX);
    final extSDForceController = TextEditingController(text: r.accSDX);

    // 8. Primer Sensitivity Test
    final primerLotController = TextEditingController(text: r.primerLot);
    final primerSupplierController = TextEditingController(text: r.primerSupplier);
    final primerInsertionDepthController = TextEditingController(text: r.primerInsertionDepth);
    final primerHbarController = TextEditingController(text: r.primerHbar);
    final primerSDController = TextEditingController(text: r.primerSD);
    final primerAllFireController = TextEditingController(text: r.primerAllFireH);
    final primerNoFireController = TextEditingController(text: r.primerNoFireH);

    void updatePrimerFormulas() {
      final hm = double.tryParse(primerHbarController.text.trim());
      final sd = double.tryParse(primerSDController.text.trim());
      if (hm != null && sd != null) {
        final af = hm + (5 * sd);
        final nf = hm - (2 * sd);
        primerAllFireController.text = (af % 1 == 0) ? af.toInt().toString() : af.toStringAsFixed(2);
        primerNoFireController.text = (nf % 1 == 0) ? nf.toInt().toString() : nf.toStringAsFixed(2);
      }
    }

    // 9. Propellant Test
    final propellantLotController = TextEditingController(text: r.propellantLot);
    final propellantSupplierController = TextEditingController(text: r.propellantSupplier);
    final propellantCodeController = TextEditingController(text: r.propellantCode);
    final propellantChargeController = TextEditingController(text: r.propellantCharge);

    // 10. Cyclic Rate Test
    final cyclicWeaponController = TextEditingController(text: r.cyclicRateWeaponType);
    final cyclicAmmoController = TextEditingController(text: r.cyclicRateAmmoType.isNotEmpty ? r.cyclicRateAmmoType : 'Linked');
    final cyclicRateValController = TextEditingController(text: r.cyclicRateValue);
    final cyclicMinController = TextEditingController(text: r.cyclicRateMin);
    final cyclicMaxController = TextEditingController(text: r.cyclicRateMax);

    // 11. Terminal Effect Test
    final termHoleController = TextEditingController(text: r.terminalHoleDiameter);
    final termSteelController = TextEditingController(text: r.terminalSteelPenetration);
    final termAlumController = TextEditingController(text: r.terminalAluminumPenetration);
    final termVelController = TextEditingController(text: r.terminalVelocity);

    // 12. Retest Fields
    final retestOpController = TextEditingController(text: r.retestOperator);
    final retestNotesController = TextEditingController(text: ReportGenerator.cleanRemarks(r.retestNotes));
    final retestProducedController = TextEditingController(text: '${r.retestProduced > 0 ? r.retestProduced : r.produced}');
    final retestDefectsController = TextEditingController(text: '${r.retestDefects}');
    String editRetestStatus = r.retestStatus.isNotEmpty ? r.retestStatus : 'Approved';

    final timestampController = TextEditingController(text: r.timestamp);
    final testTimeController = TextEditingController(text: r.testTime);
    String editTestName = r.testName;
    String editShift = r.shift;
    String editStatus = r.status;
    String editCaliber = r.caliber;
    String editLocation = locationController.text.trim();

    final List<String> allDialogTestTypes = [
      'Waterproof Test',
      'Residual Stress Test',
      'Accuracy Test',
      'EPVAT test',
      'Function Test',
      'Extraction Force Test',
      'Primer Sensitivity Test',
      'Propellant Test',
      'Bullet components',
      'Component Experiment',
      'Firing Rate Cycle Test',
      'Terminal Effect Test',
    ];
    if (!allDialogTestTypes.contains(editTestName)) {
      allDialogTestTypes.insert(0, editTestName);
    }

    final bool isComponentRecord = widget.currentModule == 'Component Test' || r.module == 'Component Test';
    final List<String> dialogCaliberOptions = isComponentRecord
        ? ((editTestName == 'Accuracy Test' || editTestName == 'Bullet components')
            ? <String>[
                '5.56x45 .223 55 grains',
                '5.56x45 .223 69 grains',
                '5.56x45 .223 77 grains',
                '7.62x51 .308',
                '9x19mm 124 grains CMJ',
              ]
            : <String>['5.56', '7.62', '9mm'])
        : <String>[...calibers];
    if (!isComponentRecord) {
      for (final c in EntryTab.calibers) {
        if (c.trim().isNotEmpty && !dialogCaliberOptions.contains(c.trim())) {
          dialogCaliberOptions.add(c.trim());
        }
      }
      final adminCalsRaw = widget.adminRules['calibers_list'];
      if (adminCalsRaw is List) {
        for (final c in adminCalsRaw) {
          final cs = c.toString().trim();
          if (cs.isNotEmpty && !dialogCaliberOptions.contains(cs)) {
            dialogCaliberOptions.add(cs);
          }
        }
      }
    }
    if (editCaliber.trim().isNotEmpty && !dialogCaliberOptions.contains(editCaliber.trim())) {
      dialogCaliberOptions.insert(0, editCaliber.trim());
    }

    final List<String> dialogSampleLocations = [];
    final adminLocs = widget.adminRules['sample_locations'];
    if (adminLocs is List && adminLocs.isNotEmpty) {
      for (var l in adminLocs) {
        final locStr = l.toString().trim();
        if (locStr.isNotEmpty && !dialogSampleLocations.contains(locStr)) {
          dialogSampleLocations.add(locStr);
        }
      }
    } else {
      dialogSampleLocations.addAll([
        'After Packing machine',
        'Priming machine',
        'PC530',
        'PB31/14',
        'PD26',
        'After visual inspection',
        'After link machine',
      ]);
    }
    if (locationController.text.trim().isNotEmpty && !dialogSampleLocations.contains(locationController.text.trim())) {
      dialogSampleLocations.add(locationController.text.trim());
    }
    if (!dialogSampleLocations.contains('Other (Custom)')) {
      dialogSampleLocations.add('Other (Custom)');
    }

    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final isMobile = MediaQuery.of(context).size.width < 600;

            String calcEpvatStatus() {
              final epv = widget.adminRules['epvat'] ?? {};
              final formulasMap = Map<String, dynamic>.from(epv['custom_formulas'] ?? {});
              final list = EpvatFormulaHelper.getFormulasForCaliber(
                formulasMap,
                editCaliber,
                isThreeTemp: true,
              );
              if (list.isEmpty) return 'Approved';

              final vars = <String, double>{};
              void addTempVars(
                String sfx,
                TextEditingController meanP1,
                TextEditingController maxP1,
                TextEditingController minP1,
                TextEditingController sdP1,
                TextEditingController meanP2,
                TextEditingController maxP2,
                TextEditingController minP2,
                TextEditingController sdP2,
                TextEditingController meanV,
                TextEditingController maxV,
                TextEditingController minV,
                TextEditingController sdV,
                TextEditingController meanAt,
                TextEditingController sdAt,
              ) {
                final p1m = double.tryParse(meanP1.text.trim()) ?? 0.0;
                final p1mx = double.tryParse(maxP1.text.trim()) ?? 0.0;
                final p1mn = double.tryParse(minP1.text.trim()) ?? 0.0;
                final p1s = double.tryParse(sdP1.text.trim()) ?? 0.0;
                vars['p1_mean_$sfx'] = p1m;
                vars['p1_max_$sfx'] = p1mx;
                vars['p1_max_individual_$sfx'] = p1mx;
                vars['p1_min_$sfx'] = p1mn;
                vars['p1_range_$sfx'] = (p1mx > p1mn && p1mn > 0) ? (p1mx - p1mn) : 0.0;
                vars['p1_sd_$sfx'] = p1s;

                final p2m = double.tryParse(meanP2.text.trim()) ?? 0.0;
                final p2mx = double.tryParse(maxP2.text.trim()) ?? 0.0;
                final p2mn = double.tryParse(minP2.text.trim()) ?? 0.0;
                final p2s = double.tryParse(sdP2.text.trim()) ?? 0.0;
                vars['p2_mean_$sfx'] = p2m;
                vars['p2_max_$sfx'] = p2mx;
                vars['p2_min_$sfx'] = p2mn;
                vars['p2_range_$sfx'] = (p2mx > p2mn && p2mn > 0) ? (p2mx - p2mn) : 0.0;
                vars['p2_sd_$sfx'] = p2s;

                final vm = double.tryParse(meanV.text.trim()) ?? 0.0;
                final vmx = double.tryParse(maxV.text.trim()) ?? 0.0;
                final vmn = double.tryParse(minV.text.trim()) ?? 0.0;
                final vs = double.tryParse(sdV.text.trim()) ?? 0.0;
                vars['vel_mean_$sfx'] = vm;
                vars['vel_max_$sfx'] = vmx;
                vars['vel_min_$sfx'] = vmn;
                vars['vel_range_$sfx'] = (vmx > vmn && vmn > 0) ? (vmx - vmn) : 0.0;
                vars['vel_sd_$sfx'] = vs;

                final atm = double.tryParse(meanAt.text.trim()) ?? 0.0;
                final ats = double.tryParse(sdAt.text.trim()) ?? 0.0;
                vars['action_time_mean_$sfx'] = atm;
                vars['action_time_sd_$sfx'] = ats;

                if (sfx == '21') {
                  vars['p1_mean'] = p1m;
                  vars['p1_max'] = p1mx;
                  vars['p1_max_individual'] = p1mx;
                  vars['p1_min'] = p1mn;
                  vars['p1_range'] = vars['p1_range_21'] ?? 0.0;
                  vars['p1_sd'] = p1s;
                  vars['p2_mean'] = p2m;
                  vars['p2_max'] = p2mx;
                  vars['p2_min'] = p2mn;
                  vars['p2_range'] = vars['p2_range_21'] ?? 0.0;
                  vars['p2_sd'] = p2s;
                  vars['vel_mean'] = vm;
                  vars['vel_max'] = vmx;
                  vars['vel_min'] = vmn;
                  vars['vel_range'] = vars['vel_range_21'] ?? 0.0;
                  vars['vel_sd'] = vs;
                  vars['action_time_mean'] = atm;
                  vars['action_time_sd'] = ats;
                }
              }

              addTempVars('21', epv21MeanP1, epv21MaxP1, epv21MinP1, epv21SDP1, epv21MeanP2, epv21MaxP2, epv21MinP2, epv21SDP2, epv21VelMean, epv21VelMax, epv21VelMin, epv21VelSD, epv21ActMean, epv21ActSD);
              addTempVars('52', epv52MeanP1, epv52MaxP1, epv52MinP1, epv52SDP1, epv52MeanP2, epv52MaxP2, epv52MinP2, epv52SDP2, epv52VelMean, epv52VelMax, epv52VelMin, epv52VelSD, epv52ActMean, epv52ActSD);
              addTempVars('54', epv54MeanP1, epv54MaxP1, epv54MinP1, epv54SDP1, epv54MeanP2, epv54MaxP2, epv54MinP2, epv54SDP2, epv54VelMean, epv54VelMax, epv54VelMin, epv54VelSD, epv54ActMean, epv54ActSD);

              for (int i = 0; i < list.length; i++) {
                final item = Map<String, dynamic>.from(list[i] as Map);
                final res = EpvatFormulaHelper.evaluateFormulaItem(
                  item,
                  vars,
                  defaultTemp: '21',
                  activePressureUnit: epvPressureUnitController.text.trim().isNotEmpty ? epvPressureUnitController.text.trim() : 'bar',
                  formulaIndex: i + 1,
                );
                if (res.isApplicable && !res.isPassed) {
                  return 'Rejected';
                }
              }
              return 'Approved';
            }

            return AlertDialog(
              backgroundColor: const Color(0xFF344D6E),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16.0),
                side: const BorderSide(color: Color(0xFF1E3A8A), width: 1.5),
              ),
              title: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8.0),
                    decoration: BoxDecoration(
                      color: const Color(0xFF2C415E),
                      borderRadius: BorderRadius.circular(8.0),
                    ),
                    child: const Icon(Icons.admin_panel_settings_rounded, color: Color(0xFF38BDF8), size: 24.0),
                  ),
                  const SizedBox(width: 12.0),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Edit Inspection Report Entry',
                          style: TextStyle(fontSize: 17.0, fontWeight: FontWeight.bold, color: Colors.white),
                        ),
                        Text(
                          '$editTestName • ${timestampController.text} • Admin Full Authority',
                          style: const TextStyle(fontSize: 12.0, color: Color(0xFF38BDF8), fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              content: Container(
                width: math.min(720.0, MediaQuery.of(context).size.width * 0.95),
                constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.85),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Section 0: Test Type, Timestamp & Test Time (Admin Full Control)
                      if (isMobile) ...[
                        _buildDialogField(
                          label: 'Test Type / Protocol',
                          child: DropdownButtonFormField<String>(
                            value: allDialogTestTypes.contains(editTestName) ? editTestName : allDialogTestTypes.first,
                            dropdownColor: const Color(0xFF1A2035),
                            style: const TextStyle(color: Color(0xFF38BDF8), fontSize: 13.0, fontWeight: FontWeight.bold),
                            decoration: _dialogInputDecoration(),
                            items: allDialogTestTypes.map((t) => DropdownMenuItem(value: t, child: Text(t, overflow: TextOverflow.ellipsis))).toList(),
                            onChanged: (v) => setDialogState(() => editTestName = v!),
                          ),
                        ),
                        const SizedBox(height: 12.0),
                        _buildDialogField(
                          label: 'Inspection Timestamp (Date & Time)',
                          child: _buildDialogTextField(controller: timestampController),
                        ),
                        const SizedBox(height: 12.0),
                        _buildDialogField(
                          label: 'Test Duration / Time',
                          child: _buildDialogTextField(controller: testTimeController),
                        ),
                      ] else ...[
                        Row(
                          children: [
                            Expanded(
                              flex: 3,
                              child: _buildDialogField(
                                label: 'Test Type / Protocol',
                                child: DropdownButtonFormField<String>(
                                  value: allDialogTestTypes.contains(editTestName) ? editTestName : allDialogTestTypes.first,
                                  dropdownColor: const Color(0xFF1A2035),
                                  style: const TextStyle(color: Color(0xFF38BDF8), fontSize: 13.0, fontWeight: FontWeight.bold),
                                  decoration: _dialogInputDecoration(),
                                  items: allDialogTestTypes.map((t) => DropdownMenuItem(value: t, child: Text(t, overflow: TextOverflow.ellipsis))).toList(),
                                  onChanged: (v) => setDialogState(() => editTestName = v!),
                                ),
                              ),
                            ),
                            const SizedBox(width: 12.0),
                            Expanded(
                              flex: 2,
                              child: _buildDialogField(
                                label: 'Inspection Timestamp',
                                child: _buildDialogTextField(controller: timestampController),
                              ),
                            ),
                            const SizedBox(width: 12.0),
                            Expanded(
                              flex: 2,
                              child: _buildDialogField(
                                label: 'Test Time',
                                child: _buildDialogTextField(controller: testTimeController),
                              ),
                            ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 12.0),

                      // Section 1: Inspector & Shift
                      if (isMobile) ...[
                        _buildDialogField(
                          label: 'Operators / Inspectors',
                          child: _buildDialogTextField(controller: operatorsController),
                        ),
                        const SizedBox(height: 12.0),
                        _buildDialogField(
                          label: 'Shift Time',
                          child: DropdownButtonFormField<String>(
                            value: ['Morning', 'Afternoon'].contains(editShift) ? editShift : 'Morning',
                            dropdownColor: const Color(0xFF1A2035),
                            style: const TextStyle(color: Colors.white, fontSize: 13.0),
                            decoration: _dialogInputDecoration(),
                            items: ['Morning', 'Afternoon'].map((s) => DropdownMenuItem(value: s, child: Text(s))).toList(),
                            onChanged: (v) => setDialogState(() => editShift = v!),
                          ),
                        ),
                      ] else ...[
                        Row(
                          children: [
                            Expanded(
                              flex: 2,
                              child: _buildDialogField(
                                label: 'Operators / Inspectors',
                                child: _buildDialogTextField(controller: operatorsController),
                              ),
                            ),
                            const SizedBox(width: 12.0),
                            Expanded(
                              flex: 1,
                              child: _buildDialogField(
                                label: 'Shift Time',
                                child: DropdownButtonFormField<String>(
                                  value: ['Morning', 'Afternoon'].contains(editShift) ? editShift : 'Morning',
                                  dropdownColor: const Color(0xFF1A2035),
                                  style: const TextStyle(color: Colors.white, fontSize: 13.0),
                                  decoration: _dialogInputDecoration(),
                                  items: ['Morning', 'Afternoon'].map((s) => DropdownMenuItem(value: s, child: Text(s))).toList(),
                                  onChanged: (v) => setDialogState(() => editShift = v!),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 12.0),

                      // Section 2: Caliber & Lot / Hopper
                      if (isMobile) ...[
                        _buildDialogField(
                          label: 'Caliber Specification',
                          child: DropdownButtonFormField<String>(
                            value: dialogCaliberOptions.contains(editCaliber) ? editCaliber : dialogCaliberOptions.first,
                            dropdownColor: const Color(0xFF1A2035),
                            style: const TextStyle(color: Colors.white, fontSize: 12.5),
                            decoration: _dialogInputDecoration(),
                            items: dialogCaliberOptions.map((c) => DropdownMenuItem(value: c, child: Text(c, overflow: TextOverflow.ellipsis))).toList(),
                            onChanged: (v) => setDialogState(() => editCaliber = v!),
                          ),
                        ),
                        const SizedBox(height: 12.0),
                        _buildDialogField(
                          label: widget.currentModule == 'Daily Test' ? 'Hopper No. / Production Date' : 'Lot Number',
                          child: _buildDialogTextField(controller: lotNoController),
                        ),
                      ] else ...[
                        Row(
                          children: [
                            Expanded(
                              flex: 2,
                              child: _buildDialogField(
                                label: 'Caliber Specification',
                                child: DropdownButtonFormField<String>(
                                  value: dialogCaliberOptions.contains(editCaliber) ? editCaliber : dialogCaliberOptions.first,
                                  dropdownColor: const Color(0xFF1A2035),
                                  style: const TextStyle(color: Colors.white, fontSize: 12.5),
                                  decoration: _dialogInputDecoration(),
                                  items: dialogCaliberOptions.map((c) => DropdownMenuItem(value: c, child: Text(c, overflow: TextOverflow.ellipsis))).toList(),
                                  onChanged: (v) => setDialogState(() => editCaliber = v!),
                                ),
                              ),
                            ),
                            const SizedBox(width: 12.0),
                            Expanded(
                              flex: 2,
                              child: _buildDialogField(
                                label: widget.currentModule == 'Daily Test' ? 'Hopper No. / Production Date' : 'Lot Number',
                                child: _buildDialogTextField(controller: lotNoController),
                              ),
                            ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 12.0),

                      // Section 2B: Sampling Location (Dropdown + Custom for All Tests)
                      _buildDialogField(
                        label: 'Sampling Location / Station',
                        child: Row(
                          children: [
                            Expanded(
                              flex: 2,
                              child: DropdownButtonFormField<String>(
                                value: dialogSampleLocations.contains(editLocation) ? editLocation : (dialogSampleLocations.isNotEmpty ? dialogSampleLocations.first : null),
                                dropdownColor: const Color(0xFF1A2035),
                                style: const TextStyle(color: Colors.white, fontSize: 12.5),
                                decoration: _dialogInputDecoration(),
                                items: dialogSampleLocations.map((l) => DropdownMenuItem(value: l, child: Text(l, overflow: TextOverflow.ellipsis))).toList(),
                                onChanged: (v) {
                                  if (v != null) {
                                    setDialogState(() {
                                      editLocation = v;
                                      if (v != 'Other (Custom)') {
                                        locationController.text = v;
                                      }
                                    });
                                  }
                                },
                              ),
                            ),
                            const SizedBox(width: 10.0),
                            Expanded(
                              flex: 2,
                              child: _buildDialogTextField(
                                controller: locationController,
                                hint: 'Custom location...',
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12.0),

                      // Section 3: Quantity Tested, Defects, Status
                      if (isMobile) ...[
                        Row(
                          children: [
                            Expanded(
                              child: _buildDialogField(
                                label: 'Quantity Tested',
                                child: _buildDialogTextField(controller: producedController, keyboardType: TextInputType.number),
                              ),
                            ),
                            const SizedBox(width: 12.0),
                            Expanded(
                              child: _buildDialogField(
                                label: 'Defects',
                                child: _buildDialogTextField(controller: defectsController, keyboardType: TextInputType.number),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12.0),
                        Builder(
                          builder: (context) {
                            final isEpvAuto = editTestName == 'EPVAT test' || editTestName.toLowerCase().contains('epvat');
                            final epvAutoStatus = isEpvAuto ? calcEpvatStatus() : editStatus;

                            if (isEpvAuto) {
                              final isAppr = epvAutoStatus == 'Approved';
                              return _buildDialogField(
                                label: 'Quality Sentencing Status (Strict Auto Calculation)',
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 11.0),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF1E293B),
                                    borderRadius: BorderRadius.circular(8.0),
                                    border: Border.all(
                                      color: isAppr ? const Color(0xFF10B981) : const Color(0xFFEF4444),
                                      width: 1.5,
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(
                                        isAppr ? Icons.check_circle_rounded : Icons.cancel_rounded,
                                        color: isAppr ? const Color(0xFF10B981) : const Color(0xFFEF4444),
                                        size: 18.0,
                                      ),
                                      const SizedBox(width: 8.0),
                                      Expanded(
                                        child: Text(
                                          '$epvAutoStatus (Decided 100% by EPVAT Formulas)',
                                          style: TextStyle(
                                            color: isAppr ? const Color(0xFF10B981) : const Color(0xFFEF4444),
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            }

                            return _buildDialogField(
                              label: 'Quality Sentencing Status',
                              child: DropdownButtonFormField<String>(
                                value: ['Approved', 'Rejected', 'Retest', 'Approved with condition'].contains(editStatus) ? editStatus : 'Approved',
                                dropdownColor: const Color(0xFF1A2035),
                                style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.bold),
                                decoration: _dialogInputDecoration(),
                                items: ['Approved', 'Rejected', 'Retest', 'Approved with condition'].map((s) {
                                  final col = s == 'Approved'
                                      ? const Color(0xFF10B981)
                                      : s == 'Rejected'
                                          ? const Color(0xFFEF4444)
                                          : s == 'Retest'
                                              ? const Color(0xFFF59E0B)
                                              : const Color(0xFF06B6D4);
                                  return DropdownMenuItem(value: s, child: Text(s, style: TextStyle(color: col)));
                                }).toList(),
                                onChanged: (v) => setDialogState(() => editStatus = v!),
                              ),
                            );
                          },
                        ),
                      ] else ...[
                        Row(
                          children: [
                            Expanded(
                              flex: 1,
                              child: _buildDialogField(
                                label: 'Quantity Tested',
                                child: _buildDialogTextField(controller: producedController, keyboardType: TextInputType.number),
                              ),
                            ),
                            const SizedBox(width: 12.0),
                            Expanded(
                              flex: 1,
                              child: _buildDialogField(
                                label: 'Defects',
                                child: _buildDialogTextField(controller: defectsController, keyboardType: TextInputType.number),
                              ),
                            ),
                            const SizedBox(width: 12.0),
                            Expanded(
                              flex: 2,
                              child: Builder(
                                builder: (context) {
                                  final isEpvAuto = editTestName == 'EPVAT test' || editTestName.toLowerCase().contains('epvat');
                                  final epvAutoStatus = isEpvAuto ? calcEpvatStatus() : editStatus;

                                  if (isEpvAuto) {
                                    final isAppr = epvAutoStatus == 'Approved';
                                    return _buildDialogField(
                                      label: 'Quality Sentencing Status (Auto Calculated)',
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 11.0),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFF1E293B),
                                          borderRadius: BorderRadius.circular(8.0),
                                          border: Border.all(
                                            color: isAppr ? const Color(0xFF10B981) : const Color(0xFFEF4444),
                                            width: 1.5,
                                          ),
                                        ),
                                        child: Row(
                                          children: [
                                            Icon(
                                              isAppr ? Icons.check_circle_rounded : Icons.cancel_rounded,
                                              color: isAppr ? const Color(0xFF10B981) : const Color(0xFFEF4444),
                                              size: 18.0,
                                            ),
                                            const SizedBox(width: 8.0),
                                            Expanded(
                                              child: Text(
                                                '$epvAutoStatus (EPVAT Auto Formula)',
                                                style: TextStyle(
                                                  color: isAppr ? const Color(0xFF10B981) : const Color(0xFFEF4444),
                                                  fontSize: 12.5,
                                                  fontWeight: FontWeight.bold,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    );
                                  }

                                  return _buildDialogField(
                                    label: 'Quality Sentencing Status',
                                    child: DropdownButtonFormField<String>(
                                      value: ['Approved', 'Rejected', 'Retest', 'Approved with condition'].contains(editStatus) ? editStatus : 'Approved',
                                      dropdownColor: const Color(0xFF1A2035),
                                      style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.bold),
                                      decoration: _dialogInputDecoration(),
                                      items: ['Approved', 'Rejected', 'Retest', 'Approved with condition'].map((s) {
                                        final col = s == 'Approved'
                                            ? const Color(0xFF10B981)
                                            : s == 'Rejected'
                                                ? const Color(0xFFEF4444)
                                                : s == 'Retest'
                                                    ? const Color(0xFFF59E0B)
                                                    : const Color(0xFF06B6D4);
                                        return DropdownMenuItem(value: s, child: Text(s, style: TextStyle(color: col)));
                                      }).toList(),
                                      onChanged: (v) => setDialogState(() => editStatus = v!),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 12.0),

                      // Section 4: Remarks / Notes
                      _buildDialogField(
                        label: 'Remarks / Notes',
                        child: _buildDialogTextField(controller: notesController, maxLines: 2),
                      ),

                      // Section 5: Comprehensive Test Parameters & Values (Admin Override)
                      const SizedBox(height: 16.0),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 6.0),
                        decoration: BoxDecoration(
                          color: const Color(0xFF1E293B),
                          borderRadius: BorderRadius.circular(6.0),
                          border: Border.all(color: const Color(0xFF38BDF8).withOpacity(0.5)),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.tune_rounded, color: Color(0xFF38BDF8), size: 16.0),
                            const SizedBox(width: 8.0),
                            Expanded(
                              child: Text(
                                '${editTestName.toUpperCase()} — MEASUREMENT PARAMETERS',
                                style: const TextStyle(color: Color(0xFF38BDF8), fontSize: 11.5, fontWeight: FontWeight.bold),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12.0),

                      if (editTestName == 'Waterproof Test' || editTestName.toLowerCase().contains('waterproof')) ...[
                        Row(
                          children: [
                            Expanded(child: _buildDialogField(label: 'Pressure (Bar)', child: _buildDialogTextField(controller: pressureController))),
                            const SizedBox(width: 10.0),
                            Expanded(child: _buildDialogField(label: 'Viscosity', child: _buildDialogTextField(controller: viscosityController))),
                            const SizedBox(width: 10.0),
                            Expanded(child: _buildDialogField(label: 'Location', child: _buildDialogTextField(controller: locationController))),
                          ],
                        ),
                        const SizedBox(height: 10.0),
                        Row(
                          children: [
                            Expanded(child: _buildDialogField(label: 'Mouth Slow', child: _buildDialogTextField(controller: mouthSlowController, keyboardType: TextInputType.number))),
                            const SizedBox(width: 8.0),
                            Expanded(child: _buildDialogField(label: 'Mouth Fast', child: _buildDialogTextField(controller: mouthFastController, keyboardType: TextInputType.number))),
                            const SizedBox(width: 8.0),
                            Expanded(child: _buildDialogField(label: 'Primer Slow', child: _buildDialogTextField(controller: primerSlowController, keyboardType: TextInputType.number))),
                            const SizedBox(width: 8.0),
                            Expanded(child: _buildDialogField(label: 'Primer Fast', child: _buildDialogTextField(controller: primerFastController, keyboardType: TextInputType.number))),
                          ],
                        ),
                      ] else if (editTestName == 'Residual Stress Test' || editTestName.toLowerCase().contains('stress')) ...[
                        Row(
                          children: [
                            Expanded(child: _buildDialogField(label: 'Room Temperature (°C)', child: _buildDialogTextField(controller: roomTempController))),
                            const SizedBox(width: 10.0),
                            Expanded(child: _buildDialogField(label: 'Sampling Location', child: _buildDialogTextField(controller: locationController))),
                          ],
                        ),
                        const SizedBox(height: 10.0),
                        Row(
                          children: [
                            Expanded(child: _buildDialogField(label: 'Neck Slow', child: _buildDialogTextField(controller: neckSlowController, keyboardType: TextInputType.number))),
                            const SizedBox(width: 8.0),
                            Expanded(child: _buildDialogField(label: 'Neck Fast', child: _buildDialogTextField(controller: neckFastController, keyboardType: TextInputType.number))),
                            const SizedBox(width: 8.0),
                            Expanded(child: _buildDialogField(label: 'Shoulder Slow', child: _buildDialogTextField(controller: shoulderSlowController, keyboardType: TextInputType.number))),
                            const SizedBox(width: 8.0),
                            Expanded(child: _buildDialogField(label: 'Shoulder Fast', child: _buildDialogTextField(controller: shoulderFastController, keyboardType: TextInputType.number))),
                          ],
                        ),
                        const SizedBox(height: 10.0),
                        Row(
                          children: [
                            Expanded(child: _buildDialogField(label: 'Body Slow', child: _buildDialogTextField(controller: bodySlowController, keyboardType: TextInputType.number))),
                            const SizedBox(width: 8.0),
                            Expanded(child: _buildDialogField(label: 'Body Fast', child: _buildDialogTextField(controller: bodyFastController, keyboardType: TextInputType.number))),
                            const SizedBox(width: 8.0),
                            Expanded(child: _buildDialogField(label: 'Head Slow', child: _buildDialogTextField(controller: headSlowController, keyboardType: TextInputType.number))),
                            const SizedBox(width: 8.0),
                            Expanded(child: _buildDialogField(label: 'Head Fast', child: _buildDialogTextField(controller: headFastController, keyboardType: TextInputType.number))),
                          ],
                        ),
                      ] else if (editTestName == 'Accuracy Test' || editTestName == 'Bullet components' || editTestName.toLowerCase().contains('accuracy')) ...[
                        Row(
                          children: [
                            Expanded(child: _buildDialogField(label: 'Barrel S.N.', child: _buildDialogTextField(controller: barrelSNController))),
                            const SizedBox(width: 10.0),
                            Expanded(child: _buildDialogField(label: 'Barrel Type', child: _buildDialogTextField(controller: barrelTypeController))),
                            const SizedBox(width: 10.0),
                            Expanded(child: _buildDialogField(label: 'Distance (m)', child: _buildDialogTextField(controller: velocityDistanceController))),
                          ],
                        ),
                        const SizedBox(height: 10.0),
                        // X Coordinates
                        Row(
                          children: [
                            Expanded(child: _buildDialogField(label: 'Mean X (mm)', child: _buildDialogTextField(controller: accMeanXController))),
                            const SizedBox(width: 8.0),
                            Expanded(child: _buildDialogField(label: 'Max X (mm)', child: _buildDialogTextField(controller: accMaxXController))),
                            const SizedBox(width: 8.0),
                            Expanded(child: _buildDialogField(label: 'Min X (mm)', child: _buildDialogTextField(controller: accMinXController))),
                            const SizedBox(width: 8.0),
                            Expanded(child: _buildDialogField(label: 'Range X (mm)', child: _buildDialogTextField(controller: accRangeXController))),
                            const SizedBox(width: 8.0),
                            Expanded(child: _buildDialogField(label: 'SD X (mm)', child: _buildDialogTextField(controller: accSDXController))),
                          ],
                        ),
                        const SizedBox(height: 10.0),
                        // Y Coordinates
                        Row(
                          children: [
                            Expanded(child: _buildDialogField(label: 'Mean Y (mm)', child: _buildDialogTextField(controller: accMeanYController))),
                            const SizedBox(width: 8.0),
                            Expanded(child: _buildDialogField(label: 'Max Y (mm)', child: _buildDialogTextField(controller: accMaxYController))),
                            const SizedBox(width: 8.0),
                            Expanded(child: _buildDialogField(label: 'Min Y (mm)', child: _buildDialogTextField(controller: accMinYController))),
                            const SizedBox(width: 8.0),
                            Expanded(child: _buildDialogField(label: 'Range Y (mm)', child: _buildDialogTextField(controller: accRangeYController))),
                            const SizedBox(width: 8.0),
                            Expanded(child: _buildDialogField(label: 'SD Y (mm)', child: _buildDialogTextField(controller: accSDYController))),
                          ],
                        ),
                        const SizedBox(height: 10.0),
                        Row(
                          children: [
                            Expanded(child: _buildDialogField(label: 'Mean Radius (MR mm)', child: _buildDialogTextField(controller: accRadiusController))),
                            const SizedBox(width: 10.0),
                            Expanded(child: _buildDialogField(label: 'Largest Dist (ES mm)', child: _buildDialogTextField(controller: accMaxDistController))),
                          ],
                        ),
                        const SizedBox(height: 10.0),
                        Row(
                          children: [
                            Expanded(child: _buildDialogField(label: 'Mean Vel (m/s)', child: _buildDialogTextField(controller: velMeanController))),
                            const SizedBox(width: 8.0),
                            Expanded(child: _buildDialogField(label: 'Min Vel (m/s)', child: _buildDialogTextField(controller: velMinController))),
                            const SizedBox(width: 8.0),
                            Expanded(child: _buildDialogField(label: 'Max Vel (m/s)', child: _buildDialogTextField(controller: velMaxController))),
                            const SizedBox(width: 8.0),
                            Expanded(child: _buildDialogField(label: 'Vel Range (m/s)', child: _buildDialogTextField(controller: velRangeController))),
                            const SizedBox(width: 8.0),
                            Expanded(child: _buildDialogField(label: 'Vel SD (m/s)', child: _buildDialogTextField(controller: velSDController))),
                          ],
                        ),
                      ] else if (editTestName == 'EPVAT test' || editTestName.toLowerCase().contains('epvat')) ...[
                        Row(
                          children: [
                            Expanded(child: _buildDialogField(label: 'Barrel S.N.', child: _buildDialogTextField(controller: barrelSNController))),
                            const SizedBox(width: 10.0),
                            Expanded(child: _buildDialogField(label: 'Pressure Unit', child: _buildDialogTextField(controller: epvPressureUnitController))),
                            const SizedBox(width: 10.0),
                            Expanded(child: _buildDialogField(label: 'Test Regimen / Type', child: _buildDialogTextField(controller: epvPressureTypeController))),
                          ],
                        ),
                        const SizedBox(height: 10.0),
                        Row(
                          children: [
                            Expanded(child: _buildDialogField(label: 'Sensor 1 S.N.', child: _buildDialogTextField(controller: epvSensor1Controller))),
                            const SizedBox(width: 10.0),
                            Expanded(child: _buildDialogField(label: 'Sensor 2 S.N.', child: _buildDialogTextField(controller: epvSensor2Controller))),
                          ],
                        ),
                        const SizedBox(height: 12.0),
                        // Temperature Selector Tabs (+21°C Ambient, +52°C Hot, -54°C Cold)
                        Container(
                          padding: const EdgeInsets.all(4.0),
                          decoration: BoxDecoration(
                            color: const Color(0xFF1E293B),
                            borderRadius: BorderRadius.circular(8.0),
                            border: Border.all(color: const Color(0xFF334155)),
                          ),
                          child: Row(
                            children: [
                              for (final tempTab in [
                                {'key': '+21', 'label': '+21 °C (Ambient)'},
                                {'key': '+52', 'label': '+52 °C (Hot)'},
                                {'key': '-54', 'label': '-54 °C (Cold)'},
                              ])
                                Expanded(
                                  child: InkWell(
                                    onTap: () => setDialogState(() => epvActiveTempTab = tempTab['key']!),
                                    borderRadius: BorderRadius.circular(6.0),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(vertical: 8.0),
                                      decoration: BoxDecoration(
                                        color: epvActiveTempTab == tempTab['key'] ? const Color(0xFF06B6D4) : Colors.transparent,
                                        borderRadius: BorderRadius.circular(6.0),
                                      ),
                                      alignment: Alignment.center,
                                      child: Text(
                                        tempTab['label']!,
                                        style: TextStyle(
                                          color: epvActiveTempTab == tempTab['key'] ? Colors.white : const Color(0xFF94A3B8),
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 12.0),
                        Builder(
                          builder: (context) {
                            final curMeanP1 = epvActiveTempTab == '+21' ? epv21MeanP1 : (epvActiveTempTab == '+52' ? epv52MeanP1 : epv54MeanP1);
                            final curMaxP1 = epvActiveTempTab == '+21' ? epv21MaxP1 : (epvActiveTempTab == '+52' ? epv52MaxP1 : epv54MaxP1);
                            final curMinP1 = epvActiveTempTab == '+21' ? epv21MinP1 : (epvActiveTempTab == '+52' ? epv52MinP1 : epv54MinP1);
                            final curSDP1 = epvActiveTempTab == '+21' ? epv21SDP1 : (epvActiveTempTab == '+52' ? epv52SDP1 : epv54SDP1);

                            final curMeanP2 = epvActiveTempTab == '+21' ? epv21MeanP2 : (epvActiveTempTab == '+52' ? epv52MeanP2 : epv54MeanP2);
                            final curMaxP2 = epvActiveTempTab == '+21' ? epv21MaxP2 : (epvActiveTempTab == '+52' ? epv52MaxP2 : epv54MaxP2);
                            final curMinP2 = epvActiveTempTab == '+21' ? epv21MinP2 : (epvActiveTempTab == '+52' ? epv52MinP2 : epv54MinP2);
                            final curSDP2 = epvActiveTempTab == '+21' ? epv21SDP2 : (epvActiveTempTab == '+52' ? epv52SDP2 : epv54SDP2);

                            final curVelMean = epvActiveTempTab == '+21' ? epv21VelMean : (epvActiveTempTab == '+52' ? epv52VelMean : epv54VelMean);
                            final curVelMax = epvActiveTempTab == '+21' ? epv21VelMax : (epvActiveTempTab == '+52' ? epv52VelMax : epv54VelMax);
                            final curVelMin = epvActiveTempTab == '+21' ? epv21VelMin : (epvActiveTempTab == '+52' ? epv52VelMin : epv54VelMin);
                            final curVelSD = epvActiveTempTab == '+21' ? epv21VelSD : (epvActiveTempTab == '+52' ? epv52VelSD : epv54VelSD);

                            final curActMean = epvActiveTempTab == '+21' ? epv21ActMean : (epvActiveTempTab == '+52' ? epv52ActMean : epv54ActMean);
                            final curActSD = epvActiveTempTab == '+21' ? epv21ActSD : (epvActiveTempTab == '+52' ? epv52ActSD : epv54ActSD);

                            return Column(
                              children: [
                                Row(
                                  children: [
                                    Expanded(child: _buildDialogField(label: 'Chamber P1 Mean (${epvPressureUnitController.text})', child: _buildDialogTextField(controller: curMeanP1))),
                                    const SizedBox(width: 8.0),
                                    Expanded(child: _buildDialogField(label: 'Chamber P1 Max', child: _buildDialogTextField(controller: curMaxP1))),
                                    const SizedBox(width: 8.0),
                                    Expanded(child: _buildDialogField(label: 'Chamber P1 Min', child: _buildDialogTextField(controller: curMinP1))),
                                    const SizedBox(width: 8.0),
                                    Expanded(child: _buildDialogField(label: 'Chamber P1 SD', child: _buildDialogTextField(controller: curSDP1))),
                                  ],
                                ),
                                const SizedBox(height: 10.0),
                                Row(
                                  children: [
                                    Expanded(child: _buildDialogField(label: 'Port P2 Mean (${epvPressureUnitController.text})', child: _buildDialogTextField(controller: curMeanP2))),
                                    const SizedBox(width: 8.0),
                                    Expanded(child: _buildDialogField(label: 'Port P2 Max', child: _buildDialogTextField(controller: curMaxP2))),
                                    const SizedBox(width: 8.0),
                                    Expanded(child: _buildDialogField(label: 'Port P2 Min', child: _buildDialogTextField(controller: curMinP2))),
                                    const SizedBox(width: 8.0),
                                    Expanded(child: _buildDialogField(label: 'Port P2 SD', child: _buildDialogTextField(controller: curSDP2))),
                                  ],
                                ),
                                const SizedBox(height: 10.0),
                                Row(
                                  children: [
                                    Expanded(child: _buildDialogField(label: 'Mean Velocity (m/s)', child: _buildDialogTextField(controller: curVelMean))),
                                    const SizedBox(width: 8.0),
                                    Expanded(child: _buildDialogField(label: 'Max Velocity (m/s)', child: _buildDialogTextField(controller: curVelMax))),
                                    const SizedBox(width: 8.0),
                                    Expanded(child: _buildDialogField(label: 'Min Velocity (m/s)', child: _buildDialogTextField(controller: curVelMin))),
                                    const SizedBox(width: 8.0),
                                    Expanded(child: _buildDialogField(label: 'Velocity SD (m/s)', child: _buildDialogTextField(controller: curVelSD))),
                                  ],
                                ),
                                const SizedBox(height: 10.0),
                                Row(
                                  children: [
                                    Expanded(child: _buildDialogField(label: 'Action Time Mean (ms)', child: _buildDialogTextField(controller: curActMean))),
                                    const SizedBox(width: 10.0),
                                    Expanded(child: _buildDialogField(label: 'Action Time SD (ms)', child: _buildDialogTextField(controller: curActSD))),
                                  ],
                                ),
                              ],
                            );
                          },
                        ),
                      ] else if (editTestName == 'Function Test' || editTestName.toLowerCase().contains('function')) ...[
                        Row(
                          children: [
                            Expanded(child: _buildDialogField(label: 'Weapons / Barrel S.N.', child: _buildDialogTextField(controller: barrelSNController))),
                            const SizedBox(width: 10.0),
                            Expanded(child: _buildDialogField(label: 'Cartridge Temp (°C)', child: _buildDialogTextField(controller: epvCartridgeTempController))),
                          ],
                        ),
                        const SizedBox(height: 10.0),
                        Row(
                          children: [
                            Expanded(child: _buildDialogField(label: 'Level 1 (Critical)', child: _buildDialogTextField(controller: funcL1Controller, keyboardType: TextInputType.number))),
                            const SizedBox(width: 8.0),
                            Expanded(child: _buildDialogField(label: 'Level 2 (Major)', child: _buildDialogTextField(controller: funcL2Controller, keyboardType: TextInputType.number))),
                            const SizedBox(width: 8.0),
                            Expanded(child: _buildDialogField(label: 'Level 3 (Minor)', child: _buildDialogTextField(controller: funcL3Controller, keyboardType: TextInputType.number))),
                            const SizedBox(width: 8.0),
                            Expanded(child: _buildDialogField(label: 'Level 4', child: _buildDialogTextField(controller: funcL4Controller, keyboardType: TextInputType.number))),
                          ],
                        ),
                        const SizedBox(height: 10.0),
                        _buildDialogField(label: 'Specific Defect Details', child: _buildDialogTextField(controller: funcDetailsController)),
                      ] else if (editTestName == 'Extraction Force Test' || editTestName.toLowerCase().contains('extraction')) ...[
                        Row(
                          children: [
                            Expanded(child: _buildDialogField(label: 'Force Mode / Type', child: _buildDialogTextField(controller: extTypeController))),
                            const SizedBox(width: 10.0),
                            Expanded(child: _buildDialogField(label: 'Min Extraction Force (N)', child: _buildDialogTextField(controller: extMinForceController))),
                            const SizedBox(width: 10.0),
                            Expanded(child: _buildDialogField(label: 'Mean Extraction Force (N)', child: _buildDialogTextField(controller: extMeanForceController))),
                          ],
                        ),
                        const SizedBox(height: 10.0),
                        Row(
                          children: [
                            Expanded(child: _buildDialogField(label: 'Max Extraction Force (N)', child: _buildDialogTextField(controller: extMaxForceController))),
                            const SizedBox(width: 10.0),
                            Expanded(child: _buildDialogField(label: 'Force SD (N)', child: _buildDialogTextField(controller: extSDForceController))),
                          ],
                        ),
                      ] else if (editTestName == 'Primer Sensitivity Test' || editTestName.toLowerCase().contains('primer')) ...[
                        Row(
                          children: [
                            Expanded(child: _buildDialogField(label: 'Primer Lot', child: _buildDialogTextField(controller: primerLotController))),
                            const SizedBox(width: 10.0),
                            Expanded(child: _buildDialogField(label: 'Supplier', child: _buildDialogTextField(controller: primerSupplierController))),
                            const SizedBox(width: 10.0),
                            Expanded(child: _buildDialogField(label: 'Avg Insertion Depth (mm)', child: _buildDialogTextField(controller: primerInsertionDepthController))),
                          ],
                        ),
                        const SizedBox(height: 10.0),
                        Row(
                          children: [
                            Expanded(
                              child: _buildDialogField(
                                label: 'Mean Fire Height H̄ (cm)',
                                child: _buildDialogTextField(
                                  controller: primerHbarController,
                                  onChanged: (v) => setDialogState(() => updatePrimerFormulas()),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8.0),
                            Expanded(
                              child: _buildDialogField(
                                label: 'Standard Dev SD (cm)',
                                child: _buildDialogTextField(
                                  controller: primerSDController,
                                  onChanged: (v) => setDialogState(() => updatePrimerFormulas()),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8.0),
                            Expanded(
                              child: _buildDialogField(
                                label: 'All-Fire H̄+5SD (cm)',
                                child: _buildDialogTextField(controller: primerAllFireController),
                              ),
                            ),
                            const SizedBox(width: 8.0),
                            Expanded(
                              child: _buildDialogField(
                                label: 'No-Fire H̄-2SD (cm)',
                                child: _buildDialogTextField(controller: primerNoFireController),
                              ),
                            ),
                          ],
                        ),
                      ] else if (editTestName == 'Propellant Test' || editTestName.toLowerCase().contains('propellant')) ...[
                        Row(
                          children: [
                            Expanded(child: _buildDialogField(label: 'Propellant Lot', child: _buildDialogTextField(controller: propellantLotController))),
                            const SizedBox(width: 10.0),
                            Expanded(child: _buildDialogField(label: 'Supplier', child: _buildDialogTextField(controller: propellantSupplierController))),
                            const SizedBox(width: 10.0),
                            Expanded(child: _buildDialogField(label: 'Code', child: _buildDialogTextField(controller: propellantCodeController))),
                            const SizedBox(width: 10.0),
                            Expanded(child: _buildDialogField(label: 'Charge (g)', child: _buildDialogTextField(controller: propellantChargeController))),
                          ],
                        ),
                        const SizedBox(height: 10.0),
                        Row(
                          children: [
                            Expanded(child: _buildDialogField(label: 'Chamber Press P1', child: _buildDialogTextField(controller: epv21MeanP1))),
                            const SizedBox(width: 10.0),
                            Expanded(child: _buildDialogField(label: 'Port Press P2', child: _buildDialogTextField(controller: epv21MeanP2))),
                            const SizedBox(width: 10.0),
                            Expanded(child: _buildDialogField(label: 'Mean Velocity (m/s)', child: _buildDialogTextField(controller: velMeanController))),
                            const SizedBox(width: 10.0),
                            Expanded(child: _buildDialogField(label: 'Velocity SD (m/s)', child: _buildDialogTextField(controller: velSDController))),
                          ],
                        ),
                      ] else if (editTestName == 'Firing Rate Cycle Test' || editTestName.toLowerCase().contains('firing rate') || editTestName.toLowerCase().contains('cyclic')) ...[
                        Row(
                          children: [
                            Expanded(child: _buildDialogField(label: 'Weapon Model', child: _buildDialogTextField(controller: cyclicWeaponController))),
                            const SizedBox(width: 10.0),
                            Expanded(child: _buildDialogField(label: 'Ammo Feed Type', child: _buildDialogTextField(controller: cyclicAmmoController))),
                          ],
                        ),
                        const SizedBox(height: 10.0),
                        Row(
                          children: [
                            Expanded(child: _buildDialogField(label: 'Measured Rate (RPM)', child: _buildDialogTextField(controller: cyclicRateValController))),
                            const SizedBox(width: 10.0),
                            Expanded(child: _buildDialogField(label: 'Min Allowed (RPM)', child: _buildDialogTextField(controller: cyclicMinController))),
                            const SizedBox(width: 10.0),
                            Expanded(child: _buildDialogField(label: 'Max Allowed (RPM)', child: _buildDialogTextField(controller: cyclicMaxController))),
                          ],
                        ),
                      ] else if (editTestName == 'Terminal Effect Test' || editTestName.toLowerCase().contains('terminal')) ...[
                        Row(
                          children: [
                            Expanded(child: _buildDialogField(label: 'Target Distance (m)', child: _buildDialogTextField(controller: velocityDistanceController))),
                            const SizedBox(width: 10.0),
                            Expanded(child: _buildDialogField(label: 'Hole Diameter', child: _buildDialogTextField(controller: termHoleController))),
                            const SizedBox(width: 10.0),
                            Expanded(child: _buildDialogField(label: 'Steel Penetration', child: _buildDialogTextField(controller: termSteelController))),
                          ],
                        ),
                        const SizedBox(height: 10.0),
                        Row(
                          children: [
                            Expanded(child: _buildDialogField(label: 'Aluminum Penetration', child: _buildDialogTextField(controller: termAlumController))),
                            const SizedBox(width: 10.0),
                            Expanded(child: _buildDialogField(label: 'Terminal Velocity (m/s)', child: _buildDialogTextField(controller: termVelController))),
                          ],
                        ),
                      ],

                      // Section 6: Retest Overrides (if record is a retest)
                      if (r.isRetest) ...[
                        const SizedBox(height: 16.0),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 6.0),
                          decoration: BoxDecoration(
                            color: const Color(0xFF1E293B),
                            borderRadius: BorderRadius.circular(6.0),
                            border: Border.all(color: const Color(0xFFF59E0B).withOpacity(0.5)),
                          ),
                          child: Row(
                            children: const [
                              Icon(Icons.replay_circle_filled_rounded, color: Color(0xFFF59E0B), size: 16.0),
                              SizedBox(width: 8.0),
                              Text(
                                'RETEST VERIFICATION METRICS (ADMIN OVERRIDE)',
                                style: TextStyle(color: Color(0xFFF59E0B), fontSize: 11.5, fontWeight: FontWeight.bold),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 12.0),
                        Row(
                          children: [
                            Expanded(
                              flex: 2,
                              child: _buildDialogField(label: 'Retest Operator', child: _buildDialogTextField(controller: retestOpController)),
                            ),
                            const SizedBox(width: 12.0),
                            Expanded(
                              flex: 2,
                              child: _buildDialogField(
                                label: 'Retest Status',
                                child: DropdownButtonFormField<String>(
                                  value: ['Approved', 'Rejected', 'Retest', 'Approved with condition'].contains(editRetestStatus) ? editRetestStatus : 'Approved',
                                  dropdownColor: const Color(0xFF1A2035),
                                  style: const TextStyle(color: Colors.white, fontSize: 12.5),
                                  decoration: _dialogInputDecoration(),
                                  items: ['Approved', 'Rejected', 'Retest', 'Approved with condition'].map((s) => DropdownMenuItem(value: s, child: Text(s))).toList(),
                                  onChanged: (v) => setDialogState(() => editRetestStatus = v!),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10.0),
                        Row(
                          children: [
                            Expanded(
                              child: _buildDialogField(label: 'Retest Quantity Tested', child: _buildDialogTextField(controller: retestProducedController, keyboardType: TextInputType.number)),
                            ),
                            const SizedBox(width: 12.0),
                            Expanded(
                              child: _buildDialogField(label: 'Retest Defects Found', child: _buildDialogTextField(controller: retestDefectsController, keyboardType: TextInputType.number)),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10.0),
                        _buildDialogField(label: 'Retest Notes / Remarks', child: _buildDialogTextField(controller: retestNotesController, maxLines: 2)),
                      ],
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
                    String? statsErr;
                    if (editTestName == 'Accuracy Test' || editTestName == 'Bullet components' || editTestName.toLowerCase().contains('accuracy')) {
                      if (!editCaliber.contains('M193')) {
                        statsErr ??= ReportGenerator.validateStatsNotIdentical(
                          'X Dispersion',
                          maxStr: accMaxXController.text,
                          minStr: accMinXController.text,
                          meanStr: accMeanXController.text,
                          sdStr: accSDXController.text,
                        );
                        statsErr ??= ReportGenerator.validateStatsNotIdentical(
                          'Y Dispersion',
                          maxStr: accMaxYController.text,
                          minStr: accMinYController.text,
                          meanStr: accMeanYController.text,
                          sdStr: accSDYController.text,
                        );
                      }
                      statsErr ??= ReportGenerator.validateStatsNotIdentical(
                        'Velocity',
                        maxStr: velMaxController.text,
                        minStr: velMinController.text,
                        meanStr: velMeanController.text,
                        sdStr: velSDController.text,
                      );
                    } else if (editTestName == 'Extraction Force Test' || editTestName.toLowerCase().contains('extraction')) {
                      statsErr ??= ReportGenerator.validateStatsNotIdentical(
                        'Extraction Force',
                        maxStr: extMaxForceController.text,
                        minStr: extMinForceController.text,
                        meanStr: extMeanForceController.text,
                        sdStr: extSDForceController.text,
                      );
                    } else if (editTestName == 'EPVAT test' || editTestName.toLowerCase().contains('epvat')) {
                      statsErr ??= ReportGenerator.validateStatsNotIdentical(
                        'Chamber P1 (+21°C)',
                        maxStr: epv21MaxP1.text,
                        minStr: epv21MinP1.text,
                        meanStr: epv21MeanP1.text,
                        sdStr: epv21SDP1.text,
                      );
                      statsErr ??= ReportGenerator.validateStatsNotIdentical(
                        'Port P2 (+21°C)',
                        maxStr: epv21MaxP2.text,
                        minStr: epv21MinP2.text,
                        meanStr: epv21MeanP2.text,
                        sdStr: epv21SDP2.text,
                      );
                      statsErr ??= ReportGenerator.validateStatsNotIdentical(
                        'Velocity (+21°C)',
                        maxStr: epv21VelMax.text,
                        minStr: epv21VelMin.text,
                        meanStr: epv21VelMean.text,
                        sdStr: epv21VelSD.text,
                      );
                      statsErr ??= ReportGenerator.validateStatsNotIdentical(
                        'Chamber P1 (+52°C)',
                        maxStr: epv52MaxP1.text,
                        minStr: epv52MinP1.text,
                        meanStr: epv52MeanP1.text,
                        sdStr: epv52SDP1.text,
                      );
                      statsErr ??= ReportGenerator.validateStatsNotIdentical(
                        'Port P2 (+52°C)',
                        maxStr: epv52MaxP2.text,
                        minStr: epv52MinP2.text,
                        meanStr: epv52MeanP2.text,
                        sdStr: epv52SDP2.text,
                      );
                      statsErr ??= ReportGenerator.validateStatsNotIdentical(
                        'Velocity (+52°C)',
                        maxStr: epv52VelMax.text,
                        minStr: epv52VelMin.text,
                        meanStr: epv52VelMean.text,
                        sdStr: epv52VelSD.text,
                      );
                      statsErr ??= ReportGenerator.validateStatsNotIdentical(
                        'Chamber P1 (-54°C)',
                        maxStr: epv54MaxP1.text,
                        minStr: epv54MinP1.text,
                        meanStr: epv54MeanP1.text,
                        sdStr: epv54SDP1.text,
                      );
                      statsErr ??= ReportGenerator.validateStatsNotIdentical(
                        'Port P2 (-54°C)',
                        maxStr: epv54MaxP2.text,
                        minStr: epv54MinP2.text,
                        meanStr: epv54MeanP2.text,
                        sdStr: epv54SDP2.text,
                      );
                      statsErr ??= ReportGenerator.validateStatsNotIdentical(
                        'Velocity (-54°C)',
                        maxStr: epv54VelMax.text,
                        minStr: epv54VelMin.text,
                        meanStr: epv54VelMean.text,
                        sdStr: epv54VelSD.text,
                      );
                    }
                    if (statsErr != null) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(statsErr), backgroundColor: const Color(0xFFEF4444)),
                      );
                      return;
                    }

                    final int produced = int.tryParse(producedController.text.trim()) ?? r.produced;
                    int defects = int.tryParse(defectsController.text.trim()) ?? r.defects;

                    final int mouthSlow = int.tryParse(mouthSlowController.text.trim()) ?? r.mouthSlow;
                    final int mouthFast = int.tryParse(mouthFastController.text.trim()) ?? r.mouthFast;
                    final int primerSlow = int.tryParse(primerSlowController.text.trim()) ?? r.primerSlow;
                    final int primerFast = int.tryParse(primerFastController.text.trim()) ?? r.primerFast;

                    final int neckSlow = int.tryParse(neckSlowController.text.trim()) ?? r.neckSlow;
                    final int neckFast = int.tryParse(neckFastController.text.trim()) ?? r.neckFast;
                    final int shoulderSlow = int.tryParse(shoulderSlowController.text.trim()) ?? r.shoulderSlow;
                    final int shoulderFast = int.tryParse(shoulderFastController.text.trim()) ?? r.shoulderFast;
                    final int bodySlow = int.tryParse(bodySlowController.text.trim()) ?? r.bodySlow;
                    final int bodyFast = int.tryParse(bodyFastController.text.trim()) ?? r.bodyFast;
                    final int headSlow = int.tryParse(headSlowController.text.trim()) ?? r.headSlow;
                    final int headFast = int.tryParse(headFastController.text.trim()) ?? r.headFast;

                    final int funcL1 = int.tryParse(funcL1Controller.text.trim()) ?? r.functionLevel1;
                    final int funcL2 = int.tryParse(funcL2Controller.text.trim()) ?? r.functionLevel2;
                    final int funcL3 = int.tryParse(funcL3Controller.text.trim()) ?? r.functionLevel3;
                    final int funcL4 = int.tryParse(funcL4Controller.text.trim()) ?? r.functionLevel4;

                    final String savedNotes = notesController.text.trim();
                    final isExtraction = editTestName == 'Extraction Force Test' || editTestName.toLowerCase().contains('extraction');

                    final bool isEpv = editTestName == 'EPVAT test' || editTestName.toLowerCase().contains('epvat');
                    final String finalStatus = isEpv ? calcEpvatStatus() : editStatus;

                    String buildTempStat(TextEditingController mean, TextEditingController max, TextEditingController min, TextEditingController sd) {
                      if (mean.text.trim().isEmpty && max.text.trim().isEmpty && min.text.trim().isEmpty && sd.text.trim().isEmpty) return '';
                      return 'mean=${mean.text.trim()},max=${max.text.trim()},min=${min.text.trim()},sd=${sd.text.trim()}';
                    }

                    String buildActStat(TextEditingController mean, TextEditingController sd) {
                      if (mean.text.trim().isEmpty && sd.text.trim().isEmpty) return '';
                      return 'mean=${mean.text.trim()},sd=${sd.text.trim()}';
                    }

                    final p1Joined = [
                      buildTempStat(epv21MeanP1, epv21MaxP1, epv21MinP1, epv21SDP1),
                      buildTempStat(epv52MeanP1, epv52MaxP1, epv52MinP1, epv52SDP1),
                      buildTempStat(epv54MeanP1, epv54MaxP1, epv54MinP1, epv54SDP1),
                    ].join(';');

                    final p2Joined = [
                      buildTempStat(epv21MeanP2, epv21MaxP2, epv21MinP2, epv21SDP2),
                      buildTempStat(epv52MeanP2, epv52MaxP2, epv52MinP2, epv52SDP2),
                      buildTempStat(epv54MeanP2, epv54MaxP2, epv54MinP2, epv54SDP2),
                    ].join(';');

                    final velJoined = [
                      buildTempStat(epv21VelMean, epv21VelMax, epv21VelMin, epv21VelSD),
                      buildTempStat(epv52VelMean, epv52VelMax, epv52VelMin, epv52VelSD),
                      buildTempStat(epv54VelMean, epv54VelMax, epv54VelMin, epv54VelSD),
                    ].join(';');

                    final actJoined = [
                      buildActStat(epv21ActMean, epv21ActSD),
                      buildActStat(epv52ActMean, epv52ActSD),
                      buildActStat(epv54ActMean, epv54ActSD),
                    ].join(';');

                    final bool has21 = epv21MeanP1.text.isNotEmpty || epv21VelMean.text.isNotEmpty || epv21MeanP2.text.isNotEmpty;
                    final bool has52 = epv52MeanP1.text.isNotEmpty || epv52VelMean.text.isNotEmpty || epv52MeanP2.text.isNotEmpty;
                    final bool has54 = epv54MeanP1.text.isNotEmpty || epv54VelMean.text.isNotEmpty || epv54MeanP2.text.isNotEmpty;

                    final List<String> activeTemps = [];
                    if (has21) activeTemps.add('+21°C');
                    if (has52) activeTemps.add('+52°C');
                    if (has54) activeTemps.add('-54°C');

                    final String finalCartridgeTemp = isEpv
                        ? (activeTemps.isNotEmpty
                            ? activeTemps.join(', ')
                            : (epvCartridgeTempController.text.trim().isNotEmpty ? epvCartridgeTempController.text.trim() : '+21°C'))
                        : epvCartridgeTempController.text.trim();

                    final primaryP1Mean = epv21MeanP1.text.trim().isNotEmpty
                        ? epv21MeanP1.text.trim()
                        : (epv52MeanP1.text.trim().isNotEmpty ? epv52MeanP1.text.trim() : (epv54MeanP1.text.trim().isNotEmpty ? epv54MeanP1.text.trim() : r.epvatMeanPressure));
                    final primaryP1Max = epv21MaxP1.text.trim().isNotEmpty
                        ? epv21MaxP1.text.trim()
                        : (epv52MaxP1.text.trim().isNotEmpty ? epv52MaxP1.text.trim() : (epv54MaxP1.text.trim().isNotEmpty ? epv54MaxP1.text.trim() : r.epvatMaxPressure));
                    final primaryP1Min = epv21MinP1.text.trim().isNotEmpty
                        ? epv21MinP1.text.trim()
                        : (epv52MinP1.text.trim().isNotEmpty ? epv52MinP1.text.trim() : (epv54MinP1.text.trim().isNotEmpty ? epv54MinP1.text.trim() : r.epvatMinPressure));
                    final primaryP1SD = epv21SDP1.text.trim().isNotEmpty
                        ? epv21SDP1.text.trim()
                        : (epv52SDP1.text.trim().isNotEmpty ? epv52SDP1.text.trim() : (epv54SDP1.text.trim().isNotEmpty ? epv54SDP1.text.trim() : r.epvatSDPressure));

                    final primaryP2Mean = epv21MeanP2.text.trim().isNotEmpty
                        ? epv21MeanP2.text.trim()
                        : (epv52MeanP2.text.trim().isNotEmpty ? epv52MeanP2.text.trim() : (epv54MeanP2.text.trim().isNotEmpty ? epv54MeanP2.text.trim() : r.epvatP2MeanPressure));
                    final primaryP2Max = epv21MaxP2.text.trim().isNotEmpty
                        ? epv21MaxP2.text.trim()
                        : (epv52MaxP2.text.trim().isNotEmpty ? epv52MaxP2.text.trim() : (epv54MaxP2.text.trim().isNotEmpty ? epv54MaxP2.text.trim() : r.epvatP2MaxPressure));
                    final primaryP2Min = epv21MinP2.text.trim().isNotEmpty
                        ? epv21MinP2.text.trim()
                        : (epv52MinP2.text.trim().isNotEmpty ? epv52MinP2.text.trim() : (epv54MinP2.text.trim().isNotEmpty ? epv54MinP2.text.trim() : r.epvatP2MinPressure));
                    final primaryP2SD = epv21SDP2.text.trim().isNotEmpty
                        ? epv21SDP2.text.trim()
                        : (epv52SDP2.text.trim().isNotEmpty ? epv52SDP2.text.trim() : (epv54SDP2.text.trim().isNotEmpty ? epv54SDP2.text.trim() : r.epvatP2SDPressure));

                    final primaryVelMean = epv21VelMean.text.trim().isNotEmpty
                        ? epv21VelMean.text.trim()
                        : (epv52VelMean.text.trim().isNotEmpty ? epv52VelMean.text.trim() : (epv54VelMean.text.trim().isNotEmpty ? epv54VelMean.text.trim() : velMeanController.text.trim()));
                    final primaryVelMax = epv21VelMax.text.trim().isNotEmpty
                        ? epv21VelMax.text.trim()
                        : (epv52VelMax.text.trim().isNotEmpty ? epv52VelMax.text.trim() : (epv54VelMax.text.trim().isNotEmpty ? epv54VelMax.text.trim() : velMaxController.text.trim()));
                    final primaryVelMin = epv21VelMin.text.trim().isNotEmpty
                        ? epv21VelMin.text.trim()
                        : (epv52VelMin.text.trim().isNotEmpty ? epv52VelMin.text.trim() : (epv54VelMin.text.trim().isNotEmpty ? epv54VelMin.text.trim() : velMinController.text.trim()));
                    final primaryVelSD = epv21VelSD.text.trim().isNotEmpty
                        ? epv21VelSD.text.trim()
                        : (epv52VelSD.text.trim().isNotEmpty ? epv52VelSD.text.trim() : (epv54VelSD.text.trim().isNotEmpty ? epv54VelSD.text.trim() : velSDController.text.trim()));

                    final primaryActMean = epv21ActMean.text.trim().isNotEmpty
                        ? epv21ActMean.text.trim()
                        : (epv52ActMean.text.trim().isNotEmpty ? epv52ActMean.text.trim() : (epv54ActMean.text.trim().isNotEmpty ? epv54ActMean.text.trim() : r.actionTimeMean));
                    final primaryActSD = epv21ActSD.text.trim().isNotEmpty
                        ? epv21ActSD.text.trim()
                        : (epv52ActSD.text.trim().isNotEmpty ? epv52ActSD.text.trim() : (epv54ActSD.text.trim().isNotEmpty ? epv54ActSD.text.trim() : r.actionTimeSD));

                    final rawEditedTestTime = testTimeController.text.trim();
                    final normalizedEditedTestTime = rawEditedTestTime.isNotEmpty
                        ? BallisticDateParser.normalizeToCanonical(rawEditedTestTime)
                        : rawEditedTestTime;
                    final rawEditedTs = timestampController.text.trim();
                    final syncedTimestamp = (rawEditedTestTime.isNotEmpty &&
                            (rawEditedTs == r.timestamp.trim() || rawEditedTs.isEmpty) &&
                            BallisticDateParser.parseDate(rawEditedTestTime, preferDayFirst: true) != null)
                        ? BallisticDateParser.buildTimestampForTestTime(normalizedEditedTestTime, DateTime.now())
                        : rawEditedTs;

                    final updated = r.copyWith(
                      testName: editTestName,
                      timestamp: syncedTimestamp,
                      testTime: normalizedEditedTestTime,
                      operators: operatorsController.text.trim(),
                      shift: editShift,
                      caliber: editCaliber,
                      lotNo: lotNoController.text.trim(),
                      produced: produced,
                      defects: defects,
                      status: finalStatus,
                      notes: savedNotes,
                      // Waterproof
                      pressureBar: pressureController.text.trim(),
                      viscosity: viscosityController.text.trim(),
                      samplingLocation: locationController.text.trim(),
                      mouthSlow: mouthSlow,
                      mouthFast: mouthFast,
                      primerSlow: primerSlow,
                      primerFast: primerFast,
                      // Residual Stress
                      roomTemp: roomTempController.text.trim(),
                      neckSlow: neckSlow,
                      neckFast: neckFast,
                      shoulderSlow: shoulderSlow,
                      shoulderFast: shoulderFast,
                      bodySlow: bodySlow,
                      bodyFast: bodyFast,
                      headSlow: headSlow,
                      headFast: headFast,
                      // Accuracy & Extraction
                      barrelSN: barrelSNController.text.trim(),
                      barrelType: barrelTypeController.text.trim(),
                      velocityDistance: velocityDistanceController.text.trim(),
                      accMeanRadius: accRadiusController.text.trim(),
                      accLargestDistance: accMaxDistController.text.trim(),
                      accMeanX: isExtraction ? extMeanForceController.text.trim() : accMeanXController.text.trim(),
                      accMaxX: isExtraction ? extMaxForceController.text.trim() : accMaxXController.text.trim(),
                      accMinX: isExtraction ? extMinForceController.text.trim() : accMinXController.text.trim(),
                      accRangeX: accRangeXController.text.trim(),
                      accSDX: isExtraction ? extSDForceController.text.trim() : accSDXController.text.trim(),
                      accMeanY: accMeanYController.text.trim(),
                      accMaxY: accMaxYController.text.trim(),
                      accMinY: accMinYController.text.trim(),
                      accRangeY: accRangeYController.text.trim(),
                      accSDY: accSDYController.text.trim(),
                      velMean: isEpv ? primaryVelMean : velMeanController.text.trim(),
                      velMin: isEpv ? primaryVelMin : velMinController.text.trim(),
                      velMax: isEpv ? primaryVelMax : velMaxController.text.trim(),
                      velRange: isEpv ? '' : velRangeController.text.trim(),
                      velSD: isEpv ? primaryVelSD : velSDController.text.trim(),
                      // EPVAT
                      cartridgeTemp: finalCartridgeTemp,
                      epvatPressureUnit: epvPressureUnitController.text.trim(),
                      epvatPressureType: epvPressureTypeController.text.trim(),
                      epvatMeanPressure: primaryP1Mean,
                      epvatMaxPressure: primaryP1Max,
                      epvatMinPressure: primaryP1Min,
                      epvatSDPressure: primaryP1SD,
                      epvatP2MeanPressure: primaryP2Mean,
                      epvatP2MaxPressure: primaryP2Max,
                      epvatP2MinPressure: primaryP2Min,
                      epvatP2SDPressure: primaryP2SD,
                      actionTimeMean: primaryActMean,
                      actionTimeSD: primaryActSD,
                      epvatPressureRounds: p1Joined.replaceAll(';', '').trim().isNotEmpty ? p1Joined : r.epvatPressureRounds,
                      epvatP2PressureRounds: p2Joined.replaceAll(';', '').trim().isNotEmpty ? p2Joined : r.epvatP2PressureRounds,
                      epvatVelRounds: velJoined.replaceAll(';', '').trim().isNotEmpty ? velJoined : r.epvatVelRounds,
                      actionTimeRounds: actJoined.replaceAll(';', '').trim().isNotEmpty ? actJoined : r.actionTimeRounds,
                      epvatSensor1: epvSensor1Controller.text.trim(),
                      epvatSensor2: epvSensor2Controller.text.trim(),
                      // Function
                      functionLevel1: funcL1,
                      functionLevel2: funcL2,
                      functionLevel3: funcL3,
                      functionLevel4: funcL4,
                      functionDefectDetails: funcDetailsController.text.trim(),
                      // Extraction Force
                      extractionForceType: extTypeController.text.trim(),
                      // Primer
                      primerLot: primerLotController.text.trim(),
                      primerSupplier: primerSupplierController.text.trim(),
                      primerInsertionDepth: primerInsertionDepthController.text.trim(),
                      primerHbar: primerHbarController.text.trim(),
                      primerSD: primerSDController.text.trim(),
                      primerAllFireH: primerAllFireController.text.trim(),
                      primerNoFireH: primerNoFireController.text.trim(),
                      // Propellant
                      propellantLot: propellantLotController.text.trim(),
                      propellantSupplier: propellantSupplierController.text.trim(),
                      propellantCode: propellantCodeController.text.trim(),
                      propellantCharge: propellantChargeController.text.trim(),
                      // Cyclic Rate
                      cyclicRateWeaponType: cyclicWeaponController.text.trim(),
                      cyclicRateAmmoType: cyclicAmmoController.text.trim(),
                      cyclicRateValue: cyclicRateValController.text.trim(),
                      cyclicRateMin: cyclicMinController.text.trim(),
                      cyclicRateMax: cyclicMaxController.text.trim(),
                      // Terminal Effect
                      terminalHoleDiameter: termHoleController.text.trim(),
                      terminalSteelPenetration: termSteelController.text.trim(),
                      terminalAluminumPenetration: termAlumController.text.trim(),
                      terminalVelocity: termVelController.text.trim(),
                      // Retest fields
                      retestOperator: r.isRetest ? retestOpController.text.trim() : r.retestOperator,
                      retestStatus: r.isRetest ? editRetestStatus : r.retestStatus,
                      retestNotes: r.isRetest ? retestNotesController.text.trim() : r.retestNotes,
                      retestProduced: r.isRetest ? (int.tryParse(retestProducedController.text.trim()) ?? r.retestProduced) : r.retestProduced,
                      retestDefects: r.isRetest ? (int.tryParse(retestDefectsController.text.trim()) ?? r.retestDefects) : r.retestDefects,
                    );
                    Navigator.pop(ctx);
                    widget.onEditRecord?.call(r, updated);
                  },
                  icon: const Icon(Icons.check, size: 16.0),
                  label: const Text('Save Changes', style: TextStyle(fontWeight: FontWeight.bold)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF06B6D4),
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8.0)),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildDialogField({required String label, required Widget child}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(color: Color(0xFF38BDF8), fontSize: 11.5, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 6.0),
        child,
      ],
    );
  }

  Widget _buildDialogTextField({
    Key? key,
    required TextEditingController controller,
    TextInputType keyboardType = TextInputType.text,
    int maxLines = 1,
    String? hint,
    ValueChanged<String>? onChanged,
  }) {
    return TextFormField(
      key: key ?? ObjectKey(controller),
      controller: controller,
      keyboardType: keyboardType,
      autocorrect: true,
      spellCheckConfiguration: kIsWeb ? const SpellCheckConfiguration() : const SpellCheckConfiguration.disabled(),
      maxLines: maxLines,
      onChanged: onChanged,
      style: const TextStyle(color: Colors.white, fontSize: 13.0),
      decoration: _dialogInputDecoration().copyWith(
        hintText: hint,
        hintStyle: const TextStyle(color: Color(0xFF64748B), fontSize: 13.0),
      ),
    );
  }

  InputDecoration _dialogInputDecoration() {
    return InputDecoration(
      filled: true,
      fillColor: const Color(0xFF2C415E),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 10.0),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8.0),
        borderSide: const BorderSide(color: Color(0xFF1E3A8A)),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8.0),
        borderSide: const BorderSide(color: Color(0xFF1E3A8A)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8.0),
        borderSide: const BorderSide(color: Color(0xFF38BDF8), width: 1.5),
      ),
    );
  }

  void _copyCsvToClipboard(List<BallisticRecord> displayRecords) {
    if (displayRecords.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No filtered data logs available to copy.'),
          backgroundColor: Color(0xFFEF4444),
        ),
      );
      return;
    }

    const headers = 'Timestamp,Operators,Shift,Caliber Specification,Projectile/Lot Number,Quantity Tested,Defects Found,Remarks,Quality Status,Test Name,Pressure (Bar),Viscosity,Time of Test,Sampling Location,Mouth Slow,Mouth Fast,Primer Slow,Primer Fast,Hopper No,Box No\n';
    final buffer = StringBuffer(headers);
    for (var r in displayRecords) {
      buffer.write(r.toCsvRow());
    }

    Clipboard.setData(ClipboardData(text: buffer.toString())).then((_) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Daily CSV logs copied to clipboard!'),
          backgroundColor: Color(0xFF10B981),
        ),
      );
    });
  }

  Widget _buildParamValueSpan(String label, String value, {Color labelColor = const Color(0xFF0F172A), Color valueColor = const Color(0xFF334155)}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1.0),
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: '$label: ',
              style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: labelColor),
            ),
            TextSpan(
              text: value,
              style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.normal, color: valueColor),
            ),
          ],
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }

  Widget _buildResultCell(BallisticRecord r) {
    final m = r.parsedRetestMetrics;
    Widget content;

    if (r.testName == 'Waterproof Test') {
      final totalLeaks = r.mouthSlow + r.mouthFast + r.primerSlow + r.primerFast;
      final testStr = totalLeaks == 0 ? '0 leaks' : '$totalLeaks leaks';
      if (r.isRetest) {
        final retLeaks = m.isNotEmpty
            ? ((m['mouthSlow'] as int? ?? 0) + (m['mouthFast'] as int? ?? 0) + (m['primerSlow'] as int? ?? 0) + (m['primerFast'] as int? ?? 0))
            : r.retestDefects;
        final retStr = retLeaks == 0 ? '0 leak' : '$retLeaks leaks';
        content = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _buildParamValueSpan('Test', testStr, valueColor: totalLeaks > 0 ? const Color(0xFFEF4444) : const Color(0xFF10B981)),
            _buildParamValueSpan('Retest', retStr, valueColor: retLeaks > 0 ? const Color(0xFFEF4444) : const Color(0xFF10B981)),
          ],
        );
      } else {
        content = _buildParamValueSpan(
          'Leaks',
          testStr,
          valueColor: totalLeaks > 0 ? const Color(0xFFEF4444) : const Color(0xFF10B981),
        );
      }
    } else if (r.testName == 'Function Test') {
      final l1 = r.functionLevel1;
      final l2 = r.functionLevel2;
      final l3 = r.functionLevel3;
      final l4 = r.functionLevel4;
      final totalDefects = l1 + l2 + l3 + l4;
      final testStr = totalDefects == 0 ? '0 defect' : '$totalDefects defect${totalDefects == 1 ? '' : 's'}';
      if (r.isRetest) {
        final rL1 = m['functionLevel1'] as int? ?? 0;
        final rL2 = m['functionLevel2'] as int? ?? 0;
        final rL3 = m['functionLevel3'] as int? ?? 0;
        final rL4 = m['functionLevel4'] as int? ?? 0;
        final retDef = m.isNotEmpty ? (rL1 + rL2 + rL3 + rL4) : r.retestDefects;
        final retStr = retDef == 0 ? '0 defect' : '$retDef defect${retDef == 1 ? '' : 's'}';
        content = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _buildParamValueSpan('Test', testStr, valueColor: totalDefects > 0 ? const Color(0xFFEF4444) : const Color(0xFF10B981)),
            _buildParamValueSpan('Retest', retStr, valueColor: retDef > 0 ? const Color(0xFFEF4444) : const Color(0xFF10B981)),
          ],
        );
      } else {
        if (totalDefects == 0) {
          content = _buildParamValueSpan('Defects', '0 defect', valueColor: const Color(0xFF10B981));
        } else {
          final levels = <String>[];
          if (l1 > 0) levels.add('L1: $l1');
          if (l2 > 0) levels.add('L2: $l2');
          if (l3 > 0) levels.add('L3: $l3');
          if (l4 > 0) levels.add('L4: $l4');
          content = _buildParamValueSpan('Defects', '$totalDefects (${levels.join(", ")})', valueColor: const Color(0xFFEF4444));
        }
      }
    } else if (r.testName == 'Accuracy Test' || r.testName == 'Bullet components') {
      final calLower = r.caliber.toLowerCase();
      final isM193 = calLower.contains('m193');
      if (r.isRetest) {
        final retRadius = m['accMeanRadius']?.toString() ?? '';
        final retSDX = m['accSDX']?.toString() ?? '';
        final retSDY = m['accSDY']?.toString() ?? '';
        if (isM193 && (r.accMeanRadius.isNotEmpty || retRadius.isNotEmpty)) {
          content = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _buildParamValueSpan('Test MR', '${r.accMeanRadius.isNotEmpty ? r.accMeanRadius : "-"} mm'),
              _buildParamValueSpan('Retest MR', '${retRadius.isNotEmpty ? retRadius : "-"} mm'),
            ],
          );
        } else {
          content = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _buildParamValueSpan('Test SD', 'X:${r.accSDX.isNotEmpty ? r.accSDX : "-"} Y:${r.accSDY.isNotEmpty ? r.accSDY : "-"}'),
              _buildParamValueSpan('Retest SD', 'X:${retSDX.isNotEmpty ? retSDX : "-"} Y:${retSDY.isNotEmpty ? retSDY : "-"}'),
            ],
          );
        }
      } else {
        content = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (isM193 && r.accMeanRadius.isNotEmpty)
              _buildParamValueSpan('Mean Radius', '${r.accMeanRadius} mm (SD X: ${r.accSDX.isNotEmpty ? r.accSDX : "-"} mm)')
            else
              _buildParamValueSpan('SD X', '${r.accSDX.isNotEmpty ? r.accSDX : "-"} mm'),
            _buildParamValueSpan('SD Y', '${r.accSDY.isNotEmpty ? r.accSDY : "-"} mm'),
            _buildParamValueSpan('Mean Velocity', '${r.velMean.isNotEmpty ? r.velMean : "-"} m/s'),
            if (r.bulletSupplier.isNotEmpty)
              _buildParamValueSpan('Bullet', '${r.bulletSupplier} (${r.bulletGrainSize})'),
          ],
        );
      }
    } else if (r.testName == 'EPVAT test' || r.testName == 'Propellant Test') {
      final unit = r.epvatPressureUnit.isNotEmpty ? r.epvatPressureUnit : 'bar';
      if (r.isRetest) {
        final retP1 = m['epvatMeanPressure']?.toString() ?? '';
        content = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _buildParamValueSpan('Test P1', '${r.epvatMeanPressure.isNotEmpty ? r.epvatMeanPressure : "-"} $unit'),
            _buildParamValueSpan('Retest P1', '${retP1.isNotEmpty ? retP1 : "-"} $unit'),
          ],
        );
      } else {
        content = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _buildParamValueSpan('Mean Chamber', '${r.epvatMeanPressure.isNotEmpty ? r.epvatMeanPressure : "-"} $unit'),
            _buildParamValueSpan('Mean Port', '${r.epvatP2MeanPressure.isNotEmpty ? r.epvatP2MeanPressure : "-"} $unit'),
            _buildParamValueSpan('Mean Velocity', '${r.velMean.isNotEmpty ? r.velMean : "-"} m/s'),
          ],
        );
      }
    } else if (r.testName == 'Extraction Force Test') {
      if (r.isRetest) {
        final retMin = m['accMinX']?.toString() ?? '';
        content = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _buildParamValueSpan('Test Min', '${r.accMinX.isNotEmpty ? r.accMinX : "-"} N'),
            _buildParamValueSpan('Retest Min', '${retMin.isNotEmpty ? retMin : "-"} N'),
          ],
        );
      } else {
        content = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _buildParamValueSpan('Min Force', '${r.accMinX.isNotEmpty ? r.accMinX : "-"} N'),
            _buildParamValueSpan('Max Force', '${r.accMaxX.isNotEmpty ? r.accMaxX : "-"} N'),
          ],
        );
      }
    } else if (r.testName == 'Residual Stress Test') {
      final neck = r.neckSlow + r.neckFast;
      final shoulder = r.shoulderSlow + r.shoulderFast;
      final body = r.bodySlow + r.bodyFast;
      final head = r.headSlow + r.headFast;
      final total = neck + shoulder + body + head;
      final testStr = total == 0 ? '0 crack' : '$total crack${total == 1 ? '' : 's'}';
      if (r.isRetest) {
        final retCracks = m.isNotEmpty
            ? ((m['neckSlow'] as int? ?? 0) + (m['neckFast'] as int? ?? 0) + (m['shoulderSlow'] as int? ?? 0) + (m['shoulderFast'] as int? ?? 0) + (m['bodySlow'] as int? ?? 0) + (m['bodyFast'] as int? ?? 0) + (m['headSlow'] as int? ?? 0) + (m['headFast'] as int? ?? 0))
            : r.retestDefects;
        final retStr = retCracks == 0 ? '0 crack' : '$retCracks crack${retCracks == 1 ? '' : 's'}';
        content = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _buildParamValueSpan('Test', testStr, valueColor: total > 0 ? const Color(0xFFEF4444) : const Color(0xFF10B981)),
            _buildParamValueSpan('Retest', retStr, valueColor: retCracks > 0 ? const Color(0xFFEF4444) : const Color(0xFF10B981)),
          ],
        );
      } else {
        if (total == 0) {
          content = _buildParamValueSpan('Cracks', '0 crack', valueColor: const Color(0xFF10B981));
        } else {
          final zones = <String>[];
          if (neck > 0) zones.add('Neck: $neck');
          if (shoulder > 0) zones.add('Shoulder: $shoulder');
          if (body > 0) zones.add('Body: $body');
          if (head > 0) zones.add('Head: $head');
          content = _buildParamValueSpan('Cracks', '$total (${zones.join(", ")})', valueColor: const Color(0xFFEF4444));
        }
      }
    } else if (r.testName == 'Primer Sensitivity Test') {
      if (r.isRetest) {
        final retH = m['primerHbar']?.toString() ?? '';
        content = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _buildParamValueSpan('Test H̄', '${r.primerHbar.isNotEmpty ? r.primerHbar : "-"} cm'),
            _buildParamValueSpan('Retest H̄', '${retH.isNotEmpty ? retH : "-"} cm'),
          ],
        );
      } else {
        final hm = double.tryParse(r.primerHbar) ?? 0;
        final sd = double.tryParse(r.primerSD) ?? 0;
        final plus5 = r.primerAllFireH.isNotEmpty ? r.primerAllFireH : (hm > 0 ? (hm + 5 * sd).toStringAsFixed(1) : "-");
        final minus2 = r.primerNoFireH.isNotEmpty ? r.primerNoFireH : (hm > 0 ? (hm - 2 * sd).toStringAsFixed(1) : "-");
        content = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _buildParamValueSpan('H̄+5SD', '$plus5 cm'),
            _buildParamValueSpan('H̄-2SD', '$minus2 cm'),
          ],
        );
      }
    } else if (r.testName == 'Firing Rate Cycle Test') {
      if (r.isRetest) {
        final retVal = m['cyclicRateValue']?.toString() ?? '';
        content = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _buildParamValueSpan('Test Rate', '${r.cyclicRateValue.isNotEmpty ? r.cyclicRateValue : "-"} RPM'),
            _buildParamValueSpan('Retest Rate', '${retVal.isNotEmpty ? retVal : "-"} RPM'),
          ],
        );
      } else {
        content = _buildParamValueSpan('Rate', '${r.cyclicRateValue.isNotEmpty ? r.cyclicRateValue : "-"} RPM');
      }
    } else if (r.testName == 'Terminal Effect Test') {
      final stats = _calculateTerminalEffectStats(r);
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          _buildParamValueSpan('Avg Velocity', stats['avgVel']!),
          _buildParamValueSpan('Hole > Dia', stats['hole']!),
          _buildParamValueSpan('Steel Pen.', stats['steel']!),
          _buildParamValueSpan('Alum Pen.', stats['aluminum']!),
        ],
      );
    } else if (r.testName == 'Component Experiment') {
      final exp = _parseExperimentMeta(r.notes);
      final comp = exp['comp'] ?? 'Component';
      final title = exp['title'] ?? '';
      final method = exp['method'] ?? '';
      final resText = exp['res'] ?? '';
      final verdict = exp['verdict'] ?? '';
      final verdictColor = verdict.toLowerCase().contains('promising') || verdict.toLowerCase().contains('adopt')
          ? const Color(0xFF15803D)
          : (verdict.toLowerCase().contains('not suitable')
              ? const Color(0xFFDC2626)
              : const Color(0xFF7C3AED));
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          _buildParamValueSpan(comp, title.isNotEmpty ? title : (method.isNotEmpty ? method : 'R&D Trial'), valueColor: const Color(0xFF0F172A)),
          if (resText.isNotEmpty)
            _buildParamValueSpan('Results', resText),
          if (verdict.isNotEmpty)
            _buildParamValueSpan('Verdict', verdict, valueColor: verdictColor),
        ],
      );
    } else {
      final clean = ReportGenerator.cleanRemarks(r.notes);
      content = Text(
        clean.isNotEmpty ? clean : '-',
        style: const TextStyle(fontSize: 11.5, color: Color(0xFF475569)),
      );
    }

    return Container(
      constraints: const BoxConstraints(maxWidth: 320.0),
      child: content,
    );
  }

  Map<String, String> _parseExperimentMeta(String rawNotes) {
    final map = <String, String>{};
    final m = RegExp(r'\[EXP\|([^\]]*)\]').firstMatch(rawNotes);
    if (m != null) {
      for (final part in m.group(1)!.split('|')) {
        final idx = part.indexOf(':');
        if (idx > 0) {
          map[part.substring(0, idx).trim()] = part.substring(idx + 1).trim();
        }
      }
    }
    return map;
  }

  ({int attemptNo, String reason}) _getAttemptBadgeInfo(BallisticRecord r) {
    int taggedNo = 0;
    String reason = '';
    final m = RegExp(r'\[ATTEMPT:(\d+)(?:\|reason:([^\]]*))?\]').firstMatch(r.notes);
    if (m != null) {
      taggedNo = int.tryParse(m.group(1) ?? '') ?? 0;
      reason = (m.group(2) ?? '').trim();
    }
    final lotKey = (r.lotNo.trim().isNotEmpty ? r.lotNo.trim() : r.hopperNo.trim()).toLowerCase();
    if (lotKey.isEmpty) {
      return (attemptNo: taggedNo > 1 ? taggedNo : 1, reason: reason);
    }
    final peers = widget.records.where((other) {
      final otherLot = (other.lotNo.trim().isNotEmpty ? other.lotNo.trim() : other.hopperNo.trim()).toLowerCase();
      return otherLot == lotKey &&
          other.testName.trim().toLowerCase() == r.testName.trim().toLowerCase() &&
          _getMajorCaliber(other.caliber) == _getMajorCaliber(r.caliber);
    }).toList();
    if (peers.length <= 1) {
      return (attemptNo: taggedNo > 1 ? taggedNo : 1, reason: reason);
    }
    peers.sort((a, b) {
      final da = _parseRecordUserTime(a).millisecondsSinceEpoch;
      final db = _parseRecordUserTime(b).millisecondsSinceEpoch;
      if (da != db) return da.compareTo(db);
      return a.timestamp.compareTo(b.timestamp);
    });
    final idx = peers.indexWhere((p) =>
        (p.id != null && r.id != null && p.id == r.id) ||
        (p.timestamp == r.timestamp && p.referenceNo == r.referenceNo));
    final computedNo = idx >= 0 ? (idx + 1) : 1;
    final finalNo = taggedNo > 1 ? taggedNo : computedNo;
    return (attemptNo: finalNo, reason: reason);
  }

  String _formatOrdinalTest(int n) {
    if (n % 100 >= 11 && n % 100 <= 13) return '${n}th Test';
    switch (n % 10) {
      case 1: return '${n}st Test';
      case 2: return '${n}nd Test';
      case 3: return '${n}rd Test';
      default: return '${n}th Test';
    }
  }

  List<String> get testNames {
    if (widget.currentModule == 'Daily Test' || widget.currentModule == 'Daily Test Report') {
      return _baseTestNames
          .where((t) => t != 'Primer Sensitivity Test' && t != 'Propellant Test' && t != 'Bullet components' && t != 'Component Experiment')
          .toList();
    }
    if (widget.currentModule == 'Component Test') {
      return const ['Primer Sensitivity Test', 'Propellant Test', 'Bullet components', 'Component Experiment'];
    }
    return _baseTestNames.where((t) => t != 'Propellant Test' && t != 'Bullet components' && t != 'Component Experiment').toList();
  }

  void _openRecordReportNoSave(BallisticRecord r) {
    try {
      final html = ReportGenerator.generateHtml(
        [r],
        r.testName,
        widget.currentModule,
        base64Logo: widget.base64Logo,
        adminRules: widget.adminRules,
        loggedInUser: widget.loggedInUser,
      );
      final repCaliber = r.caliber.replaceAll(';', ' ').trim();
      final repTestName = r.testName;
      final repLotNo = r.lotNo;
      final safeName = '${repCaliber}_${repTestName}_$repLotNo'.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
      ReportHelper.instance.openReport(htmlContent: html, title: safeName);
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to open report: $e'), backgroundColor: Colors.red),
      );
    }
  }

  DateTime _parseRecordUserTime(BallisticRecord r) {
    // 1. Try parsing r.testTime first (user-entered time)
    final testTimeStr = r.testTime.trim();
    if (testTimeStr.isNotEmpty) {
      final parsed = _tryParseDateTimeString(testTimeStr);
      if (parsed != null) {
        // If testTime only had time (year is 1970), borrow year/month/day from r.timestamp if possible
        if (parsed.year == 1970) {
          final tsParsed = _tryParseDateTimeString(r.timestamp.trim());
          if (tsParsed != null && tsParsed.year > 1970) {
            return DateTime(tsParsed.year, tsParsed.month, tsParsed.day, parsed.hour, parsed.minute, parsed.second);
          }
        }
        return parsed;
      }
    }

    // 2. Try parsing r.timestamp (fallback)
    final tsStr = r.timestamp.trim();
    if (tsStr.isNotEmpty) {
      final parsed = _tryParseDateTimeString(tsStr);
      if (parsed != null) return parsed;
    }

    return DateTime.fromMillisecondsSinceEpoch(0);
  }

  DateTime? _tryParseDateTimeString(String input) {
    final s = input.trim();
    if (s.isEmpty) return null;

    final unified = BallisticDateParser.parseDate(s, preferDayFirst: true);
    if (unified != null) return unified;

    final iso = DateTime.tryParse(s);
    if (iso != null) return iso;

    final formats = [
      'yyyy-MM-dd HH:mm:ss',
      'yyyy-MM-dd HH:mm',
      'yyyy-MM-dd hh:mm:ss a',
      'yyyy-MM-dd hh:mm a',
      'yyyy-MM-dd h:mm:ss a',
      'yyyy-MM-dd h:mm a',
      'yyyy-MM-dd',
      // Prioritize day-first formats (OMPC standard)
      'dd/MM/yyyy HH:mm:ss',
      'dd/MM/yyyy HH:mm',
      'dd/MM/yyyy hh:mm:ss a',
      'dd/MM/yyyy h:mm:ss a',
      'dd/MM/yyyy hh:mm a',
      'dd/MM/yyyy h:mm a',
      'dd/MM/yyyy',
      'd/M/yyyy HH:mm:ss',
      'd/M/yyyy hh:mm:ss a',
      'd/M/yyyy h:mm:ss a',
      'd/M/yyyy hh:mm a',
      'd/M/yyyy h:mm a',
      'd/M/yyyy',
      'dd-MM-yyyy HH:mm:ss',
      'dd-MM-yyyy HH:mm',
      'dd-MM-yyyy hh:mm:ss a',
      'dd-MM-yyyy h:mm:ss a',
      'dd-MM-yyyy',
      'd-M-yyyy HH:mm:ss',
      'd-M-yyyy hh:mm:ss a',
      'd-M-yyyy',
      // US month-first formats
      'MM/dd/yyyy HH:mm:ss',
      'MM/dd/yyyy hh:mm:ss a',
      'MM/dd/yyyy h:mm:ss a',
      'MM/dd/yyyy hh:mm a',
      'MM/dd/yyyy',
      'M/d/yyyy h:mm:ss a',
      'M/d/yyyy hh:mm:ss a',
      'M/d/yyyy h:mm a',
      'M/d/yyyy hh:mm a',
      'M/d/yyyy HH:mm:ss',
      'M/d/yyyy HH:mm',
      'M/d/yyyy',
      'yyyy/MM/dd HH:mm:ss',
      'yyyy/MM/dd HH:mm',
      'yyyy/MM/dd hh:mm:ss a',
      'yyyy/MM/dd h:mm:ss a',
      'yyyy/MM/dd',
      'yyyy.MM.dd HH:mm:ss',
      'yyyy.MM.dd',
      'dd.MM.yyyy HH:mm:ss',
      'dd.MM.yyyy',
      'hh:mm:ss a',
      'h:mm:ss a',
      'hh:mm a',
      'h:mm a',
      'HH:mm:ss',
      'HH:mm',
    ];

    for (final fmt in formats) {
      try {
        return DateFormat(fmt).parseStrict(s);
      } catch (_) {}
    }

    for (final fmt in formats) {
      try {
        return DateFormat(fmt).parse(s);
      } catch (_) {}
    }

    return null;
  }

  String _formatUserTimeAmPm(BallisticRecord r) {
    final parsed = _parseRecordUserTime(r);
    if (parsed.millisecondsSinceEpoch > 0) {
      return DateFormat('yyyy-MM-dd hh:mm:ss a').format(parsed);
    }
    if (r.testTime.trim().isNotEmpty) return r.testTime.trim();
    return r.timestamp.trim();
  }

  String _getRecordNormalizedDate(BallisticRecord r) {
    final d = _parseRecordUserTime(r);
    if (d.year > 1970) {
      return DateFormat('yyyy-MM-dd').format(d);
    }
    final t = r.testTime.trim().isNotEmpty ? r.testTime.trim() : r.timestamp.trim();
    if (t.contains(' ')) return t.split(' ').first;
    return t;
  }

  String _formatDisplayDate(String ymdDate) {
    final parsed = DateTime.tryParse(ymdDate);
    if (parsed != null) {
      return DateFormat('dd/MM/yyyy (EEEE)').format(parsed);
    }
    return ymdDate;
  }

  @override
  Widget build(BuildContext context) {
    if (!testNames.contains(_testNameFilter) && _testNameFilter != 'All') {
      _testNameFilter = 'All';
    }
    const List<String> caliberFilterItems = ['All', ..._majorCalibers];
    if (!caliberFilterItems.contains(_caliberFilter)) {
      _caliberFilter = 'All';
    }

    final int currentYearInt = DateTime.now().year;
    final Set<String> yearSet = {
      currentYearInt.toString(),
      (currentYearInt - 1).toString(),
      (currentYearInt - 2).toString(),
      ...widget.records.map(_getRecordYear),
    };
    final List<String> sortedYears = yearSet.toList()..sort((a, b) => b.compareTo(a));
    final List<String> availableYears = [...sortedYears, 'All'];
    if (!availableYears.contains(_yearFilter)) {
      _yearFilter = currentYearInt.toString();
    }

    final List<BallisticRecord> yearScopedRecords = _yearFilter == 'All'
        ? widget.records
        : widget.records.where((r) => _getRecordYear(r) == _yearFilter).toList();

    final bool isLotAcceptance = widget.currentModule == 'Lot Acceptance Test';
    final List<BallisticRecord> caliberAndYearScopedRecords = _caliberFilter == 'All'
        ? yearScopedRecords
        : yearScopedRecords.where((r) =>
            r.caliber.trim() == _caliberFilter.trim() ||
            _getMajorCaliber(r.caliber) == _caliberFilter ||
            ReportGenerator.isSameCaliberGroup(r.caliber, _caliberFilter)).toList();

    final availableLots = {'All', ...caliberAndYearScopedRecords
        .map((r) => r.lotNo.trim())
        .where((s) => s.isNotEmpty)}.toList()..sort();
    final availableHoppers = {'All', ...caliberAndYearScopedRecords
        .map((r) => r.hopperNo.trim())
        .where((s) => s.isNotEmpty)}.toList()..sort();
    if (!availableLots.contains(_lotFilter)) _lotFilter = 'All';
    if (!availableHoppers.contains(_hopperFilter)) _hopperFilter = 'All';

    // Calculate lot counts for Lot Acceptance Two-Part workflow (scoped to selected year)
    final allLotKeys = isLotAcceptance
        ? yearScopedRecords.where((r) => r.lotNo.trim().isNotEmpty).map((r) => '${r.caliber.trim()}|${r.lotNo.trim()}').toSet()
        : <String>{};
    final completedLotKeys = allLotKeys.where((k) {
      final parts = k.split('|');
      final cal = parts[0];
      final lot = parts.length > 1 ? parts[1] : '';
      return _isLotCompleted(cal, lot);
    }).toSet();
    final underProcessLotKeys = allLotKeys.where((k) => !completedLotKeys.contains(k)).toSet();
    final int completedLotsCount = completedLotKeys.length;
    final int underProcessLotsCount = underProcessLotKeys.length;

    // Scope for interactive test-type breakdown pills (all filters except _testNameFilter)
    final query = _searchController.text.toLowerCase().trim();
    final testTypeScopeRecords = yearScopedRecords.where((r) {
      if (isLotAcceptance) {
        final bool isDone = _isLotCompleted(r.caliber, r.lotNo);
        if (_lotAcceptanceTab == 0 && isDone) return false;
        if (_lotAcceptanceTab == 1 && !isDone) return false;
      }
      final matchesSearch = r.operators.toLowerCase().contains(query) ||
          r.lotNo.toLowerCase().contains(query) ||
          (!isLotAcceptance && r.hopperNo.toLowerCase().contains(query)) ||
          r.boxNo.toLowerCase().contains(query) ||
          r.notes.toLowerCase().contains(query);
      final matchesCaliber = _caliberFilter == 'All' ||
          r.caliber == _caliberFilter ||
          _getMajorCaliber(r.caliber) == _caliberFilter ||
          ReportGenerator.isSameCaliberGroup(r.caliber, _caliberFilter);
      final matchesStatus = _statusFilter == 'All' || r.status.trim().toLowerCase() == _statusFilter.trim().toLowerCase();
      final matchesLot = !isLotAcceptance || _lotFilter == 'All' || r.lotNo.trim() == _lotFilter;
      final matchesHopper = isLotAcceptance || _hopperFilter == 'All' || r.hopperNo.trim() == _hopperFilter;
      return matchesSearch && matchesCaliber && matchesStatus && matchesLot && matchesHopper;
    }).toList();

    // Apply filters
    final filtered = testTypeScopeRecords.where((r) {
      if (isLotAcceptance) {
        final bool isDone = _isLotCompleted(r.caliber, r.lotNo);
        if (_lotAcceptanceTab == 0 && isDone) return false;
        if (_lotAcceptanceTab == 1 && !isDone) return false;
      }

      final matchesSearch = r.operators.toLowerCase().contains(query) ||
          r.lotNo.toLowerCase().contains(query) ||
          (!isLotAcceptance && r.hopperNo.toLowerCase().contains(query)) ||
          r.boxNo.toLowerCase().contains(query) ||
          r.notes.toLowerCase().contains(query);

      final matchesCaliber = _caliberFilter == 'All' ||
          r.caliber == _caliberFilter ||
          _getMajorCaliber(r.caliber) == _caliberFilter ||
          ReportGenerator.isSameCaliberGroup(r.caliber, _caliberFilter);
      final matchesStatus = _statusFilter == 'All' || r.status.trim().toLowerCase() == _statusFilter.trim().toLowerCase();
      final matchesLot = !isLotAcceptance || _lotFilter == 'All' || r.lotNo.trim() == _lotFilter;
      final matchesHopper = isLotAcceptance || _hopperFilter == 'All' || r.hopperNo.trim() == _hopperFilter;
      final matchesTestName = _testNameFilter == 'All' ||
          r.testName == _testNameFilter ||
          (_testNameFilter == 'Bullet components' && r.testName == 'Accuracy Test');

      return matchesSearch && matchesCaliber && matchesStatus && matchesTestName && matchesLot && matchesHopper;
    }).toList();

    // Build lotLatestTime map for Lot Acceptance so the most recently created lot is displayed at the top
    final Map<String, int> lotLatestTime = {};
    if (isLotAcceptance) {
      for (final r in filtered) {
        final key = '${r.caliber.trim()}|${r.lotNo.trim()}';
        final d = _parseRecordUserTime(r);
        final ms = d.millisecondsSinceEpoch > 0 ? d.millisecondsSinceEpoch : (DateTime.tryParse(r.timestamp)?.millisecondsSinceEpoch ?? 0);
        if (!lotLatestTime.containsKey(key) || ms > lotLatestTime[key]!) {
          lotLatestTime[key] = ms;
        }
      }
    }

    final displayRecords = List<BallisticRecord>.from(filtered)
      ..sort((a, b) {
        if (isLotAcceptance) {
          final keyA = '${a.caliber.trim()}|${a.lotNo.trim()}';
          final keyB = '${b.caliber.trim()}|${b.lotNo.trim()}';
          if (keyA != keyB) {
            final tA = lotLatestTime[keyA] ?? 0;
            final tB = lotLatestTime[keyB] ?? 0;
            if (tA != tB) {
              return tB.compareTo(tA); // Most recently created lot displayed at top of list
            }
            final lotCmp = _compareLotNumbers(b.lotNo, a.lotNo);
            if (lotCmp != 0) return lotCmp;
          }
        } else {
          // For Daily Test: sort by normalized date (yyyy-MM-dd) descending first so all tests on the same date group together
          final dateA = _getRecordNormalizedDate(a);
          final dateB = _getRecordNormalizedDate(b);
          final dateCmp = dateB.compareTo(dateA);
          if (dateCmp != 0) return dateCmp;
        }

        final da = _parseRecordUserTime(a);
        final db = _parseRecordUserTime(b);
        final msA = da.millisecondsSinceEpoch;
        final msB = db.millisecondsSinceEpoch;

        if (msA > 0 || msB > 0) {
          final cmp = msB.compareTo(msA);
          if (cmp != 0) return cmp;
        }

        final timeB = b.testTime.trim().isNotEmpty ? b.testTime.trim() : b.timestamp.trim();
        final timeA = a.testTime.trim().isNotEmpty ? a.testTime.trim() : a.timestamp.trim();
        return timeB.compareTo(timeA);
      });
    // Quick Caliber Family Tab counts and filtering
    final Map<String, int> familyCounts = {'All': displayRecords.length};
    for (final fam in _majorCalibers) {
      familyCounts[fam] = 0;
    }
    for (final r in displayRecords) {
      final fam = _getMajorCaliber(r.caliber);
      if (familyCounts.containsKey(fam)) {
        familyCounts[fam] = (familyCounts[fam] ?? 0) + 1;
      }
    }
    final List<BallisticRecord> visibleRecords = _caliberFamilyTab == 'All'
        ? displayRecords
        : displayRecords.where((r) => _getMajorCaliber(r.caliber) == _caliberFamilyTab).toList();

    final isDesktop = !kIsWeb && (Platform.isWindows || Platform.isMacOS);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Compact Combined Header + Inline Workflow Switcher + Actions
        LayoutBuilder(
          builder: (context, constraints) {
            final isNarrow = constraints.maxWidth < 1020;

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
                  child: const Icon(Icons.fact_check_rounded, color: Colors.white, size: 17.0),
                ),
                const SizedBox(width: 10.0),
                Flexible(
                  child: Text(
                    isLotAcceptance
                        ? 'Lot Acceptance Logs'
                        : (widget.currentModule == 'Component Test'
                            ? 'Component Logs'
                            : 'Daily Inspection Logs'),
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
                  padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 2.5),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE0F2FE),
                    borderRadius: BorderRadius.circular(16.0),
                    border: Border.all(color: const Color(0xFFBAE6FD)),
                  ),
                  child: Text(
                    '${displayRecords.length} • ${_yearFilter == 'All' ? 'All' : _yearFilter}',
                    style: const TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF0369A1),
                    ),
                  ),
                ),
              ],
            );

            final Widget? workflowPill = isLotAcceptance
                ? Container(
                    padding: const EdgeInsets.all(3.0),
                    decoration: BoxDecoration(
                      color: const Color(0xFFE8EFF7),
                      borderRadius: BorderRadius.circular(10.0),
                      border: Border.all(color: const Color(0xFFD6E2F0)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        InkWell(
                          onTap: () => setState(() => _lotAcceptanceTab = 0),
                          borderRadius: BorderRadius.circular(7.0),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 150),
                            padding: const EdgeInsets.symmetric(horizontal: 11.0, vertical: 5.5),
                            decoration: BoxDecoration(
                              color: _lotAcceptanceTab == 0 ? Colors.white : Colors.transparent,
                              borderRadius: BorderRadius.circular(7.0),
                              boxShadow: _lotAcceptanceTab == 0
                                  ? const [BoxShadow(color: Color(0x140F172A), blurRadius: 5, offset: Offset(0, 1))]
                                  : null,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.pending_actions_rounded,
                                  size: 14.5,
                                  color: _lotAcceptanceTab == 0 ? const Color(0xFF0284C7) : const Color(0xFF64748B),
                                ),
                                const SizedBox(width: 5.0),
                                Text(
                                  'Under Process',
                                  style: TextStyle(
                                    color: _lotAcceptanceTab == 0 ? const Color(0xFF0F172A) : const Color(0xFF475569),
                                    fontWeight: _lotAcceptanceTab == 0 ? FontWeight.w800 : FontWeight.w600,
                                    fontSize: 12.0,
                                  ),
                                ),
                                const SizedBox(width: 5.0),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 6.0, vertical: 1.0),
                                  decoration: BoxDecoration(
                                    color: _lotAcceptanceTab == 0 ? const Color(0xFFE0F2FE) : const Color(0xFFDCE6F2),
                                    borderRadius: BorderRadius.circular(10.0),
                                  ),
                                  child: Text(
                                    '$underProcessLotsCount',
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w800,
                                      color: _lotAcceptanceTab == 0 ? const Color(0xFF0369A1) : const Color(0xFF475569),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 3.0),
                        InkWell(
                          onTap: () => setState(() => _lotAcceptanceTab = 1),
                          borderRadius: BorderRadius.circular(7.0),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 150),
                            padding: const EdgeInsets.symmetric(horizontal: 11.0, vertical: 5.5),
                            decoration: BoxDecoration(
                              color: _lotAcceptanceTab == 1 ? Colors.white : Colors.transparent,
                              borderRadius: BorderRadius.circular(7.0),
                              boxShadow: _lotAcceptanceTab == 1
                                  ? const [BoxShadow(color: Color(0x140F172A), blurRadius: 5, offset: Offset(0, 1))]
                                  : null,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.verified_rounded,
                                  size: 14.5,
                                  color: _lotAcceptanceTab == 1 ? const Color(0xFF059669) : const Color(0xFF64748B),
                                ),
                                const SizedBox(width: 5.0),
                                Text(
                                  'Completed Lots',
                                  style: TextStyle(
                                    color: _lotAcceptanceTab == 1 ? const Color(0xFF0F172A) : const Color(0xFF475569),
                                    fontWeight: _lotAcceptanceTab == 1 ? FontWeight.w800 : FontWeight.w600,
                                    fontSize: 12.0,
                                  ),
                                ),
                                const SizedBox(width: 5.0),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 6.0, vertical: 1.0),
                                  decoration: BoxDecoration(
                                    color: _lotAcceptanceTab == 1 ? const Color(0xFFECFDF5) : const Color(0xFFDCE6F2),
                                    borderRadius: BorderRadius.circular(10.0),
                                  ),
                                  child: Text(
                                    '$completedLotsCount',
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w800,
                                      color: _lotAcceptanceTab == 1 ? const Color(0xFF059669) : const Color(0xFF475569),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  )
                : null;

            final buttonsWrap = Wrap(
              spacing: 8.0,
              runSpacing: 6.0,
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (isDesktop && widget.isAdmin)
                  OutlinedButton.icon(
                    onPressed: widget.onOpenFolder,
                    icon: const Icon(Icons.folder_open, size: 14.5),
                    label: const Text('Folder', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                    style: OutlinedButton.styleFrom(
                      backgroundColor: Colors.white,
                      foregroundColor: const Color(0xFF0F172A),
                      side: const BorderSide(color: Color(0xFFCBD5E1)),
                      padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 6.0),
                      minimumSize: const Size(0, 32.0),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8.0)),
                    ),
                  ),
                ElevatedButton.icon(
                  onPressed: () => _showReportGenerationDialog(displayRecords),
                  icon: const Icon(Icons.picture_as_pdf, size: 14.5),
                  label: const Text('Generate Report', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF0EA5E9),
                    foregroundColor: Colors.white,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(horizontal: 11.0, vertical: 6.0),
                    minimumSize: const Size(0, 32.0),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8.0)),
                  ),
                ),
                ElevatedButton.icon(
                  onPressed: () => _copyCsvToClipboard(filtered),
                  icon: const Icon(Icons.copy_all, size: 14.5),
                  label: const Text('Copy CSV', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF0284C7),
                    foregroundColor: Colors.white,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(horizontal: 11.0, vertical: 6.0),
                    minimumSize: const Size(0, 32.0),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8.0)),
                  ),
                ),
                if (widget.currentModule == 'Daily Test' && widget.isAdmin && widget.onClearDailyTestLogs != null)
                  ElevatedButton.icon(
                    onPressed: widget.onClearDailyTestLogs,
                    icon: const Icon(Icons.delete_sweep, size: 14.5),
                    label: const Text('Clear Log', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFFEF4444),
                      foregroundColor: Colors.white,
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 6.0),
                      minimumSize: const Size(0, 32.0),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8.0)),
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
                      buttonsWrap,
                    ],
                  ),
                  if (workflowPill != null) ...[
                    const SizedBox(height: 8.0),
                    workflowPill,
                  ],
                ],
              );
            }

            return Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Flexible(child: titleGroup),
                if (workflowPill != null) ...[
                  const SizedBox(width: 12.0),
                  workflowPill,
                ],
                const SizedBox(width: 12.0),
                buttonsWrap,
              ],
            );
          },
        ),
        const SizedBox(height: 8.0),

        // Live Inspection Analytics Summary & Interactive Test-Type Breakdown
        InspectionAnalyticsPanel(
          records: displayRecords,
          testTypeScopeRecords: testTypeScopeRecords,
          isLotAcceptance: isLotAcceptance,
          underProcessLotsCount: underProcessLotsCount,
          completedLotsCount: completedLotsCount,
          activeTestNameFilter: _testNameFilter,
          isExpanded: _showAnalyticsPanel,
          onToggleExpanded: () => setState(() => _showAnalyticsPanel = !_showAnalyticsPanel),
          onSelectTestType: (selectedType) {
            setState(() {
              if (selectedType == 'All') {
                _testNameFilter = 'All';
              } else {
                final match = testNames.firstWhere(
                  (t) => t.toLowerCase() == selectedType.toLowerCase(),
                  orElse: () => 'All',
                );
                _testNameFilter = match;
              }
            });
          },
        ),
        const SizedBox(height: 8.0),

        // Filters card
        Builder(
          builder: (context) {
            final isSmallScreen = MediaQuery.of(context).size.width < 750;

            final searchField = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isLotAcceptance ? 'SEARCH LOT / INSPECTOR' : 'SEARCH LOT / HOPPER / INSPECTOR',
                  style: const TextStyle(color: Color(0xFF0284C7), fontSize: 10.5, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 6.0),
                TextField(
                  controller: _searchController,
                  style: const TextStyle(color: Color(0xFF0F172A), fontSize: 13.0),
                  decoration: InputDecoration(
                    hintText: isLotAcceptance ? 'Type to filter by lot, inspector, notes...' : 'Type to filter logs...',
                    hintStyle: const TextStyle(color: Color(0xFF64748B), fontSize: 13.0),
                    prefixIcon: const Icon(Icons.search, size: 16.0, color: Color(0xFF0284C7)),
                    prefixIconConstraints: const BoxConstraints(minWidth: 32.0, minHeight: 32.0),
                    isDense: true,
                    filled: true,
                    fillColor: const Color(0xFFF8FAFC),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8.0), borderSide: const BorderSide(color: Color(0xFFCBD5E1))),
                    enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8.0), borderSide: const BorderSide(color: Color(0xFFCBD5E1))),
                    focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8.0), borderSide: const BorderSide(color: Color(0xFF0284C7), width: 1.5)),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 7.0),
                  ),
                  onChanged: (val) => setState(() {}),
                ),
              ],
            );

            final yearField = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('YEAR', style: TextStyle(color: Color(0xFF0284C7), fontSize: 10.5, fontWeight: FontWeight.bold)),
                const SizedBox(height: 6.0),
                _buildDropdown(
                  value: _yearFilter,
                  items: availableYears,
                  onChanged: (v) => setState(() {
                    _yearFilter = v!;
                    _lotFilter = 'All';
                    _hopperFilter = 'All';
                  }),
                ),
              ],
            );

            final caliberField = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('CALIBER SPECIFICATION', style: TextStyle(color: Color(0xFF0284C7), fontSize: 10.5, fontWeight: FontWeight.bold)),
                const SizedBox(height: 6.0),
                _buildDropdown(
                  value: _caliberFilter,
                  items: caliberFilterItems,
                  onChanged: (v) => setState(() {
                    _caliberFilter = v!;
                    _lotFilter = 'All';
                    _hopperFilter = 'All';
                  }),
                ),
              ],
            );

            final testNameField = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('TEST NAME', style: TextStyle(color: Color(0xFF0284C7), fontSize: 10.5, fontWeight: FontWeight.bold)),
                const SizedBox(height: 6.0),
                _buildDropdown(
                  value: _testNameFilter,
                  items: ['All', ...testNames],
                  onChanged: (v) => setState(() => _testNameFilter = v!),
                ),
              ],
            );

            final lotField = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('LOT NUMBER', style: TextStyle(color: Color(0xFF0284C7), fontSize: 10.5, fontWeight: FontWeight.bold)),
                const SizedBox(height: 6.0),
                _buildDropdown(
                  value: _lotFilter,
                  items: availableLots,
                  onChanged: (v) => setState(() => _lotFilter = v!),
                ),
              ],
            );

            final hopperField = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('HOPPER NO.', style: TextStyle(color: Color(0xFF0284C7), fontSize: 10.5, fontWeight: FontWeight.bold)),
                const SizedBox(height: 6.0),
                _buildDropdown(
                  value: _hopperFilter,
                  items: availableHoppers,
                  onChanged: (v) => setState(() => _hopperFilter = v!),
                ),
              ],
            );

            final statusField = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('STATUS', style: TextStyle(color: Color(0xFF0284C7), fontSize: 10.5, fontWeight: FontWeight.bold)),
                const SizedBox(height: 6.0),
                _buildDropdown(
                  value: _statusFilter,
                  items: const ['All', 'Approved', 'Pending Review', 'Rejected', 'Retest', 'Approved with condition'],
                  onChanged: (v) => setState(() => _statusFilter = v!),
                ),
              ],
            );

            return Container(
              padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 8.0),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(11.0),
                border: Border.all(color: const Color(0xFFE2E8F0)),
                boxShadow: const [
                  BoxShadow(color: Color(0x060F172A), blurRadius: 6, offset: Offset(0, 2)),
                ],
              ),
              child: isSmallScreen
                  ? Column(
                      children: [
                        searchField,
                        const SizedBox(height: 10.0),
                        Row(
                          children: [
                            Expanded(child: yearField),
                            const SizedBox(width: 10.0),
                            Expanded(child: caliberField),
                          ],
                        ),
                        const SizedBox(height: 10.0),
                        Row(
                          children: [
                            Expanded(child: isLotAcceptance ? lotField : hopperField),
                            const SizedBox(width: 10.0),
                            Expanded(child: testNameField),
                          ],
                        ),
                        const SizedBox(height: 10.0),
                        Row(
                          children: [
                            Expanded(child: statusField),
                          ],
                        ),
                      ],
                    )
                  : Column(
                      children: [
                        Row(
                          children: [
                            Expanded(flex: 2, child: searchField),
                            const SizedBox(width: 12.0),
                            Expanded(flex: 1, child: yearField),
                            const SizedBox(width: 12.0),
                            Expanded(flex: 1, child: caliberField),
                            const SizedBox(width: 12.0),
                            if (isLotAcceptance)
                              Expanded(flex: 1, child: lotField)
                            else
                              Expanded(flex: 1, child: hopperField),
                            const SizedBox(width: 12.0),
                            Expanded(flex: 1, child: testNameField),
                            const SizedBox(width: 12.0),
                            Expanded(flex: 1, child: statusField),
                          ],
                        ),
                      ],
                    ),
            );
          },
        ),
        const SizedBox(height: 10.0),

        // Logs table card (Full width with integrated Quick Caliber Tabs bar)
        Expanded(
          child: Container(
            width: double.infinity,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14.0),
              border: Border.all(color: const Color(0xFFE2E8F0)),
              boxShadow: const [
                BoxShadow(color: Color(0x080F172A), blurRadius: 12, offset: Offset(0, 3)),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Quick Caliber Family Tabs Strip (1-click switching)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 6.0),
                  decoration: const BoxDecoration(
                    color: Color(0xFFF8FAFC),
                    border: Border(bottom: BorderSide(color: Color(0xFFE2E8F0))),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: ['All', ..._majorCalibers].map((fam) {
                              final count = familyCounts[fam] ?? 0;
                              final isActive = _caliberFamilyTab == fam;
                              if (fam != 'All' && count == 0 && !isActive) {
                                return const SizedBox.shrink();
                              }
                              return Padding(
                                padding: const EdgeInsets.only(right: 6.0),
                                child: InkWell(
                                  onTap: () => setState(() => _caliberFamilyTab = fam),
                                  borderRadius: BorderRadius.circular(7.0),
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 140),
                                    padding: const EdgeInsets.symmetric(horizontal: 9.0, vertical: 4.0),
                                    decoration: BoxDecoration(
                                      color: isActive ? const Color(0xFF0284C7) : Colors.white,
                                      borderRadius: BorderRadius.circular(7.0),
                                      border: Border.all(
                                        color: isActive ? const Color(0xFF0284C7) : const Color(0xFFCBD5E1),
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          fam == 'All' ? 'All Calibers' : fam,
                                          style: TextStyle(
                                            fontSize: 11.0,
                                            fontWeight: FontWeight.w700,
                                            color: isActive ? Colors.white : const Color(0xFF334155),
                                          ),
                                        ),
                                        const SizedBox(width: 5.0),
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 5.0, vertical: 0.5),
                                          decoration: BoxDecoration(
                                            color: isActive
                                                ? Colors.white.withValues(alpha: 0.22)
                                                : const Color(0xFFF1F5F9),
                                            borderRadius: BorderRadius.circular(8.0),
                                          ),
                                          child: Text(
                                            '$count',
                                            style: TextStyle(
                                              fontSize: 10.0,
                                              fontWeight: FontWeight.w800,
                                              color: isActive ? Colors.white : const Color(0xFF475569),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8.0),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 3.0),
                        decoration: BoxDecoration(
                          color: const Color(0xFFE0F2FE),
                          borderRadius: BorderRadius.circular(10.0),
                        ),
                        child: Text(
                          '${visibleRecords.length} ${visibleRecords.length == 1 ? "log" : "logs"}',
                          style: const TextStyle(
                            fontSize: 10.0,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFF0369A1),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: visibleRecords.isEmpty
                      ? const Center(
                          child: Text(
                            'No inspection logs match the active filters.',
                            style: TextStyle(color: Color(0xFF475569), fontSize: 13.5),
                          ),
                        )
                      : LayoutBuilder(
                          builder: (context, constraints) {
                            final availableWidth = constraints.maxWidth;
                            if (isLotAcceptance && _lotAcceptanceTab == 1) {
                              return _buildCompletedLotsCaliberGroupedView(visibleRecords);
                            }
                            if (availableWidth < 768.0) {
                              return Scrollbar(
                                controller: _horizontalScrollController,
                                thumbVisibility: true,
                                child: SingleChildScrollView(
                                  controller: _horizontalScrollController,
                                  scrollDirection: Axis.horizontal,
                                  child: SizedBox(
                                    width: 768.0,
                                    child: _buildInspectionLogTable(visibleRecords),
                                  ),
                                ),
                              );
                            }
                            return _buildInspectionLogTable(visibleRecords);
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  static const int _flexTime = 8;
  static const int _flexInspector = 9;
  static const int _flexTestName = 11;
  static const int _flexCaliber = 9;
  static const int _flexLot = 9;
  static const int _flexStatus = 9;
  static const int _flexSample = 6;
  static const int _flexResults = 19;
  static const int _flexRemarks = 8;
  static const int _flexActions = 12;

  Widget _buildLotGroupBanner(String caliber, String lotNo) {
    final lotRecords = widget.records.where((rec) {
      return rec.caliber.trim().toLowerCase() == caliber.toLowerCase() &&
             rec.lotNo.trim().toLowerCase() == lotNo.toLowerCase();
    }).toList();

    final reqTests = _getRequiredTestsForCaliber(caliber);
    final performedTests = <String>[];
    final missingTests = <String>[];

    for (final test in reqTests) {
      final testLower = test.toLowerCase();
      final matched = lotRecords.any((rec) {
        final t = rec.testName.toLowerCase();
        if (testLower.contains('waterproof') && t.contains('waterproof')) return true;
        if (testLower.contains('extraction') && t.contains('extraction')) return true;
        if (testLower.contains('accuracy') && t.contains('accuracy')) return true;
        if ((testLower.contains('epvat') || testLower.contains('pressure') || testLower.contains('velocity')) &&
            (t.contains('epvat') || t.contains('propellant'))) return true;
        if (testLower.contains('function') && t.contains('function')) return true;
        if ((testLower.contains('residual') || testLower.contains('stress')) &&
            (t.contains('residual') || t.contains('stress'))) return true;
        if (testLower.contains('primer') && t.contains('primer')) return true;
        if (testLower.contains('terminal') && t.contains('terminal')) return true;
        return t.contains(testLower) || testLower.contains(t);
      });
      if (matched) {
        performedTests.add(test);
      } else {
        missingTests.add(test);
      }
    }

    final bool isCompleted = _isLotCompleted(caliber, lotNo);
    final bool allTestsDone = missingTests.isEmpty && reqTests.isNotEmpty;

    return Container(
      margin: const EdgeInsets.only(top: 10.0, bottom: 4.0, left: 4.0, right: 4.0),
      padding: const EdgeInsets.symmetric(horizontal: 14.0, vertical: 8.0),
      decoration: BoxDecoration(
        color: isCompleted ? const Color(0xFFF0FDF4) : const Color(0xFFF0F9FF),
        borderRadius: BorderRadius.circular(8.0),
        border: Border.all(
          color: isCompleted ? const Color(0xFF86EFAC) : const Color(0xFFBAE6FD),
          width: 1.5,
        ),
        boxShadow: const [
          BoxShadow(color: Color(0x0A000000), blurRadius: 4, offset: Offset(0, 1)),
        ],
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isNarrow = constraints.maxWidth < 750;

          final lotInfo = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                isCompleted ? Icons.verified_rounded : (allTestsDone ? Icons.task_alt_rounded : Icons.pending_actions_rounded),
                size: 20.0,
                color: isCompleted ? const Color(0xFF10B981) : (allTestsDone ? const Color(0xFF0284C7) : const Color(0xFFF59E0B)),
              ),
              const SizedBox(width: 8.0),
              Text(
                'LOT: $lotNo',
                style: const TextStyle(
                  fontFamily: 'JetBrainsMono',
                  fontSize: 13.5,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF0F172A),
                ),
              ),
              const SizedBox(width: 8.0),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 2.0),
                decoration: BoxDecoration(
                  color: const Color(0xFFE2E8F0),
                  borderRadius: BorderRadius.circular(4.0),
                ),
                child: Text(
                  caliber,
                  style: const TextStyle(
                    fontSize: 11.0,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF334155),
                  ),
                ),
              ),
              const SizedBox(width: 8.0),
              Tooltip(
                message: missingTests.isNotEmpty
                    ? 'Missing tests: ${missingTests.join(", ")}'
                    : 'All required tests completed (${performedTests.length}/${reqTests.length})',
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 2.5),
                  decoration: BoxDecoration(
                    color: isCompleted
                        ? const Color(0xFFD1FAE5)
                        : (allTestsDone ? const Color(0xFFE0F2FE) : const Color(0xFFFEF3C7)),
                    borderRadius: BorderRadius.circular(4.0),
                    border: Border.all(
                      color: isCompleted
                          ? const Color(0xFF10B981)
                          : (allTestsDone ? const Color(0xFF0284C7) : const Color(0xFFF59E0B)),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        isCompleted
                            ? '✓ Certified (${performedTests.length}/${reqTests.length} Tests)'
                            : (allTestsDone
                                ? '✓ All ${reqTests.length} Tests Completed — Ready for Review'
                                : '${performedTests.length}/${reqTests.length} Tests Logged (${missingTests.length} Pending)'),
                        style: TextStyle(
                          fontSize: 11.0,
                          fontWeight: FontWeight.bold,
                          color: isCompleted
                              ? const Color(0xFF065F46)
                              : (allTestsDone ? const Color(0xFF0369A1) : const Color(0xFF92400E)),
                        ),
                      ),
                      if (!isCompleted && missingTests.isNotEmpty) ...[
                        const SizedBox(width: 4.0),
                        const Icon(Icons.info_outline, size: 12.0, color: Color(0xFF92400E)),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          );

          final actions = Wrap(
            spacing: 8.0,
            runSpacing: 6.0,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.end,
            children: [
              if (!isCompleted) ...[
                // IN LOTS UNDER PROCESS: Only Mark Completed button (no dossier or certificate)
                Tooltip(
                  message: _isOperator
                      ? 'Operators cannot mark lots completed. Only Ballistic Technicians can certify completed lots.'
                      : (missingTests.isNotEmpty && !_isAdmin
                          ? 'Cannot mark completed: Tests are missing (${missingTests.join(", ")}). Only Admin can override.'
                          : (missingTests.isNotEmpty
                              ? 'Admin Override: Missing tests (${missingTests.join(", ")})'
                              : 'All ${reqTests.length} tests completed. Click to certify lot.')),
                  child: ElevatedButton.icon(
                    onPressed: (_isOperator || (missingTests.isNotEmpty && !_isAdmin))
                        ? null
                        : () => _markLotCompleted(caliber, lotNo),
                    icon: Icon(missingTests.isNotEmpty ? Icons.warning_amber_rounded : Icons.check_circle_outline, size: 14.0),
                    label: Text(
                      missingTests.isNotEmpty && _isAdmin ? 'Admin Override Complete' : 'Mark Completed',
                      style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: missingTests.isNotEmpty ? const Color(0xFFF59E0B) : const Color(0xFF10B981),
                      foregroundColor: Colors.white,
                      disabledBackgroundColor: const Color(0xFF94A3B8),
                      disabledForegroundColor: Colors.white70,
                      padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 6.0),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6.0)),
                    ),
                  ),
                ),
              ],
              if (isCompleted) ...[
                // IN COMPLETED LOTS: Only Technician or Admin can generate final certificate or dossier
                Tooltip(
                  message: _isOperator
                      ? 'Only Ballistic Technicians or Admins can generate final lot acceptance certificates.'
                      : 'Generate 1-Page Official Final Lot Acceptance Certificate (PDF)',
                  child: ElevatedButton.icon(
                    onPressed: _isOperator ? null : () => _generateCertificateDirect(caliber, lotNo, isPdf: true),
                    icon: const Icon(Icons.verified_outlined, size: 14.0),
                    label: const Text('Certificate (PDF)', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF0284C7),
                      foregroundColor: Colors.white,
                      disabledBackgroundColor: const Color(0xFF94A3B8),
                      disabledForegroundColor: Colors.white70,
                      padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 6.0),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6.0)),
                    ),
                  ),
                ),
                Tooltip(
                  message: _isOperator
                      ? 'Only Ballistic Technicians or Admins can generate final lot acceptance certificates.'
                      : 'Generate 1-Page Official Final Lot Acceptance Certificate (Word)',
                  child: ElevatedButton.icon(
                    onPressed: _isOperator ? null : () => _generateCertificateDirect(caliber, lotNo, isPdf: false),
                    icon: const Icon(Icons.description_outlined, size: 14.0),
                    label: const Text('Certificate (Word)', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF0EA5E9),
                      foregroundColor: Colors.white,
                      disabledBackgroundColor: const Color(0xFF94A3B8),
                      disabledForegroundColor: Colors.white70,
                      padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 6.0),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6.0)),
                    ),
                  ),
                ),
                Tooltip(
                  message: _isOperator
                      ? 'Only Ballistic Technicians or Admins can generate complete dossiers.'
                      : 'Generate Complete Lot Dossier (Certificate + All Test Reports in sequence) in PDF',
                  child: ElevatedButton.icon(
                    onPressed: _isOperator ? null : () => _generateDossierDirect(caliber, lotNo, isPdf: true),
                    icon: const Icon(Icons.collections_bookmark_outlined, size: 14.0),
                    label: const Text('Dossier (PDF)', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF9333EA),
                      foregroundColor: Colors.white,
                      disabledBackgroundColor: const Color(0xFF94A3B8),
                      disabledForegroundColor: Colors.white70,
                      padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 6.0),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6.0)),
                    ),
                  ),
                ),
                Tooltip(
                  message: _isOperator
                      ? 'Only Ballistic Technicians or Admins can generate complete dossiers.'
                      : 'Generate Complete Lot Dossier (Certificate + All Test Reports in sequence) in Word',
                  child: ElevatedButton.icon(
                    onPressed: _isOperator ? null : () => _generateDossierDirect(caliber, lotNo, isPdf: false),
                    icon: const Icon(Icons.auto_stories_outlined, size: 14.0),
                    label: const Text('Dossier (Word)', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF7C3AED),
                      foregroundColor: Colors.white,
                      disabledBackgroundColor: const Color(0xFF94A3B8),
                      disabledForegroundColor: Colors.white70,
                      padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 6.0),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6.0)),
                    ),
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: () => _reopenLot(caliber, lotNo),
                  icon: const Icon(Icons.restart_alt_rounded, size: 14.0, color: Color(0xFFF59E0B)),
                  label: const Text('Reopen Lot', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold, color: Color(0xFFF59E0B))),
                  style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: Color(0xFFF59E0B)),
                    padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 6.0),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6.0)),
                  ),
                ),
              ],
            ],
          );

          if (isNarrow) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                lotInfo,
                const SizedBox(height: 8.0),
                actions,
              ],
            );
          }

          return Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(child: lotInfo),
              const SizedBox(width: 12.0),
              actions,
            ],
          );
        },
      ),
    );
  }

  Widget _buildLotTestRecordsTable(List<BallisticRecord> lotRecords) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: 38.0,
          decoration: const BoxDecoration(
            color: Color(0xFFF1F6FB),
            borderRadius: BorderRadius.vertical(top: Radius.circular(8.0)),
            border: Border(bottom: BorderSide(color: Color(0xFFCBD5E1), width: 1.0)),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 14.0),
          child: Row(
            children: [
              _buildHeaderCell('TIME', flex: _flexTime),
              _buildHeaderCell('INSPECTOR', flex: _flexInspector),
              _buildHeaderCell('TEST NAME', flex: _flexTestName),
              _buildHeaderCell('CALIBER', flex: _flexCaliber),
              _buildHeaderCell('LOT NO.', flex: _flexLot),
              _buildHeaderCell('STATUS', flex: _flexStatus),
              _buildHeaderCell('QTY', flex: _flexSample),
              _buildHeaderCell('RESULTS', flex: _flexResults),
              _buildHeaderCell('REMARKS', flex: _flexRemarks),
              _buildHeaderCell('ACTIONS', flex: _flexActions, align: TextAlign.end),
            ],
          ),
        ),
        ...lotRecords.asMap().entries.map((entry) => _buildTableRow(entry.value, entry.key)),
      ],
    );
  }

  Widget _buildCompletedLotsCaliberGroupedView(List<BallisticRecord> records) {
    if (records.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: 40.0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.inventory_2_outlined, size: 48, color: Color(0xFF94A3B8)),
              SizedBox(height: 12),
              Text(
                'No completed lots found for the selected filter.',
                style: TextStyle(color: Color(0xFF64748B), fontSize: 14.5, fontWeight: FontWeight.w500),
              ),
            ],
          ),
        ),
      );
    }

    // Group records into the three major caliber specifications (5.56, 7.62, 9mm)
    final Map<String, List<BallisticRecord>> caliberGroups = {};
    for (final majorCal in _majorCalibers) {
      final matching = records.where((r) => _getMajorCaliber(r.caliber) == majorCal).toList();
      if (matching.isNotEmpty) {
        caliberGroups[majorCal] = matching;
      }
    }
    for (final r in records) {
      final majorCal = _getMajorCaliber(r.caliber);
      if (!_majorCalibers.contains(majorCal)) {
        caliberGroups.putIfAbsent(majorCal, () => []).add(r);
      }
    }

    return Scrollbar(
      controller: _verticalScrollController,
      thumbVisibility: true,
      trackVisibility: true,
      child: ListView(
        controller: _verticalScrollController,
        padding: const EdgeInsets.symmetric(vertical: 10.0, horizontal: 8.0),
        children: caliberGroups.entries.map((entry) {
          final cal = entry.key;
          final calRecords = entry.value;
          final isExpanded = _expandedCalibers.contains(cal);

          // Group by exact specification (e.g. 5.56x45 SS109, 5.56x45 .223 55 grains, 5.56x45 .223 69 grains)
          final Map<String, List<BallisticRecord>> specMap = {};
          for (final r in calRecords) {
            final spec = r.caliber.trim().isNotEmpty ? r.caliber.trim() : cal;
            specMap.putIfAbsent(spec, () => []).add(r);
          }

          final sortedSpecs = specMap.keys.toList()..sort();
          final int totalLotsCount = specMap.values.fold<int>(
            0,
            (sum, list) => sum + list.map((r) => r.lotNo.trim()).toSet().length,
          );

          return Container(
            margin: const EdgeInsets.only(bottom: 12.0),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(10.0),
              border: Border.all(color: isExpanded ? const Color(0xFF0284C7) : const Color(0xFFCBD5E1), width: isExpanded ? 1.5 : 1.0),
              boxShadow: const [
                BoxShadow(color: Color(0x08000000), blurRadius: 4, offset: Offset(0, 2)),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Caliber Accordion Header (Collapsed by default)
                InkWell(
                  borderRadius: BorderRadius.circular(9.0),
                  onTap: () {
                    setState(() {
                      if (isExpanded) {
                        _expandedCalibers.remove(cal);
                      } else {
                        _expandedCalibers.add(cal);
                      }
                    });
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 12.0),
                    decoration: BoxDecoration(
                      color: isExpanded ? const Color(0xFFF0F9FF) : const Color(0xFFF8FAFC),
                      borderRadius: isExpanded ? const BorderRadius.vertical(top: Radius.circular(9.0)) : BorderRadius.circular(9.0),
                    ),
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(8.0),
                          decoration: BoxDecoration(
                            color: const Color(0xFF0284C7).withOpacity(0.12),
                            borderRadius: BorderRadius.circular(8.0),
                          ),
                          child: const Icon(Icons.military_tech_rounded, color: Color(0xFF0284C7), size: 20),
                        ),
                        const SizedBox(width: 12.0),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                cal,
                                style: const TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.bold,
                                  color: Color(0xFF0F172A),
                                  letterSpacing: 0.2,
                                ),
                              ),
                              const SizedBox(height: 2.0),
                              Text(
                                '$totalLotsCount Completed Lot${totalLotsCount == 1 ? '' : 's'} across ${specMap.length} Specification${specMap.length == 1 ? '' : 's'} • ${calRecords.length} Total Tests',
                                style: const TextStyle(fontSize: 12.0, color: Color(0xFF64748B), fontWeight: FontWeight.w500),
                              ),
                            ],
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 4.0),
                          decoration: BoxDecoration(
                            color: const Color(0xFF10B981).withOpacity(0.15),
                            borderRadius: BorderRadius.circular(12.0),
                            border: Border.all(color: const Color(0xFF10B981).withOpacity(0.3)),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.check_circle_rounded, size: 13.0, color: Color(0xFF10B981)),
                              const SizedBox(width: 5.0),
                              Text(
                                '$totalLotsCount Certified',
                                style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold, color: Color(0xFF065F46)),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 10.0),
                        Icon(
                          isExpanded ? Icons.keyboard_arrow_up_rounded : Icons.keyboard_arrow_down_rounded,
                          color: const Color(0xFF64748B),
                          size: 24,
                        ),
                      ],
                    ),
                  ),
                ),

                // Expanded Section: Displays each specification separately, then lots in ascending order
                if (isExpanded) ...[
                  const Divider(height: 1, color: Color(0xFFE2E8F0)),
                  Padding(
                    padding: const EdgeInsets.all(10.0),
                    child: Column(
                      children: sortedSpecs.map((spec) {
                        final specRecords = specMap[spec]!;
                        final Map<String, List<BallisticRecord>> lotMap = {};
                        for (final r in specRecords) {
                          lotMap.putIfAbsent(r.lotNo.trim(), () => []).add(r);
                        }
                        // Sort lot numbers ascending (Lot 001, 002, 003...) per Requirement 9
                        final sortedLotEntries = lotMap.entries.toList()
                          ..sort((a, b) => _compareLotNumbersAscending(a.key, b.key));

                        return Container(
                          margin: const EdgeInsets.only(bottom: 14.0),
                          padding: const EdgeInsets.all(8.0),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF8FAFC),
                            borderRadius: BorderRadius.circular(8.0),
                            border: Border.all(color: const Color(0xFFE2E8F0)),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              // Specification Sub-Banner
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 8.0),
                                margin: const EdgeInsets.only(bottom: 8.0),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF0284C7).withOpacity(0.08),
                                  borderRadius: BorderRadius.circular(6.0),
                                  border: Border.all(color: const Color(0xFF0284C7).withOpacity(0.2)),
                                ),
                                child: Row(
                                  children: [
                                    const Icon(Icons.label_important_outline, size: 16.0, color: Color(0xFF0284C7)),
                                    const SizedBox(width: 8.0),
                                    Text(
                                      'Specification: $spec',
                                      style: const TextStyle(fontSize: 13.0, fontWeight: FontWeight.bold, color: Color(0xFF0F172A)),
                                    ),
                                    const Spacer(),
                                    Text(
                                      '${sortedLotEntries.length} Lot${sortedLotEntries.length == 1 ? '' : 's'}',
                                      style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: Color(0xFF0284C7)),
                                    ),
                                  ],
                                ),
                              ),
                              ...sortedLotEntries.map((lotEntry) {
                                final lotNo = lotEntry.key;
                                final lotRecords = lotEntry.value;
                                return Container(
                                  margin: const EdgeInsets.only(bottom: 10.0),
                                  decoration: BoxDecoration(
                                    color: Colors.white,
                                    borderRadius: BorderRadius.circular(8.0),
                                    border: Border.all(color: const Color(0xFFCBD5E1)),
                                  ),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    children: [
                                      _buildLotGroupBanner(spec, lotNo),
                                      Padding(
                                        padding: const EdgeInsets.all(6.0),
                                        child: LayoutBuilder(
                                          builder: (ctx, constraints) {
                                            if (constraints.maxWidth < 768.0) {
                                              return SingleChildScrollView(
                                                scrollDirection: Axis.horizontal,
                                                child: SizedBox(
                                                  width: 768.0,
                                                  child: _buildLotTestRecordsTable(lotRecords),
                                                ),
                                              );
                                            }
                                            return _buildLotTestRecordsTable(lotRecords);
                                          },
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              }).toList(),
                            ],
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                ],
              ],
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildInspectionLogTable(List<BallisticRecord> displayRecords) {
    return Column(
      children: [
        // Pinned Header
        Container(
          height: 38.0,
          decoration: const BoxDecoration(
            color: Color(0xFFF1F5F9),
            border: Border(bottom: BorderSide(color: Color(0xFFCBD5E1), width: 1.0)),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 14.0),
          child: Row(
            children: [
              _buildHeaderCell('TIME', flex: _flexTime),
              _buildHeaderCell('INSPECTOR', flex: _flexInspector),
              _buildHeaderCell('TEST NAME', flex: _flexTestName),
              _buildHeaderCell('CALIBER', flex: _flexCaliber),
              _buildHeaderCell(
                widget.currentModule == 'Daily Test'
                    ? 'HOPPER NO.'
                    : (widget.currentModule == 'Component Test' ? 'COMPONENT LOT' : 'LOT NO.'),
                flex: _flexLot,
              ),
              _buildHeaderCell('STATUS', flex: _flexStatus),
              _buildHeaderCell('QTY', flex: _flexSample),
              _buildHeaderCell('RESULTS', flex: _flexResults),
              _buildHeaderCell('REMARKS', flex: _flexRemarks),
              _buildHeaderCell('ACTIONS', flex: _flexActions, align: TextAlign.end),
            ],
          ),
        ),
        // Scrollable Log Rows
        Expanded(
          child: Scrollbar(
            controller: _verticalScrollController,
            thumbVisibility: true,
            trackVisibility: true,
            child: ListView.builder(
              controller: _verticalScrollController,
              itemCount: displayRecords.length,
              itemBuilder: (context, index) {
                final r = displayRecords[index];
                final rowWidget = _buildTableRow(r, index);

                // For Lot Acceptance Test, group visually by Lot Number (Instruction 3)
                if (widget.currentModule == 'Lot Acceptance Test') {
                  final String currLot = r.lotNo.trim();
                  final String currCal = r.caliber.trim();
                  final String currLotKey = '$currCal|$currLot';
                  bool showLotBanner = false;
                  if (index == 0) {
                    showLotBanner = true;
                  } else {
                    final prev = displayRecords[index - 1];
                    final String prevLotKey = '${prev.caliber.trim()}|${prev.lotNo.trim()}';
                    if (currLotKey != prevLotKey) {
                      showLotBanner = true;
                    }
                  }

                  if (showLotBanner) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _buildLotGroupBanner(currCal, currLot),
                        rowWidget,
                      ],
                    );
                  }
                  return rowWidget;
                }

                final String currDateKey = _getRecordNormalizedDate(r);
                bool showDateDivider = false;
                if (index == 0) {
                  showDateDivider = true;
                } else {
                  final prev = displayRecords[index - 1];
                  final String prevDateKey = _getRecordNormalizedDate(prev);
                  if (currDateKey != prevDateKey) {
                    showDateDivider = true;
                  }
                }

                if (showDateDivider) {
                  final dayRecs = displayRecords.where((rec) => _getRecordNormalizedDate(rec) == currDateKey).toList();
                  final dayPassed = dayRecs.where((rec) => rec.status.toLowerCase().contains('approved')).length;
                  final dayPassPct = dayRecs.isNotEmpty ? ((dayPassed / dayRecs.length) * 100).round() : 100;

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Container(
                        decoration: BoxDecoration(
                          color: const Color(0xFFF1F5F9),
                          border: Border(
                            top: BorderSide(
                              color: index == 0 ? Colors.transparent : const Color(0xFF0284C7),
                              width: index == 0 ? 0.0 : 2.0,
                            ),
                            bottom: const BorderSide(color: Color(0xFFE2E8F0), width: 1.0),
                          ),
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 14.0, vertical: 5.5),
                        child: Row(
                          children: [
                            const Icon(Icons.calendar_today_rounded, size: 12.5, color: Color(0xFF0284C7)),
                            const SizedBox(width: 6.0),
                            Text(
                              _formatDisplayDate(currDateKey),
                              style: const TextStyle(
                                fontSize: 11.0,
                                fontWeight: FontWeight.w800,
                                color: Color(0xFF0F172A),
                                letterSpacing: 0.2,
                              ),
                            ),
                            const SizedBox(width: 8.0),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 1.5),
                              decoration: BoxDecoration(
                                color: const Color(0xFFE0F2FE),
                                borderRadius: BorderRadius.circular(10.0),
                              ),
                              child: Text(
                                '${dayRecs.length} ${dayRecs.length == 1 ? "test" : "tests"}',
                                style: const TextStyle(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w800,
                                  color: Color(0xFF0369A1),
                                ),
                              ),
                            ),
                            const SizedBox(width: 6.0),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 1.5),
                              decoration: BoxDecoration(
                                color: dayPassPct >= 90
                                    ? const Color(0xFFECFDF5)
                                    : (dayPassPct >= 75 ? const Color(0xFFFFFBEB) : const Color(0xFFFEF2F2)),
                                borderRadius: BorderRadius.circular(10.0),
                              ),
                              child: Text(
                                '$dayPassPct% pass',
                                style: TextStyle(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w800,
                                  color: dayPassPct >= 90
                                      ? const Color(0xFF059669)
                                      : (dayPassPct >= 75 ? const Color(0xFFD97706) : const Color(0xFFDC2626)),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      rowWidget,
                    ],
                  );
                }
                return rowWidget;
              },
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildHeaderCell(String label, {required int flex, TextAlign align = TextAlign.start}) {
    return Expanded(
      flex: flex,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4.0),
        child: Text(
          label,
          textAlign: align,
          style: const TextStyle(
            color: Color(0xFF475569),
            fontSize: 10.0,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.4,
          ),
        ),
      ),
    );
  }

  Widget _buildActionIcon({
    required IconData icon,
    required Color color,
    required String tooltip,
    required VoidCallback onPressed,
  }) {
    return Tooltip(
      message: tooltip,
      preferBelow: false,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(4.0),
          hoverColor: color.withOpacity(0.12),
          child: Padding(
            padding: const EdgeInsets.all(3.0),
            child: Icon(icon, color: color, size: 16.0),
          ),
        ),
      ),
    );
  }

  Widget _buildTableRow(BallisticRecord r, int index) {
    final st = r.status.toLowerCase();
    final Color statusStripeColor;
    if (st.contains('condition')) {
      statusStripeColor = const Color(0xFF0284C7);
    } else if (st.contains('approved')) {
      statusStripeColor = const Color(0xFF10B981);
    } else if (st.contains('reject') || st.contains('fail')) {
      statusStripeColor = const Color(0xFFEF4444);
    } else if (st.contains('retest') || st.contains('pending')) {
      statusStripeColor = const Color(0xFFF59E0B);
    } else {
      statusStripeColor = const Color(0xFFCBD5E1);
    }
    final Color rowBg = (st.contains('reject') || st.contains('fail'))
        ? const Color(0xFFFEF2F2).withValues(alpha: 0.55)
        : (index.isEven ? Colors.white : const Color(0xFFFAFCFF));
    final Color testAccent = TestTypeVisuals.colorFor(r.testName);

    final performedDt = _parseRecordUserTime(r);
    String datePart = '';
    String timePart = '';
    if (performedDt.year > 1970) {
      datePart = DateFormat('yyyy-MM-dd').format(performedDt);
      timePart = DateFormat('hh:mm:ss a').format(performedDt);
    } else {
      final src = r.testTime.trim().isNotEmpty ? r.testTime.trim() : r.timestamp.trim();
      if (src.contains(' ')) {
        final parts = src.split(' ');
        datePart = parts[0];
        timePart = parts.sublist(1).join(' ');
      } else {
        datePart = src;
        timePart = src;
      }
    }
    if (timePart.isEmpty) timePart = datePart;

    final String lotPrimary;
    final String lotSecondary;
    if (widget.currentModule == 'Daily Test') {
      lotPrimary = r.lotNo;
      lotSecondary = '';
    } else if (widget.currentModule == 'Component Test') {
      lotPrimary = r.primerLot.isNotEmpty ? r.primerLot : (r.propellantLot.isNotEmpty ? r.propellantLot : r.lotNo);
      lotSecondary = '';
    } else if (widget.currentModule == 'Lot Acceptance Test') {
      lotPrimary = r.lotNo;
      lotSecondary = r.boxNo.isNotEmpty ? 'Box: ${r.boxNo}' : '';
    } else {
      lotPrimary = r.lotNo;
      if (r.hopperNo.isNotEmpty || r.boxNo.isNotEmpty) {
        lotSecondary = 'H:${r.hopperNo.isNotEmpty ? r.hopperNo : "-"} B:${r.boxNo.isNotEmpty ? r.boxNo : "-"}';
      } else {
        lotSecondary = '';
      }
    }

    final cleanNotes = ReportGenerator.cleanRemarks(r.notes);
    final hasNotes = cleanNotes.isNotEmpty;
    Widget remarksWidget = Text(
      hasNotes ? cleanNotes : '-',
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 10.5,
        color: hasNotes ? const Color(0xFF334155) : const Color(0xFF94A3B8),
      ),
    );
    if (hasNotes) {
      remarksWidget = Tooltip(
        message: cleanNotes,
        preferBelow: false,
        child: remarksWidget,
      );
    }

    return Container(
      constraints: const BoxConstraints(minHeight: 50.0),
      decoration: BoxDecoration(
        color: rowBg,
        border: Border(
          left: BorderSide(color: statusStripeColor, width: 3.5),
          bottom: const BorderSide(color: Color(0xFFE2E8F0), width: 0.8),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(10.5, 6.5, 14.0, 6.5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          // 1. TIME
          Expanded(
            flex: _flexTime,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    timePart,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontFamily: 'JetBrainsMono',
                      fontSize: 11.0,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFF0F172A),
                    ),
                  ),
                  if (datePart.isNotEmpty && datePart != timePart)
                    Text(
                      datePart,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontFamily: 'JetBrainsMono',
                        fontSize: 9.0,
                        color: Color(0xFF64748B),
                      ),
                    ),
                ],
              ),
            ),
          ),
          // 2. INSPECTOR
          Expanded(
            flex: _flexInspector,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    r.operators,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 11.0, color: Color(0xFF0F172A)),
                  ),
                  if (r.shift.isNotEmpty)
                    Text(
                      'Shift: ${r.shift}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 9.0, color: Color(0xFF64748B)),
                    ),
                ],
              ),
            ),
          ),
          // 3. TEST NAME (+ 2nd / 3rd Test repeat badge when applicable)
          Expanded(
            flex: _flexTestName,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4.0),
              child: Builder(
                builder: (_) {
                  final attempt = _getAttemptBadgeInfo(r);
                  final Color badgeColor = attempt.attemptNo == 2
                      ? const Color(0xFFD97706)
                      : (attempt.attemptNo == 3 ? const Color(0xFFEA580C) : const Color(0xFF7C3AED));
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7.0, vertical: 3.0),
                        decoration: BoxDecoration(
                          color: testAccent.withValues(alpha: 0.10),
                          borderRadius: BorderRadius.circular(6.0),
                          border: Border.all(color: testAccent.withValues(alpha: 0.30)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 6.0,
                              height: 6.0,
                              decoration: BoxDecoration(
                                color: testAccent,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 5.0),
                            Flexible(
                              child: Text(
                                r.testName,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: testAccent, fontSize: 10.0, fontWeight: FontWeight.w800),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (attempt.attemptNo > 1) ...[
                        const SizedBox(height: 3.0),
                        Tooltip(
                          message: attempt.reason.isNotEmpty
                              ? '${_formatOrdinalTest(attempt.attemptNo)} — Reason: ${attempt.reason}'
                              : '${_formatOrdinalTest(attempt.attemptNo)} for this lot/hopper',
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6.0, vertical: 1.5),
                            decoration: BoxDecoration(
                              color: badgeColor.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(5.0),
                              border: Border.all(color: badgeColor.withValues(alpha: 0.45)),
                            ),
                            child: Text(
                              attempt.reason.isNotEmpty
                                  ? '${_formatOrdinalTest(attempt.attemptNo)} · ${attempt.reason}'
                                  : _formatOrdinalTest(attempt.attemptNo),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: badgeColor, fontSize: 9.0, fontWeight: FontWeight.w800),
                            ),
                          ),
                        ),
                      ],
                    ],
                  );
                },
              ),
            ),
          ),
          // 4. CALIBER
          Expanded(
            flex: _flexCaliber,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4.0),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6.0, vertical: 3.0),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF1F6FB),
                    borderRadius: BorderRadius.circular(4.0),
                    border: Border.all(color: const Color(0xFFCBD5E1)),
                  ),
                  child: Text(
                    r.caliber,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Color(0xFF0F172A), fontFamily: 'JetBrainsMono', fontSize: 10.0, fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ),
          ),
          // 5. LOT NO
          Expanded(
            flex: _flexLot,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4.0),
              child: Tooltip(
                message: lotSecondary.isNotEmpty ? '$lotPrimary ($lotSecondary)' : lotPrimary,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      lotPrimary,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.0, color: Color(0xFF0F172A), fontWeight: FontWeight.w600),
                    ),
                    if (lotSecondary.isNotEmpty)
                      Text(
                        lotSecondary,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 9.0, color: Color(0xFF64748B)),
                      ),
                  ],
                ),
              ),
            ),
          ),
          // 6. STATUS
          Expanded(
            flex: _flexStatus,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4.0),
              child: Align(
                alignment: Alignment.centerLeft,
                child: _buildStatusBadge(r.status),
              ),
            ),
          ),
          // 7. QTY
          Expanded(
            flex: _flexSample,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4.0),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6.0, vertical: 3.0),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF1F6FB),
                    borderRadius: BorderRadius.circular(4.0),
                    border: Border.all(color: const Color(0xFFCBD5E1)),
                  ),
                  child: Text(
                    '${r.produced} rds',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontFamily: 'JetBrainsMono',
                      fontSize: 10.5,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFF0F172A),
                    ),
                  ),
                ),
              ),
            ),
          ),
          // 8. RESULTS
          Expanded(
            flex: _flexResults,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4.0),
              child: _buildResultCell(r),
            ),
          ),
          // 9. REMARKS
          Expanded(
            flex: _flexRemarks,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4.0),
              child: remarksWidget,
            ),
          ),
          // 10. ACTIONS (Clean 1-click View & PDF + Compact Overflow Menu)
          Expanded(
            flex: _flexActions,
            child: Padding(
              padding: const EdgeInsets.only(left: 2.0, right: 2.0),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                mainAxisSize: MainAxisSize.max,
                children: [
                  if (r.status.toLowerCase().contains('retest') || r.status.toLowerCase().contains('reject'))
                    _buildActionIcon(
                      icon: Icons.replay_circle_filled_rounded,
                      color: const Color(0xFFD97706),
                      tooltip: 'Perform Retest Inspection',
                      onPressed: () => _showRetestDialog(r),
                    ),
                  Tooltip(
                    message: 'Open Report',
                    child: InkWell(
                      onTap: () => _openRecordReportNoSave(r),
                      borderRadius: BorderRadius.circular(6.0),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 3.5),
                        decoration: BoxDecoration(
                          color: const Color(0xFFE0F2FE),
                          borderRadius: BorderRadius.circular(6.0),
                          border: Border.all(color: const Color(0xFFBAE6FD)),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.visibility_outlined, size: 13.0, color: Color(0xFF0369A1)),
                            SizedBox(width: 3.0),
                            Text(
                              'View',
                              style: TextStyle(fontSize: 10.0, fontWeight: FontWeight.w800, color: Color(0xFF0369A1)),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 3.0),
                  _buildActionIcon(
                    icon: Icons.picture_as_pdf_outlined,
                    color: const Color(0xFF0284C7),
                    tooltip: 'Generate Individual Report (PDF / Word)',
                    onPressed: () => _showReportGenerationDialog([r], singleRecord: r),
                  ),
                  PopupMenuButton<String>(
                    tooltip: 'More actions',
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 165),
                    icon: const Icon(Icons.more_vert_rounded, size: 17.0, color: Color(0xFF475569)),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10.0)),
                    onSelected: (action) {
                      switch (action) {
                        case 'ai':
                          _showAiAnalysisDialog(r);
                          break;
                        case 'attachment':
                          _showAttachmentDialog(r);
                          break;
                        case 'edit':
                          _showEditRecordDialog(r);
                          break;
                        case 'delete':
                          _confirmDelete(r);
                          break;
                      }
                    },
                    itemBuilder: (ctx) => [
                      const PopupMenuItem<String>(
                        value: 'ai',
                        height: 36,
                        child: Row(
                          children: [
                            Icon(Icons.auto_awesome, size: 15.0, color: Color(0xFF0284C7)),
                            SizedBox(width: 8.0),
                            Text('AI Analysis', style: TextStyle(fontSize: 12.0, fontWeight: FontWeight.w600)),
                          ],
                        ),
                      ),
                      if (r.attachmentBase64.isNotEmpty)
                        PopupMenuItem<String>(
                          value: 'attachment',
                          height: 36,
                          child: Row(
                            children: [
                              const Icon(Icons.attach_file, size: 15.0, color: Color(0xFF0284C7)),
                              const SizedBox(width: 8.0),
                              Flexible(
                                child: Text(
                                  'Attachment (${r.attachmentName})',
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 12.0, fontWeight: FontWeight.w600),
                                ),
                              ),
                            ],
                          ),
                        ),
                      if (widget.isAdmin || widget.canEditRecords)
                        const PopupMenuItem<String>(
                          value: 'edit',
                          height: 36,
                          child: Row(
                            children: [
                              Icon(Icons.edit_outlined, size: 15.0, color: Color(0xFF0284C7)),
                              SizedBox(width: 8.0),
                              Text('Edit Entry', style: TextStyle(fontSize: 12.0, fontWeight: FontWeight.w600)),
                            ],
                          ),
                        ),
                      if (widget.isAdmin || widget.canDeleteRecords)
                        const PopupMenuItem<String>(
                          value: 'delete',
                          height: 36,
                          child: Row(
                            children: [
                              Icon(Icons.delete_outline, size: 15.0, color: Color(0xFFDC2626)),
                              SizedBox(width: 8.0),
                              Text('Delete Entry', style: TextStyle(fontSize: 12.0, fontWeight: FontWeight.w600, color: Color(0xFFDC2626))),
                            ],
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDropdown({
    required String value,
    required List<String> items,
    required void Function(String?) onChanged,
  }) {
    return DropdownButtonFormField<String>(
      value: value,
      isExpanded: true,
      onChanged: onChanged,
      style: const TextStyle(color: Color(0xFF0F172A), fontSize: 13.0, fontWeight: FontWeight.w500),
      dropdownColor: Colors.white,
      decoration: InputDecoration(
        isDense: true,
        filled: true,
        fillColor: const Color(0xFFF8FAFC),
        contentPadding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 6.0),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(9.0),
          borderSide: const BorderSide(color: Color(0xFFCBD5E1)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(9.0),
          borderSide: const BorderSide(color: Color(0xFFCBD5E1)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(9.0),
          borderSide: const BorderSide(color: Color(0xFF0284C7), width: 1.5),
        ),
      ),
      items: items.map((String item) {
        return DropdownMenuItem<String>(
          value: item,
          child: Text(item, overflow: TextOverflow.ellipsis),
        );
      }).toList(),
    );
  }

  Widget _buildStatusBadge(String status) {
    Color bg = const Color(0xFF10B981).withOpacity(0.12);
    Color fg = const Color(0xFF10B981);
    Color border = const Color(0xFF10B981).withOpacity(0.25);

    final st = status.trim().toLowerCase();
    if (st.contains('condition')) {
      bg = const Color(0xFFE0F2FE);
      fg = const Color(0xFF0284C7);
      border = const Color(0xFF0284C7).withOpacity(0.4);
    } else if (st.contains('pending')) {
      bg = const Color(0xFFFEF3C7);
      fg = const Color(0xFFD97706);
      border = const Color(0xFFF59E0B).withOpacity(0.25);
    } else if (st.contains('reject') || st.contains('fail')) {
      bg = const Color(0xFFFEE2E2);
      fg = const Color(0xFFEF4444);
      border = const Color(0xFFEF4444).withOpacity(0.25);
    } else if (st.contains('retest')) {
      bg = const Color(0xFFFEF3C7);
      fg = const Color(0xFFD97706);
      border = const Color(0xFFF59E0B).withOpacity(0.25);
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6.0, vertical: 3.0),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10.0),
        border: Border.all(color: border),
      ),
      child: Text(
        status.toUpperCase(),
        textAlign: TextAlign.center,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: fg,
          fontSize: 8.5,
          fontWeight: FontWeight.bold,
          letterSpacing: 0.2,
        ),
      ),
    );
  }

  void _showAttachmentDialog(BallisticRecord record) {
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: const Color(0xFF0F172A),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12.0)),
        child: Container(
          width: math.min(550.0, MediaQuery.of(context).size.width * 0.94),
          padding: const EdgeInsets.all(20.0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.attach_file, color: Color(0xFF06B6D4), size: 20.0),
                      const SizedBox(width: 8.0),
                      Text(
                        record.attachmentName.isNotEmpty ? record.attachmentName : 'Test Attachment',
                        style: const TextStyle(color: Colors.white, fontSize: 16.0, fontWeight: FontWeight.bold),
                      ),
                    ],
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, color: Color(0xFF8E96A3), size: 18.0),
                    onPressed: () => Navigator.of(ctx).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 12.0),
              if (record.attachmentBase64.isNotEmpty) ...[
                ClipRRect(
                  borderRadius: BorderRadius.circular(8.0),
                  child: Container(
                    constraints: const BoxConstraints(maxHeight: 350.0),
                    width: double.infinity,
                    color: Colors.black.withOpacity(0.3),
                    child: record.attachmentBase64.startsWith('data:image/') || (!record.attachmentName.toLowerCase().endsWith('.pdf') && !record.attachmentName.toLowerCase().endsWith('.doc'))
                        ? Image.memory(
                            base64Decode(record.attachmentBase64.contains(',') ? record.attachmentBase64.split(',')[1] : record.attachmentBase64),
                            fit: BoxFit.contain,
                            errorBuilder: (_, __, ___) => const Padding(
                              padding: EdgeInsets.all(24.0),
                              child: Center(
                                child: Text('File attached (non-image format)', style: TextStyle(color: Color(0xFF8E96A3))),
                              ),
                            ),
                          )
                        : const Padding(
                            padding: EdgeInsets.all(32.0),
                            child: Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.description_outlined, size: 48.0, color: Color(0xFF06B6D4)),
                                  SizedBox(height: 8.0),
                                  Text('Document attached to test record', style: TextStyle(color: Colors.white, fontSize: 13.0)),
                                ],
                              ),
                            ),
                          ),
                  ),
                ),
              ],
              const SizedBox(height: 16.0),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Test: ${record.testName} | Lot: ${record.lotNo}',
                    style: const TextStyle(color: Color(0xFF8E96A3), fontSize: 11.5),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(ctx).pop(),
                    child: const Text('Close', style: TextStyle(color: Color(0xFF06B6D4))),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showReportGenerationDialog(List<BallisticRecord> initialRecords, {BallisticRecord? singleRecord}) {
    final bool isLotAcceptance = widget.currentModule == 'Lot Acceptance Test';
    String selectedReportCaliber = singleRecord != null
        ? singleRecord.caliber
        : (_caliberFilter != 'All'
            ? _caliberFilter
            : (isLotAcceptance ? (initialRecords.isNotEmpty ? initialRecords.first.caliber : (calibers.isNotEmpty ? calibers.first : '7.62x51 M80')) : 'All'));
    String selectedReportLot = singleRecord != null
        ? singleRecord.lotNo
        : (_lotFilter != 'All' ? _lotFilter : 'All');
    String selectedReportTest = singleRecord != null
        ? singleRecord.testName
        : (_testNameFilter != 'All' ? _testNameFilter : 'All');

    int selectedReportMode = (isLotAcceptance && _lotAcceptanceTab == 1) ? 1 : 0; // 0 = General Log Report, 1 = Lot Acceptance Certificate / Dossier
    int certScopeOption = 0; // 0 = Certificate Only (1 Page), 1 = Certificate + Complete Dossier (1 Page each)

    if (singleRecord == null && selectedReportLot == 'All') {
      final initialLots = initialRecords
          .where((r) => r.caliber.trim() == selectedReportCaliber.trim())
          .map((r) => r.lotNo.trim())
          .where((s) => s.isNotEmpty)
          .toSet()
          .toList()
        ..sort();
      if (initialLots.isNotEmpty) {
        selectedReportLot = initialLots.first;
      }
    }
    
    showDialog(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setStateDialog) {
            final availableLotsForCaliber = initialRecords
                .where((r) => r.caliber.trim() == selectedReportCaliber.trim())
                .map((r) => r.lotNo.trim())
                .where((s) => s.isNotEmpty)
                .toSet()
                .toList()
              ..sort();

            final reportRecords = singleRecord != null
                ? [singleRecord]
                : initialRecords.where((r) {
                    if (selectedReportCaliber != 'All' && r.caliber.trim() != selectedReportCaliber.trim()) return false;
                    if (selectedReportLot != 'All' && r.lotNo.trim() != selectedReportLot.trim()) return false;
                    return selectedReportTest == 'All' || r.testName == selectedReportTest;
                  }).toList();

            final totalQty = reportRecords.fold<int>(0, (sum, r) => sum + r.produced);
            final totalDefects = reportRecords.fold<int>(0, (sum, r) => sum + r.defects);
            final yieldRate = totalQty > 0 ? (((totalQty - totalDefects) / totalQty) * 100.0) : 100.0;

            Future<bool> checkUnperformedLotTests() async {
              if (selectedReportTest != 'All' || !isLotAcceptance) return true;
              final missing = <String>[];
              if (!reportRecords.any((r) => r.testName.toLowerCase().contains('waterproof'))) missing.add('Waterproof Test');
              if (!reportRecords.any((r) => r.testName.toLowerCase().contains('extraction'))) missing.add('Extraction Force Test');
              if (!reportRecords.any((r) => r.testName.toLowerCase().contains('accuracy'))) missing.add('Accuracy Test');
              if (!reportRecords.any((r) => r.testName.toLowerCase().contains('epvat') || r.testName.toLowerCase().contains('propellant'))) missing.add('EPVAT test');
              if (!reportRecords.any((r) => r.testName.toLowerCase().contains('function'))) missing.add('Function Test');
              if (!reportRecords.any((r) => r.testName.toLowerCase().contains('residual') || r.testName.toLowerCase().contains('stress'))) missing.add('Residual Stress Test');
              if (!reportRecords.any((r) => r.testName.toLowerCase().contains('terminal'))) missing.add('Terminal Effect Test');
              if (!reportRecords.any((r) => r.testName.toLowerCase().contains('primer'))) missing.add('Primer Sensitivity Test');

              if (missing.isEmpty) return true;

              final res = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  backgroundColor: const Color(0xFF1E293B),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: const BorderSide(color: Color(0xFFEAB308))),
                  title: Row(
                    children: const [
                      Icon(Icons.warning_amber_rounded, color: Color(0xFFEAB308), size: 24),
                      SizedBox(width: 8),
                      Text('Unperformed Tests Notice', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
                    ],
                  ),
                  content: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('The following tests have not been performed for this lot:', style: TextStyle(color: Color(0xFFCBD5E1), fontSize: 13)),
                      const SizedBox(height: 8),
                      ...missing.map((t) => Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2.0),
                        child: Row(
                          children: [
                            const Icon(Icons.arrow_right, color: Color(0xFFEAB308), size: 18),
                            Text(t, style: const TextStyle(color: Color(0xFFFDE047), fontSize: 13, fontWeight: FontWeight.w600)),
                          ],
                        ),
                      )),
                      const SizedBox(height: 12),
                      const Text('Would you like to proceed and generate the certificate without them?', style: TextStyle(color: Color(0xFF94A3B8), fontSize: 12)),
                    ],
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(ctx).pop(false),
                      child: const Text('Cancel', style: TextStyle(color: Color(0xFF94A3B8))),
                    ),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFFEAB308),
                        foregroundColor: const Color(0xFF0F172A),
                      ),
                      onPressed: () => Navigator.of(ctx).pop(true),
                      child: const Text('Proceed', style: TextStyle(fontWeight: FontWeight.bold)),
                    ),
                  ],
                ),
              );
              return res ?? false;
            }

            return Dialog(
              backgroundColor: const Color(0xFF344D6E),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16.0),
                side: const BorderSide(color: Color(0xFF1E3A8A)),
              ),
              insetPadding: EdgeInsets.symmetric(
                horizontal: MediaQuery.of(context).size.width < 600 ? 12.0 : 30.0,
                vertical: 20.0,
              ),
              child: Container(
                width: math.min(1080.0, MediaQuery.of(context).size.width * 0.95),
                height: math.min(720.0, MediaQuery.of(context).size.height * 0.88),
                padding: EdgeInsets.all(MediaQuery.of(context).size.width < 600 ? 14.0 : 24.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                singleRecord != null ? 'Individual Report Generator' : (isLotAcceptance ? 'Lot Acceptance Certificate & Report Generator' : 'Quality Report Generator'),
                                style: const TextStyle(color: Colors.white, fontSize: 20.0, fontWeight: FontWeight.bold),
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 4.0),
                              Text(
                                singleRecord != null
                                    ? 'Generate and download quality log sheets for this specific test entry'
                                    : (isLotAcceptance ? 'Generate Final Acceptance Certificate, Dossier, and test reports for selected caliber and lot' : 'Review and download quality log sheets for tests'),
                                style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 12.0),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.close, color: Color(0xFF94A3B8)),
                          onPressed: () => Navigator.of(context).pop(),
                        ),
                      ],
                    ),
                    const Divider(color: Color(0xFF1E3A8A), height: 16.0),

                    if (isLotAcceptance && singleRecord == null) ...[
                      Container(
                        margin: const EdgeInsets.only(bottom: 14.0),
                        padding: const EdgeInsets.all(4.0),
                        decoration: BoxDecoration(
                          color: const Color(0xFF1E293B),
                          borderRadius: BorderRadius.circular(10.0),
                          border: Border.all(color: const Color(0xFF0284C7).withOpacity(0.4)),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: InkWell(
                                onTap: () {
                                  setStateDialog(() {
                                    selectedReportMode = 0;
                                  });
                                },
                                borderRadius: BorderRadius.circular(8.0),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(vertical: 8.0),
                                  decoration: BoxDecoration(
                                    color: selectedReportMode == 0 ? const Color(0xFF0284C7) : Colors.transparent,
                                    borderRadius: BorderRadius.circular(8.0),
                                  ),
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Icon(Icons.table_rows_rounded, size: 16.0, color: selectedReportMode == 0 ? Colors.white : const Color(0xFF94A3B8)),
                                      const SizedBox(width: 8.0),
                                      Text(
                                        '1. General Inspection Log Report',
                                        style: TextStyle(
                                          color: selectedReportMode == 0 ? Colors.white : const Color(0xFF94A3B8),
                                          fontWeight: FontWeight.bold,
                                          fontSize: 12.0,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 6.0),
                            Expanded(
                              child: Tooltip(
                                message: _lotAcceptanceTab == 0
                                    ? 'Lots Under Process only generate individual test reports. Final Certificates and Dossiers are generated in "Completed Lots".'
                                    : 'Generate Final Acceptance Certificate & Dossier',
                                child: InkWell(
                                  onTap: _lotAcceptanceTab == 0
                                      ? () {
                                          ScaffoldMessenger.of(context).showSnackBar(
                                            const SnackBar(
                                              content: Text('Lots under process can only generate individual test reports. Certificates and Complete Dossiers are generated in "Completed Lots".'),
                                              backgroundColor: Color(0xFFF59E0B),
                                            ),
                                          );
                                        }
                                      : () {
                                          setStateDialog(() {
                                            selectedReportMode = 1;
                                            selectedReportTest = 'All';
                                          });
                                        },
                                  borderRadius: BorderRadius.circular(8.0),
                                  child: Opacity(
                                    opacity: _lotAcceptanceTab == 0 ? 0.45 : 1.0,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(vertical: 8.0),
                                      decoration: BoxDecoration(
                                        color: selectedReportMode == 1 ? const Color(0xFF0284C7) : Colors.transparent,
                                        borderRadius: BorderRadius.circular(8.0),
                                      ),
                                      child: Row(
                                        mainAxisAlignment: MainAxisAlignment.center,
                                        children: [
                                          Icon(Icons.verified_rounded, size: 16.0, color: selectedReportMode == 1 ? Colors.white : const Color(0xFF94A3B8)),
                                          const SizedBox(width: 8.0),
                                          Text(
                                            '2. Lot Acceptance Certificate & Dossier',
                                            style: TextStyle(
                                              color: selectedReportMode == 1 ? Colors.white : const Color(0xFF94A3B8),
                                              fontWeight: FontWeight.bold,
                                              fontSize: 12.0,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (selectedReportMode == 1) ...[
                        Container(
                          margin: const EdgeInsets.only(bottom: 12.0),
                          padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 8.0),
                          decoration: BoxDecoration(
                            color: const Color(0xFF0F172A),
                            borderRadius: BorderRadius.circular(8.0),
                            border: Border.all(color: const Color(0xFF38BDF8).withOpacity(0.3)),
                          ),
                          child: Row(
                            children: [
                              const Text('Certificate Format:', style: TextStyle(color: Color(0xFF94A3B8), fontSize: 11.5, fontWeight: FontWeight.bold)),
                              const SizedBox(width: 14.0),
                              ChoiceChip(
                                label: const Text('Certificate Cover Only (1 Page)', style: TextStyle(fontSize: 11.5)),
                                selected: certScopeOption == 0,
                                selectedColor: const Color(0xFF0284C7),
                                onSelected: (v) => setStateDialog(() => certScopeOption = 0),
                              ),
                              const SizedBox(width: 10.0),
                              ChoiceChip(
                                label: const Text('Certificate + Complete Dossier (1 Page per Test)', style: TextStyle(fontSize: 11.5)),
                                selected: certScopeOption == 1,
                                selectedColor: const Color(0xFF0284C7),
                                onSelected: (v) => setStateDialog(() => certScopeOption = 1),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],

                    Builder(
                      builder: (context) {
                        final isMobileDialog = MediaQuery.of(context).size.width < 650;

                        final testSelectorWidget = singleRecord != null
                            ? Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    'INDIVIDUAL TEST RECORD',
                                    style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold),
                                  ),
                                  const SizedBox(height: 6.0),
                                  Container(
                                    width: double.infinity,
                                    padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 12.0),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF2C415E),
                                      borderRadius: BorderRadius.circular(8.0),
                                      border: Border.all(color: const Color(0xFF1E3A8A)),
                                    ),
                                    child: Text(
                                      '${singleRecord.testName} (Lot: ${singleRecord.lotNo})',
                                      style: const TextStyle(color: Color(0xFF38BDF8), fontSize: 13.5, fontWeight: FontWeight.bold),
                                    ),
                                  ),
                                ],
                              )
                            : isLotAcceptance
                                ? Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                const Text(
                                                  'CALIBER SPECIFICATION',
                                                  style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold),
                                                ),
                                                const SizedBox(height: 6.0),
                                                Container(
                                                  padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 2.0),
                                                  decoration: BoxDecoration(
                                                    color: const Color(0xFF2C415E),
                                                    borderRadius: BorderRadius.circular(8.0),
                                                    border: Border.all(color: const Color(0xFF1E3A8A)),
                                                  ),
                                                  child: DropdownButtonHideUnderline(
                                                    child: DropdownButton<String>(
                                                      value: (selectedReportMode == 0 && selectedReportCaliber == 'All') || calibers.contains(selectedReportCaliber)
                                                          ? selectedReportCaliber
                                                          : (calibers.isNotEmpty ? calibers.first : 'All'),
                                                      isExpanded: true,
                                                      dropdownColor: const Color(0xFF344D6E),
                                                      style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w500),
                                                      items: (selectedReportMode == 0 ? ['All', ...calibers] : calibers).map((String value) {
                                                        return DropdownMenuItem<String>(
                                                          value: value,
                                                          child: Text(value, overflow: TextOverflow.ellipsis),
                                                        );
                                                      }).toList(),
                                                      onChanged: (v) {
                                                        if (v != null) {
                                                          setStateDialog(() {
                                                            selectedReportCaliber = v;
                                                            final newLots = initialRecords
                                                                .where((r) => r.caliber == v)
                                                                .map((r) => r.lotNo.trim())
                                                                .where((s) => s.isNotEmpty)
                                                                .toSet()
                                                                .toList()
                                                              ..sort();
                                                            selectedReportLot = newLots.isNotEmpty ? newLots.first : 'All';
                                                          });
                                                        }
                                                      },
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                          const SizedBox(width: 10.0),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                const Text(
                                                  'LOT NUMBER',
                                                  style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold),
                                                ),
                                                const SizedBox(height: 6.0),
                                                Container(
                                                  padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 2.0),
                                                  decoration: BoxDecoration(
                                                    color: const Color(0xFF2C415E),
                                                    borderRadius: BorderRadius.circular(8.0),
                                                    border: Border.all(color: const Color(0xFF1E3A8A)),
                                                  ),
                                                  child: DropdownButtonHideUnderline(
                                                    child: DropdownButton<String>(
                                                      value: (availableLotsForCaliber.contains(selectedReportLot) || selectedReportLot == 'All')
                                                          ? selectedReportLot
                                                          : (availableLotsForCaliber.isNotEmpty ? availableLotsForCaliber.first : 'All'),
                                                      isExpanded: true,
                                                      dropdownColor: const Color(0xFF344D6E),
                                                      style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w500),
                                                      items: ['All', ...availableLotsForCaliber].map((String value) {
                                                        return DropdownMenuItem<String>(
                                                          value: value,
                                                          child: Text(value, overflow: TextOverflow.ellipsis),
                                                        );
                                                      }).toList(),
                                                      onChanged: (v) {
                                                        if (v != null) {
                                                          setStateDialog(() {
                                                            selectedReportLot = v;
                                                          });
                                                        }
                                                      },
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 8.0),
                                      Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          const Text(
                                            'TEST TYPE',
                                            style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold),
                                          ),
                                          const SizedBox(height: 6.0),
                                          Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 2.0),
                                            decoration: BoxDecoration(
                                              color: const Color(0xFF2C415E),
                                              borderRadius: BorderRadius.circular(8.0),
                                              border: Border.all(color: const Color(0xFF1E3A8A)),
                                            ),
                                            child: DropdownButtonHideUnderline(
                                              child: DropdownButton<String>(
                                                value: selectedReportTest,
                                                isExpanded: true,
                                                dropdownColor: const Color(0xFF344D6E),
                                                style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w500),
                                                items: ['All', ...testNames].map((String value) {
                                                  return DropdownMenuItem<String>(
                                                    value: value,
                                                    child: Text(value == 'All' ? 'All (Complete Lot Certificate & Dossier)' : value, overflow: TextOverflow.ellipsis),
                                                  );
                                                }).toList(),
                                                onChanged: (v) {
                                                  if (v != null) {
                                                    setStateDialog(() {
                                                      selectedReportTest = v;
                                                    });
                                                  }
                                                },
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  )
                                : Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      const Text(
                                        'SELECT TEST TYPE',
                                        style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold),
                                      ),
                                      const SizedBox(height: 6.0),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 2.0),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFF2C415E),
                                          borderRadius: BorderRadius.circular(8.0),
                                          border: Border.all(color: const Color(0xFF1E3A8A)),
                                        ),
                                        child: DropdownButtonHideUnderline(
                                          child: DropdownButton<String>(
                                            value: selectedReportTest,
                                            isExpanded: true,
                                            dropdownColor: const Color(0xFF344D6E),
                                            style: const TextStyle(color: Colors.white, fontSize: 13.5, fontWeight: FontWeight.w500),
                                            items: ['All', ...testNames].map((String value) {
                                              return DropdownMenuItem<String>(
                                                value: value,
                                                child: Text(value),
                                              );
                                            }).toList(),
                                            onChanged: (v) {
                                              setStateDialog(() {
                                                selectedReportTest = v!;
                                              });
                                            },
                                          ),
                                        ),
                                      ),
                                    ],
                                  );

                        final statsBoxWidget = Container(
                          padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 12.0),
                          decoration: BoxDecoration(
                            color: const Color(0xFF2C415E),
                            borderRadius: BorderRadius.circular(8.0),
                            border: Border.all(color: const Color(0xFF1E3A8A)),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceAround,
                            children: [
                              _buildDialogStat('TOTAL LOGS', '${reportRecords.length}'),
                              _buildDialogStat('TOTAL TESTED', '$totalQty rounds'),
                              _buildDialogStat('YIELD RATE', '${yieldRate.toStringAsFixed(2)}%'),
                            ],
                          ),
                        );

                        if (isMobileDialog) {
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              testSelectorWidget,
                              const SizedBox(height: 12.0),
                              statsBoxWidget,
                            ],
                          );
                        } else {
                          return Row(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Expanded(flex: isLotAcceptance && singleRecord == null ? 3 : 2, child: testSelectorWidget),
                              const SizedBox(width: 20.0),
                              Expanded(flex: isLotAcceptance && singleRecord == null ? 2 : 3, child: statsBoxWidget),
                            ],
                          );
                        }
                      },
                    ),
                    const SizedBox(height: 20.0),

                    const Text(
                      'REPORT PREVIEW',
                      style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.5, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8.0),

                    Expanded(
                      child: Container(
                        width: double.infinity,
                        decoration: BoxDecoration(
                          color: const Color(0xFF2C415E),
                          borderRadius: BorderRadius.circular(8.0),
                          border: Border.all(color: const Color(0xFF1E3A8A)),
                        ),
                        child: reportRecords.isEmpty
                            ? const Center(
                                child: Text(
                                  'No inspection logs recorded for this test type today.',
                                  style: TextStyle(color: Color(0xFF94A3B8), fontSize: 13.0),
                                ),
                              )
                            : singleRecord != null
                                ? _buildIndividualReportPreview(singleRecord)
                                : SingleChildScrollView(
                                scrollDirection: Axis.vertical,
                                child: SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  child: Theme(
                                    data: Theme.of(context).copyWith(
                                      dividerColor: const Color(0xFF1E3A8A),
                                    ),
                                    child: DataTable(
                                      headingRowColor: MaterialStateProperty.all(const Color(0xFF263852)),
                                      columnSpacing: 14.0,
                                      horizontalMargin: 12.0,
                                      dataRowMinHeight: 52.0,
                                      dataRowMaxHeight: 76.0,
                                      columns: [
                                        const DataColumn(label: Text('TIME', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                        const DataColumn(label: Text('INSPECTOR', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                        const DataColumn(label: Text('SHIFT', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                        const DataColumn(label: Text('CALIBER', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                        DataColumn(
                                          label: Text(
                                            widget.currentModule == 'Daily Test' ? 'HOPPER NO. / PROD DATE' : 'LOT NUMBER',
                                            style: const TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold),
                                          ),
                                        ),
                                        const DataColumn(label: Text('RESULT', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                        const DataColumn(label: Text('QTY', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                        if (selectedReportTest == 'All') ...[
                                          const DataColumn(label: Text('TEST NAME', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('DETAILS', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('REMARKS', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                        ] else if (selectedReportTest == 'Waterproof Test') ...[
                                          const DataColumn(label: Text('PRESSURE', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('VISCOSITY', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('TEST TIME', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('LOCATION', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('MOUTH LEAKS', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('PRIMER LEAKS', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('REMARKS', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                        ] else if (selectedReportTest == 'Residual Stress Test') ...[
                                          const DataColumn(label: Text('ROOM TEMP', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('NECK (I)', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('SHOULDER (S)', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('BODY (J/K)', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('HEAD (L/M)', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('TOTAL SPLITS', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('REMARKS', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                        ] else if (selectedReportTest == 'Accuracy Test') ...[
                                          const DataColumn(label: Text('BARREL S.N.', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('VEL MEAN', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('ACC SD X', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('ACC SD Y', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('REMARKS', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                        ] else if (selectedReportTest == 'EPVAT test') ...[
                                          const DataColumn(label: Text('BARREL S.N.', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('TEMP (°C)', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('MEAN PRESS (P1/P2)', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('VEL MEAN', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('REMARKS', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                        ] else if (selectedReportTest == 'Extraction Force Test') ...[
                                          const DataColumn(label: Text('MODE', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('MIN FORCE (N)', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('MEAN FORCE (N)', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('REMARKS', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                        ] else if (selectedReportTest == 'Function Test') ...[
                                          const DataColumn(label: Text('WEAPON', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('TEMP', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('L1 CRITICAL', style: TextStyle(color: Color(0xFFEF4444), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('L2 MAJOR', style: TextStyle(color: Color(0xFFF97316), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('L3 MINOR', style: TextStyle(color: Color(0xFFFBBF24), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('LEVEL 4', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('TOTAL DEFECTS', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('REMARKS', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                        ] else if (selectedReportTest == 'Primer Sensitivity Test') ...[
                                          const DataColumn(label: Text('PRIMER LOT', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('SUPPLIER', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('INSERTION DEPTH', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('MEAN H̄', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('SD', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('REMARKS', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                        ] else if (selectedReportTest == 'Propellant Test') ...[
                                          const DataColumn(label: Text('PROPELLANT LOT', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('SUPPLIER', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('CODE', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('MEAN PRESS (P1/P2)', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('VEL MEAN', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                          const DataColumn(label: Text('REMARKS', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                        ] else ...[
                                          const DataColumn(label: Text('REMARKS', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.0, fontWeight: FontWeight.bold))),
                                        ],
                                      ],
                                      rows: reportRecords.map((r) {
                                        final cleanedNotes = ReportGenerator.cleanRemarks(r.notes);
                                        final notesWidget = Container(
                                          constraints: const BoxConstraints(maxWidth: 240.0),
                                          child: Text(
                                            cleanedNotes.isNotEmpty ? cleanedNotes : '-',
                                            style: const TextStyle(fontSize: 11.0, color: Color(0xFF94A3B8)),
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        );

                                        return DataRow(
                                          cells: [
                                            DataCell(Text(_formatUserTimeAmPm(r), style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.0, color: Color(0xFF94A3B8)))),
                                            DataCell(Text(r.operators, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 11.5, color: Colors.white))),
                                            DataCell(Text(r.shift, style: const TextStyle(fontSize: 11.0, color: Color(0xFF94A3B8)))),
                                            DataCell(Text(r.caliber, style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.0, color: Colors.white))),
                                            DataCell(Text(r.lotNo, style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.0, color: Colors.white))),
                                            DataCell(_buildStatusBadge(r.status)),
                                            DataCell(Text('${r.produced}', style: const TextStyle(fontSize: 11.5, color: Colors.white))),
                                            if (selectedReportTest == 'All') ...[
                                              DataCell(Text(r.testName, style: const TextStyle(fontSize: 11.0, fontWeight: FontWeight.bold, color: Color(0xFF38BDF8)))),
                                              DataCell(_buildResultCell(r)),
                                              DataCell(notesWidget),
                                            ] else if (selectedReportTest == 'Waterproof Test') ...[
                                              DataCell(Text(r.pressureBar.isEmpty ? '-' : '${r.pressureBar} bar', style: const TextStyle(color: Colors.white))),
                                              DataCell(Text(r.viscosity.isEmpty ? '-' : r.viscosity, style: const TextStyle(color: Colors.white))),
                                              DataCell(Text(r.testTime.isEmpty ? '-' : r.testTime, style: const TextStyle(color: Colors.white))),
                                              DataCell(Text(r.samplingLocation.isEmpty ? '-' : r.samplingLocation, style: const TextStyle(color: Colors.white))),
                                              DataCell(Text('S: ${r.mouthSlow} | F: ${r.mouthFast}', style: const TextStyle(color: Colors.white))),
                                              DataCell(Text('S: ${r.primerSlow} | F: ${r.primerFast}', style: const TextStyle(color: Colors.white))),
                                              DataCell(notesWidget),
                                            ] else if (selectedReportTest == 'Residual Stress Test') ...[
                                              DataCell(Text(r.roomTemp.isEmpty ? '-' : '${r.roomTemp} °C', style: const TextStyle(color: Colors.white))),
                                              DataCell(Text('Min: ${r.neckSlow} | Maj: ${r.neckFast}', style: const TextStyle(color: Colors.white))),
                                              DataCell(Text('Min: ${r.shoulderSlow} | Maj: ${r.shoulderFast}', style: const TextStyle(color: Colors.white))),
                                              DataCell(Text('Min: ${r.bodySlow} | Maj: ${r.bodyFast}', style: const TextStyle(color: Colors.white))),
                                              DataCell(Text('Min: ${r.headSlow} | Maj: ${r.headFast}', style: const TextStyle(color: Colors.white))),
                                              DataCell(Text('${r.neckSlow + r.neckFast + r.shoulderSlow + r.shoulderFast + r.bodySlow + r.bodyFast + r.headSlow + r.headFast}', style: const TextStyle(color: Colors.white))),
                                              DataCell(notesWidget),
                                            ] else if (selectedReportTest == 'Accuracy Test') ...[
                                              DataCell(Text(r.barrelSN.isEmpty ? '-' : r.barrelSN, style: const TextStyle(color: Colors.white))),
                                              DataCell(Text(r.velMean.isEmpty ? '-' : '${r.velMean} m/s', style: const TextStyle(color: Colors.white))),
                                              DataCell(Text(r.accSDX.isEmpty ? '-' : r.accSDX, style: const TextStyle(color: Colors.white))),
                                              DataCell(Text(r.accSDY.isEmpty ? '-' : r.accSDY, style: const TextStyle(color: Colors.white))),
                                              DataCell(notesWidget),
                                            ] else if (selectedReportTest == 'EPVAT test') ...[
                                              DataCell(Text(r.barrelSN.isEmpty ? '-' : r.barrelSN, style: const TextStyle(color: Colors.white))),
                                              DataCell(Text(r.cartridgeTemp.isEmpty ? '-' : '${r.cartridgeTemp} °C', style: const TextStyle(color: Colors.white))),
                                              DataCell(Text(r.epvatMeanPressure.isEmpty ? '-' : 'P1: ${r.epvatMeanPressure} / P2: ${r.epvatP2MeanPressure.isEmpty ? "-" : r.epvatP2MeanPressure} ${r.epvatPressureUnit}', style: const TextStyle(color: Colors.white))),
                                              DataCell(Text(r.velMean.isEmpty ? '-' : '${r.velMean} m/s', style: const TextStyle(color: Colors.white))),
                                              DataCell(notesWidget),
                                            ] else if (selectedReportTest == 'Extraction Force Test') ...[
                                              DataCell(Text(r.extractionForceType.isEmpty ? '-' : r.extractionForceType, style: const TextStyle(color: Colors.white))),
                                              DataCell(Text(r.accMinX.isEmpty ? '-' : '${r.accMinX} N', style: const TextStyle(color: Colors.white))),
                                              DataCell(Text(r.accMeanX.isEmpty ? '-' : '${r.accMeanX} N', style: const TextStyle(color: Colors.white))),
                                              DataCell(notesWidget),
                                            ] else if (selectedReportTest == 'Function Test') ...[
                                              DataCell(Text(r.cyclicRateWeaponType.isEmpty ? '-' : r.cyclicRateWeaponType, style: const TextStyle(fontSize: 11.0, fontWeight: FontWeight.w600, color: Colors.white))),
                                              DataCell(Text(r.cartridgeTemp.isEmpty ? '-' : r.cartridgeTemp, style: const TextStyle(fontSize: 11.0, fontFamily: 'JetBrainsMono', color: Colors.white))),
                                              DataCell(Text('${r.functionLevel1}', style: TextStyle(fontWeight: r.functionLevel1 > 0 ? FontWeight.bold : FontWeight.normal, color: r.functionLevel1 > 0 ? const Color(0xFFEF4444) : Colors.white))),
                                              DataCell(Text('${r.functionLevel2}', style: TextStyle(fontWeight: r.functionLevel2 > 0 ? FontWeight.bold : FontWeight.normal, color: r.functionLevel2 > 0 ? const Color(0xFFF97316) : Colors.white))),
                                              DataCell(Text('${r.functionLevel3}', style: TextStyle(fontWeight: r.functionLevel3 > 0 ? FontWeight.bold : FontWeight.normal, color: r.functionLevel3 > 0 ? const Color(0xFFFBBF24) : Colors.white))),
                                              DataCell(Text('${r.functionLevel4}', style: TextStyle(fontWeight: r.functionLevel4 > 0 ? FontWeight.bold : FontWeight.normal, color: r.functionLevel4 > 0 ? const Color(0xFF38BDF8) : Colors.white))),
                                              DataCell(Text('${r.defects}', style: TextStyle(fontWeight: FontWeight.bold, color: r.defects > 0 ? const Color(0xFFEF4444) : const Color(0xFF10B981)))),
                                              DataCell(notesWidget),
                                            ] else if (selectedReportTest == 'Primer Sensitivity Test') ...[
                                              DataCell(Text(r.primerLot.isNotEmpty ? r.primerLot : (r.lotNo.isNotEmpty ? r.lotNo : '-'), style: const TextStyle(color: Colors.white))),
                                              DataCell(Text(r.primerSupplier.isNotEmpty ? r.primerSupplier : '-', style: const TextStyle(color: Colors.white))),
                                              DataCell(Text(r.primerInsertionDepth.isNotEmpty ? '${r.primerInsertionDepth} mm' : '-', style: const TextStyle(color: Colors.white))),
                                              DataCell(Text(r.primerHbar.isNotEmpty ? '${r.primerHbar} cm' : '-', style: const TextStyle(color: Colors.white))),
                                              DataCell(Text(r.primerSD.isNotEmpty ? '${r.primerSD} cm' : '-', style: const TextStyle(color: Colors.white))),
                                              DataCell(notesWidget),
                                            ] else if (selectedReportTest == 'Propellant Test') ...[
                                              DataCell(Text(r.propellantLot.isNotEmpty ? r.propellantLot : (r.lotNo.isNotEmpty ? r.lotNo : '-'), style: const TextStyle(color: Colors.white))),
                                              DataCell(Text(r.propellantSupplier.isNotEmpty ? r.propellantSupplier : '-', style: const TextStyle(color: Colors.white))),
                                              DataCell(Text(r.propellantCode.isNotEmpty ? r.propellantCode : '-', style: const TextStyle(color: Colors.white))),
                                              DataCell(Text(r.epvatMeanPressure.isEmpty ? '-' : 'P1: ${r.epvatMeanPressure} / P2: ${r.epvatP2MeanPressure.isEmpty ? "-" : r.epvatP2MeanPressure} ${r.epvatPressureUnit}', style: const TextStyle(color: Colors.white))),
                                              DataCell(Text(r.velMean.isEmpty ? '-' : '${r.velMean} m/s', style: const TextStyle(color: Colors.white))),
                                              DataCell(notesWidget),
                                            ] else ...[
                                              DataCell(notesWidget),
                                            ],
                                          ],
                                        );
                                      }).toList(),
                                    ),
                                  ),
                                ),
                              ),
                      ),
                    ),
                    const SizedBox(height: 20.0),

                    Wrap(
                      alignment: WrapAlignment.end,
                      spacing: 10.0,
                      runSpacing: 10.0,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        OutlinedButton(
                          onPressed: () => Navigator.of(context).pop(),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white,
                            side: const BorderSide(color: Color(0xFF1E3A8A)),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8.0)),
                            padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 14.0),
                          ),
                          child: const Text('Close'),
                        ),
                        ElevatedButton.icon(
                          onPressed: reportRecords.isEmpty ? null : () async {
                            final isLotAcceptance = widget.currentModule == 'Lot Acceptance Test';
                            final csvContent = ReportGenerator.generateCsv(reportRecords, selectedReportTest, widget.currentModule);
                            final repCaliber = (singleRecord?.caliber ?? (isLotAcceptance ? selectedReportCaliber : (reportRecords.isNotEmpty ? reportRecords.first.caliber : 'Caliber'))).replaceAll(';', ' ').trim();
                            final repTestName = selectedReportTest == 'All' ? (isLotAcceptance ? 'Final_Lot_Acceptance_Certificate' : 'Comprehensive_Summary') : (singleRecord?.testName ?? selectedReportTest);
                            final repLotNo = singleRecord?.lotNo ?? (isLotAcceptance && selectedReportLot != 'All' ? selectedReportLot : (reportRecords.isNotEmpty ? reportRecords.first.lotNo : 'Batch'));
                            final exportFilename = '${repCaliber}_${repTestName}_$repLotNo'.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
                            await ReportHelper.instance.downloadCsv(
                              content: csvContent, 
                              filename: '$exportFilename.csv'
                            );
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text('Quality Excel report downloaded: $exportFilename.csv'),
                                backgroundColor: const Color(0xFF059669),
                              ),
                            );
                          },
                          icon: const Icon(Icons.table_chart, size: 16.0),
                          label: const Text('Export Excel'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF059669),
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8.0)),
                            padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 14.0),
                          ),
                        ),
                        ElevatedButton.icon(
                          onPressed: reportRecords.isEmpty ? null : () async {
                            final isLotAcceptance = widget.currentModule == 'Lot Acceptance Test';
                            if (isLotAcceptance && selectedReportMode == 1) {
                              if (_isOperator) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text('Access restricted: Only Ballistic Technicians or Admins can generate Final Acceptance Certificates or Complete Dossiers.'),
                                    backgroundColor: Color(0xFFEF4444),
                                  ),
                                );
                                return;
                              }
                            }
                            List<BallisticRecord> getDossierRecords() {
                              if (!isLotAcceptance) return reportRecords;
                              final repCal = (singleRecord?.caliber ?? (selectedReportCaliber != 'All' ? selectedReportCaliber : (reportRecords.isNotEmpty ? reportRecords.first.caliber : ''))).replaceAll(';', ' ').trim();
                              final repLot = (singleRecord?.lotNo ?? (selectedReportLot != 'All' ? selectedReportLot : (reportRecords.isNotEmpty ? reportRecords.first.lotNo : ''))).trim();
                              if (repLot.isEmpty) return reportRecords;
                              final matched = widget.records.where((r) {
                                final matchCal = repCal.isEmpty || r.caliber.replaceAll(';', ' ').trim().toLowerCase() == repCal.toLowerCase();
                                final matchLot = r.lotNo.trim().toLowerCase() == repLot.toLowerCase();
                                return matchCal && matchLot;
                              }).toList();
                              return matched.isNotEmpty ? matched : reportRecords;
                            }
                            final dossierList = getDossierRecords();
                            final docContent = (isLotAcceptance && selectedReportMode == 1 && certScopeOption == 1)
                                ? ReportGenerator.generateLotDossierWord(
                                    dossierList,
                                    widget.currentModule,
                                    base64Logo: widget.base64Logo,
                                    adminRules: widget.adminRules,
                                    loggedInUser: widget.loggedInUser,
                                  )
                                : ReportGenerator.generateWordHtml(
                                    reportRecords, 
                                    selectedReportTest,
                                    widget.currentModule,
                                    base64Logo: widget.base64Logo,
                                    adminRules: widget.adminRules,
                                    loggedInUser: widget.loggedInUser,
                                  );
                            final repCaliber = (singleRecord?.caliber ?? (isLotAcceptance ? selectedReportCaliber : (reportRecords.isNotEmpty ? reportRecords.first.caliber : 'Caliber'))).replaceAll(';', ' ').trim();
                            final repTestName = selectedReportTest == 'All' ? (isLotAcceptance ? 'Final_Lot_Acceptance_Certificate' : 'Comprehensive_Summary') : (singleRecord?.testName ?? selectedReportTest);
                            final repLotNo = singleRecord?.lotNo ?? (isLotAcceptance && selectedReportLot != 'All' ? selectedReportLot : (reportRecords.isNotEmpty ? reportRecords.first.lotNo : 'Batch'));
                            final exportFilename = '${repCaliber}_${repTestName}_$repLotNo'.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
                            await ReportHelper.instance.downloadDoc(
                              content: docContent, 
                              filename: '$exportFilename.doc'
                            );
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text('Quality Word document downloaded: $exportFilename.doc'),
                                backgroundColor: const Color(0xFF0284C7),
                              ),
                            );
                          },
                          icon: const Icon(Icons.description, size: 16.0),
                          label: Text(selectedReportTest == 'All' && widget.currentModule == 'Lot Acceptance Test' ? 'Export Certificate (Word)' : 'Export Word'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF0284C7),
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8.0)),
                            padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 14.0),
                          ),
                        ),
                        ElevatedButton.icon(
                          onPressed: reportRecords.isEmpty ? null : () async {
                            final isLotAcceptance = widget.currentModule == 'Lot Acceptance Test';
                            if (isLotAcceptance && selectedReportMode == 1) {
                              if (_isOperator) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text('Access restricted: Only Ballistic Technicians or Admins can generate Final Acceptance Certificates or Complete Dossiers.'),
                                    backgroundColor: Color(0xFFEF4444),
                                  ),
                                );
                                return;
                              }
                            }
                            List<BallisticRecord> getDossierRecords() {
                              if (!isLotAcceptance) return reportRecords;
                              final repCal = (singleRecord?.caliber ?? (selectedReportCaliber != 'All' ? selectedReportCaliber : (reportRecords.isNotEmpty ? reportRecords.first.caliber : ''))).replaceAll(';', ' ').trim();
                              final repLot = (singleRecord?.lotNo ?? (selectedReportLot != 'All' ? selectedReportLot : (reportRecords.isNotEmpty ? reportRecords.first.lotNo : ''))).trim();
                              if (repLot.isEmpty) return reportRecords;
                              final matched = widget.records.where((r) {
                                final matchCal = repCal.isEmpty || r.caliber.replaceAll(';', ' ').trim().toLowerCase() == repCal.toLowerCase();
                                final matchLot = r.lotNo.trim().toLowerCase() == repLot.toLowerCase();
                                return matchCal && matchLot;
                              }).toList();
                              return matched.isNotEmpty ? matched : reportRecords;
                            }
                            final dossierList = getDossierRecords();
                            final htmlContent = (isLotAcceptance && selectedReportMode == 1 && certScopeOption == 1)
                                ? ReportGenerator.generateLotDossierHtml(
                                    dossierList,
                                    widget.currentModule,
                                    base64Logo: widget.base64Logo,
                                    adminRules: widget.adminRules,
                                    loggedInUser: widget.loggedInUser,
                                  )
                                : ReportGenerator.generateHtml(
                                    reportRecords, 
                                    selectedReportTest,
                                    widget.currentModule,
                                    base64Logo: widget.base64Logo,
                                    adminRules: widget.adminRules,
                                    loggedInUser: widget.loggedInUser,
                                  );
                            final repCaliber = (singleRecord?.caliber ?? (isLotAcceptance ? selectedReportCaliber : (reportRecords.isNotEmpty ? reportRecords.first.caliber : 'Caliber'))).replaceAll(';', ' ').trim();
                            final repTestName = selectedReportTest == 'All' ? (isLotAcceptance ? 'Final_Lot_Acceptance_Certificate' : 'Comprehensive_Summary') : (singleRecord?.testName ?? selectedReportTest);
                            final repLotNo = singleRecord?.lotNo ?? (isLotAcceptance && selectedReportLot != 'All' ? selectedReportLot : (reportRecords.isNotEmpty ? reportRecords.first.lotNo : 'Batch'));
                            final exportFilename = '${repCaliber}_${repTestName}_$repLotNo'.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
                            await ReportHelper.instance.printHtml(
                              htmlContent: htmlContent, 
                              filename: exportFilename,
                            );
                          },
                          icon: const Icon(Icons.print_outlined, size: 16.0),
                          label: Text(selectedReportTest == 'All' && widget.currentModule == 'Lot Acceptance Test' ? 'Certificate (PDF / Print)' : 'Download / Print PDF'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF0EA5E9),
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8.0)),
                            padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 14.0),
                          ),
                        ),
                        ElevatedButton.icon(
                          onPressed: reportRecords.isEmpty ? null : () async {
                            final isLotAcceptance = widget.currentModule == 'Lot Acceptance Test';
                            if (isLotAcceptance && selectedReportMode == 1) {
                              if (_isOperator) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text('Access restricted: Only Ballistic Technicians or Admins can open Final Acceptance Certificates or Complete Dossiers.'),
                                    backgroundColor: Color(0xFFEF4444),
                                  ),
                                );
                                return;
                              }
                            }
                            List<BallisticRecord> getDossierRecords() {
                              if (!isLotAcceptance) return reportRecords;
                              final repCal = (singleRecord?.caliber ?? (selectedReportCaliber != 'All' ? selectedReportCaliber : (reportRecords.isNotEmpty ? reportRecords.first.caliber : ''))).replaceAll(';', ' ').trim();
                              final repLot = (singleRecord?.lotNo ?? (selectedReportLot != 'All' ? selectedReportLot : (reportRecords.isNotEmpty ? reportRecords.first.lotNo : ''))).trim();
                              if (repLot.isEmpty) return reportRecords;
                              final matched = widget.records.where((r) {
                                final matchCal = repCal.isEmpty || r.caliber.replaceAll(';', ' ').trim().toLowerCase() == repCal.toLowerCase();
                                final matchLot = r.lotNo.trim().toLowerCase() == repLot.toLowerCase();
                                return matchCal && matchLot;
                              }).toList();
                              return matched.isNotEmpty ? matched : reportRecords;
                            }
                            final dossierList = getDossierRecords();
                            final htmlContent = (isLotAcceptance && selectedReportMode == 1 && certScopeOption == 1)
                                ? ReportGenerator.generateLotDossierHtml(
                                    dossierList,
                                    widget.currentModule,
                                    base64Logo: widget.base64Logo,
                                    adminRules: widget.adminRules,
                                    loggedInUser: widget.loggedInUser,
                                  )
                                : ReportGenerator.generateHtml(
                                    reportRecords, 
                                    selectedReportTest,
                                    widget.currentModule,
                                    base64Logo: widget.base64Logo,
                                    adminRules: widget.adminRules,
                                    loggedInUser: widget.loggedInUser,
                                  );
                            final repTestName = selectedReportTest == 'All' 
                                ? (widget.currentModule == 'Lot Acceptance Test' ? 'Lot_Acceptance_Certificate' : 'Comprehensive_Summary') 
                                : (singleRecord?.testName ?? selectedReportTest);
                            await ReportHelper.instance.openReport(
                              htmlContent: htmlContent,
                              title: repTestName,
                            );
                          },
                          icon: const Icon(Icons.open_in_new_rounded, size: 16.0),
                          label: const Text('Open Report'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF10B981),
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8.0)),
                            padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 14.0),
                          ),
                        ),
                      ],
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

  Widget _buildDialogStat(String label, String val) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(color: Color(0xFF38BDF8), fontSize: 9.5, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 2.0),
        Text(
          val,
          style: const TextStyle(color: Colors.white, fontSize: 13.5, fontWeight: FontWeight.bold),
        ),
      ],
    );
  }

  Widget _buildIndividualReportPreview(BallisticRecord r) {
    final cleanedNotes = ReportGenerator.cleanRemarks(r.notes);
    final hasNotes = cleanedNotes.trim().isNotEmpty && cleanedNotes.trim().toLowerCase() != 'clear';

    return SingleChildScrollView(
      scrollDirection: Axis.vertical,
      padding: const EdgeInsets.all(16.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 1. Top Identification Card
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14.0),
            decoration: BoxDecoration(
              color: const Color(0xFF1E293B),
              borderRadius: BorderRadius.circular(8.0),
              border: Border.all(color: const Color(0xFF1E3A8A)),
            ),
            child: Wrap(
              spacing: 16.0,
              runSpacing: 10.0,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          r.testName,
                          style: const TextStyle(color: Color(0xFF38BDF8), fontSize: 16.0, fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(width: 10.0),
                        _buildStatusBadge(r.status),
                      ],
                    ),
                    const SizedBox(height: 4.0),
                    Text(
                      'Caliber: ${r.caliber} | Lot: ${r.lotNo}${r.module.contains("Daily") || r.hopperNo == r.lotNo || (r.hopperNo.isEmpty && r.boxNo.isEmpty) ? "" : "${r.hopperNo.isNotEmpty ? " (Hopper: " + r.hopperNo + ")" : ""}${r.boxNo.isNotEmpty ? " (Box: " + r.boxNo + ")" : ""}"}',
                      style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
                Wrap(
                  spacing: 14.0,
                  runSpacing: 6.0,
                  children: [
                    _buildCompactMeta('INSPECTOR', r.operators),
                    if (r.shift.isNotEmpty) _buildCompactMeta('SHIFT', r.shift),
                    _buildCompactMeta('TIME', _formatUserTimeAmPm(r)),
                    _buildCompactMeta('TESTED', '${r.produced} rounds'),
                    _buildCompactMeta('DEFECTS', '${r.defects}', valColor: r.defects > 0 ? const Color(0xFFEF4444) : const Color(0xFF10B981)),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 14.0),

          // 2. Test Measurements & Specifications
          const Text(
            'TEST MEASUREMENTS & SPECIFICATION PARAMETERS',
            style: TextStyle(color: Color(0xFF38BDF8), fontSize: 10.5, fontWeight: FontWeight.bold, letterSpacing: 0.5),
          ),
          const SizedBox(height: 8.0),
          Wrap(
            spacing: 10.0,
            runSpacing: 10.0,
            children: _buildTestMetricTiles(r),
          ),
          if (r.isRetest) ...[
            const SizedBox(height: 14.0),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12.0),
              decoration: BoxDecoration(
                color: const Color(0xFF1E293B),
                borderRadius: BorderRadius.circular(8.0),
                border: Border.all(color: const Color(0xFFF59E0B).withOpacity(0.7), width: 1.2),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.replay_circle_filled_rounded, color: Color(0xFFF59E0B), size: 18.0),
                      const SizedBox(width: 8.0),
                      const Text(
                        'RETEST VERIFICATION INSPECTION RESULTS',
                        style: TextStyle(color: Color(0xFFF59E0B), fontSize: 11.5, fontWeight: FontWeight.bold, letterSpacing: 0.5),
                      ),
                      const Spacer(),
                      if (r.retestStatus.isNotEmpty) _buildStatusBadge(r.retestStatus),
                    ],
                  ),
                  const SizedBox(height: 10.0),
                  Wrap(
                    spacing: 14.0,
                    runSpacing: 6.0,
                    children: [
                      _buildCompactMeta('RETEST OPERATOR', r.retestOperator.isNotEmpty ? r.retestOperator : r.operators),
                      if (r.retestTimestamp.isNotEmpty) _buildCompactMeta('RETEST TIME', r.retestTimestamp),
                      _buildCompactMeta('RETEST SAMPLE', '${r.retestProduced > 0 ? r.retestProduced : r.produced} rounds'),
                      _buildCompactMeta('RETEST DEFECTS', '${r.retestDefects}', valColor: r.retestDefects > 0 ? const Color(0xFFEF4444) : const Color(0xFF10B981)),
                    ],
                  ),
                  const SizedBox(height: 10.0),
                  Wrap(
                    spacing: 10.0,
                    runSpacing: 10.0,
                    children: _buildRetestMetricTiles(r),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 16.0),

          // 3. REMARKS & OBSERVATIONS SECTION (Always completely visible on screen)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14.0),
            decoration: BoxDecoration(
              color: const Color(0xFF1E293B),
              borderRadius: BorderRadius.circular(8.0),
              border: Border.all(color: const Color(0xFF38BDF8).withOpacity(0.6), width: 1.2),
              boxShadow: [
                BoxShadow(color: const Color(0xFF0284C7).withOpacity(0.08), blurRadius: 8, offset: const Offset(0, 2)),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: const [
                    Icon(Icons.notes_rounded, color: Color(0xFF38BDF8), size: 18.0),
                    SizedBox(width: 8.0),
                    Text(
                      'INSPECTOR REMARKS & OBSERVATIONS',
                      style: TextStyle(color: Color(0xFF38BDF8), fontSize: 11.5, fontWeight: FontWeight.bold, letterSpacing: 0.5),
                    ),
                  ],
                ),
                const SizedBox(height: 8.0),
                Text(
                  hasNotes ? cleanedNotes.trim() : 'No specific inspector remarks recorded for this test.',
                  style: TextStyle(
                    color: hasNotes ? Colors.white : const Color(0xFF94A3B8),
                    fontSize: 13.0,
                    height: 1.45,
                    fontStyle: hasNotes ? FontStyle.normal : FontStyle.italic,
                  ),
                ),
                if (r.functionDefectDetails.isNotEmpty) ...[
                  const SizedBox(height: 10.0),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(8.0),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0F172A),
                      borderRadius: BorderRadius.circular(6.0),
                      border: Border.all(color: const Color(0xFFFBBF24).withOpacity(0.4)),
                    ),
                    child: RichText(
                      text: TextSpan(
                        style: const TextStyle(fontSize: 12.0),
                        children: [
                          const TextSpan(text: 'Specific Defects: ', style: TextStyle(color: Color(0xFFFBBF24), fontWeight: FontWeight.bold)),
                          TextSpan(text: r.functionDefectDetails, style: const TextStyle(color: Colors.white)),
                        ],
                      ),
                    ),
                  ),
                ],
                if (r.isRetest || r.retestNotes.isNotEmpty) ...[
                  const SizedBox(height: 10.0),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(8.0),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0F172A),
                      borderRadius: BorderRadius.circular(6.0),
                      border: Border.all(color: const Color(0xFFF59E0B).withOpacity(0.5)),
                    ),
                    child: Text(
                      'Retest Verification: ${r.retestNotes} (by ${r.retestOperator} on ${r.retestTimestamp})',
                      style: const TextStyle(color: Color(0xFFF59E0B), fontSize: 12.0),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 14.0),

          // 4. RECOMMENDATION / DISPOSITION SECTION
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12.0),
            decoration: BoxDecoration(
              color: const Color(0xFF1E293B),
              borderRadius: BorderRadius.circular(8.0),
              border: Border.all(color: const Color(0xFF334155)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'RECOMMENDATION',
                  style: TextStyle(color: Color(0xFF10B981), fontSize: 10.5, fontWeight: FontWeight.bold, letterSpacing: 0.5),
                ),
                const SizedBox(height: 4.0),
                Text(
                  _getRecommendationSentence(r),
                  style: const TextStyle(color: Color(0xFFCBD5E1), fontSize: 12.0, height: 1.35),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildTestMetricTiles(BallisticRecord r) {
    final tName = r.testName;
    if (tName == 'Waterproof Test') {
      final totalLeaks = r.mouthSlow + r.mouthFast + r.primerSlow + r.primerFast;
      return [
        _buildMetricTile('Test Pressure', r.pressureBar.isNotEmpty ? '${r.pressureBar} bar' : '-'),
        _buildMetricTile('Viscosity', r.viscosity.isNotEmpty ? r.viscosity : '-'),
        _buildMetricTile('Test Time', r.testTime.isNotEmpty ? r.testTime : '-'),
        _buildMetricTile('Sampling Location', r.samplingLocation.isNotEmpty ? r.samplingLocation : '-'),
        _buildMetricTile('Mouth Leaks (Slow / Fast)', '${r.mouthSlow} / ${r.mouthFast}'),
        _buildMetricTile('Primer Leaks (Slow / Fast)', '${r.primerSlow} / ${r.primerFast}'),
        _buildMetricTile('Total Leaks Found', '$totalLeaks', valueColor: totalLeaks > 0 ? const Color(0xFFEF4444) : const Color(0xFF10B981)),
      ];
    } else if (tName == 'Residual Stress Test') {
      final neck = r.neckSlow + r.neckFast;
      final shoulder = r.shoulderSlow + r.shoulderFast;
      final body = r.bodySlow + r.bodyFast;
      final head = r.headSlow + r.headFast;
      final total = neck + shoulder + body + head;
      return [
        _buildMetricTile('Room Temperature', r.roomTemp.isNotEmpty ? '${r.roomTemp} °C' : '-'),
        _buildMetricTile('Sampling Location', r.samplingLocation.isNotEmpty ? r.samplingLocation : '-'),
        _buildMetricTile('Neck Splits (Zone I)', 'Min: ${r.neckSlow} | Maj: ${r.neckFast}'),
        _buildMetricTile('Shoulder Splits (Zone S)', 'Min: ${r.shoulderSlow} | Maj: ${r.shoulderFast}'),
        _buildMetricTile('Body Splits (Zone J/K)', 'Min: ${r.bodySlow} | Maj: ${r.bodyFast}'),
        _buildMetricTile('Head Splits (Zone L/M)', 'Min: ${r.headSlow} | Maj: ${r.headFast}'),
        _buildMetricTile('Total Splits Found', '$total', valueColor: total > 0 ? const Color(0xFFEF4444) : const Color(0xFF10B981)),
      ];
    } else if (tName == 'Accuracy Test' || tName == 'Bullet components') {
      return [
        _buildMetricTile('Barrel S.N.', r.barrelSN.isNotEmpty ? r.barrelSN : '-'),
        _buildMetricTile('Velocity Distance', r.velocityDistance.isNotEmpty ? '${r.velocityDistance} m' : '-'),
        _buildMetricTile('Mean Velocity', r.velMean.isNotEmpty ? '${r.velMean} m/s' : '-'),
        _buildMetricTile('Velocity Range (Min / Max / SD)', 'Min: ${r.velMin.isNotEmpty ? r.velMin : "-"} | Max: ${r.velMax.isNotEmpty ? r.velMax : "-"} | SD: ${r.velSD.isNotEmpty ? r.velSD : "-"}'),
        _buildMetricTile('Accuracy SD X', r.accSDX.isNotEmpty ? '${r.accSDX} mm' : '-'),
        _buildMetricTile('Accuracy SD Y', r.accSDY.isNotEmpty ? '${r.accSDY} mm' : '-'),
        _buildMetricTile('Mean Radius (MR)', r.accMeanRadius.isNotEmpty ? '${r.accMeanRadius} mm' : '-'),
        _buildMetricTile('Largest Distance', r.accLargestDistance.isNotEmpty ? '${r.accLargestDistance} mm' : '-'),
      ];
    } else if (tName == 'EPVAT test') {
      final unit = r.epvatPressureUnit.isNotEmpty ? r.epvatPressureUnit : 'bar';
      return [
        _buildMetricTile('Barrel S.N.', r.barrelSN.isNotEmpty ? r.barrelSN : '-'),
        _buildMetricTile('Velocity Distance', r.velocityDistance.isNotEmpty ? '${r.velocityDistance} m' : '-'),
        _buildMetricTile('Cartridge Temperature', r.cartridgeTemp.isNotEmpty ? r.cartridgeTemp : '-'),
        _buildMetricTile('Chamber Press P1 (Mean)', r.epvatMeanPressure.isNotEmpty ? '${r.epvatMeanPressure} $unit' : '-'),
        _buildMetricTile('P1 (Min / Max / SD)', 'Min: ${r.epvatMinPressure.isNotEmpty ? r.epvatMinPressure : "-"} | Max: ${r.epvatMaxPressure.isNotEmpty ? r.epvatMaxPressure : "-"} | SD: ${r.epvatSDPressure.isNotEmpty ? r.epvatSDPressure : "-"}'),
        _buildMetricTile('Port Press P2 (Mean / Max)', 'Mean: ${r.epvatP2MeanPressure.isNotEmpty ? r.epvatP2MeanPressure : "-"} | Max: ${r.epvatP2MaxPressure.isNotEmpty ? r.epvatP2MaxPressure : "-"} $unit'),
        _buildMetricTile('Action Time (Mean)', r.actionTimeMean.isNotEmpty ? '${r.actionTimeMean} ms' : '-'),
        _buildMetricTile('Mean Velocity (+21°C)', r.velMean.isNotEmpty ? '${r.velMean} m/s' : '-'),
      ];
    } else if (tName == 'Function Test') {
      return [
        _buildMetricTile('Rifles / Weapons', r.cyclicRateWeaponType.isNotEmpty ? r.cyclicRateWeaponType : '-'),
        _buildMetricTile('Cartridge Temperature', r.cartridgeTemp.isNotEmpty ? r.cartridgeTemp : '-'),
        _buildMetricTile('Level 1 (Critical)', '${r.functionLevel1}', valueColor: r.functionLevel1 > 0 ? const Color(0xFFEF4444) : Colors.white),
        _buildMetricTile('Level 2 (Major)', '${r.functionLevel2}', valueColor: r.functionLevel2 > 0 ? const Color(0xFFF97316) : Colors.white),
        _buildMetricTile('Level 3 (Minor)', '${r.functionLevel3}', valueColor: r.functionLevel3 > 0 ? const Color(0xFFFBBF24) : Colors.white),
        _buildMetricTile('Level 4', '${r.functionLevel4}', valueColor: const Color(0xFF38BDF8)),
        _buildMetricTile('Total Defects', '${r.defects}', valueColor: r.defects > 0 ? const Color(0xFFEF4444) : const Color(0xFF10B981)),
      ];
    } else if (tName == 'Extraction Force Test') {
      return [
        _buildMetricTile('Test Mode / Type', r.extractionForceType.isNotEmpty ? r.extractionForceType : '-'),
        _buildMetricTile('Min Extraction Force', r.accMinX.isNotEmpty ? '${r.accMinX} N' : '-'),
        _buildMetricTile('Mean Extraction Force', r.accMeanX.isNotEmpty ? '${r.accMeanX} N' : '-'),
        _buildMetricTile('Max Extraction Force', r.accMaxX.isNotEmpty ? '${r.accMaxX} N' : '-'),
      ];
    } else if (tName == 'Primer Sensitivity Test') {
      return [
        _buildMetricTile('Primer Lot', r.primerLot.isNotEmpty ? r.primerLot : (r.lotNo.isNotEmpty ? r.lotNo : '-')),
        _buildMetricTile('Primer Supplier', r.primerSupplier.isNotEmpty ? r.primerSupplier : '-'),
        _buildMetricTile('Avg Insertion Depth', r.primerInsertionDepth.isNotEmpty ? '${r.primerInsertionDepth} mm' : '-'),
        _buildMetricTile('Mean Height (H̄)', r.primerHbar.isNotEmpty ? '${r.primerHbar} cm' : '-'),
        _buildMetricTile('Standard Deviation (SD)', r.primerSD.isNotEmpty ? '${r.primerSD} cm' : '-'),
        _buildMetricTile('All-Fire (H̄+5SD)', r.primerAllFireH.isNotEmpty ? '${r.primerAllFireH} cm' : '-'),
        _buildMetricTile('No-Fire (H̄-2SD)', r.primerNoFireH.isNotEmpty ? '${r.primerNoFireH} cm' : '-'),
      ];
    } else if (tName == 'Propellant Test') {
      final unit = r.epvatPressureUnit.isNotEmpty ? r.epvatPressureUnit : 'bar';
      return [
        _buildMetricTile('Propellant Lot', r.propellantLot.isNotEmpty ? r.propellantLot : (r.lotNo.isNotEmpty ? r.lotNo : '-')),
        _buildMetricTile('Propellant Supplier', r.propellantSupplier.isNotEmpty ? r.propellantSupplier : '-'),
        _buildMetricTile('Propellant Code', r.propellantCode.isNotEmpty ? r.propellantCode : '-'),
        _buildMetricTile('Chamber Press (P1)', r.epvatMeanPressure.isNotEmpty ? '${r.epvatMeanPressure} $unit' : '-'),
        _buildMetricTile('Port Pressure (P2)', r.epvatP2MeanPressure.isNotEmpty ? '${r.epvatP2MeanPressure} $unit' : '-'),
        _buildMetricTile('Mean Velocity', r.velMean.isNotEmpty ? '${r.velMean} m/s' : '-'),
      ];
    } else if (tName == 'Firing Rate Cycle Test') {
      return [
        _buildMetricTile('Weapon Model', r.cyclicRateWeaponType.isNotEmpty ? r.cyclicRateWeaponType : '-'),
        _buildMetricTile('Ammunition Type', r.cyclicRateAmmoType.isNotEmpty ? r.cyclicRateAmmoType : '-'),
        _buildMetricTile('Measured Firing Rate', r.cyclicRateValue.isNotEmpty ? '${r.cyclicRateValue} RPM' : '-'),
        _buildMetricTile('Allowed Rate Range', 'Min: ${r.cyclicRateMin.isNotEmpty ? r.cyclicRateMin : "-"} RPM | Max: ${r.cyclicRateMax.isNotEmpty ? r.cyclicRateMax : "No limit"}'),
      ];
    } else if (tName == 'Terminal Effect Test') {
      final stats = _calculateTerminalEffectStats(r);
      return [
        _buildMetricTile('Barrel S.N.', r.barrelSN.isNotEmpty ? r.barrelSN : '-'),
        _buildMetricTile('Velocity Distance', r.velocityDistance.isNotEmpty ? '${r.velocityDistance} m' : '-'),
        _buildMetricTile('Avg Velocity', stats['avgVel']!),
        _buildMetricTile('Hole > Bullet Dia', stats['hole']!),
        _buildMetricTile('Steel Penetration', stats['steel']!),
        _buildMetricTile('Aluminum Penetration', stats['aluminum']!),
      ];
    }
    return [
      _buildMetricTile('Test Parameters', ReportGenerator.cleanRemarks(r.notes).isNotEmpty ? ReportGenerator.cleanRemarks(r.notes) : '-'),
    ];
  }

  Map<String, String> _calculateTerminalEffectStats(BallisticRecord r) {
    // 1. Average Velocity
    String avgVelStr = '-';
    if (r.terminalVelocity.isNotEmpty) {
      final vParts = r.terminalVelocity
          .split(',')
          .map((s) => double.tryParse(s.trim()))
          .whereType<double>()
          .toList();
      if (vParts.isNotEmpty) {
        final avg = vParts.reduce((a, b) => a + b) / vParts.length;
        avgVelStr = '${avg.toStringAsFixed(1)} m/s';
      } else {
        avgVelStr = '${r.terminalVelocity} m/s';
      }
    } else if (r.velMean.isNotEmpty) {
      avgVelStr = '${r.velMean} m/s';
    }

    final int totalRounds = r.produced > 0 ? r.produced : 30;

    String calcPct(String raw) {
      if (raw.isEmpty) return '-';
      final clean = raw.trim();
      if (clean.contains(',')) {
        final items = clean.split(',').map((s) => s.trim().toLowerCase()).toList();
        final count = items.length;
        final passCount = items.where((s) => s == 'yes' || s == 'pass' || s == '1' || s == 'true').length;
        final pct = count > 0 ? ((passCount / count) * 100).toStringAsFixed(1) : '0';
        final pctDisplay = pct.endsWith('.0') ? pct.substring(0, pct.length - 2) : pct;
        return '$pctDisplay% ($passCount/$count)';
      }
      if (clean.toLowerCase() == 'yes' || clean.toLowerCase() == 'pass') {
        return '100% ($totalRounds/$totalRounds)';
      }
      if (clean.toLowerCase() == 'no' || clean.toLowerCase() == 'fail') {
        return '0% (0/$totalRounds)';
      }
      final fracMatch = RegExp(r'(\d+)\s*/\s*(\d+)').firstMatch(clean);
      if (fracMatch != null) {
        final numVal = double.tryParse(fracMatch.group(1)!) ?? 0;
        final denVal = double.tryParse(fracMatch.group(2)!) ?? totalRounds.toDouble();
        final pct = denVal > 0 ? ((numVal / denVal) * 100).toStringAsFixed(1) : '0';
        final pctDisplay = pct.endsWith('.0') ? pct.substring(0, pct.length - 2) : pct;
        return '$pctDisplay% (${fracMatch.group(1)}/${fracMatch.group(2)})';
      }
      if (clean.contains('%')) return clean;
      return clean;
    }

    return {
      'avgVel': avgVelStr,
      'hole': calcPct(r.terminalHoleDiameter),
      'steel': calcPct(r.terminalSteelPenetration),
      'aluminum': calcPct(r.terminalAluminumPenetration),
    };
  }

  List<Widget> _buildRetestMetricTiles(BallisticRecord r) {
    final m = r.parsedRetestMetrics;
    final tName = r.testName;
    if (tName == 'Waterproof Test') {
      final ms = m['mouthSlow'] as int? ?? 0;
      final mf = m['mouthFast'] as int? ?? 0;
      final ps = m['primerSlow'] as int? ?? 0;
      final pf = m['primerFast'] as int? ?? 0;
      final total = ms + mf + ps + pf;
      return [
        _buildMetricTile('Mouth Leaks (Slow / Fast)', '$ms / $mf'),
        _buildMetricTile('Primer Leaks (Slow / Fast)', '$ps / $pf'),
        _buildMetricTile('Retest Total Leaks', '$total', valueColor: total > 0 ? const Color(0xFFEF4444) : const Color(0xFF10B981)),
      ];
    } else if (tName == 'Residual Stress Test') {
      final ns = m['neckSlow'] as int? ?? 0;
      final nf = m['neckFast'] as int? ?? 0;
      final ss = m['shoulderSlow'] as int? ?? 0;
      final sf = m['shoulderFast'] as int? ?? 0;
      final bs = m['bodySlow'] as int? ?? 0;
      final bf = m['bodyFast'] as int? ?? 0;
      final hs = m['headSlow'] as int? ?? 0;
      final hf = m['headFast'] as int? ?? 0;
      final total = ns + nf + ss + sf + bs + bf + hs + hf;
      return [
        _buildMetricTile('Neck Splits', 'Min: $ns | Maj: $nf'),
        _buildMetricTile('Shoulder Splits', 'Min: $ss | Maj: $sf'),
        _buildMetricTile('Body Splits', 'Min: $bs | Maj: $bf'),
        _buildMetricTile('Head Splits', 'Min: $hs | Maj: $hf'),
        _buildMetricTile('Retest Total Splits', '$total', valueColor: total > 0 ? const Color(0xFFEF4444) : const Color(0xFF10B981)),
      ];
    } else if (tName == 'Accuracy Test' || tName == 'Bullet components') {
      return [
        _buildMetricTile('Retest Mean Radius (MR)', m['accMeanRadius'] != null && m['accMeanRadius'].toString().isNotEmpty ? '${m['accMeanRadius']} mm' : '-'),
        _buildMetricTile('Retest Largest Dist (ES)', m['accLargestDistance'] != null && m['accLargestDistance'].toString().isNotEmpty ? '${m['accLargestDistance']} mm' : '-'),
        _buildMetricTile('Retest SD X', m['accSDX'] != null && m['accSDX'].toString().isNotEmpty ? '${m['accSDX']} mm' : '-'),
        _buildMetricTile('Retest SD Y', m['accSDY'] != null && m['accSDY'].toString().isNotEmpty ? '${m['accSDY']} mm' : '-'),
        _buildMetricTile('Retest Mean Vel', m['velMean'] != null && m['velMean'].toString().isNotEmpty ? '${m['velMean']} m/s' : '-'),
      ];
    } else if (tName == 'EPVAT test' || tName == 'Propellant Test') {
      final unit = r.epvatPressureUnit.isNotEmpty ? r.epvatPressureUnit : 'bar';
      return [
        _buildMetricTile('Retest Chamber P1 (Mean)', m['epvatMeanPressure'] != null && m['epvatMeanPressure'].toString().isNotEmpty ? '${m['epvatMeanPressure']} $unit' : '-'),
        _buildMetricTile('Retest P1 Max', m['epvatMaxPressure'] != null && m['epvatMaxPressure'].toString().isNotEmpty ? '${m['epvatMaxPressure']} $unit' : '-'),
        _buildMetricTile('Retest Port P2 (Mean)', m['epvatP2MeanPressure'] != null && m['epvatP2MeanPressure'].toString().isNotEmpty ? '${m['epvatP2MeanPressure']} $unit' : '-'),
        _buildMetricTile('Retest Action Time', m['actionTimeMean'] != null && m['actionTimeMean'].toString().isNotEmpty ? '${m['actionTimeMean']} ms' : '-'),
        _buildMetricTile('Retest Mean Vel', m['velMean'] != null && m['velMean'].toString().isNotEmpty ? '${m['velMean']} m/s' : '-'),
      ];
    } else if (tName == 'Function Test') {
      final l1 = m['functionLevel1'] as int? ?? 0;
      final l2 = m['functionLevel2'] as int? ?? 0;
      final l3 = m['functionLevel3'] as int? ?? 0;
      final l4 = m['functionLevel4'] as int? ?? 0;
      final total = l1 + l2 + l3 + l4;
      return [
        _buildMetricTile('Retest L1 (Critical)', '$l1', valueColor: l1 > 0 ? const Color(0xFFEF4444) : Colors.white),
        _buildMetricTile('Retest L2 (Major)', '$l2', valueColor: l2 > 0 ? const Color(0xFFF97316) : Colors.white),
        _buildMetricTile('Retest L3 (Minor)', '$l3', valueColor: l3 > 0 ? const Color(0xFFFBBF24) : Colors.white),
        _buildMetricTile('Retest Level 4', '$l4', valueColor: const Color(0xFF38BDF8)),
        _buildMetricTile('Retest Total Defects', '$total', valueColor: total > 0 ? const Color(0xFFEF4444) : const Color(0xFF10B981)),
      ];
    } else if (tName == 'Extraction Force Test') {
      return [
        _buildMetricTile('Retest Min Force', m['accMinX'] != null && m['accMinX'].toString().isNotEmpty ? '${m['accMinX']} N' : '-'),
        _buildMetricTile('Retest Force Type', m['extractionForceType'] != null && m['extractionForceType'].toString().isNotEmpty ? '${m['extractionForceType']}' : '-'),
      ];
    } else if (tName == 'Primer Sensitivity Test') {
      return [
        _buildMetricTile('Retest Mean Height (H̄)', m['primerHbar'] != null && m['primerHbar'].toString().isNotEmpty ? '${m['primerHbar']} cm' : '-'),
        _buildMetricTile('Retest SD', m['primerSD'] != null && m['primerSD'].toString().isNotEmpty ? '${m['primerSD']} cm' : '-'),
        _buildMetricTile('Retest All-Fire', m['primerAllFireH'] != null && m['primerAllFireH'].toString().isNotEmpty ? '${m['primerAllFireH']} cm' : '-'),
        _buildMetricTile('Retest No-Fire', m['primerNoFireH'] != null && m['primerNoFireH'].toString().isNotEmpty ? '${m['primerNoFireH']} cm' : '-'),
      ];
    }
    return [
      _buildMetricTile('Retest Details', r.retestNotes.isNotEmpty ? r.retestNotes : '-'),
    ];
  }

  Widget _buildMetricTile(String label, String value, {Color? valueColor}) {
    return Container(
      constraints: const BoxConstraints(minWidth: 150.0),
      padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 8.0),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(6.0),
        border: Border.all(color: const Color(0xFF334155)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label.toUpperCase(),
            style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 9.5, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 3.0),
          Text(
            value.isNotEmpty ? value : '-',
            style: TextStyle(
              color: valueColor ?? Colors.white,
              fontSize: 12.0,
              fontWeight: FontWeight.bold,
              fontFamily: 'JetBrainsMono',
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCompactMeta(String label, String val, {Color? valColor}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 9.0, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 2.0),
        Text(
          val.isNotEmpty ? val : '-',
          style: TextStyle(
            color: valColor ?? Colors.white,
            fontSize: 12.0,
            fontWeight: FontWeight.bold,
            fontFamily: 'JetBrainsMono',
          ),
        ),
      ],
    );
  }

  String _getRecommendationSentence(BallisticRecord r) {
    final st = r.status.toLowerCase();
    if (st == 'rejected' || st == 'failed') {
      return 'The inspected lot fails to satisfy quality and ballistic specification criteria. The lot is officially REJECTED and quarantined.';
    } else if (st.contains('retest')) {
      return 'Test results indicate marginal quality tolerances. The lot is sentenced to a mandatory RETEST under supervision.';
    } else if (st.contains('pending')) {
      return 'Evaluation in progress. The batch status remains PENDING REVIEW until supervisor verification is complete.';
    } else if (st.contains('condition')) {
      return 'The inspected lot meets operational parameters with accepted variances. The lot is officially APPROVED WITH CONDITION.';
    } else {
      return 'The lot meets all quality and ballistic specifications and is approved for final packaging and shipment.';
    }
  }
}
