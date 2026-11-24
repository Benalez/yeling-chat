import type { SqlStorageLike, StoredMediaMeta } from "./types";

export const MAX_UPLOAD_BYTES = 25 * 1024 * 1024;
const SQLITE_CHUNK_SIZE = 512 * 1024; // 512 KB per row (well under 8 MB DO SQLite limit)

const EXT_TO_MIME: Record<string, string> = {
  ".png": "image/png",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".gif": "image/gif",
  ".webp": "image/webp",
  ".bmp": "image/bmp",
  ".wav": "audio/wav",
  ".mp3": "audio/mpeg",
  ".m4a": "audio/mp4",
  ".aac": "audio/aac",
  ".ogg": "audio/ogg",
  ".amr": "audio/amr",
  ".silk": "audio/silk",
  ".mp4": "video/mp4",
  ".mov": "video/quicktime",
  ".pdf": "application/pdf",
  ".txt": "text/plain",
  ".json": "application/json",
};

const MIME_TO_EXT: Record<string, string> = {
  "image/png": ".png",
  "image/jpeg": ".jpg",
  "image/gif": ".gif",
  "image/webp": ".webp",
  "image/bmp": ".bmp",
  "audio/wav": ".wav",
  "audio/x-wav": ".wav",
  "audio/mpeg": ".mp3",
  "audio/mp4": ".m4a",
  "audio/x-m4a": ".m4a",
  "audio/aac": ".aac",
  "audio/ogg": ".ogg",
  "audio/amr": ".amr",
  "audio/silk": ".silk",
  "video/mp4": ".mp4",
  "video/quicktime": ".mov",
};

export function looksLikeImage(raw: Uint8Array, contentType: string): boolean {
  if (contentType.trim().toLowerCase().startsWith("image/")) return true;
  if (raw.length >= 8 && raw[0] === 0x89 && raw[1] === 0x50 && raw[2] === 0x4e && raw[3] === 0x47) return true;
  if (raw.length >= 3 && raw[0] === 0xff && raw[1] === 0xd8 && raw[2] === 0xff) return true;
  if (raw.length >= 6 && raw[0] === 0x47 && raw[1] === 0x49 && raw[2] === 0x46 && raw[3] === 0x38) return true;
  if (
    raw.length >= 12 &&
    raw[0] === 0x52 &&
    raw[1] === 0x49 &&
    raw[2] === 0x46 &&
    raw[3] === 0x46 &&
    raw[8] === 0x57 &&
    raw[9] === 0x45 &&
    raw[10] === 0x42 &&
    raw[11] === 0x50
  ) {
    return true;
  }
  if (raw.length >= 2 && raw[0] === 0x42 && raw[1] === 0x4d) return true;
  return false;
}

export function guessExtensionFromMagic(raw: Uint8Array, kind: string): string {
  if (kind === "image" || kind.startsWith("avatar_")) {
    if (raw.length >= 8 && raw[0] === 0x89 && raw[1] === 0x50 && raw[2] === 0x4e && raw[3] === 0x47) return ".png";
    if (raw.length >= 3 && raw[0] === 0xff && raw[1] === 0xd8 && raw[2] === 0xff) return ".jpg";
    if (raw.length >= 6 && raw[0] === 0x47 && raw[1] === 0x49 && raw[2] === 0x46 && raw[3] === 0x38) return ".gif";
    if (raw.length >= 12 && raw[0] === 0x52 && raw[1] === 0x49 && raw[8] === 0x57 && raw[9] === 0x45) return ".webp";
    return ".png";
  }
  if (kind === "record") {
    if (raw.length >= 12 && raw[0] === 0x52 && raw[1] === 0x49 && raw[8] === 0x57 && raw[9] === 0x41) return ".wav";
    if (raw.length >= 8 && raw[4] === 0x66 && raw[5] === 0x74 && raw[6] === 0x79 && raw[7] === 0x70) return ".m4a";
    if (raw.length >= 4 && raw[0] === 0x4f && raw[1] === 0x67 && raw[2] === 0x67 && raw[3] === 0x53) return ".ogg";
    if (raw.length >= 3 && raw[0] === 0x49 && raw[1] === 0x44 && raw[2] === 0x33) return ".mp3";
    if (raw.length >= 2 && raw[0] === 0xff && (raw[1] & 0xe0) === 0xe0) return ".mp3";
    if (raw.length >= 5 && raw[0] === 0x23 && raw[1] === 0x21 && raw[2] === 0x41 && raw[3] === 0x4d && raw[4] === 0x52) {
      return ".amr";
    }
    return ".wav";
  }
  return ".bin";
}

function getBaseName(filename: string): string {
  const clean = filename.replace(/\\/g, "/").split("/").pop() ?? "";
  return clean.trim();
}

function getExt(filename: string): string {
  const idx = filename.lastIndexOf(".");
  if (idx <= 0 || idx === filename.length - 1) return "";
  return filename.slice(idx).toLowerCase();
}

