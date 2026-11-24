"""SQLite persistence for messages, incremental sync cursors, and media blobs."""

from __future__ import annotations

import hashlib
import json
import mimetypes
import sqlite3
import threading
import time
import uuid
from dataclasses import dataclass
from pathlib import Path
from typing import Any


@dataclass(frozen=True)
class StoredMessage:
    seq_id: int
    onebot_msg_id: int
    direction: str  # "user" | "bot" | "system"
    sender_uin: int
    receiver_uin: int
    sender_name: str
    segments: list[dict[str, Any]]
    plain_text: str
    reply_to_msg_id: int | None
    client_msg_id: str | None
    created_at: int

    def to_app_dict(self) -> dict[str, Any]:
        return {
            "seq_id": self.seq_id,
            "onebot_msg_id": self.onebot_msg_id,
            "direction": self.direction,
            "sender_uin": str(self.sender_uin),
            "receiver_uin": str(self.receiver_uin),
            "sender_name": self.sender_name,
            "segments": self.segments,
            "plain_text": self.plain_text,
            "reply_to_msg_id": self.reply_to_msg_id,
            "client_msg_id": self.client_msg_id,
            "created_at": self.created_at,
        }


@dataclass(frozen=True)
class StoredMedia:
    media_id: str
    kind: str
    filename: str
    mime_type: str
    file_path: str
    size_bytes: int
    sha256: str
    created_at: int

    def to_meta_dict(self) -> dict[str, Any]:
        return {
            "media_id": self.media_id,
            "kind": self.kind,
            "filename": self.filename,
            "mime_type": self.mime_type,
            "size_bytes": self.size_bytes,
            "sha256": self.sha256,
            "url": f"/api/v1/media/{self.media_id}",
            "created_at": self.created_at,
        }


_EXTRA_MIME_TYPES = {
    ".webp": "image/webp",
    ".wav": "audio/wav",
    ".mp3": "audio/mpeg",
    ".m4a": "audio/mp4",
    ".aac": "audio/aac",
    ".ogg": "audio/ogg",
    ".amr": "audio/amr",
    ".silk": "audio/silk",
}


