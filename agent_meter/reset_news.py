"""Reset news for vendors other than Codex.

The Codex trackers feed the forecast and its history. This module carries what
other vendors announce about their own limit resets (Anthropic resets Claude
Code limits for everyone, hands out banked resets, changes limits), read from
public announcement trackers. It is news, not a prediction: nothing here writes
an account's ``reset_time`` or raises a notification, and no local data is sent.

A feed adapter turns one tracker's catalogue into events of one shape; new
vendors and trackers plug in by adding an adapter to ``FEEDS`` and a fetcher.
"""

from .forecast_sites import JSON_HEADERS, _stamp, _text, _url
from .model import SourceError
from .transport import get_json

NEWS_LIMIT = 40
PER_PROVIDER_LIMIT = 30
# Vendors with a dedicated forecast source elsewhere in the app are not repeated as news.
OWN_SOURCES = {"codex"}
KINDS = ("reset", "banked", "policy")

FEEDS = {
    "claude_resets": {"name": "Claude Resets", "site": "https://claude-resets.com/",
                      "url": "https://claude-resets.com/api/resets"},
}


def _kind(raw_kind, reset_type):
    """reset / banked / policy, or the tracker's own word when it is something else."""
    kind = (_text(raw_kind, 20) or "").lower().replace(" ", "_")
    flavour = (_text(reset_type, 20) or "").lower()
    if "banked" in kind or "banked" in flavour:
        return "banked"
    return kind or "event"


def _event(provider, raw, feed):
    if not isinstance(raw, dict):
        return None
    announced = _stamp(raw.get("date"))
    post_id = _text(str(raw.get("id")), 40) if raw.get("id") is not None else None
    if announced is None or not post_id:
        return None
    return {"id": provider + ":" + post_id, "post_id": post_id, "provider": provider,
            "kind": _kind(raw.get("kind"), raw.get("resetType")), "reset_type": _text(raw.get("resetType"), 20),
            "announced_at": announced, "usable_until": _stamp(raw.get("usableUntil")),
            "scope": _text(raw.get("scope"), 24), "summary": _text(raw.get("note")),
            "url": _url(raw.get("url")), "verification": _text(raw.get("verification"), 20),
            "sources": [feed]}


def _provider_row(key, raw, events):
    resets = [event for event in events if event["kind"] == "reset"]
    banked = [event for event in events if event["kind"] == "banked"]
    newest = lambda rows: max(rows, key=lambda e: e["announced_at"]["epoch_seconds"])["announced_at"] if rows else None
    return {"name": _text(raw.get("name"), 40) or key, "product": _text(raw.get("product"), 40),
            "account": _text(raw.get("account"), 40), "account_url": _url(raw.get("accountUrl")),
            "events": len(events), "resets": len(resets), "banked": len(banked),
            "last_reset_at": newest(resets), "last_banked_at": newest(banked)}


def normalize_claude_resets(payload, now):
    """The tracker's live catalogue: ``{"providers": {name: {..., "events": [...]}}}``."""
    providers = payload.get("providers") if isinstance(payload, dict) else None
    if not isinstance(providers, dict):
        raise SourceError("unsupported_news_contract")
    events, summary = [], {}
    for key, raw in providers.items():
        if not isinstance(key, str) or not isinstance(raw, dict) or key in OWN_SOURCES:
            continue
        if not isinstance(raw.get("events"), list):
            raise SourceError("unsupported_news_contract")
        rows = [event for event in (_event(key[:20], item, "claude_resets") for item in raw["events"]) if event]
        rows.sort(key=lambda e: e["announced_at"]["epoch_seconds"], reverse=True)
        events.extend(rows[:PER_PROVIDER_LIMIT])
        summary[key[:20]] = _provider_row(key, raw, rows)
    if not events:
        raise SourceError("unsupported_news_contract")
    return {"events": events, "providers": summary}


NORMALIZERS = {"claude_resets": normalize_claude_resets}


def merge_news(per_feed):
    """One list for every feed, deduplicated by (provider, post), newest first."""
    merged, providers = {}, {}
    for feed in per_feed.values():
        for event in feed.get("events") or []:
            entry = merged.get(event["id"])
            if entry is None:
                merged[event["id"]] = dict(event)
                continue
            entry["sources"] = sorted(set(entry["sources"] + event["sources"]))
            for name in ("summary", "url", "scope", "usable_until", "reset_type", "verification"):
                if entry.get(name) in (None, {}):
                    entry[name] = event.get(name)
        for key, row in (feed.get("providers") or {}).items():
            providers.setdefault(key, row)
    events = sorted(merged.values(), key=lambda e: e["announced_at"]["epoch_seconds"], reverse=True)
    return {"events": events[:NEWS_LIMIT], "providers": providers}


def default_news_fetchers():
    def feed(key):
        def run(now):
            return NORMALIZERS[key](get_json(FEEDS[key]["url"], headers=JSON_HEADERS, timeout=25), now)
        return run
    return {key: feed(key) for key in FEEDS}
