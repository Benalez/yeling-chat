import { ChatRoomDO } from "./chat_room_do";
import type { Env } from "./types";

export { ChatRoomDO };

const CORS_HEADERS: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, POST, PUT, DELETE, OPTIONS",
  "Access-Control-Allow-Headers": "Authorization, Content-Type, X-Room-ID",
};

function sanitizeRoomId(raw: string | null): string {
  const cleaned = (raw ?? "").trim().replace(/[^a-zA-Z0-9_-]/g, "");
  return cleaned.slice(0, 48) || "default";
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: CORS_HEADERS });
    }

    const url = new URL(request.url);
    const roomId = sanitizeRoomId(
      request.headers.get("X-Room-ID") || url.searchParams.get("room")
    );
    const stub = env.CHAT_ROOM.get(env.CHAT_ROOM.idFromName(roomId));
    const resp = await stub.fetch(request);

    // WebSocket upgrade responses (101) cannot have headers mutated via new Response
    if (resp.status === 101 || resp.webSocket) {
      return resp;
    }

    const withCors = new Response(resp.body, resp);
    for (const [k, v] of Object.entries(CORS_HEADERS)) {
      withCors.headers.set(k, v);
    }
    return withCors;
  },
} satisfies ExportedHandler<Env>;
