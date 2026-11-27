import { gunzipIfNeeded, normalizeAndMergeHealth } from "./health";
import { HybridMediaStore, looksLikeImage, MAX_UPLOAD_BYTES } from "./media";
import {
  formatCoalescedPushBody,
  formatNotificationBody,
  isPushConfigured,
  normalizeBarkUrl,
  type PendingPushItem,
  sendPushNotification,
} from "./push";
import {
  type BridgeWsAttachment,
  type ClientWsAttachment,
  type CustomStickerEntry,
  DEFAULT_QUICK_ACTIONS,
  type Env,
  type HealthRecord,
  type MessageSegment,
  type ProfileSettings,
  type PushSettings,
  type QuickAction,
  type SocketAttachment,
  type SqlStorageLike,
  type StoredMessage,
} from "./types";

const AUTH_FAIL_WINDOW_MS = 60_000;
const AUTH_FAIL_MAX_ATTEMPTS = 10;
const AUTH_FAIL_BLOCK_MS = 120_000;
const FOREGROUND_STALE_MS = 45_000;
const BG_KEEPALIVE_STALE_MS = 95_000;
const PENDING_BRIDGE_REPLAY_WINDOW_SEC = 600; // 10 minutes

const FACE_NAME_FALLBACK: Record<string, string> = {
  "14": "微笑",
  "1": "撇嘴",
  "2": "色",
  "4": "得意",
  "5": "流泪",
  "6": "害羞",
  "7": "闭嘴",
  "8": "睡",
  "9": "大哭",
  "10": "尴尬",
  "11": "发怒",
  "12": "调皮",
  "13": "呲牙",
  "15": "难过",
  "18": "抓狂",
  "19": "吐",
  "20": "偷笑",
  "21": "可爱",
  "22": "白眼",
  "23": "傲慢",
  "25": "困",
  "26": "惊恐",
  "27": "流汗",
  "28": "憨笑",
  "29": "悠闲",
  "30": "奋斗",
  "31": "骂",
  "32": "疑问",
  "33": "嘘",
  "34": "晕",
  "36": "衰",
  "38": "敲打",
  "39": "再见",
  "49": "拥抱",
  "53": "蛋糕",
  "63": "玫瑰",
  "66": "爱心",
  "76": "赞",
  "78": "握手",
  "99": "鼓掌",
  "106": "委屈",
  "107": "快哭了",
  "109": "亲亲",
  "111": "可怜",
  "178": "斜眼笑",
  "179": "doge",
  "277": "汪汪",
  "285": "摸鱼",
  "297": "拜谢",
  "319": "比心",
  "324": "吃瓜",
};

const GENERIC_STICKER_STEM_RE =
  /^(?:img|dsc|pxl|screenshot|image_picker|scaled|mmexport|wx_camera|qq图片|wechatimg|file|photo|image|sticker|media|tmp|temp|cache)[_\-\s0-9]*$/i;

function extractMeaningfulStickerName(rawLabel?: unknown, rawFilename?: unknown): string {
  const candidates = [String(rawLabel ?? "").trim(), String(rawFilename ?? "").trim()];
  for (const raw of candidates) {
    if (!raw) continue;
    const base = raw.split(/[\\/]/).pop() ?? raw;
    const stem = base.replace(/\.(?:gif|webp|png|jpe?g|bmp|heic|avif)$/i, "").trim();
    if (!stem || stem.length > 32) continue;
    if (/^\d{5,}$/.test(stem)) continue;
    if (/^[0-9a-f]{12,}$/i.test(stem)) continue;
    if (/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(stem)) continue;
    if (/^\d{4}[-_]?\d{2}[-_]?\d{2}[_\-\sT]?\d{2}[-_:]?\d{2}/.test(stem)) continue;
    if (GENERIC_STICKER_STEM_RE.test(stem)) continue;
    return stem;
  }
  return "";
}

interface ScheduledProactiveItem {
  id: string;
  text: string;
  fire_at: number;
  force_push: boolean;
}

interface MessageRow {
  seq_id: number;
  onebot_msg_id: number;
  direction: string;
  sender_uin: number;
  receiver_uin: number;
  sender_name: string;
  segments_json: string;
  plain_text: string;
  reply_to_msg_id: number | null;
  client_msg_id: string | null;
  created_at: number;
}

export interface ChatRoomStateLike {
  storage: {
    sql: SqlStorageLike;
    setAlarm(scheduledTime: number | Date): Promise<void>;
    getAlarm(): Promise<number | null>;
    deleteAlarm(): Promise<void>;
  };
  acceptWebSocket(ws: WebSocket, tags?: string[]): void;
  getWebSockets(tag?: string): WebSocket[];
}

function timingSafeEqualStr(expected: string, given: string): boolean {
  const a = new TextEncoder().encode(expected.trim());
  const b = new TextEncoder().encode(given.trim());
  if (a.length === 0 || b.length === 0) return false;
  const maxLen = Math.max(a.length, b.length);
  let diff = a.length ^ b.length;
  for (let i = 0; i < maxLen; i++) {
    diff |= (a[i % a.length] ?? 0) ^ (b[i % b.length] ?? 0);
  }
  return diff === 0;
}

function extractBearer(authHeader: string | null): string | null {
  if (!authHeader) return null;
  const parts = authHeader.trim().split(/\s+/, 2);
  if (parts.length === 2 && parts[0].toLowerCase() === "bearer") {
    return parts[1].trim();
  }
  return null;
}

function jsonResponse(body: unknown, status = 200, extraHeaders?: Record<string, string>): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      ...extraHeaders,
    },
  });
}

