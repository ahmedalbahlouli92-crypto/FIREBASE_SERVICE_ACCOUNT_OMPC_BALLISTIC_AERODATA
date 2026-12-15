import 'package:intl/intl.dart';
import '../models/ballistic_record.dart';

/// Unified, format-agnostic ballistic date parser and normalizer.
///
/// Ensures test reports from previous days are ALWAYS attributed to the
/// test date (`testTime`) rather than the submission timestamp (`DateTime.now()`),
/// regardless of whether the date was typed manually, picked via calendar,
/// or auto-extracted from PDF/Word/image lab reports (ISO, European dot/slash,
/// US slash, or month-name formats).
class BallisticDateParser {
  static const Map<String, int> _monthNames = {
    'jan': 1, 'january': 1,
    'feb': 2, 'february': 2,
    'mar': 3, 'march': 3,
    'apr': 4, 'april': 4,
    'may': 5,
    'jun': 6, 'june': 6,
    'jul': 7, 'july': 7,
    'aug': 8, 'august': 8,
    'sep': 9, 'sept': 9, 'september': 9,
    'oct': 10, 'october': 10,
    'nov': 11, 'november': 11,
    'dec': 12, 'december': 12,
  };

  /// Extract optional time-of-day `(hour, minute, second)` from a string.
  static List<int> _extractTimeParts(String raw) {
    final m = RegExp(
      r'\b(\d{1,2}):(\d{2})(?::(\d{2}))?\s*([AaPp][Mm])?\b',
    ).firstMatch(raw);
    if (m == null) return const [0, 0, 0];
    int h = int.tryParse(m.group(1)!) ?? 0;
    final min = int.tryParse(m.group(2)!) ?? 0;
    final sec = m.group(3) != null ? (int.tryParse(m.group(3)!) ?? 0) : 0;
    final ampm = m.group(4)?.toLowerCase();
    if (ampm == 'pm' && h < 12) h += 12;
    if (ampm == 'am' && h == 12) h = 0;
    if (h < 0 || h > 23 || min < 0 || min > 59 || sec < 0 || sec > 59) {
      return const [0, 0, 0];
    }
    return [h, min, sec];
  }

  static bool _isValidDate(int year, int month, int day) {
    if (year < 2000 || year > 2100) return false;
    if (month < 1 || month > 12) return false;
    if (day < 1 || day > 31) return false;
    final d = DateTime(year, month, day);
    return d.year == year && d.month == month && d.day == day;
  }

  /// Parses an explicit calendar date (and optional time) from [raw].
  /// Returns `null` if [raw] contains no explicit calendar date (e.g., time-only strings).
  /// Never silently falls back to `DateTime.now()`.
  static DateTime? parseDate(String raw, {bool preferDayFirst = true}) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;

    // Strip optional leading weekday name like "Mon, " or "Monday "
    final t = trimmed.replaceFirst(
      RegExp(r'^(?:Mon|Tue|Tues|Wed|Thu|Thur|Thurs|Fri|Sat|Sun)[a-z]*,?\s+', caseSensitive: false),
      '',
    ).trim();

    final timeParts = _extractTimeParts(t);
    final bool hasAmPm = RegExp(r'\b[AaPp][Mm]\b').hasMatch(t);

    // 1. Year-first formats: yyyy-MM-dd, yyyy/MM/dd, yyyy.MM.dd (with optional spaces after dots)
    final ymdMatch = RegExp(r'\b(\d{4})\s*[-/.]\s*(\d{1,2})\s*[-/.]\s*(\d{1,2})\b').firstMatch(t);
    if (ymdMatch != null) {
      final year = int.parse(ymdMatch.group(1)!);
      final month = int.parse(ymdMatch.group(2)!);
      final day = int.parse(ymdMatch.group(3)!);
      if (_isValidDate(year, month, day)) {
        return DateTime(year, month, day, timeParts[0], timeParts[1], timeParts[2]);
      }
    }

    // 2. Day-MonthName-Year: "14 Dec 2026", "14-Dec-2026", "14 Dec, 26", "14. Dec 2026"
    final dMyMatch = RegExp(
      r'\b(\d{1,2})\s*[-/.,\s]+\s*([A-Za-z]{3,9})\.?\s*[-/,\s]+\s*(\d{2,4})\b',
      caseSensitive: false,
    ).firstMatch(t);
    if (dMyMatch != null) {
      final month = _monthNames[dMyMatch.group(2)!.toLowerCase()];
      if (month != null) {
        final day = int.parse(dMyMatch.group(1)!);
        int year = int.parse(dMyMatch.group(3)!);
        if (year < 100) year += 2000;
        if (_isValidDate(year, month, day)) {
          return DateTime(year, month, day, timeParts[0], timeParts[1], timeParts[2]);
        }
      }
    }

    // 3. MonthName-Day-Year: "Dec 14, 2026", "December 14 2026", "Aug 4, 2026"
    final mDyMatch = RegExp(
      r'\b([A-Za-z]{3,9})\.?\s+(\d{1,2})(?:st|nd|rd|th)?\s*,?\s+(\d{2,4})\b',
      caseSensitive: false,
    ).firstMatch(t);
    if (mDyMatch != null) {
      final month = _monthNames[mDyMatch.group(1)!.toLowerCase()];
      if (month != null) {
        final day = int.parse(mDyMatch.group(2)!);
        int year = int.parse(mDyMatch.group(3)!);
        if (year < 100) year += 2000;
        if (_isValidDate(year, month, day)) {
          return DateTime(year, month, day, timeParts[0], timeParts[1], timeParts[2]);
        }
      }
    }

