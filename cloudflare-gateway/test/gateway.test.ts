import { DatabaseSync } from "node:sqlite";
import { describe, expect, it } from "vitest";
import { ChatRoomDO, type ChatRoomStateLike, type WsFactory } from "../src/chat_room_do";
import type { Env, SqlStorageLike } from "../src/types";

class FakeWebSocket {
  sent: string[] = [];
  closed = false;
  closeCode?: number;
  closeReason?: string;
  private attachment: unknown = null;

  send(data: string): void {
    if (this.closed) throw new Error("Socket closed");
    this.sent.push(data);
  }

  close(code?: number, reason?: string): void {
    this.closed = true;
    this.closeCode = code;
    this.closeReason = reason;
  }

  serializeAttachment(val: unknown): void {
    this.attachment = structuredClone(val);
  }

  deserializeAttachment(): unknown {
    return this.attachment;
  }

  parsedMessages(): Array<Record<string, unknown>> {
    return this.sent.map((s) => JSON.parse(s) as Record<string, unknown>);
  }
}

class FakeDOState implements ChatRoomStateLike {
  private readonly db = new DatabaseSync(":memory:");
  private readonly tagged = new Map<string, Set<FakeWebSocket>>();
  private alarmTime: number | null = null;

  readonly storage = {
    sql: {
      exec: <T = Record<string, unknown>>(query: string, ...bindings: unknown[]) => {
        const stmt = this.db.prepare(query);
        const isSelect = /^\s*(SELECT|PRAGMA)/i.test(query);
        if (isSelect) {
          const rows = stmt.all(...(bindings as never[])) as T[];
          return { toArray: () => rows };
        }
        stmt.run(...(bindings as never[]));
        return { toArray: () => [] as T[] };
      },
    } satisfies SqlStorageLike,
    setAlarm: async (scheduledTime: number | Date) => {
      this.alarmTime = typeof scheduledTime === "number" ? scheduledTime : scheduledTime.getTime();
    },
    getAlarm: async () => this.alarmTime,
    deleteAlarm: async () => {
      this.alarmTime = null;
    },
  };

  acceptWebSocket(ws: WebSocket, tags: string[] = []): void {
    const fake = ws as unknown as FakeWebSocket;
    for (const t of tags) {
      if (!this.tagged.has(t)) this.tagged.set(t, new Set());
      this.tagged.get(t)!.add(fake);
    }
  }

  getWebSockets(tag?: string): WebSocket[] {
    if (!tag) {
      const all = new Set<FakeWebSocket>();
      for (const s of this.tagged.values()) {
        for (const ws of s) if (!ws.closed) all.add(ws);
      }
      return Array.from(all) as unknown as WebSocket[];
    }
    const set = this.tagged.get(tag);
    if (!set) return [];
    return Array.from(set).filter((w) => !w.closed) as unknown as WebSocket[];
  }
}

function createTestHarness(envOverrides: Partial<Env> = {}) {
  const state = new FakeDOState();
  const createdServers: FakeWebSocket[] = [];
  const pushCalls: Array<{ url: string; init?: RequestInit }> = [];

  const wsFactory: WsFactory = {
    createPair() {
      const server = new FakeWebSocket();
      createdServers.push(server);
      return {
        client: server as unknown as WebSocket,
        server: server as unknown as WebSocket,
      };
    },
    createUpgradeResponse(_client: WebSocket) {
      return new Response("ws-upgraded", { status: 200, headers: { "X-Test-WS": "1" } });
    },
  };

  const fetchMock: typeof fetch = async (input, init) => {
    pushCalls.push({ url: String(input), init });
    return new Response(JSON.stringify({ code: 200 }), { status: 200 });
  };

  const env: Env = {
    CHAT_ROOM: {} as DurableObjectNamespace,
    ACCESS_TOKEN: "secret-access-token",
    BRIDGE_TOKEN: "secret-bridge-token",
    BOT_NAME: "AstrBot",
    USER_NAME: "Me",
    BOT_UIN: "100000001",
    USER_UIN: "200000001",
    OFFLINE_GRACE_SECONDS: "1.5",
    ...envOverrides,
  };

  const room = new ChatRoomDO(state, env, { fetchFn: fetchMock, wsFactory });
  const authHeaders = { Authorization: "Bearer secret-access-token" };
  const bridgeHeaders = { Authorization: "Bearer secret-bridge-token" };

  return { state, room, createdServers, pushCalls, authHeaders, bridgeHeaders };
}

