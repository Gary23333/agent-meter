"""Durable, high-water usage history owned by AgentMeter.

The live snapshot can shrink when a third-party ledger disappears. This store
keeps independent daily rollups so those deletions do not erase what was
already measured. Remote buckets are restored from encrypted sync payloads;
the local bucket survives leaving a sync space. No request detail, paths,
account labels or credentials enter this file.
"""
import copy
import json
import shutil
import time
from pathlib import Path
from threading import RLock

STORE_NAME = "usage-archive.json"
STORE_SCHEMA = 1
SECTIONS = ("rows", "images", "credits")
_LOCK = RLock()


def store_path(runtime_dir):
    return Path(runtime_dir) / STORE_NAME


def _empty_bucket():
    return {name: [] for name in SECTIONS}


def _empty():
    return {"schema": STORE_SCHEMA, "local": _empty_bucket(), "devices": {}, "updated_at": None}


def _bucket(value):
    if not isinstance(value, dict):
        return _empty_bucket()
    return {name: [dict(row) for row in value.get(name) or [] if isinstance(row, dict)]
            if isinstance(value.get(name), list) else [] for name in SECTIONS}


def load_store(runtime_dir):
    """Read valid buckets independently; a damaged file never becomes a crash."""
    try:
        value = json.loads(store_path(runtime_dir).read_text(encoding="utf-8-sig"))
    except (OSError, ValueError, RecursionError):
        return _empty()
    if not isinstance(value, dict) or value.get("schema") != STORE_SCHEMA:
        return _empty()
    devices = value.get("devices")
    return {"schema": STORE_SCHEMA, "local": _bucket(value.get("local")),
            "devices": {device: _bucket(bucket) for device, bucket in (devices or {}).items()
                        if isinstance(device, str) and device} if isinstance(devices, dict) else {},
            "updated_at": value.get("updated_at") if isinstance(value.get("updated_at"), (int, float)) else None}


def read_error(runtime_dir):
    """Distinguish a missing archive from one that must not be replaced blindly."""
    path = store_path(runtime_dir)
    if not path.exists():
        return None
    try:
        value = json.loads(path.read_text(encoding="utf-8-sig"))
    except (OSError, ValueError, RecursionError):
        return "usage_archive_read_failed"
    return None if isinstance(value, dict) and value.get("schema") == STORE_SCHEMA else "usage_archive_read_failed"


def _save(runtime_dir, store):
    from .collector import atomic_json

    if read_error(runtime_dir) is not None:
        # Keep the evidence for a later cloud restore or manual inspection. A
        # failed backup aborts the write instead of destroying the old file.
        backup = store_path(runtime_dir).with_name("usage-archive-damaged.json")
        if not backup.exists():
            shutil.copy2(store_path(runtime_dir), backup)
    store["updated_at"] = time.time()
    atomic_json(store_path(runtime_dir), store)
    return store


def _key(section, row):
    source = row.get("source") or row.get("app") or ""
    if section == "rows":
        return (source, row.get("date") or "", row.get("app") or "", row.get("model") or "")
    if section == "images":
        return (source, row.get("date") or "", row.get("app") or "", "")
    return (source, row.get("date") or "", row.get("app") or "", row.get("unit") or "")


def _total(section, row):
    if section == "rows":
        return row.get("total_tokens") or 0
    if section == "images":
        return row.get("images") or 0
    return row.get("credits") or 0


def _requests(row):
    value = row.get("requests") or 0
    return value if isinstance(value, (int, float)) and not isinstance(value, bool) else 0


def _observed(row):
    value = row.get("observed_at") or 0
    return float(value) if isinstance(value, (int, float)) and not isinstance(value, bool) else 0.0


def _winner(section, current, incoming):
    left_semantics = current.get("semantics") or ""
    right_semantics = incoming.get("semantics") or ""
    if left_semantics and right_semantics and left_semantics != right_semantics:
        return incoming if _observed(incoming) >= _observed(current) else current
    left = (_total(section, current), _requests(current), _observed(current))
    right = (_total(section, incoming), _requests(incoming), _observed(incoming))
    return incoming if right >= left else current


def merge_bucket(current, incoming):
    """Merge two buckets without double-counting or lowering unchanged rows."""
    current = _bucket(current)
    incoming = _bucket(incoming)
    out = {}
    for section in SECTIONS:
        rows = {_key(section, row): row for row in current[section]}
        for row in incoming[section]:
            key = _key(section, row)
            rows[key] = _winner(section, rows[key], row) if key in rows else row
        out[section] = [rows[key] for key in sorted(rows, key=lambda item: tuple(str(x) for x in item))]
    return out


def observe_snapshot(runtime_dir, snapshot):
    from .sync_payload import credit_rows, image_rows, usage_rows

    record = {"rows": usage_rows(snapshot, "local"),
              "images": image_rows(snapshot), "credits": credit_rows(snapshot)}
    with _LOCK:
        store = load_store(runtime_dir)
        store["local"] = merge_bucket(store["local"], record)
        return _save(runtime_dir, store)


