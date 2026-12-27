"""Windows 预测页的数据投影：复用上游算法，只传递展示所需的公开字段。"""

import math
import time

from agent_meter.reset_forecast import combine, pooled_value


NAMES = {"willreset": "WillReset", "codex_reset": "Tibo Radar", "codexreset_org": "Reset Monitor"}
KINDS = {"reset", "reset_preview", "preview", "banked", "credits", "limits", "boost", "milestone"}


def _number(value, maximum=100):
    return value if (not isinstance(value, bool) and isinstance(value, (int, float))
                     and math.isfinite(value) and 0 <= value <= maximum) else None


def _epoch(value):
    value = _number(value.get("epoch_seconds") if isinstance(value, dict) else None, 253402300799)
    return int(value) if value is not None else None


def _sources(value):
    return list(dict.fromkeys(NAMES[item] for item in value if isinstance(item, str) and item in NAMES)) if isinstance(value, list) else []


def _rows(value):
    return [item for item in value if isinstance(item, dict)] if isinstance(value, list) else []


def _safe_text(value, limit):
    return value if isinstance(value, str) and 0 < len(value) <= limit else None


def _safe_url(value, limit=500):
    return value if isinstance(value, str) and len(value) <= limit and value.startswith(("https://", "http://")) else None


def _promise_rows(value):
    rows = []
    for item in _rows(value.get("promises"))[:10]:
        source = item.get("source")
        if not isinstance(source, str) or source not in NAMES:
            continue
        rows.append({
            "source": source, "name": NAMES[source], "label": _safe_text(item.get("label"), 80),
            "quote": _safe_text(item.get("quote"), 400), "url": _safe_url(item.get("url")),
            "at": _epoch(item.get("at")), "has_clock": item.get("has_clock") is True,
            "floor_percent": _number(item.get("floor_percent")),
            "open_at": _epoch(item.get("open_at")), "close_at": _epoch(item.get("close_at")),
            "target_at": _epoch(item.get("target_at")),
            "target_kind": _safe_text(item.get("target_kind"), 30),
            "time_zone": _safe_text(item.get("time_zone"), 40),
        })
    return rows


def _news_projection(value):
    raw = value.get("news")
    if not isinstance(raw, dict):
        return None
    events = []
    for item in _rows(raw.get("events"))[:40]:
        provider = item.get("provider")
        announced = _epoch(item.get("announced_at"))
        if not isinstance(provider, str) or not 0 < len(provider) <= 30 or announced is None:
            continue
        events.append({
            "provider": provider, "kind": _safe_text(item.get("kind"), 20) or "event",
            "scope": _safe_text(item.get("scope"), 24), "announced_at": announced,
            "usable_until": _epoch(item.get("usable_until")),
            "summary": _safe_text(item.get("summary"), 400), "url": _safe_url(item.get("url")),
            "reset_type": _safe_text(item.get("reset_type"), 20),
            "verification": _safe_text(item.get("verification"), 20),
        })
    providers = {}
    if isinstance(raw.get("providers"), dict):
        for key, row in raw["providers"].items():
            if not isinstance(key, str) or not 0 < len(key) <= 30 or not isinstance(row, dict):
                continue
            providers[key] = {
                "name": _safe_text(row.get("name"), 40) or key,
                "resets": int(row.get("resets") or 0) if not isinstance(row.get("resets"), bool) else 0,
                "banked": int(row.get("banked") or 0) if not isinstance(row.get("banked"), bool) else 0,
                "last_reset_at": _epoch(row.get("last_reset_at")),
                "last_banked_at": _epoch(row.get("last_banked_at")),
            }
    feeds = []
    for item in _rows(raw.get("feeds"))[:10]:
        source = item.get("source")
        if not isinstance(source, str) or not 0 < len(source) <= 30:
            continue
        feeds.append({
            "source": source, "name": _safe_text(item.get("name"), 40) or source,
            "site": _safe_url(item.get("site")),
            "status": item.get("status") if item.get("status") in ("available", "stale", "error") else "error",
            "reason": _safe_text(item.get("reason"), 60), "observed_at": _epoch(item.get("observed_at")),
        })
    return {"events": events, "providers": providers, "feeds": feeds}


