"""All-device usage projection built from the synced rows.

The sync store keeps one bucket per *remote* device; the live snapshot is the
authority for this machine. This module only sums the remote buckets, so the
UI can add them to its local usage without ever counting a local row twice.

Rows are per day, app and model. Costs are estimated with the same local price
table as the local ledgers, at the off-peak base price: a synced row carries no
request time, so the peak split of the device that measured it cannot travel.
Models the table cannot match are named so the UI can say the cost is a lower
bound. One price-table pass also prices each device on its own, so the usage
page can show what every machine spent. Image counts and local credit spend
are summed the same way, per period.
"""
from datetime import datetime
from decimal import Decimal

from .applications import app_id
from .model import DISPLAY_ZONE, period_bounds
from .sync_store import remote_rows

PERIODS = ("today", "7d", "30d", "all")
TOKEN_FIELDS = ("fresh_input", "output", "reasoning", "cache_read", "cache_write")
EMPTY_TOTALS = {"requests": 0, "reasoning": 0, "unclassified": 0, "fresh_input": 0,
                "output": 0, "cache_read": 0, "cache_write": 0, "total_tokens": 0}


def _day(epoch):
    return datetime.fromtimestamp(float(epoch), DISPLAY_ZONE).date().isoformat()


def _rows(store):
    """Remote usage rows only, newest first irrelevant: callers filter by date."""
    local = store.get("local_device") or ""
    rows = []
    for device, row in remote_rows(store, "rows"):
        # The header's device is authoritative; a row that claims another one
        # (or this machine) is not counted.
        if row.get("device") == local:
            continue
        date, model = row.get("date"), row.get("model")
        if not isinstance(date, str) or len(date) != 10 or not isinstance(model, str) or not model:
            continue
        rows.append((device, row))
    return rows


def _in(date, start, end):
    return isinstance(date, str) and (start is None or start <= date) and date <= end


def _aggregate(rows):
    groups = {}
    totals = dict(EMPTY_TOTALS)
    devices = set()
    for device, row in rows:
        devices.add(device)
        app = app_id(row.get("app") or "其他")
        model = row.get("model") or "未知模型"
        key = (app, model)
        group = groups.get(key)
        if group is None:
            group = {"app": app, "model": model, "source": "sync", "requests": 0, "reasoning": 0,
                     "fresh_input": 0, "output": 0, "cache_read": 0, "cache_write": 0,
                     "total_tokens": 0}
            groups[key] = group
        for key_name in TOKEN_FIELDS:
            value = _number(row.get(key_name))
            group[key_name] += value
            totals[key_name] += value
        requests = _number(row.get("requests"))
        group["requests"] += requests
        totals["requests"] += requests
        # The row's total may carry tokens without a breakdown; keep them so
        # the group total never disagrees with the row sum.
        total = _number(row.get("total_tokens"))
        known = sum(_number(row.get(k)) for k in TOKEN_FIELDS)
        unknown = _number(row.get("unclassified"))
        if unknown == 0:
            unknown = max(0, total - known)
        group["total_tokens"] += total
        totals["total_tokens"] += total
        group["unclassified"] = group.get("unclassified", 0) + unknown
        totals["unclassified"] += unknown
    denominator = totals["fresh_input"] + totals["cache_read"] + totals["cache_write"]
    totals["cache_hit_rate"] = totals["cache_read"] / denominator if denominator else None
    totals["peak_tokens"] = 0
    totals["offpeak_tokens"] = totals["total_tokens"]
    return {"totals": totals, "groups": [groups[k] for k in sorted(groups)],
            "devices": sorted(devices)}


def _number(value):
    return value if isinstance(value, (int, float)) and not isinstance(value, bool) else 0


