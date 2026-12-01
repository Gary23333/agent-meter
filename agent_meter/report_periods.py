"""Calendar week/month comparisons on the same daily rollups (E3).

Rolling 7d/30d windows cannot stand in for natural weeks/months: this module
sums each ledger's daily_models rows inside calendar boundaries (Asia/
Shanghai, week starts Monday) and compares the current partial period with
the previous complete one. Costs use the price table's base (off-peak) rate
because daily rows keep no request time; the basis is declared, never
hidden. Sources without daily_models are listed as gaps, not counted as 0.
"""
from datetime import datetime, time as datetime_time, timedelta
from decimal import Decimal

from .applications import app_id
from .model import DISPLAY_ZONE, SourceError, timestamp


def calendar_bounds(now, kind, zone=DISPLAY_ZONE):
    """(previous_start, current_start, current_end) epochs."""
    local = datetime.fromtimestamp(now, zone)
    if kind == "week":
        start = datetime.combine(local.date() - timedelta(days=local.weekday()), datetime_time(), zone)
        return (start - timedelta(days=7)).timestamp(), start.timestamp(), now
    if kind == "month":
        start = datetime.combine(local.date().replace(day=1), datetime_time(), zone)
        previous_last = start - timedelta(days=1)
        previous_start = datetime.combine(previous_last.date().replace(day=1), datetime_time(), zone)
        return previous_start.timestamp(), start.timestamp(), now
    raise SourceError("invalid_period_kind")


def _date(epoch, zone):
    return datetime.fromtimestamp(epoch, zone).date().isoformat()


def comparable_span(current_start, previous_start, today):
    """已结束自然日数：排除今天，且不超过上期实际长度。

    Windows 的 calendar_report 与这里共用同一条规则，保证两端对同一账本
    显示相同的天数；当前周期第一天返回 0。
    """
    return max(0, min((today - current_start).days, (current_start - previous_start).days))


def _window_tokens(rows, start_date, end_date):
    """按 [start, end) 汇总行内 token；非法日期/数量按 0 计。"""
    total = 0
    for row in rows:
        try:
            day = datetime.strptime(row.get("date", ""), "%Y-%m-%d").date()
        except (TypeError, ValueError):
            continue
        count = row.get("total_tokens")
        if start_date <= day < end_date and isinstance(count, int) and not isinstance(count, bool) and count >= 0:
            total += count
    return total


def _window(rows, start_date, end_date, table, app_default):
    totals = {"tokens": 0, "requests": 0, "fresh_input": 0, "output": 0, "reasoning": 0,
              "cache_read": 0, "cache_write": 0}
    by_app, by_model, days = {}, {}, set()
    cost = Decimal(0)
    unmatched = set()
    for row in rows:
        date = row.get("date")
        if not isinstance(date, str) or not (start_date <= date <= end_date):
            continue
        days.add(date)
        app = row.get("app") or app_default
        model = row.get("model") or "unknown"
        tokens = row.get("total_tokens", 0)
        totals["tokens"] += tokens
        totals["requests"] += row.get("requests", 0)
        for key in ("fresh_input", "output", "reasoning", "cache_read", "cache_write"):
            totals[key] += row.get(key, 0)
        a = by_app.setdefault(app, {"tokens": 0, "requests": 0})
        a["tokens"] += tokens
        a["requests"] += row.get("requests", 0)
        m = by_model.setdefault(model, {"tokens": 0, "requests": 0, "amount": Decimal(0)})
        m["tokens"] += tokens
        m["requests"] += row.get("requests", 0)
        pattern = table.match(model) if table is not None else None
        if pattern is not None:
            amount = table.cost_for(row, pattern)
            cost += amount
            m["amount"] += amount
        else:
            unmatched.add(model)
    denominator = totals["fresh_input"] + totals["cache_read"] + totals["cache_write"]
    factor = table.fx_rate if table is not None and table.currency == "USD" else Decimal(1)
    cny = cost * factor
    models_out = {m: {"tokens": v["tokens"], "requests": v["requests"],
                      "amount_cny": format(v["amount"] * factor, "f")}
                  for m, v in sorted(by_model.items(), key=lambda x: -x[1]["tokens"])}
    return {"tokens": totals["tokens"], "requests": totals["requests"],
            "fields": {k: totals[k] for k in ("fresh_input", "output", "reasoning", "cache_read", "cache_write")},
            "days_with_data": len(days),
            "cache_hit_rate": totals["cache_read"] / denominator if denominator else None,
            "cost_cny": format(cny, "f"),
            "by_app": dict(sorted(by_app.items(), key=lambda x: -x[1]["tokens"])),
            "by_model": models_out,
            "unmatched_models": sorted(unmatched)}


