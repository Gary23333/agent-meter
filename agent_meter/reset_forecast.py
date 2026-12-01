"""Global Codex reset forecasts from independent trackers, plus other vendors' reset news.

A "Tibo reset" is a global limit reset with no fixed schedule. It is a different
event class from the account's own 5-hour / weekly windows, so it never writes
`reset_time` and never joins an account card.

This module orchestrates; the pieces live next to it:

* ``forecast_sites``   one adapter per tracker site, units explicit per field
* ``forecast_pool``    weights and the weighted median over the published answers
* ``forecast_targets`` announced windows and the usual announcement hours
* ``forecast_history`` events, and the one rule for "a reset has landed"
* ``reset_news``       other vendors' reset announcements

Every source keeps its own state (last good reading, failures, when to try
again). A dead tracker is probed with back-off instead of on every snapshot, a
failed refresh keeps the last good reading as ``stale`` instead of dropping it,
and history is never wiped by a refresh that did not fetch it.
"""

import json
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from .forecast_history import (HISTORY_LIMIT, landed_posts, merge_history, normalize_history,  # noqa: F401
                               recent_landing)
from .forecast_pool import (CALIBRATION_WEIGHT, CONFIDENCE_WEIGHT, FRESH_MID_HOURS, FRESH_NEAR_HOURS,  # noqa: F401
                            MAX_SOURCE_AGE_HOURS, UNKNOWN_CONFIDENCE_WEIGHT, combine, pooled_value, score_source,
                            weighted_median)
from .forecast_sites import (HTML_HEADERS, JSON_HEADERS, NORMALIZERS, SOURCES, SUMMARY_LIMIT, USER_AGENT,  # noqa: F401
                             _fraction, _fraction_pair, _integer, _machine_window, _number, _pair, _percent, _stamp,
                             _text, _url, default_fetchers, error_row, normalize_codex_reset,
                             normalize_codexreset_org, normalize_willreset)
from .forecast_targets import (ELAPSED_GRACE_SECONDS, announced_band, countdown_targets, fill_target,  # noqa: F401
                               promises, refresh_forecast_countdowns)
from .model import SourceError, metric, source, timestamp
from .reset_news import FEEDS as NEWS_FEEDS, default_news_fetchers, merge_news

CACHE_NAME = "reset-forecast.json"
CACHE_SCHEMA = 2
REFRESH_MINUTES = 45
# A source that just failed is retried after this, then 2x, 4x... up to the normal refresh.
RETRY_MINUTES = 5
STORED_HISTORY = 60

DISCLAIMER = "第三方独立统计，与 OpenAI 无关；官方从未保证未来会重置，也不是你的账户周期时钟。"

# Names the earlier single-file module exposed.
_fill_seconds = fill_target
_error_row = error_row


# ------------------------------------------------------------------ per-source state

def _new_task(kind):
    return {"kind": kind, "value": None, "ok_at": None, "attempt_at": None, "failures": 0, "error": None,
            "history": None, "history_at": None, "history_error": None}


def _number_or_none(value):
    return float(value) if isinstance(value, (int, float)) and not isinstance(value, bool) else None


def _clean_task(raw):
    if not isinstance(raw, dict) or raw.get("kind") not in ("forecast", "news"):
        return None
    task = _new_task(raw["kind"])
    for name in ("ok_at", "attempt_at", "history_at"):
        task[name] = _number_or_none(raw.get(name))
    failures = raw.get("failures")
    task["failures"] = failures if isinstance(failures, int) and not isinstance(failures, bool) and failures >= 0 else 0
    task["value"] = raw["value"] if isinstance(raw.get("value"), dict) else None
    task["history"] = raw["history"] if isinstance(raw.get("history"), list) else None
    for name in ("error", "history_error"):
        task[name] = raw[name] if isinstance(raw.get(name), str) else None
    return task


def _from_legacy(data):
    """The first layout kept all rows under one throttle; convert it rather than discard it."""
    saved, history = data["saved_at"], data.get("history") if isinstance(data.get("history"), dict) else {}
    tasks = {}
    for row in data["rows"]:
        key = row.get("source") if isinstance(row, dict) else None
        if key not in SOURCES:
            continue
        ok = row.get("status") == "available"
        events = history.get(key) if isinstance(history.get(key), list) and history.get(key) else None
        tasks[key] = {"kind": "forecast", "value": row if ok else None, "ok_at": saved if ok else None,
                      "attempt_at": saved, "failures": 0 if ok else 1, "error": None if ok else row.get("reason"),
                      "history": events, "history_at": saved if events else None, "history_error": None}
    return tasks


