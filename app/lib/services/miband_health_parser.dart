import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

class ParsedMiBandHealth {
  const ParsedMiBandHealth({
    required this.payload,
    required this.summary,
    required this.detectedFormat,
  });

  final Map<String, dynamic> payload;
  final String summary;
  final String detectedFormat;
}

/// Zero-dependency parser for Xiaomi Smart Band / Mi Fitness (小米运动健康),
/// Zepp Life (小米运动), Gadgetbridge, and Health Connect exports (.csv, .json, .zip).
class MiBandHealthParser {
  static const String webhookPayloadTemplate = '''{
  "source": "mi_band",
  "steps": 8600,
  "latest_bpm": 76,
  "resting_bpm": 62,
  "sleep_hours": 7.2,
  "sleep_deep_hours": 1.6,
  "sleep_rem_hours": 1.4,
  "blood_oxygen": 98,
  "stress": 36,
  "active_energy_kcal": 380,
  "exercise_minutes": 30
}''';

  static ParsedMiBandHealth? parseBytes(Uint8List bytes, {String filename = ''}) {
    if (bytes.isEmpty) return null;
    final lowerName = filename.trim().toLowerCase();

    // 1. Standard ZIP archive (PK\x03\x04) — Mi Fitness / Zepp Life export package
    if (bytes.length >= 4 &&
        bytes[0] == 0x50 &&
        bytes[1] == 0x4B &&
        bytes[2] == 0x03 &&
        bytes[3] == 0x04) {
      return _parseZipArchive(bytes);
    }

    // 2. GZip compressed JSON/CSV
    Uint8List plainBytes = bytes;
    if (bytes.length >= 2 && bytes[0] == 0x1F && bytes[1] == 0x8B) {
      try {
        plainBytes = Uint8List.fromList(gzip.decode(bytes));
      } catch (_) {}
    }

    final text = utf8.decode(plainBytes, allowMalformed: true).replaceFirst('\uFEFF', '').trim();
    if (text.isEmpty) return null;

    // 3. JSON payload
    if (lowerName.endsWith('.json') || text.startsWith('{') || text.startsWith('[')) {
      final parsedJson = _parseJsonText(text);
      if (parsedJson != null) return parsedJson;
    }

    // 4. CSV payload (Mi Fitness / Zepp Life)
    return _parseCsvText(text, filename: lowerName);
  }

