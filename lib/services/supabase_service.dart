import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/ballistic_record.dart';

class SupabaseService {

  /// Fetch registered component tests from Supabase component_tests catalog
  static Future<List<Map<String, dynamic>>> fetchComponentTests() async {
    if (!_initialized) {
      final ok = await ensureInitialized();
      if (!ok) return [];
    }
    try {
      final response = await client
          .from('component_tests')
          .select()
          .order('test_name', ascending: true);
      if (response is List) {
        return response.map((e) => Map<String, dynamic>.from(e as Map)).toList();
      }
      return [];
    } catch (e) {
      debugPrint('Supabase fetchComponentTests error: $e');
      return [];
    }
  }

  static const String supabaseUrl = 'https://dygzkvhvuxoukbgtjxfa.supabase.co';
  static const String supabaseAnonKey =
      'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImR5Z3prdmh2dXhvdWtiZ3RqeGZhIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODk1NTAwNjksImV4cCI6MjEwNTEyNjA2OX0.mvd6E8nQ30l-43wXVMEp_ARg2lHgiP3YxzgH9WCJKcU';

  static const String tableName = 'ballistic_records';

  static bool _initialized = false;
  static bool get isInitialized => _initialized;

  static SupabaseClient get client {
    if (!_initialized) {
      throw StateError('Supabase has not been initialized yet.');
    }
    return Supabase.instance.client;
  }

  /// Ensure Supabase client is initialized, retrying if earlier startup timed out
  static Future<bool> ensureInitialized() async {
    if (_initialized) return true;
    try {
      await initialize();
      return _initialized;
    } catch (e) {
      debugPrint('ensureInitialized failed: $e');
      return false;
    }
  }

  /// Initialize Supabase Flutter Client
  static Future<void> initialize() async {
    if (_initialized) return;
    try {
      await Supabase.initialize(
        url: supabaseUrl,
        anonKey: supabaseAnonKey,
        debug: kDebugMode,
      );
      _initialized = true;
      debugPrint('Supabase connection initialized successfully');
    } catch (e) {
      try {
        Supabase.instance.client;
        _initialized = true;
        debugPrint('Supabase client was already active');
        return;
      } catch (_) {}
      debugPrint('Error initializing Supabase: $e');
    }
  }

  /// Check whether Supabase is reachable and table exists
  static Future<bool> isConnected() async {
    if (!_initialized) {
      final ok = await ensureInitialized();
      if (!ok) return false;
    }
    try {
      await client
          .from(tableName)
          .select('id')
          .limit(1);
      return true;
    } catch (e) {
      debugPrint('Supabase connection check failed: $e');
      return false;
    }
  }

  static bool _primerMigrationAttempted = false;

  /// Automatically migrate UNIS GINEX / UNIS "GINIX" lots to UNIS "GINEX" in Supabase
  static Future<void> autoMigratePrimerSuppliers() async {
    if (_primerMigrationAttempted) return;
    _primerMigrationAttempted = true;
    if (!_initialized) {
      final ok = await ensureInitialized();
      if (!ok) return;
    }
    try {
      // 1. Update any ballistic records with primer_supplier containing 'UNIS GIN' to 'UNIS "GINEX"'
      try {
        await client
            .from('ballistic_records')
            .update({'primer_supplier': 'UNIS "GINEX"'})
            .ilike('primer_supplier', '%unis gin%');
      } catch (e) {
        debugPrint('Note on ballistic_records primer migration: $e');
      }

      // 2. Remove legacy admin_primer_suppliers rows and ensure UNIS "GINEX" is present
      try {
        await client
            .from('admin_primer_suppliers')
            .delete()
            .ilike('name', 'UNIS GINEX');
      } catch (_) {}
      try {
        await client
            .from('admin_primer_suppliers')
            .delete()
            .ilike('name', 'UNIS "GINIX"');
      } catch (_) {}
      try {
        await client.from('admin_primer_suppliers').upsert({
          'name': 'UNIS "GINEX"',
          'is_active': true,
        }, onConflict: 'name');
      } catch (_) {}
    } catch (e) {
      debugPrint('Primer migration note: $e');
    }
  }

  /// Map Module + Test Name to its dedicated Supabase table name
  static String getTableName({String module = 'Lot Acceptance Test', String testName = ''}) {
    final bool isComponent = module == 'Component Test';
    final bool isLot = module == 'Lot Acceptance Test';
    final String prefix = isComponent ? 'component' : (isLot ? 'lot_acceptance' : 'daily');

    switch (testName) {
      case 'Propellant Test':
        return 'component_propellant_test';
      case 'Waterproof Test':
        return '${prefix}_waterproof_test';
      case 'Extraction Force Test':
        return '${prefix}_extraction_force_test';
      case 'Accuracy Test':
      case 'Bullet components':
        return '${prefix}_accuracy_test';
      case 'EPVAT test':
        return '${prefix}_epvat_test';
      case 'Function Test':
        return '${prefix}_function_test';
      case 'Residual Stress Test':
        return '${prefix}_residual_stress_test';
      case 'Terminal Effect Test':
        return '${prefix}_terminal_effect_test';
      case 'Firing Rate Cycle Test':
        return '${prefix}_firing_rate_cycle_test';
      case 'Primer Sensitivity Test':
        return isComponent ? 'component_primer_sensitivity_test' : '${prefix}_primer_sensitivity_test';
      default:
        return tableName;
    }
  }

  /// Insert a single BallisticRecord to Supabase (saves to dedicated test table AND master table)
  static Future<BallisticRecord?> insertRecord(BallisticRecord record, {String module = 'Lot Acceptance Test'}) async {
    if (!_initialized) {
      final ok = await ensureInitialized();
      if (!ok) return null;
    }
    try {
      final effectiveModule = record.module.isNotEmpty ? record.module : module;
      final rawMap = record.toSupabaseMap();
      rawMap['module'] = effectiveModule;
      // Remove null or empty id so database generates standard UUID
      if (rawMap['id'] == null || rawMap['id'] == '') {
        rawMap.remove('id');
      }

      // Sanitize upfront to prevent PGRST204 schema cache errors on retest columns
      final sanitized = sanitizeForSupabase(rawMap);

      final dedicatedTable = getTableName(module: effectiveModule, testName: record.testName);

      // 1. Attempt insert into dedicated test table (optional / non-blocking)
      if (dedicatedTable != tableName) {
        try {
          await client.from(dedicatedTable).insert(sanitized);
        } catch (e) {
          debugPrint('Note: dedicated table $dedicatedTable insert note: $e');
          final errStr = e.toString().toLowerCase();
          if (errStr.contains('does not exist') || errStr.contains('pgrst204')) {
            final fallbackMap = Map<String, dynamic>.from(sanitized);
            const newCols = [
              't4_mean', 't4_max', 't4_min', 't4_range', 't4_sd', 't4_rounds',
              'primer_alpha3', 'primer_emax', 'primer_emin', 'primer_drop_table',
              'bullet_supplier', 'bullet_grain_size', 'sample_loading_method', 'sample_received_date'
            ];
            for (final c in newCols) {
              fallbackMap.remove(c);
            }
            try {
              await client.from(dedicatedTable).insert(fallbackMap);
            } catch (_) {}
          }
        }
      }

      // 2. Insert into consolidated master table
      try {
        final response = await client
            .from(tableName)
            .insert(sanitized)
            .select()
            .single();

        return BallisticRecord.fromSupabaseMap(response);
      } catch (e) {
        debugPrint('Master table insert error: $e');
        final errStr = e.toString().toLowerCase();
        if (errStr.contains('does not exist') || errStr.contains('pgrst204')) {
          final fallbackMap = Map<String, dynamic>.from(sanitized);
          const newCols = [
            't4_mean', 't4_max', 't4_min', 't4_range', 't4_sd', 't4_rounds',
            'primer_alpha3', 'primer_emax', 'primer_emin', 'primer_drop_table',
            'bullet_supplier', 'bullet_grain_size', 'sample_loading_method', 'sample_received_date'
          ];
          for (final c in newCols) {
            fallbackMap.remove(c);
          }
          try {
            final fallbackResponse = await client
                .from(tableName)
                .insert(fallbackMap)
                .select()
                .single();
            return BallisticRecord.fromSupabaseMap(fallbackResponse);
          } catch (e2) {
            debugPrint('Fallback master table insert error: $e2');
          }
        }
        return null;
      }
    } catch (e) {
      debugPrint('Error inserting record into Supabase: $e');
      return null;
    }
  }

