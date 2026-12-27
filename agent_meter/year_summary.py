"""Annual year-in-review projection over all devices' daily rollups.

A pure projection of cached data: no collection, no network, no mutation.
Sources add up by construction:

- the local snapshot's daily_models rows (daily_buckets only as a fallback,
  exactly like export_data._usage_daily, and ``codexbar:`` ledgers skipped);
- the local usage archive's delta that is absent from live rows;
- the rows other devices synced to this machine.

Restored rows already subtract the live copy, so the three sets are simply
summed. Costs use the price table's off-peak base rate because daily rows keep
no request time; the basis is declared and unpriced models are surfaced so a
cost can be labelled a lower bound. Collection stats read the rewards ledger
safely and fall back to the snapshot when the drop log is missing.
"""
import math
from datetime import date, datetime
from decimal import Decimal, InvalidOperation
from pathlib import Path

from . import collection as collection_mod
from .applications import app_id
from .exchange_rates import rate_from
from .export_data import _DATA_STATUSES, _usage_daily
from .model import DISPLAY_ZONE, timestamp
from .sync_store import reward_history
from .sync_usage import _remote_day_rows, remote_token_rows
from .usage_archive import restored_sections

YEAR_BASIS = "daily_rollup_base_price_no_peak_split"
IMAGE_BASIS = "codex_image_files_local_cost_synced_counts"
_TOKEN_FIELDS = ("fresh_input", "output", "reasoning", "cache_read", "cache_write", "unclassified")
_DEFAULT_YEAR = 2026


def _num(value):
    """A finite non-negative number for aggregation; anything else counts as 0."""
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return 0
    return value if math.isfinite(value) else 0


def _int(value):
    value = _num(value)
    if isinstance(value, float):
        return int(value) if value.is_integer() else value
    return value


def _optional_num(value):
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value):
        return None
    return value


def _valid_day(value):
    if not isinstance(value, str) or len(value) != 10:
        return False
    try:
        return date.fromisoformat(value).isoformat() == value
    except ValueError:
        return False


def _in_year(value, year):
    return _valid_day(value) and value.startswith(f"{year:04d}-")


def _bucket_rows(value):
    if isinstance(value, dict) and isinstance(value.get("rows"), list):
        value = value["rows"]
    if isinstance(value, list):
        return [row for row in value if isinstance(row, dict)]
    if isinstance(value, dict):
        return [value]
    return []


def _as_row(raw, app):
    date_value = raw.get("date")
    model = raw.get("model")
    row = {"date": date_value, "app": app,
           "model": model if isinstance(model, str) and model else "unknown",
           "requests": _num(raw.get("requests")),
           "total_tokens": _num(raw.get("total_tokens")),
           "unclassified": _num(raw.get("unclassified"))}
    for key in ("fresh_input", "output", "reasoning", "cache_read", "cache_write"):
        row[key] = _num(raw.get(key))
    return row


def _row_app(raw):
    app = raw.get("app")
    if isinstance(app, str) and app:
        return app_id(app)
    return "unknown"


def _collect_rows(snapshot, runtime_dir, store, restored, year):
    """Local snapshot rows plus restored delta plus synced remote rows."""
    rows = []
    for raw in _usage_daily(snapshot):
        ledger = raw.get("ledger")
        if isinstance(ledger, str) and ledger.startswith("codexbar:"):
            continue
        if not _in_year(raw.get("date"), year):
            continue
        app = raw.get("app")
        rows.append(_as_row(raw, app_id(app) if isinstance(app, str) and app else "unknown"))
    restored_in_year = 0
    for raw in (restored or {}).get("rows") or []:
        if not isinstance(raw, dict) or not _in_year(raw.get("date"), year):
            continue
        ledger = raw.get("source")
        if isinstance(ledger, str) and ledger.startswith("codexbar:"):
            continue
        restored_in_year += 1
        rows.append(_as_row(raw, _row_app(raw)))
    remote_devices = set()
    for device, raw in remote_token_rows(store or {}, runtime_dir):
        if not isinstance(raw, dict) or not _in_year(raw.get("date"), year):
            continue
        remote_devices.add(device)
        rows.append(_as_row(raw, _row_app(raw)))
    return rows, restored_in_year, remote_devices


