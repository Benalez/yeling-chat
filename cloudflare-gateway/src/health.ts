import type { HealthRecord } from "./types";

const HEALTH_CARRY_OVER_FIELDS: (keyof HealthRecord)[] = [
  "steps",
  "sleep_hours",
  "sleep_deep_hours",
  "sleep_rem_hours",
  "sleep_core_hours",
  "resting_bpm",
  "heart_bpm",
  "latest_bpm",
  "heart_rate_max",
  "heart_rate_min",
  "active_energy_kcal",
  "exercise_minutes",
  "distance_m",
  "stress",
  "blood_oxygen",
];

export function coerceOptionalNumber(value: unknown): number | null {
  if (value === null || value === undefined) return null;
  if (typeof value === "boolean") {
    throw new Error("Boolean value is not valid for numeric health metrics");
  }
  let num: number;
  if (typeof value === "number") {
    num = value;
  } else if (typeof value === "string") {
    const text = value.trim();
    if (!text || ["none", "null", "n/a", "--"].includes(text.toLowerCase())) {
      return null;
    }
    const cleaned = text.replace(/,/g, "");
    const match = cleaned.match(
      /^\s*([-+]?\d+(?:\.\d+)?)\s*(?:步|bpm|次\/分|次|小时|h|分钟|min|m|秒|s|千卡|kcal|%)?\s*$/i
    );
    num = Number(match ? match[1] : cleaned);
  } else {
    throw new Error(`Unsupported numeric value: ${String(value)}`);
  }
  if (!Number.isFinite(num)) {
    throw new Error("Health metric must be finite");
  }
  return num;
}

function pad2(n: number): string {
  return String(n).padStart(2, "0");
}

function formatOffsetIso(date: Date, tzOffsetMinutes = 480): string {
  // Default to UTC+8 when no timezone offset is supplied by the caller
  const shifted = new Date(date.getTime() + tzOffsetMinutes * 60_000);
  const sign = tzOffsetMinutes >= 0 ? "+" : "-";
  const absMin = Math.abs(tzOffsetMinutes);
  const oh = pad2(Math.floor(absMin / 60));
  const om = pad2(absMin % 60);
  return (
    `${shifted.getUTCFullYear()}-${pad2(shifted.getUTCMonth() + 1)}-${pad2(shifted.getUTCDate())}` +
    `T${pad2(shifted.getUTCHours())}:${pad2(shifted.getUTCMinutes())}:${pad2(shifted.getUTCSeconds())}` +
    `${sign}${oh}:${om}`
  );
}