def forecast_summary(source, now=None):
    """不把未给出时间的文字承诺变成倒计时；只转发限长公开文本与安全链接。"""
    now = time.time() if now is None else now
    metrics = source.get("metrics", {})
    value = metrics.get("reset_forecast", {}).get("value")
    if not isinstance(value, dict):
        return {"status": "unavailable", "reason": "reset_forecast_sources_unavailable", "sources": []}
    rows, ensemble_rows, seen = [], [], set()
    for item in _rows(value.get("sources")):
        key = item.get("source")
        if not isinstance(key, str) or key not in NAMES or key in seen:
            continue
        seen.add(key)
        state = item.get("status") if item.get("status") in ("available", "stale") else "unavailable"
        row = {"name": NAMES[key], "status": state}
        normalized = {"source": key, "status": state}
        updated = _epoch(item.get("updated_at"))
        if updated is not None:
            row["updated_at"] = updated
            normalized["updated_at"] = {"epoch_seconds": updated}
        for horizon in ("24h", "48h"):
            number, basis = pooled_value(item, horizon)
            number = _number(number)
            if state in ("available", "stale") and number is not None:
                row[horizon], row[horizon + "_basis"] = number, basis
                normalized[("headline_" if basis == "published_answer" else "raw_") + horizon] = number
        reported = item.get("self_reported")
        reported = reported if isinstance(reported, dict) else {}
        calibration = reported.get("calibration") or reported.get("backtest") or {}
        calibration = calibration.get("24h", {}) if isinstance(calibration, dict) else {}
        calibration = calibration if isinstance(calibration, dict) else {}
        normalized["self_reported"] = {
            "confidence": reported.get("confidence") if reported.get("confidence") in ("high", "medium", "low") else None,
            "calibration": {"24h": {"state": calibration.get("state") if calibration.get("state") in ("calibrated", "experimental") else None}}}
        cadence = item.get("cadence")
        sample = cadence.get("interval_sample") if isinstance(cadence, dict) else None
        normalized["cadence"] = {"interval_sample": sample if type(sample) is int and sample >= 0 else None}
        rows.append(row)
        ensemble_rows.append(normalized)
    # 使用相同的加权中位数；超过 48 小时的站点不参与合并，缺失的时段保持缺失。
    pooled = combine(ensemble_rows, now)
    horizons = {}
    for horizon, item in pooled["horizons"].items():
        horizons[horizon] = {key: item[key] for key in ("min", "max", "weighted_median", "n", "agreement")}
        horizons[horizon]["has_model"] = any(row["basis"] == "cadence_model_fallback" for row in item["values"])

    countdown = metrics.get("known_reset_countdown", {}).get("value")
    targets = []
    for item in _rows(countdown.get("targets") if isinstance(countdown, dict) else None):
        kind, close, opened = item.get("kind"), _epoch(item.get("close_at")), _epoch(item.get("open_at"))
        names = _sources(item.get("sources"))
        if (kind not in ("promised_reset", "typical_window") or item.get("precision") != "window"
                or close is None or not names or (opened is not None and opened > close)):
            continue
        targets.append({"kind": kind, "open_at": opened, "close_at": close, "sources": names})
    targets.sort(key=lambda row: (row["kind"] != "promised_reset", row["close_at"]))

    history = []
    for item in _rows(value.get("history_events")):
        announced, effective = _epoch(item.get("announced_at")), _epoch(item.get("effective_at"))
        names = _sources(item.get("sources"))
        if announced is None or not names:
            continue
        history.append({"kind": item.get("kind") if isinstance(item.get("kind"), str) and item.get("kind") in KINDS else "event",
                        "announced_at": announced, "effective_at": effective,
                        "confirmed": item.get("confirmed") is True, "sources": names})
    history.sort(key=lambda row: row["announced_at"], reverse=True)
    return {"status": source.get("status") if source.get("status") in ("available", "partial", "stale") else "unavailable",
            "cache_state": value.get("cache_state") if value.get("cache_state") in ("fresh", "stale", "served_from_cache") else None,
            "sources": rows, "ensemble": horizons, "targets": targets[:6], "history": history[:40],
            "promises": _promise_rows(value), "news": _news_projection(value)}