  /// Sanitize record map for Supabase master table schema
  /// Strips any client-only columns not in remote schema and embeds retest/reference metadata safely in notes
  static Map<String, dynamic> sanitizeForSupabase(Map<String, dynamic> source) {
    final sanitized = Map<String, dynamic>.from(source);
    sanitized.remove('acc_largest_distance');

    final String refNo = (source['reference_no'] ?? source['referenceNo'] ?? '').toString().trim();
    if (refNo.isNotEmpty) {
      final origNotes = (sanitized['notes'] ?? '').toString();
      final tag = '[REF:$refNo]';
      if (!origNotes.contains('[REF:')) {
        sanitized['notes'] = origNotes.isEmpty ? tag : '$origNotes $tag';
      }
    }
    sanitized.remove('reference_no');
    sanitized.remove('referenceNo');

    final String techName = (source['technician_name'] ?? source['technicianName'] ?? '').toString().trim();
    if (techName.isNotEmpty) {
      final origNotes = (sanitized['notes'] ?? '').toString();
      final tag = '[TECH:$techName]';
      if (!origNotes.contains('[TECH:')) {
        sanitized['notes'] = origNotes.isEmpty ? tag : '$origNotes $tag';
      }
    }
    sanitized.remove('technician_name');
    sanitized.remove('technicianName');

    final bool isRetest = source['is_retest'] == true || source['is_retest']?.toString() == '1';
    if (isRetest) {
      final origNotes = (sanitized['notes'] ?? '').toString();
      final op = source['retest_operator'] ?? '';
      final ts = source['retest_timestamp'] ?? '';
      final stat = source['retest_status'] ?? '';
      final origStat = source['original_status'] ?? '';
      final rNotes = source['retest_notes'] ?? '';
      final rProd = source['retest_produced'] ?? 0;
      final rDef = source['retest_defects'] ?? 0;
      final rawMetrics = source['retest_metrics']?.toString() ?? '';
      final rMet = rawMetrics.isNotEmpty ? base64Encode(utf8.encode(rawMetrics)) : '';
      final tag = '[RETEST|op:$op|ts:$ts|stat:$stat|orig:$origStat|notes:$rNotes|prod:$rProd|def:$rDef|met:$rMet]';
      if (!origNotes.contains('[RETEST|')) {
        sanitized['notes'] = origNotes.isEmpty ? tag : '$origNotes $tag';
      }
    }

    final String bSup = (source['bullet_supplier'] ?? source['bulletSupplier'] ?? '').toString().trim();
    final String bGr = (source['bullet_grain_size'] ?? source['bulletGrainSize'] ?? '').toString().trim();
    final String bLoad = (source['sample_loading_method'] ?? source['sampleLoadingMethod'] ?? '').toString().trim();
    final String bRecv = (source['sample_received_date'] ?? source['sampleReceivedDate'] ?? '').toString().trim();
    if (bSup.isNotEmpty || bGr.isNotEmpty || bLoad.isNotEmpty || bRecv.isNotEmpty) {
      final origNotes = (sanitized['notes'] ?? '').toString();
      final cleaned = origNotes.replaceAll(RegExp(r'\s*\[BULLET\|[^\]]*\]'), '').trim();
      final tag = '[BULLET|sup:$bSup|gr:$bGr|load:$bLoad|recv:$bRecv]';
      sanitized['notes'] = cleaned.isEmpty ? tag : '$cleaned $tag';
    }

    final String pA3 = (source['primer_alpha3'] ?? source['primerAlpha3'] ?? '').toString().trim();
    final String pEmax = (source['primer_emax'] ?? source['primerEmax'] ?? '').toString().trim();
    final String pEmin = (source['primer_emin'] ?? source['primerEmin'] ?? '').toString().trim();
    final String pTbl = (source['primer_drop_table'] ?? source['primerDropTable'] ?? '').toString().trim();
    if (pA3.isNotEmpty || pEmax.isNotEmpty || pEmin.isNotEmpty || pTbl.isNotEmpty) {
      final origNotes = (sanitized['notes'] ?? '').toString();
      final cleaned = origNotes.replaceAll(RegExp(r'\s*\[PRIMER_EXTRA\|[^\]]*\]'), '').trim();
      final tblB64 = pTbl.isNotEmpty ? base64Encode(utf8.encode(pTbl)) : '';
      final tag = '[PRIMER_EXTRA|a3:$pA3|emax:$pEmax|emin:$pEmin|tbl:$tblB64]';
      sanitized['notes'] = cleaned.isEmpty ? tag : '$cleaned $tag';
    }

    sanitized.remove('is_retest');
    sanitized.remove('retest_timestamp');
    sanitized.remove('retest_operator');
    sanitized.remove('retest_notes');
    sanitized.remove('retest_status');
    sanitized.remove('original_status');
    sanitized.remove('retest_produced');
    sanitized.remove('retest_defects');
    sanitized.remove('retest_metrics');
    // Strip newer client-side columns not present in remote ballistic_records schema
    // so inserts/updates always succeed cleanly on the first request.
    sanitized.remove('bullet_supplier');
    sanitized.remove('bullet_grain_size');
    sanitized.remove('sample_loading_method');
    sanitized.remove('sample_received_date');
    sanitized.remove('t4_mean');
    sanitized.remove('t4_min');
    sanitized.remove('t4_max');
    sanitized.remove('t4_range');
    sanitized.remove('t4_sd');
    sanitized.remove('t4_rounds');
    sanitized.remove('primer_alpha3');
    sanitized.remove('primer_emax');
    sanitized.remove('primer_emin');
    sanitized.remove('primer_drop_table');
    return sanitized;
  }

  /// Fetch all ballistic records from Supabase
  static Future<List<BallisticRecord>> fetchRecords({
    String? module,
    String? testName,
    String? lotNo,
    String? caliber,
    int limit = 3000,
    bool useDedicatedTable = true,
  }) async {
    if (!_initialized) {
      final ok = await ensureInitialized();
      if (!ok) return [];
    }
    try {
      final targetTable = (useDedicatedTable && module != null && testName != null && testName != 'All')
          ? getTableName(module: module, testName: testName)
          : tableName;

      var query = client.from(targetTable).select();

      if (lotNo != null && lotNo.isNotEmpty && lotNo != 'All') {
        query = query.eq('lot_no', lotNo);
      }
      if (testName != null && testName.isNotEmpty && testName != 'All' && targetTable == tableName) {
        query = query.eq('test_name', testName);
      }
      if (caliber != null && caliber.isNotEmpty && caliber != 'All') {
        query = query.eq('caliber', caliber);
      }
      if (module != null && module.isNotEmpty && targetTable == tableName) {
        if (module == 'Daily Test' || module == 'Daily Test Report') {
          query = query.eq('module', 'Daily Test');
        } else if (module == 'Component Test') {
          query = query.eq('module', 'Component Test');
        } else {
          query = query.or('module.eq.Lot Acceptance Test,module.is.null');
        }
      }

      final response = await query
          .order('created_at', ascending: false)
          .limit(limit);

      final List<dynamic> data = response as List<dynamic>;
      return data
          .map((item) => BallisticRecord.fromSupabaseMap(item as Map<String, dynamic>))
          .toList();
    } catch (e) {
      debugPrint('Error fetching records from Supabase: $e');
      // If querying dedicated table failed, fallback to master table once
      if (useDedicatedTable && module != null && testName != null && testName != 'All') {
        return fetchRecords(
          module: module,
          testName: testName,
          lotNo: lotNo,
          caliber: caliber,
          limit: limit,
          useDedicatedTable: false,
        );
      }
      return [];
    }
  }

