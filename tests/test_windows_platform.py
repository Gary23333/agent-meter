"""Windows platform support for the shared backend (runs on every OS)."""
import json
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
from pathlib import Path
from unittest.mock import patch

from agent_meter.collector import SnapshotService, collect, default_config
from agent_meter.model import SCHEMA_VERSION, SourceError, metric, source, timestamp
from agent_meter.platform_paths import windows_data_dir, windows_defaults
from agent_meter.server import load_or_create_token, make_server
from agent_meter.web_sources import validate_sessions

NOW = 1_800_000_000
ALL_SOURCES = [
    "codex", "claude", "kimi", "qoder", "workbuddy", "trae_cn", "minimax_code",
    "dreamina", "minimax_design", "deepseek_api", "zcode", "mimo", "stepfun",
    "doubao", "volcengine", "opencode", "gemini", "antigravity", "deepseek_harness",
    "kimi_desktop", "kimi_legacy", "mimo_code", "deveco", "reset_forecast",
    "imported_history",
]


def isolated_config(tmp):
    """Every ledger path points into a temp tree; no real user data is read."""
    root = Path(tmp)
    missing = root / "missing"
    config = default_config()
    config.update({
        "home": str(root), "runtime_dir": str(root / ".runtime"), "app_roots": [],
        "local_only": True, "allow_env_credentials": False, "auto_rewards_tick": False,
        "enable_reset_forecast": False, "enable_reset_news": False,
        "codex_binary": None, "kimi_binary": None, "node_binary": None, "zstd_binary": None,
        "codex_sessions_dir": str(root / "codex" / "sessions"),
        "codex_archives_dir": str(root / "codex" / "archived_sessions"),
        "codex_images_dir": str(root / "codex" / "generated_images"),
        "codex_history_db": str(missing / "history.sqlite"),
        "codex_state_db": str(missing / "state.sqlite"),
        "claude_projects_dir": str(missing / "claude"),
        "claude_desktop_sessions_dir": None,
        "gemini_dir": str(missing / "gemini"),
        "mcode_db": str(missing / "mcode.sqlite"),
        "agy_conversations_dir": str(missing / "agy"),
        "agy_desktop_conversations_dir": str(missing / "agy-desktop"),
        "dsh_sessions_dir": str(missing / "dsh"),
        "design_opencode_db": str(missing / "design.db"),
        "design_media_ledger_dir": str(missing / "design-media"),
        "kimi_code_sessions_dir": str(missing / "kimi"),
        "kimi_desktop_sessions_dir": str(missing / "kimi-desktop"),
        "kimi_legacy_sessions_dir": str(missing / "kimi-legacy"),
        "doubao_work_sessions_dir": str(missing / "doubao"),
        "zcode_usage_db": str(missing / "zcode.sqlite"),
        "zcode_v2_dir": str(missing / "zcode-v2"),
        "workbuddy_projects_dir": str(missing / "workbuddy"),
        "opencode_db": str(missing / "opencode.db"),
        "mimocode_db": str(missing / "mimocode.db"),
        "deveco_db": str(missing / "deveco.db"),
        "qoder_projects_dir": str(missing / "qoder"),
        "qoder_app": None,
    })
    return config


def sample_shared_snapshot(now=NOW):
    codex = source("codex", "account", now)
    codex["metrics"]["quota"] = metric([{"bucket": "codex", "window_minutes": 300,
                                         "remaining_percent": 73, "resets_at": {"epoch_seconds": now + 3600}}])
    totals = {"total_tokens": 1000, "requests": 2, "fresh_input": 600, "output": 400,
              "reasoning": 0, "cache_read": 0, "cache_write": 0}
    codex["metrics"]["tokens"] = metric({
        "periods": {key: {"totals": dict(totals)} for key in ("today", "7d", "30d", "all")},
        "daily_buckets": [{"date": "2027-01-15", "tokens": 1000}],
        "daily_models": [{"date": "2027-01-15", "model": "gpt-5.3-codex", "fresh_input": 600,
                          "output": 400, "reasoning": 0, "cache_read": 0, "cache_write": 0,
                          "unclassified": 0, "total_tokens": 1000, "requests": 2}],
    })
    codex["metrics"]["image_generation"] = metric({
        "periods": {"today": {"images": 1}, "7d": {"images": 2}, "30d": {"images": 2}, "all": {"images": 2}},
        "daily_buckets": [{"date": "2027-01-15", "images": 2}],
    })
    workbuddy = source("workbuddy", "account", now)
    workbuddy["metrics"]["tokens"] = metric({
        "periods": {"today": {"totals": {"total_tokens": 500, "requests": 1}},
                    "all": {"totals": {"total_tokens": 500, "requests": 1}}},
        "daily_buckets": [{"date": "2027-01-15", "tokens": 500}],
    })
    return {"schema_version": SCHEMA_VERSION, "collected_at": timestamp(now),
            "display_timezone": "Asia/Shanghai", "usage_period_basis": "calendar_days",
            "sources": [codex, workbuddy], "coverage": [], "application_usage": {},
            "coverage_summary": {}, "exchange_rate": {"usd_cny": 7.25, "status": "fallback"}}