def seed_snapshot(runtime_dir, snapshot):
    """One-time migration from the last raw display snapshot."""
    store = load_store(runtime_dir)
    if any(store["local"][name] for name in SECTIONS):
        return store
    return observe_snapshot(runtime_dir, snapshot)


def merge_payload(runtime_dir, record, *, own=False):
    """Merge a decrypted payload into the local or one remote archive bucket."""
    archive = record.get("archive") if isinstance(record.get("archive"), dict) else {}
    bucket = {name: list(archive.get(name) or record.get(name) or []) for name in SECTIONS}
    device = record.get("device")
    if not own and (not isinstance(device, str) or not device):
        raise ValueError("invalid_device")
    with _LOCK:
        store = load_store(runtime_dir)
        if own:
            store["local"] = merge_bucket(store["local"], bucket)
        else:
            store["devices"][device] = merge_bucket(store["devices"].get(device), bucket)
        return _save(runtime_dir, store)


def local_sections(runtime_dir, device=None):
    store = load_store(runtime_dir)
    bucket = copy.deepcopy(store["local"])
    if device:
        for row in bucket["rows"]:
            row["device"] = device
    return bucket


def remote_sections(runtime_dir, device, section):
    store = load_store(runtime_dir)
    bucket = store["devices"].get(device) or _empty_bucket()
    return [row for row in bucket[section] if isinstance(row, dict)]


def has_remote_archive(runtime_dir, device):
    return device in load_store(runtime_dir)["devices"]


def forget_device(runtime_dir, device):
    with _LOCK:
        store = load_store(runtime_dir)
        store["devices"].pop(device, None)
        return _save(runtime_dir, store)


def reset_remote(runtime_dir):
    """Leaving a space removes remote copies, never this machine's own history."""
    with _LOCK:
        store = load_store(runtime_dir)
        store["devices"] = {}
        return _save(runtime_dir, store)


def reconcile_remote(runtime_dir, active_devices):
    active = set(active_devices)
    with _LOCK:
        store = load_store(runtime_dir)
        retained = {device: bucket for device, bucket in store["devices"].items() if device in active}
        if retained != store["devices"]:
            store["devices"] = retained
            return _save(runtime_dir, store)
        return store


def _restored_token_rows(archived, live):
    live_by_key = {_key("rows", row): row for row in live}
    out = []
    for row in archived:
        key = _key("rows", row)
        current = live_by_key.get(key)
        if current is None:
            out.append(row)
            continue
        # A fresh source with changed semantics is authoritative even when its
        # corrected value is lower. Same-semantics rows may only grow.
        if row.get("semantics") and current.get("semantics") \
                and row["semantics"] != current["semantics"]:
            continue
        previous_total = _total("rows", row)
        live_total = _total("rows", current)
        if previous_total <= live_total:
            continue
        difference = previous_total - live_total
        out.append({"date": row["date"], "app": row["app"], "model": row["model"],
                    "device": row.get("device"), "source": row.get("source"),
                    "semantics": row.get("semantics"), "observed_at": row.get("observed_at"),
                    "requests": max(0, _requests(row) - _requests(current)),
                    "fresh_input": 0, "output": 0, "reasoning": 0, "cache_read": 0, "cache_write": 0,
                    "unclassified": difference, "total_tokens": difference})
    return out


def _restored_day_rows(section, archived, live):
    live_by_key = {_key(section, row): row for row in live}
    out = []
    for row in archived:
        current = live_by_key.get(_key(section, row))
        if current is None:
            out.append(row)
            continue
        previous, present = _total(section, row), _total(section, current)
        if previous <= present:
            continue
        restored = dict(row)
        restored["images" if section == "images" else "credits"] = previous - present
        if section == "credits":
            restored["requests"] = max(0, _requests(row) - _requests(current))
        if section == "images" and isinstance(row.get("estimated_cost"), (int, float)) \
                and isinstance(current.get("estimated_cost"), (int, float)):
            restored["estimated_cost"] = max(0, row["estimated_cost"] - current["estimated_cost"])
        out.append(restored)
    return out


def restored_sections(runtime_dir, snapshot, local_device):
    """Only the archived portion absent from live rows, never a second copy."""
    from .sync_payload import credit_rows, image_rows, usage_rows

    archived = local_sections(runtime_dir, local_device)
    live = {"rows": usage_rows(snapshot, local_device),
            "images": image_rows(snapshot), "credits": credit_rows(snapshot)}
    return {"rows": _restored_token_rows(archived["rows"], live["rows"]),
            "images": _restored_day_rows("images", archived["images"], live["images"]),
            "credits": _restored_day_rows("credits", archived["credits"], live["credits"])}


def status(runtime_dir):
    store = load_store(runtime_dir)
    local = store["local"]
    dates = [row.get("date") for name in SECTIONS for row in local[name]
             if isinstance(row.get("date"), str)]
    return {"rows": sum(len(local[name]) for name in SECTIONS),
            "token_rows": len(local["rows"]),
            "oldest_day": min(dates) if dates else None,
            "newest_day": max(dates) if dates else None,
            "remote_devices": len(store["devices"]),
            "updated_at": store.get("updated_at")}
