"""Platform-specific default paths for the shared backend.

macOS keeps its app-managed data directory under
``~/Library/Application Support/AgentMeter`` (the menu bar app launches the
backend there, so ``Path.cwd()/.runtime`` resolves inside it).  Windows keeps
its data under ``%LOCALAPPDATA%\\AgentMeter`` and already stores runtime files
such as ``prices.json``, ``collection.json``, ``rewards.json`` and the sync
stores there directly, so the shared backend reuses that directory as its
``runtime_dir`` to inherit existing data.

Only Windows values live here.  macOS defaults stay in
``collector.default_config`` unchanged.
"""
import os
import shutil
from pathlib import Path


def _env_path(env, name):
    raw = env.get(name)
    if isinstance(raw, str) and raw.strip():
        candidate = Path(raw.strip()).expanduser()
        if candidate.is_absolute():
            return candidate
    return None


def _windows_codex_binary(env):
    found = shutil.which("codex.exe", path=env.get("PATH"))
    if found:
        return found
    base = _env_path(env, "LOCALAPPDATA")
    if base is None:
        return None
    root = base / "OpenAI" / "Codex" / "bin"
    try:
        candidates = list(root.glob("*/codex.exe")) if root.is_dir() else []
    except OSError:
        return None
    return str(max(candidates, key=lambda path: path.stat().st_mtime)) if candidates else None


def windows_data_dir(home, env=None):
    """The per-user data/runtime directory Windows already uses."""
    env = os.environ if env is None else env
    local = _env_path(env, "LOCALAPPDATA")
    if local is not None:
        return local / "AgentMeter"
    return Path(home) / "AppData" / "Local" / "AgentMeter"


def windows_defaults(home=None, env=None):
    """Overrides for ``collector.default_config`` when running on Windows.

    Mirrors the paths the previous Windows adapter (windows/backend.py) used,
    including its environment overrides (CODEX_HOME, CLAUDE_CONFIG_DIR,
    KIMI_CODE_HOME, DSH_HOME, XDG_DATA_HOME, OPENCODE_DB).  Directories that
    only exist on macOS point at a never-created sentinel path so collectors
    report their normal ``*_not_found`` reasons instead of reading the wrong
    place.  Unknown stays unknown: nothing is faked as zero.
    """
    env = os.environ if env is None else env
    home = Path(home) if home is not None else Path.home()
    data = windows_data_dir(home, env)
    unavailable = data / ".unavailable"

    codex = _env_path(env, "CODEX_HOME") or (home / ".codex")
    claude = _env_path(env, "CLAUDE_CONFIG_DIR") or (home / ".claude")
    kimi = _env_path(env, "KIMI_CODE_HOME") or (home / ".kimi-code")
    dsh = _env_path(env, "DSH_HOME") or (home / ".dsh")
    data_root = _env_path(env, "XDG_DATA_HOME") or (home / ".local" / "share")
    opencode_override = env.get("OPENCODE_DB")
    if isinstance(opencode_override, str) and opencode_override.strip():
        if opencode_override == ":memory:":
            # The previous adapter refused this sentinel explicitly; keep the
            # database missing so the source reports the same not-found state.
            opencode_db = unavailable / "opencode-memory.db"
        else:
            candidate = Path(opencode_override)
            opencode_db = candidate if candidate.is_absolute() else (data_root / "opencode" / candidate)
    else:
        opencode_db = data_root / "opencode" / "opencode.db"

    return {
        "app_roots": [],
        "opencode_db": str(opencode_db),
        "mimocode_db": str(data_root / "mimocode" / "mimocode.db"),
        "deveco_db": str(data_root / "deveco" / "deveco-stable.db"),
        "zcode_usage_db": str(home / ".zcode" / "cli" / "db" / "db.sqlite"),
        "zcode_v2_dir": str(unavailable / "zcode-v2"),
        "workbuddy_projects_dir": str(home / ".workbuddy" / "projects"),
        "codex_sessions_dir": str(codex / "sessions"),
        "codex_archives_dir": str(codex / "archived_sessions"),
        "codex_images_dir": str(codex / "generated_images"),
        "codex_history_db": str(codex / "thread_history_1.sqlite"),
        "codex_state_db": str(codex / "state_5.sqlite"),
        "claude_projects_dir": str(claude / "projects"),
        "gemini_dir": str(home / ".gemini"),
        "claude_desktop_sessions_dir": None,
        "mcode_db": str(home / ".minimax" / "v2" / "sqlite" / "runtime-state.sqlite"),
        "agy_conversations_dir": str(home / ".gemini" / "antigravity-cli" / "conversations"),
        "agy_desktop_conversations_dir": str(home / ".gemini" / "antigravity" / "conversations"),
        "dsh_sessions_dir": str(dsh / "sessions"),
        "zstd_binary": shutil.which("zstd", path=env.get("PATH")),
        "design_opencode_db": str(unavailable / "design-opencode.db"),
        "design_media_ledger_dir": str(unavailable / "design-media"),
        "codex_binary": _windows_codex_binary(env),
        "kimi_binary": None,
        "kimi_code_sessions_dir": str(kimi / "sessions"),
        "kimi_desktop_sessions_dir": str(unavailable / "kimi-desktop"),
        "doubao_work_sessions_dir": str(unavailable / "doubao-work-sessions"),
        "kimi_legacy_sessions_dir": str(home / ".kimi" / "sessions"),
        "qoder_app": None,
        "node_binary": shutil.which("node", path=env.get("PATH")),
        "qoder_projects_dir": str(home / ".qoder-cn" / "projects"),
        "dreamina_binary": shutil.which("dreamina", path=env.get("PATH")),
        "dreamina_canvas_binary": shutil.which("dreamina-canvas", path=env.get("PATH")),
        "enable_reset_forecast": True,
        "enable_reset_news": True,
        "runtime_dir": str(data),
        "start_kimi_server": False,
        "codexbar_binary": None,
        "enable_codexbar": False,
        "enable_dreamina_cli": False,
        "design_probe_mcp": False,
        "disabled_sources": [
            # Sources that only exist on macOS or were never part of the
            # Windows feature set.  Disabled here instead of silently failing
            # on every refresh; the UI never surfaces these apps on Windows.
            "antigravity", "minimax_design", "dreamina", "doubao", "stepfun",
            "kimi_desktop", "imported_history",
        ],
        # Windows opt-in credential policy: only keys explicitly handed over
        # through PUT /v1/web-sessions are used; ambient environment keys are
        # not read on the user's behalf.
        "allow_env_credentials": False,
        # Daily rewards: only when the user opens the claim window (legacy
        # manual-claim flow), never as a side effect of the snapshot refresh.
        "auto_rewards_tick": False,
    }