export function parseRecordedAt(raw: unknown): { iso: string; dateStr: string } {
  if (typeof raw !== "string" || !raw.trim()) {
    const iso = formatOffsetIso(new Date());
    return { iso, dateStr: iso.slice(0, 10) };
  }
  const text = raw.trim();

  // Explicit ISO with offset: e.g. 2026-11-22T20:56:23+08:00 or 2026-11-22 20:56:23 +0800
  const isoWithTz = text.match(
    /^(\d{4})[-/](\d{1,2})[-/](\d{1,2})[T ](\d{1,2}):(\d{2})(?::(\d{2}))?(?:\.\d+)?\s*([Zz]|[+-]\d{2}:?\d{2})$/
  );
  if (isoWithTz) {
    const [, y, mo, d, h, mi, s = "00", tzRaw] = isoWithTz;
    let tz = tzRaw.toUpperCase();
    if (tz === "Z") {
      // Convert UTC Z timestamps (e.g. Apple HealthKit ExportBundle) into UTC+8 local time
      // so calendar dates (especially 00:00-08:00 Beijing time) and display times stay accurate.
      const utcMs = Date.parse(`${y}-${pad2(Number(mo))}-${pad2(Number(d))}T${pad2(Number(h))}:${pad2(Number(mi))}:${pad2(Number(s))}Z`);
      if (!Number.isNaN(utcMs)) {
        const localIso = formatOffsetIso(new Date(utcMs));
        return { iso: localIso, dateStr: localIso.slice(0, 10) };
      }
      tz = "+00:00";
    } else if (/^[+-]\d{4}$/.test(tz)) {
      tz = `${tz.slice(0, 3)}:${tz.slice(3)}`;
    }
    const dateStr = `${y}-${pad2(Number(mo))}-${pad2(Number(d))}`;
    return {
      iso: `${dateStr}T${pad2(Number(h))}:${pad2(Number(mi))}:${pad2(Number(s))}${tz}`,
      dateStr,
    };
  }

  // Chinese or naive local formats: 2026年11月22日 20:56(:23) or 2026-11-22 20:56
  const localMatch = text.match(
    /^(\d{4})(?:年|[-/])(\d{1,2})(?:月|[-/])(\d{1,2})日?\s*[T ]?(\d{1,2}):(\d{2})(?::(\d{2}))?$/
  );
  if (localMatch) {
    const [, y, mo, d, h, mi, s = "00"] = localMatch;
    const dateStr = `${y}-${pad2(Number(mo))}-${pad2(Number(d))}`;
    return {
      iso: `${dateStr}T${pad2(Number(h))}:${pad2(Number(mi))}:${pad2(Number(s))}+08:00`,
      dateStr,
    };
  }

  // Date only: 2026-11-22
  const dateOnly = text.match(/^(\d{4})[-/](\d{1,2})[-/](\d{1,2})$/);
  if (dateOnly) {
    const [, y, mo, d] = dateOnly;
    const dateStr = `${y}-${pad2(Number(mo))}-${pad2(Number(d))}`;
    return { iso: `${dateStr}T00:00:00+08:00`, dateStr };
  }

  const parsed = Date.parse(text);
  if (!Number.isNaN(parsed)) {
    const iso = formatOffsetIso(new Date(parsed));
    return { iso, dateStr: iso.slice(0, 10) };
  }

  const fallback = formatOffsetIso(new Date());
  return { iso: fallback, dateStr: fallback.slice(0, 10) };
}

function extractHealthAutoExportPayload(rawBody: Record<string, unknown>): Record<string, unknown> {
  const dataBlock = rawBody.data as Record<string, unknown> | undefined;
  if (!dataBlock || typeof dataBlock !== "object" || !Array.isArray(dataBlock.metrics)) {
    return rawBody;
  }

  const parsed: Record<string, unknown> = {
    source: typeof rawBody.source === "string" && rawBody.source.trim()
      ? rawBody.source.trim()
      : "health_auto_export",
  };
  let newestIso = "";

  const trackDate = (rawDate: unknown) => {
    if (typeof rawDate !== "string" || !rawDate.trim()) return;
    const { iso } = parseRecordedAt(rawDate);
    if (!newestIso || iso >= newestIso) {
      newestIso = iso;
    }
  };

  for (const metricRaw of dataBlock.metrics) {
    if (!metricRaw || typeof metricRaw !== "object") continue;
    const metric = metricRaw as Record<string, unknown>;
    const name = String(metric.name ?? "").trim().toLowerCase();
    const units = String(metric.units ?? "").trim().toLowerCase();
    const entries = (Array.isArray(metric.data) ? metric.data : []).filter(
      (e): e is Record<string, unknown> => Boolean(e && typeof e === "object")
    );
    if (entries.length === 0) continue;

    for (const entry of entries) trackDate(entry.date);

    if (name === "step_count" || name === "steps") {
      const dated = entries.map((e) => ({ day: String(e.date ?? "").slice(0, 10), e }));
      const latestDay = dated.map((d) => d.day).filter(Boolean).sort().at(-1) ?? "";
      const dayEntries = dated.filter((d) => !latestDay || d.day === latestDay).map((d) => d.e);
      let total = 0;
      let found = false;
      for (const e of dayEntries) {
        const v = coerceOptionalNumber(e.qty);
        if (v !== null) {
          total += v;
          found = true;
        }
      }
      if (found) parsed.steps = total;
    } else if (name === "active_energy" || name === "active_energy_burned" || name === "active_energy_kcal") {
      const dated = entries.map((e) => ({ day: String(e.date ?? "").slice(0, 10), e }));
      const latestDay = dated.map((d) => d.day).filter(Boolean).sort().at(-1) ?? "";
      const dayEntries = dated.filter((d) => !latestDay || d.day === latestDay).map((d) => d.e);
      let total = 0;
      let found = false;
      for (const e of dayEntries) {
        const v = coerceOptionalNumber(e.qty);
        if (v !== null) {
          total += units === "kj" ? v / 4.184 : v;
          found = true;
        }
      }
      if (found) parsed.active_energy_kcal = total;
    } else if (name === "resting_heart_rate" || name === "resting_bpm") {
      const last = entries[entries.length - 1];
      const v = coerceOptionalNumber(last.qty !== undefined ? last.qty : last.Avg);
      if (v !== null) parsed.resting_bpm = v;
    } else if (name === "heart_rate" || name === "latest_bpm") {
      const last = entries[entries.length - 1];
      const rawVal = last.qty !== undefined ? last.qty : last.Avg !== undefined ? last.Avg : last.Max;
      const v = coerceOptionalNumber(rawVal);
      if (v !== null) parsed.latest_bpm = v;
    } else if (name === "blood_oxygen_saturation" || name === "blood_oxygen" || name === "oxygen_saturation") {
      const last = entries[entries.length - 1];
      const v = coerceOptionalNumber(last.qty);
      if (v !== null) parsed.blood_oxygen = v;
    } else if (name === "sleep_analysis" || name === "sleep") {
      const last = entries[entries.length - 1];
      const rawVal =
        last.totalSleep !== undefined
          ? last.totalSleep
          : last.asleep !== undefined
            ? last.asleep
            : last.qty;
      const v = coerceOptionalNumber(rawVal);
      if (v !== null) {
        if (units.includes("sec") || units === "s") {
          parsed.sleep_seconds = v;
        } else if (units.includes("min") || units === "m") {
          parsed.sleep_minutes = v;
        } else {
          parsed.sleep_hours = v;
        }
      }
    }
  }

  if (newestIso && !parsed.recorded_at) {
    parsed.recorded_at = newestIso;
  }
  return parsed;
}

