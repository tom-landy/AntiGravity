"""Configuration and workspace validation for agy-bridge."""

from __future__ import annotations

import os
import secrets
from dataclasses import dataclass, field
from pathlib import Path


DEFAULT_DATA_DIR = Path.home() / ".antigravity-bridge"


def load_or_create_token(data_dir: Path, explicit_token: str | None = None) -> tuple[str, bool]:
    """Return (token, was_generated). Persists a generated token with 0600 permissions."""
    if explicit_token:
        return explicit_token.strip(), False

    env_token = os.environ.get("AGY_BRIDGE_TOKEN", "").strip()
    if env_token:
        return env_token, False

    data_dir.mkdir(parents=True, exist_ok=True)
    token_file = data_dir / "token"
    if token_file.exists():
        existing = token_file.read_text(encoding="utf-8").strip()
        if existing:
            return existing, False

    token = secrets.token_urlsafe(32)
    token_file.write_text(token + "\n", encoding="utf-8")
    try:
        os.chmod(token_file, 0o600)
    except OSError:
        pass
    return token, True


@dataclass
class BridgeSettings:
    host: str = "0.0.0.0"
    port: int = 8787
    token: str = ""
    data_dir: Path = field(default_factory=lambda: DEFAULT_DATA_DIR)
    workspaces: list[Path] = field(default_factory=lambda: [Path.cwd().resolve()])
    agy_bin: str = "agy"
    demo_mode: bool = False
    default_mode: str | None = None
    sandbox: bool = False

    def __post_init__(self) -> None:
        self.data_dir = Path(self.data_dir).expanduser().resolve()
        resolved: list[Path] = []
        seen: set[Path] = set()
        for ws in self.workspaces:
            p = Path(ws).expanduser().resolve()
            if p not in seen and p.exists() and p.is_dir():
                seen.add(p)
                resolved.append(p)
        if not resolved:
            resolved = [Path.cwd().resolve()]
        self.workspaces = resolved

    @property
    def db_path(self) -> Path:
        self.data_dir.mkdir(parents=True, exist_ok=True)
        return self.data_dir / "bridge.sqlite3"

    @property
    def default_workspace(self) -> Path:
        return self.workspaces[0]

    def is_workspace_allowed(self, candidate: str | Path) -> bool:
        """Allow configured workspace roots and direct subdirectories inside them."""
        try:
            target = Path(candidate).expanduser().resolve()
        except OSError:
            return False
        if not target.exists() or not target.is_dir():
            return False
        for root in self.workspaces:
            if target == root:
                return True
            try:
                rel = target.relative_to(root)
                # Allow up to depth 2 nested project directories under configured roots
                if 1 <= len(rel.parts) <= 2:
                    return True
            except ValueError:
                continue
        return False

    def discover_workspaces(self) -> list[dict[str, object]]:
        """List configured roots plus immediate child directories (git repos first)."""
        results: list[dict[str, object]] = []
        seen: set[Path] = set()

        def add_dir(path: Path) -> None:
            if path in seen or not path.exists() or not path.is_dir():
                return
            seen.add(path)
            results.append(
                {
                    "name": path.name or str(path),
                    "path": str(path),
                    "is_git_repo": (path / ".git").exists(),
                }
            )

        for root in self.workspaces:
            add_dir(root)
            try:
                children = sorted(
                    (
                        child
                        for child in root.iterdir()
                        if child.is_dir() and not child.name.startswith(".")
                    ),
                    key=lambda p: (not (p / ".git").exists(), p.name.lower()),
                )
                for child in children[:50]:
                    add_dir(child)
            except OSError:
                continue

        return results