  /// Update an existing record in Supabase
  static Future<bool> updateRecord(String id, BallisticRecord record, {String module = 'Lot Acceptance Test'}) async {
    if (!_initialized) {
      final ok = await ensureInitialized();
      if (!ok) return false;
    }
    if (id.isEmpty) return false;
    try {
      final rawMap = record.toSupabaseMap();
      rawMap['module'] = module;
      rawMap.remove('id'); // Don't overwrite primary key
      final map = sanitizeForSupabase(rawMap);

      final dedicatedTable = getTableName(module: module, testName: record.testName);
      if (dedicatedTable != tableName) {
        try {
          await client.from(dedicatedTable).update(map).eq('id', id);
        } catch (e) {
          debugPrint('Note: dedicated table $dedicatedTable update note: $e');
          final errStr = e.toString().toLowerCase();
          if (errStr.contains('does not exist') || errStr.contains('pgrst204')) {
            final fallbackMap = Map<String, dynamic>.from(map);
            const newCols = [
              't4_mean', 't4_max', 't4_min', 't4_range', 't4_sd', 't4_rounds',
              'primer_alpha3', 'primer_emax', 'primer_emin', 'primer_drop_table',
              'bullet_supplier', 'bullet_grain_size', 'sample_loading_method', 'sample_received_date'
            ];
            for (final c in newCols) {
              fallbackMap.remove(c);
            }
            try {
              await client.from(dedicatedTable).update(fallbackMap).eq('id', id);
            } catch (_) {}
          }
        }
      }

      try {
        await client
            .from(tableName)
            .update(map)
            .eq('id', id);
      } catch (e) {
        final errStr = e.toString().toLowerCase();
        if (errStr.contains('does not exist') || errStr.contains('pgrst204')) {
          final fallbackMap = Map<String, dynamic>.from(map);
          const newCols = [
            't4_mean', 't4_max', 't4_min', 't4_range', 't4_sd', 't4_rounds',
            'primer_alpha3', 'primer_emax', 'primer_emin', 'primer_drop_table',
            'bullet_supplier', 'bullet_grain_size', 'sample_loading_method', 'sample_received_date'
          ];
          for (final c in newCols) {
            fallbackMap.remove(c);
          }
          await client
              .from(tableName)
              .update(fallbackMap)
              .eq('id', id);
        } else {
          rethrow;
        }
      }

      if (record.lotNo.isNotEmpty) {
        try {
          await client.from(tableName).update({'status': record.status}).match({
            'lot_no': record.lotNo,
            'test_name': record.testName,
            'caliber': record.caliber,
          });
          if (dedicatedTable != tableName) {
            await client.from(dedicatedTable).update({'status': record.status}).match({
              'lot_no': record.lotNo,
              'test_name': record.testName,
              'caliber': record.caliber,
            });
          }
        } catch (_) {}
      }
      return true;
    } catch (e) {
      debugPrint('Error updating record in Supabase: $e');
      return false;
    }
  }

  /// Delete a record from Supabase by its id or attributes
  static Future<bool> deleteRecord(String id, {String? module, String? testName, String? timestamp, String? lotNo, String? hopperNo}) async {
    if (!_initialized) {
      final ok = await ensureInitialized();
      if (!ok) return false;
    }
    try {
      if (module != null && testName != null) {
        final dedicatedTable = getTableName(module: module, testName: testName);
        if (dedicatedTable != tableName) {
          try {
            if (id.isNotEmpty) {
              await client.from(dedicatedTable).delete().eq('id', id);
            }
            if (timestamp != null && timestamp.isNotEmpty) {
              if (lotNo != null && lotNo.isNotEmpty) {
                await client.from(dedicatedTable).delete().match({'timestamp': timestamp, 'lot_no': lotNo});
              }
              if (hopperNo != null && hopperNo.isNotEmpty) {
                await client.from(dedicatedTable).delete().match({'timestamp': timestamp, 'hopper_no': hopperNo});
              }
            }
          } catch (_) {}
        }
      }

      if (id.isNotEmpty) {
        await client
            .from(tableName)
            .delete()
            .eq('id', id);
      }
      if (timestamp != null && timestamp.isNotEmpty) {
        if (lotNo != null && lotNo.isNotEmpty) {
          await client
              .from(tableName)
              .delete()
              .match({'timestamp': timestamp, 'lot_no': lotNo});
        }
        if (hopperNo != null && hopperNo.isNotEmpty) {
          await client
              .from(tableName)
              .delete()
              .match({'timestamp': timestamp, 'hopper_no': hopperNo});
        }
      }
      return true;
    } catch (e) {
      debugPrint('Error deleting record from Supabase: $e');
      return false;
    }
  }

  /// Fetch set of deleted record IDs and signatures from cloud
  static Future<Set<String>> fetchDeletedRecordsFromCloud() async {
    final deleted = <String>{};
    if (!_initialized) {
      final ok = await ensureInitialized();
      if (!ok) return deleted;
    }

    // 1. Try dedicated admin_control table
    try {
      final res = await client
          .from('admin_control')
          .select('config_value')
          .eq('config_key', 'DELETED_RECORDS')
          .limit(1);
      if (res.isNotEmpty && res[0]['config_value'] != null) {
        final val = res[0]['config_value'];
        if (val is List) {
          deleted.addAll(val.map((e) => e.toString()));
        } else if (val is String && val.isNotEmpty) {
          final decoded = jsonDecode(val);
          if (decoded is List) {
            deleted.addAll(decoded.map((e) => e.toString()));
          }
        }
      }
    } catch (_) {}

    // 2. Try master ballistic_records (SYSTEM_CONFIG -> DELETED_RECORDS)
    try {
      final res = await client
          .from(tableName)
          .select('notes')
          .eq('module', 'SYSTEM_CONFIG')
          .eq('test_name', 'DELETED_RECORDS')
          .order('created_at', ascending: false)
          .limit(1);
      if (res.isNotEmpty && res[0]['notes'] != null) {
        final notesStr = res[0]['notes'] as String;
        if (notesStr.isNotEmpty) {
          final decoded = jsonDecode(notesStr);
          if (decoded is List) {
            deleted.addAll(decoded.map((e) => e.toString()));
          }
        }
      }
    } catch (_) {}

    return deleted;
  }