    // 4. Dot-separated numeric (European / Prototypa / Kistler standard: dd.MM.yyyy or dd. MM. yyyy)
    final dotMatch = RegExp(r'\b(\d{1,2})\.\s*(\d{1,2})\.\s*(\d{2,4})\b').firstMatch(t);
    if (dotMatch != null) {
      final a = int.parse(dotMatch.group(1)!);
      final b = int.parse(dotMatch.group(2)!);
      int year = int.parse(dotMatch.group(3)!);
      if (year < 100) year += 2000;
      int day, month;
      if (a > 12) {
        day = a;
        month = b;
      } else if (b > 12) {
        month = a;
        day = b;
      } else {
        // Dot-separated dates are almost universally day-first (dd.MM.yyyy)
        day = a;
        month = b;
      }
      if (_isValidDate(year, month, day)) {
        return DateTime(year, month, day, timeParts[0], timeParts[1], timeParts[2]);
      }
    }

    // 5. Slash or dash numeric: dd/MM/yyyy, M/d/yyyy, dd-MM-yyyy
    final sepMatch = RegExp(r'\b(\d{1,2})\s*([/-])\s*(\d{1,2})\s*\2\s*(\d{2,4})\b').firstMatch(t);
    if (sepMatch != null) {
      final a = int.parse(sepMatch.group(1)!);
      final sep = sepMatch.group(2)!;
      final b = int.parse(sepMatch.group(3)!);
      int year = int.parse(sepMatch.group(4)!);
      if (year < 100) year += 2000;

      int day, month;
      if (a > 12) {
        day = a;
        month = b;
      } else if (b > 12) {
        month = a;
        day = b;
      } else if (sep == '/' && hasAmPm) {
        // App-generated timestamp format is "M/d/yyyy h:mm:ss a" (US month-first)
        month = a;
        day = b;
      } else if (preferDayFirst) {
        day = a;
        month = b;
      } else {
        month = a;
        day = b;
      }
      if (_isValidDate(year, month, day)) {
        return DateTime(year, month, day, timeParts[0], timeParts[1], timeParts[2]);
      }
    }

    // 6. Dart DateTime.tryParse fallback (handles full RFC/ISO with timezone offsets)
    final parsed = DateTime.tryParse(t);
    if (parsed != null && parsed.year >= 2000 && parsed.year <= 2100) {
      return parsed.toLocal();
    }

    return null;
  }

  /// Resolves the authoritative calendar date for a [BallisticRecord].
  /// Strictly prioritizes user-filled / report-extracted `testTime` over `timestamp`.
  static DateTime? resolveRecordDate(BallisticRecord r) {
    final fromTestTime = parseDate(r.testTime, preferDayFirst: true);
    if (fromTestTime != null) return fromTestTime;
    return parseDate(r.timestamp, preferDayFirst: false);
  }

  /// Resolves the calendar date truncated to midnight (year, month, day).
  static DateTime? resolveRecordDay(BallisticRecord r) {
    final d = resolveRecordDate(r);
    if (d == null) return null;
    return DateTime(d.year, d.month, d.day);
  }

  /// Normalizes any recognized date string into canonical `yyyy-MM-dd HH:mm:ss`.
  /// If [raw] has a date but no explicit time-of-day, uses [defaultTime] (or 12:00:00)
  /// so the calendar day is unambiguously preserved across all timezones and parsers.
  static String normalizeToCanonical(String raw, {DateTime? defaultTime}) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final parsed = parseDate(trimmed, preferDayFirst: true);
    if (parsed == null) return trimmed;
    final hasExplicitTime = RegExp(r'\b\d{1,2}:\d{2}').hasMatch(trimmed);
    final dt = hasExplicitTime
        ? parsed
        : DateTime(
            parsed.year,
            parsed.month,
            parsed.day,
            defaultTime?.hour ?? 12,
            defaultTime?.minute ?? 0,
            defaultTime?.second ?? 0,
          );
    return DateFormat('yyyy-MM-dd HH:mm:ss').format(dt);
  }

  /// Builds the `timestamp` string (`M/d/yyyy h:mm:ss a`) anchored to the
  /// user-filled / extracted `testTime` date rather than `DateTime.now()`.
  static String buildTimestampForTestTime(String testTimeRaw, DateTime fallbackNow) {
    final parsed = parseDate(testTimeRaw, preferDayFirst: true);
    if (parsed == null) {
      return DateFormat('M/d/yyyy h:mm:ss a').format(fallbackNow);
    }
    final hasExplicitTime = RegExp(r'\b\d{1,2}:\d{2}').hasMatch(testTimeRaw);
    final dt = hasExplicitTime
        ? parsed
        : DateTime(
            parsed.year,
            parsed.month,
            parsed.day,
            fallbackNow.hour,
            fallbackNow.minute,
            fallbackNow.second,
          );
    return DateFormat('M/d/yyyy h:mm:ss a').format(dt);
  }
}