def _image_days(snapshot, runtime_dir, store, restored, year):
    """Image counts per day: local image_generation plus restored and synced rows.

    Local buckets come from the same source metric ``collection.daily_images``
    reads. Restored and remote ``images`` sections carry only counts, so they
    fold into the same day map without double-counting live rows (the archive
    delta already subtracts them).
    """
    days = {}
    local = collection_mod.daily_images((snapshot or {}).get("sources") or [])
    for day, count in local.items():
        if _in_year(day, year):
            value = _num(count)
            if value > 0:
                days[day] = days.get(day, 0) + value
    for raw in (restored or {}).get("images") or []:
        if not isinstance(raw, dict) or not _in_year(raw.get("date"), year):
            continue
        value = _num(raw.get("images"))
        if value > 0:
            days[raw["date"]] = days.get(raw["date"], 0) + value
    if runtime_dir is not None:
        for _device, raw in _remote_day_rows(store or {}, "images", runtime_dir):
            if not isinstance(raw, dict) or not _in_year(raw.get("date"), year):
                continue
            value = _num(raw.get("images"))
            if value > 0:
                days[raw["date"]] = days.get(raw["date"], 0) + value
    return days


def _cost_decimal(value):
    if isinstance(value, bool) or not isinstance(value, (int, float, str, Decimal)):
        return Decimal(0)
    try:
        result = Decimal(str(value))
    except (InvalidOperation, TypeError, ValueError):
        return Decimal(0)
    return result if result.is_finite() else Decimal(0)


def _local_image_cost_cny(snapshot, year):
    """Local estimated image cost in CNY, or None when no local images are priced."""
    # Only local image_generation buckets carry cost estimates (official output-token
    # price, excluding reference-image inputs). Restored and synced image rows carry
    # counts only and are never cost-estimated here a second time.
    total = Decimal(0)
    found = False
    sources = snapshot.get("sources") if isinstance(snapshot, dict) else None
    for src in sources if isinstance(sources, list) else []:
        if not isinstance(src, dict):
            continue
        metrics = src.get("metrics")
        entry = metrics.get("image_generation") if isinstance(metrics, dict) else None
        if not isinstance(entry, dict) or entry.get("status") not in _DATA_STATUSES:
            continue
        value = entry.get("value")
        if not isinstance(value, dict) or not isinstance(value.get("daily_buckets"), list):
            continue
        factor = rate_from(snapshot) if value.get("currency") == "USD" else Decimal(1)
        for bucket in value["daily_buckets"]:
            if not isinstance(bucket, dict) or not _in_year(bucket.get("date"), year):
                continue
            if _num(bucket.get("images")) > 0:
                found = True
            total += _cost_decimal(bucket.get("estimated_cost")) * factor
    return round(float(total), 2) if found else None


def _sources_without_daily_detail(snapshot):
    """Local ledgers that report token totals but no daily detail to split by day."""
    gaps = []
    for src in (snapshot or {}).get("sources") or []:
        if not isinstance(src, dict):
            continue
        source_id = src.get("id")
        if not isinstance(source_id, str) or source_id.startswith("codexbar:"):
            continue
        entry = (src.get("metrics") or {}).get("tokens")
        if not isinstance(entry, dict) or entry.get("status") not in _DATA_STATUSES:
            continue
        value = entry.get("value")
        if not isinstance(value, dict):
            continue
        models = value.get("daily_models")
        if isinstance(models, list) and models:
            continue
        if _bucket_rows(value.get("daily_buckets")):
            continue
        if "periods" in value or _optional_num(value.get("total_tokens")) is not None:
            gaps.append(source_id)
    return sorted(gaps)


def _epoch(value):
    if isinstance(value, dict):
        value = value.get("epoch_seconds")
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value):
        return None
    if not 0 <= value <= 253402271999:
        return None
    return value


def _year_of_epoch(value, zone):
    try:
        return datetime.fromtimestamp(value, zone).year
    except (ValueError, OverflowError, OSError):
        return None


