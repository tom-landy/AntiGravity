"""Manages persistent `agy` CLI stream-json processes and demo simulation."""

from __future__ import annotations

import asyncio
import json
import logging
import os
import shutil
import signal
import time
from collections import defaultdict
from dataclasses import dataclass, field
from typing import Any

from .config import BridgeSettings
from .models import MessageRecord, ModelInfo, SessionSummary, TokenUsage, ToolCallRecord
from .store import SessionStore

logger = logging.getLogger(__name__)

# Per Antigravity CLI headless docs, CLI-local slash commands must run via standalone `agy -p`
# rather than being written into `--input-format stream-json`.
CLI_ONLY_SLASH_COMMANDS = {
    "/model",
    "/usage",
    "/credits",
    "/diff",
    "/context",
    "/changelog",
    "/agents",
    "/permissions",
}

DEFAULT_DEMO_MODELS = [
    ModelInfo(slug="gemini-4-neon-high", label="Gemini 4 Neon (High)"),
    ModelInfo(slug="gemini-4-neon-medium", label="Gemini 4 Neon (Medium)"),
    ModelInfo(slug="gemini-4-carbon-high", label="Gemini 4 Carbon (High)"),
    ModelInfo(slug="gemini-4-hydrogen-medium", label="Gemini 4 Hydrogen (Medium)"),
    ModelInfo(slug="gemini-3.8-flash-medium", label="Gemini 3.8 Flash (Medium)"),
]


def derive_session_title(prompt: str) -> str:
    first_line = next((line.strip() for line in prompt.splitlines() if line.strip()), "")
    if not first_line:
        return "New Chat"
    if len(first_line) <= 52:
        return first_line
    return first_line[:49].rstrip() + "..."


@dataclass
class ActiveProcess:
    process: asyncio.subprocess.Process
    workspace: str
    model: str | None
    effort: str | None
    mode: str | None
    stderr_lines: list[str] = field(default_factory=list)
    stderr_task: asyncio.Task[None] | None = None

    def matches(self, session: SessionSummary) -> bool:
        return (
            self.process.returncode is None
            and self.workspace == session.workspace
            and self.model == session.model
            and self.effort == session.effort
            and self.mode == session.mode
        )