class GatewayStorage:
    """Thread-safe SQLite store for Yeling Gateway."""

    def __init__(self, data_dir: str | Path) -> None:
        self.data_dir = Path(data_dir)
        self.media_dir = self.data_dir / "media"
        self.data_dir.mkdir(parents=True, exist_ok=True)
        self.media_dir.mkdir(parents=True, exist_ok=True)
        self.db_path = self.data_dir / "yeling_gateway.db"
        self._lock = threading.RLock()
        self._conn = sqlite3.connect(self.db_path, check_same_thread=False)
        self._conn.row_factory = sqlite3.Row
        self._init_schema()

    def _init_schema(self) -> None:
        with self._lock:
            self._conn.execute("PRAGMA journal_mode=WAL;")
            self._conn.execute("PRAGMA synchronous=NORMAL;")
            self._conn.execute(
                """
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
                    created_at INTEGER NOT NULL
                )
                """
            )
            self._conn.execute(
                """
                CREATE INDEX IF NOT EXISTS idx_messages_onebot_id
                ON messages(onebot_msg_id)
                """
            )
            self._conn.execute(
                """
                CREATE TABLE IF NOT EXISTS media (
                    media_id TEXT PRIMARY KEY,
                    kind TEXT NOT NULL,
                    filename TEXT NOT NULL,
                    mime_type TEXT NOT NULL,
                    file_path TEXT NOT NULL,
                    size_bytes INTEGER NOT NULL,
                    sha256 TEXT NOT NULL,
                    created_at INTEGER NOT NULL
                )
                """
            )
            self._conn.execute(
                """
                CREATE TABLE IF NOT EXISTS kv (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL
                )
                """
            )
            self._conn.execute(
                "INSERT OR IGNORE INTO kv(key, value) VALUES('next_onebot_msg_id', '100001')"
            )
            self._conn.execute(
                "INSERT OR IGNORE INTO kv(key, value) VALUES('last_read_seq_id', '0')"
            )
            self._conn.commit()

    def close(self) -> None:
        with self._lock:
            self._conn.close()

    @staticmethod
    def _row_to_message(row: sqlite3.Row) -> StoredMessage:
        return StoredMessage(
            seq_id=int(row["seq_id"]),
            onebot_msg_id=int(row["onebot_msg_id"]),
            direction=str(row["direction"]),
            sender_uin=int(row["sender_uin"]),
            receiver_uin=int(row["receiver_uin"]),
            sender_name=str(row["sender_name"]),
            segments=json.loads(row["segments_json"]),
            plain_text=str(row["plain_text"]),
            reply_to_msg_id=(
                int(row["reply_to_msg_id"])
                if row["reply_to_msg_id"] is not None
                else None
            ),
            client_msg_id=row["client_msg_id"],
            created_at=int(row["created_at"]),
        )

    @staticmethod
    def _row_to_media(row: sqlite3.Row) -> StoredMedia:
        return StoredMedia(
            media_id=str(row["media_id"]),
            kind=str(row["kind"]),
            filename=str(row["filename"]),
            mime_type=str(row["mime_type"]),
            file_path=str(row["file_path"]),
            size_bytes=int(row["size_bytes"]),
            sha256=str(row["sha256"]),
            created_at=int(row["created_at"]),
        )

    def _next_onebot_msg_id_locked(self) -> int:
        row = self._conn.execute(
            "SELECT value FROM kv WHERE key='next_onebot_msg_id'"
        ).fetchone()
        current = int(row["value"]) if row else 100001
        self._conn.execute(
            "UPDATE kv SET value=? WHERE key='next_onebot_msg_id'",
            (str(current + 1),),
        )
        return current

    def save_message(
        self,
        *,
        direction: str,
        sender_uin: int,
        receiver_uin: int,
        sender_name: str,
        segments: list[dict[str, Any]],
        plain_text: str,
        reply_to_msg_id: int | None = None,
        client_msg_id: str | None = None,
        created_at: int | None = None,
    ) -> tuple[StoredMessage, bool]:
        """Persist message idempotently by client_msg_id.

        Returns:
            (StoredMessage, created_now)
        """
        ts = int(created_at if created_at is not None else time.time())
        clean_client_id = client_msg_id.strip() if client_msg_id else None
        if clean_client_id == "":
            clean_client_id = None

        with self._lock:
            if clean_client_id is not None:
                existing = self._conn.execute(
                    "SELECT * FROM messages WHERE client_msg_id=?",
                    (clean_client_id,),
                ).fetchone()
                if existing is not None:
                    return self._row_to_message(existing), False

            onebot_msg_id = self._next_onebot_msg_id_locked()
            cur = self._conn.execute(
                """
                INSERT INTO messages (
                    onebot_msg_id, direction, sender_uin, receiver_uin,
                    sender_name, segments_json, plain_text, reply_to_msg_id,
                    client_msg_id, created_at
                )
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    onebot_msg_id,
                    direction,
                    int(sender_uin),
                    int(receiver_uin),
                    sender_name,
                    json.dumps(segments, ensure_ascii=False),
                    plain_text,
                    reply_to_msg_id,
                    clean_client_id,
                    ts,
                ),
            )
            self._conn.commit()
            row = self._conn.execute(
                "SELECT * FROM messages WHERE seq_id=?", (cur.lastrowid,)
            ).fetchone()
            assert row is not None
            return self._row_to_message(row), True

    def get_message_by_onebot_id(self, onebot_msg_id: int) -> StoredMessage | None:
        with self._lock:
            row = self._conn.execute(
                "SELECT * FROM messages WHERE onebot_msg_id=?",
                (int(onebot_msg_id),),
            ).fetchone()
            return self._row_to_message(row) if row is not None else None

    def get_messages_after(
        self, after_seq: int = 0, limit: int = 100
    ) -> list[StoredMessage]:
        bounded = max(1, min(int(limit), 500))
        with self._lock:
            rows = self._conn.execute(
                "SELECT * FROM messages WHERE seq_id > ? ORDER BY seq_id ASC LIMIT ?",
                (int(after_seq), bounded),
            ).fetchall()
            return [self._row_to_message(r) for r in rows]

    def get_messages_before(
        self, before_seq: int | None = None, limit: int = 50
    ) -> list[StoredMessage]:
        bounded = max(1, min(int(limit), 200))
        with self._lock:
            if before_seq is None or before_seq <= 0:
                rows = self._conn.execute(
                    "SELECT * FROM messages ORDER BY seq_id DESC LIMIT ?",
                    (bounded,),
                ).fetchall()
            else:
                rows = self._conn.execute(
                    "SELECT * FROM messages WHERE seq_id < ? ORDER BY seq_id DESC LIMIT ?",
                    (int(before_seq), bounded),
                ).fetchall()
            items = [self._row_to_message(r) for r in rows]
            items.reverse()
            return items

    def get_latest_seq_id(self) -> int:
        with self._lock:
            row = self._conn.execute(
                "SELECT COALESCE(MAX(seq_id), 0) AS latest FROM messages"
            ).fetchone()
            return int(row["latest"]) if row else 0

    def get_read_seq_id(self) -> int:
        with self._lock:
            row = self._conn.execute(
                "SELECT value FROM kv WHERE key='last_read_seq_id'"
            ).fetchone()
            return int(row["value"]) if row else 0

    def set_read_seq_id(self, seq_id: int) -> int:
        with self._lock:
            current = self.get_read_seq_id()
            target = max(current, int(seq_id))
            self._conn.execute(
                "UPDATE kv SET value=? WHERE key='last_read_seq_id'",
                (str(target),),
            )
            self._conn.commit()
            return target

    def save_media_bytes(
        self,
        *,
        data: bytes,
        kind: str,
        filename: str = "",
        mime_type: str = "",
    ) -> StoredMedia:
        digest = hashlib.sha256(data).hexdigest()
        with self._lock:
            existing = self._conn.execute(
                "SELECT * FROM media WHERE sha256=? AND kind=? LIMIT 1",
                (digest, kind),
            ).fetchone()
            if existing is not None:
                media = self._row_to_media(existing)
                if Path(media.file_path).is_file():
                    return media

            clean_name = Path(filename).name if filename else ""
            suffix_lower = Path(clean_name).suffix.lower() if clean_name else ""
            sniffed_mime = ""
            sniffed_ext = ""
            if data.startswith((b"GIF87a", b"GIF89a")):
                sniffed_mime = "image/gif"
                sniffed_ext = ".gif"
            elif data.startswith(b"RIFF") and b"WEBP" in data[:16]:
                sniffed_mime = "image/webp"
                sniffed_ext = ".webp"
            elif data.startswith(b"\x89PNG\r\n\x1a\n"):
                sniffed_mime = "image/png"
                sniffed_ext = ".png"
            elif data.startswith(b"\xff\xd8\xff"):
                sniffed_mime = "image/jpeg"
                sniffed_ext = ".jpg"

            resolved_mime = (
                sniffed_mime
                or mime_type
                or _EXTRA_MIME_TYPES.get(suffix_lower)
                or (mimetypes.guess_type(clean_name)[0] if clean_name else None)
                or (
                    "image/png"
                    if kind == "image"
                    else "audio/mpeg" if kind == "record" else "application/octet-stream"
                )
            )
            ext = sniffed_ext or Path(clean_name).suffix
            if not ext:
                ext = mimetypes.guess_extension(resolved_mime) or ".bin"
            if not clean_name:
                clean_name = f"{kind}_{digest[:12]}{ext}"
            elif sniffed_ext and suffix_lower != sniffed_ext:
                clean_name = f"{Path(clean_name).stem}{sniffed_ext}"

            media_id = uuid.uuid4().hex
            subdir = self.media_dir / kind
            subdir.mkdir(parents=True, exist_ok=True)
            file_path = subdir / f"{media_id}{ext}"
            file_path.write_bytes(data)

            ts = int(time.time())
            self._conn.execute(
                """
                INSERT INTO media (
                    media_id, kind, filename, mime_type, file_path,
                    size_bytes, sha256, created_at
                )
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    media_id,
                    kind,
                    clean_name,
                    resolved_mime,
                    str(file_path.resolve()),
                    len(data),
                    digest,
                    ts,
                ),
            )
            self._conn.commit()
            row = self._conn.execute(
                "SELECT * FROM media WHERE media_id=?", (media_id,)
            ).fetchone()
            assert row is not None
            return self._row_to_media(row)

    def get_media(self, media_id: str) -> StoredMedia | None:
        with self._lock:
            row = self._conn.execute(
                "SELECT * FROM media WHERE media_id=?", (media_id,)
            ).fetchone()
            return self._row_to_media(row) if row is not None else None

    def set_avatar_media(self, role: str, media_id: str) -> None:
        clean_role = role.strip().lower()
        if clean_role not in {"bot", "user"}:
            raise ValueError(f"Unsupported avatar role: {role!r}")
        key = f"avatar_{clean_role}_media_id"
        with self._lock:
            self._conn.execute(
                "INSERT INTO kv(key, value) VALUES(?, ?) "
                "ON CONFLICT(key) DO UPDATE SET value=excluded.value",
                (key, media_id.strip()),
            )
            self._conn.commit()

    def get_avatar_media(self, role: str) -> StoredMedia | None:
        clean_role = role.strip().lower()
        if clean_role not in {"bot", "user"}:
            return None
        key = f"avatar_{clean_role}_media_id"
        with self._lock:
            row = self._conn.execute(
                "SELECT value FROM kv WHERE key=?", (key,)
            ).fetchone()
            if row is None or not str(row["value"]).strip():
                return None
            media = self.get_media(str(row["value"]).strip())
            if media is None or not Path(media.file_path).is_file():
                return None
            return media

    def _load_custom_sticker_entries(self) -> list[dict[str, Any]]:
        row = self._conn.execute(
            "SELECT value FROM kv WHERE key='custom_stickers'"
        ).fetchone()
        if row is None or not str(row["value"]).strip():
            return []
        try:
            raw = json.loads(str(row["value"]))
        except json.JSONDecodeError:
            return []
        if not isinstance(raw, list):
            return []
        return [item for item in raw if isinstance(item, dict) and item.get("media_id")]

    def _save_custom_sticker_entries(self, entries: list[dict[str, Any]]) -> None:
        self._conn.execute(
            "INSERT INTO kv(key, value) VALUES('custom_stickers', ?) "
            "ON CONFLICT(key) DO UPDATE SET value=excluded.value",
            (json.dumps(entries, ensure_ascii=False),),
        )
        self._conn.commit()

    def list_custom_stickers(self) -> list[dict[str, Any]]:
        with self._lock:
            result: list[dict[str, Any]] = []
            seen: set[str] = set()
            for entry in self._load_custom_sticker_entries():
                media_id = str(entry.get("media_id", "")).strip()
                if not media_id or media_id in seen:
                    continue
                media = self.get_media(media_id)
                if media is None or not Path(media.file_path).is_file():
                    continue
                seen.add(media_id)
                result.append(
                    {
                        "id": media_id,
                        "media_id": media_id,
                        "label": str(entry.get("label") or "").strip(),
                        "filename": media.filename,
                        "mime_type": media.mime_type,
                        "size_bytes": media.size_bytes,
                        "sha256": media.sha256,
                        "url": f"/api/v1/media/{media_id}",
                        "created_at": int(entry.get("created_at") or media.created_at),
                    }
                )
            return result

    def add_custom_sticker(
        self,
        *,
        media: StoredMedia,
        label: str = "",
    ) -> tuple[list[dict[str, Any]], dict[str, Any]]:
        clean_label = str(label or "").strip()[:40]
        now = int(time.time())
        with self._lock:
            entries = [
                e
                for e in self._load_custom_sticker_entries()
                if str(e.get("media_id", "")).strip() != media.media_id
            ]
            entries.insert(
                0,
                {
                    "media_id": media.media_id,
                    "label": clean_label,
                    "created_at": now,
                },
            )
            self._save_custom_sticker_entries(entries)
            items = self.list_custom_stickers()
            added = next(
                (item for item in items if item["media_id"] == media.media_id),
                {
                    "id": media.media_id,
                    "media_id": media.media_id,
                    "label": clean_label,
                    "filename": media.filename,
                    "mime_type": media.mime_type,
                    "size_bytes": media.size_bytes,
                    "sha256": media.sha256,
                    "url": f"/api/v1/media/{media.media_id}",
                    "created_at": now,
                },
            )
            return items, added

    def delete_custom_sticker(self, sticker_id: str) -> tuple[list[dict[str, Any]], bool]:
        target = sticker_id.strip()
        if not target:
            return self.list_custom_stickers(), False
        with self._lock:
            entries = self._load_custom_sticker_entries()
            filtered = [
                e for e in entries if str(e.get("media_id", "")).strip() != target
            ]
            removed = len(filtered) != len(entries)
            if removed:
                self._save_custom_sticker_entries(filtered)
            return self.list_custom_stickers(), removed

    def rename_custom_sticker(
        self, sticker_id: str, label: str
    ) -> tuple[list[dict[str, Any]], dict[str, Any] | None]:
        target = sticker_id.strip()
        clean_label = str(label or "").strip()[:40]
        if not target:
            return self.list_custom_stickers(), None
        with self._lock:
            entries = self._load_custom_sticker_entries()
            updated = False
            for entry in entries:
                if str(entry.get("media_id", "")).strip() == target:
                    entry["label"] = clean_label
                    updated = True
            if not updated:
                return self.list_custom_stickers(), None
            self._save_custom_sticker_entries(entries)
            items = self.list_custom_stickers()
            found = next((item for item in items if item["media_id"] == target), None)
            return items, found

    def get_json_kv(self, key: str, default: Any = None) -> Any:
        with self._lock:
            row = self._conn.execute("SELECT value FROM kv WHERE key=?", (key,)).fetchone()
            if row is None:
                return default
            try:
                return json.loads(str(row["value"]))
            except json.JSONDecodeError:
                return default

    def set_json_kv(self, key: str, value: Any) -> None:
        with self._lock:
            self._conn.execute(
                "INSERT INTO kv(key, value) VALUES(?, ?) "
                "ON CONFLICT(key) DO UPDATE SET value=excluded.value",
                (key, json.dumps(value, ensure_ascii=False)),
            )
            self._conn.commit()