const KEY_MAP: Record<string, string> = {
  steps: "steps",
  step: "steps",
  totalsteps: "steps",
  stepcount: "steps",
  步数: "steps",
  sleephours: "sleep_hours",
  sleepminutes: "sleep_minutes",
  sleepseconds: "sleep_seconds",
  sleepduration: "sleep_hours",
  totalsleep: "sleep_hours",
  totalsleeptime: "sleep_hours",
  asleep: "sleep_hours",
  asleephours: "sleep_hours",
  sleep: "sleep_hours",
  sleepanalysis: "sleep_hours",
  睡眠: "sleep_hours",
  睡眠时长: "sleep_hours",
  总睡眠: "sleep_hours",
  sleepdeephours: "sleep_deep_hours",
  deepsleep: "sleep_deep_hours",
  deepsleeptime: "sleep_deep_hours",
  deepsleepminutes: "sleep_deep_hours",
  深睡: "sleep_deep_hours",
  深度睡眠: "sleep_deep_hours",
  sleepremhours: "sleep_rem_hours",
  remsleep: "sleep_rem_hours",
  remsleeptime: "sleep_rem_hours",
  remsleepminutes: "sleep_rem_hours",
  快速眼动: "sleep_rem_hours",
  rem睡眠: "sleep_rem_hours",
  sleepcorehours: "sleep_core_hours",
  lightsleep: "sleep_core_hours",
  lightsleeptime: "sleep_core_hours",
  lightsleepminutes: "sleep_core_hours",
  coresleep: "sleep_core_hours",
  浅睡: "sleep_core_hours",
  浅度睡眠: "sleep_core_hours",
  核心睡眠: "sleep_core_hours",
  restingbpm: "resting_bpm",
  restinghr: "resting_bpm",
  rhr: "resting_bpm",
  restingheartrate: "resting_bpm",
  静息心率: "resting_bpm",
  heartbpm: "heart_bpm",
  avghr: "heart_bpm",
  heartrateavg: "heart_bpm",
  avgheartrate: "heart_bpm",
  averageheartrate: "heart_bpm",
  平均心率: "heart_bpm",
  heartratemax: "heart_rate_max",
  maxhr: "heart_rate_max",
  maxheartrate: "heart_rate_max",
  最高心率: "heart_rate_max",
  heartratemin: "heart_rate_min",
  minhr: "heart_rate_min",
  minheartrate: "heart_rate_min",
  最低心率: "heart_rate_min",
  latestbpm: "latest_bpm",
  currenthr: "latest_bpm",
  currentbpm: "latest_bpm",
  hr: "latest_bpm",
  heartrate: "latest_bpm",
  bpm: "latest_bpm",
  心率: "latest_bpm",
  最新心率: "latest_bpm",
  activeenergykcal: "active_energy_kcal",
  activeenergy: "active_energy_kcal",
  activeenergyburned: "active_energy_kcal",
  activecalories: "active_energy_kcal",
  caloriesburned: "active_energy_kcal",
  calories: "active_energy_kcal",
  cal: "active_energy_kcal",
  kcal: "active_energy_kcal",
  消耗: "active_energy_kcal",
  卡路里: "active_energy_kcal",
  活动能量: "active_energy_kcal",
  exerciseminutes: "exercise_minutes",
  appleexercisetime: "exercise_minutes",
  workoutminutes: "exercise_minutes",
  中高强度: "exercise_minutes",
  锻炼分钟: "exercise_minutes",
  锻炼时长: "exercise_minutes",
  distance: "distance_m",
  distancem: "distance_m",
  walkdistance: "distance_m",
  距离: "distance_m",
  步行距离: "distance_m",
  stress: "stress",
  stressscore: "stress",
  stresslevel: "stress",
  avgstress: "stress",
  压力: "stress",
  压力值: "stress",
  bloodoxygen: "blood_oxygen",
  oxygen: "blood_oxygen",
  bloodoxygensaturation: "blood_oxygen",
  oxygensaturation: "blood_oxygen",
  spo2: "blood_oxygen",
  血氧: "blood_oxygen",
  血氧饱和度: "blood_oxygen",
};