class WindowsDefaultsTests(unittest.TestCase):
    def test_platform_switch_only_changes_values(self):
        mac = default_config(platform="posix")
        windows = default_config(platform="win32")
        self.assertEqual(set(mac), set(windows))
        self.assertEqual(mac["runtime_dir"], str(Path.cwd() / ".runtime"))
        self.assertTrue(mac["allow_env_credentials"])
        self.assertTrue(mac["auto_rewards_tick"])
        self.assertFalse(windows["allow_env_credentials"])
        self.assertFalse(windows["auto_rewards_tick"])
        self.assertIn("antigravity", windows["disabled_sources"])
        self.assertEqual(mac["disabled_sources"], [])

    def test_windows_data_directory_and_env_overrides(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            env = {
                "LOCALAPPDATA": str(root / "local"),
                "CODEX_HOME": str(root / "codex-home"),
                "CLAUDE_CONFIG_DIR": str(root / "claude-home"),
                "KIMI_CODE_HOME": str(root / "kimi-home"),
                "DSH_HOME": str(root / "dsh-home"),
                "XDG_DATA_HOME": str(root / "xdg"),
            }
            defaults = windows_defaults(home=root / "home", env=env)
            self.assertEqual(defaults["runtime_dir"], str(root / "local" / "AgentMeter"))
            self.assertEqual(windows_data_dir(root / "home", env), root / "local" / "AgentMeter")
            self.assertEqual(defaults["codex_sessions_dir"], str(root / "codex-home" / "sessions"))
            self.assertEqual(defaults["codex_archives_dir"], str(root / "codex-home" / "archived_sessions"))
            self.assertEqual(defaults["claude_projects_dir"], str(root / "claude-home" / "projects"))
            self.assertEqual(defaults["kimi_code_sessions_dir"], str(root / "kimi-home" / "sessions"))
            self.assertEqual(defaults["dsh_sessions_dir"], str(root / "dsh-home" / "sessions"))
            self.assertEqual(defaults["opencode_db"], str(root / "xdg" / "opencode" / "opencode.db"))
            self.assertEqual(defaults["mimocode_db"], str(root / "xdg" / "mimocode" / "mimocode.db"))
            self.assertIsNone(defaults["claude_desktop_sessions_dir"])
            self.assertIsNone(defaults["qoder_app"])
            self.assertFalse(defaults["allow_env_credentials"])
            self.assertFalse(defaults["auto_rewards_tick"])
            self.assertIn("antigravity", defaults["disabled_sources"])

    def test_opencode_override_and_empty_env_are_handled(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            base = {"LOCALAPPDATA": str(root / "local")}
            absolute = windows_defaults(home=root, env=dict(base, OPENCODE_DB=str(root / "custom.db")))
            self.assertEqual(absolute["opencode_db"], str(root / "custom.db"))
            relative = windows_defaults(home=root, env=dict(base, OPENCODE_DB="custom.db"))
            self.assertEqual(relative["opencode_db"], str(root / ".local" / "share" / "opencode" / "custom.db"))
            memory = windows_defaults(home=root, env=dict(base, OPENCODE_DB=":memory:"))
            self.assertTrue(memory["opencode_db"].endswith("opencode-memory.db"))
            empty = windows_defaults(home=root, env={**base, "CODEX_HOME": "", "KIMI_CODE_HOME": ""})
            self.assertEqual(empty["codex_sessions_dir"], str(root / ".codex" / "sessions"))
            self.assertEqual(empty["kimi_code_sessions_dir"], str(root / ".kimi-code" / "sessions"))


class WindowsCollectorCompatibilityTests(unittest.TestCase):
    def test_account_switch_keeps_local_token_ledger(self):
        with tempfile.TemporaryDirectory() as tmp:
            config = isolated_config(tmp)
            sessions = Path(config["codex_sessions_dir"])
            sessions.mkdir(parents=True)
            events = [
                {"type": "turn_context", "payload": {"model": "gpt-5.3-codex"}},
                {"timestamp": "2026-12-27T00:00:00Z", "type": "event_msg",
                 "payload": {"type": "token_count", "info": {"total_token_usage": {
                     "input_tokens": 1000000, "cached_input_tokens": 0,
                     "output_tokens": 0, "reasoning_output_tokens": 0}}}},
            ]
            (sessions / "synthetic.jsonl").write_text("\n".join(json.dumps(event) for event in events) + "\n",
                                                       encoding="utf-8")
            config["local_only"] = False
            config["preferences"] = {"disabled_accounts": ["codex"]}
            config["disabled_sources"] = [name for name in ALL_SOURCES if name != "codex"]
            with patch("agent_meter.exchange_rates.exchange_rate",
                       return_value={"usd_cny": 7.25, "status": "fallback"}):
                snap = collect(config, now=NOW)
            codex = next(src for src in snap["sources"] if src["id"] == "codex")
            self.assertEqual(codex["status"], "not_connected")
            self.assertEqual(codex["diagnostics"]["reason"], "disabled_by_user")
            tokens = codex["metrics"]["tokens"]
            self.assertEqual(tokens["status"], "available")
            self.assertEqual(tokens["value"]["periods"]["all"]["totals"]["total_tokens"], 1000000)

    def test_disabled_source_still_stops_local_ledger(self):
        with tempfile.TemporaryDirectory() as tmp:
            config = isolated_config(tmp)
            config["preferences"] = {"disabled_sources": ["codex"]}
            config["disabled_sources"] = [name for name in ALL_SOURCES if name != "codex"]
            with patch("agent_meter.exchange_rates.exchange_rate",
                       return_value={"usd_cny": 7.25, "status": "fallback"}):
                snap = collect(config, now=NOW)
            codex = next(src for src in snap["sources"] if src["id"] == "codex")
            self.assertEqual(codex["metrics"]["tokens"]["reason"], "disabled_by_user")

    def test_minimax_multiple_accounts_and_regions(self):
        sessions = validate_sessions({"minimax_code": [
            {"label": "A", "region": "cn", "api_key": "key-a"},
            {"label": "B", "region": "global", "api_key": "key-b"},
        ]})
        self.assertEqual(sessions["minimax_code"][1]["region"], "global")
        payload = {"model_remains": [
            {"model_name": "general", "current_interval_remaining_percent": 80,
             "current_weekly_remaining_percent": 60, "current_weekly_status": 1,
             "end_time": (NOW + 3600) * 1000, "weekly_end_time": (NOW + 7 * 86400) * 1000}
        ]}
        origins = []

        def fake_get_json(url, key, timeout, headers=None):
            origins.append(url)
            return payload

        with patch("agent_meter.minimax.get_json", side_effect=fake_get_json), \
                patch.dict("os.environ", {"MINIMAX_TOKEN_PLAN_KEY": "ambient-secret"}):
            from agent_meter.minimax import collect_minimax
            cn = collect_minimax("unused", NOW, 5, "key-a", "cn", allow_env=False)
            global_one = collect_minimax("unused", NOW, 5, "key-b", "global", allow_env=False)
            with self.assertRaises(SourceError) as ctx:
                collect_minimax("unused", NOW, 5, None, None, allow_env=False)
            self.assertEqual(ctx.exception.code, "minimax_credential_not_connected")
            with self.assertRaises(SourceError) as ctx:
                collect_minimax("unused", NOW, 5, "key-a", "mars", allow_env=False)
            self.assertEqual(ctx.exception.code, "invalid_minimax_region")
        self.assertEqual(origins[0], "https://www.minimax.cn/v1/token_plan/remains")
        self.assertEqual(origins[1], "https://www.minimax.io/v1/token_plan/remains")
        self.assertEqual(cn["diagnostics"]["region"], "cn")
        self.assertEqual(global_one["diagnostics"]["region"], "global")
        self.assertEqual(cn["metrics"]["quota"]["value"][0]["remaining_percent"], 80)

    def test_minimax_missing_vault_credential_marker(self):
        with tempfile.TemporaryDirectory() as tmp:
            config = isolated_config(tmp)
            config["local_only"] = False
            config["web_sessions"] = {"minimax_code": [
                {"label": "Saved", "region": "cn", "api_key": "key-a"},
                {"label": "Missing", "region": "global", "credential_missing": "1"},
            ]}
            config["disabled_sources"] = [name for name in ALL_SOURCES if name != "minimax_code"]
            payload = {"model_remains": [
                {"model_name": "general", "current_interval_remaining_percent": 80,
                 "current_weekly_remaining_percent": 60, "current_weekly_status": 1,
                 "end_time": (NOW + 3600) * 1000, "weekly_end_time": (NOW + 7 * 86400) * 1000}
            ]}
            with patch("agent_meter.minimax.get_json", return_value=payload), \
                    patch("agent_meter.exchange_rates.exchange_rate",
                          return_value={"usd_cny": 7.25, "status": "fallback"}):
                snap = collect(config, now=NOW)
            first = next(src for src in snap["sources"] if src["id"] == "minimax_code")
            second = next(src for src in snap["sources"] if src["id"] == "minimax_code#2")
            self.assertEqual(first["account_label"], "Saved")
            self.assertEqual(first["metrics"]["quota"]["status"], "available")
            self.assertEqual(second["account_label"], "Missing")
            self.assertEqual(second["diagnostics"]["reason"], "minimax_vault_credential_missing")

    def test_claude_missing_file_on_windows_does_not_call_security(self):
        from agent_meter.claude_code import read_credentials
        with tempfile.TemporaryDirectory() as tmp, \
                patch("agent_meter.claude_code.sys.platform", "win32"), \
                patch("agent_meter.claude_code.subprocess.run") as run:
            with self.assertRaises(SourceError) as ctx:
                read_credentials(tmp, 5)
            self.assertEqual(ctx.exception.code, "claude_subscription_login_missing")
            run.assert_not_called()

    def test_shared_server_preferences_disabled_accounts(self):
        with tempfile.TemporaryDirectory() as tmp:
            service = SnapshotService(isolated_config(tmp), lambda config, now: sample_shared_snapshot(now), lambda: NOW)
            token = load_or_create_token(Path(tmp) / "api.token")
            server = make_server(service, token, 0)
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            url = "http://127.0.0.1:" + str(server.server_address[1])
            opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
            try:
                def put(body):
                    request = urllib.request.Request(
                        url + "/v1/preferences", data=json.dumps(body).encode(), method="PUT",
                        headers={"Content-Type": "application/json", "Authorization": "Bearer " + token})
                    return opener.open(request, timeout=3)
                with put({"disabled_sources": [], "disabled_accounts": ["zcode", "workbuddy"]}) as response:
                    saved = json.loads(response.read())
                self.assertEqual(saved["disabled_accounts"], ["workbuddy", "zcode"])
                self.assertEqual(service.config["preferences"]["disabled_accounts"], ["workbuddy", "zcode"])
                with self.assertRaises(urllib.error.HTTPError) as ctx:
                    put({"disabled_sources": [], "disabled_accounts": ["reset_forecast"]})
                self.assertEqual(ctx.exception.code, 400)
                with self.assertRaises(urllib.error.HTTPError) as ctx:
                    put({"disabled_sources": [], "disabled_accounts": ["unknown"]})
                self.assertEqual(ctx.exception.code, 400)
                # Older clients (no disabled_accounts) still get the exact old response shape.
                with put({"disabled_sources": ["claude"]}) as response:
                    self.assertEqual(json.loads(response.read()),
                                     {"disabled_sources": ["claude"], "low_resource_mode": False,
                                      "skip_ledgers_low_resource": []})
            finally:
                server.shutdown(); server.server_close(); thread.join()


class WindowsSharedServerTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.config = isolated_config(self.tmp.name)
        self.snapshot = sample_shared_snapshot(NOW)
        self.service = SnapshotService(self.config, lambda config, now: json.loads(json.dumps(self.snapshot)),
                                       lambda: NOW)
        self.token = load_or_create_token(Path(self.tmp.name) / "api.token")
        self.server = make_server(self.service, self.token, 0)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.url = "http://127.0.0.1:" + str(self.server.server_address[1])
        self.opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))

    def tearDown(self):
        self.server.shutdown(); self.server.server_close(); self.thread.join(); self.tmp.cleanup()

    def request(self, method, path, body=None):
        headers = {"Authorization": "Bearer " + self.token}
        data = None
        if body is not None:
            data = json.dumps(body).encode("utf-8")
            headers["Content-Type"] = "application/json"
        request = urllib.request.Request(self.url + path, data=data, method=method, headers=headers)
        return self.opener.open(request, timeout=10)

    def test_shared_routes_serve_snapshot_and_companions(self):
        with self.assertRaises(urllib.error.HTTPError) as ctx:
            self.opener.open(urllib.request.Request(self.url + "/v1/snapshot/cached"), timeout=5)
        self.assertEqual(ctx.exception.code, 401)
        with self.assertRaises(urllib.error.HTTPError) as ctx:
            self.request("GET", "/v1/snapshot/cached")
        self.assertEqual(ctx.exception.code, 404)
        with self.request("POST", "/v1/refresh") as response:
            fresh = json.loads(response.read())
        self.assertEqual(fresh["schema_version"], SCHEMA_VERSION)
        codex = next(src for src in fresh["sources"] if src["id"] == "codex")
        self.assertEqual(codex["metrics"]["quota"]["value"][0]["remaining_percent"], 73)
        with self.request("GET", "/v1/snapshot/cached") as response:
            cached = json.loads(response.read())
        self.assertEqual(cached["schema_version"], SCHEMA_VERSION)
        self.assertTrue(cached["served_from_cache"])
        with self.request("GET", "/v1/activity") as response:
            activity = json.loads(response.read())
        self.assertIn("activities", activity)
        self.assertIn("sources_meta", activity)
        with self.request("GET", "/v1/prices/USD") as response:
            prices = json.loads(response.read())
        self.assertEqual(prices["currency"], "USD")
        self.assertEqual(prices["file_status"], "missing")
        self.assertIn("gpt-5.3-codex", prices["default_patterns"])
        self.assertIn("gpt-5.3-codex", prices["models"])
        with self.request("GET", "/v1/sync/history") as response:
            history = json.loads(response.read())
        self.assertIn("remote_quota", history)
        self.assertIn("devices", history)
        with self.request("GET", "/v1/budget") as response:
            budget = json.loads(response.read())
        self.assertIn(budget["status"], {"ok", "not_collected"})
        # POST routes that take no body reject unexpected payloads.
        with self.assertRaises(urllib.error.HTTPError) as ctx:
            self.request("POST", "/v1/refresh", body={})
        self.assertEqual(ctx.exception.code, 400)

    def test_price_file_status_detects_invalid_saved_prices(self):
        from agent_meter.prices import price_file_status
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.assertEqual(price_file_status(root), "missing")
            (root / "prices.json").write_text(json.dumps(
                {"currency": "USD", "models": {"gpt-5.3-codex": {
                    "input": 1, "cache_read": 0.1, "cache_write": 0, "output": 2}}}), encoding="utf-8")
            self.assertEqual(price_file_status(root), "ok")
            (root / "prices.json").write_text(json.dumps(
                {"currency": "USD", "models": {}, "aliases": {}, "peak_multipliers": {}}), encoding="utf-8")
            self.assertEqual(price_file_status(root), "ok")
            (root / "prices.json").write_text(json.dumps(
                {"currency": "USD", "models": {"x": {"input": 1}}}), encoding="utf-8")
            self.assertEqual(price_file_status(root), "invalid")
            (root / "prices.json").write_text("{not json", encoding="utf-8")
            self.assertEqual(price_file_status(root), "invalid")


if __name__ == "__main__":
    unittest.main()