def read_cache(path):
    try:
        # 缓存以 UTF-8 写入，Windows 的系统默认编码不一定是 UTF-8。
        data = json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    if not isinstance(data, dict):
        return None
    if data.get("schema") == CACHE_SCHEMA and isinstance(data.get("tasks"), dict):
        tasks = {key: task for key, task in ((k, _clean_task(v)) for k, v in data["tasks"].items()) if task}
        return {"tasks": tasks}
    if isinstance(data.get("rows"), list) and isinstance(data.get("saved_at"), (int, float)):
        return {"tasks": _from_legacy(data)}
    return None


def _write_cache(path, tasks, now):
    from .collector import atomic_json
    atomic_json(Path(path), {"schema": CACHE_SCHEMA, "saved_at": now, "tasks": tasks})


def _retry_seconds(failures, refresh_seconds):
    return min(RETRY_MINUTES * 60 * 2 ** max(failures - 1, 0), refresh_seconds)


def _wait_seconds(task, refresh_seconds):
    failures = task.get("failures") or 0
    return refresh_seconds if not failures else _retry_seconds(failures, refresh_seconds)


def _due(task, now, refresh_seconds):
    if not task or task.get("attempt_at") is None:
        return True
    elapsed = now - task["attempt_at"]
    # A clock that moved backwards must not freeze a source until it catches up.
    return elapsed < -60 or elapsed >= _wait_seconds(task, refresh_seconds)


def _fail(task, error):
    task["failures"] = (task.get("failures") or 0) + 1
    task["error"] = error.code if isinstance(error, SourceError) else error


def _attempt_forecast(key, adapter, previous, now):
    """One live reading of one tracker; it never raises, a failure becomes state."""
    task = dict(previous or _new_task("forecast"))
    task["attempt_at"] = now
    try:
        row = adapter["forecast"](now)
        row.update({"status": "available", "reason": None, "provenance": SOURCES[key]["forecast"],
                    "observed_at": timestamp(now)})
        task.update(value=row, ok_at=now, failures=0, error=None)
    except SourceError as error:
        _fail(task, error)
    except Exception:
        _fail(task, "unexpected_forecast_shape")
    load = adapter.get("history")
    if load and not task["failures"]:
        # A refresh that fails to read history keeps the history it already had.
        try:
            task.update(history=load()[:STORED_HISTORY], history_at=now, history_error=None)
        except SourceError as error:
            task["history_error"] = error.code
        except Exception:
            task["history_error"] = "unexpected_history_shape"
    return task


def _attempt_news(key, run, previous, now):
    task = dict(previous or _new_task("news"))
    task["attempt_at"] = now
    try:
        task.update(value=run(now), ok_at=now, failures=0, error=None)
    except SourceError as error:
        _fail(task, error)
    except Exception:
        _fail(task, "unexpected_news_shape")
    return task


def _health(task, now, refresh_seconds):
    attempt = task.get("attempt_at")
    return {"failures": task.get("failures") or 0,
            "last_ok_at": timestamp(task["ok_at"]) if task.get("ok_at") is not None else None,
            "last_attempt_at": timestamp(attempt) if attempt is not None else None,
            "next_try_at": timestamp(attempt + _wait_seconds(task, refresh_seconds)) if attempt is not None else None,
            "last_error": task.get("error")}


def _forecast_row(key, task, now, refresh_seconds):
    """The row the reader sees: live, kept-stale after a failed refresh, or an error."""
    value = task.get("value") if task else None
    failures = (task or {}).get("failures") or 0
    ok_at = (task or {}).get("ok_at")
    if value is not None and not failures:
        row = dict(value)
    elif value is not None and ok_at is not None and now - ok_at <= MAX_SOURCE_AGE_HOURS * 3600:
        # The last good reading beats no reading; its age lowers its weight.
        row = dict(value, status="stale", reason=task.get("error"))
    else:
        row = error_row(key, (task or {}).get("error") or "not_read_yet")
    row["health"] = _health(task or _new_task("forecast"), now, refresh_seconds)
    return row


def _news_value(tasks, feeds, now, refresh_seconds):
    merged = merge_news({key: tasks[key]["value"] for key in feeds if tasks.get(key) and tasks[key].get("value")})
    rows = []
    for key in feeds:
        task = tasks.get(key) or _new_task("news")
        failures = task.get("failures") or 0
        ok = task.get("value") is not None
        rows.append({"source": key, "name": NEWS_FEEDS[key]["name"], "site": NEWS_FEEDS[key]["site"],
                     "status": "available" if ok and not failures else ("stale" if ok else "error"),
                     "reason": task.get("error") if failures else None,
                     "observed_at": timestamp(task["ok_at"]) if task.get("ok_at") is not None else None,
                     "health": _health(task, now, refresh_seconds)})
    return {"basis": "third_party_announcements", "events": merged["events"], "providers": merged["providers"],
            "feeds": rows}


