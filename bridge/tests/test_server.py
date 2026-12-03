"""HTTP and SSE endpoint tests for agy-bridge."""

from __future__ import annotations

import json
from pathlib import Path

from fastapi.testclient import TestClient

from agy_bridge.config import BridgeSettings
from agy_bridge.server import create_app


def _make_client(tmp_path: Path) -> tuple[TestClient, dict[str, str]]:
    project_dir = tmp_path / "my-project"
    project_dir.mkdir()
    (project_dir / ".git").mkdir()

    settings = BridgeSettings(
        token="test-secret-token",
        data_dir=tmp_path / "data",
        workspaces=[tmp_path],
        demo_mode=True,
    )
    app = create_app(settings)
    headers = {"Authorization": "Bearer test-secret-token"}
    return TestClient(app), headers


def test_auth_and_health(tmp_path: Path) -> None:
    client, headers = _make_client(tmp_path)
    with client:
        assert client.get("/healthz").status_code == 200
        assert client.get("/api/health").status_code == 401
        assert client.get("/api/health", headers={"Authorization": "Bearer wrong"}).status_code == 401

        resp = client.get("/api/health", headers=headers)
        assert resp.status_code == 200
        body = resp.json()
        assert body["status"] == "ok"
        assert body["demo_mode"] is True
        assert body["workspaces_count"] >= 2


def test_session_lifecycle_and_sse_streaming(tmp_path: Path) -> None:
    client, headers = _make_client(tmp_path)
    with client:
        ws_resp = client.get("/api/workspaces", headers=headers)
        assert ws_resp.status_code == 200
        workspaces = ws_resp.json()
        assert any(w["name"] == "my-project" and w["is_git_repo"] is True for w in workspaces)

        # Reject workspace outside configured root
        bad_ws = client.post(
            "/api/sessions",
            headers=headers,
            json={"workspace": "/etc"},
        )
        assert bad_ws.status_code == 400

        # Create session
        create_resp = client.post(
            "/api/sessions",
            headers=headers,
            json={"workspace": str(tmp_path / "my-project"), "model": "gemini-4-neon-high"},
        )
        assert create_resp.status_code == 201
        session_id = create_resp.json()["id"]

        # Stream a message via SSE
        events: list[dict] = []
        with client.stream(
            "POST",
            f"/api/sessions/{session_id}/messages/stream",
            headers=headers,
            json={"content": "Build a clean SwiftUI composer"},
        ) as stream_resp:
            assert stream_resp.status_code == 200
            for line in stream_resp.iter_lines():
                if line.startswith("data: "):
                    events.append(json.loads(line[len("data: ") :]))

        event_types = [e["type"] for e in events]
        assert "turn_started" in event_types
        assert "tool_update" in event_types
        assert "text_delta" in event_types
        assert event_types[-1] == "turn_complete"

        # Fetch persisted session detail
        detail_resp = client.get(f"/api/sessions/{session_id}", headers=headers)
        assert detail_resp.status_code == 200
        detail = detail_resp.json()
        assert detail["session"]["title"] == "Build a clean SwiftUI composer"
        assert len(detail["messages"]) == 2
        assert detail["messages"][1]["status"] == "completed"
        assert len(detail["messages"][1]["tool_calls"]) == 1
        assert "Demo Mode Response" in detail["messages"][1]["content"]

        # Delete session
        del_resp = client.delete(f"/api/sessions/{session_id}", headers=headers)
        assert del_resp.status_code == 204
        assert client.get(f"/api/sessions/{session_id}", headers=headers).status_code == 404