const DATE_KEYS = new Set([
  "recordedat",
  "exportedat",
  "generatedat",
  "date",
  "timestamp",
  "time",
  "day",
  "daykey",
  "updatedat",
]);

function daySortKey(item: Record<string, unknown>): string {
  return String(item.dayKey ?? item.date ?? item.dayStart ?? item.recorded_at ?? "");
}

function parseSleepStagesArray(rawStages: unknown): {
  sleep_seconds?: number;
  sleep_deep_hours?: number;
  sleep_rem_hours?: number;
  sleep_core_hours?: number;
} {
  if (!Array.isArray(rawStages) || rawStages.length === 0) return {};
  let totalAsleepSec = 0;
  let deepSec = 0;
  let remSec = 0;
  let coreSec = 0;
  let foundAsleep = false;

  for (const item of rawStages) {
    if (!item || typeof item !== "object" || Array.isArray(item)) continue;
    const rec = item as Record<string, unknown>;
    const stage = String(rec.stage ?? rec.type ?? rec.value ?? "")
      .trim()
      .toLowerCase()
      .replace(/[^a-z0-9_]/g, "");
    if (stage === "awake" || stage === "inbed" || stage === "in_bed") continue;

    let sec = coerceOptionalNumber(rec.seconds ?? rec.durationSeconds ?? rec.duration);
    if (sec === null) {
      const mins = coerceOptionalNumber(rec.minutes);
      if (mins !== null) sec = mins * 60;
    }
    if (sec === null) {
      const hrs = coerceOptionalNumber(rec.hours);
      if (hrs !== null) sec = hrs * 3600;
    }
    if (sec === null || sec <= 0) continue;

    totalAsleepSec += sec;
    foundAsleep = true;
    if (stage.includes("deep")) deepSec += sec;
    else if (stage.includes("rem")) remSec += sec;
    else if (stage.includes("core") || stage.includes("light")) coreSec += sec;
  }

  if (!foundAsleep) return {};
  return {
    sleep_seconds: totalAsleepSec,
    ...(deepSec > 0 ? { sleep_deep_hours: roundTo(deepSec / 3600, 2) } : {}),
    ...(remSec > 0 ? { sleep_rem_hours: roundTo(remSec / 3600, 2) } : {}),
    ...(coreSec > 0 ? { sleep_core_hours: roundTo(coreSec / 3600, 2) } : {}),
  };
}

