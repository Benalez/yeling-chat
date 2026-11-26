import type { MessageSegment, PushSettings } from "./types";

export interface PendingPushItem {
  seq_id?: number;
  plain_text: string;
  segments: MessageSegment[];
}

export interface SendPushOptions {
  iconUrl?: string;
}

export function isPushConfigured(cfg: PushSettings): boolean {
  return Boolean(
    cfg.bark_url.trim() ||
      (cfg.ntfy_url.trim() && cfg.ntfy_topic.trim()) ||
      (cfg.webhook_url ?? "").trim()
  );
}

export function formatNotificationBody(
  plainText: string,
  segments: MessageSegment[],
  showPreview: boolean
): string {
  if (!showPreview) return "发来了一条新消息";
  const text = plainText.trim();
  if (text) {
    return text.length > 120 ? `${text.slice(0, 120)}...` : text;
  }
  for (const seg of segments) {
    const sName = String(seg.sticker_name ?? seg.summary ?? "").trim();
    if (sName) return `[表情:${sName}]`;
  }
  const kinds = segments.map((s) => String(s.type ?? ""));
  if (kinds.includes("image")) return "[图片]";
  if (kinds.includes("record")) return "[语音]";
  if (kinds.includes("face")) return "[表情]";
  if (kinds.includes("poke")) return "戳了戳你";
  if (kinds.includes("video")) return "[视频]";
  if (kinds.includes("file")) return "[文件]";
  return "发来了一条新消息";
}

export function formatCoalescedPushBody(
  batch: PendingPushItem[],
  showPreview: boolean
): string {
  if (batch.length === 0) return "发来了一条新消息";
  const texts = batch.map((m) => m.plain_text.trim()).filter(Boolean);
  const last = batch[batch.length - 1];
  if (texts.length > 0) {
    const merged = texts.slice(-3).join("\n");
    return formatNotificationBody(merged, last.segments, showPreview);
  }
  return formatNotificationBody(last.plain_text, last.segments, showPreview);
}

export function normalizeBarkUrl(raw: string): string {
  const trimmed = raw.trim();
  if (!trimmed) return "";
  try {
    const parsed = new URL(trimmed);
    const segments = parsed.pathname.split("/").filter(Boolean);
    if (parsed.hostname.toLowerCase() === "api.day.app" && segments.length > 1) {
      return `${parsed.origin}/${segments[0]}`;
    }
    return trimmed.replace(/\/+$/, "");
  } catch {
    return trimmed.replace(/\/+$/, "");
  }
}

export async function sendPushNotification(
  cfg: PushSettings,
  title: string,
  body: string,
  fetchFn: typeof fetch = fetch,
  opts: SendPushOptions = {}
): Promise<Record<string, unknown>> {
  const results: Record<string, unknown> = {};
  const iconUrl = (opts.iconUrl ?? "").trim();

  const barkBase = normalizeBarkUrl(cfg.bark_url);
  if (barkBase) {
    const payload: Record<string, unknown> = {
      title,
      body,
      group: cfg.bark_group.trim() || "astrchat",
      sound: cfg.bark_sound.trim() || "minuet",
      level: "timeSensitive",
      isArchive: 0,
    };
    if (iconUrl) {
      payload.icon = iconUrl;
    }
    if (cfg.app_url_scheme.trim()) {
      payload.url = cfg.app_url_scheme.trim();
    }
    try {
      const resp = await fetchFn(barkBase, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(payload),
      });
      results.bark = { ok: resp.ok, status: resp.status };
    } catch (err) {
      results.bark = { ok: false, error: String(err) };
    }
  }

  // Use ntfy JSON publish API so UTF-8 Chinese titles & emojis render cleanly across Android/iOS/Desktop.
  const ntfyBase = cfg.ntfy_url.trim().replace(/\/+$/, "");
  const ntfyTopic = cfg.ntfy_topic.trim().replace(/^\/+|\/+$/g, "");
  if (ntfyBase && ntfyTopic) {
    const jsonPayload: Record<string, unknown> = {
      topic: ntfyTopic,
      title: title || "AstrChat",
      message: body,
      tags: ["speech_balloon"],
    };
    if (iconUrl) {
      jsonPayload.icon = iconUrl;
    }
    if (cfg.app_url_scheme.trim()) {
      jsonPayload.click = cfg.app_url_scheme.trim();
    }
    try {
      const resp = await fetchFn(ntfyBase, {
        method: "POST",
        headers: { "Content-Type": "application/json; charset=utf-8" },
        body: JSON.stringify(jsonPayload),
      });
      results.ntfy = { ok: resp.ok, status: resp.status };
    } catch (err) {
      results.ntfy = { ok: false, error: String(err) };
    }
  }

  // Universal Webhook (Gotify, ServerChan, PushPlus, Feishu/DingTalk bridges, custom Android relays)
  const webhookUrl = (cfg.webhook_url ?? "").trim();
  if (webhookUrl) {
    const payload: Record<string, unknown> = {
      title: title || "AstrChat",
      body,
      message: body,
      text: `${title || "AstrChat"}: ${body}`,
      desp: body,
      app: "AstrChat",
      url: cfg.app_url_scheme.trim() || "astrchat://open",
    };
    try {
      const resp = await fetchFn(webhookUrl, {
        method: "POST",
        headers: { "Content-Type": "application/json; charset=utf-8" },
        body: JSON.stringify(payload),
      });
      results.webhook = { ok: resp.ok, status: resp.status };
    } catch (err) {
      results.webhook = { ok: false, error: String(err) };
    }
  }

  return results;
}