def _collection_summary(snapshot, runtime_dir, store, year, zone):
    coll = (snapshot or {}).get("collection")
    coll = coll if isinstance(coll, dict) else {}
    stats = coll.get("stats") if isinstance(coll.get("stats"), dict) else {}
    card_index = {c[0]: c for c in collection_mod.CARDS}

    medals = coll.get("medals") if isinstance(coll.get("medals"), list) else []
    medals_in_year = []
    for medal in medals:
        if not isinstance(medal, dict):
            continue
        earned_on = medal.get("earned_on")
        if _in_year(earned_on, year):
            medals_in_year.append({"id": medal.get("id"), "name": medal.get("name"),
                                   "category_name": medal.get("category_name"), "tier": medal.get("tier"),
                                   "symbol": medal.get("symbol"), "earned_on": earned_on})
    medals_in_year.sort(key=lambda m: (m["earned_on"] or "", str(m["id"] or "")))
    medals_earned_total = _optional_num(stats.get("medals_earned"))
    if medals_earned_total is None:
        medals_earned_total = sum(1 for m in medals if isinstance(m, dict) and m.get("earned") is True)
    medals_total = _optional_num(stats.get("medals_total"))
    if medals_total is None:
        medals_total = len(medals) if medals else len(collection_mod.MEDALS)

    # Drop log from collection.json; missing or damaged ledger degrades to empty.
    ledger = collection_mod.load_ledger(Path(runtime_dir) / collection_mod.LEDGER_NAME) \
        if runtime_dir is not None else collection_mod.empty_ledger()
    drops = []
    seen = set()
    for drop in ledger.get("drops") or []:
        if not isinstance(drop, dict) or drop.get("card") not in card_index:
            continue
        at = _epoch(drop.get("at"))
        if at is None or _year_of_epoch(at, zone) != year:
            continue
        drops.append({"card": drop["card"], "at": at, "detail": drop.get("detail")})
        seen.add((drop["card"], round(float(at), 3)))
    # Check-in cards are derived from the rewards ledger rather than stored in
    # collection.json; reuse the same derivation, skipping exact duplicates.
    try:
        from .rewards import LEDGER_NAME as REWARDS_LEDGER_NAME, load_ledger as load_rewards_ledger
        rewards_ledger = load_rewards_ledger(Path(runtime_dir) / REWARDS_LEDGER_NAME) \
            if runtime_dir is not None else {"schema": 1, "accounts": {}}
        checkin = collection_mod.checkin_drops(rewards_ledger, reward_history(store or {}))
    except Exception:
        checkin = []
    for drop in checkin:
        if not isinstance(drop, dict) or drop.get("card") not in card_index:
            continue
        at = _epoch(drop.get("at"))
        if at is None or _year_of_epoch(at, zone) != year:
            continue
        key = (drop["card"], round(float(at), 3))
        if key in seen:
            continue
        seen.add(key)
        drops.append({"card": drop["card"], "at": at, "detail": drop.get("detail")})

    by_rarity = {rarity: 0 for rarity in collection_mod.RARITIES}
    distinct = set()
    collected = 0
    if drops:
        for drop in drops:
            card = card_index[drop["card"]]
            rarity = card[3]
            if rarity in by_rarity:
                by_rarity[rarity] += 1
            distinct.add(drop["card"])
        collected = len(drops)
    else:
        # No drop log at all: count snapshot cards whose first_at falls in the year.
        cards = coll.get("cards") if isinstance(coll.get("cards"), dict) else {}
        for card_id, entry in cards.items():
            if card_id not in card_index or not isinstance(entry, dict):
                continue
            first_at = _epoch(entry.get("first_at"))
            if first_at is None or _year_of_epoch(first_at, zone) != year:
                continue
            count = _num(entry.get("count"))
            if count <= 0:
                continue
            rarity = card_index[card_id][3]
            if rarity in by_rarity:
                by_rarity[rarity] += _int(count)
            distinct.add(card_id)
            collected += count

    recent = []
    for drop in sorted(drops, key=lambda d: (-d["at"], d["card"]))[:collection_mod.RECENT]:
        card = card_index[drop["card"]]
        try:
            at = timestamp(drop["at"])
        except Exception:
            continue
        recent.append({"card": drop["card"], "name": card[1], "rarity": card[3],
                       "at": at, "detail": drop.get("detail")})

    cards = coll.get("cards") if isinstance(coll.get("cards"), dict) else {}
    cards_total = _optional_num(stats.get("cards_total"))
    if cards_total is None:
        cards_total = _optional_num(stats.get("total_cards"))
    if cards_total is None:
        cards_total = sum(_num(e.get("count")) for e in cards.values() if isinstance(e, dict))
    cards_distinct_total = _optional_num(stats.get("cards_distinct_total"))
    if cards_distinct_total is None:
        cards_distinct_total = _optional_num(stats.get("distinct_cards"))
    if cards_distinct_total is None:
        cards_distinct_total = len([cid for cid in cards if cid != "rc_wasted"])
    catalog_size = _optional_num(stats.get("catalog_size"))
    if catalog_size is None:
        catalog_size = len([c for c in collection_mod.CARDS if c[3] != "faded"])

    return {
        "medals_earned_in_year": medals_in_year,
        "medals_earned_total": _int(medals_earned_total),
        "medals_total": _int(medals_total),
        "cards_collected_in_year": _int(collected),
        "cards_distinct_in_year": len(distinct),
        "cards_total": _int(cards_total),
        "cards_distinct_total": _int(cards_distinct_total),
        "catalog_size": _int(catalog_size),
        "by_rarity_in_year": {r: _int(v) for r, v in by_rarity.items()},
        "recent_in_year": recent,
        "stats": {"lifetime_tokens": _int(_num(stats.get("lifetime_tokens"))),
                  "lifetime_cost_cny": round(float(_num(stats.get("lifetime_cost_cny"))), 2),
                  "longest_streak": _int(_num(stats.get("longest_streak"))),
                  "active_days": _int(_num(stats.get("active_days")))},
    }


