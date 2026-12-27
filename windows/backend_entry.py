"""PyInstaller entry point for AgentMeterBackend.exe.

Dispatch:
  * ``serve ...``      -> shared agent_meter HTTP server (Windows defaults)
  * ``collect|verify|pet ...`` -> shared agent_meter CLI
  * legacy flags       -> previous Windows adapter (sync orchestration and
                          manual rewards still use these until Phase 2)

Keeping the legacy CLI reachable during the migration lets older callers and
the sync/rewards dialogs keep working while every page uses HTTP.
"""
import argparse
import json
import sys
from pathlib import Path

# Allow running this file directly (python windows/backend_entry.py ...) in
# development; PyInstaller already bundles the same modules.
if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

DISABLE_CHOICES = {
    "codex", "claude", "kimi", "qoder", "codexbar", "minimax_code", "deepseek_api",
    "dreamina", "minimax_design", "workbuddy", "trae_cn", "zcode", "opencode", "gemini",
    "antigravity", "reset_forecast", "kimi_desktop", "deepseek_harness", "imported_history",
    "volcengine", "mimo", "stepfun", "mimo_code", "deveco", "kimi_legacy",
}


def serve(argv):
    from agent_meter.collector import SnapshotService, default_config
    from agent_meter.server import load_or_create_token, make_server

    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8")
        except (AttributeError, ValueError):
            pass
    parser = argparse.ArgumentParser(description="AgentMeter shared backend server (Windows)")
    parser.add_argument("--config", type=Path, help="JSON paths/options; never credentials")
    parser.add_argument("--port", type=int, default=8769)
    parser.add_argument("--home", type=Path, help="Override home (isolated testing)")
    parser.add_argument("--local-only", action="store_true")
    parser.add_argument("--disable", action="append", default=[], choices=sorted(DISABLE_CHOICES))
    args = parser.parse_args(argv)

    config = default_config(platform="nt")
    if args.config:
        try:
            data = json.loads(args.config.read_text(encoding="utf-8-sig"))
            if not isinstance(data, dict) or set(data) - set(config) - {"kimi_url"}:
                raise ValueError()
            config.update(data)
        except (ValueError, OSError):
            parser.error("Invalid backend config")
    if args.home:
        config["home"] = str(args.home)
    config["local_only"] = args.local_only or bool(config.get("local_only"))
    if args.disable:
        config["disabled_sources"] = sorted(set(config["disabled_sources"]) | set(args.disable))

    service = SnapshotService(config)
    token_path = Path(config["runtime_dir"]) / "api.token"
    token = load_or_create_token(token_path)
    server = make_server(service, token, args.port)
    print(json.dumps({"listening": "http://127.0.0.1:" + str(server.server_address[1]),
                      "token_file": str(token_path)}), flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


def main():
    args = sys.argv[1:]
    if args and args[0] == "serve":
        return serve(args[1:])
    if args and args[0] in {"collect", "verify", "pet"}:
        from agent_meter.cli import main as cli_main
        sys.argv = [sys.argv[0]] + args[1:]
        return cli_main()
    if args and args[0].startswith("--"):
        from windows.backend import main as legacy_main
        return legacy_main()
    from agent_meter.cli import main as cli_main
    return cli_main()


if __name__ == "__main__":
    raise SystemExit(main())