export async function sha256Hex(data: Uint8Array): Promise<string> {
  const buf = await crypto.subtle.digest("SHA-256", data);
  return Array.from(new Uint8Array(buf))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

function generateMediaId(): string {
  return crypto.randomUUID().replace(/-/g, "");
}

interface MediaRow {
  media_id: string;
  kind: string;
  filename: string;
  mime_type: string;
  storage_backend: string;
  r2_key: string;
  size_bytes: number;
  sha256: string;
  created_at: number;
}

export function rowToMediaMeta(row: MediaRow): StoredMediaMeta {
  return {
    media_id: String(row.media_id),
    kind: String(row.kind),
    filename: String(row.filename),
    mime_type: String(row.mime_type),
    size_bytes: Number(row.size_bytes),
    sha256: String(row.sha256),
    url: `/api/v1/media/${row.media_id}`,
    created_at: Number(row.created_at),
  };
}

export class HybridMediaStore {
  constructor(
    private readonly sql: SqlStorageLike,
    private readonly r2?: R2Bucket
  ) {}

  findBySha256(sha256: string, kind: string): StoredMediaMeta | null {
    const rows = this.sql
      .exec<MediaRow>(
        "SELECT * FROM media WHERE sha256 = ? AND kind = ? LIMIT 1",
        sha256,
        kind
      )
      .toArray();
    return rows.length > 0 ? rowToMediaMeta(rows[0]) : null;
  }

  getMeta(mediaId: string): (StoredMediaMeta & { storage_backend: string; r2_key: string }) | null {
    const rows = this.sql
      .exec<MediaRow>("SELECT * FROM media WHERE media_id = ? LIMIT 1", mediaId)
      .toArray();
    if (rows.length === 0) return null;
    return {
      ...rowToMediaMeta(rows[0]),
      storage_backend: String(rows[0].storage_backend),
      r2_key: String(rows[0].r2_key),
    };
  }

  async saveBytes(params: {
    data: Uint8Array;
    kind: string;
    filename?: string;
    mimeType?: string;
  }): Promise<StoredMediaMeta> {
    const { data, kind } = params;
    const digest = await sha256Hex(data);

    const existing = this.findBySha256(digest, kind);
    if (existing) {
      return existing;
    }

    let cleanName = getBaseName(params.filename ?? "");
    let ext = getExt(cleanName);
    const providedMime = (params.mimeType ?? "").split(";")[0].trim().toLowerCase();

    if (!ext) {
      ext = MIME_TO_EXT[providedMime] || guessExtensionFromMagic(data, kind);
    }
    const resolvedMime =
      providedMime && providedMime !== "application/octet-stream"
        ? providedMime
        : EXT_TO_MIME[ext] ||
          (kind === "image" || kind.startsWith("avatar_")
            ? "image/png"
            : kind === "record"
              ? "audio/wav"
              : "application/octet-stream");

    if (!cleanName) {
      cleanName = `${kind}_${digest.slice(0, 12)}${ext}`;
    }

    const mediaId = generateMediaId();
    const r2Key = `${kind}/${mediaId}${ext}`;
    const createdAt = Math.floor(Date.now() / 1000);
    let backend = "sqlite";

    if (this.r2) {
      await this.r2.put(r2Key, data, {
        httpMetadata: { contentType: resolvedMime },
        customMetadata: { mediaId, kind, sha256: digest },
      });
      backend = "r2";
    } else {
      for (let offset = 0, idx = 0; offset < data.length; offset += SQLITE_CHUNK_SIZE, idx++) {
        const slice = data.subarray(offset, Math.min(offset + SQLITE_CHUNK_SIZE, data.length));
        this.sql.exec(
          "INSERT INTO media_chunks (media_id, chunk_index, data) VALUES (?, ?, ?)",
          mediaId,
          idx,
          slice
        );
      }
    }

    this.sql.exec(
      `INSERT INTO media (
        media_id, kind, filename, mime_type, storage_backend, r2_key, size_bytes, sha256, created_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      mediaId,
      kind,
      cleanName,
      resolvedMime,
      backend,
      r2Key,
      data.length,
      digest,
      createdAt
    );

    return {
      media_id: mediaId,
      kind,
      filename: cleanName,
      mime_type: resolvedMime,
      size_bytes: data.length,
      sha256: digest,
      url: `/api/v1/media/${mediaId}`,
      created_at: createdAt,
    };
  }

  async readBytes(mediaId: string): Promise<{ meta: StoredMediaMeta; data: Uint8Array } | null> {
    const meta = this.getMeta(mediaId);
    if (!meta) return null;

    if (meta.storage_backend === "r2" && this.r2) {
      const obj = await this.r2.get(meta.r2_key);
      if (!obj) return null;
      const buf = await obj.arrayBuffer();
      return { meta, data: new Uint8Array(buf) };
    }

    const chunks = this.sql
      .exec<{ chunk_index: number; data: ArrayBuffer | Uint8Array }>(
        "SELECT chunk_index, data FROM media_chunks WHERE media_id = ? ORDER BY chunk_index ASC",
        mediaId
      )
      .toArray();
    if (chunks.length === 0) return null;

    const totalLen = chunks.reduce((acc, c) => {
      const u = c.data instanceof Uint8Array ? c.data : new Uint8Array(c.data);
      return acc + u.byteLength;
    }, 0);
    const combined = new Uint8Array(totalLen);
    let offset = 0;
    for (const c of chunks) {
      const u = c.data instanceof Uint8Array ? c.data : new Uint8Array(c.data);
      combined.set(u, offset);
      offset += u.byteLength;
    }
    return { meta, data: combined };
  }
}
