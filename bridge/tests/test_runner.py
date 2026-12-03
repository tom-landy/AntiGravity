"""Tests for AgentManager with both demo mode and a mock `agy` CLI script."""

from __future__ import annotations

import asyncio
import json
import os
import stat
import sys
from pathlib import Path

import pytest

from agy_bridge.config import BridgeSettings
from agy_bridge.runner import AgentManager
from agy_bridge.store import SessionStore


def _write_fake_agy(path: Path) -> Path:
    script = f"""#!{sys.executable}
import json
import sys
import time

args = sys.argv[1:]
if "--version" in args:
    print("agy 1.5.17 (mock)")
    sys.exit(0)

if args and args[0] == "models":
    print("gemini-4-neon-high     Gemini 4 Neon (High)")
    print("gemini-3.8-flash-medium Gemini 3.8 Flash (Medium)")
    sys.exit(0)

if "-p" in args:
    idx = args.index("-p")
    prompt = args[idx + 1] if idx + 1 < len(args) else ""
    print(f"CLI command output for: {{prompt}}")
    sys.exit(0)

conv_id = "conv-mock-1234"
if "--conversation" in args:
    conv_id = args[args.index("--conversation") + 1]

print(json.dumps({{
    "event": "init",
    "conversation_id": conv_id,
    "init": {{"cwd": ".", "tools": ["run_command"], "permission_mode": "auto"}}
}}), flush=True)

turn = 0
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    prompt = msg["message"]["content"]
    turn += 1

    if prompt == "SLOW":
        time.sleep(10)

    print(json.dumps({{
        "event": "step_update",
        "step_update": {{
            "conversation_id": conv_id,
            "step_index": turn * 10 + 1,
            "state": "ACTIVE",
            "step_type": "tool",
            "tool_name": "run_command",
            "tool_info": {{"name": "run_command", "parameters": {{"CommandLine": "echo hi"}}}}
        }}
    }}), flush=True)

    print(json.dumps({{
        "event": "step_update",
        "step_update": {{
            "conversation_id": conv_id,
            "step_index": turn * 10 + 1,
            "state": "DONE",
            "step_type": "tool",
            "tool_name": "run_command",
            "duration_seconds": 0.12,
            "tool_info": {{
                "name": "run_command",
                "parameters": {{"CommandLine": "echo hi"}},
                "output": "hi\\n"
            }}
        }}
    }}), flush=True)

    reply = f"Turn {{turn}}: {{prompt}}"
    for part in [reply[:8], reply[8:]]:
        print(json.dumps({{
            "event": "step_update",
            "step_update": {{
                "conversation_id": conv_id,
                "step_index": turn * 10 + 2,
                "state": "ACTIVE",
                "step_type": "agent_response",
                "text_delta": part
            }}
        }}), flush=True)

    print(json.dumps({{
        "event": "result",
        "result": {{
            "conversation_id": conv_id,
            "status": "SUCCESS",
            "response": reply,
            "duration_seconds": 0.25,
            "num_turns": turn,
            "usage": {{
                "input_tokens": 100 * turn,
                "output_tokens": 20 * turn,
                "thinking_tokens": 10 * turn,
                "cache_read_tokens": 50 * turn,
                "total_tokens": 120 * turn
            }}
        }}
    }}), flush=True)
"""
    path.write_text(script, encoding="utf-8")
    os.chmod(path, stat.S_IRWXU)
    return path


@pytest.mark.asyncio
async def test_mock_agy_multi_turn_stream_and_slash_command(tmp_path: Path) -> None:
    fake_agy = _write_fake_agy(tmp_path / "fake-agy")
    settings = BridgeSettings(
        data_dir=tmp_path / "data",
        workspaces=[tmp_path],
        agy_bin=str(fake_agy),
        demo_mode=False,
    )
    store = SessionStore(settings.db_path)
    manager = AgentManager(settings, store)

    try:
        ok, version = await manager.probe_agy()
        assert ok is True
        assert "1.5.17" in (version or "")

        models = await manager.list_models()
        assert [m.slug for m in models] == ["gemini-4-neon-high", "gemini-3.8-flash-medium"]

        session = store.create_session(workspace=str(tmp_path))
        queue = manager.subscribe(session.id)

        _, assistant_1 = await manager.start_turn(session.id, "hello world")
        events_1 = []
        while True:
            ev = await asyncio.wait_for(queue.get(), timeout=5.0)
            events_1.append(ev)
            if ev["type"] == "turn_complete":
                break

        assert any(e["type"] == "tool_update" and e["tool"]["state"] == "DONE" for e in events_1)
        final_msg_1 = events_1[-1]["message"]
        assert final_msg_1["id"] == assistant_1.id
        assert final_msg_1["content"] == "Turn 1: hello world"
        assert final_msg_1["status"] == "completed"
        assert final_msg_1["usage"]["total_tokens"] == 120

        # Auto-title and agy_conversation_id should be persisted
        refreshed = store.get_session(session.id)
        assert refreshed is not None
        assert refreshed.title == "hello world"
        assert refreshed.agy_conversation_id == "conv-mock-1234"

        # Second turn reuses warm process (Turn 2)
        await manager.start_turn(session.id, "second question")
        while True:
            ev = await asyncio.wait_for(queue.get(), timeout=5.0)
            if ev["type"] == "turn_complete":
                assert ev["message"]["content"] == "Turn 2: second question"
                break

        # CLI-only slash command runs via standalone `agy -p`
        await manager.start_turn(session.id, "/usage")
        while True:
            ev = await asyncio.wait_for(queue.get(), timeout=5.0)
            if ev["type"] == "turn_complete":
                assert ev["message"]["content"] == "CLI command output for: /usage"
                break
    finally:
        await manager.shutdown()
        store.close()


@pytest.mark.asyncio
async def test_cancel_running_turn(tmp_path: Path) -> None:
    fake_agy = _write_fake_agy(tmp_path / "fake-agy")
    settings = BridgeSettings(
        data_dir=tmp_path / "data",
        workspaces=[tmp_path],
        agy_bin=str(fake_agy),
        demo_mode=False,
    )
    store = SessionStore(settings.db_path)
    manager = AgentManager(settings, store)

    try:
        session = store.create_session(workspace=str(tmp_path))
        queue = manager.subscribe(session.id)

        await manager.start_turn(session.id, "SLOW")
        await asyncio.sleep(0.15)
        assert manager.is_running(session.id) is True

        canceled = await manager.cancel_turn(session.id)
        assert canceled is True
        assert manager.is_running(session.id) is False

        messages = store.list_messages(session.id)
        assert messages[-1].status == "canceled"
        manager.unsubscribe(session.id, queue)
    finally:
        await manager.shutdown()
        store.close()
