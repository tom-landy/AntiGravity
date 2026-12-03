"""FastAPI HTTP + SSE server for agy-bridge."""

from __future__ import annotations

import asyncio
import json
import secrets
import socket
from contextlib import asynccontextmanager
from typing import AsyncGenerator

from fastapi import Depends, FastAPI, Header, HTTPException, Request, status
from fastapi.responses import StreamingResponse

from . import __version__
from .config import BridgeSettings
from .models import (
    CreateSessionRequest,
    HealthResponse,
    ModelInfo,
    SendMessageRequest,
    SendMessageResponse,
    SessionDetail,
    SessionSummary,
    UpdateSessionRequest,
    WorkspaceInfo,
)
from .runner import AgentManager
from .store import SessionStore


def create_app(settings: BridgeSettings) -> FastAPI:
    store = SessionStore(settings.db_path)
    manager = AgentManager(settings=settings, store=store)

    @asynccontextmanager
    async def lifespan(_: FastAPI) -> AsyncGenerator[None, None]:
        try:
            yield
        finally:
            await manager.shutdown()
            store.close()

    app = FastAPI(
        title="Antigravity Mobile Bridge",
        version=__version__,
        lifespan=lifespan,
    )
    app.state.settings = settings
    app.state.store = store
    app.state.manager = manager

    def verify_auth(authorization: str | None = Header(default=None)) -> None:
        if not settings.token:
            return
        if not authorization or not authorization.startswith("Bearer "):
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="Missing Bearer token.",
            )
        provided = authorization[len("Bearer ") :].strip()
        if not secrets.compare_digest(provided, settings.token):
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="Invalid Bearer token.",
            )

    @app.get("/healthz")
    async def healthz() -> dict[str, str]:
        return {"status": "ok"}

    @app.get("/api/health", response_model=HealthResponse, dependencies=[Depends(verify_auth)])
    async def api_health() -> HealthResponse:
        agy_ok, agy_version = await manager.probe_agy()
        return HealthResponse(
            version=__version__,
            demo_mode=settings.demo_mode,
            agy_available=agy_ok,
            agy_version=agy_version,
            hostname=socket.gethostname(),
            workspaces_count=len(settings.discover_workspaces()),
        )

    @app.get(
        "/api/workspaces",
        response_model=list[WorkspaceInfo],
        dependencies=[Depends(verify_auth)],
    )
    async def list_workspaces() -> list[WorkspaceInfo]:
        return [WorkspaceInfo.model_validate(item) for item in settings.discover_workspaces()]

    @app.get(
        "/api/models",
        response_model=list[ModelInfo],
        dependencies=[Depends(verify_auth)],
    )
    async def list_models() -> list[ModelInfo]:
        return await manager.list_models()

    @app.get(
        "/api/sessions",
        response_model=list[SessionSummary],
        dependencies=[Depends(verify_auth)],
    )
    async def list_sessions() -> list[SessionSummary]:
        return store.list_sessions(running_ids=manager.running_session_ids)

    @app.post(
        "/api/sessions",
        response_model=SessionSummary,
        status_code=status.HTTP_201_CREATED,
        dependencies=[Depends(verify_auth)],
    )
    async def create_session(payload: CreateSessionRequest) -> SessionSummary:
        workspace = payload.workspace or str(settings.default_workspace)
        if not settings.is_workspace_allowed(workspace):
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Workspace path is not within the configured bridge workspace roots.",
            )
        return store.create_session(
            workspace=workspace,
            title=payload.title,
            model=payload.model,
            effort=payload.effort,
            mode=payload.mode or settings.default_mode,
        )

    @app.get(
        "/api/sessions/{session_id}",
        response_model=SessionDetail,
        dependencies=[Depends(verify_auth)],
    )
    async def get_session(session_id: str) -> SessionDetail:
        session = store.get_session(session_id, is_running=manager.is_running(session_id))
        if session is None:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Session not found.")
        return SessionDetail(session=session, messages=store.list_messages(session_id))

    @app.patch(
        "/api/sessions/{session_id}",
        response_model=SessionSummary,
        dependencies=[Depends(verify_auth)],
    )
    async def update_session(session_id: str, payload: UpdateSessionRequest) -> SessionSummary:
        updated = store.update_session(
            session_id,
            title=payload.title,
            model=payload.model,
            effort=payload.effort,
            mode=payload.mode,
        )
        if updated is None:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Session not found.")
        updated.is_running = manager.is_running(session_id)
        return updated

    @app.delete(
        "/api/sessions/{session_id}",
        status_code=status.HTTP_204_NO_CONTENT,
        dependencies=[Depends(verify_auth)],
    )
    async def delete_session(session_id: str) -> None:
        await manager.close_session_process(session_id)
        deleted = store.delete_session(session_id)
        if not deleted:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Session not found.")

    @app.post(
        "/api/sessions/{session_id}/messages",
        response_model=SendMessageResponse,
        dependencies=[Depends(verify_auth)],
    )
    async def send_message(session_id: str, payload: SendMessageRequest) -> SendMessageResponse:
        try:
            user_msg, assistant_msg = await manager.start_turn(
                session_id,
                payload.content,
                model=payload.model,
                effort=payload.effort,
            )
        except KeyError:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Session not found.")
        except RuntimeError as exc:
            raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail=str(exc))
        return SendMessageResponse(user_message=user_msg, assistant_message=assistant_msg)

    @app.post(
        "/api/sessions/{session_id}/messages/stream",
        dependencies=[Depends(verify_auth)],
    )
    async def send_message_stream(
        session_id: str,
        payload: SendMessageRequest,
        request: Request,
    ) -> StreamingResponse:
        """Subscribe before starting the turn, then stream SSE events until turn_complete."""
        queue = manager.subscribe(session_id)
        try:
            _, assistant_msg = await manager.start_turn(
                session_id,
                payload.content,
                model=payload.model,
                effort=payload.effort,
            )
        except KeyError:
            manager.unsubscribe(session_id, queue)
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Session not found.")
        except RuntimeError as exc:
            manager.unsubscribe(session_id, queue)
            raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail=str(exc))

        async def event_generator() -> AsyncGenerator[str, None]:
            try:
                while True:
                    if await request.is_disconnected():
                        break
                    try:
                        event = await asyncio.wait_for(queue.get(), timeout=15.0)
                    except asyncio.TimeoutError:
                        yield ": ping\n\n"
                        continue

                    yield f"data: {json.dumps(event, ensure_ascii=False)}\n\n"

                    if event.get("type") == "turn_complete":
                        msg = event.get("message") or {}
                        if msg.get("id") == assistant_msg.id:
                            break
            finally:
                manager.unsubscribe(session_id, queue)

        return StreamingResponse(
            event_generator(),
            media_type="text/event-stream",
            headers={
                "Cache-Control": "no-cache",
                "Connection": "keep-alive",
                "X-Accel-Buffering": "no",
            },
        )

    @app.get(
        "/api/sessions/{session_id}/events",
        dependencies=[Depends(verify_auth)],
    )
    async def session_events(session_id: str, request: Request) -> StreamingResponse:
        """Attach to live SSE events for an in-progress session (e.g., after iOS foregrounding)."""
        if store.get_session(session_id) is None:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Session not found.")

        queue = manager.subscribe(session_id)

        async def event_generator() -> AsyncGenerator[str, None]:
            try:
                yield f"data: {json.dumps({'type': 'connected', 'session_id': session_id, 'is_running': manager.is_running(session_id)})}\n\n"
                while True:
                    if await request.is_disconnected():
                        break
                    try:
                        event = await asyncio.wait_for(queue.get(), timeout=15.0)
                    except asyncio.TimeoutError:
                        yield ": ping\n\n"
                        continue
                    yield f"data: {json.dumps(event, ensure_ascii=False)}\n\n"
            finally:
                manager.unsubscribe(session_id, queue)

        return StreamingResponse(
            event_generator(),
            media_type="text/event-stream",
            headers={
                "Cache-Control": "no-cache",
                "Connection": "keep-alive",
                "X-Accel-Buffering": "no",
            },
        )

    @app.post(
        "/api/sessions/{session_id}/cancel",
        dependencies=[Depends(verify_auth)],
    )
    async def cancel_turn(session_id: str) -> dict[str, bool]:
        if store.get_session(session_id) is None:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Session not found.")
        canceled = await manager.cancel_turn(session_id)
        return {"canceled": canceled}

    return app
