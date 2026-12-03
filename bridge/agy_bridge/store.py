"""SQLite persistence for sessions and messages."""

from __future__ import annotations

import json
import sqlite3
import threading
import uuid
from datetime import datetime, timezone
from pathlib import Path

from .models import MessageRecord, SessionSummary, TokenUsage, ToolCallRecord


def utc_now_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


class SessionStore:
    def __init__(self, db_path: Path) -> None:
        self.db_path = db_path
        self._lock = threading.RLock()
        self._conn = sqlite3.connect(str(db_path), check_same_thread=False)
        self._conn.row_factory = sqlite3.Row
        self._init_schema()

    def _init_schema(self) -> None:
        with self._lock:
            self._conn.execute("PRAGMA journal_mode=WAL;")
            self._conn.execute("PRAGMA foreign_keys=ON;")
            self._conn.executescript(
                """
                CREATE TABLE IF NOT EXISTS sessions (
                    id TEXT PRIMARY KEY,
                    title TEXT NOT NULL,
                    workspace TEXT NOT NULL,
                    model TEXT,
                    effort TEXT,
                    mode TEXT,
                    agy_conversation_id TEXT,
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS messages (
                    id TEXT PRIMARY KEY,
                    session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
                    role TEXT NOT NULL,
                    content TEXT NOT NULL,
                    created_at TEXT NOT NULL,
                    status TEXT NOT NULL,
                    tool_calls_json TEXT NOT NULL DEFAULT '[]',
                    usage_json TEXT,
                    duration_seconds REAL,
                    error_message TEXT
                );

                CREATE INDEX IF NOT EXISTS idx_messages_session_created
                    ON messages(session_id, created_at);
                """
            )
            self._conn.commit()

    def close(self) -> None:
        with self._lock:
            self._conn.close()

    def create_session(
        self,
        workspace: str,
        title: str | None = None,
        model: str | None = None,
        effort: str | None = None,
        mode: str | None = None,
    ) -> SessionSummary:
        now = utc_now_iso()
        session_id = str(uuid.uuid4())
        resolved_title = (title or "").strip() or "New Chat"
        with self._lock:
            self._conn.execute(
                """
                INSERT INTO sessions (
                    id, title, workspace, model, effort, mode, agy_conversation_id, created_at, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, NULL, ?, ?)
                """,
                (session_id, resolved_title, workspace, model, effort, mode, now, now),
            )
            self._conn.commit()
        return SessionSummary(
            id=session_id,
            title=resolved_title,
            workspace=workspace,
            model=model,
            effort=effort,
            mode=mode,
            agy_conversation_id=None,
            created_at=now,
            updated_at=now,
            message_count=0,
            is_running=False,
        )

    def list_sessions(self, running_ids: set[str] | None = None) -> list[SessionSummary]:
        running = running_ids or set()
        with self._lock:
            rows = self._conn.execute(
                """
                SELECT s.*, COUNT(m.id) AS message_count
                FROM sessions s
                LEFT JOIN messages m ON m.session_id = s.id
                GROUP BY s.id
                ORDER BY s.updated_at DESC
                """
            ).fetchall()
        return [self._row_to_session(row, is_running=(row["id"] in running)) for row in rows]

    def get_session(self, session_id: str, is_running: bool = False) -> SessionSummary | None:
        with self._lock:
            row = self._conn.execute(
                """
                SELECT s.*, COUNT(m.id) AS message_count
                FROM sessions s
                LEFT JOIN messages m ON m.session_id = s.id
                WHERE s.id = ?
                GROUP BY s.id
                """,
                (session_id,),
            ).fetchone()
        if row is None:
            return None
        return self._row_to_session(row, is_running=is_running)

    def update_session(
        self,
        session_id: str,
        *,
        title: str | None = None,
        model: str | None = None,
        effort: str | None = None,
        mode: str | None = None,
        agy_conversation_id: str | None = None,
        clear_model: bool = False,
        clear_effort: bool = False,
        clear_mode: bool = False,
    ) -> SessionSummary | None:
        existing = self.get_session(session_id)
        if existing is None:
            return None
        new_title = title.strip() if title is not None and title.strip() else existing.title
        new_model = (
            None
            if clear_model or model == ""
            else (model if model is not None else existing.model)
        )
        new_effort = (
            None
            if clear_effort or effort == ""
            else (effort if effort is not None else existing.effort)
        )
        new_mode = (
            None
            if clear_mode or mode == ""
            else (mode if mode is not None else existing.mode)
        )
        new_conv_id = agy_conversation_id if agy_conversation_id is not None else existing.agy_conversation_id
        now = utc_now_iso()
        with self._lock:
            self._conn.execute(
                """
                UPDATE sessions
                SET title = ?, model = ?, effort = ?, mode = ?, agy_conversation_id = ?, updated_at = ?
                WHERE id = ?
                """,
                (new_title, new_model, new_effort, new_mode, new_conv_id, now, session_id),
            )
            self._conn.commit()
        return self.get_session(session_id)

    def delete_session(self, session_id: str) -> bool:
        with self._lock:
            cur = self._conn.execute("DELETE FROM sessions WHERE id = ?", (session_id,))
            self._conn.commit()
            return cur.rowcount > 0

    def add_message(
        self,
        session_id: str,
        role: str,
        content: str,
        status: str = "completed",
    ) -> MessageRecord:
        msg_id = str(uuid.uuid4())
        now = utc_now_iso()
        with self._lock:
            self._conn.execute(
                """
                INSERT INTO messages (
                    id, session_id, role, content, created_at, status, tool_calls_json
                ) VALUES (?, ?, ?, ?, ?, ?, '[]')
                """,
                (msg_id, session_id, role, content, now, status),
            )
            self._conn.execute(
                "UPDATE sessions SET updated_at = ? WHERE id = ?",
                (now, session_id),
            )
            self._conn.commit()
        return MessageRecord(
            id=msg_id,
            session_id=session_id,
            role=role,  # type: ignore[arg-type]
            content=content,
            created_at=now,
            status=status,  # type: ignore[arg-type]
            tool_calls=[],
        )

    def update_message(self, message: MessageRecord) -> None:
        now = utc_now_iso()
        tool_calls_json = json.dumps([tc.model_dump() for tc in message.tool_calls])
        usage_json = json.dumps(message.usage.model_dump()) if message.usage else None
        with self._lock:
            self._conn.execute(
                """
                UPDATE messages
                SET content = ?, status = ?, tool_calls_json = ?, usage_json = ?,
                    duration_seconds = ?, error_message = ?
                WHERE id = ?
                """,
                (
                    message.content,
                    message.status,
                    tool_calls_json,
                    usage_json,
                    message.duration_seconds,
                    message.error_message,
                    message.id,
                ),
            )
            self._conn.execute(
                "UPDATE sessions SET updated_at = ? WHERE id = ?",
                (now, message.session_id),
            )
            self._conn.commit()

    def list_messages(self, session_id: str) -> list[MessageRecord]:
        with self._lock:
            rows = self._conn.execute(
                """
                SELECT * FROM messages
                WHERE session_id = ?
                ORDER BY rowid ASC
                """,
                (session_id,),
            ).fetchall()
        return [self._row_to_message(row) for row in rows]

    @staticmethod
    def _row_to_session(row: sqlite3.Row, is_running: bool) -> SessionSummary:
        return SessionSummary(
            id=row["id"],
            title=row["title"],
            workspace=row["workspace"],
            model=row["model"],
            effort=row["effort"],
            mode=row["mode"],
            agy_conversation_id=row["agy_conversation_id"],
            created_at=row["created_at"],
            updated_at=row["updated_at"],
            message_count=int(row["message_count"]),
            is_running=is_running,
        )

    @staticmethod
    def _row_to_message(row: sqlite3.Row) -> MessageRecord:
        raw_tools = json.loads(row["tool_calls_json"] or "[]")
        tools = [ToolCallRecord.model_validate(item) for item in raw_tools]
        usage = TokenUsage.model_validate(json.loads(row["usage_json"])) if row["usage_json"] else None
        return MessageRecord(
            id=row["id"],
            session_id=row["session_id"],
            role=row["role"],
            content=row["content"],
            created_at=row["created_at"],
            status=row["status"],
            tool_calls=tools,
            usage=usage,
            duration_seconds=row["duration_seconds"],
            error_message=row["error_message"],
        )
