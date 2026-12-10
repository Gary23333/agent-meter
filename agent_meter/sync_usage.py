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
from datetime import date, datetime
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


def remote_token_rows(store, runtime_dir=None):
    """Remote token rows shared by rolling totals and natural comparisons."""
    local = store.get("local_device") or ""
    live = {}
    for device, row in remote_rows(store, "rows"):
        # Older stores may have no row-level device. A conflicting id is invalid.
        if row.get("device") not in (None, device) or device == local:
            continue
        live.setdefault(device, []).append(row)
    candidates = dict(live)
    if runtime_dir is not None:
        from .usage_archive import has_remote_archive, remote_sections
        for device in set(store.get("devices") or {}) | set(live):
            if device != local and has_remote_archive(runtime_dir, device):
                candidates[device] = remote_sections(runtime_dir, device, "rows")
    for device, rows in candidates.items():
        for row in rows:
            day, model = row.get("date"), row.get("model")
            if not isinstance(day, str) or len(day) != 10 or not isinstance(model, str) or not model:
                continue
            try:
                if date.fromisoformat(day).isoformat() != day:
                    continue
            except ValueError:
                continue
            yield device, row


def restored_usage_periods(restored, runtime_dir, now, *, snapshot_at=None, fx_rate=None):
    """The local archive delta, projected exactly like remote daily rows."""
    store = {"schema": 1, "local_device": "local", "devices": {
        "restored": {"rows": [dict(row, device="restored") for row in (restored or {}).get("rows") or []],
                     "images": list((restored or {}).get("images") or []),
                     "credits": list((restored or {}).get("credits") or [])}}}
    if not any(store["devices"]["restored"].values()):
        return None
    return usage_periods(store, runtime_dir, now, snapshot_at=snapshot_at, fx_rate=fx_rate)


def _in(date, start, end):
    return isinstance(date, str) and (start is None or start <= date) and date <= end


def _remote_day_rows(store, name, runtime_dir):
    live = {}
    for device, row in remote_rows(store, name):
        live.setdefault(device, []).append(row)
    candidates = dict(live)
    if runtime_dir is not None:
        from .usage_archive import has_remote_archive, remote_sections
        for device in set(store.get("devices") or {}) | set(live):
            if has_remote_archive(runtime_dir, device):
                candidates[device] = remote_sections(runtime_dir, device, name)
    for device, rows in candidates.items():
        for row in rows:
            yield device, row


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


def _images(store, start, end, table, runtime_dir=None):
    """Remote image_gen counts in a window, priced in the local table's currency."""
    by_device, amounts = {}, {}
    for device, row in _remote_day_rows(store, "images", runtime_dir):
        if not _in(row.get("date"), start, end):
            continue
        count = int(_number(row.get("images")))
        if count > 0:
            by_device[device] = by_device.get(device, 0) + count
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
    return {"count": sum(by_device.values()), "cost": cost}, by_device


def _credits(store, start, end, runtime_dir=None):
    """Remote local-credit spend in a window, kept apart per unit."""
    out, by_device = {}, {}
    for device, row in _remote_day_rows(store, "credits", runtime_dir):
        if not _in(row.get("date"), start, end):
            continue
        unit = row.get("unit")
        if not isinstance(unit, str) or not unit:
            continue
        credits, requests = _number(row.get("credits")), int(_number(row.get("requests")))
        if credits <= 0 and requests <= 0:
            continue
        for totals in (out, by_device.setdefault(device, {})):
            entry = totals.setdefault(unit, {"credits": 0.0, "requests": 0})
            entry["credits"] += credits
            entry["requests"] += requests
    return out, by_device


def usage_periods(store, runtime_dir, now, *, snapshot_at=None, fx_rate=None):
    """Remote usage at the local snapshot's date, with unbounded history up to now."""
    rows = list(remote_token_rows(store, runtime_dir))
    has_media = any(next(_remote_day_rows(store, name, runtime_dir), None) is not None for name in ("images", "credits"))
    if not rows and not has_media:
        return None
    from .prices import estimate_source_cost, load_prices

    table = load_prices(runtime_dir, fx_rate=fx_rate)
    today = _day(now)
    through = snapshot_at if snapshot_at is not None else now
    through_day = _day(through)
    bounds = {}
    window_rows = {}
    for period in PERIODS:
        start, _ = period_bounds(through, period)
        bounds[period] = (_day(start) if start is not None else None, today if period == "all" else through_day)
        window_rows[period] = [pair for pair in rows if _in(pair[1].get("date"), *bounds[period])]
    windows = {period: _aggregate(own) for period, own in window_rows.items()}
    # Every device's own groups per period, priced in the same pass.
    per_device = {}
    for period in PERIODS:
        for device in windows[period]["devices"]:
            per_device[(device, period)] = _aggregate(
                [pair for pair in window_rows[period] if pair[0] == device])

    def device_key(device, period):
        return "device:" + device + ":" + period

    tokens_metric = {"status": "available",
                     "value": {"periods": {**{p: {"groups": w["groups"]} for p, w in windows.items()},
                                          **{device_key(d, p): {"groups": usage["groups"]}
                                             for (d, p), usage in per_device.items()}}}}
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
        start, end = bounds[period]
        group_cost = cost_periods.get(period) or {}
        priced = amount(period)
        own = window_rows[period]
        # A period with no matches still has unpriced models worth surfacing.
        unmatched = group_cost.get("unmatched_models")
        if unmatched is None:
            unmatched = sorted({group["model"] for group in window["groups"] if group["total_tokens"] > 0})
        images, device_images = _images(store, start, end, table, runtime_dir)
        credits, device_credits = _credits(store, start, end, runtime_dir)
        devices = set(window["devices"]) | device_images.keys()
        all_devices = sorted(devices | device_credits.keys())
        device_totals = {device: per_device.get((device, period), {}).get("totals", {}) for device in all_devices}
        out[period] = {
            "totals": window["totals"],
            "groups": window["groups"],
            "through_day": end,
            "devices": sorted(devices),
            "device_count": len(devices),
            "rows": len(own),
            "unmatched_models": unmatched,
            "cost": {"unit": unit, "amount": priced,
                     "models": group_cost.get("models") or {},
                     "app_models": group_cost.get("app_models") or {},
                     "unmatched_models": unmatched,
                     "unsplit_models": group_cost.get("unsplit_models") or [],
                     "peak_window": peak_window} if cost is not None and priced is not None else None,
            "by_device": [{"device": device,
                           "total_tokens": device_totals[device].get("total_tokens"),
                           "requests": device_totals[device].get("requests"),
                           "amount": amount(device_key(device, period)),
                           "images": device_images.get(device, 0),
                           "credits": device_credits.get(device, {})}
                          for device in all_devices],
            "images": images,
            "credits": credits,
        }
    return {"schema": 1, "through_day": through_day, "device_count": out["all"]["device_count"], "periods": out}
