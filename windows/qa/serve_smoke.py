"""Smoke-test the packaged shared backend server (`AgentMeterBackend.exe serve`).

Runs with an isolated user profile so no real accounts, ledgers or credentials
are read.  Verifies auth, preferences, the shared snapshot/refresh routes and
the companion read-only endpoints the Windows shell consumes.
"""
import json
import os
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path


def request(base, token, method, path, body=None):
    headers = {"Authorization": "Bearer " + token}
    data = None
    if body is not None:
        data = json.dumps(body).encode("utf-8")
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(base + path, data=data, method=method, headers=headers)
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    return opener.open(req, timeout=30)


def main():
    if len(sys.argv) != 2:
        print("usage: serve_smoke.py <AgentMeterBackend.exe>", file=sys.stderr)
        return 2
    executable = Path(sys.argv[1]).resolve()
    with tempfile.TemporaryDirectory(prefix="agentmeter-serve-smoke-") as tmp:
        root = Path(tmp)
        profile = root / "profile"
        profile.mkdir()
        env = {k: v for k, v in os.environ.items() if not k.startswith(("MINIMAX_", "DEEPSEEK_", "ZCODE_", "VOLC_", "MIMO_", "WORKBUDDY_", "QODER_", "TRAE_", "KIMI_", "CODEX_", "CLAUDE_", "DSH_", "OPENCODE_", "XDG_"))}
        env.update({
            "HOME": str(profile),
            "USERPROFILE": str(profile),
            "LOCALAPPDATA": str(profile / "local"),
            "CODEX_HOME": str(profile / "codex"),
            "CLAUDE_CONFIG_DIR": str(profile / "claude"),
            "DSH_HOME": str(profile / "dsh"),
            "KIMI_CODE_HOME": str(profile / "kimi"),
            "XDG_DATA_HOME": str(profile / "xdg"),
            "OPENCODE_DB": str(profile / "opencode.sqlite"),
        })
        process = subprocess.Popen(
            [str(executable), "serve", "--port", "0", "--local-only"],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, encoding="utf-8",
            env=env, cwd=str(profile))
        try:
            line = process.stdout.readline()
            if not line.strip():
                print("backend did not start: " + process.stderr.read()[:1000], file=sys.stderr)
                return 1
            info = json.loads(line)
            base = info["listening"]
            token = Path(info["token_file"]).read_text(encoding="utf-8").strip()
            if len(token) < 32:
                raise AssertionError("token too short")

            with request(base, token, "GET", "/v1/health") as response:
                health = json.loads(response.read())
            assert health["status"] == "ok", health

            try:
                request(base, token, "PUT", "/v1/preferences", {
                    "disabled_sources": ["reset_forecast", "reset_news"], "low_resource_mode": False,
                    "skip_ledgers_low_resource": [], "disabled_accounts": ["codex", "kimi", "claude"]})
                request(base, token, "PUT", "/v1/web-sessions", {})
            except urllib.error.HTTPError as error:
                raise AssertionError("preference/session setup failed: %d" % error.code)

            with request(base, token, "POST", "/v1/refresh") as response:
                snapshot = json.loads(response.read())
            assert isinstance(snapshot.get("schema_version"), int), snapshot.get("schema_version")
            sources = snapshot.get("sources") or []
            codex = next((src for src in sources if str(src.get("id", "")).split("#")[0] == "codex"), None)
            assert codex is not None, [src.get("id") for src in sources]
            tokens = (codex.get("metrics") or {}).get("tokens") or {}
            assert tokens.get("value") is None, tokens
            assert tokens.get("reason") == "codex_sessions_not_found", tokens
            assert isinstance(snapshot.get("collection"), dict), "shared collection missing"
            assert "cards" in snapshot["collection"], snapshot["collection"].keys()

            with request(base, token, "GET", "/v1/activity") as response:
                activity = json.loads(response.read())
            assert "activities" in activity and "sources_meta" in activity, activity.keys()

            with request(base, token, "GET", "/v1/processes") as response:
                processes = json.loads(response.read())
            expected_platform = "win32" if os.name == "nt" else ("darwin" if sys.platform == "darwin" else "linux")
            assert processes.get("status") == "available", processes.get("reason")
            assert processes.get("platform") == expected_platform, processes.get("platform")
            assert isinstance(processes.get("totals"), dict), processes.keys()

            with request(base, token, "GET", "/v1/prices/USD") as response:
                prices = json.loads(response.read())
            assert prices.get("currency") == "USD" and prices.get("file_status") == "missing", prices.keys()
            assert "gpt-5.3-codex" in (prices.get("default_patterns") or []) and prices.get("models")

            with request(base, token, "GET", "/v1/sync/history") as response:
                history = json.loads(response.read())
            assert "remote_quota" in history and "devices" in history, history.keys()

            with request(base, token, "GET", "/v1/budget") as response:
                budget = json.loads(response.read())
            assert budget.get("status") in ("ok", "not_collected"), budget.get("status")

            with request(base, token, "GET", "/v1/snapshot/cached") as response:
                cached = json.loads(response.read())
            assert cached.get("schema_version") == snapshot["schema_version"], cached.keys()

            # Unauthenticated requests must be rejected.
            try:
                urllib.request.build_opener(urllib.request.ProxyHandler({})).open(
                    urllib.request.Request(base + "/v1/health"), timeout=5)
                raise AssertionError("health answered without auth")
            except urllib.error.HTTPError as error:
                assert error.code == 401, error.code
            print("serve smoke ok")
            return 0
        finally:
            process.terminate()
            try:
                process.wait(timeout=8)
            except Exception:
                process.kill()
            stderr = process.stderr.read()
            if stderr.strip():
                print(stderr[-2000:], file=sys.stderr)


if __name__ == "__main__":
    raise SystemExit(main())
