"""Claude Code subscription windows through its own OAuth login, read-only.

The access token comes from Claude Code's Keychain item (or the Linux-style
~/.claude/.credentials.json) and is used only in memory. It is never
refreshed here: refreshing would rotate Claude Code's own login. An expired
token is reported as not connected until Claude Code itself renews it.
Contract follows CodexBar b0aa7fe ClaudeOAuthUsageFetcher (MIT).
"""
import json
import re
import subprocess
import sys
from pathlib import Path

from .claude_resets import BLOCK_KEY, QUERY, normalize_reset_cards
from .model import SourceError, account_key, metric, number, source, timestamp
from .transport import MAX_BODY, get_json

KEYCHAIN_SERVICE = "Claude Code-credentials"
USAGE_URL = "https://api.anthropic.com/api/oauth/usage"
WEB_API = "https://claude.ai/api"
ORG_ID = re.compile(r"^[0-9a-fA-F-]{8,64}$")
# Window keys in the usage response and their lengths in minutes.
WINDOWS = [("five_hour", 300), ("seven_day", 10080), ("seven_day_opus", 10080),
           ("seven_day_sonnet", 10080), ("seven_day_oauth_apps", 10080)]
SECURITY_ITEM_NOT_FOUND = 44
# A server that stops accepting the stored-resets parameter must not take the quota down with it.
PARAM_REFUSED = {"http_400", "http_404", "http_422"}


def read_credentials(home, timeout, security="/usr/bin/security", credential_path=None):
    path = Path(credential_path) if credential_path is not None else Path(home) / ".claude/.credentials.json"
    if path.is_file():
        if path.stat().st_size > MAX_BODY:
            raise SourceError("invalid_claude_credentials")
        raw = path.read_bytes()
    elif credential_path is not None:
        # 显式指定文件时不回退到 macOS 钥匙串，避免文件消失时执行错误的平台命令。
        raise SourceError("claude_subscription_login_missing")
    elif sys.platform != "darwin":
        # 非 macOS 没有钥匙串命令行；只认 Claude Code 自己的凭据文件。
        raise SourceError("claude_subscription_login_missing")
    else:
        try:
            # macOS asks the user once; the secret only travels over this pipe.
            result = subprocess.run([security, "find-generic-password", "-s", KEYCHAIN_SERVICE, "-w"],
                                    stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                    stdin=subprocess.DEVNULL, timeout=timeout, check=False)
        except subprocess.TimeoutExpired:
            raise SourceError("claude_keychain_timeout") from None
        except OSError:
            raise SourceError("claude_keychain_unavailable") from None
        if result.returncode == SECURITY_ITEM_NOT_FOUND:
            # No claude.ai login: e.g. Claude Code runs on API keys / custom providers.
            raise SourceError("claude_subscription_login_missing")
        if result.returncode:
            raise SourceError("claude_keychain_denied")
        raw = result.stdout
    try:
        data = json.loads(raw)
    except (ValueError, UnicodeDecodeError):
        raise SourceError("invalid_claude_credentials") from None
    oauth = data.get("claudeAiOauth") if isinstance(data, dict) else None
    if not isinstance(oauth, dict) or not isinstance(oauth.get("accessToken"), str) or not oauth["accessToken"]:
        raise SourceError("claude_not_logged_in")
    return oauth


def reset_cards_metric(payload, now, how, out):
    """Stored "limit resets". A broken block only costs this metric, never the quota windows.

    ``how`` is how the usage was asked for: "requested" (web routes append
    ``?cedar_ember=1``), "rejected" (the server refused that parameter, so the
    plain URL was used) or "unavailable" (the Claude Code OAuth route, which
    has no known way to ask).
    """
    block = payload.get(BLOCK_KEY)
    if isinstance(block, dict):
        try:
            return metric(normalize_reset_cards(block, now))
        except SourceError as error:
            out["status"] = "partial"
            out["diagnostics"]["reset_cards_error"] = error.code
            return metric(status="error", reason=error.code)
    if how == "unavailable":
        return metric(status="not_connected", reason="claude_reset_cards_need_web_session")
    return metric(status="not_provided",
                  reason="claude_reset_cards_param_rejected" if how == "rejected" else "claude_reset_cards_not_returned")