  /// Record a deleted record's ID and signature to cloud so other clients never resurrect it
  static Future<void> recordCloudDeletion({required String id, required String signature, String? signature2}) async {
    if (!_initialized) {
      final ok = await ensureInitialized();
      if (!ok) return;
    }
    try {
      final existing = await fetchDeletedRecordsFromCloud();
      if (id.isNotEmpty) existing.add(id);
      if (signature.isNotEmpty) existing.add(signature);
      if (signature2 != null && signature2.isNotEmpty) existing.add(signature2);

      // Keep most recent 2000 deletions to avoid unbounded growth
      final listToSave = existing.toList();
      if (listToSave.length > 2000) {
        listToSave.removeRange(0, listToSave.length - 2000);
      }

      // 1. Save to admin_control table
      try {
        await client.from('admin_control').upsert({
          'config_key': 'DELETED_RECORDS',
          'config_value': listToSave,
          'updated_at': DateTime.now().toIso8601String(),
        }, onConflict: 'config_key');
      } catch (_) {}

      // 2. Save to SYSTEM_CONFIG in ballistic_records
      try {
        final jsonStr = jsonEncode(listToSave);
        final existingRow = await client
            .from(tableName)
            .select('id')
            .eq('module', 'SYSTEM_CONFIG')
            .eq('test_name', 'DELETED_RECORDS')
            .limit(1);

        if (existingRow.isNotEmpty) {
          await client.from(tableName).update({
            'notes': jsonStr,
            'timestamp': DateTime.now().toIso8601String(),
          }).eq('id', existingRow[0]['id']);
        } else {
          await client.from(tableName).insert({
            'module': 'SYSTEM_CONFIG',
            'test_name': 'DELETED_RECORDS',
            'operators': 'System',
            'notes': jsonStr,
            'status': 'ACTIVE',
            'timestamp': DateTime.now().toIso8601String(),
          });
        }
      } catch (_) {}
    } catch (e) {
      debugPrint('Error recording cloud deletion: $e');
    }
  }

  static const List<String> dedicatedTestSuffixes = [
    'waterproof_test',
    'extraction_force_test',
    'accuracy_test',
    'epvat_test',
    'function_test',
    'residual_stress_test',
    'terminal_effect_test',
    'firing_rate_cycle_test',
    'primer_sensitivity_test',
    'propellant_test',
  ];

  /// Clear records from Supabase for a specific module or all
  static Future<void> clearAllRecords({String? module}) async {
    if (!_initialized) {
      final ok = await ensureInitialized();
      if (!ok) return;
    }
    try {
      final isDaily = module == 'Daily Test' || module == 'Daily Test Report';
      final isLot = module == 'Lot Acceptance Test';
      final isComponent = module == 'Component Test';

      // 1. Delete from dedicated tables
      final prefixes = <String>[];
      if (module == null || module == 'all') {
        prefixes.addAll(['daily', 'lot_acceptance', 'component']);
      } else if (isDaily) {
        prefixes.add('daily');
      } else if (isLot) {
        prefixes.add('lot_acceptance');
      } else if (isComponent) {
        prefixes.add('component');
      }

      for (var prefix in prefixes) {
        for (var suffix in dedicatedTestSuffixes) {
          final tName = '${prefix}_$suffix';
          try {
            await client.from(tName).delete().neq('created_at', '1970-01-01T00:00:00Z');
          } catch (_) {}
        }
      }

      // 2. Delete from master ballistic_records table
      try {
        if (module == null || module == 'all') {
          await client.from(tableName).delete().neq('created_at', '1970-01-01T00:00:00Z');
        } else if (isDaily) {
          await client.from(tableName).delete().eq('module', 'Daily Test');
        } else if (isLot) {
          try {
            await client.from(tableName).delete().eq('module', 'Lot Acceptance Test');
          } catch (_) {
            await client.from(tableName).delete().neq('created_at', '1970-01-01T00:00:00Z');
          }
        } else if (isComponent) {
          try {
            await client.from(tableName).delete().eq('module', 'Component Test');
          } catch (_) {
            await client.from(tableName).delete().neq('created_at', '1970-01-01T00:00:00Z');
          }
        }
      } catch (e) {
        debugPrint('Notice deleting from master table: $e');
      }
    } catch (e) {
      debugPrint('Error clearing Supabase records: $e');
    }
  }

  /// Realtime stream of records for live collaborative updates
  static Stream<List<BallisticRecord>> streamRecords({int limit = 500}) {
    if (!_initialized) {
      return const Stream.empty();
    }
    return client
        .from(tableName)
        .stream(primaryKey: ['id'])
        .order('created_at', ascending: false)
        .limit(limit)
        .map((maps) => maps.map((m) => BallisticRecord.fromSupabaseMap(m)).toList());
  }

  /// Fetch operators registry from Supabase cloud configuration
  static Future<List<Map<String, String>>?> fetchOperatorsFromCloud() async {
    if (!_initialized) {
      final ok = await ensureInitialized();
      if (!ok) return null;
    }
    // 1. Try dedicated admin_users table first
    try {
      final usersRes = await client.from('admin_users').select().eq('is_active', true);
      if (usersRes.isNotEmpty) {
        return (usersRes as List<dynamic>).map((u) {
          final m = Map<String, dynamic>.from(u as Map);
          return {
            'email': (m['username'] ?? m['email'] ?? '').toString(),
            'password': (m['password_hash'] ?? m['password'] ?? '').toString(),
            'role': (m['role'] ?? 'operator').toString(),
            'name': (m['name'] ?? m['username'] ?? '').toString(),
            'signature_base64': (m['signature_base64'] ?? '').toString(),
          };
        }).toList();
      }
    } catch (_) {}

    // 2. Fallback to master ballistic_records (SYSTEM_CONFIG)
    try {
      final res = await client
          .from(tableName)
          .select('id, notes')
          .eq('module', 'SYSTEM_CONFIG')
          .eq('test_name', 'OPERATORS_REGISTRY')
          .order('created_at', ascending: false)
          .limit(1);

      if (res.isNotEmpty && res[0]['notes'] != null) {
        final notesStr = res[0]['notes'] as String;
        if (notesStr.isNotEmpty) {
          final List<dynamic> decoded = jsonDecode(notesStr);
          return decoded.map((item) => {
            'email': ((item['email'] ?? item['username'] ?? '') as String),
            'password': ((item['password'] ?? '') as String),
            'role': ((item['role'] ?? 'operator') as String),
            'name': ((item['name'] ?? item['email'] ?? '') as String),
            'signature_base64': ((item['signature_base64'] ?? '') as String),
          }).toList();
        }
      }
      return null;
    } catch (e) {
      debugPrint('Error fetching operators from Supabase: $e');
      return null;
    }
  }

  /// Save operators registry to Supabase cloud configuration
  static Future<bool> saveOperatorsToCloud(List<Map<String, String>> operators) async {
    if (!_initialized) {
      final ok = await ensureInitialized();
      if (!ok) return false;
    }
    try {
      // 1. Upsert into dedicated admin_users table
      try {
        final rows = operators.map((op) => {
          'username': op['email'] ?? '',
          'password_hash': op['password'] ?? '',
          'role': op['role'] ?? 'operator',
          'name': op['name'] ?? op['email'] ?? '',
          'is_active': true,
        }).toList();
        await client.from('admin_users').upsert(rows, onConflict: 'username');
      } catch (e) {
        debugPrint('admin_users upsert note: $e');
      }

      // 2. Always sync with master ballistic_records (SYSTEM_CONFIG)
      final jsonString = jsonEncode(operators);
      final existing = await client
          .from(tableName)
          .select('id')
          .eq('module', 'SYSTEM_CONFIG')
          .eq('test_name', 'OPERATORS_REGISTRY')
          .limit(1);

      if (existing.isNotEmpty) {
        final existingId = existing[0]['id'];
        await client.from(tableName).update({
          'notes': jsonString,
          'timestamp': DateTime.now().toIso8601String(),
        }).eq('id', existingId);
      } else {
        await client.from(tableName).insert({
          'module': 'SYSTEM_CONFIG',
          'test_name': 'OPERATORS_REGISTRY',
          'operators': 'System',
          'notes': jsonString,
          'status': 'ACTIVE',
          'timestamp': DateTime.now().toIso8601String(),
        });
      }
      return true;
    } catch (e) {
      debugPrint('Error saving operators to Supabase: $e');
      return false;
    }
  }