function extractLatestMetricsFromSamples(
  rawSamples: unknown,
  targetDayKey: string
): { latest_bpm?: number; blood_oxygen?: number; resting_bpm?: number; recorded_at?: string } {
  if (!Array.isArray(rawSamples) || rawSamples.length === 0) return {};
  const out: { latest_bpm?: number; blood_oxygen?: number; resting_bpm?: number; recorded_at?: string } = {};
  let latestHrTs = "";
  let latestO2Ts = "";
  let latestRestTs = "";
  let newestSampleTs = "";

  for (const item of rawSamples) {
    if (!item || typeof item !== "object" || Array.isArray(item)) continue;
    const rec = item as Record<string, unknown>;
    const metric = String(rec.metric ?? rec.type ?? rec.name ?? rec.identifier ?? "")
      .trim()
      .toLowerCase()
      .replace(/[^a-z0-9]/g, "");
    const rawVal = rec.value ?? rec.qty ?? rec.avg ?? rec.Avg;
    const rawTs = String(rec.endDate ?? rec.end ?? rec.date ?? rec.timestamp ?? rec.startDate ?? rec.start ?? "").trim();

    let isoTs = "";
    if (rawTs) {
      const parsedTs = parseRecordedAt(rawTs);
      isoTs = parsedTs.iso;
      if (!targetDayKey || parsedTs.dateStr === targetDayKey) {
        if (!newestSampleTs || isoTs >= newestSampleTs) {
          newestSampleTs = isoTs;
        }
      }
    }

    let numVal: number | null = null;
    try {
      numVal = coerceOptionalNumber(rawVal);
    } catch {
      numVal = null;
    }
    if (numVal === null) continue;

    if (metric.includes("restingheartrate") || metric === "restingbpm") {
      if (!latestRestTs || isoTs >= latestRestTs) {
        latestRestTs = isoTs;
        out.resting_bpm = numVal;
      }
    } else if (metric === "heartrate" || metric.endsWith("heartrate") || metric === "bpm") {
      if (!latestHrTs || isoTs >= latestHrTs) {
        latestHrTs = isoTs;
        out.latest_bpm = numVal;
      }
    } else if (
      metric.includes("bloodoxygen") ||
      metric.includes("oxygensaturation") ||
      metric === "spo2"
    ) {
      if (!latestO2Ts || isoTs >= latestO2Ts) {
        latestO2Ts = isoTs;
        out.blood_oxygen = numVal;
      }
    }
  }

  if (newestSampleTs) {
    out.recorded_at = newestSampleTs;
  }
  return out;
}