describe("ChatRoomDO end-to-end gateway", () => {
  it("enforces bearer auth and exposes public health", async () => {
    const { room, authHeaders } = createTestHarness();

    const health = await room.fetch(new Request("https://chat.example.com/api/v1/health"));
    expect(health.status).toBe(200);
    expect(await health.json()).toMatchObject({ ok: true, onebot_connected: false, mode: "cloudflare-worker" });

    const unauth = await room.fetch(new Request("https://chat.example.com/api/v1/profile"));
    expect(unauth.status).toBe(401);

    const okProf = await room.fetch(
      new Request("https://chat.example.com/api/v1/profile", { headers: authHeaders })
    );
    expect(okProf.status).toBe(200);
    expect(await okProf.json()).toMatchObject({ bot_name: "AstrBot", user_name: "Me" });
  });

  it("updates profile, quick actions, push settings, and generates astrchat:// pairing URI", async () => {
    const { room, authHeaders } = createTestHarness();

    const upd = await room.fetch(
      new Request("https://chat.example.com/api/v1/profile", {
        method: "PUT",
        headers: { ...authHeaders, "Content-Type": "application/json" },
        body: JSON.stringify({
          bot_name: "星伴",
          user_name: "小明",
          quick_actions: [{ id: "c1", label: "查天气", command: "/weather" }],
        }),
      })
    );
    expect(upd.status).toBe(200);
    const updJson = (await upd.json()) as Record<string, unknown>;
    expect(updJson.bot_name).toBe("星伴");
    expect(updJson.user_name).toBe("小明");
    expect(updJson.quick_actions).toEqual([{ id: "c1", label: "查天气", command: "/weather", icon: "bolt" }]);

    const pushUpd = await room.fetch(
      new Request("https://chat.example.com/api/v1/settings/push", {
        method: "PUT",
        headers: { ...authHeaders, "Content-Type": "application/json" },
        body: JSON.stringify({ bark_url: "https://api.day.app/TestKey", bark_sound: "calypso" }),
      })
    );
    expect(pushUpd.status).toBe(200);
    expect(await pushUpd.json()).toMatchObject({ ok: true, push_configured: true });

    const pairRes = await room.fetch(
      new Request("https://chat.example.com/api/v1/pairing", { headers: authHeaders })
    );
    const pair = (await pairRes.json()) as { uri: string; legacy_uri: string; json: Record<string, unknown> };
    expect(pair.uri.startsWith("astrchat://pair?d=")).toBe(true);
    expect(pair.legacy_uri.startsWith("yeling://pair?d=")).toBe(true);
    expect(pair.json.http).toBe("https://chat.example.com");
    expect(pair.json.ws).toBe("wss://chat.example.com/ws");
    expect(pair.json.name).toBe("星伴");
    expect(pair.json.pin).toBe("");
  });

  it("uploads, deduplicates, and downloads media via SQLite chunks fallback, plus stickers & avatars", async () => {
    const { room, authHeaders } = createTestHarness();
    const tinyPng = new Uint8Array([
      0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d,
    ]);

    const fd1 = new FormData();
    fd1.append("file", new File([tinyPng], "test.png", { type: "image/png" }));
    const up1 = await room.fetch(
      new Request("https://chat.example.com/api/v1/media/upload?kind=image", {
        method: "POST",
        headers: authHeaders,
        body: fd1,
      })
    );
    expect(up1.status).toBe(200);
    const media1 = ((await up1.json()) as { media: { media_id: string; sha256: string } }).media;

    // Duplicate upload returns identical media_id
    const fd2 = new FormData();
    fd2.append("file", new File([tinyPng], "dup.png", { type: "image/png" }));
    const up2 = await room.fetch(
      new Request("https://chat.example.com/api/v1/media/upload?kind=image", {
        method: "POST",
        headers: authHeaders,
        body: fd2,
      })
    );
    const media2 = ((await up2.json()) as { media: { media_id: string } }).media;
    expect(media2.media_id).toBe(media1.media_id);

    // Lookup by sha256
    const lookup = await room.fetch(
      new Request(`https://chat.example.com/api/v1/media/lookup?sha256=${media1.sha256}&kind=image`, {
        headers: authHeaders,
      })
    );
    expect((await lookup.json()) as Record<string, unknown>).toMatchObject({
      ok: true,
      media: { media_id: media1.media_id },
    });

    // Download bytes match
    const dl = await room.fetch(
      new Request(`https://chat.example.com/api/v1/media/${media1.media_id}`, { headers: authHeaders })
    );
    expect(dl.status).toBe(200);
    expect(new Uint8Array(await dl.arrayBuffer())).toEqual(tinyPng);

    // Custom sticker CRUD
    const stFd = new FormData();
    stFd.append("file", new File([tinyPng], "hug.png", { type: "image/png" }));
    const stAdd = await room.fetch(
      new Request("https://chat.example.com/api/v1/stickers?label=抱抱", {
        method: "POST",
        headers: authHeaders,
        body: stFd,
      })
    );
    expect(stAdd.status).toBe(200);
    const stBody = (await stAdd.json()) as { stickers: Array<{ id: string; label: string }> };
    expect(stBody.stickers).toHaveLength(1);
    expect(stBody.stickers[0].label).toBe("抱抱");

    const stDel = await room.fetch(
      new Request(`https://chat.example.com/api/v1/stickers/${stBody.stickers[0].id}`, {
        method: "DELETE",
        headers: authHeaders,
      })
    );
    expect((await stDel.json()) as Record<string, unknown>).toMatchObject({ ok: true, removed: true, stickers: [] });
  });

  it("relays messages between mobile WS and home bridge WS, coalesces offline Bark push via alarm, and syncs health", async () => {
    const { room, state, createdServers, pushCalls, authHeaders, bridgeHeaders } = createTestHarness({
      BARK_URL: "https://api.day.app/MyBarkKey",
      BARK_SOUND: "calypso",
    });

    // 1. Connect home bridge
    const bridgeUpgrade = await room.fetch(
      new Request("https://chat.example.com/api/v1/bridge/ws?onebot_connected=1", {
        headers: { ...bridgeHeaders, Upgrade: "websocket" },
      })
    );
    expect(bridgeUpgrade.status).toBe(200);
    const bridgeWs = createdServers[0];
    expect(bridgeWs.parsedMessages()[0].type).toBe("bridge_welcome");

    // 2. Connect mobile client in foreground
    await room.fetch(
      new Request("https://chat.example.com/ws?foreground=1", {
        headers: { ...authHeaders, Upgrade: "websocket" },
      })
    );
    const clientWs = createdServers[1];
    expect(clientWs.parsedMessages()[0]).toMatchObject({
      type: "hello",
      data: { onebot_connected: true, bridge_connected: true },
    });

    // 3. User sends message via HTTP -> forwarded to bridge + broadcast to client
    const sendRes = await room.fetch(
      new Request("https://chat.example.com/api/v1/messages/send", {
        method: "POST",
        headers: { ...authHeaders, "Content-Type": "application/json" },
        body: JSON.stringify({ text: "晚上好", client_msg_id: "cid-1" }),
      })
    );
    expect(await sendRes.json()).toMatchObject({ ok: true, created: true, delivered_to_astrbot: true });
    expect(bridgeWs.parsedMessages().some((m) => m.type === "bridge_user_message")).toBe(true);

    // 4. Client goes background -> bot sends 2 segmented replies -> coalesced into 1 Bark push on alarm()
    await room.webSocketMessage(
      clientWs as unknown as WebSocket,
      JSON.stringify({ type: "presence", foreground: false })
    );

    await room.webSocketMessage(
      bridgeWs as unknown as WebSocket,
      JSON.stringify({
        type: "bridge_bot_message",
        req_id: "r1",
        segments: [{ type: "text", text: "晚上好呀！" }],
        plain_text: "晚上好呀！",
      })
    );
    await room.webSocketMessage(
      bridgeWs as unknown as WebSocket,
      JSON.stringify({
        type: "bridge_bot_message",
        req_id: "r2",
        segments: [{ type: "text", text: "今天过得怎么样？" }],
        plain_text: "今天过得怎么样？",
      })
    );

    // Bridge received acks with onebot_msg_id
    const acks = bridgeWs.parsedMessages().filter((m) => m.type === "bridge_ack");
    expect(acks).toHaveLength(2);

    // Alarm was scheduled; firing alarm sends ONE coalesced Bark notification
    expect(await state.storage.getAlarm()).not.toBeNull();
    await room.alarm();
    expect(pushCalls).toHaveLength(1);
    expect(pushCalls[0].url).toBe("https://api.day.app/MyBarkKey");
    const pushPayload = JSON.parse(String(pushCalls[0].init?.body)) as Record<string, unknown>;
    expect(pushPayload.body).toBe("晚上好呀！\n今天过得怎么样？");
    expect(pushPayload.sound).toBe("calypso");

    // 5. Health report pushes bridge_health_sync to home bridge
    const healthRes = await room.fetch(
      new Request("https://chat.example.com/api/v1/health/report", {
        method: "POST",
        headers: { ...authHeaders, "Content-Type": "application/json" },
        body: JSON.stringify({ steps: 8888, resting_bpm: 64 }),
      })
    );
    expect(healthRes.status).toBe(200);
    expect(bridgeWs.parsedMessages().some((m) => m.type === "bridge_health_sync")).toBe(true);
  });

  it("supports sticker rename, sticker intent plain_text, webhook push, and proactive_test endpoint", async () => {
    const { room, pushCalls, authHeaders } = createTestHarness({
      WEBHOOK_URL: "https://push.example.com/hook",
    });

    // 1. Upload GIF sticker and rename it via PATCH
    const tinyGif = new Uint8Array([0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 0x01, 0x00, 0x01, 0x00]);
    const stFd = new FormData();
    stFd.append("file", new File([tinyGif], "raw_123456.gif", { type: "image/gif" }));
    const up = await room.fetch(
      new Request("https://chat.example.com/api/v1/stickers?label=原名", {
        method: "POST",
        headers: authHeaders,
        body: stFd,
      })
    );
    expect(up.status).toBe(200);
    const stId = ((await up.json()) as { sticker: { id: string } }).sticker.id;

    const ren = await room.fetch(
      new Request(`https://chat.example.com/api/v1/stickers/${stId}`, {
        method: "PATCH",
        headers: { ...authHeaders, "Content-Type": "application/json" },
        body: JSON.stringify({ label: "委屈哭哭" }),
      })
    );
    expect(ren.status).toBe(200);
    expect((await ren.json()) as Record<string, unknown>).toMatchObject({
      ok: true,
      updated: true,
      sticker: { id: stId, label: "委屈哭哭" },
    });

    // 2. Sending a named sticker preserves sticker_name and populates plain_text for intent
    const sendSticker = await room.fetch(
      new Request("https://chat.example.com/api/v1/messages/send", {
        method: "POST",
        headers: { ...authHeaders, "Content-Type": "application/json" },
        body: JSON.stringify({
          segments: [
            {
              type: "image",
              media_id: stId,
              is_sticker: true,
              sticker_name: "委屈哭哭",
            },
          ],
          client_msg_id: "cid-sticker-1",
        }),
      })
    );
    expect(sendSticker.status).toBe(200);
    const sendBody = (await sendSticker.json()) as {
      message: { plain_text: string; segments: Array<Record<string, unknown>> };
    };
    expect(sendBody.message.plain_text).toContain("[表情:委屈哭哭]");
    expect(sendBody.message.segments[0].sticker_name).toBe("委屈哭哭");

    // 3. Immediate proactive_test persists bot message and delivers webhook push
    const proRes = await room.fetch(
      new Request("https://chat.example.com/api/v1/messages/proactive_test", {
        method: "POST",
        headers: { ...authHeaders, "Content-Type": "application/json" },
        body: JSON.stringify({ text: "主动问候测试", delay_seconds: 0, force_push: true }),
      })
    );
    expect(proRes.status).toBe(200);
    const proBody = (await proRes.json()) as { ok: boolean; message: { plain_text: string } };
    expect(proBody.ok).toBe(true);
    expect(proBody.message.plain_text).toBe("主动问候测试");
    expect(pushCalls).toHaveLength(1);
    expect(pushCalls[0].url).toBe("https://push.example.com/hook");
  });

  it("normalizes copied Bark sample URLs, disables archive, attaches signed bot avatar icon, and honors local_notified ACK", async () => {
    const { room, state, createdServers, pushCalls, authHeaders } = createTestHarness({
      BARK_URL: "https://api.day.app/DemoDeviceKey/这里改成你自己的推送内容/",
    });

    // Upload a tiny valid PNG bot avatar
    const tinyPng = new Uint8Array([
      0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d,
      0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
    ]);
    const avFd = new FormData();
    avFd.append("file", new File([tinyPng], "yeling.png", { type: "image/png" }));
    const upAv = await room.fetch(
      new Request("https://chat.example.com/api/v1/profile/avatar?role=bot", {
        method: "POST",
        headers: authHeaders,
        body: avFd,
      })
    );
    expect(upAv.status).toBe(200);

    const res = await room.fetch(
      new Request("https://chat.example.com/api/v1/push/test", {
        method: "POST",
        headers: authHeaders,
      })
    );
    expect(res.status).toBe(200);
    expect(pushCalls).toHaveLength(1);
    expect(pushCalls[0].url).toBe("https://api.day.app/DemoDeviceKey");
    const sentBody = JSON.parse(String(pushCalls[0].init?.body ?? "{}")) as Record<string, unknown>;
    expect(sentBody.level).toBe("timeSensitive");
    expect(sentBody.isArchive).toBe(0);
    expect(sentBody.url).toBe("astrchat://open");
    const iconUrl = String(sentBody.icon ?? "");
    expect(iconUrl).toMatch(/^https:\/\/chat\.example\.com\/api\/v1\/public\/avatar\/bot\?sig=[0-9a-f]{24}&v=/);

    // Signed public avatar endpoint works without Bearer token, rejects tampered sig
    const iconRes = await room.fetch(new Request(iconUrl, { method: "GET" }));
    expect(iconRes.status).toBe(200);
    expect(iconRes.headers.get("Content-Type")).toBe("image/png");
    const badRes = await room.fetch(
      new Request("https://chat.example.com/api/v1/public/avatar/bot?sig=000000000000000000000000")
    );
    expect(badRes.status).toBe(403);

    // Local-first handoff with bg_keepalive=1:
    // - extends grace & cancels Bark on `local_notified`
    // - suppresses Bark on `bridge_poke` while live background keep-alive client is connected
    await room.fetch(
      new Request("https://chat.example.com/ws?foreground=0&bg_keepalive=1", {
        headers: { ...authHeaders, Upgrade: "websocket" },
      })
    );
    const clientWs = createdServers[createdServers.length - 1];
    await room.fetch(
      new Request("https://chat.example.com/api/v1/bridge/ws?onebot_connected=1", {
        headers: { Authorization: "Bearer secret-bridge-token", Upgrade: "websocket" },
      })
    );
    const bridgeWs = createdServers[createdServers.length - 1];

    await room.webSocketMessage(
      bridgeWs as unknown as WebSocket,
      JSON.stringify({ type: "bridge_poke" })
    );
    expect(pushCalls).toHaveLength(1); // poke handled locally by bg_keepalive app, no Bark!

    await room.webSocketMessage(
      bridgeWs as unknown as WebSocket,
      JSON.stringify({
        type: "bridge_bot_message",
        req_id: "r-local-ack",
        segments: [{ type: "text", text: "我在后台收到啦" }],
        plain_text: "我在后台收到啦",
      })
    );
    const delivered = clientWs.parsedMessages().find((m) => m.type === "message") as {
      data: { seq_id: number };
    };
    expect(delivered?.data?.seq_id).toBeGreaterThan(0);
    expect(await state.storage.getAlarm()).not.toBeNull();

    await room.webSocketMessage(
      clientWs as unknown as WebSocket,
      JSON.stringify({ type: "local_notified", seq_id: delivered.data.seq_id })
    );
    expect(await state.storage.getAlarm()).toBeNull();
    await room.alarm();
    expect(pushCalls).toHaveLength(1); // still only the earlier /push/test call
  });
});