def compute_year_summary(snapshot, table, runtime_dir, store, now, year=_DEFAULT_YEAR, zone=DISPLAY_ZONE):
    """All-device natural-year summary; a pure projection of cached data."""
    snapshot = snapshot if isinstance(snapshot, dict) else {}
    store = store if isinstance(store, dict) else {}
    year = int(year)
    local_device = store.get("local_device") or ""
    restored = restored_sections(runtime_dir, snapshot, local_device) \
        if runtime_dir is not None else {"rows": [], "images": [], "credits": []}
    rows, restored_in_year, remote_devices = _collect_rows(snapshot, runtime_dir, store, restored, year)
    images_by_day = _image_days(snapshot, runtime_dir, store, restored, year)

    factor = Decimal(str(table.fx_rate)) if table is not None and table.currency == "USD" else Decimal(1)
    totals_fields = {key: 0 for key in _TOKEN_FIELDS}
    total_tokens = 0
    total_requests = 0
    total_cost = Decimal(0)
    unpriced = set()
    cost_is_lower_bound = False
    by_app = {}
    by_model = {}
    by_model_name = {}
    day_tokens = {}
    day_cost = {}
    day_requests = {}

    for row in rows:
        tokens = _int(row["total_tokens"])
        requests = _int(row["requests"])
        total_tokens += tokens
        total_requests += requests
        for key in _TOKEN_FIELDS:
            totals_fields[key] += row[key]
        app, model = row["app"], row["model"]
        app_entry = by_app.setdefault(app, {"tokens": 0, "requests": 0, "cost": Decimal(0), "unpriced_tokens": 0})
        app_entry["tokens"] += tokens
        app_entry["requests"] += requests
        model_entry = by_model.setdefault((app, model), {"tokens": 0, "requests": 0, "cost": Decimal(0), "unpriced_tokens": 0})
        model_entry["tokens"] += tokens
        model_entry["requests"] += requests
        nm_entry = by_model_name.setdefault(model, {"tokens": 0, "requests": 0, "cost": Decimal(0),
                                                    "unpriced_tokens": 0, "apps": {}})
        nm_entry["tokens"] += tokens
        nm_entry["requests"] += requests
        nm_entry["apps"][app] = nm_entry["apps"].get(app, 0) + tokens
        pattern = table.match(model) if table is not None else None
        if pattern is not None:
            amount = table.cost_for(row, pattern) * factor
        else:
            amount = Decimal(0)
            if tokens > 0:
                unpriced.add(model)
                cost_is_lower_bound = True
                app_entry["unpriced_tokens"] += tokens
                model_entry["unpriced_tokens"] += tokens
                nm_entry["unpriced_tokens"] += tokens
        total_cost += amount
        app_entry["cost"] += amount
        model_entry["cost"] += amount
        day = row["date"]
        day_tokens[day] = day_tokens.get(day, 0) + tokens
        day_requests[day] = day_requests.get(day, 0) + requests
        day_cost[day] = day_cost.get(day, Decimal(0)) + amount

    all_days = sorted(set(day_tokens) | set(images_by_day))
    daily = []
    active_dates = []
    for day in all_days:
        tokens = _int(day_tokens.get(day, 0))
        requests = _int(day_requests.get(day, 0))
        cost = day_cost.get(day, Decimal(0))
        images = images_by_day.get(day, 0)
        if tokens == 0 and requests == 0 and cost == 0 and images == 0:
            continue
        active_dates.append(day)
        daily.append({"date": day, "tokens": tokens, "requests": requests,
                      "cost_cny": round(float(cost), 2), "images": _int(images)})

    monthly_totals = {f"{year:04d}-{month:02d}": {"tokens": 0, "requests": 0, "cost": Decimal(0),
                                                  "images": 0, "active": set()}
                      for month in range(1, 13)}
    for day in active_dates:
        bucket = monthly_totals.get(day[:7])
        if bucket is not None:
            bucket["active"].add(day)
    for day in day_tokens:
        bucket = monthly_totals.get(day[:7])
        if bucket is not None:
            bucket["tokens"] += _int(day_tokens[day])
            bucket["requests"] += _int(day_requests.get(day, 0))
            bucket["cost"] += day_cost.get(day, Decimal(0))
    for day, count in images_by_day.items():
        bucket = monthly_totals.get(day[:7])
        if bucket is not None:
            bucket["images"] += count
    monthly = [{"month": month, "tokens": _int(b["tokens"]), "requests": _int(b["requests"]),
                "cost_cny": round(float(b["cost"]), 2), "images": _int(b["images"]),
                "active_days": len(b["active"])}
               for month, b in monthly_totals.items()]

    def share(value, whole):
        return round(value / whole, 4) if whole else 0.0

    apps = [{"app": app, "tokens": _int(e["tokens"]), "requests": _int(e["requests"]),
             "cost_cny": round(float(e["cost"]), 2), "share": share(e["tokens"], total_tokens),
             "unpriced_tokens": _int(e["unpriced_tokens"])}
            for app, e in sorted(by_app.items(), key=lambda item: (-item[1]["tokens"], item[0]))]
    models = [{"model": model, "app": app, "tokens": _int(e["tokens"]), "requests": _int(e["requests"]),
               "cost_cny": round(float(e["cost"]), 2), "share": share(e["tokens"], total_tokens),
               "unpriced_tokens": _int(e["unpriced_tokens"])}
              for (app, model), e in sorted(by_model.items(),
                                            key=lambda item: (-item[1]["tokens"], item[0][0], item[0][1]))][:15]
    # Cross-app model leaderboard (not capped to 15): the same model used in two
    # apps is one model, and >15 distinct models must not disappear from totals.
    MODEL_NAME_CAP = 200
    ranked_models = sorted(by_model_name.items(), key=lambda kv: (-kv[1]["tokens"], kv[0]))
    listed_models = ranked_models[:MODEL_NAME_CAP]
    omitted_models = ranked_models[MODEL_NAME_CAP:]
    models_by_name = []
    for model, e in listed_models:
        top_apps = sorted(e["apps"].items(), key=lambda kv: (-kv[1], kv[0]))[:3]
        models_by_name.append({
            "model": model, "tokens": _int(e["tokens"]), "requests": _int(e["requests"]),
            "cost_cny": round(float(e["cost"]), 2), "share": share(e["tokens"], total_tokens),
            "unpriced_tokens": _int(e["unpriced_tokens"]), "app_count": len(e["apps"]),
            "apps": [{"app": app_id_str, "tokens": _int(t), "share_of_model": share(t, e["tokens"])}
                     for app_id_str, t in top_apps],
        })
    model_ranking_summary = {
        "total_models": len(ranked_models),
        "listed_models": len(models_by_name),
        "omitted_models": len(omitted_models),
        "omitted_tokens": _int(sum(e["tokens"] for _m, e in omitted_models)),
        "listed_tokens": _int(sum(e["tokens"] for _m, e in listed_models)),
    }

    best_day = best_cost_day = best_month = longest_streak = None
    if daily:
        top_tokens = max(daily, key=lambda d: d["tokens"])
        top_cost = max(daily, key=lambda d: d["cost_cny"])
        best_day = {"date": top_tokens["date"], "tokens": top_tokens["tokens"],
                    "cost_cny": top_tokens["cost_cny"]}
        best_cost_day = {"date": top_cost["date"], "tokens": top_cost["tokens"],
                         "cost_cny": top_cost["cost_cny"]}
        top_month = max(monthly, key=lambda m: m["tokens"])
        best_month = {"month": top_month["month"], "tokens": top_month["tokens"],
                      "cost_cny": top_month["cost_cny"]}
        run, previous, run_start, best = 0, None, None, None
        for day in active_dates:
            current = date.fromisoformat(day)
            if previous is not None and (current - previous).days == 1:
                run += 1
            else:
                run, run_start = 1, day
            if best is None or run > best["days"]:
                best = {"days": run, "start": run_start, "end": day}
            previous = current
        longest_streak = best
    active_days = len(active_dates)
    cost_total = round(float(total_cost), 2)
    image_count = _int(sum(images_by_day.values()))
    image_best = min(images_by_day.items(), key=lambda item: (-item[1], item[0])) \
        if images_by_day else None
    image_stats = {
        "count": image_count,
        "cost_cny": _local_image_cost_cny(snapshot, year),
        "days": sum(1 for count in images_by_day.values() if count > 0),
        "avg_per_active_day": round(image_count / active_days, 2) if active_days else 0.0,
        "best_day": {"date": image_best[0], "images": _int(image_best[1])} if image_best else None,
        "monthly": [{"month": entry["month"], "images": entry["images"]} for entry in monthly],
        "basis": IMAGE_BASIS,
    }
    cache_denominator = totals_fields["fresh_input"] + totals_fields["cache_read"] + totals_fields["cache_write"]

    now_local = datetime.fromtimestamp(now, zone)
    # Past years are complete through 12-31; the current (or a future) year is
    # partial and reports today's date in the target timezone.
    today = now_local.date().isoformat()
    through_day = f"{year:04d}-12-31" if year < now_local.year else today

    generated = timestamp(now)
    return {
        "schema": 1,
        "year": year,
        "timezone": str(zone),
        "generated_at": generated,
        "through_day": through_day,
        "scope": "all_devices",
        "basis": YEAR_BASIS,
        "totals": {
            "tokens": _int(total_tokens), "requests": _int(total_requests),
            "fresh_input": _int(totals_fields["fresh_input"]), "output": _int(totals_fields["output"]),
            "reasoning": _int(totals_fields["reasoning"]), "cache_read": _int(totals_fields["cache_read"]),
            "cache_write": _int(totals_fields["cache_write"]),
            "unclassified": _int(totals_fields["unclassified"]),
            "cache_hit_rate": (totals_fields["cache_read"] / cache_denominator) if cache_denominator else None,
            "cost_cny": cost_total,
            "cost_is_lower_bound": cost_is_lower_bound,
            "images": image_count,
            "active_days": active_days,
            "days_in_year": (date(year + 1, 1, 1) - date(year, 1, 1)).days,
            "app_count": len(by_app),
            "model_count": len({model for _app, model in by_model}),
            "device_count": 1 + len(remote_devices),
        },
        "daily": daily,
        "monthly": monthly,
        "by_app": apps,
        "by_model": models,
        "by_model_name": models_by_name,
        "model_ranking_summary": model_ranking_summary,
        "peaks": {
            "best_day": best_day,
            "best_cost_day": best_cost_day,
            "best_month": best_month,
            "longest_streak": longest_streak,
            "avg_tokens_per_active_day": round(total_tokens / active_days, 2) if active_days else 0.0,
            "avg_cost_per_active_day": round(float(total_cost) / active_days, 2) if active_days else 0.0,
        },
        "image_stats": image_stats,
        "collection": _collection_summary(snapshot, runtime_dir, store, year, zone),
        "notes": {
            "sources_without_daily_detail": _sources_without_daily_detail(snapshot),
            "unpriced_models": sorted(unpriced),
            "has_synced_devices": bool(remote_devices),
            "includes_restored": restored_in_year > 0,
        },
    }
