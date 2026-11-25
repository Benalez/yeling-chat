import { describe, expect, it } from "vitest";
import { gunzipIfNeeded, normalizeAndMergeHealth } from "../src/health";

describe("health normalization & merging", () => {
  it("parses iOS Shortcut Chinese date/units and merges same-day metrics", () => {
    const first = normalizeAndMergeHealth(
      {
        recorded_at: "2026年11月22日 08:30",
        steps: "3,200 步",
        sleep_minutes: 420,
        blood_oxygen: 0.98,
        source: "ios_shortcut",
      },
      null
    );
    expect(first.isTestPing).toBe(false);
    expect(first.health).toEqual({
      recorded_at: "2026-11-22T08:30:00+08:00",
      date: "2026-11-22",
      source: "ios_shortcut",
      steps: 3200,
      sleep_hours: 7,
      blood_oxygen: 98,
    });

    // Afternoon update only sends steps & resting_bpm -> carries over sleep_hours & blood_oxygen
    const second = normalizeAndMergeHealth(
      {
        recorded_at: "2026-11-22T20:56:23+08:00",
        steps: 7488,
        resting_bpm: "69 bpm",
        active_energy_kcal: "508.2 kcal",
      },
      first.health
    );
    expect(second.health).toEqual({
      recorded_at: "2026-11-22T20:56:23+08:00",
      date: "2026-11-22",
      source: "ios_shortcut",
      steps: 7488,
      sleep_hours: 7,
      resting_bpm: 69,
      active_energy_kcal: 508.2,
      blood_oxygen: 98,
    });
  });

  it("parses Health Auto Export nested metrics array", () => {
    const res = normalizeAndMergeHealth(
      {
        data: {
          metrics: [
            {
              name: "step_count",
              units: "count",
              data: [
                { date: "2026-11-22 10:00:00 +0800", qty: 1200 },
                { date: "2026-11-22 15:00:00 +0800", qty: 2800 },
              ],
            },
            {
              name: "active_energy",
              units: "kJ",
              data: [{ date: "2026-11-22 15:00:00 +0800", qty: 418.4 }],
            },
            {
              name: "heart_rate",
              units: "bpm",
              data: [{ date: "2026-11-22 15:05:00 +0800", Avg: 78.5 }],
            },
          ],
        },
      },
      null
    );
    expect(res.isTestPing).toBe(false);
    expect(res.health?.steps).toBe(4000);
    expect(res.health?.active_energy_kcal).toBe(100);
    expect(res.health?.latest_bpm).toBe(78.5);
    expect(res.health?.source).toBe("health_auto_export");
  });

  it("recognizes empty test pings", () => {
    const res = normalizeAndMergeHealth({ ping: true }, null);
    expect(res.isTestPing).toBe(true);
    expect(res.health).toBeNull();
  });

  it("decompresses gzipped payloads cleanly", async () => {
    const text = JSON.stringify({ steps: 5000 });
    const cs = new CompressionStream("gzip");
    const writer = cs.writable.getWriter();
    await writer.write(new TextEncoder().encode(text));
    await writer.close();
    const gzBytes = new Uint8Array(await new Response(cs.readable).arrayBuffer());

    const plain = await gunzipIfNeeded(gzBytes, "gzip");
    expect(new TextDecoder().decode(plain)).toBe(text);
  });

  it("parses Apple Watch ExportBundle days, sleepStages (excluding awake), heartRateAvg, and samples", () => {
    const res = normalizeAndMergeHealth(
      {
        days: [
          {
            dayKey: "2026-11-24",
            steps: 10157.97,
            restingHeartRate: 70,
            heartRateAvg: 77.87,
            activeEnergyKcal: 592.91,
            sleepStages: [{ stage: "core", seconds: 10800 }],
          },
          {
            dayKey: "2026-11-25",
            dayStart: "2026-11-24T16:00:00.000Z",
            steps: 8603,
            restingHeartRate: 69,
            heartRateAvg: 72.9286,
            heartRateMax: 105,
            heartRateMin: 47,
            activeEnergyKcal: 409.579,
            exerciseMinutes: 24,
            sleepStages: [
              { stage: "awake", seconds: 330.69 },
              { stage: "core", seconds: 10943.3 },
              { stage: "deep", seconds: 4419.5 },
              { stage: "rem", seconds: 4178.87 },
            ],
          },
        ],
        exportedAt: "2026-11-25T13:59:05Z",
        samples: [
          { metric: "heartRate", value: 78, endDate: "2026-11-25T10:01:00Z" },
          { metric: "bloodOxygen", value: 0.99, endDate: "2026-11-25T13:30:00Z" },
        ],
      },
      null
    );
    expect(res.isTestPing).toBe(false);
    expect(res.health).toMatchObject({
      date: "2026-11-25",
      recorded_at: "2026-11-25T21:59:05+08:00",
      source: "apple_watch_export",
      steps: 8603,
      resting_bpm: 69,
      heart_bpm: 72.9,
      latest_bpm: 78,
      heart_rate_max: 105,
      heart_rate_min: 47,
      active_energy_kcal: 409.6,
      exercise_minutes: 24,
      sleep_hours: 5.43,
      sleep_core_hours: 3.04,
      sleep_deep_hours: 1.23,
      sleep_rem_hours: 1.16,
      blood_oxygen: 99,
    });
  });

  it("parses Xiaomi Smart Band / Mi Fitness Chinese & English metrics including stress and split sleep", () => {
    const res = normalizeAndMergeHealth(
      {
        source: "mi_band",
        步数: "9,420 步",
        心率: "76 bpm",
        静息心率: 61,
        深睡: 96,
        浅睡: 240,
        快速眼动: 84,
        血氧: 98,
        压力值: 36,
        卡路里: 385,
        步行距离: 6520,
        锻炼时长: 28,
      },
      null
    );
    expect(res.isTestPing).toBe(false);
    expect(res.health).toMatchObject({
      source: "mi_band",
      steps: 9420,
      latest_bpm: 76,
      resting_bpm: 61,
      sleep_deep_hours: 1.6,
      sleep_core_hours: 4,
      sleep_rem_hours: 1.4,
      sleep_hours: 7,
      blood_oxygen: 98,
      stress: 36,
      active_energy_kcal: 385,
      distance_m: 6520,
      exercise_minutes: 28,
    });
  });
});