  /// Delete operator from Supabase cloud configuration (admin_users table & SYSTEM_CONFIG)
  static Future<bool> deleteOperatorFromCloud(String username) async {
    if (!_initialized) {
      final ok = await ensureInitialized();
      if (!ok) return false;
    }
    try {
      // 1. Delete from admin_users table
      try {
        await client.from('admin_users').delete().eq('username', username);
      } catch (e) {
        debugPrint('admin_users delete note: $e');
      }

      // 2. Update SYSTEM_CONFIG
      final existing = await client
          .from(tableName)
          .select('id, notes')
          .eq('module', 'SYSTEM_CONFIG')
          .eq('test_name', 'OPERATORS_REGISTRY')
          .limit(1);

      if (existing.isNotEmpty && existing[0]['notes'] != null) {
        final existingId = existing[0]['id'];
        final notesStr = existing[0]['notes'] as String;
        if (notesStr.isNotEmpty) {
          final List<dynamic> decoded = jsonDecode(notesStr);
          final updated = decoded
              .where((item) => ((item['email'] ?? item['username'] ?? '') as String).toLowerCase() != username.toLowerCase())
              .toList();
          await client.from(tableName).update({
            'notes': jsonEncode(updated),
            'timestamp': DateTime.now().toIso8601String(),
          }).eq('id', existingId);
        }
      }
      return true;
    } catch (e) {
      debugPrint('Error deleting operator from Supabase: $e');
      return false;
    }
  }

  /// Update an existing operator in Supabase cloud configuration
  static Future<bool> updateOperatorInCloud(String oldUsername, Map<String, String> updatedOp) async {
    if (!_initialized) {
      final ok = await ensureInitialized();
      if (!ok) return false;
    }
    try {
      final newUsername = updatedOp['email'] ?? oldUsername;
      // 1. Update admin_users
      try {
        if (oldUsername.toLowerCase() != newUsername.toLowerCase()) {
          await client.from('admin_users').delete().eq('username', oldUsername);
        }
        await client.from('admin_users').upsert({
          'username': newUsername,
          'password_hash': updatedOp['password'] ?? '',
          'role': updatedOp['role'] ?? 'operator',
          'name': updatedOp['name'] ?? newUsername,
          'is_active': true,
        }, onConflict: 'username');
      } catch (e) {
        debugPrint('admin_users update note: $e');
      }

      // 2. Update SYSTEM_CONFIG
      final existing = await client
          .from(tableName)
          .select('id, notes')
          .eq('module', 'SYSTEM_CONFIG')
          .eq('test_name', 'OPERATORS_REGISTRY')
          .limit(1);

      if (existing.isNotEmpty && existing[0]['notes'] != null) {
        final existingId = existing[0]['id'];
        final notesStr = existing[0]['notes'] as String;
        if (notesStr.isNotEmpty) {
          final List<dynamic> decoded = jsonDecode(notesStr);
          final list = decoded.map((i) => Map<String, String>.from((i as Map).map((k, v) => MapEntry(k.toString(), v.toString())))).toList();
          final idx = list.indexWhere((i) => (i['email'] ?? '').toLowerCase() == oldUsername.toLowerCase());
          if (idx >= 0) {
            list[idx] = updatedOp;
          } else {
            list.add(updatedOp);
          }
          await client.from(tableName).update({
            'notes': jsonEncode(list),
            'timestamp': DateTime.now().toIso8601String(),
          }).eq('id', existingId);
        }
      }
      return true;
    } catch (e) {
      debugPrint('Error updating operator in Supabase: $e');
      return false;
    }
  }

  /// Fetch admin rules from Supabase cloud configuration
  static Future<Map<String, dynamic>?> fetchRulesFromCloud() async {
    if (!_initialized) {
      final ok = await ensureInitialized();
      if (!ok) return null;
    }
    // 1. Try dedicated admin_control table
    try {
      final ctrlRes = await client
          .from('admin_control')
          .select('config_value')
          .eq('config_key', 'ADMIN_RULES')
          .order('updated_at', ascending: false)
          .limit(1);
      if (ctrlRes.isNotEmpty && ctrlRes[0]['config_value'] != null) {
        final val = ctrlRes[0]['config_value'];
        if (val is Map) return Map<String, dynamic>.from(val);
        if (val is String && val.isNotEmpty) {
          return jsonDecode(val) as Map<String, dynamic>;
        }
      }
    } catch (_) {}

    // 2. Fallback to master ballistic_records (SYSTEM_CONFIG)
    try {
      final res = await client
          .from(tableName)
          .select('id, notes')
          .eq('module', 'SYSTEM_CONFIG')
          .eq('test_name', 'ADMIN_RULES')
          .order('created_at', ascending: false)
          .limit(1);

      if (res.isNotEmpty && res[0]['notes'] != null) {
        final notesStr = res[0]['notes'] as String;
        if (notesStr.isNotEmpty) {
          return jsonDecode(notesStr) as Map<String, dynamic>;
        }
      }
      return null;
    } catch (e) {
      debugPrint('Error fetching rules from Supabase: $e');
      return null;
    }
  }

  /// Save admin rules to Supabase cloud configuration
  static Future<bool> saveRulesToCloud(Map<String, dynamic> rules) async {
    if (!_initialized) {
      final ok = await ensureInitialized();
      if (!ok) return false;
    }
    try {
      // 1. Save to dedicated admin_control table if available
      try {
        await client.from('admin_control').upsert({
          'config_key': 'ADMIN_RULES',
          'config_value': rules,
          'updated_at': DateTime.now().toIso8601String(),
        }, onConflict: 'config_key');
      } catch (e) {
        debugPrint('admin_control upsert note: $e');
      }

      // 2. Always sync with master ballistic_records (SYSTEM_CONFIG)
      final jsonString = jsonEncode(rules);
      final existing = await client
          .from(tableName)
          .select('id')
          .eq('module', 'SYSTEM_CONFIG')
          .eq('test_name', 'ADMIN_RULES')
          .limit(1);

      if (existing.isNotEmpty) {
        final existingId = existing[0]['id'];
        await client.from(tableName).update({
          'notes': jsonString,
          'timestamp': DateTime.now().toIso8601String(),
        }).eq('id', existingId);
      } else {
        await client.from(tableName).insert({
          'module': 'SYSTEM_CONFIG',
          'test_name': 'ADMIN_RULES',
          'operators': 'System',
          'notes': jsonString,
          'status': 'ACTIVE',
          'timestamp': DateTime.now().toIso8601String(),
        });
      }

      // 3. Sync granular dedicated input tables for Admin Control
      try {
        await _syncGranularAdminTables(rules);
      } catch (e) {
        debugPrint('Granular admin tables sync note: $e');
      }

      return true;
    } catch (e) {
      debugPrint('Error saving rules to Supabase: $e');
      return false;
    }
  }