class AgentManager:
    """Coordinates active `agy` turns, persistent processes, and SSE fan-out."""

    def __init__(self, settings: BridgeSettings, store: SessionStore) -> None:
        self.settings = settings
        self.store = store
        self._processes: dict[str, ActiveProcess] = {}
        self._turn_tasks: dict[str, asyncio.Task[None]] = {}
        self._session_locks: dict[str, asyncio.Lock] = defaultdict(asyncio.Lock)
        self._subscribers: dict[str, set[asyncio.Queue[dict[str, Any]]]] = defaultdict(set)

    @property
    def running_session_ids(self) -> set[str]:
        return {sid for sid, task in self._turn_tasks.items() if not task.done()}

    def is_running(self, session_id: str) -> bool:
        task = self._turn_tasks.get(session_id)
        return task is not None and not task.done()

    def subscribe(self, session_id: str) -> asyncio.Queue[dict[str, Any]]:
        queue: asyncio.Queue[dict[str, Any]] = asyncio.Queue(maxsize=500)
        self._subscribers[session_id].add(queue)
        return queue

    def unsubscribe(self, session_id: str, queue: asyncio.Queue[dict[str, Any]]) -> None:
        subs = self._subscribers.get(session_id)
        if subs:
            subs.discard(queue)
            if not subs:
                self._subscribers.pop(session_id, None)

    def _publish(self, session_id: str, event: dict[str, Any]) -> None:
        for queue in list(self._subscribers.get(session_id, ())):
            try:
                queue.put_nowait(event)
            except asyncio.QueueFull:
                logger.warning("Dropping SSE event for slow subscriber on session %s", session_id)

    async def probe_agy(self) -> tuple[bool, str | None]:
        """Check whether the `agy` binary is installed and return its version string."""
        if self.settings.demo_mode:
            return False, "demo-mode"
        binary = shutil.which(self.settings.agy_bin)
        if not binary:
            return False, None
        try:
            proc = await asyncio.create_subprocess_exec(
                binary,
                "--version",
                stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.PIPE,
            )
            stdout, stderr = await asyncio.wait_for(proc.communicate(), timeout=5.0)
            text = (stdout or stderr).decode("utf-8", errors="replace").strip()
            first_line = text.splitlines()[0].strip() if text else None
            return proc.returncode == 0, first_line
        except Exception as exc:
            logger.debug("Failed to probe agy binary: %s", exc)
            return False, None

    async def list_models(self) -> list[ModelInfo]:
        """Return available models from `agy models`, falling back to known defaults."""
        if self.settings.demo_mode:
            return list(DEFAULT_DEMO_MODELS)
        binary = shutil.which(self.settings.agy_bin)
        if not binary:
            return list(DEFAULT_DEMO_MODELS)
        try:
            proc = await asyncio.create_subprocess_exec(
                binary,
                "models",
                stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.PIPE,
            )
            stdout, _ = await asyncio.wait_for(proc.communicate(), timeout=10.0)
            if proc.returncode != 0:
                return list(DEFAULT_DEMO_MODELS)
            models: list[ModelInfo] = []
            for raw_line in stdout.decode("utf-8", errors="replace").splitlines():
                line = raw_line.strip()
                if not line or line.startswith("#") or line.lower().startswith("available"):
                    continue
                parts = line.split(None, 1)
                if len(parts) == 2 and "-" in parts[0]:
                    models.append(ModelInfo(slug=parts[0].strip(), label=parts[1].strip()))
            return models or list(DEFAULT_DEMO_MODELS)
        except Exception as exc:
            logger.debug("Failed to list models via agy: %s", exc)
            return list(DEFAULT_DEMO_MODELS)

    async def start_turn(
        self,
        session_id: str,
        prompt: str,
        *,
        model: str | None = None,
        effort: str | None = None,
    ) -> tuple[MessageRecord, MessageRecord]:
        """Persist user + placeholder assistant messages and launch background turn execution."""
        session = self.store.get_session(session_id, is_running=self.is_running(session_id))
        if session is None:
            raise KeyError(f"Session not found: {session_id}")

        if self.is_running(session_id):
            raise RuntimeError("A turn is already running in this session.")

        # Apply optional per-turn model/effort updates to the session
        updates: dict[str, Any] = {}
        if model is not None and model != session.model:
            updates["model"] = model
        if effort is not None and effort != session.effort:
            updates["effort"] = effort
        if session.title == "New Chat":
            updates["title"] = derive_session_title(prompt)
        if updates:
            updated = self.store.update_session(session_id, **updates)
            if updated is not None:
                session = updated

        user_msg = self.store.add_message(session_id, role="user", content=prompt, status="completed")
        assistant_msg = self.store.add_message(
            session_id, role="assistant", content="", status="streaming"
        )

        self._publish(
            session_id,
            {
                "type": "turn_started",
                "session_id": session_id,
                "user_message": user_msg.model_dump(),
                "assistant_message": assistant_msg.model_dump(),
            },
        )

        task = asyncio.create_task(
            self._run_turn_guarded(session, prompt, assistant_msg),
            name=f"agy-turn-{session_id[:8]}",
        )
        self._turn_tasks[session_id] = task
        return user_msg, assistant_msg

    async def cancel_turn(self, session_id: str) -> bool:
        """Cancel an in-flight turn and terminate its underlying process if needed."""
        task = self._turn_tasks.get(session_id)
        if task is None or task.done():
            return False

        task.cancel()
        active = self._processes.pop(session_id, None)
        if active is not None:
            await self._stop_process(active)

        try:
            await task
        except asyncio.CancelledError:
            pass
        return True

    async def close_session_process(self, session_id: str) -> None:
        await self.cancel_turn(session_id)
        active = self._processes.pop(session_id, None)
        if active is not None:
            await self._stop_process(active)

    async def shutdown(self) -> None:
        for sid in list(self._turn_tasks.keys()):
            await self.cancel_turn(sid)
        for sid in list(self._processes.keys()):
            active = self._processes.pop(sid, None)
            if active is not None:
                await self._stop_process(active)

    async def _run_turn_guarded(
        self,
        session: SessionSummary,
        prompt: str,
        assistant_msg: MessageRecord,
    ) -> None:
        started_at = time.monotonic()
        try:
            async with self._session_locks[session.id]:
                if self.settings.demo_mode:
                    await self._run_demo_turn(session, prompt, assistant_msg)
                elif self._is_cli_only_slash_command(prompt):
                    await self._run_cli_slash_command(session, prompt, assistant_msg)
                else:
                    await self._run_agy_stream_turn(session, prompt, assistant_msg)
        except asyncio.CancelledError:
            assistant_msg.status = "canceled"
            assistant_msg.duration_seconds = round(time.monotonic() - started_at, 2)
            self.store.update_message(assistant_msg)
            self._publish(
                session.id,
                {
                    "type": "turn_complete",
                    "session_id": session.id,
                    "message": assistant_msg.model_dump(),
                },
            )
            raise
        except Exception as exc:
            logger.exception("Turn failed for session %s", session.id)
            assistant_msg.status = "error"
            assistant_msg.error_message = str(exc)
            assistant_msg.duration_seconds = round(time.monotonic() - started_at, 2)
            self.store.update_message(assistant_msg)
            self._publish(
                session.id,
                {
                    "type": "error",
                    "session_id": session.id,
                    "message_id": assistant_msg.id,
                    "error": str(exc),
                },
            )
            self._publish(
                session.id,
                {
                    "type": "turn_complete",
                    "session_id": session.id,
                    "message": assistant_msg.model_dump(),
                },
            )
        finally:
            current = self._turn_tasks.get(session.id)
            if current is asyncio.current_task():
                self._turn_tasks.pop(session.id, None)

    @staticmethod
    def _is_cli_only_slash_command(prompt: str) -> bool:
        stripped = prompt.strip()
        if not stripped.startswith("/"):
            return False
        cmd = stripped.split(None, 1)[0].lower()
        return cmd in CLI_ONLY_SLASH_COMMANDS

    async def _run_cli_slash_command(
        self,
        session: SessionSummary,
        prompt: str,
        assistant_msg: MessageRecord,
    ) -> None:
        """Run CLI-local slash commands like /usage or /diff via standalone `agy -p`."""
        started_at = time.monotonic()
        cmd = [self.settings.agy_bin, "-p", prompt.strip()]
        if session.agy_conversation_id:
            cmd.extend(["--conversation", session.agy_conversation_id])
        proc = await asyncio.create_subprocess_exec(
            *cmd,
            cwd=session.workspace,
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.PIPE,
        )
        stdout, stderr = await proc.communicate()
        output = stdout.decode("utf-8", errors="replace").strip()
        err_text = stderr.decode("utf-8", errors="replace").strip()

        if proc.returncode != 0 and not output:
            raise RuntimeError(err_text or f"agy exited with code {proc.returncode}")

        assistant_msg.content = output or err_text or "(no output)"
        assistant_msg.status = "completed"
        assistant_msg.duration_seconds = round(time.monotonic() - started_at, 2)
        self.store.update_message(assistant_msg)
        self._publish(
            session.id,
            {
                "type": "text_delta",
                "session_id": session.id,
                "message_id": assistant_msg.id,
                "delta": assistant_msg.content,
            },
        )
        self._publish(
            session.id,
            {
                "type": "turn_complete",
                "session_id": session.id,
                "message": assistant_msg.model_dump(),
            },
        )

    async def _ensure_process(self, session: SessionSummary) -> ActiveProcess:
        existing = self._processes.get(session.id)
        if existing is not None and existing.matches(session):
            return existing
        if existing is not None:
            self._processes.pop(session.id, None)
            await self._stop_process(existing)

        cmd = [
            self.settings.agy_bin,
            "--input-format",
            "stream-json",
            "--output-format",
            "stream-json",
        ]
        if session.agy_conversation_id:
            cmd.extend(["--conversation", session.agy_conversation_id])
        if session.model:
            cmd.extend(["--model", session.model])
        if session.effort:
            cmd.extend(["--effort", session.effort])
        effective_mode = session.mode or self.settings.default_mode
        if effective_mode:
            cmd.extend(["--mode", effective_mode])
        if self.settings.sandbox:
            cmd.append("--sandbox")

        logger.info("Spawning agy process in %s: %s", session.workspace, " ".join(cmd))
        try:
            proc = await asyncio.create_subprocess_exec(
                *cmd,
                cwd=session.workspace,
                stdin=asyncio.subprocess.PIPE,
                stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.PIPE,
                limit=8 * 1024 * 1024,  # 8 MiB line buffer for large tool outputs
            )
        except FileNotFoundError as exc:
            raise RuntimeError(
                f"Antigravity CLI (`{self.settings.agy_bin}`) not found on PATH. "
                "Install it or start agy-bridge with --demo to test the UI."
            ) from exc

        active = ActiveProcess(
            process=proc,
            workspace=session.workspace,
            model=session.model,
            effort=session.effort,
            mode=session.mode,
        )
        active.stderr_task = asyncio.create_task(self._drain_stderr(active))
        self._processes[session.id] = active
        return active

    @staticmethod
    async def _drain_stderr(active: ActiveProcess) -> None:
        assert active.process.stderr is not None
        try:
            while True:
                raw = await active.process.stderr.readline()
                if not raw:
                    break
                line = raw.decode("utf-8", errors="replace").rstrip()
                if line:
                    active.stderr_lines.append(line)
                    if len(active.stderr_lines) > 50:
                        del active.stderr_lines[:-50]
                    logger.debug("[agy stderr] %s", line)
        except asyncio.CancelledError:
            pass

    @staticmethod
    async def _stop_process(active: ActiveProcess) -> None:
        proc = active.process
        if proc.returncode is None:
            try:
                if proc.stdin and not proc.stdin.is_closing():
                    proc.stdin.close()
            except Exception:
                pass
            try:
                proc.send_signal(signal.SIGINT)
                await asyncio.wait_for(proc.wait(), timeout=2.5)
            except (ProcessLookupError, asyncio.TimeoutError):
                try:
                    proc.terminate()
                    await asyncio.wait_for(proc.wait(), timeout=2.0)
                except (ProcessLookupError, asyncio.TimeoutError):
                    try:
                        proc.kill()
                        await proc.wait()
                    except ProcessLookupError:
                        pass
        if active.stderr_task and not active.stderr_task.done():
            active.stderr_task.cancel()
            try:
                await active.stderr_task
            except asyncio.CancelledError:
                pass

    async def _run_agy_stream_turn(
        self,
        session: SessionSummary,
        prompt: str,
        assistant_msg: MessageRecord,
    ) -> None:
        started_at = time.monotonic()
        active = await self._ensure_process(session)
        proc = active.process
        assert proc.stdin is not None
        assert proc.stdout is not None

        payload = {"event": "user", "message": {"content": prompt}}
        proc.stdin.write((json.dumps(payload) + "\n").encode("utf-8"))
        await proc.stdin.drain()

        tools_by_step: dict[int, ToolCallRecord] = {}
        got_result = False
        last_persist = time.monotonic()

        while True:
            raw_line = await proc.stdout.readline()
            if not raw_line:
                break
            line = raw_line.decode("utf-8", errors="replace").strip()
            if not line:
                continue
            try:
                event = json.loads(line)
            except json.JSONDecodeError:
                logger.warning("Ignoring non-JSON line from agy stdout: %s", line[:200])
                continue

            event_type = event.get("event")

            if event_type == "init":
                conv_id = event.get("conversation_id")
                if conv_id and conv_id != session.agy_conversation_id:
                    self.store.update_session(session.id, agy_conversation_id=conv_id)
                    session.agy_conversation_id = conv_id
                self._publish(
                    session.id,
                    {
                        "type": "init",
                        "session_id": session.id,
                        "message_id": assistant_msg.id,
                        "agy_conversation_id": conv_id,
                        "init": event.get("init") or {},
                    },
                )

            elif event_type == "step_update":
                step = event.get("step_update") or {}
                conv_id = step.get("conversation_id")
                if conv_id and not session.agy_conversation_id:
                    self.store.update_session(session.id, agy_conversation_id=conv_id)
                    session.agy_conversation_id = conv_id

                step_type = step.get("step_type", "")
                step_index = int(step.get("step_index", 0))
                state = step.get("state", "ACTIVE")

                if step_type == "agent_response":
                    delta = step.get("text_delta") or ""
                    if delta:
                        assistant_msg.content += delta
                        self._publish(
                            session.id,
                            {
                                "type": "text_delta",
                                "session_id": session.id,
                                "message_id": assistant_msg.id,
                                "delta": delta,
                            },
                        )

                elif step_type == "tool" or step.get("tool_info") or step.get("subagent_info"):
                    tool_record = self._parse_tool_step(step_index, state, step, tools_by_step)
                    tools_by_step[step_index] = tool_record
                    assistant_msg.tool_calls = [
                        tools_by_step[idx] for idx in sorted(tools_by_step.keys())
                    ]
                    self._publish(
                        session.id,
                        {
                            "type": "tool_update",
                            "session_id": session.id,
                            "message_id": assistant_msg.id,
                            "tool": tool_record.model_dump(),
                        },
                    )

                # Periodically checkpoint streaming progress to SQLite for mobile reconnects
                now = time.monotonic()
                if now - last_persist >= 0.75:
                    self.store.update_message(assistant_msg)
                    last_persist = now

            elif event_type == "result":
                got_result = True
                res = event.get("result") or {}
                conv_id = res.get("conversation_id")
                if conv_id and conv_id != session.agy_conversation_id:
                    self.store.update_session(session.id, agy_conversation_id=conv_id)
                    session.agy_conversation_id = conv_id

                status = (res.get("status") or "SUCCESS").upper()
                final_response = res.get("response") or ""
                if final_response and not assistant_msg.content.strip():
                    assistant_msg.content = final_response
                    self._publish(
                        session.id,
                        {
                            "type": "text_delta",
                            "session_id": session.id,
                            "message_id": assistant_msg.id,
                            "delta": final_response,
                        },
                    )

                usage_raw = res.get("usage")
                if isinstance(usage_raw, dict):
                    assistant_msg.usage = TokenUsage(
                        input_tokens=int(usage_raw.get("input_tokens", 0)),
                        output_tokens=int(usage_raw.get("output_tokens", 0)),
                        thinking_tokens=int(usage_raw.get("thinking_tokens", 0)),
                        cache_read_tokens=int(usage_raw.get("cache_read_tokens", 0)),
                        total_tokens=int(usage_raw.get("total_tokens", 0)),
                    )

                assistant_msg.duration_seconds = round(time.monotonic() - started_at, 2)

                if status == "SUCCESS":
                    assistant_msg.status = "completed"
                elif status in {"CANCELED", "INTERRUPTED"}:
                    assistant_msg.status = "canceled"
                else:
                    assistant_msg.status = "error"
                    assistant_msg.error_message = res.get("error") or f"agy returned status {status}"
                    # Process may have exited after an error; drop cached process
                    self._processes.pop(session.id, None)

                self.store.update_message(assistant_msg)
                self._publish(
                    session.id,
                    {
                        "type": "turn_complete",
                        "session_id": session.id,
                        "message": assistant_msg.model_dump(),
                    },
                )
                break

        if not got_result:
            self._processes.pop(session.id, None)
            rc = await proc.wait()
            stderr_tail = "\n".join(active.stderr_lines[-8:]).strip()
            raise RuntimeError(
                stderr_tail
                or f"agy stream ended unexpectedly (exit code {rc}). Check `agy` sign-in status."
            )

    @staticmethod
    def _parse_tool_step(
        step_index: int,
        state: str,
        step: dict[str, Any],
        existing: dict[int, ToolCallRecord],
    ) -> ToolCallRecord:
        tool_info = step.get("tool_info") or {}
        subagent_info = step.get("subagent_info")
        prev = existing.get(step_index)

        name = (
            tool_info.get("name")
            or step.get("tool_name")
            or ("subagent" if subagent_info else None)
            or (prev.name if prev else "tool")
        )

        params = tool_info.get("parameters")
        if params is not None:
            params_json = json.dumps(params, indent=2, ensure_ascii=False)
        elif subagent_info is not None:
            params_json = json.dumps(subagent_info, indent=2, ensure_ascii=False)
        else:
            params_json = prev.parameters_json if prev else "{}"

        output = tool_info.get("output")
        if output is None and prev is not None:
            output = prev.output
        if isinstance(output, str) and len(output) > 16000:
            output = output[:16000] + "\n… [truncated]"

        error_obj = tool_info.get("error")
        error_msg = prev.error_message if prev else None
        normalized_state: str = "DONE" if state.upper() == "DONE" else "ACTIVE"
        if isinstance(error_obj, dict):
            error_msg = error_obj.get("message") or json.dumps(error_obj)
            normalized_state = "ERROR"
        elif isinstance(error_obj, str) and error_obj:
            error_msg = error_obj
            normalized_state = "ERROR"

        duration = step.get("duration_seconds")
        if duration is None and prev is not None:
            duration = prev.duration_seconds

        return ToolCallRecord(
            id=f"step-{step_index}",
            step_index=step_index,
            name=str(name),
            state=normalized_state,  # type: ignore[arg-type]
            parameters_json=params_json,
            output=output if isinstance(output, str) else (json.dumps(output) if output is not None else None),
            error_message=error_msg,
            duration_seconds=float(duration) if duration is not None else None,
        )

    async def _run_demo_turn(
        self,
        session: SessionSummary,
        prompt: str,
        assistant_msg: MessageRecord,
    ) -> None:
        """Simulated multi-step Antigravity turn for testing the iOS app without `agy`."""
        started_at = time.monotonic()
        self._publish(
            session.id,
            {
                "type": "init",
                "session_id": session.id,
                "message_id": assistant_msg.id,
                "agy_conversation_id": session.agy_conversation_id or f"demo-{session.id[:8]}",
                "init": {"cwd": session.workspace, "demo_mode": True},
            },
        )
        if not session.agy_conversation_id:
            self.store.update_session(session.id, agy_conversation_id=f"demo-{session.id[:8]}")

        tool = ToolCallRecord(
            id="step-1",
            step_index=1,
            name="run_command",
            state="ACTIVE",
            parameters_json=json.dumps({"CommandLine": "git status --short", "Cwd": session.workspace}, indent=2),
        )
        assistant_msg.tool_calls = [tool]
        self._publish(
            session.id,
            {"type": "tool_update", "session_id": session.id, "message_id": assistant_msg.id, "tool": tool.model_dump()},
        )
        await asyncio.sleep(0.35)

        tool.state = "DONE"
        tool.output = "M README.md\n?? ios/AntigravityMobile/\n"
        tool.duration_seconds = 0.35
        assistant_msg.tool_calls = [tool]
        self.store.update_message(assistant_msg)
        self._publish(
            session.id,
            {"type": "tool_update", "session_id": session.id, "message_id": assistant_msg.id, "tool": tool.model_dump()},
        )

        reply = (
            f"**Demo Mode Response** (workspace: `{os.path.basename(session.workspace) or session.workspace}`)\n\n"
            f"You asked:\n> {prompt.strip()}\n\n"
            "Everything is streaming smoothly over SSE from `agy-bridge`. "
            "Here is a sample fenced code block to test copy & syntax rendering on iOS:\n\n"
            "```swift\n"
            "struct PromptComposer: View {\n"
            "    @Binding var text: String\n"
            "    var body: some View {\n"
            "        TextField(\"Ask Antigravity...\", text: $text, axis: .vertical)\n"
            "    }\n"
            "}\n"
            "```\n\n"
            "Start the bridge without `--demo` on your Mac to connect directly to `agy`."
        )

        for chunk_start in range(0, len(reply), 24):
            chunk = reply[chunk_start : chunk_start + 24]
            assistant_msg.content += chunk
            self._publish(
                session.id,
                {
                    "type": "text_delta",
                    "session_id": session.id,
                    "message_id": assistant_msg.id,
                    "delta": chunk,
                },
            )
            await asyncio.sleep(0.03)

        assistant_msg.status = "completed"
        assistant_msg.duration_seconds = round(time.monotonic() - started_at, 2)
        assistant_msg.usage = TokenUsage(
            input_tokens=420,
            output_tokens=128,
            thinking_tokens=64,
            cache_read_tokens=256,
            total_tokens=548,
        )
        self.store.update_message(assistant_msg)
        self._publish(
            session.id,
            {
                "type": "turn_complete",
                "session_id": session.id,
                "message": assistant_msg.model_dump(),
            },
        )