export function extractGenericHealthPayload(rawAny: unknown): Record<string, unknown> {
  let target = rawAny;
  if (Array.isArray(target)) {
    const dicts = target.filter((i): i is Record<string, unknown> => Boolean(i && typeof i === "object" && !Array.isArray(i)));
    if (dicts.length === 0) return {};
    dicts.sort((a, b) => daySortKey(a).localeCompare(daySortKey(b)));
    target = dicts[dicts.length - 1];
  }

  if (!target || typeof target !== "object" || Array.isArray(target)) {
    return {};
  }

  const obj = target as Record<string, unknown>;
  const dataBlock = obj.data;
  if (dataBlock && typeof dataBlock === "object" && !Array.isArray(dataBlock) && Array.isArray((dataBlock as Record<string, unknown>).metrics)) {
    return extractHealthAutoExportPayload(obj);
  }

  let candidate: Record<string, unknown> = { ...obj };
  let isExportBundle = false;
  let bundleDayKey = "";

  for (const wrapperKey of ["payload", "summary", "metrics", "health"]) {
    const nested = candidate[wrapperKey];
    if (nested && typeof nested === "object" && !Array.isArray(nested)) {
      const rest = { ...candidate };
      delete rest[wrapperKey];
      candidate = { ...(nested as Record<string, unknown>), ...rest };
    }
  }
  for (const listKey of ["days", "records", "entries", "data"]) {
    const seq = candidate[listKey];
    if (Array.isArray(seq)) {
      const dicts = seq.filter((i): i is Record<string, unknown> => Boolean(i && typeof i === "object" && !Array.isArray(i)));
      if (dicts.length > 0) {
        dicts.sort((a, b) => daySortKey(a).localeCompare(daySortKey(b)));
        const latestItem = dicts[dicts.length - 1];
        if (
          listKey === "days" &&
          ("dayKey" in latestItem || "sleepStages" in latestItem || "heartRateAvg" in latestItem)
        ) {
          isExportBundle = true;
          bundleDayKey = String(latestItem.dayKey ?? "").trim();
        }
        candidate = { ...candidate, ...latestItem };
      }
    }
  }

  if (Array.isArray(candidate.metrics)) {
    const rest = { ...candidate };
    delete rest.metrics;
    return extractHealthAutoExportPayload({ data: { metrics: candidate.metrics }, ...rest });
  }

  const normKey = (k: string) => k.trim().toLowerCase().replace(/[^a-z0-9\u4e00-\u9fff]/g, "");
  const flat: Record<string, unknown> = {};

  if (isExportBundle && !(typeof candidate.source === "string" && candidate.source.trim())) {
    flat.source = "apple_watch_export";
  }

  // Parse ExportBundle sleepStages (excludes awake / inBed)
  if (Array.isArray(candidate.sleepStages)) {
    const sleepInfo = parseSleepStagesArray(candidate.sleepStages);
    if (sleepInfo.sleep_seconds !== undefined) flat.sleep_seconds = sleepInfo.sleep_seconds;
    if (sleepInfo.sleep_deep_hours !== undefined) flat.sleep_deep_hours = sleepInfo.sleep_deep_hours;
    if (sleepInfo.sleep_rem_hours !== undefined) flat.sleep_rem_hours = sleepInfo.sleep_rem_hours;
    if (sleepInfo.sleep_core_hours !== undefined) flat.sleep_core_hours = sleepInfo.sleep_core_hours;
  }

  // Extract latest heartRate / bloodOxygen / timestamp from ExportBundle samples array if present
  if (Array.isArray(obj.samples)) {
    const sampleMetrics = extractLatestMetricsFromSamples(obj.samples, bundleDayKey);
    if (sampleMetrics.latest_bpm !== undefined) flat.latest_bpm = sampleMetrics.latest_bpm;
    if (sampleMetrics.blood_oxygen !== undefined) flat.blood_oxygen = sampleMetrics.blood_oxygen;
    if (sampleMetrics.resting_bpm !== undefined && candidate.restingHeartRate === undefined) {
      flat.resting_bpm = sampleMetrics.resting_bpm;
    }
    if (sampleMetrics.recorded_at) {
      flat.recorded_at = sampleMetrics.recorded_at;
    }
  }
  // Prefer top-level exportedAt / generatedAt when it falls on the same latest day
  const exportedRaw = String(obj.exportedAt ?? obj.generatedAt ?? "").trim();
  if (exportedRaw) {
    const expParsed = parseRecordedAt(exportedRaw);
    if (!bundleDayKey || expParsed.dateStr === bundleDayKey) {
      flat.recorded_at = expParsed.iso;
    }
  }

  for (const [k, v] of Object.entries(candidate)) {
    const nk = normKey(k);
    if (k === "source" && typeof v === "string" && v.trim()) {
      flat.source = v.trim();
    } else if (DATE_KEYS.has(nk) && typeof v === "string" && v.trim() && !("recorded_at" in flat)) {
      const trimmedDate = v.trim();
      if (nk === "daykey" && /^\d{4}-\d{2}-\d{2}$/.test(trimmedDate)) {
        const todayIso = formatOffsetIso(new Date());
        flat.recorded_at = trimmedDate === todayIso.slice(0, 10) ? todayIso : `${trimmedDate}T23:59:59+08:00`;
      } else {
        flat.recorded_at = trimmedDate;
      }
    } else if (nk in KEY_MAP) {
      const targetKey = KEY_MAP[nk];
      let val: unknown = v;
      if (v && typeof v === "object" && !Array.isArray(v)) {
        const vo = v as Record<string, unknown>;
        val =
          vo.totalSleep ??
          vo.asleep_hours ??
          vo.asleep ??
          vo.hours ??
          vo.qty ??
          vo.Avg ??
          vo.avg ??
          vo.value;
      } else if (Array.isArray(v) && v.length > 0) {
        const last = v[v.length - 1];
        if (last && typeof last === "object" && !Array.isArray(last)) {
          const lo = last as Record<string, unknown>;
          val = lo.qty ?? lo.value ?? lo.Avg;
        } else {
          val = last;
        }
      }
      if (val !== undefined && val !== null && !(targetKey in flat)) {
        flat[targetKey] = val;
      }
    }
  }

  if (flat.latest_bpm === undefined && flat.heart_bpm !== undefined) {
    flat.latest_bpm = flat.heart_bpm;
  }
  return flat;
}