  static Future<void> _syncGranularAdminTables(Map<String, dynamic> rules) async {
    // 1. Weapons
    final weapons = rules['weapons'];
    if (weapons is List && weapons.isNotEmpty) {
      for (final w in weapons) {
        if (w is Map) {
          try {
            await client.from('admin_weapons').upsert({
              'category': (w['category'] ?? 'Rifle').toString(),
              'model': (w['model'] ?? w['type'] ?? '').toString(),
              'serial_number': (w['serial'] ?? '').toString(),
              'manufacturer': (w['manufacturer'] ?? '').toString(),
              'round_count': (w['rounds'] is num) ? (w['rounds'] as num).toInt() : 0,
            });
          } catch (_) {}
        }
      }
    }

    // 2. EPVAT Barrels by caliber
    final epvatByCal = rules['epvat_barrels_by_caliber'];
    if (epvatByCal is Map) {
      for (final entry in epvatByCal.entries) {
        final cal = entry.key.toString();
        final list = entry.value;
        if (list is List) {
          for (final b in list) {
            final sn = b.toString().trim();
            if (sn.isNotEmpty) {
              try {
                await client.from('admin_epvat_barrels').upsert({
                  'serial_number': sn,
                  'caliber': cal,
                  'is_active': true,
                }, onConflict: 'serial_number,caliber');
              } catch (_) {}
            }
          }
        }
      }
    }

    // 3. Accuracy Barrels by caliber
    final accByCal = rules['accuracy_barrels_by_caliber'];
    if (accByCal is Map) {
      for (final entry in accByCal.entries) {
        final cal = entry.key.toString();
        final list = entry.value;
        if (list is List) {
          for (final b in list) {
            final sn = b.toString().trim();
            if (sn.isNotEmpty) {
              try {
                await client.from('admin_accuracy_barrels').upsert({
                  'serial_number': sn,
                  'caliber': cal,
                  'is_active': true,
                }, onConflict: 'serial_number,caliber');
              } catch (_) {}
            }
          }
        }
      }
    }

    // 4. GP1 Transducers
    final gp1 = rules['gp1_transducers'] ?? rules['gp_transducers']?['gp1'];
    if (gp1 is List) {
      for (final t in gp1) {
        final sn = t.toString().trim();
        if (sn.isNotEmpty) {
          try {
            await client.from('admin_gp1_transducers').upsert({
              'serial_number': sn,
              'is_active': true,
            }, onConflict: 'serial_number');
          } catch (_) {}
        }
      }
    }

    // 5. GP6 Transducers
    final gp6 = rules['gp6_transducers'] ?? rules['gp6_serials'] ?? rules['gp_transducers']?['gp2'];
    if (gp6 is List) {
      for (final t in gp6) {
        final sn = t.toString().trim();
        if (sn.isNotEmpty) {
          try {
            await client.from('admin_gp6_transducers').upsert({
              'serial_number': sn,
              'is_active': true,
            }, onConflict: 'serial_number');
          } catch (_) {}
        }
      }
    }

    // 6. Suppliers (Propellant and Primer)
    final propSuppliers = rules['propellant_suppliers'];
    if (propSuppliers is List) {
      for (final s in propSuppliers) {
        final name = s.toString().trim();
        if (name.isNotEmpty) {
          try {
            await client.from('admin_propellant_suppliers').upsert({
              'name': name,
              'is_active': true,
            }, onConflict: 'name');
          } catch (_) {}
        }
      }
    }
    final primerSuppliers = rules['primer_suppliers'];
    if (primerSuppliers is List) {
      for (final s in primerSuppliers) {
        final rawName = s.toString().trim();
        final lower = rawName.toLowerCase();
        final name = (lower == 'unis ginex' || lower == 'unis "ginix"' || lower == 'unis ginix' || lower.contains('ginex'))
            ? 'UNIS "GINEX"'
            : rawName;
        if (name.isNotEmpty) {
          try {
            await client.from('admin_primer_suppliers').upsert({
              'name': name,
              'is_active': true,
            }, onConflict: 'name');
          } catch (_) {}
        }
      }
    }
    final bulletSuppliers = rules['bullet_suppliers'];
    if (bulletSuppliers is List) {
      for (final s in bulletSuppliers) {
        final name = s.toString().trim();
        if (name.isNotEmpty) {
          try {
            await client.from('admin_bullet_suppliers').upsert({
              'name': name,
              'is_active': true,
            }, onConflict: 'name');
          } catch (_) {}
        }
      }
    }

    // 7. Sampling Locations
    final locations = rules['sample_locations'];
    if (locations is List) {
      final currentNames = locations.map((e) => e.toString().trim()).where((s) => s.isNotEmpty).toSet();
      for (final name in currentNames) {
        try {
          await client.from('admin_sampling_locations').upsert({
            'location_name': name,
            'is_active': true,
          }, onConflict: 'location_name');
        } catch (_) {}
      }
      try {
        final existing = await client.from('admin_sampling_locations').select('location_name');
        for (final row in existing) {
          final loc = (row['location_name'] ?? '').toString();
          if (loc.isNotEmpty && !currentNames.contains(loc)) {
            await client.from('admin_sampling_locations').delete().eq('location_name', loc);
          }
        }
      } catch (_) {}
    }
  }

  /// Add a sampling location to Supabase
  static Future<bool> addSamplingLocation(String name) async {
    if (!_initialized) {
      final ok = await ensureInitialized();
      if (!ok) return false;
    }
    final trimmed = name.trim();
    if (trimmed.isEmpty) return false;
    try {
      await client.from('admin_sampling_locations').upsert({
        'location_name': trimmed,
        'is_active': true,
      }, onConflict: 'location_name');
      return true;
    } catch (e) {
      debugPrint('Note adding sampling location to cloud: $e');
      return false;
    }
  }

  /// Rename a sampling location in Supabase (updates table and historical records)
  static Future<bool> renameSamplingLocation(String oldName, String newName) async {
    if (!_initialized) {
      final ok = await ensureInitialized();
      if (!ok) return false;
    }
    final oldTrimmed = oldName.trim();
    final newTrimmed = newName.trim();
    if (oldTrimmed.isEmpty || newTrimmed.isEmpty) return false;
    try {
      try {
        await client.from('admin_sampling_locations').update({
          'location_name': newTrimmed,
          'is_active': true,
        }).eq('location_name', oldTrimmed);
      } catch (e) {
        debugPrint('admin_sampling_locations rename note: $e');
      }

      try {
        await client.from(tableName).update({
          'sampling_location': newTrimmed,
        }).eq('sampling_location', oldTrimmed);
      } catch (e) {
        debugPrint('ballistic_records location rename note: $e');
      }

      return true;
    } catch (e) {
      debugPrint('Error renaming sampling location in Supabase: $e');
      return false;
    }
  }

  /// Delete a sampling location from Supabase
  static Future<bool> deleteSamplingLocation(String name) async {
    if (!_initialized) {
      final ok = await ensureInitialized();
      if (!ok) return false;
    }
    final trimmed = name.trim();
    if (trimmed.isEmpty) return false;
    try {
      try {
        await client.from('admin_sampling_locations').delete().eq('location_name', trimmed);
      } catch (e) {
        debugPrint('admin_sampling_locations delete note: $e');
      }
      return true;
    } catch (e) {
      debugPrint('Error deleting sampling location from Supabase: $e');
      return false;
    }
  }

  /// Fetch consumables inventory from Supabase cloud configuration
  static Future<List<Map<String, dynamic>>?> fetchConsumablesFromCloud() async {
    if (!_initialized) {
      final ok = await ensureInitialized();
      if (!ok) return null;
    }
    // 1. Try dedicated consumables_inventory table
    try {
      final invRes = await client.from('consumables_inventory').select();
      if (invRes.isNotEmpty) {
        return (invRes as List<dynamic>).map((e) {
          final m = Map<String, dynamic>.from(e as Map);
          if (m.containsKey('min_safe_threshold')) {
            m['minSafeThreshold'] = m['min_safe_threshold'];
          }
          return m;
        }).toList();
      }
    } catch (_) {}

    // 2. Fallback to master ballistic_records (SYSTEM_CONFIG)
    try {
      final res = await client
          .from(tableName)
          .select('id, notes')
          .eq('module', 'SYSTEM_CONFIG')
          .eq('test_name', 'CONSUMABLES_INVENTORY')
          .order('created_at', ascending: false)
          .limit(1);

      if (res.isNotEmpty && res[0]['notes'] != null) {
        final notesStr = res[0]['notes'] as String;
        if (notesStr.isNotEmpty) {
          final List<dynamic> decoded = jsonDecode(notesStr);
          return decoded.map((e) => Map<String, dynamic>.from(e as Map)).toList();
        }
      }
      return null;
    } catch (e) {
      debugPrint('Error fetching consumables from Supabase: $e');
      return null;
    }
  }

