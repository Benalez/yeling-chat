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
});