def _images(store, start, end, table):
    """Remote image_gen counts in a window, priced in the local table's currency."""
    count, amounts = 0, {}
    for _device, row in remote_rows(store, "images"):
        if not _in(row.get("date"), start, end):
            continue
        count += int(_number(row.get("images")))
        cost, currency = _number(row.get("estimated_cost")), row.get("currency")
        if cost and currency in {"USD", "CNY"}:
            amounts[currency] = amounts.get(currency, Decimal(0)) + Decimal(str(cost))
    cost = None
    if table is not None and amounts:
        # Rows were priced on the device that made the image, in its own
        # table currency; the local rate brings them onto one scale.
        rate = Decimal(str(table.fx_rate))
        total = sum((amount if currency == table.currency else
                     amount * rate if currency == "USD" else amount / rate)
                    for currency, amount in amounts.items())
        cost = {"unit": table.currency, "amount": float(total)}
    return {"count": count, "cost": cost}


def _credits(store, start, end):
    """Remote local-credit spend in a window, kept apart per unit."""
    out = {}
    for _device, row in remote_rows(store, "credits"):
        if not _in(row.get("date"), start, end):
            continue
        unit = row.get("unit")
        if not isinstance(unit, str) or not unit:
            continue
        entry = out.setdefault(unit, {"credits": 0.0, "requests": 0})
        entry["credits"] += _number(row.get("credits"))
        entry["requests"] += int(_number(row.get("requests")))
    return out


def usage_periods(store, runtime_dir, now):
    """Per-period remote totals/groups plus a price-table estimate, or None."""
    rows = _rows(store)
    has_media = any(next(remote_rows(store, name), None) is not None for name in ("images", "credits"))
    if not rows and not has_media:
        return None
    from .prices import estimate_source_cost, load_prices

    table = load_prices(runtime_dir)
    today = _day(now)
    starts = {}
    window_rows = {}
    for period in PERIODS:
        start, _ = period_bounds(now, period)
        starts[period] = _day(start) if start is not None else None
        window_rows[period] = [pair for pair in rows if _in(pair[1].get("date"), starts[period], today)]
    windows = {period: _aggregate(own) for period, own in window_rows.items()}
    # Every device's own groups per period, priced in the same pass.
    per_device = {}
    for period in PERIODS:
        for device in windows[period]["devices"]:
            per_device[(device, period)] = _aggregate(
                [pair for pair in window_rows[period] if pair[0] == device])["groups"]

    def device_key(device, period):
        return "device:" + device + ":" + period

    tokens_metric = {"status": "available",
                     "value": {"periods": {**{p: {"groups": w["groups"]} for p, w in windows.items()},
                                          **{device_key(d, p): {"groups": g} for (d, p), g in per_device.items()}}}}
    cost = estimate_source_cost(tokens_metric, table) if table is not None else None
    cost_value = (cost or {}).get("value") or {}
    cost_periods = cost_value.get("periods") or {}
    peak_window = cost_value.get("peak_window")
    unit = cost_value.get("unit")

    def amount(key):
        raw = (cost_periods.get(key) or {}).get("amount")
        return float(raw) if raw is not None else None

    out = {}
    for period in PERIODS:
        window = windows[period]
        start = starts[period]
        group_cost = cost_periods.get(period) or {}
        priced = amount(period)
        own = window_rows[period]
        # A period with no matches still has unpriced models worth surfacing.
        unmatched = group_cost.get("unmatched_models")
        if unmatched is None:
            unmatched = sorted({group["model"] for group in window["groups"] if group["total_tokens"] > 0})
        out[period] = {
            "totals": window["totals"],
            "groups": window["groups"],
            "devices": window["devices"],
            "device_count": len(window["devices"]),
            "rows": len(own),
            "unmatched_models": unmatched,
            "cost": {"unit": unit, "amount": priced,
                     "models": group_cost.get("models") or {},
                     "app_models": group_cost.get("app_models") or {},
                     "unmatched_models": unmatched,
                     "unsplit_models": group_cost.get("unsplit_models") or [],
                     "peak_window": peak_window} if cost is not None and priced is not None else None,
            "by_device": [{"device": device,
                           "total_tokens": sum(_number(row.get("total_tokens")) for d, row in own if d == device),
                           "requests": sum(int(_number(row.get("requests"))) for d, row in own if d == device),
                           "amount": amount(device_key(device, period))}
                          for device in window["devices"]],
            "images": _images(store, start, today, table),
            "credits": _credits(store, start, today),
        }
    return {"schema": 1, "through_day": today, "device_count": len({device for device, _ in rows}), "periods": out}