  static ParsedMiBandHealth? _parseJsonText(String text) {
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map<String, dynamic>) {
        // Check if it's already a rich ExportBundle / Health Auto Export / Mi Band JSON
        final out = Map<String, dynamic>.from(decoded);
        if (!out.containsKey('source')) {
          out['source'] = 'mi_band_json';
        }
        final parts = <String>[];
        if (out['steps'] != null) parts.add('步数 ${out['steps']}');
        if (out['latest_bpm'] != null || out['heart_rate'] != null) {
          parts.add('心率 ${out['latest_bpm'] ?? out['heart_rate']}');
        }
        if (out['sleep_hours'] != null) parts.add('睡眠 ${out['sleep_hours']}h');
        if (out['blood_oxygen'] != null || out['spo2'] != null) {
          parts.add('血氧 ${out['blood_oxygen'] ?? out['spo2']}%');
        }
        if (out['stress'] != null) parts.add('压力 ${out['stress']}');
        return ParsedMiBandHealth(
          payload: out,
          summary: parts.isNotEmpty ? parts.join(' · ') : '已解析 JSON 健康数据包',
          detectedFormat: 'JSON 健康数据',
        );
      }
      if (decoded is List && decoded.isNotEmpty && decoded.last is Map) {
        final last = Map<String, dynamic>.from(decoded.last as Map);
        last.putIfAbsent('source', () => 'mi_band_json');
        return ParsedMiBandHealth(
          payload: last,
          summary: '已提取最新一条 JSON 记录（共 ${decoded.length} 条）',
          detectedFormat: 'JSON 数组',
        );
      }
    } catch (_) {}
    return null;
  }

  static ParsedMiBandHealth? _parseZipArchive(Uint8List zipBytes) {
    final entries = extractZipTextEntries(zipBytes);
    if (entries.isEmpty) return null;

    final merged = <String, dynamic>{'source': 'mi_band_export'};
    final formats = <String>{};
    String newestDate = '';

    void mergeFrom(ParsedMiBandHealth? item) {
      if (item == null) return;
      formats.add(item.detectedFormat);
      final recDate = (item.payload['recorded_at'] ?? '').toString();
      if (recDate.isNotEmpty && (newestDate.isEmpty || recDate.compareTo(newestDate) >= 0)) {
        newestDate = recDate;
        merged['recorded_at'] = recDate;
      }
      for (final entry in item.payload.entries) {
        if (entry.key == 'source' || entry.key == 'recorded_at') continue;
        if (entry.value != null) {
          merged[entry.key] = entry.value;
        }
      }
    }

    for (final e in entries.entries) {
      final name = e.key.toLowerCase();
      if (name.endsWith('.csv')) {
        mergeFrom(_parseCsvText(e.value, filename: name));
      } else if (name.endsWith('.json')) {
        mergeFrom(_parseJsonText(e.value));
      }
    }

    if (merged.length <= 1) return null;
    return ParsedMiBandHealth(
      payload: merged,
      summary: _buildSummary(merged),
      detectedFormat: formats.isEmpty ? '小米手环导出 ZIP' : formats.join(' + '),
    );
  }

  static ParsedMiBandHealth? _parseCsvText(String text, {String filename = ''}) {
    final lines = const LineSplitter()
        .convert(text)
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    if (lines.length < 2) return null;

    final headers = _splitCsvLine(lines.first).map((h) => h.trim().toLowerCase()).toList();
    if (headers.isEmpty) return null;

    // Case A: Mi Fitness (小米运动健康) official aggregated CSV:
    // Columns: Uid, Sid, Key, Time, Value, UpdateTime (where Value is a JSON object string!)
    final keyIdx = headers.indexOf('key');
    final timeIdx = headers.indexOf('time');
    final valIdx = headers.indexOf('value');
    if (keyIdx != -1 && valIdx != -1) {
      return _parseMiFitnessKeyValueCsv(lines.skip(1), keyIdx, timeIdx, valIdx);
    }

    // Case B: Zepp Life / Mi Fit CSVs (ACTIVITY.csv / SLEEP.csv / HEARTRATE_AUTO.csv) or generic tabular CSV
    return _parseTabularHealthCsv(headers, lines.skip(1), filename: filename);
  }

  static ParsedMiBandHealth? _parseMiFitnessKeyValueCsv(
    Iterable<String> dataLines,
    int keyIdx,
    int timeIdx,
    int valIdx,
  ) {
    final out = <String, dynamic>{'source': 'mi_fitness_csv'};
    int bestStepTs = -1;
    int bestHrTs = -1;
    int bestRestTs = -1;
    int bestSleepTs = -1;
    int bestSpo2Ts = -1;
    int bestStressTs = -1;
    int newestTs = -1;

    for (final line in dataLines) {
      final cols = _splitCsvLine(line);
      if (cols.length <= valIdx || cols.length <= keyIdx) continue;
      final key = cols[keyIdx].trim().toLowerCase();
      final ts = (timeIdx != -1 && timeIdx < cols.length)
          ? (int.tryParse(cols[timeIdx].trim()) ?? 0)
          : 0;
      final rawVal = cols[valIdx].trim();
      if (rawVal.isEmpty) continue;

      Map<String, dynamic>? obj;
      if (rawVal.startsWith('{')) {
        try {
          final dec = jsonDecode(rawVal);
          if (dec is Map<String, dynamic>) obj = dec;
        } catch (_) {}
      }

      if (ts > newestTs) newestTs = ts;

      if (key.contains('step') || key == 'steps' || key == 'daily_report') {
        final steps = _numFrom(obj, ['steps', 'step', 'total_steps', 'value']) ?? num.tryParse(rawVal);
        if (steps != null && ts >= bestStepTs) {
          bestStepTs = ts;
          out['steps'] = steps.round();
          final cal = _numFrom(obj, ['calories', 'calorie', 'cal', 'active_calories']);
          if (cal != null) out['active_energy_kcal'] = cal.toDouble();
          final dist = _numFrom(obj, ['distance', 'dist']);
          if (dist != null) out['distance_m'] = dist.round();
        }
      } else if (key.contains('resting') && key.contains('heart')) {
        final rhr = _numFrom(obj, ['bpm', 'rhr', 'avg_rhr', 'resting_hr', 'value']) ?? num.tryParse(rawVal);
        if (rhr != null && rhr > 0 && ts >= bestRestTs) {
          bestRestTs = ts;
          out['resting_bpm'] = rhr.toDouble();
        }
      } else if (key.contains('heart_rate') || key == 'hr' || key == 'heartrate') {
        final avgHr = _numFrom(obj, ['avg_hr', 'avg_bpm', 'avg']);
        final latestHr = _numFrom(obj, ['bpm', 'hr', 'heart_rate', 'value']) ?? avgHr ?? num.tryParse(rawVal);
        if (latestHr != null && latestHr > 0 && ts >= bestHrTs) {
          bestHrTs = ts;
          out['latest_bpm'] = latestHr.toDouble();
          if (avgHr != null && avgHr > 0) out['heart_bpm'] = avgHr.toDouble();
          final maxHr = _numFrom(obj, ['max_hr', 'max_bpm', 'max']);
          final minHr = _numFrom(obj, ['min_hr', 'min_bpm', 'min']);
          if (maxHr != null && maxHr > 0) out['heart_rate_max'] = maxHr.toDouble();
          if (minHr != null && minHr > 0) out['heart_rate_min'] = minHr.toDouble();
        }
      } else if (key.contains('sleep')) {
        final dur = _numFrom(obj, ['duration', 'sleep_duration', 'total_duration', 'total_sleep_time']);
        final deep = _numFrom(obj, ['sleep_deep_duration', 'deep_sleep', 'deep']);
        final light = _numFrom(obj, ['sleep_light_duration', 'light_sleep', 'shallow_sleep', 'core']);
        final rem = _numFrom(obj, ['sleep_rem_duration', 'rem_sleep', 'rem']);
        if ((dur != null || deep != null || light != null) && ts >= bestSleepTs) {
          bestSleepTs = ts;
          if (dur != null && dur > 0) out['sleep_hours'] = dur.toDouble();
          if (deep != null && deep > 0) out['sleep_deep_hours'] = deep.toDouble();
          if (light != null && light > 0) out['sleep_core_hours'] = light.toDouble();
          if (rem != null && rem > 0) out['sleep_rem_hours'] = rem.toDouble();
        }
      } else if (key.contains('spo2') || key.contains('oxygen')) {
        final o2 = _numFrom(obj, ['spo2', 'avg_spo2', 'oxygen', 'value']) ?? num.tryParse(rawVal);
        if (o2 != null && o2 > 0 && ts >= bestSpo2Ts) {
          bestSpo2Ts = ts;
          out['blood_oxygen'] = o2.toDouble();
        }
      } else if (key.contains('stress')) {
        final st = _numFrom(obj, ['stress', 'avg_stress', 'score', 'value']) ?? num.tryParse(rawVal);
        if (st != null && st > 0 && ts >= bestStressTs) {
          bestStressTs = ts;
          out['stress'] = st.round();
        }
      }
    }

    if (out.length <= 1) return null;
    if (newestTs > 1000000000) {
      final dt = DateTime.fromMillisecondsSinceEpoch(
        newestTs > 100000000000 ? newestTs : newestTs * 1000,
      );
      out['recorded_at'] = _formatLocalIso(dt);
    }
    return ParsedMiBandHealth(
      payload: out,
      summary: _buildSummary(out),
      detectedFormat: '小米运动健康 CSV',
    );
  }

  static ParsedMiBandHealth? _parseTabularHealthCsv(
    List<String> headers,
    Iterable<String> dataLines, {
    String filename = '',
  }) {
    final rows = <Map<String, String>>[];
    for (final line in dataLines) {
      final cols = _splitCsvLine(line);
      if (cols.isEmpty) continue;
      final map = <String, String>{};
      for (var i = 0; i < headers.length && i < cols.length; i++) {
        map[headers[i]] = cols[i].trim();
      }
      rows.add(map);
    }
    if (rows.isEmpty) return null;

    // Sort by date/time column if present and take the latest non-empty row
    final dateCol = headers.firstWhere(
      (h) => h == 'date' || h == 'day' || h == 'time' || h == 'timestamp' || h == '日期',
      orElse: () => '',
    );
    if (dateCol.isNotEmpty) {
      rows.sort((a, b) => (a[dateCol] ?? '').compareTo(b[dateCol] ?? ''));
    }

    final latest = rows.last;
    final out = <String, dynamic>{
      'source': filename.contains('zepp') || filename.contains('activity') || filename.contains('sleep')
          ? 'zepp_life_csv'
          : 'mi_band_csv',
    };

    if (dateCol.isNotEmpty && (latest[dateCol] ?? '').isNotEmpty) {
      final timePart = latest['time'] ?? '';
      final rawDate = latest[dateCol]!;
      out['recorded_at'] = (dateCol == 'date' && timePart.isNotEmpty)
          ? '$rawDate $timePart'
          : rawDate;
    }

    void pickNum(List<String> cols, String targetKey, {bool asInt = false}) {
      for (final col in cols) {
        final raw = latest[col];
        if (raw == null || raw.isEmpty) continue;
        final n = num.tryParse(raw.replaceAll(',', ''));
        if (n != null) {
          out[targetKey] = asInt ? n.round() : n.toDouble();
          return;
        }
      }
    }

    pickNum(['steps', 'step', 'totalsteps', '步数'], 'steps', asInt: true);
    pickNum(['calories', 'activecalories', 'kcal', '消耗', '卡路里'], 'active_energy_kcal');
    pickNum(['distance', 'walkdistance', '距离'], 'distance_m', asInt: true);
    pickNum(['heartrate', 'heart_rate', 'bpm', 'hr', '心率'], 'latest_bpm');
    pickNum(['restingheartrate', 'resting_bpm', 'rhr', '静息心率'], 'resting_bpm');
    pickNum(['spo2', 'bloodoxygen', 'blood_oxygen', '血氧'], 'blood_oxygen');
    pickNum(['stress', 'stressscore', '压力'], 'stress', asInt: true);
    pickNum(['exerciseminutes', 'workoutminutes', '锻炼时长'], 'exercise_minutes', asInt: true);

    // Zepp Life SLEEP.csv columns: deepSleepTime, shallowSleepTime, wakeTime, REMTime (in minutes)
    final deepMin = num.tryParse((latest['deepsleeptime'] ?? latest['deepsleep'] ?? '').trim());
    final shallowMin = num.tryParse((latest['shallowsleeptime'] ?? latest['lightsleep'] ?? '').trim());
    final remMin = num.tryParse((latest['remtime'] ?? latest['remsleep'] ?? '').trim());
    if (deepMin != null || shallowMin != null || remMin != null) {
      final totalMin = (deepMin ?? 0) + (shallowMin ?? 0) + (remMin ?? 0);
      if (totalMin > 0) {
        out['sleep_minutes'] = totalMin.toDouble();
        if (deepMin != null && deepMin > 0) out['sleep_deep_hours'] = deepMin.toDouble();
        if (shallowMin != null && shallowMin > 0) out['sleep_core_hours'] = shallowMin.toDouble();
        if (remMin != null && remMin > 0) out['sleep_rem_hours'] = remMin.toDouble();
      }
    } else {
      pickNum(['sleephours', 'sleep_hours', 'sleep', '睡眠', '睡眠时长'], 'sleep_hours');
    }

    if (out.length <= 1 || (out.length == 2 && out.containsKey('recorded_at'))) {
      return null;
    }
    return ParsedMiBandHealth(
      payload: out,
      summary: _buildSummary(out),
      detectedFormat: 'Zepp Life / 手环 CSV',
    );
  }

  /// Minimal pure-Dart ZIP reader supporting STORED (0) and DEFLATE (8) text entries (.csv/.json).
  static Map<String, String> extractZipTextEntries(Uint8List bytes) {
    final result = <String, String>{};
    if (bytes.length < 22) return result;
    final bd = ByteData.sublistView(bytes);

    // Locate End of Central Directory (0x06054b50)
    var eocdOffset = -1;
    final minOffset = (bytes.length - 65557).clamp(0, bytes.length - 22);
    for (var i = bytes.length - 22; i >= minOffset; i--) {
      if (bd.getUint32(i, Endian.little) == 0x06054b50) {
        eocdOffset = i;
        break;
      }
    }
    if (eocdOffset == -1) return result;

    final cdEntries = bd.getUint16(eocdOffset + 10, Endian.little);
    var offset = bd.getUint32(eocdOffset + 16, Endian.little);

    for (var idx = 0; idx < cdEntries && offset + 46 <= bytes.length; idx++) {
      if (bd.getUint32(offset, Endian.little) != 0x02014b50) break;
      final method = bd.getUint16(offset + 10, Endian.little);
      final compSize = bd.getUint32(offset + 20, Endian.little);
      final nameLen = bd.getUint16(offset + 28, Endian.little);
      final extraLen = bd.getUint16(offset + 30, Endian.little);
      final commentLen = bd.getUint16(offset + 32, Endian.little);
      final localHeaderOff = bd.getUint32(offset + 42, Endian.little);

      final nameStart = offset + 46;
      if (nameStart + nameLen > bytes.length) break;
      final name = utf8.decode(bytes.sublist(nameStart, nameStart + nameLen), allowMalformed: true);
      offset = nameStart + nameLen + extraLen + commentLen;

      final lower = name.toLowerCase();
      if (lower.endsWith('/') || (!lower.endsWith('.csv') && !lower.endsWith('.json'))) {
        continue;
      }
      // Guard against huge 20MB+ raw GPS logs inside zip
      if (compSize == 0 || compSize > 8 * 1024 * 1024) continue;
      if (localHeaderOff + 30 > bytes.length) continue;
      if (bd.getUint32(localHeaderOff, Endian.little) != 0x04034b50) continue;

      final lhNameLen = bd.getUint16(localHeaderOff + 26, Endian.little);
      final lhExtraLen = bd.getUint16(localHeaderOff + 28, Endian.little);
      final dataStart = localHeaderOff + 30 + lhNameLen + lhExtraLen;
      if (dataStart + compSize > bytes.length) continue;
      final compSlice = bytes.sublist(dataStart, dataStart + compSize);

      try {
        List<int> raw;
        if (method == 0) {
          raw = compSlice;
        } else if (method == 8) {
          raw = ZLibDecoder(raw: true).convert(compSlice);
        } else {
          continue;
        }
        result[name] = utf8.decode(raw, allowMalformed: true).replaceFirst('\uFEFF', '');
      } catch (_) {}
    }

    return result;
  }

  static num? _numFrom(Map<String, dynamic>? map, List<String> keys) {
    if (map == null) return null;
    for (final k in keys) {
      final v = map[k];
      if (v is num) return v;
      if (v is String) {
        final parsed = num.tryParse(v.trim());
        if (parsed != null) return parsed;
      }
    }
    return null;
  }

  static List<String> _splitCsvLine(String line) {
    final fields = <String>[];
    final buf = StringBuffer();
    var inQuotes = false;
    for (var i = 0; i < line.length; i++) {
      final ch = line[i];
      if (ch == '"') {
        if (inQuotes && i + 1 < line.length && line[i + 1] == '"') {
          buf.write('"');
          i++;
        } else {
          inQuotes = !inQuotes;
        }
      } else if (ch == ',' && !inQuotes) {
        fields.add(buf.toString());
        buf.clear();
      } else {
        buf.write(ch);
      }
    }
    fields.add(buf.toString());
    return fields;
  }

  static String _formatLocalIso(DateTime dt) {
    String pad(int n) => n.toString().padLeft(2, '0');
    final off = dt.timeZoneOffset;
    final sign = off.isNegative ? '-' : '+';
    final oh = pad(off.inHours.abs());
    final om = pad(off.inMinutes.abs() % 60);
    return '${dt.year}-${pad(dt.month)}-${pad(dt.day)}T'
        '${pad(dt.hour)}:${pad(dt.minute)}:${pad(dt.second)}$sign$oh:$om';
  }

  static String _buildSummary(Map<String, dynamic> map) {
    final parts = <String>[];
    if (map['steps'] != null) parts.add('步数 ${map['steps']}');
    if (map['latest_bpm'] != null) parts.add('心率 ${map['latest_bpm']}');
    if (map['resting_bpm'] != null) parts.add('静息 ${map['resting_bpm']}');
    if (map['sleep_hours'] != null || map['sleep_minutes'] != null) {
      final raw = (map['sleep_hours'] ?? map['sleep_minutes']) as num;
      final hrs = raw > 300 ? raw / 3600 : (raw > 24 ? raw / 60 : raw);
      parts.add('睡眠 ${hrs.toStringAsFixed(1)}h');
    }
    if (map['blood_oxygen'] != null) parts.add('血氧 ${map['blood_oxygen']}%');
    if (map['stress'] != null) parts.add('压力 ${map['stress']}');
    if (map['active_energy_kcal'] != null) parts.add('能量 ${map['active_energy_kcal']}kcal');
    return parts.isEmpty ? '已提取健康数据' : parts.join(' · ');
  }
}