def normalize_claude(payload, oauth, now, resets="unavailable"):
    if not isinstance(payload, dict):
        raise SourceError("unsupported_claude_usage_contract")
    out = source("claude", "account", now)
    quotas, window_resets = [], []
    for key, minutes in WINDOWS:
        window = payload.get(key)
        if window is None:
            continue
        if not isinstance(window, dict):
            raise SourceError("invalid_claude_window")
        if window.get("utilization") is None:
            continue
        used = number(window["utilization"])
        reset = timestamp(window["resets_at"]) if window.get("resets_at") else None
        quotas.append({"bucket": key, "used_percent": used, "remaining_percent": max(0, 100 - used),
                       "window_minutes": minutes, "resets_at": reset})
        if reset is not None:
            window_resets.append({"bucket": key, "resets_at": reset})
    if not quotas:
        raise SourceError("claude_usage_windows_missing")
    out["metrics"]["quota"] = metric(quotas)
    out["metrics"]["reset_time"] = metric(window_resets or None)
    out["metrics"]["reset_cards"] = reset_cards_metric(payload, now, resets, out)
    plan = oauth.get("subscriptionType")
    if isinstance(plan, str) and len(plan) < 40:
        out["subscription"] = {"plan": plan}
    extra = payload.get("extra_usage")
    # Units of extra-usage credits are not established; expose only the switch.
    out["diagnostics"]["extra_usage_enabled"] = extra.get("is_enabled") if isinstance(extra, dict) else None
    out["diagnostics"]["transport"] = "claude_code_oauth_usage"
    return out


def collect_claude(home, now, timeout=20, credential_path=None):
    oauth = read_credentials(home, max(timeout, 30), credential_path=credential_path)
    expires = oauth.get("expiresAt")
    if isinstance(expires, (int, float)) and not isinstance(expires, bool) and expires / 1000 <= now:
        raise SourceError("claude_token_expired")
    payload = get_json(USAGE_URL, oauth["accessToken"], timeout,
                       headers={"anthropic-beta": "oauth-2025-04-20", "User-Agent": "claude-code/2.1.0"})
    return normalize_claude(payload, oauth, now)


def pick_organization(orgs):
    """Personal chat organization first, as the claude.ai app does."""
    if not isinstance(orgs, list):
        raise SourceError("unsupported_claude_web_contract")
    valid = [o for o in orgs if isinstance(o, dict) and isinstance(o.get("uuid"), str) and ORG_ID.match(o["uuid"])]
    caps = lambda o: {str(c).lower() for c in o.get("capabilities") or [] if isinstance(c, str)}
    chosen = (next((o for o in valid if "chat" in caps(o)), None)
              or next((o for o in valid if caps(o) != {"api"}), None))
    if chosen is None:
        raise SourceError("claude_web_no_organization")
    return chosen


def collect_claude_web(session, now, timeout=20):
    """claude.ai website login (the same account the Claude desktop app uses)."""
    cookie = (session or {}).get("cookie")
    if not cookie or "sessionKey=" not in cookie:
        raise SourceError("web_session_missing")
    headers = {"Cookie": cookie, "User-Agent": session.get("user_agent") or "Mozilla/5.0",
               "Referer": "https://claude.ai/settings/usage"}
    org = pick_organization(get_json(WEB_API + "/organizations", timeout=timeout, headers=headers))
    url = WEB_API + "/organizations/" + org["uuid"] + "/usage"
    resets = "requested"
    try:
        payload = get_json(url + "?" + QUERY, timeout=timeout, headers=headers)
    except SourceError as error:
        if error.code not in PARAM_REFUSED:
            raise
        # The quota windows matter more than the stored resets: retry plain.
        resets = "rejected"
        payload = get_json(url, timeout=timeout, headers=headers)
    out = normalize_claude(payload, {}, now, resets)
    out["account_key"] = account_key("claude", org["uuid"])
    out["diagnostics"]["transport"] = "claude_ai_web_session"
    return out
