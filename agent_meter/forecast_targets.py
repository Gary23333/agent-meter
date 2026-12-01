"""Countdown targets: announced reset windows and the sites' usual announcement hours.

A promise with a machine-readable window becomes a countdown. A promise without
one stays a banner: no seconds are invented for it, the same rule that keeps
day-precision renewals from getting a seconds counter.
"""

import re
from datetime import datetime, timedelta, timezone

from .model import timestamp

# An announced window that has passed keeps saying "waiting for it to land" for
# this long; after that the announcement is stale rather than pending.
ELAPSED_GRACE_SECONDS = 12 * 3600
UTC_NAMES = {"UTC", "GMT", "Z"}
STATUS_ID = re.compile(r"/status/(\d{5,25})")


def promise_post_id(url):
    """The X post an announcement came from, so a landing of that post can retire its countdown."""
    match = STATUS_ID.search(url or "")
    return match.group(1) if match else None


def promises(rows):
    """A promise without a machine-readable clock becomes a banner, never a target."""
    out = []
    for row in rows:
        promise = row.get("promise")
        if not isinstance(promise, dict):
            continue
        out.append({"source": row["source"], "name": row["name"], "label": promise.get("label"),
                    "quote": promise.get("quote"), "url": promise.get("url"), "at": promise.get("at"),
                    "has_clock": bool(promise.get("has_clock")) or promise.get("close_at") is not None,
                    "floor_percent": promise.get("floor_percent"),
                    "open_at": promise.get("open_at"), "close_at": promise.get("close_at"),
                    "target_at": promise.get("target_at"), "target_kind": promise.get("target_kind"),
                    "time_zone": promise.get("time_zone"), "signal": promise.get("signal"),
                    "basis": promise.get("basis", "third_party_promise_overlay")})
    return out


def announced_band(promise):
    """The window in which an announced reset is expected to land.

    A site that gives a focal instant with ``target_kind == "center"`` ("around
    4pm") means a window centred on it, so it opens as far before the focal
    instant as it closes after. The site's own start is usually just the time of
    the announcement, which would call the window "open" for a day.
    """
    close, target, start = promise.get("close_at"), promise.get("target_at"), promise.get("open_at")
    if close is None:
        close = target       # a bare instant means "by then"
    if close is None:
        return None
    end = close["epoch_seconds"]
    opens, basis = start, "site_declared"
    if target is not None and promise.get("target_kind") == "center" and target["epoch_seconds"] < end:
        opens = timestamp(2 * target["epoch_seconds"] - end)
        basis = "target_center_symmetric"
    if opens is not None and opens["epoch_seconds"] > end:
        opens = None
    return {"open_at": opens, "close_at": close, "target_at": target, "band_basis": basis}


def _next_hour_window(start_hour, end_hour, now):
    """Announcement hours repeat daily; the target is the next occurrence."""
    if not isinstance(start_hour, int) or isinstance(start_hour, bool) or \
            not isinstance(end_hour, int) or isinstance(end_hour, bool) or end_hour <= start_hour:
        return None
    current = datetime.fromtimestamp(now, timezone.utc)
    open_at = current.replace(minute=0, second=0, microsecond=0) + timedelta(hours=start_hour - current.hour)
    if open_at <= current:
        open_at += timedelta(days=1)
    return {"open_at": timestamp(open_at.timestamp()),
            "close_at": timestamp((open_at + timedelta(hours=end_hour - start_hour)).timestamp())}


def fill_target(target, now):
    """Seconds left to each edge and the state. Label-only and unclocked promises keep seconds null."""
    for edge in ("open", "close", "target"):
        stamp = target.get(edge + "_at")
        target["seconds_remaining_" + edge] = None if not stamp else round(stamp["epoch_seconds"] - now, 1)
    close = target.get("close_at")
    if target.get("precision") != "window" or not close:
        target["state"] = "no_clock" if target["kind"] == "promised_reset" else "label_only"
    elif close["epoch_seconds"] < now:
        target["state"] = "elapsed_awaiting_landing"
    elif target.get("open_at") and target["open_at"]["epoch_seconds"] <= now:
        target["state"] = "inside_window"
    else:
        target["state"] = "upcoming"
    return target


def lapsed(target, now):
    """An announced window that closed long ago and never landed in what we can see."""
    close = target.get("close_at")
    return (target.get("kind") == "promised_reset" and target.get("precision") == "window" and bool(close)
            and now - close["epoch_seconds"] > ELAPSED_GRACE_SECONDS)


def _typical_pair(window, now):
    zone = (window.get("timezone") or "UTC").strip().upper()
    if zone not in UTC_NAMES:
        # Hours in another zone are not read as UTC; the label still shows.
        return None
    return _next_hour_window(window.get("start_hour"), window.get("end_hour"), now)


def countdown_targets(rows, now):
    targets = []
    promised = {}
    for item in promises(rows):
        if not item.get("has_clock"):
            continue
        band = announced_band(item)
        if band is None:
            continue
        key = (band["close_at"]["epoch_seconds"], (band["target_at"] or {}).get("epoch_seconds"))
        entry = promised.get(key)
        if entry is not None:
            if item["source"] not in entry["sources"]:
                entry["sources"].append(item["source"])
            continue
        entry = dict(band, kind="promised_reset", precision="window",
                     label=item["label"] or "Tibo announced a reset with a time",
                     target_kind=item.get("target_kind"), time_zone=item.get("time_zone"), signal=item.get("signal"),
                     sources=[item["source"]], quote=item["quote"], url=item["url"], basis=item["basis"],
                     post_id=promise_post_id(item["url"]))
        promised[key] = entry
        targets.append(entry)
    windows = {}
    for row in rows:
        window = row.get("typical_window") or {}
        pair = _typical_pair(window, now)
        if not pair:
            if window.get("label"):
                targets.append({"kind": "typical_window", "precision": "label_only",
                                "label": window["label"], "open_at": None, "close_at": None,
                                "timezone": window.get("timezone"), "sources": [row["source"]],
                                "quote": None, "url": None, "basis": "announcement_hour_cluster"})
            continue
        key = (pair["open_at"]["epoch_seconds"], pair["close_at"]["epoch_seconds"])
        entry = windows.setdefault(key, dict(pair, kind="typical_window", precision="window",
                                            label="公告常见时段 " + (window.get("label") or ""),
                                            timezone=window.get("timezone"), sources=[], quote=None, url=None,
                                            basis="announcement_hour_cluster"))
        entry["sources"].append(row["source"])
    targets.extend(windows.values())
    for target in targets:
        fill_target(target, now)
    targets = [target for target in targets if not lapsed(target, now)]
    targets.sort(key=lambda t: (t["kind"] != "promised_reset",
                                (t.get("close_at") or {}).get("epoch_seconds") or float("inf")))
    return targets


def refresh_forecast_countdowns(snapshot, now):
    """Recount the window countdowns on every read, like renewals."""
    for src in snapshot.get("sources", []):
        item = (src.get("metrics") or {}).get("known_reset_countdown") or {}
        value = item.get("value")
        if not isinstance(value, dict):
            continue
        targets = [fill_target(target, now) for target in value.get("targets", [])]
        value["targets"] = [target for target in targets if not lapsed(target, now)]
        if not value["targets"]:
            item.update({"status": "not_provided", "value": None, "reason": "no_machine_readable_reset_time"})
    return snapshot