function roundTo(n: number, digits: number): number {
  const factor = 10 ** digits;
  return Math.round(n * factor) / factor;
}

function normalizeDurationToHours(val: number | null): number | null {
  if (val === null) return null;
  if (val > 300) return roundTo(val / 3600, 2);
  if (val > 24) return roundTo(val / 60, 2);
  return roundTo(val, 2);
}

function normalizeSleepHours(raw: {
  sleep_hours: number | null;
  sleep_minutes: number | null;
  sleep_seconds: number | null;
}): number | null {
  if (raw.sleep_seconds !== null) return roundTo(raw.sleep_seconds / 3600, 2);
  if (raw.sleep_minutes !== null) return roundTo(raw.sleep_minutes / 60, 2);
  if (raw.sleep_hours !== null) {
    return normalizeDurationToHours(raw.sleep_hours);
  }
  return null;
}

function assertRange(name: string, val: number | null, min: number, max: number, strictMin = false): void {
  if (val === null) return;
  if ((strictMin ? val <= min : val < min) || val > max) {
    throw new Error(`${name} out of valid range: ${val}`);
  }
}

export async function gunzipIfNeeded(bytes: Uint8Array, contentEncoding: string): Promise<Uint8Array> {
  const isGzip =
    contentEncoding.toLowerCase().includes("gzip") ||
    (bytes.length >= 2 && bytes[0] === 0x1f && bytes[1] === 0x8b);
  if (!isGzip) return bytes;

  const ds = new DecompressionStream("gzip");
  const writer = ds.writable.getWriter();
  await writer.write(bytes);
  await writer.close();
  const out = await new Response(ds.readable).arrayBuffer();
  return new Uint8Array(out);
}