  /// Save consumables inventory to Supabase cloud configuration
  static Future<bool> saveConsumablesToCloud(List<Map<String, dynamic>> items) async {
    if (!_initialized) {
      final ok = await ensureInitialized();
      if (!ok) return false;
    }
    try {
      // 1. Save to dedicated consumables_inventory table if available
      try {
        final rows = items.map((it) => {
          'id': it['id']?.toString() ?? '',
          'name': it['name']?.toString() ?? '',
          'serial': it['serial']?.toString() ?? '',
          'category': it['category']?.toString() ?? '',
          'quantity': it['quantity'] ?? 0,
          'unit': it['unit']?.toString() ?? 'pcs',
          'min_safe_threshold': it['minSafeThreshold'] ?? 0,
          'supplier': it['supplier']?.toString() ?? '',
          'location': it['location']?.toString() ?? '',
          'updated_at': DateTime.now().toIso8601String(),
        }).toList();
        await client.from('consumables_inventory').upsert(rows);
      } catch (e) {
        debugPrint('consumables_inventory upsert note: $e');
      }

      // 2. Always sync with master ballistic_records (SYSTEM_CONFIG)
      final jsonString = jsonEncode(items);
      final existing = await client
          .from(tableName)
          .select('id')
          .eq('module', 'SYSTEM_CONFIG')
          .eq('test_name', 'CONSUMABLES_INVENTORY')
          .limit(1);

      if (existing.isNotEmpty) {
        final existingId = existing[0]['id'];
        await client.from(tableName).update({
          'notes': jsonString,
          'timestamp': DateTime.now().toIso8601String(),
        }).eq('id', existingId);
      } else {
        await client.from(tableName).insert({
          'module': 'SYSTEM_CONFIG',
          'test_name': 'CONSUMABLES_INVENTORY',
          'operators': 'System',
          'notes': jsonString,
          'status': 'ACTIVE',
          'timestamp': DateTime.now().toIso8601String(),
        });
      }
      return true;
    } catch (e) {
      debugPrint('Error saving consumables to Supabase: $e');
      return false;
    }
  }

  /// Fetch Witness Storage Lots from Supabase
  static Future<List<Map<String, dynamic>>?> fetchWitnessLotsFromCloud() async {
    if (!_initialized) {
      final ok = await ensureInitialized();
      if (!ok) return null;
    }
    // 1. Try dedicated witness_storage_lots table
    try {
      final res = await client.from('witness_storage_lots').select().order('created_at', ascending: false);
      if (res.isNotEmpty) {
        return (res as List<dynamic>).map((e) {
          final m = Map<String, dynamic>.from(e as Map);
          return {
            'id': m['id']?.toString() ?? '',
            'lotNo': m['lot_no']?.toString() ?? '',
            'caliber': m['caliber']?.toString() ?? '',
            'initialQty': m['initial_qty'] ?? 0,
            'consumedQty': m['consumed_qty'] ?? 0,
            'remainingQty': m['remaining_qty'] ?? 0,
            'powderLot': m['powder_lot']?.toString() ?? '',
            'powderSupplier': m['powder_supplier']?.toString() ?? '',
            'powderType': m['powder_type']?.toString() ?? '',
            'chargeWeight': m['charge_weight']?.toString() ?? '',
            'primerLot': m['primer_lot']?.toString() ?? '',
            'primerSupplier': m['primer_supplier']?.toString() ?? '',
            'primerType': m['primer_type']?.toString() ?? '',
            'storageLocation': m['storage_location']?.toString() ?? '',
            'registeredBy': m['registered_by']?.toString() ?? '',
            'registeredAt': m['registered_at']?.toString() ?? '',
            'notes': m['notes']?.toString() ?? '',
            'status': m['status']?.toString() ?? 'ACTIVE',
          };
        }).toList();
      }
    } catch (_) {}

    // 2. Fallback to master ballistic_records (SYSTEM_CONFIG)
    try {
      final res = await client
          .from(tableName)
          .select('id, notes')
          .eq('module', 'SYSTEM_CONFIG')
          .eq('test_name', 'WITNESS_STORAGE_LOTS')
          .order('created_at', ascending: false)
          .limit(1);

      if (res.isNotEmpty && res[0]['notes'] != null) {
        final notesStr = res[0]['notes'] as String;
        if (notesStr.isNotEmpty) {
          final List<dynamic> decoded = jsonDecode(notesStr);
          return decoded.map((e) => Map<String, dynamic>.from(e as Map)).toList();
        }
      }
      return null;
    } catch (e) {
      debugPrint('Error fetching witness lots from Supabase: $e');
      return null;
    }
  }

  /// Save Witness Storage Lots to Supabase
  static Future<bool> saveWitnessLotsToCloud(List<Map<String, dynamic>> lots) async {
    if (!_initialized) {
      final ok = await ensureInitialized();
      if (!ok) return false;
    }
    try {
      // 1. Try dedicated table
      try {
        final rows = lots.map((it) => {
          'id': it['id']?.toString() ?? '',
          'lot_no': it['lotNo']?.toString() ?? '',
          'caliber': it['caliber']?.toString() ?? '',
          'initial_qty': it['initialQty'] ?? 0,
          'consumed_qty': it['consumedQty'] ?? 0,
          'remaining_qty': it['remainingQty'] ?? 0,
          'powder_lot': it['powderLot']?.toString() ?? '',
          'powder_supplier': it['powderSupplier']?.toString() ?? '',
          'powder_type': it['powderType']?.toString() ?? '',
          'charge_weight': it['chargeWeight']?.toString() ?? '',
          'primer_lot': it['primerLot']?.toString() ?? '',
          'primer_supplier': it['primerSupplier']?.toString() ?? '',
          'primer_type': it['primerType']?.toString() ?? '',
          'storage_location': it['storageLocation']?.toString() ?? '',
          'registered_by': it['registeredBy']?.toString() ?? '',
          'registered_at': it['registeredAt']?.toString() ?? DateTime.now().toIso8601String(),
          'notes': it['notes']?.toString() ?? '',
          'status': it['status']?.toString() ?? 'ACTIVE',
        }).toList();
        await client.from('witness_storage_lots').upsert(rows);
      } catch (e) {
        debugPrint('witness_storage_lots upsert note: $e');
      }

      // 2. Always sync with master ballistic_records (SYSTEM_CONFIG)
      final jsonString = jsonEncode(lots);
      final existing = await client
          .from(tableName)
          .select('id')
          .eq('module', 'SYSTEM_CONFIG')
          .eq('test_name', 'WITNESS_STORAGE_LOTS')
          .limit(1);

      if (existing.isNotEmpty) {
        final existingId = existing[0]['id'];
        await client.from(tableName).update({
          'notes': jsonString,
          'timestamp': DateTime.now().toIso8601String(),
        }).eq('id', existingId);
      } else {
        await client.from(tableName).insert({
          'module': 'SYSTEM_CONFIG',
          'test_name': 'WITNESS_STORAGE_LOTS',
          'operators': 'System',
          'notes': jsonString,
          'status': 'ACTIVE',
          'timestamp': DateTime.now().toIso8601String(),
        });
      }
      return true;
    } catch (e) {
      debugPrint('Error saving witness lots to Supabase: $e');
      return false;
    }
  }