function encodeBase64Url(text: string): string {
  const bytes = new TextEncoder().encode(text);
  let binary = "";
  for (let i = 0; i < bytes.length; i++) {
    binary += String.fromCharCode(bytes[i]);
  }
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function parsePositiveUin(raw: unknown, fallback: string): string {
  const text = String(raw ?? "").trim();
  if (/^[1-9]\d*$/.test(text)) return text;
  return fallback;
}

function sanitizeQuickActions(raw: unknown): QuickAction[] {
  if (!Array.isArray(raw)) return DEFAULT_QUICK_ACTIONS;
  const out: QuickAction[] = [];
  for (let i = 0; i < raw.length && out.length < 20; i++) {
    const item = raw[i];
    if (!item || typeof item !== "object") continue;
    const rec = item as Record<string, unknown>;
    const label = String(rec.label ?? "").trim().slice(0, 24);
    const command = String(rec.command ?? "").trim().slice(0, 200);
    if (!label || !command) continue;
    const id = String(rec.id ?? `qa_${i}_${Date.now()}`).trim().slice(0, 48);
    const icon = String(rec.icon ?? "bolt").trim().slice(0, 40);
    out.push({ id, label, command, icon });
  }
  return out;
}

class AuthFailureLimiter {
  private failures = new Map<string, number[]>();
  private blockedUntil = new Map<string, number>();

  checkBlocked(key: string): number {
    const now = Date.now();
    const until = this.blockedUntil.get(key) ?? 0;
    if (until <= now) {
      this.blockedUntil.delete(key);
      return 0;
    }
    return Math.max(1, Math.ceil((until - now) / 1000));
  }

  recordFailure(key: string): void {
    const now = Date.now();
    const bucket = (this.failures.get(key) ?? []).filter((t) => t >= now - AUTH_FAIL_WINDOW_MS);
    bucket.push(now);
    if (bucket.length >= AUTH_FAIL_MAX_ATTEMPTS) {
      this.blockedUntil.set(key, now + AUTH_FAIL_BLOCK_MS);
      this.failures.delete(key);
    } else {
      this.failures.set(key, bucket);
    }
  }

  reset(key: string): void {
    this.failures.delete(key);
    this.blockedUntil.delete(key);
  }
}

export interface WsFactory {
  createPair(): { client: WebSocket; server: WebSocket };
  createUpgradeResponse(client: WebSocket): Response;
}

const DEFAULT_WS_FACTORY: WsFactory = {
  createPair() {
    const pair = new WebSocketPair();
    const [client, server] = Object.values(pair);
    return { client, server };
  },
  createUpgradeResponse(client: WebSocket): Response {
    return new Response(null, { status: 101, webSocket: client });
  },
};

export class ChatRoomDO {
  private readonly sql: SqlStorageLike;
  private readonly media: HybridMediaStore;
  private readonly authLimiter = new AuthFailureLimiter();
  private readonly fetchFn: typeof fetch;
  private readonly wsFactory: WsFactory;

  constructor(
    private readonly ctx: ChatRoomStateLike,
    private readonly env: Env,
    opts?: { fetchFn?: typeof fetch; wsFactory?: WsFactory }
  ) {
    this.sql = ctx.storage.sql;
    this.media = new HybridMediaStore(this.sql, env.MEDIA_BUCKET);
    this.fetchFn = opts?.fetchFn ?? ((input, init) => fetch(input, init));
    this.wsFactory = opts?.wsFactory ?? DEFAULT_WS_FACTORY;
    this.initSchema();
  }

  private initSchema(): void {
    this.sql.exec(`
      CREATE TABLE IF NOT EXISTS messages (
        seq_id INTEGER PRIMARY KEY AUTOINCREMENT,
        onebot_msg_id INTEGER NOT NULL UNIQUE,
        direction TEXT NOT NULL,
        sender_uin INTEGER NOT NULL,
        receiver_uin INTEGER NOT NULL,
        sender_name TEXT NOT NULL,
        segments_json TEXT NOT NULL,
        plain_text TEXT NOT NULL,
        reply_to_msg_id INTEGER,
        client_msg_id TEXT UNIQUE,
        created_at INTEGER NOT NULL,
        delivered_to_bridge INTEGER NOT NULL DEFAULT 1
      )
    `);
    this.sql.exec(`
      CREATE INDEX IF NOT EXISTS idx_messages_onebot_id ON messages(onebot_msg_id)
    `);
    this.sql.exec(`
      CREATE TABLE IF NOT EXISTS media (
        media_id TEXT PRIMARY KEY,
        kind TEXT NOT NULL,
        filename TEXT NOT NULL,
        mime_type TEXT NOT NULL,
        storage_backend TEXT NOT NULL,
        r2_key TEXT NOT NULL,
        size_bytes INTEGER NOT NULL,
        sha256 TEXT NOT NULL,
        created_at INTEGER NOT NULL
      )
    `);
    this.sql.exec(`
      CREATE INDEX IF NOT EXISTS idx_media_sha_kind ON media(sha256, kind)
    `);
    this.sql.exec(`
      CREATE TABLE IF NOT EXISTS media_chunks (
        media_id TEXT NOT NULL,
        chunk_index INTEGER NOT NULL,
        data BLOB NOT NULL,
        PRIMARY KEY (media_id, chunk_index)
      )
    `);
    this.sql.exec(`
      CREATE TABLE IF NOT EXISTS kv (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    `);
    this.sql.exec("INSERT OR IGNORE INTO kv(key, value) VALUES('next_onebot_msg_id', '100001')");
    this.sql.exec("INSERT OR IGNORE INTO kv(key, value) VALUES('last_read_seq_id', '0')");
  }

  // ---- KV & Settings helpers ----

  private getKv(key: string): string | null {
    const rows = this.sql.exec<{ value: string }>("SELECT value FROM kv WHERE key = ?", key).toArray();
    return rows.length > 0 ? String(rows[0].value) : null;
  }

  private setKv(key: string, value: string): void {
    this.sql.exec(
      "INSERT INTO kv(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
      key,
      value
    );
  }

  private getProfileSettings(): ProfileSettings {
    const defaults: ProfileSettings = {
      bot_name: (this.env.BOT_NAME ?? "AI 伙伴").trim() || "AI 伙伴",
      user_name: (this.env.USER_NAME ?? "我").trim() || "我",
      bot_uin: parsePositiveUin(this.env.BOT_UIN, "100000001"),
      user_uin: parsePositiveUin(this.env.USER_UIN, "200000001"),
      quick_actions: DEFAULT_QUICK_ACTIONS,
    };
    const raw = this.getKv("profile_settings");
    if (!raw) return defaults;
    try {
      const parsed = JSON.parse(raw) as Partial<ProfileSettings>;
      return {
        bot_name: String(parsed.bot_name ?? defaults.bot_name).trim() || defaults.bot_name,
        user_name: String(parsed.user_name ?? defaults.user_name).trim() || defaults.user_name,
        bot_uin: parsePositiveUin(parsed.bot_uin, defaults.bot_uin),
        user_uin: parsePositiveUin(parsed.user_uin, defaults.user_uin),
        quick_actions: Array.isArray(parsed.quick_actions)
          ? sanitizeQuickActions(parsed.quick_actions)
          : defaults.quick_actions,
      };
    } catch {
      return defaults;
    }
  }

  private getPushSettings(): PushSettings {
    const defaults: PushSettings = {
      bark_url: (this.env.BARK_URL ?? "").trim(),
      bark_sound: (this.env.BARK_SOUND ?? "minuet").trim() || "minuet",
      bark_group: (this.env.BARK_GROUP ?? "astrchat").trim() || "astrchat",
      app_url_scheme: (this.env.APP_URL_SCHEME ?? "astrchat://open").trim() || "astrchat://open",
      ntfy_url: (this.env.NTFY_URL ?? "").trim(),
      ntfy_topic: (this.env.NTFY_TOPIC ?? "").trim(),
      webhook_url: (this.env.WEBHOOK_URL ?? "").trim(),
      offline_grace_seconds: Math.max(0, Number(this.env.OFFLINE_GRACE_SECONDS ?? "1.5") || 1.5),
      notify_preview: String(this.env.NOTIFY_PREVIEW ?? "true").toLowerCase() !== "false",
    };
    const raw = this.getKv("push_settings");
    if (!raw) return defaults;
    try {
      const parsed = JSON.parse(raw) as Partial<PushSettings>;
      return {
        bark_url: typeof parsed.bark_url === "string" ? parsed.bark_url.trim() : defaults.bark_url,
        bark_sound: typeof parsed.bark_sound === "string" && parsed.bark_sound.trim() ? parsed.bark_sound.trim() : defaults.bark_sound,
        bark_group: typeof parsed.bark_group === "string" && parsed.bark_group.trim() ? parsed.bark_group.trim() : defaults.bark_group,
        app_url_scheme: typeof parsed.app_url_scheme === "string" ? parsed.app_url_scheme.trim() : defaults.app_url_scheme,
        ntfy_url: typeof parsed.ntfy_url === "string" ? parsed.ntfy_url.trim() : defaults.ntfy_url,
        ntfy_topic: typeof parsed.ntfy_topic === "string" ? parsed.ntfy_topic.trim() : defaults.ntfy_topic,
        webhook_url: typeof parsed.webhook_url === "string" ? parsed.webhook_url.trim() : defaults.webhook_url,
        offline_grace_seconds:
          typeof parsed.offline_grace_seconds === "number" && Number.isFinite(parsed.offline_grace_seconds)
            ? Math.max(0, Math.min(30, parsed.offline_grace_seconds))
            : defaults.offline_grace_seconds,
        notify_preview: typeof parsed.notify_preview === "boolean" ? parsed.notify_preview : defaults.notify_preview,
      };
    } catch {
      return defaults;
    }
  }

  // ---- WebSocket state helpers ----

  private readAttachment(ws: WebSocket): SocketAttachment | null {
    try {
      const att = (ws as unknown as { deserializeAttachment?: () => unknown }).deserializeAttachment?.();
      if (att && typeof att === "object") return att as SocketAttachment;
    } catch {
      // ignore
    }
    return null;
  }

  private writeAttachment(ws: WebSocket, att: SocketAttachment): void {
    try {
      (ws as unknown as { serializeAttachment?: (v: unknown) => void }).serializeAttachment?.(att);
    } catch {
      // ignore
    }
  }

  private getBridgeSockets(): WebSocket[] {
    return this.ctx.getWebSockets("bridge");
  }

  private getClientSockets(): WebSocket[] {
    return this.ctx.getWebSockets("client");
  }

  private isBridgeConnected(): boolean {
    return this.getBridgeSockets().length > 0;
  }

  private isOneBotConnected(): boolean {
    for (const ws of this.getBridgeSockets()) {
      const att = this.readAttachment(ws);
      if (att && att.role === "bridge" && att.onebotConnected) {
        return true;
      }
    }
    return false;
  }

  private foregroundClientCount(): number {
    const now = Date.now();
    let count = 0;
    for (const ws of this.getClientSockets()) {
      const att = this.readAttachment(ws);
      if (att && att.role === "client" && att.foreground && now - att.lastSeen <= FOREGROUND_STALE_MS) {
        count++;
      }
    }
    return count;
  }

  private bgKeepAliveClientCount(): number {
    const now = Date.now();
    let count = 0;
    for (const ws of this.getClientSockets()) {
      const att = this.readAttachment(ws);
      if (att && att.role === "client" && att.bgKeepAlive && now - att.lastSeen <= BG_KEEPALIVE_STALE_MS) {
        count++;
      }
    }
    return count;
  }

  private broadcastToClients(payload: unknown): void {
    const text = JSON.stringify(payload);
    for (const ws of this.getClientSockets()) {
      try {
        ws.send(text);
      } catch {
        // closed socket will be cleaned up by runtime
      }
    }
  }

  private sendToBridge(payload: unknown): boolean {
    const bridges = this.getBridgeSockets();
    if (bridges.length === 0) return false;
    const text = JSON.stringify(payload);
    let sent = false;
    for (const ws of bridges) {
      try {
        ws.send(text);
        sent = true;
      } catch {
        // ignore broken socket
      }
    }
    return sent;
  }

  // ---- Storage: messages, avatars, stickers, health ----

  private rowToMessage(row: MessageRow): StoredMessage {
    let segments: MessageSegment[] = [];
    try {
      const parsed = JSON.parse(String(row.segments_json));
      if (Array.isArray(parsed)) segments = parsed as MessageSegment[];
    } catch {
      segments = [];
    }
    return {
      seq_id: Number(row.seq_id),
      onebot_msg_id: Number(row.onebot_msg_id),
      direction: row.direction as "user" | "bot" | "system",
      sender_uin: String(row.sender_uin),
      receiver_uin: String(row.receiver_uin),
      sender_name: String(row.sender_name),
      segments,
      plain_text: String(row.plain_text),
      reply_to_msg_id: row.reply_to_msg_id === null || row.reply_to_msg_id === undefined ? null : Number(row.reply_to_msg_id),
      client_msg_id: row.client_msg_id === null || row.client_msg_id === undefined ? null : String(row.client_msg_id),
      created_at: Number(row.created_at),
    };
  }

  private nextOnebotMsgId(): number {
    const current = Number(this.getKv("next_onebot_msg_id") ?? "100001") || 100001;
    this.setKv("next_onebot_msg_id", String(current + 1));
    return current;
  }

  private getLatestSeqId(): number {
    const rows = this.sql
      .exec<{ latest: number }>("SELECT COALESCE(MAX(seq_id), 0) AS latest FROM messages")
      .toArray();
    return rows.length > 0 ? Number(rows[0].latest) : 0;
  }

  private getReadSeqId(): number {
    return Number(this.getKv("last_read_seq_id") ?? "0") || 0;
  }

  private setReadSeqId(seqId: number): number {
    const target = Math.max(this.getReadSeqId(), Math.floor(seqId));
    this.setKv("last_read_seq_id", String(target));
    return target;
  }

  private saveMessage(params: {
    direction: "user" | "bot" | "system";
    senderUin: string;
    receiverUin: string;
    senderName: string;
    segments: MessageSegment[];
    plainText: string;
    replyToMsgId?: number | null;
    clientMsgId?: string | null;
    createdAt?: number;
    deliveredToBridge?: boolean;
  }): { message: StoredMessage; created: boolean } {
    const cleanClientId = params.clientMsgId?.trim() || null;
    if (cleanClientId) {
      const existing = this.sql
        .exec<MessageRow>("SELECT * FROM messages WHERE client_msg_id = ? LIMIT 1", cleanClientId)
        .toArray();
      if (existing.length > 0) {
        return { message: this.rowToMessage(existing[0]), created: false };
      }
    }

    const onebotMsgId = this.nextOnebotMsgId();
    const ts = params.createdAt ?? Math.floor(Date.now() / 1000);
    const delivered = params.deliveredToBridge === false ? 0 : 1;

    this.sql.exec(
      `INSERT INTO messages (
        onebot_msg_id, direction, sender_uin, receiver_uin, sender_name,
        segments_json, plain_text, reply_to_msg_id, client_msg_id, created_at, delivered_to_bridge
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      onebotMsgId,
      params.direction,
      Number(params.senderUin),
      Number(params.receiverUin),
      params.senderName,
      JSON.stringify(params.segments),
      params.plainText,
      params.replyToMsgId ?? null,
      cleanClientId,
      ts,
      delivered
    );

    const rows = this.sql
      .exec<MessageRow>("SELECT * FROM messages WHERE onebot_msg_id = ? LIMIT 1", onebotMsgId)
      .toArray();
    return { message: this.rowToMessage(rows[0]), created: true };
  }

  private normalizeUserSegments(
    rawSegments: MessageSegment[],
    rawText: string | null | undefined,
    replyToMsgId: number | null | undefined
  ): { segments: MessageSegment[]; plainText: string; replyTo: number | null } {
    const input = rawSegments.length > 0
      ? rawSegments
      : rawText && rawText.trim()
        ? [{ type: "text", text: rawText }]
        : [];

    const normalized: MessageSegment[] = [];
    let resolvedReply: number | null = replyToMsgId ?? null;
    const hasReplySeg = input.some((s) => String(s.type ?? "").toLowerCase() === "reply");
    if (resolvedReply !== null && !hasReplySeg) {
      normalized.push({ type: "reply", id: resolvedReply });
    }

    const plainParts: string[] = [];
    for (const seg of input) {
      const kind = String(seg.type ?? "").toLowerCase();
      if (kind === "text") {
        const text = String(seg.text ?? "");
        if (text) {
          normalized.push({ type: "text", text });
          plainParts.push(text);
        }
      } else if (kind === "face") {
        const faceId = String(seg.id ?? "").trim();
        const name = String(seg.name ?? "").trim() || FACE_NAME_FALLBACK[faceId] || "";
        normalized.push({ type: "face", id: faceId, name });
        if (name) plainParts.push(`[表情:${name}]`);
      } else if (kind === "reply") {
        const rawId = seg.id ?? (seg as Record<string, unknown>).message_id;
        if (rawId !== undefined && rawId !== null && /^\d+$/.test(String(rawId))) {
          resolvedReply = Number(rawId);
          normalized.push({ type: "reply", id: resolvedReply });
        }
      } else if (["image", "record", "file", "video"].includes(kind)) {
        const mediaId = String(seg.media_id ?? "").trim();
        const meta = mediaId ? this.media.getMeta(mediaId) : null;
        const isSticker = Boolean(seg.is_sticker);
        const stickerName =
          kind === "image"
            ? extractMeaningfulStickerName(
                seg.sticker_name ?? seg.summary,
                isSticker ? seg.filename ?? meta?.filename : ""
              )
            : "";
        if (meta) {
          normalized.push({
            type: kind,
            media_id: meta.media_id,
            kind: meta.kind,
            filename: meta.filename,
            mime_type: meta.mime_type,
            size_bytes: meta.size_bytes,
            sha256: meta.sha256,
            url: meta.url,
            created_at: meta.created_at,
            ...(isSticker ? { is_sticker: true } : {}),
            ...(stickerName ? { sticker_name: stickerName, summary: `[${stickerName}]` } : {}),
          });
        } else if (seg.url) {
          normalized.push({
            type: kind,
            url: String(seg.url),
            ...(isSticker ? { is_sticker: true } : {}),
            ...(stickerName ? { sticker_name: stickerName, summary: `[${stickerName}]` } : {}),
          });
        }
        if (stickerName) {
          plainParts.push(`[表情:${stickerName}]`);
        }
      }
    }

    return { segments: normalized, plainText: plainParts.join(""), replyTo: resolvedReply };
  }

  private getAvatarUrl(role: "bot" | "user"): string {
    const mediaId = (this.getKv(`avatar_${role}_media_id`) ?? "").trim();
    if (!mediaId) return "";
    const meta = this.media.getMeta(mediaId);
    if (!meta) return "";
    return `/api/v1/profile/avatar?role=${role}&v=${mediaId.slice(0, 12)}`;
  }

  private listCustomStickers(): CustomStickerEntry[] {
    const raw = this.getKv("custom_stickers");
    if (!raw) return [];
    let entries: Array<{ media_id?: string; label?: string; created_at?: number }> = [];
    try {
      const parsed = JSON.parse(raw);
      if (Array.isArray(parsed)) entries = parsed;
    } catch {
      return [];
    }
    const result: CustomStickerEntry[] = [];
    const seen = new Set<string>();
    for (const entry of entries) {
      const mediaId = String(entry.media_id ?? "").trim();
      if (!mediaId || seen.has(mediaId)) continue;
      const meta = this.media.getMeta(mediaId);
      if (!meta) continue;
      seen.add(mediaId);
      result.push({
        id: mediaId,
        media_id: mediaId,
        label: String(entry.label ?? "").trim(),
        filename: meta.filename,
        mime_type: meta.mime_type,
        size_bytes: meta.size_bytes,
        sha256: meta.sha256,
        url: `/api/v1/media/${mediaId}`,
        created_at: Number(entry.created_at ?? meta.created_at),
      });
    }
    return result;
  }

  private buildProfilePayload(): Record<string, unknown> {
    const prof = this.getProfileSettings();
    const pushCfg = this.getPushSettings();
    return {
      bot_name: prof.bot_name,
      bot_uin: prof.bot_uin,
      user_name: prof.user_name,
      user_uin: prof.user_uin,
      bot_avatar_url: this.getAvatarUrl("bot"),
      user_avatar_url: this.getAvatarUrl("user"),
      onebot_connected: this.isOneBotConnected(),
      bridge_connected: this.isBridgeConnected(),
      latest_seq_id: this.getLatestSeqId(),
      last_read_seq_id: this.getReadSeqId(),
      tls_sha256: "",
      push_configured: isPushConfigured(pushCfg),
      quick_actions: prof.quick_actions,
      gateway_mode: "cloudflare-worker",
      media_backend: this.env.MEDIA_BUCKET ? "r2" : "sqlite",
    };
  }

  private getLatestHealth(): HealthRecord | null {
    const raw = this.getKv("latest_health");
    if (!raw) return null;
    try {
      return JSON.parse(raw) as HealthRecord;
    } catch {
      return null;
    }
  }

  // ---- Coalesced Offline Push & Scheduled Proactive Test via DO Alarm ----

  private getScheduledProactive(): ScheduledProactiveItem[] {
    const raw = this.getKv("scheduled_proactive");
    if (!raw) return [];
    try {
      const parsed = JSON.parse(raw);
      return Array.isArray(parsed) ? (parsed as ScheduledProactiveItem[]) : [];
    } catch {
      return [];
    }
  }

  private setScheduledProactive(items: ScheduledProactiveItem[]): void {
    this.setKv("scheduled_proactive", JSON.stringify(items.slice(-20)));
  }

  private async scheduleEarliestAlarm(candidateMs?: number): Promise<void> {
    const candidates: number[] = [];
    if (candidateMs !== undefined && Number.isFinite(candidateMs)) {
      candidates.push(candidateMs);
    }
    const existing = await this.ctx.storage.getAlarm();
    if (existing !== null && existing > Date.now() - 2000) {
      candidates.push(existing);
    }
    for (const item of this.getScheduledProactive()) {
      if (Number.isFinite(item.fire_at)) {
        candidates.push(item.fire_at);
      }
    }
    if (candidates.length > 0) {
      const target = Math.min(...candidates);
      await this.ctx.storage.setAlarm(Math.max(Date.now() + 50, target));
    }
  }

  private async computePushIconSig(mediaId: string): Promise<string> {
    const secret = this.getAccessToken();
    if (!secret || !mediaId) return "";
    const bytes = new TextEncoder().encode(`astrchat_push_icon:${secret}:${mediaId}`);
    const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
    let hex = "";
    for (let i = 0; i < 12; i++) {
      hex += digest[i].toString(16).padStart(2, "0");
    }
    return hex;
  }

  private async buildBotPushIconUrl(): Promise<string> {
    const mediaId = (this.getKv("avatar_bot_media_id") ?? "").trim();
    if (!mediaId) return "";
    const base =
      (this.env.PUBLIC_BASE_URL ?? "").trim().replace(/\/+$/, "") ||
      (this.getKv("public_origin") ?? "").trim().replace(/\/+$/, "");
    if (!base) return "";
    const sig = await this.computePushIconSig(mediaId);
    if (!sig) return "";
    const room = (this.getKv("room_name") ?? "").trim();
    const roomQuery = room && room !== "default" ? `&room=${encodeURIComponent(room)}` : "";
    return `${base}/api/v1/public/avatar/bot?sig=${sig}&v=${encodeURIComponent(mediaId)}${roomQuery}`;
  }

  private async dispatchPush(
    pushCfg: PushSettings,
    title: string,
    body: string
  ): Promise<Record<string, unknown>> {
    const iconUrl = await this.buildBotPushIconUrl();
    return sendPushNotification(pushCfg, title, body, this.fetchFn, { iconUrl });
  }

  private async handleGetPublicBotAvatar(url: URL): Promise<Response> {
    const mediaId = (this.getKv("avatar_bot_media_id") ?? "").trim();
    if (!mediaId) return jsonResponse({ detail: "Avatar not set" }, 404);
    const sig = (url.searchParams.get("sig") ?? "").trim();
    const expected = await this.computePushIconSig(mediaId);
    if (!expected || !sig || !timingSafeEqualStr(expected, sig)) {
      return jsonResponse({ detail: "Forbidden" }, 403);
    }
    const loaded = await this.media.readBytes(mediaId);
    if (!loaded) return jsonResponse({ detail: "Avatar media missing" }, 404);
    return new Response(loaded.data, {
      status: 200,
      headers: {
        "Content-Type": loaded.meta.mime_type,
        "Content-Length": String(loaded.data.byteLength),
        "Cache-Control": "public, max-age=86400",
      },
    });
  }

  private async cancelPendingPush(): Promise<void> {
    this.setKv("pending_push", "[]");
    const proactive = this.getScheduledProactive();
    if (proactive.length === 0) {
      try {
        await this.ctx.storage.deleteAlarm();
      } catch {
        // ignore if alarm not set
      }
    } else {
      const earliest = Math.min(...proactive.map((p) => p.fire_at));
      await this.ctx.storage.setAlarm(Math.max(Date.now() + 50, earliest));
    }
  }

  private async ackPendingPushUpTo(seqId: number): Promise<void> {
    let queue: PendingPushItem[] = [];
    try {
      const raw = this.getKv("pending_push");
      if (raw) {
        const parsed = JSON.parse(raw);
        if (Array.isArray(parsed)) queue = parsed as PendingPushItem[];
      }
    } catch {
      queue = [];
    }
    if (queue.length === 0) return;
    const remaining = queue.filter((item) => item.seq_id === undefined || item.seq_id > seqId);
    if (remaining.length === 0) {
      await this.cancelPendingPush();
    } else if (remaining.length !== queue.length) {
      this.setKv("pending_push", JSON.stringify(remaining));
    }
  }

  private async enqueueOfflinePush(msg: StoredMessage): Promise<void> {
    if (this.foregroundClientCount() > 0) return;
    const pushCfg = this.getPushSettings();
    if (!isPushConfigured(pushCfg)) return;

    const prof = this.getProfileSettings();
    const baseGraceSec = Math.max(0, pushCfg.offline_grace_seconds);
    const hasBgKeepAlive = this.bgKeepAliveClientCount() > 0;
    // Give live persistent-background mobile apps at least 3.0s to show their own native
    // notification and send `local_notified` before falling back to Bark.
    const graceSec = hasBgKeepAlive ? Math.max(3.0, baseGraceSec) : baseGraceSec;
    if (graceSec <= 0) {
      const body = formatNotificationBody(msg.plain_text, msg.segments, pushCfg.notify_preview);
      await this.dispatchPush(pushCfg, prof.bot_name, body);
      return;
    }

    let queue: PendingPushItem[] = [];
    try {
      const raw = this.getKv("pending_push");
      if (raw) {
        const parsed = JSON.parse(raw);
        if (Array.isArray(parsed)) queue = parsed as PendingPushItem[];
      }
    } catch {
      queue = [];
    }

    queue.push({ seq_id: msg.seq_id, plain_text: msg.plain_text, segments: msg.segments });
    this.setKv("pending_push", JSON.stringify(queue.slice(-10)));
    await this.scheduleEarliestAlarm(Date.now() + Math.round(graceSec * 1000));
  }

  private async emitProactiveMessage(
    text: string,
    forcePush: boolean
  ): Promise<{ message: StoredMessage; pushResults: Record<string, unknown> | null }> {
    const prof = this.getProfileSettings();
    const cleanText = text.trim() || `嗨，${prof.bot_name} 刚刚想到你了～ 这是一条主动消息推送测试 ✨`;
    const { message } = this.saveMessage({
      direction: "bot",
      senderUin: prof.bot_uin,
      receiverUin: prof.user_uin,
      senderName: prof.bot_name,
      segments: [{ type: "text", text: cleanText }],
      plainText: cleanText,
    });
    this.broadcastToClients({ type: "message", data: message, proactive: true });

    let pushResults: Record<string, unknown> | null = null;
    const pushCfg = this.getPushSettings();
    if (isPushConfigured(pushCfg) && (forcePush || this.foregroundClientCount() === 0)) {
      const body = formatNotificationBody(message.plain_text, message.segments, pushCfg.notify_preview);
      pushResults = await this.dispatchPush(pushCfg, prof.bot_name, body);
    }
    return { message, pushResults };
  }

  async alarm(): Promise<void> {
    const now = Date.now();

    // 1. Fire any due scheduled proactive test messages
    const scheduled = this.getScheduledProactive();
    const due: ScheduledProactiveItem[] = [];
    const remaining: ScheduledProactiveItem[] = [];
    for (const item of scheduled) {
      if (item.fire_at <= now + 200) {
        due.push(item);
      } else {
        remaining.push(item);
      }
    }
    if (due.length > 0) {
      this.setScheduledProactive(remaining);
      for (const item of due) {
        await this.emitProactiveMessage(item.text, item.force_push);
      }
    }

    // 2. Flush pending coalesced offline pushes
    let queue: PendingPushItem[] = [];
    try {
      const raw = this.getKv("pending_push");
      if (raw) {
        const parsed = JSON.parse(raw);
        if (Array.isArray(parsed)) queue = parsed as PendingPushItem[];
      }
    } catch {
      queue = [];
    }
    this.setKv("pending_push", "[]");

    if (queue.length > 0 && this.foregroundClientCount() === 0) {
      const pushCfg = this.getPushSettings();
      if (isPushConfigured(pushCfg)) {
        const prof = this.getProfileSettings();
        const body = formatCoalescedPushBody(queue, pushCfg.notify_preview);
        await this.dispatchPush(pushCfg, prof.bot_name, body);
      }
    }

    // 3. Re-arm alarm if future proactive items remain
    if (remaining.length > 0) {
      const nextAt = Math.min(...remaining.map((r) => r.fire_at));
      await this.ctx.storage.setAlarm(Math.max(Date.now() + 50, nextAt));
    }
  }

  // ---- Auth helpers ----

  private getAccessToken(): string {
    return (this.env.ACCESS_TOKEN ?? "").trim();
  }

  private getBridgeToken(): string {
    return (this.env.BRIDGE_TOKEN ?? "").trim() || this.getAccessToken();
  }

  private getClientIp(request: Request): string {
    return (
      request.headers.get("CF-Connecting-IP") ||
      request.headers.get("X-Forwarded-For")?.split(",")[0]?.trim() ||
      "unknown"
    );
  }

  private verifyRequestAuth(
    request: Request,
    url: URL,
    opts: { allowBridgeToken?: boolean } = {}
  ): Response | null {
    const ip = this.getClientIp(request);
    const retryAfter = this.authLimiter.checkBlocked(ip);
    if (retryAfter > 0) {
      return jsonResponse(
        { detail: "Too many failed authentication attempts" },
        429,
        { "Retry-After": String(retryAfter) }
      );
    }

    const expected = this.getAccessToken();
    const bridgeExpected = this.getBridgeToken();
    if (!expected && !bridgeExpected) {
      return jsonResponse(
        { detail: "Server ACCESS_TOKEN is not configured (run: npx wrangler secret put ACCESS_TOKEN)" },
        503
      );
    }

    const candidate = extractBearer(request.headers.get("Authorization")) || url.searchParams.get("token") || "";
    const okAccess = expected ? timingSafeEqualStr(expected, candidate) : false;
    const okBridge = opts.allowBridgeToken && bridgeExpected ? timingSafeEqualStr(bridgeExpected, candidate) : false;

    if (!okAccess && !okBridge) {
      this.authLimiter.recordFailure(ip);
      return jsonResponse({ detail: "Unauthorized" }, 401);
    }
    this.authLimiter.reset(ip);
    return null;
  }

  // ---- Main HTTP / WS router ----

  async fetch(request: Request): Promise<Response> {
    const url = new URL(request.url);
    const path = url.pathname.replace(/\/+$/, "") || "/";
    const method = request.method.toUpperCase();

    // Public routes
    if (url.protocol === "https:" || url.protocol === "http:") {
      if (this.getKv("public_origin") !== url.origin) {
        this.setKv("public_origin", url.origin);
      }
      const rawRoom = (request.headers.get("X-Room-ID") || url.searchParams.get("room") || "")
        .trim()
        .replace(/[^a-zA-Z0-9_-]/g, "")
        .slice(0, 48);
      if (rawRoom && this.getKv("room_name") !== rawRoom) {
        this.setKv("room_name", rawRoom);
      }
    }

    if (method === "GET" && path === "/api/v1/public/avatar/bot") {
      return this.handleGetPublicBotAvatar(url);
    }

    if (method === "GET" && path === "/") {
      return jsonResponse({
        name: "AstrChat Cloudflare Gateway",
        ok: true,
        onebot_connected: this.isOneBotConnected(),
        bridge_connected: this.isBridgeConnected(),
        mode: "cloudflare-worker",
      });
    }

    if (method === "GET" && path === "/api/v1/health") {
      return jsonResponse({
        ok: true,
        onebot_connected: this.isOneBotConnected(),
        bridge_connected: this.isBridgeConnected(),
        mode: "cloudflare-worker",
        media_backend: this.env.MEDIA_BUCKET ? "r2" : "sqlite",
      });
    }

    // WebSocket upgrade routes
    if (path === "/ws") {
      return this.handleClientWsUpgrade(request, url);
    }
    if (path === "/api/v1/bridge/ws") {
      return this.handleBridgeWsUpgrade(request, url);
    }

    // Media & bridge helper routes allow bridge token
    const allowBridge =
      path.startsWith("/api/v1/media") ||
      path.startsWith("/api/v1/messages/by-onebot/") ||
      path === "/api/v1/messages/history" ||
      path === "/api/v1/health/report" ||
      path === "/api/v1/profile";

    const authErr = this.verifyRequestAuth(request, url, { allowBridgeToken: allowBridge });
    if (authErr) return authErr;

    // Profile
    if (path === "/api/v1/profile" && method === "GET") {
      return jsonResponse(this.buildProfilePayload());
    }
    if (path === "/api/v1/profile" && method === "PUT") {
      return this.handleUpdateProfile(request);
    }

    // Push settings
    if (path === "/api/v1/settings/push" && method === "GET") {
      const cfg = this.getPushSettings();
      return jsonResponse({ ok: true, push: cfg, push_configured: isPushConfigured(cfg) });
    }
    if (path === "/api/v1/settings/push" && method === "PUT") {
      return this.handleUpdatePushSettings(request);
    }

    // Avatars
    if (path === "/api/v1/profile/avatar") {
      if (method === "POST") return this.handleUploadAvatar(request, url);
      if (method === "GET") return this.handleGetAvatar(url);
      if (method === "DELETE") return this.handleDeleteAvatar(url);
    }

    // Stickers
    if (path === "/api/v1/stickers" && method === "GET") {
      return jsonResponse({ ok: true, stickers: this.listCustomStickers() });
    }
    if (path === "/api/v1/stickers" && method === "POST") {
      return this.handleUploadSticker(request, url);
    }
    const stickerItemMatch = path.match(/^\/api\/v1\/stickers\/([^/]+)$/);
    if (stickerItemMatch && method === "DELETE") {
      return this.handleDeleteSticker(decodeURIComponent(stickerItemMatch[1]));
    }
    if (stickerItemMatch && (method === "PATCH" || method === "PUT")) {
      return this.handleRenameSticker(decodeURIComponent(stickerItemMatch[1]), request);
    }

    // Pairing
    if (path === "/api/v1/pairing" && method === "GET") {
      return this.handlePairing(url);
    }

    // Messages
    if (path === "/api/v1/messages/sync" && method === "GET") {
      return this.handleSyncMessages(url);
    }
    if (path === "/api/v1/messages/history" && method === "GET") {
      return this.handleHistoryMessages(url);
    }
    const byObMatch = path.match(/^\/api\/v1\/messages\/by-onebot\/(\d+)$/);
    if (byObMatch && method === "GET") {
      const rows = this.sql
        .exec<MessageRow>("SELECT * FROM messages WHERE onebot_msg_id = ? LIMIT 1", Number(byObMatch[1]))
        .toArray();
      if (rows.length === 0) return jsonResponse({ detail: "Message not found" }, 404);
      return jsonResponse({ ok: true, message: this.rowToMessage(rows[0]) });
    }
    if (path === "/api/v1/messages/send" && method === "POST") {
      return this.handleSendMessage(request);
    }
    if (path === "/api/v1/messages/poke" && method === "POST") {
      if (!this.isOneBotConnected()) {
        return jsonResponse({ detail: "Home AstrBot bridge is not connected" }, 503);
      }
      this.sendToBridge({ type: "bridge_user_poke", created_at: Math.floor(Date.now() / 1000) });
      return jsonResponse({ ok: true });
    }
    if (path === "/api/v1/messages/read" && method === "POST") {
      return this.handleMarkRead(request);
    }
    if (path === "/api/v1/messages/proactive_test" && method === "POST") {
      return this.handleProactiveTest(request);
    }

    // Media
    if (path === "/api/v1/media/lookup" && method === "GET") {
      const sha = (url.searchParams.get("sha256") ?? "").trim().toLowerCase();
      const kind = (url.searchParams.get("kind") ?? "image").trim();
      if (!sha) return jsonResponse({ ok: true, media: null });
      return jsonResponse({ ok: true, media: this.media.findBySha256(sha, kind) });
    }
    if (path === "/api/v1/media/upload" && method === "POST") {
      return this.handleUploadMedia(request, url);
    }
    const mediaGetMatch = path.match(/^\/api\/v1\/media\/([^/]+)$/);
    if (mediaGetMatch && method === "GET") {
      return this.handleDownloadMedia(decodeURIComponent(mediaGetMatch[1]));
    }

    // Push test
    if (path === "/api/v1/push/test" && method === "POST") {
      const pushCfg = this.getPushSettings();
      if (!isPushConfigured(pushCfg)) {
        return jsonResponse({ ok: false, detail: "No Bark or ntfy destination configured" });
      }
      const prof = this.getProfileSettings();
      const results = await this.dispatchPush(
        pushCfg,
        prof.bot_name,
        `测试通知：${prof.bot_name} 后台锁屏提醒已就绪`
      );
      return jsonResponse({ ok: true, results });
    }

    // Health report & webhook
    if ((path === "/api/v1/health/report" || path === "/api/v1/health/webhook") && method === "POST") {
      return this.handleHealthPost(request);
    }
    if (path === "/api/v1/health/report" && method === "GET") {
      const includeDebug = url.searchParams.get("debug") === "1";
      let debugInfo: unknown = undefined;
      if (includeDebug) {
        const rawDebug = this.getKv("last_health_debug");
        try {
          debugInfo = rawDebug ? JSON.parse(rawDebug) : null;
        } catch {
          debugInfo = null;
        }
      }
      return jsonResponse({
        ok: true,
        health: this.getLatestHealth(),
        ...(includeDebug ? { debug: debugInfo } : {}),
      });
    }

    return jsonResponse({ detail: "Not Found" }, 404);
  }

  // ---- Route implementations ----

  private async handleUpdateProfile(request: Request): Promise<Response> {
    let body: Record<string, unknown>;
    try {
      body = (await request.json()) as Record<string, unknown>;
    } catch {
      return jsonResponse({ detail: "Invalid JSON body" }, 400);
    }

    const current = this.getProfileSettings();
    const next: ProfileSettings = {
      bot_name:
        typeof body.bot_name === "string" && body.bot_name.trim()
          ? body.bot_name.trim().slice(0, 40)
          : current.bot_name,
      user_name:
        typeof body.user_name === "string" && body.user_name.trim()
          ? body.user_name.trim().slice(0, 40)
          : current.user_name,
      bot_uin: body.bot_uin !== undefined ? parsePositiveUin(body.bot_uin, current.bot_uin) : current.bot_uin,
      user_uin: body.user_uin !== undefined ? parsePositiveUin(body.user_uin, current.user_uin) : current.user_uin,
      quick_actions:
        body.quick_actions !== undefined
          ? sanitizeQuickActions(body.quick_actions)
          : current.quick_actions,
    };

    if (next.bot_uin === next.user_uin) {
      return jsonResponse({ detail: "bot_uin and user_uin must be different" }, 400);
    }

    this.setKv("profile_settings", JSON.stringify(next));
    const payload = this.buildProfilePayload();
    this.broadcastToClients({ type: "profile_updated", data: payload });
    this.sendToBridge({ type: "bridge_profile_updated", data: next });
    return jsonResponse({ ok: true, ...payload });
  }

  private async handleUpdatePushSettings(request: Request): Promise<Response> {
    let body: Record<string, unknown>;
    try {
      body = (await request.json()) as Record<string, unknown>;
    } catch {
      return jsonResponse({ detail: "Invalid JSON body" }, 400);
    }
    const current = this.getPushSettings();
    const next: PushSettings = {
      bark_url: typeof body.bark_url === "string" ? normalizeBarkUrl(body.bark_url) : current.bark_url,
      bark_sound: typeof body.bark_sound === "string" && body.bark_sound.trim() ? body.bark_sound.trim() : current.bark_sound,
      bark_group: typeof body.bark_group === "string" && body.bark_group.trim() ? body.bark_group.trim() : current.bark_group,
      app_url_scheme: typeof body.app_url_scheme === "string" ? body.app_url_scheme.trim() : current.app_url_scheme,
      ntfy_url: typeof body.ntfy_url === "string" ? body.ntfy_url.trim() : current.ntfy_url,
      ntfy_topic: typeof body.ntfy_topic === "string" ? body.ntfy_topic.trim() : current.ntfy_topic,
      webhook_url: typeof body.webhook_url === "string" ? body.webhook_url.trim() : current.webhook_url,
      offline_grace_seconds:
        typeof body.offline_grace_seconds === "number" && Number.isFinite(body.offline_grace_seconds)
          ? Math.max(0, Math.min(30, body.offline_grace_seconds))
          : current.offline_grace_seconds,
      notify_preview: typeof body.notify_preview === "boolean" ? body.notify_preview : current.notify_preview,
    };
    this.setKv("push_settings", JSON.stringify(next));
    this.broadcastToClients({ type: "profile_updated", data: this.buildProfilePayload() });
    return jsonResponse({ ok: true, push: next, push_configured: isPushConfigured(next) });
  }

  private async readUploadedFile(
    request: Request,
    defaultName: string
  ): Promise<{ bytes: Uint8Array; filename: string; mimeType: string } | Response> {
    const ctype = (request.headers.get("Content-Type") ?? "").toLowerCase();
    if (ctype.includes("multipart/form-data")) {
      const form = await request.formData();
      const file = form.get("file");
      if (!file || typeof file === "string") {
        return jsonResponse({ detail: "Missing multipart file field" }, 400);
      }
      const blob = file as File;
      const bytes = new Uint8Array(await blob.arrayBuffer());
      if (bytes.length === 0) return jsonResponse({ detail: "Empty upload" }, 400);
      if (bytes.length > MAX_UPLOAD_BYTES) return jsonResponse({ detail: "File exceeds 25MB limit" }, 413);
      return {
        bytes,
        filename: blob.name || defaultName,
        mimeType: blob.type || "",
      };
    }

    const bytes = new Uint8Array(await request.arrayBuffer());
    if (bytes.length === 0) return jsonResponse({ detail: "Empty upload" }, 400);
    if (bytes.length > MAX_UPLOAD_BYTES) return jsonResponse({ detail: "File exceeds 25MB limit" }, 413);
    return {
      bytes,
      filename: decodeURIComponent(request.headers.get("X-Filename") || defaultName),
      mimeType: ctype.split(";")[0].trim(),
    };
  }

  private async handleUploadAvatar(request: Request, url: URL): Promise<Response> {
    const role = (url.searchParams.get("role") ?? "bot").trim().toLowerCase();
    if (role !== "bot" && role !== "user") {
      return jsonResponse({ detail: "Unsupported avatar role" }, 400);
    }
    const uploaded = await this.readUploadedFile(request, "avatar.png");
    if (uploaded instanceof Response) return uploaded;
    if (!looksLikeImage(uploaded.bytes, uploaded.mimeType)) {
      return jsonResponse({ detail: "Avatar must be an image file" }, 400);
    }
    const saved = await this.media.saveBytes({
      data: uploaded.bytes,
      kind: `avatar_${role}`,
      filename: uploaded.filename,
      mimeType: uploaded.mimeType,
    });
    this.setKv(`avatar_${role}_media_id`, saved.media_id);
    const payload = this.buildProfilePayload();
    this.broadcastToClients({ type: "profile_updated", data: payload });
    return jsonResponse({ ok: true, ...payload });
  }

  private async handleGetAvatar(url: URL): Promise<Response> {
    const role = (url.searchParams.get("role") ?? "bot").trim().toLowerCase();
    if (role !== "bot" && role !== "user") {
      return jsonResponse({ detail: "Unsupported avatar role" }, 400);
    }
    const mediaId = (this.getKv(`avatar_${role}_media_id`) ?? "").trim();
    if (!mediaId) return jsonResponse({ detail: "Avatar not set" }, 404);
    return this.handleDownloadMedia(mediaId);
  }

  private handleDeleteAvatar(url: URL): Response {
    const role = (url.searchParams.get("role") ?? "bot").trim().toLowerCase();
    if (role !== "bot" && role !== "user") {
      return jsonResponse({ detail: "Unsupported avatar role" }, 400);
    }
    this.setKv(`avatar_${role}_media_id`, "");
    const payload = this.buildProfilePayload();
    this.broadcastToClients({ type: "profile_updated", data: payload });
    return jsonResponse({ ok: true, ...payload });
  }

  private async handleUploadSticker(request: Request, url: URL): Promise<Response> {
    const label = (url.searchParams.get("label") ?? "").trim().slice(0, 40);
    const uploaded = await this.readUploadedFile(request, "sticker.png");
    if (uploaded instanceof Response) return uploaded;
    if (!looksLikeImage(uploaded.bytes, uploaded.mimeType)) {
      return jsonResponse({ detail: "Sticker must be an image file" }, 400);
    }
    const saved = await this.media.saveBytes({
      data: uploaded.bytes,
      kind: "image",
      filename: uploaded.filename,
      mimeType: uploaded.mimeType,
    });

    const existing = this.listCustomStickers()
      .filter((s) => s.media_id !== saved.media_id)
      .map((s) => ({ media_id: s.media_id, label: s.label, created_at: s.created_at }));
    const now = Math.floor(Date.now() / 1000);
    existing.unshift({ media_id: saved.media_id, label, created_at: now });
    this.setKv("custom_stickers", JSON.stringify(existing));

    const items = this.listCustomStickers();
    const added = items.find((s) => s.media_id === saved.media_id) ?? {
      id: saved.media_id,
      media_id: saved.media_id,
      label,
      filename: saved.filename,
      mime_type: saved.mime_type,
      size_bytes: saved.size_bytes,
      sha256: saved.sha256,
      url: saved.url,
      created_at: now,
    };
    this.broadcastToClients({ type: "stickers_updated", data: { stickers: items } });
    return jsonResponse({ ok: true, sticker: added, stickers: items });
  }

  private handleDeleteSticker(stickerId: string): Response {
    const target = stickerId.trim();
    const current = this.listCustomStickers();
    const filtered = current.filter((s) => s.media_id !== target);
    const removed = filtered.length !== current.length;
    if (removed) {
      this.setKv(
        "custom_stickers",
        JSON.stringify(filtered.map((s) => ({ media_id: s.media_id, label: s.label, created_at: s.created_at })))
      );
      this.broadcastToClients({ type: "stickers_updated", data: { stickers: filtered } });
    }
    return jsonResponse({ ok: true, removed, stickers: filtered });
  }

  private async handleRenameSticker(stickerId: string, request: Request): Promise<Response> {
    let body: { label?: string };
    try {
      body = (await request.json()) as { label?: string };
    } catch {
      return jsonResponse({ detail: "Invalid JSON body" }, 400);
    }
    const target = stickerId.trim();
    const nextLabel = String(body.label ?? "").trim().slice(0, 40);
    const current = this.listCustomStickers();
    let updated = false;
    const nextList = current.map((s) => {
      if (s.media_id === target) {
        updated = true;
        return { media_id: s.media_id, label: nextLabel, created_at: s.created_at };
      }
      return { media_id: s.media_id, label: s.label, created_at: s.created_at };
    });
    if (updated) {
      this.setKv("custom_stickers", JSON.stringify(nextList));
      const refreshed = this.listCustomStickers();
      this.broadcastToClients({ type: "stickers_updated", data: { stickers: refreshed } });
      const item = refreshed.find((s) => s.media_id === target) ?? null;
      return jsonResponse({ ok: true, updated: true, sticker: item, stickers: refreshed });
    }
    return jsonResponse({ ok: false, detail: "Sticker not found" }, 404);
  }

  private async handleProactiveTest(request: Request): Promise<Response> {
    let body: { text?: string; delay_seconds?: number; force_push?: boolean } = {};
    try {
      const raw = await request.text();
      if (raw.trim()) {
        body = JSON.parse(raw) as typeof body;
      }
    } catch {
      return jsonResponse({ detail: "Invalid JSON body" }, 400);
    }

    const prof = this.getProfileSettings();
    const text =
      typeof body.text === "string" && body.text.trim()
        ? body.text.trim().slice(0, 300)
        : `嗨，${prof.bot_name} 刚刚突然想到你了～ 这是一条主动消息推送测试 ✨`;
    const delaySec = Math.max(0, Math.min(30, Number(body.delay_seconds ?? 0) || 0));
    const forcePush = body.force_push !== false;

    if (delaySec > 0) {
      const fireAt = Date.now() + Math.round(delaySec * 1000);
      const list = this.getScheduledProactive();
      list.push({
        id: `pro_${Date.now()}_${Math.random().toString(36).slice(2, 8)}`,
        text,
        fire_at: fireAt,
        force_push: forcePush,
      });
      this.setScheduledProactive(list);
      await this.scheduleEarliestAlarm(fireAt);
      return jsonResponse({
        ok: true,
        scheduled: true,
        delay_seconds: delaySec,
        push_configured: isPushConfigured(this.getPushSettings()),
      });
    }

    const { message, pushResults } = await this.emitProactiveMessage(text, forcePush);
    return jsonResponse({
      ok: true,
      scheduled: false,
      message,
      push_configured: isPushConfigured(this.getPushSettings()),
      push_results: pushResults,
    });
  }

  private handlePairing(url: URL): Response {
    const prof = this.getProfileSettings();
    const baseRaw = (this.env.PUBLIC_BASE_URL ?? "").trim().replace(/\/+$/, "") || url.origin;
    const wsBase = baseRaw.startsWith("https://")
      ? `wss://${baseRaw.slice(8)}/ws`
      : baseRaw.startsWith("http://")
        ? `ws://${baseRaw.slice(7)}/ws`
        : `wss://${baseRaw}/ws`;
    const roomParam = url.searchParams.get("room")?.trim();
    const httpUrl = roomParam ? `${baseRaw}` : baseRaw;

    const compact = {
      v: 2,
      name: prof.bot_name,
      http: httpUrl,
      ws: wsBase,
      token: this.getAccessToken(),
      pin: "",
      user_name: prof.user_name,
      user_uin: prof.user_uin,
      bot_uin: prof.bot_uin,
      ...(roomParam ? { room: roomParam } : {}),
    };
    const encoded = encodeBase64Url(JSON.stringify(compact));
    return jsonResponse({
      json: compact,
      uri: `astrchat://pair?d=${encoded}`,
      legacy_uri: `yeling://pair?d=${encoded}`,
    });
  }

  private handleSyncMessages(url: URL): Response {
    const afterSeq = Math.max(0, Number(url.searchParams.get("after_seq") ?? "0") || 0);
    const limit = Math.max(1, Math.min(500, Number(url.searchParams.get("limit") ?? "100") || 100));
    const rows = this.sql
      .exec<MessageRow>(
        "SELECT * FROM messages WHERE seq_id > ? ORDER BY seq_id ASC LIMIT ?",
        afterSeq,
        limit
      )
      .toArray();
    const items = rows.map((r) => this.rowToMessage(r));
    const latest = this.getLatestSeqId();
    return jsonResponse({
      messages: items,
      latest_seq_id: latest,
      last_read_seq_id: this.getReadSeqId(),
      has_more: items.length > 0 && items[items.length - 1].seq_id < latest,
    });
  }

  private handleHistoryMessages(url: URL): Response {
    const beforeRaw = url.searchParams.get("before_seq");
    const beforeSeq = beforeRaw ? Number(beforeRaw) : null;
    const limit = Math.max(1, Math.min(200, Number(url.searchParams.get("limit") ?? "50") || 50));

    const rows =
      beforeSeq && beforeSeq > 0
        ? this.sql
            .exec<MessageRow>(
              "SELECT * FROM messages WHERE seq_id < ? ORDER BY seq_id DESC LIMIT ?",
              beforeSeq,
              limit
            )
            .toArray()
        : this.sql
            .exec<MessageRow>("SELECT * FROM messages ORDER BY seq_id DESC LIMIT ?", limit)
            .toArray();

    const items = rows.map((r) => this.rowToMessage(r)).reverse();
    return jsonResponse({
      messages: items,
      latest_seq_id: this.getLatestSeqId(),
    });
  }

  private processUserMessage(body: {
    segments?: MessageSegment[];
    text?: string | null;
    reply_to_msg_id?: number | null;
    client_msg_id?: string | null;
  }): { message: StoredMessage; created: boolean; delivered: boolean } | null {
    const norm = this.normalizeUserSegments(
      Array.isArray(body.segments) ? body.segments : [],
      body.text,
      body.reply_to_msg_id
    );
    if (norm.segments.length === 0) return null;

    const prof = this.getProfileSettings();
    const bridgeReady = this.isOneBotConnected();
    const { message, created } = this.saveMessage({
      direction: "user",
      senderUin: prof.user_uin,
      receiverUin: prof.bot_uin,
      senderName: prof.user_name,
      segments: norm.segments,
      plainText: norm.plainText,
      replyToMsgId: norm.replyTo,
      clientMsgId: body.client_msg_id,
      deliveredToBridge: bridgeReady,
    });

    let delivered = bridgeReady;
    if (created) {
      this.broadcastToClients({ type: "message", data: message });
      if (bridgeReady) {
        delivered = this.sendToBridge({ type: "bridge_user_message", data: message });
        if (!delivered) {
          this.sql.exec("UPDATE messages SET delivered_to_bridge = 0 WHERE seq_id = ?", message.seq_id);
        }
      }
    }
    return { message, created, delivered };
  }

  private async handleSendMessage(request: Request): Promise<Response> {
    let body: {
      segments?: MessageSegment[];
      text?: string | null;
      reply_to_msg_id?: number | null;
      client_msg_id?: string | null;
    };
    try {
      body = (await request.json()) as typeof body;
    } catch {
      return jsonResponse({ detail: "Invalid JSON body" }, 400);
    }

    const result = this.processUserMessage(body);
    if (!result) {
      return jsonResponse({ detail: "Message segments or text required" }, 400);
    }
    return jsonResponse({
      ok: true,
      created: result.created,
      delivered_to_astrbot: result.delivered,
      message: result.message,
    });
  }

  private async handleMarkRead(request: Request): Promise<Response> {
    let body: { seq_id?: number };
    try {
      body = (await request.json()) as { seq_id?: number };
    } catch {
      return jsonResponse({ detail: "Invalid JSON body" }, 400);
    }
    const seq = Number(body.seq_id ?? 0);
    if (!Number.isFinite(seq) || seq < 0) {
      return jsonResponse({ detail: "Invalid seq_id" }, 400);
    }
    const updated = this.setReadSeqId(seq);
    await this.cancelPendingPush();
    return jsonResponse({ ok: true, last_read_seq_id: updated });
  }

  private async handleUploadMedia(request: Request, url: URL): Promise<Response> {
    const kind = (url.searchParams.get("kind") ?? "image").trim().toLowerCase();
    if (!["image", "record", "file", "video"].includes(kind)) {
      return jsonResponse({ detail: "Unsupported media kind" }, 400);
    }
    const uploaded = await this.readUploadedFile(request, `${kind}.bin`);
    if (uploaded instanceof Response) return uploaded;
    const saved = await this.media.saveBytes({
      data: uploaded.bytes,
      kind,
      filename: uploaded.filename,
      mimeType: uploaded.mimeType,
    });
    return jsonResponse({ ok: true, media: saved });
  }

  private async handleDownloadMedia(mediaId: string): Promise<Response> {
    const loaded = await this.media.readBytes(mediaId);
    if (!loaded) return jsonResponse({ detail: "Media not found" }, 404);
    const safeFilename = loaded.meta.filename.replace(/["\r\n]/g, "_");
    return new Response(loaded.data, {
      status: 200,
      headers: {
        "Content-Type": loaded.meta.mime_type,
        "Content-Length": String(loaded.data.byteLength),
        "Content-Disposition": `inline; filename="${encodeURIComponent(safeFilename)}"`,
        "Cache-Control": "private, max-age=31536000, immutable",
      },
    });
  }

  private async handleHealthPost(request: Request): Promise<Response> {
    const ctype = (request.headers.get("Content-Type") ?? "").toLowerCase();
    const cenc = (request.headers.get("Content-Encoding") ?? "").toLowerCase();
    let rawAny: unknown = {};

    try {
      if (ctype.includes("multipart/form-data") || ctype.includes("application/x-www-form-urlencoded")) {
        const form = await request.formData();
        let found = false;
        for (const val of form.values()) {
          if (typeof val !== "string") {
            const rawBytes = new Uint8Array(await (val as File).arrayBuffer());
            const decoded = await gunzipIfNeeded(rawBytes, "");
            const text = new TextDecoder().decode(decoded).replace(/^\uFEFF/, "");
            try {
              rawAny = JSON.parse(text);
              found = true;
              break;
            } catch {
              continue;
            }
          } else if (val.trim().startsWith("{") || val.trim().startsWith("[")) {
            try {
              rawAny = JSON.parse(val);
              found = true;
              break;
            } catch {
              continue;
            }
          }
        }
        if (!found) {
          const obj: Record<string, string> = {};
          for (const [k, v] of form.entries()) {
            if (typeof v === "string") obj[k] = v;
          }
          rawAny = obj;
        }
      } else {
        const rawBytes = new Uint8Array(await request.arrayBuffer());
        if (rawBytes.length > 0) {
          const decoded = await gunzipIfNeeded(rawBytes, cenc);
          const text = new TextDecoder().decode(decoded).replace(/^\uFEFF/, "");
          rawAny = JSON.parse(text);
        } else {
          // Support query-parameter webhooks from MacroDroid / Tasker / Notify for Xiaomi
          const reqUrl = new URL(request.url);
          const qp: Record<string, string> = {};
          for (const [k, v] of reqUrl.searchParams.entries()) {
            if (k !== "token" && k !== "room") qp[k] = v;
          }
          if (Object.keys(qp).length > 0) rawAny = qp;
        }
      }
    } catch (err) {
      return jsonResponse({ detail: `Invalid health payload: ${String(err)}` }, 400);
    }

    let rawPreview = "";
    let topKeys: string[] = [];
    let sampleMetrics: string[] = [];
    try {
      if (rawAny && typeof rawAny === "object" && !Array.isArray(rawAny)) {
        const rec = rawAny as Record<string, unknown>;
        topKeys = Object.keys(rec).slice(0, 20);
        if (Array.isArray(rec.samples)) {
          const uniq = new Set<string>();
          for (const s of rec.samples) {
            if (s && typeof s === "object") {
              const sr = s as Record<string, unknown>;
              const m = String(sr.metric ?? sr.type ?? sr.name ?? "").trim();
              if (m) uniq.add(m);
            }
            if (uniq.size >= 30) break;
          }
          sampleMetrics = Array.from(uniq);
        }
      }
      rawPreview = JSON.stringify(rawAny).slice(0, 2500);
    } catch {
      rawPreview = String(rawAny).slice(0, 2500);
    }

    let result: { isTestPing: boolean; health: HealthRecord | null };
    try {
      result = normalizeAndMergeHealth(rawAny, this.getLatestHealth());
    } catch (err) {
      this.setKv(
        "last_health_debug",
        JSON.stringify({
          at: new Date().toISOString(),
          ct: ctype,
          ce: cenc,
          topKeys,
          sampleMetrics,
          err: String(err),
          raw: rawPreview,
        })
      );
      return jsonResponse({ detail: String(err) }, 422);
    }

    this.setKv(
      "last_health_debug",
      JSON.stringify({
        at: new Date().toISOString(),
        ct: ctype,
        ce: cenc,
        topKeys,
        sampleMetrics,
        isTestPing: result.isTestPing,
        parsed: result.health,
        raw: rawPreview,
      })
    );

    if (result.isTestPing || !result.health) {
      return jsonResponse({ ok: true, health: null, test_ping: true });
    }

    this.setKv("latest_health", JSON.stringify(result.health));
    // Push real-time update to home bridge so local AstrBot health plugins receive health.json immediately
    this.sendToBridge({ type: "bridge_health_sync", data: result.health });
    return jsonResponse({ ok: true, health: result.health });
  }

  // ---- WebSocket Upgrade & Hibernation Handlers ----

  private async handleClientWsUpgrade(request: Request, url: URL): Promise<Response> {
    if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") {
      return jsonResponse({ detail: "Expected WebSocket upgrade" }, 426);
    }

    const authErr = this.verifyRequestAuth(request, url);
    if (authErr) return authErr;

    const fgParam = (url.searchParams.get("foreground") ?? "1").trim().toLowerCase();
    const initFg = !["0", "false", "no"].includes(fgParam);
    const bgKaParam = (url.searchParams.get("bg_keepalive") ?? "0").trim().toLowerCase();
    const initBgKa = ["1", "true", "yes"].includes(bgKaParam);

    const { client, server } = this.wsFactory.createPair();

    this.ctx.acceptWebSocket(server, ["client"]);
    const att: ClientWsAttachment = {
      role: "client",
      foreground: initFg,
      bgKeepAlive: initBgKa,
      lastSeen: Date.now(),
    };
    this.writeAttachment(server, att);

    if (initFg) {
      await this.cancelPendingPush();
    }

    server.send(JSON.stringify({ type: "hello", data: this.buildProfilePayload() }));
    return this.wsFactory.createUpgradeResponse(client);
  }

  private handleBridgeWsUpgrade(request: Request, url: URL): Response {
    if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") {
      return jsonResponse({ detail: "Expected WebSocket upgrade" }, 426);
    }

    const authErr = this.verifyRequestAuth(request, url, { allowBridgeToken: true });
    if (authErr) return authErr;

    // Close any stale bridge sockets so there is always a single active home bridge
    for (const oldWs of this.getBridgeSockets()) {
      try {
        oldWs.close(4000, "Replaced by newer bridge connection");
      } catch {
        // ignore
      }
    }

    const { client, server } = this.wsFactory.createPair();
    const initOb = (url.searchParams.get("onebot_connected") ?? "0").trim() === "1";

    this.ctx.acceptWebSocket(server, ["bridge"]);
    const att: BridgeWsAttachment = {
      role: "bridge",
      connectedAt: Date.now(),
      lastSeen: Date.now(),
      onebotConnected: initOb,
      bridgeVersion: url.searchParams.get("version") ?? "1.0.0",
    };
    this.writeAttachment(server, att);

    const cutoff = Math.floor(Date.now() / 1000) - PENDING_BRIDGE_REPLAY_WINDOW_SEC;
    const pendingRows = this.sql
      .exec<MessageRow>(
        `SELECT * FROM messages
         WHERE direction = 'user' AND delivered_to_bridge = 0 AND created_at >= ?
         ORDER BY seq_id ASC LIMIT 30`,
        cutoff
      )
      .toArray();

    server.send(
      JSON.stringify({
        type: "bridge_welcome",
        data: {
          profile: this.getProfileSettings(),
          latest_health: this.getLatestHealth(),
          pending_user_messages: pendingRows.map((r) => this.rowToMessage(r)),
        },
      })
    );

    if (initOb) {
      this.broadcastToClients({ type: "status", data: { onebot_connected: true } });
    }

    return this.wsFactory.createUpgradeResponse(client);
  }

  async webSocketMessage(ws: WebSocket, message: string | ArrayBuffer): Promise<void> {
    const rawStr = typeof message === "string" ? message : new TextDecoder().decode(message);
    let frame: Record<string, unknown>;
    try {
      frame = JSON.parse(rawStr) as Record<string, unknown>;
    } catch {
      return;
    }
    if (!frame || typeof frame !== "object") return;

    const att = this.readAttachment(ws);
    if (!att) return;

    if (att.role === "client") {
      await this.handleClientWsFrame(ws, att, frame);
    } else if (att.role === "bridge") {
      await this.handleBridgeWsFrame(ws, att, frame);
    }
  }

  private async handleClientWsFrame(
    ws: WebSocket,
    att: ClientWsAttachment,
    frame: Record<string, unknown>
  ): Promise<void> {
    att.lastSeen = Date.now();
    const type = String(frame.type ?? "").toLowerCase();

    if (type === "ping") {
      this.writeAttachment(ws, att);
      ws.send(JSON.stringify({ type: "pong", ts: frame.ts }));
      return;
    }

    if (type === "presence") {
      att.foreground = Boolean(frame.foreground);
      if (frame.bg_keepalive !== undefined) {
        att.bgKeepAlive = Boolean(frame.bg_keepalive);
      }
      this.writeAttachment(ws, att);
      if (att.foreground) {
        await this.cancelPendingPush();
      }
      return;
    }

    if (type === "ack_read") {
      this.writeAttachment(ws, att);
      const seq = Number(frame.seq_id ?? 0);
      if (Number.isFinite(seq) && seq >= 0) {
        this.setReadSeqId(seq);
        await this.cancelPendingPush();
      }
      return;
    }

    if (type === "local_notified") {
      this.writeAttachment(ws, att);
      const seq = Number(frame.seq_id ?? 0);
      if (Number.isFinite(seq) && seq > 0) {
        await this.ackPendingPushUpTo(seq);
      }
      return;
    }

    if (type === "poke") {
      this.writeAttachment(ws, att);
      if (this.isOneBotConnected()) {
        this.sendToBridge({ type: "bridge_user_poke", created_at: Math.floor(Date.now() / 1000) });
      }
      return;
    }

    if (type === "send_message") {
      this.writeAttachment(ws, att);
      const res = this.processUserMessage({
        segments: Array.isArray(frame.segments) ? (frame.segments as MessageSegment[]) : [],
        text: typeof frame.text === "string" ? frame.text : null,
        reply_to_msg_id: typeof frame.reply_to_msg_id === "number" ? frame.reply_to_msg_id : null,
        client_msg_id: typeof frame.client_msg_id === "string" ? frame.client_msg_id : null,
      });
      if (!res) return;
      ws.send(
        JSON.stringify({
          type: "ack",
          data: {
            client_msg_id: frame.client_msg_id ?? null,
            seq_id: res.message.seq_id,
            onebot_msg_id: res.message.onebot_msg_id,
            created: res.created,
            delivered_to_astrbot: res.delivered,
          },
        })
      );
      return;
    }

    this.writeAttachment(ws, att);
  }

  private async handleBridgeWsFrame(
    ws: WebSocket,
    att: BridgeWsAttachment,
    frame: Record<string, unknown>
  ): Promise<void> {
    att.lastSeen = Date.now();
    const type = String(frame.type ?? "").toLowerCase();

    if (type === "bridge_ping") {
      this.writeAttachment(ws, att);
      ws.send(JSON.stringify({ type: "bridge_pong", ts: frame.ts }));
      return;
    }

    if (type === "bridge_status") {
      const nextConnected = Boolean(frame.onebot_connected);
      const changed = att.onebotConnected !== nextConnected;
      att.onebotConnected = nextConnected;
      this.writeAttachment(ws, att);
      if (changed) {
        this.broadcastToClients({ type: "status", data: { onebot_connected: nextConnected } });
      }
      if (nextConnected) {
        const cutoff = Math.floor(Date.now() / 1000) - PENDING_BRIDGE_REPLAY_WINDOW_SEC;
        const pending = this.sql
          .exec<MessageRow>(
            `SELECT * FROM messages
             WHERE direction = 'user' AND delivered_to_bridge = 0 AND created_at >= ?
             ORDER BY seq_id ASC LIMIT 30`,
            cutoff
          )
          .toArray();
        for (const row of pending) {
          const msg = this.rowToMessage(row);
          ws.send(JSON.stringify({ type: "bridge_user_message", data: msg }));
          this.sql.exec("UPDATE messages SET delivered_to_bridge = 1 WHERE seq_id = ?", msg.seq_id);
        }
      }
      return;
    }

    if (type === "bridge_msg_delivered") {
      this.writeAttachment(ws, att);
      const seqId = Number(frame.seq_id ?? 0);
      if (seqId > 0) {
        this.sql.exec("UPDATE messages SET delivered_to_bridge = 1 WHERE seq_id = ?", seqId);
      }
      return;
    }

    if (type === "bridge_bot_message") {
      this.writeAttachment(ws, att);
      const prof = this.getProfileSettings();
      const rawSegs = Array.isArray(frame.segments) ? (frame.segments as MessageSegment[]) : [];
      const plainText = String(frame.plain_text ?? "");
      const replyTo = typeof frame.reply_to_msg_id === "number" ? frame.reply_to_msg_id : null;
      const reqId = frame.req_id;

      const { message } = this.saveMessage({
        direction: "bot",
        senderUin: prof.bot_uin,
        receiverUin: prof.user_uin,
        senderName: prof.bot_name,
        segments: rawSegs,
        plainText,
        replyToMsgId: replyTo,
      });

      ws.send(
        JSON.stringify({
          type: "bridge_ack",
          req_id: reqId,
          data: {
            seq_id: message.seq_id,
            onebot_msg_id: message.onebot_msg_id,
          },
        })
      );

      this.broadcastToClients({ type: "message", data: message });
      await this.enqueueOfflinePush(message);
      return;
    }

    if (type === "bridge_poke") {
      this.writeAttachment(ws, att);
      const prof = this.getProfileSettings();
      const eventData = {
        type: "poke",
        from_uin: prof.bot_uin,
        target_uin: prof.user_uin,
        sender_name: prof.bot_name,
        created_at: Math.floor(Date.now() / 1000),
      };
      this.broadcastToClients({ type: "poke", data: eventData });
      if (this.foregroundClientCount() === 0 && this.bgKeepAliveClientCount() === 0) {
        const pushCfg = this.getPushSettings();
        if (isPushConfigured(pushCfg)) {
          await this.dispatchPush(pushCfg, prof.bot_name, `${prof.bot_name} 戳了戳你`);
        }
      }
      return;
    }

    if (type === "bridge_typing") {
      this.writeAttachment(ws, att);
      const prof = this.getProfileSettings();
      const data = (frame.data && typeof frame.data === "object"
        ? frame.data
        : {
            typing: Boolean(frame.typing),
            event_type: Number(frame.event_type ?? 1),
            user_id: prof.user_uin,
            sender_name: prof.bot_name,
            ttl_seconds: 6,
            created_at: Math.floor(Date.now() / 1000),
          }) as Record<string, unknown>;
      this.broadcastToClients({ type: "typing", data });
      return;
    }

    this.writeAttachment(ws, att);
  }

  async webSocketClose(ws: WebSocket): Promise<void> {
    const att = this.readAttachment(ws);
    if (att?.role === "bridge") {
      // Only broadcast offline if no other active bridge remains
      const othersOnline = this.getBridgeSockets().some((other) => {
        if (other === ws) return false;
        const oAtt = this.readAttachment(other);
        return Boolean(oAtt && oAtt.role === "bridge" && oAtt.onebotConnected);
      });
      if (!othersOnline) {
        this.broadcastToClients({ type: "status", data: { onebot_connected: false } });
      }
    }
  }

  async webSocketError(ws: WebSocket): Promise<void> {
    await this.webSocketClose(ws);
  }
}