export function normalizeAndMergeHealth(
  rawAny: unknown,
  existing: HealthRecord | null
): { isTestPing: boolean; health: HealthRecord | null } {
  const flat = extractGenericHealthPayload(rawAny);

  const steps = coerceOptionalNumber(flat.steps);
  const sleep_hours = coerceOptionalNumber(flat.sleep_hours);
  const sleep_minutes = coerceOptionalNumber(flat.sleep_minutes);
  const sleep_seconds = coerceOptionalNumber(flat.sleep_seconds);
  const sleep_deep_hours = coerceOptionalNumber(flat.sleep_deep_hours);
  const sleep_rem_hours = coerceOptionalNumber(flat.sleep_rem_hours);
  const sleep_core_hours = coerceOptionalNumber(flat.sleep_core_hours);
  const resting_bpm = coerceOptionalNumber(flat.resting_bpm);
  const heart_bpm = coerceOptionalNumber(flat.heart_bpm);
  const latest_bpm = coerceOptionalNumber(flat.latest_bpm);
  const heart_rate_max = coerceOptionalNumber(flat.heart_rate_max);
  const heart_rate_min = coerceOptionalNumber(flat.heart_rate_min);
  const active_energy_kcal = coerceOptionalNumber(flat.active_energy_kcal);
  const exercise_minutes = coerceOptionalNumber(flat.exercise_minutes);
  const distance_m = coerceOptionalNumber(flat.distance_m);
  const stress = coerceOptionalNumber(flat.stress);
  const blood_oxygen = coerceOptionalNumber(flat.blood_oxygen);

  assertRange("steps", steps, 0, 500_000);
  assertRange("sleep_hours", sleep_hours, 0, 864_000);
  assertRange("sleep_minutes", sleep_minutes, 0, 14_400);
  assertRange("sleep_seconds", sleep_seconds, 0, 864_000);
  assertRange("resting_bpm", resting_bpm, 0, 300, true);
  assertRange("heart_bpm", heart_bpm, 0, 300, true);
  assertRange("latest_bpm", latest_bpm, 0, 300, true);
  assertRange("heart_rate_max", heart_rate_max, 0, 300, true);
  assertRange("heart_rate_min", heart_rate_min, 0, 300, true);
  assertRange("active_energy_kcal", active_energy_kcal, 0, 100_000);
  assertRange("exercise_minutes", exercise_minutes, 0, 1440);
  assertRange("distance_m", distance_m, 0, 500_000);
  assertRange("stress", stress, 0, 100);
  assertRange("blood_oxygen", blood_oxygen, 0, 100);

  const normDeep = normalizeDurationToHours(sleep_deep_hours);
  const normRem = normalizeDurationToHours(sleep_rem_hours);
  const normCore = normalizeDurationToHours(sleep_core_hours);
  let resolvedSleepHours = normalizeSleepHours({ sleep_hours, sleep_minutes, sleep_seconds });
  if (resolvedSleepHours === null && (normDeep !== null || normRem !== null || normCore !== null)) {
    const sum = (normDeep ?? 0) + (normRem ?? 0) + (normCore ?? 0);
    if (sum > 0) resolvedSleepHours = roundTo(sum, 2);
  }

  const hasAnyMetric = [
    steps,
    resolvedSleepHours,
    resting_bpm,
    heart_bpm,
    latest_bpm,
    active_energy_kcal,
    exercise_minutes,
    distance_m,
    stress,
    blood_oxygen,
  ].some((v) => v !== null);

  if (!hasAnyMetric) {
    return { isTestPing: true, health: null };
  }

  const { iso, dateStr } = parseRecordedAt(flat.recorded_at);
  let spo2Val: number | null = null;
  if (blood_oxygen !== null) {
    const scaled = blood_oxygen > 0 && blood_oxygen <= 1.0 ? blood_oxygen * 100 : blood_oxygen;
    spo2Val = roundTo(scaled, 1);
  }

  const incoming: Partial<HealthRecord> = {
    steps: steps !== null ? Math.round(steps) : undefined,
    sleep_hours: resolvedSleepHours ?? undefined,
    sleep_deep_hours: normDeep ?? undefined,
    sleep_rem_hours: normRem ?? undefined,
    sleep_core_hours: normCore ?? undefined,
    resting_bpm: resting_bpm !== null ? roundTo(resting_bpm, 1) : undefined,
    heart_bpm: heart_bpm !== null ? roundTo(heart_bpm, 1) : undefined,
    latest_bpm: latest_bpm !== null ? roundTo(latest_bpm, 1) : undefined,
    heart_rate_max: heart_rate_max !== null ? roundTo(heart_rate_max, 1) : undefined,
    heart_rate_min: heart_rate_min !== null ? roundTo(heart_rate_min, 1) : undefined,
    active_energy_kcal: active_energy_kcal !== null ? roundTo(active_energy_kcal, 1) : undefined,
    exercise_minutes: exercise_minutes !== null ? Math.round(exercise_minutes) : undefined,
    distance_m: distance_m !== null ? Math.round(distance_m) : undefined,
    stress: stress !== null ? Math.round(stress) : undefined,
    blood_oxygen: spo2Val ?? undefined,
  };

  const merged: HealthRecord = {
    recorded_at: iso,
    date: dateStr,
    source: typeof flat.source === "string" && flat.source.trim() ? flat.source.trim() : "ios_shortcut",
  };

  const sameDayPrev = existing && existing.date === dateStr ? existing : null;
  for (const field of HEALTH_CARRY_OVER_FIELDS) {
    const val = incoming[field];
    if (val !== undefined) {
      (merged as unknown as Record<string, unknown>)[field] = val;
    } else if (sameDayPrev && sameDayPrev[field] !== undefined) {
      (merged as unknown as Record<string, unknown>)[field] = sameDayPrev[field];
    }
  }

  return { isTestPing: false, health: merged };
}