  /// Fetch Witness Storage Consumptions from Supabase
  static Future<List<Map<String, dynamic>>?> fetchWitnessConsumptionsFromCloud() async {
    if (!_initialized) {
      final ok = await ensureInitialized();
      if (!ok) return null;
    }
    // 1. Try dedicated witness_storage_consumptions table
    try {
      final res = await client.from('witness_storage_consumptions').select().order('created_at', ascending: false);
      if (res.isNotEmpty) {
        return (res as List<dynamic>).map((e) {
          final m = Map<String, dynamic>.from(e as Map);
          return {
            'id': m['id']?.toString() ?? '',
            'lotId': m['lot_id']?.toString() ?? '',
            'lotNo': m['lot_no']?.toString() ?? '',
            'caliber': m['caliber']?.toString() ?? '',
            'quantity': m['quantity'] ?? 0,
            'purpose': m['purpose']?.toString() ?? '',
            'orderRef': m['order_ref']?.toString() ?? '',
            'consumedBy': m['consumed_by']?.toString() ?? '',
            'consumedAt': m['consumed_at']?.toString() ?? '',
            'remainingAfter': m['remaining_after'] ?? 0,
            'notes': m['notes']?.toString() ?? '',
          };
        }).toList();
      }
    } catch (_) {}

    // 2. Fallback to master ballistic_records (SYSTEM_CONFIG)
    try {
      final res = await client
          .from(tableName)
          .select('id, notes')
          .eq('module', 'SYSTEM_CONFIG')
          .eq('test_name', 'WITNESS_STORAGE_CONSUMPTIONS')
          .order('created_at', ascending: false)
          .limit(1);

      if (res.isNotEmpty && res[0]['notes'] != null) {
        final notesStr = res[0]['notes'] as String;
        if (notesStr.isNotEmpty) {
          final List<dynamic> decoded = jsonDecode(notesStr);
          return decoded.map((e) => Map<String, dynamic>.from(e as Map)).toList();
        }
      }
      return null;
    } catch (e) {
      debugPrint('Error fetching witness consumptions from Supabase: $e');
      return null;
    }
  }

  /// Save Witness Storage Consumptions to Supabase
  static Future<bool> saveWitnessConsumptionsToCloud(List<Map<String, dynamic>> consumptions) async {
    if (!_initialized) {
      final ok = await ensureInitialized();
      if (!ok) return false;
    }
    try {
      // 1. Try dedicated table
      try {
        final rows = consumptions.map((it) => {
          'id': it['id']?.toString() ?? '',
          'lot_id': it['lotId']?.toString() ?? '',
          'lot_no': it['lotNo']?.toString() ?? '',
          'caliber': it['caliber']?.toString() ?? '',
          'quantity': it['quantity'] ?? 0,
          'purpose': it['purpose']?.toString() ?? '',
          'order_ref': it['orderRef']?.toString() ?? '',
          'consumed_by': it['consumedBy']?.toString() ?? '',
          'consumed_at': it['consumedAt']?.toString() ?? DateTime.now().toIso8601String(),
          'remaining_after': it['remainingAfter'] ?? 0,
          'notes': it['notes']?.toString() ?? '',
        }).toList();
        await client.from('witness_storage_consumptions').upsert(rows);
      } catch (e) {
        debugPrint('witness_storage_consumptions upsert note: $e');
      }

      // 2. Always sync with master ballistic_records (SYSTEM_CONFIG)
      final jsonString = jsonEncode(consumptions);
      final existing = await client
          .from(tableName)
          .select('id')
          .eq('module', 'SYSTEM_CONFIG')
          .eq('test_name', 'WITNESS_STORAGE_CONSUMPTIONS')
          .limit(1);

      if (existing.isNotEmpty) {
        final existingId = existing[0]['id'];
        await client.from(tableName).update({
          'notes': jsonString,
          'timestamp': DateTime.now().toIso8601String(),
        }).eq('id', existingId);
      } else {
        await client.from(tableName).insert({
          'module': 'SYSTEM_CONFIG',
          'test_name': 'WITNESS_STORAGE_CONSUMPTIONS',
          'operators': 'System',
          'notes': jsonString,
          'status': 'ACTIVE',
          'timestamp': DateTime.now().toIso8601String(),
        });
      }
      return true;
    } catch (e) {
      debugPrint('Error saving witness consumptions to Supabase: $e');
      return false;
    }
  }

  /// Fetch Equipment Issues from Supabase cloud
  static Future<List<Map<String, dynamic>>> loadEquipmentIssues() async {
    if (!_initialized) {
      final ok = await ensureInitialized();
      if (!ok) return [];
    }
    try {
      try {
        final res = await client
            .from('equipment_issues')
            .select()
            .order('created_at', ascending: false);
        if (res.isNotEmpty) {
          return List<Map<String, dynamic>>.from(res.map((row) => {
            'id': row['id']?.toString() ?? '',
            'timestamp': row['timestamp']?.toString() ?? '',
            'date': row['date']?.toString() ?? '',
            'equipment': row['equipment']?.toString() ?? '',
            'title': row['title']?.toString() ?? '',
            'description': row['description']?.toString() ?? '',
            'severity': row['severity']?.toString() ?? 'Minor',
            'status': row['status']?.toString() ?? 'Open',
            'reporter': row['reporter']?.toString() ?? '',
            'actionTaken': row['action_taken']?.toString() ?? '',
          }));
        }
      } catch (e) {
        debugPrint('Dedicated equipment_issues table read note: $e');
      }

      // Fallback: master ballistic_records (SYSTEM_CONFIG)
      final existing = await client
          .from(tableName)
          .select('notes')
          .eq('module', 'SYSTEM_CONFIG')
          .eq('test_name', 'EQUIPMENT_ISSUES')
          .limit(1);

      if (existing.isNotEmpty && existing[0]['notes'] != null) {
        final raw = existing[0]['notes'] as String;
        if (raw.isNotEmpty) {
          final decoded = jsonDecode(raw);
          if (decoded is List) {
            return decoded.map((e) => Map<String, dynamic>.from(e as Map)).toList();
          }
        }
      }
      return [];
    } catch (e) {
      debugPrint('Error loading equipment issues from Supabase: $e');
      return [];
    }
  }

  /// Save / sync Equipment Issues to Supabase cloud
  static Future<bool> saveEquipmentIssues(List<Map<String, dynamic>> issues) async {
    if (!_initialized) {
      final ok = await ensureInitialized();
      if (!ok) return false;
    }
    try {
      // 1. Try dedicated table
      try {
        final rows = issues.map((i) => {
          'id': i['id']?.toString() ?? '',
          'timestamp': i['timestamp']?.toString() ?? '',
          'date': i['date']?.toString() ?? '',
          'equipment': i['equipment']?.toString() ?? '',
          'title': i['title']?.toString() ?? '',
          'description': i['description']?.toString() ?? '',
          'severity': i['severity']?.toString() ?? 'Minor',
          'status': i['status']?.toString() ?? 'Open',
          'reporter': i['reporter']?.toString() ?? '',
          'action_taken': i['actionTaken']?.toString() ?? '',
        }).toList();
        await client.from('equipment_issues').upsert(rows);
      } catch (e) {
        debugPrint('equipment_issues upsert note: $e');
      }

      // 2. Always sync with master ballistic_records (SYSTEM_CONFIG)
      final jsonString = jsonEncode(issues);
      final existing = await client
          .from(tableName)
          .select('id')
          .eq('module', 'SYSTEM_CONFIG')
          .eq('test_name', 'EQUIPMENT_ISSUES')
          .limit(1);

      if (existing.isNotEmpty) {
        final existingId = existing[0]['id'];
        await client.from(tableName).update({
          'notes': jsonString,
          'timestamp': DateTime.now().toIso8601String(),
        }).eq('id', existingId);
      } else {
        await client.from(tableName).insert({
          'module': 'SYSTEM_CONFIG',
          'test_name': 'EQUIPMENT_ISSUES',
          'operators': 'System',
          'notes': jsonString,
          'status': 'ACTIVE',
          'timestamp': DateTime.now().toIso8601String(),
        });
      }
      return true;
    } catch (e) {
      debugPrint('Error saving equipment issues to Supabase: $e');
      return false;
    }
  }
}

