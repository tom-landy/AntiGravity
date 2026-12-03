"""Pydantic API models shared between bridge server and iOS client."""

from __future__ import annotations

from typing import Literal

from pydantic import BaseModel, Field


class TokenUsage(BaseModel):
    input_tokens: int = 0
    output_tokens: int = 0
    thinking_tokens: int = 0
    cache_read_tokens: int = 0
    total_tokens: int = 0


class ToolCallRecord(BaseModel):
    id: str
    step_index: int
    name: str
    state: Literal["ACTIVE", "DONE", "ERROR"] = "ACTIVE"
    parameters_json: str = "{}"
    output: str | None = None
    error_message: str | None = None
    duration_seconds: float | None = None


class MessageRecord(BaseModel):
    id: str
    session_id: str
    role: Literal["user", "assistant", "system"]
    content: str = ""
    created_at: str
    status: Literal["streaming", "completed", "error", "canceled"] = "completed"
    tool_calls: list[ToolCallRecord] = Field(default_factory=list)
    usage: TokenUsage | None = None
    duration_seconds: float | None = None
    error_message: str | None = None


class SessionSummary(BaseModel):
    id: str
    title: str
    workspace: str
    model: str | None = None
    effort: str | None = None
    mode: str | None = None
    agy_conversation_id: str | None = None
    created_at: str
    updated_at: str
    message_count: int = 0
    is_running: bool = False


class SessionDetail(BaseModel):
    session: SessionSummary
    messages: list[MessageRecord]


class CreateSessionRequest(BaseModel):
    title: str | None = None
    workspace: str | None = None
    model: str | None = None
    effort: str | None = None
    mode: str | None = None


class UpdateSessionRequest(BaseModel):
    title: str | None = None
    model: str | None = None
    effort: str | None = None
    mode: str | None = None


class SendMessageRequest(BaseModel):
    content: str = Field(..., min_length=1)
    model: str | None = None
    effort: str | None = None


class SendMessageResponse(BaseModel):
    user_message: MessageRecord
    assistant_message: MessageRecord


class ModelInfo(BaseModel):
    slug: str
    label: str


class WorkspaceInfo(BaseModel):
    name: str
    path: str
    is_git_repo: bool = False


class HealthResponse(BaseModel):
    status: Literal["ok"] = "ok"
    version: str
    demo_mode: bool
    agy_available: bool
    agy_version: str | None = None
    hostname: str
    workspaces_count: int