def _pct(current, previous):
    if not previous:
        return None
    return round((current - previous) / previous * 100, 2)


def compute_period_report(snapshot, table, now, kind="week", zone=DISPLAY_ZONE, *, remote_usage=None):
    previous_start, current_start, current_end = calendar_bounds(now, kind, zone)
    prev_date, cur_date, end_date = (_date(previous_start, zone), _date(current_start, zone),
                                     _date(current_end, zone))
    rows, gaps = [], []
    for src in snapshot.get("sources", []):
        if src["id"].startswith("codexbar:"):
            continue
        tokens = src.get("metrics", {}).get("tokens") or {}
        if tokens.get("status") not in {"available", "partial", "stale"}:
            continue
        value = tokens.get("value") or {}
        if "periods" not in value:
            continue
        daily = value.get("daily_models")
        if not isinstance(daily, list):
            gaps.append(src["id"])
            continue
        app = src["id"].split("#", 1)[0]
        rows.extend({**row, "app": app_id(row.get("app") or app)} for row in daily)
    if remote_usage is not None:
        rows.extend({**row, "app": app_id(row.get("app") or "unknown")} for row in remote_usage)
    previous_rows = [row for row in rows if prev_date <= row.get("date", "") < cur_date]
    current_rows = [row for row in rows if cur_date <= row.get("date", "") <= end_date]
    current = _window(current_rows, cur_date, end_date, table, None)
    previous = _window(previous_rows, prev_date, _date(current_start - 86400, zone), table, None)
    # 当前日尚未结束，不能与完整上期作等长比较；按已结束的相同天数对齐。
    current_start_date = datetime.fromtimestamp(current_start, zone).date()
    previous_start_date = datetime.fromtimestamp(previous_start, zone).date()
    today_date = datetime.fromtimestamp(current_end, zone).date()
    completed = comparable_span(current_start_date, previous_start_date, today_date)
    comparable_current = _window_tokens(current_rows, current_start_date,
                                        current_start_date + timedelta(days=completed))
    comparable_previous = _window_tokens(previous_rows, previous_start_date,
                                         previous_start_date + timedelta(days=completed))
    movers = []
    for model, data in current["by_model"].items():
        before = previous["by_model"].get(model, {}).get("tokens", 0)
        movers.append({"model": model, "tokens": data["tokens"],
                       "delta_tokens": data["tokens"] - before})
    for model, data in previous["by_model"].items():
        if model not in current["by_model"]:
            movers.append({"model": model, "tokens": 0, "delta_tokens": -data["tokens"]})
    movers.sort(key=lambda m: -abs(m["delta_tokens"]))
    return {
        "schema_version": 1,
        "kind": kind,
        "scope": "all_devices" if remote_usage is not None else "local",
        "timezone": str(zone),
        "generated_at": timestamp(now),
        "current": {"start": timestamp(current_start), "end": timestamp(current_end), **current},
        "previous": {"start": timestamp(previous_start), "end": timestamp(current_start), **previous},
        "delta": {"tokens_pct": _pct(current["tokens"], previous["tokens"]),
                  "requests_pct": _pct(current["requests"], previous["requests"]),
                  "cost_pct": _pct(float(current["cost_cny"]), float(previous["cost_cny"])),
                  "cache_hit_rate_change": (round(current["cache_hit_rate"] - previous["cache_hit_rate"], 4)
                                            if current["cache_hit_rate"] is not None
                                            and previous["cache_hit_rate"] is not None else None)},
        "top_movers": movers[:10],
        "sources_without_daily_detail": sorted(gaps),
        # 与 Windows calendar_report 同名字段：排除未结束当天，按相同天数对齐。
        "comparable_days": completed,
        "current_comparable_tokens": comparable_current,
        "previous_comparable_tokens": comparable_previous,
        "comparable_basis": "completed_natural_days_excluding_today",
        "basis": "daily_rollup_base_price_no_peak_split",
        "note": "Current period is partial (up to now); previous period is complete. "
                "Costs are API-equivalent estimates at base prices, not bills.",
    }
