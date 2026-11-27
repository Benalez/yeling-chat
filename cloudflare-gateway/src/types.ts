export interface Env {
  CHAT_ROOM: DurableObjectNamespace;
  MEDIA_BUCKET?: R2Bucket;

  // Secrets (set via `wrangler secret put`)
  ACCESS_TOKEN?: string;
  BRIDGE_TOKEN?: string;
  BARK_URL?: string;
  NTFY_URL?: string;
  NTFY_TOPIC?: string;
  WEBHOOK_URL?: string;

  // Vars (wrangler.toml)
  BOT_NAME?: string;
  USER_NAME?: string;
  BOT_UIN?: string;
  USER_UIN?: string;
  BARK_SOUND?: string;
  BARK_GROUP?: string;
  APP_URL_SCHEME?: string;
  OFFLINE_GRACE_SECONDS?: string;
  NOTIFY_PREVIEW?: string;
  PUBLIC_BASE_URL?: string;
}

export interface QuickAction {
  id: string;
  label: string;
  command: string;
  icon?: string;
}

export interface ProfileSettings {
  bot_name: string;
  user_name: string;
  bot_uin: string;
  user_uin: string;
  quick_actions: QuickAction[];
}

export interface PushSettings {
  bark_url: string;
  bark_sound: string;
  bark_group: string;
  app_url_scheme: string;
  ntfy_url: string;
  ntfy_topic: string;
  webhook_url: string;
  offline_grace_seconds: number;
  notify_preview: boolean;
}

export interface MessageSegment {
  type: string;
  text?: string;
  media_id?: string;
  url?: string;
  filename?: string;
  mime_type?: string;
  size_bytes?: number;
  sha256?: string;
  id?: string | number;
  name?: string;
  is_sticker?: boolean;
  sticker_name?: string;
  summary?: string;
  [key: string]: unknown;
}

export interface StoredMessage {
  seq_id: number;
  onebot_msg_id: number;
  direction: "user" | "bot" | "system";
  sender_uin: string;
  receiver_uin: string;
  sender_name: string;
  segments: MessageSegment[];
  plain_text: string;
  reply_to_msg_id: number | null;
  client_msg_id: string | null;
  created_at: number;
}

export interface StoredMediaMeta {
  media_id: string;
  kind: string;
  filename: string;
  mime_type: string;
  size_bytes: number;
  sha256: string;
  url: string;
  created_at: number;
}

export interface CustomStickerEntry {
  id: string;
  media_id: string;
  label: string;
  filename: string;
  mime_type: string;
  size_bytes: number;
  sha256: string;
  url: string;
  created_at: number;
}

export interface HealthRecord {
  recorded_at: string;
  date: string;
  source: string;
  steps?: number;
  sleep_hours?: number;
  sleep_deep_hours?: number;
  sleep_rem_hours?: number;
  sleep_core_hours?: number;
  resting_bpm?: number;
  heart_bpm?: number;
  latest_bpm?: number;
  heart_rate_max?: number;
  heart_rate_min?: number;
  active_energy_kcal?: number;
  exercise_minutes?: number;
  distance_m?: number;
  stress?: number;
  blood_oxygen?: number;
}

export interface ClientWsAttachment {
  role: "client";
  foreground: boolean;
  bgKeepAlive?: boolean;
  lastSeen: number;
}

export interface BridgeWsAttachment {
  role: "bridge";
  connectedAt: number;
  lastSeen: number;
  onebotConnected: boolean;
  bridgeVersion?: string;
}

export type SocketAttachment = ClientWsAttachment | BridgeWsAttachment;

export interface SqlCursorLike<T = Record<string, unknown>> {
  toArray(): T[];
  one?(): T;
}

export interface SqlStorageLike {
  exec<T = Record<string, unknown>>(query: string, ...bindings: unknown[]): SqlCursorLike<T>;
}

export const DEFAULT_QUICK_ACTIONS: QuickAction[] = [
  { id: "voice_status", label: "语音状态", command: "/语音 状态", icon: "record_voice_over" },
  { id: "help", label: "帮助指令", command: "/help", icon: "help_outline" },
  { id: "new_chat", label: "开启新对话", command: "/reset", icon: "refresh" },
];
