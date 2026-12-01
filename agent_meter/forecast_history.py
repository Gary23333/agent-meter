"""Reset history events: announcements and landings are different facts.

Tibo's posts are mostly announcements ("Global reset tomorrow around 4pm PST")
that land hours later, or banked-reset grants. A post that merely announces a
reset is not evidence that one happened, so every event carries ``landing``:

* ``observed``: the site (or its operator) saw a reset take effect;
* ``verified``: it sits in the site's own verified archive;
* ``pending``: announced, awaiting verification;
* ``unknown``: the site says nothing either way.

Only ``observed`` and ``verified`` resets count as landings. Announcements,
observed landing time and the official window stay three separate facts.
"""

from .forecast_sites import _stamp, _text, _url, _machine_window
from .model import SourceError

HISTORY_LIMIT = 40
LANDED = ("observed", "verified")
# Best evidence wins when two sites report the same post differently.
LANDING_RANK = {"unknown": 0, "pending": 1, "verified": 2, "observed": 3}
LANDING_WINDOW_SECONDS = 86400


def _epoch(stamp):
    value = stamp.get("epoch_seconds") if isinstance(stamp, dict) else stamp
    return float(value) if isinstance(value, (int, float)) and not isinstance(value, bool) else None


def landing_state(event):
    """What the site says about whether this reset took effect.

    Reads the vocabulary of the radar timeline (``observation_result``,
    ``reset_verification_status``, ``source``); a site that says nothing is
    ``unknown``, never a landing.
    """
    if event.get("observation_result") == "reset_observed" or event.get("source") in ("observed", "operator-observed"):
        return "observed"
    if event.get("source") == "archive":
        return "verified"
    if event.get("reset_verification_status") == "pending" or event.get("observation_result") == "unknown":
        return "pending"
    return "unknown"


def normalize_history(key, payload):
    events = payload.get("events") if isinstance(payload, dict) else payload
    if not isinstance(events, list):
        raise SourceError("unsupported_history_contract")
    out = []
    for event in events:
        if not isinstance(event, dict):
            continue
        announced = _stamp(event.get("announced_at"))
        # Tweet ids are the only key the three sites genuinely share.
        if event.get("id") is None or announced is None:
            continue
        out.append({"post_id": _text(str(event.get("id")), 40),
                    "kind": _text(event.get("kind") or event.get("group") or event.get("type"), 30),
                    "reset_kind": _text(event.get("reset_kind"), 12),
                    "announced_at": announced,
                    "effective_at": _stamp(event.get("effective_at")),
                    "official_window": _machine_window(event.get("official_window")),
                    "scope": _text(event.get("scope"), 20),
                    "confidence": _text(event.get("confidence"), 20),
                    "confirmed": event.get("confirmed") if isinstance(event.get("confirmed"), bool) else None,
                    "banked_grant": event.get("banked_grant") if isinstance(event.get("banked_grant"), bool) else None,
                    "landing": landing_state(event),
                    "summary": _text(event.get("summary")),
                    "url": _url(event.get("source_url") or event.get("url")),
                    "sources": [key]})
    if not out:
        raise SourceError("unsupported_history_contract")
    return out


def merge_history(per_source):
    merged = {}
    for events in per_source.values():
        for event in events:
            entry = merged.get(event["post_id"])
            if entry is None:
                merged[event["post_id"]] = dict(event)
                continue
            entry["sources"] = sorted(set(entry["sources"] + event["sources"]))
            # Announcement time and observed-landing time are different facts; keep both.
            for name in ("effective_at", "official_window", "summary", "confidence", "scope",
                         "confirmed", "banked_grant", "reset_kind", "url"):
                if entry.get(name) in (None, {}):
                    entry[name] = event.get(name)
            if LANDING_RANK.get(event.get("landing"), 0) > LANDING_RANK.get(entry.get("landing"), 0):
                entry["landing"] = event["landing"]
            if event["announced_at"]["epoch_seconds"] < entry["announced_at"]["epoch_seconds"]:
                entry["announced_at"] = event["announced_at"]
    out = sorted(merged.values(), key=lambda e: e["announced_at"]["epoch_seconds"], reverse=True)
    return out[:HISTORY_LIMIT]


def is_landing(event):
    """A confident global reset that the sites saw take effect."""
    return (isinstance(event, dict) and event.get("kind") == "reset"
            and event.get("confidence") in ("high", "medium") and event.get("landing") in LANDED)


def recent_landing(forecast, now, within=LANDING_WINDOW_SECONDS):
    """The newest landed reset announced within ``within`` seconds, else None.

    The newest *landed* reset is what counts: a banked-reset post or a fresh
    announcement sitting above it in the list does not hide it. The pet, the
    notifier and the landing ledger all use this one rule.
    """
    events = forecast.get("history_events") if isinstance(forecast, dict) \
        and isinstance(forecast.get("history_events"), list) else []
    for event in events:
        if not is_landing(event):
            continue
        at = _epoch(event.get("announced_at"))
        if at is None or at > now:
            continue
        return event if now - at < within else None
    return None


def landed_posts(events):
    """Post ids of every reset the sites saw take effect."""
    return {event.get("post_id") for event in events or [] if is_landing(event) and event.get("post_id")}