# ------------------------------------------------------------------ collection

def collect_reset_forecast(now=None, fetchers=None, cache_path=None, refresh_minutes=REFRESH_MINUTES,
                           manual_store_path=None, news_fetchers=None, news_enabled=True):
    """Read what is due, reuse what is not, and pool the published answers.

    ``fetchers`` replaces the real trackers (tests, Windows); supplying it also
    means no news feed is read unless ``news_fetchers`` is given too.
    """
    now = time.time() if now is None else now
    out = source("reset_forecast", "external_forecast", now)
    refresh_seconds = max(refresh_minutes, 1) * 60
    cache = read_cache(cache_path) if cache_path else None
    tasks = dict(cache["tasks"]) if cache else {}
    if news_fetchers is None:
        news_fetchers = default_news_fetchers() if fetchers is None and news_enabled else {}
    if not news_enabled:
        news_fetchers = {}
    adapters = fetchers if fetchers is not None else default_fetchers(True)

    due = [("forecast", key, adapters[key]) for key in SOURCES if key in adapters
           and _due(tasks.get(key), now, refresh_seconds)]
    due += [("news", key, news_fetchers[key]) for key in news_fetchers
            if key in NEWS_FEEDS and _due(tasks.get(key), now, refresh_seconds)]
    if due:
        with ThreadPoolExecutor(max_workers=min(len(due), 6)) as pool:
            futures = {(kind, key): pool.submit(_attempt_forecast if kind == "forecast" else _attempt_news,
                                                key, adapter, tasks.get(key), now)
                       for kind, key, adapter in due}
        for (kind, key), future in futures.items():
            tasks[key] = future.result()
        if cache_path:
            try:
                _write_cache(cache_path, tasks, now)
            except (OSError, ValueError):
                pass
    refreshed = {key for kind, key, _ in due if kind == "forecast" and not tasks[key]["failures"]}

    rows = [_forecast_row(key, tasks.get(key), now, refresh_seconds) for key in SOURCES if key in adapters or key in tasks]
    usable = [row for row in rows if row.get("status") in ("available", "stale")]
    if not usable:
        raise SourceError("reset_forecast_sources_unavailable")
    if refreshed:
        cache_state = "fresh"
    elif any(row["status"] == "available" for row in usable):
        cache_state = "served_from_cache"
    else:
        cache_state = "stale"
    pooled = combine(usable, now)

    manual_events, manual_state = [], None
    if manual_store_path:
        from .reset_landings import load_manual_announcements
        try:
            manual_events = load_manual_announcements(manual_store_path)
        except SourceError:
            manual_state = "manual_store_corrupt"
    history_source = {key: tasks[key]["history"] for key in SOURCES if tasks.get(key) and tasks[key].get("history")}
    if manual_events:
        history_source["manual"] = manual_events
    feeds = [key for key in news_fetchers if key in NEWS_FEEDS]
    history_events = merge_history(history_source) if history_source else []
    value = {"basis": "third_party_forecast", "disclaimer": DISCLAIMER, "cache_state": cache_state,
             "refresh_minutes": refresh_minutes, "ensemble": pooled, "sources": rows,
             "promises": promises(usable),
             "history_events": history_events,
             "history_sources": sorted(history_source),
             "news": _news_value(tasks, feeds, now, refresh_seconds) if feeds else None}
    pooled_ok = pooled["status"] == "available"
    out["metrics"]["reset_forecast"] = metric(
        value, status="stale" if cache_state == "stale" else ("available" if pooled_ok else "error"),
        reason=None if pooled_ok else "forecast_source_stale")
    # An announced reset that the trackers have since seen land has nothing left to count down to.
    landed = landed_posts(history_events)
    targets = [target for target in countdown_targets(usable, now) if target.get("post_id") not in landed]
    out["metrics"]["known_reset_countdown"] = metric(
        {"basis": "third_party_forecast", "targets": targets} if targets else None,
        status="available" if targets else "not_provided",
        reason=None if targets else "no_machine_readable_reset_time")
    out["diagnostics"] = {"reason": None, "cache_state": cache_state,
                          "sources_available": sum(row.get("status") == "available" for row in rows),
                          "sources_total": len(rows)}
    if feeds:
        out["diagnostics"]["news_feeds_available"] = sum(1 for key in feeds if (tasks.get(key) or {}).get("value") is not None)
        out["diagnostics"]["news_feeds_total"] = len(feeds)
    if manual_store_path:
        out["diagnostics"]["manual_announcements"] = len(manual_events)
        if manual_state:
            out["diagnostics"]["manual_store_state"] = manual_state
    out["status"] = "partial" if any(row.get("status") != "available" for row in rows) else "available"
    return out
