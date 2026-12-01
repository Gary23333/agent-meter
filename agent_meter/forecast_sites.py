"""The third-party Codex reset trackers: one adapter per site, one common row shape.

A "Tibo reset" is a global limit reset with no fixed schedule, so none of this
ever becomes an account's own ``reset_time``. Each adapter keeps its site's own
published answer (``headline_*``) apart from the site's internals (``raw_*``):
willreset ran cadence-v1 in the morning and evidence-v2 the same afternoon with
raw_* going to zero, so only the published answer is safe to pool.

Units are explicit per field. A published percentage and a 0-1 model share look
alike for the values that matter most (1 and 0.5 are both legitimate), so no
helper guesses which one it was given.
"""

import math
import re

from .model import SourceError, timestamp
from .transport import get_json, get_text

# All three sites answer Python's default User-Agent with 403.
USER_AGENT = "AgentMeter/0.5 (macOS menu bar usage app; read-only)"
JSON_HEADERS = {"User-Agent": USER_AGENT, "Accept": "application/json"}
HTML_HEADERS = {"User-Agent": USER_AGENT, "Accept": "text/html"}

SUMMARY_LIMIT = 240

SOURCES = {
    "willreset": {"name": "Will Codex Reset", "forecast": "https://willreset.com/api/forecast",
                  "history": "https://willreset.com/api/timeline"},
    "codex_reset": {"name": "Tibo Radar", "forecast": "https://codex-reset.com/api/forecast",
                    "history": "https://codex-reset.com/api/timeline"},
    "codexreset_org": {"name": "Codex Reset Monitor", "forecast": "https://codexreset.org/"},
}


# ------------------------------------------------------------------ value helpers

def _stamp(value):
    """ISO from these sites carries 9 fractional digits; 3.9 parses 6 at most."""
    if not isinstance(value, str):
        return None
    text = value.strip()
    if not text or text.startswith("0001-01-01"):
        return None
    text = re.sub(r"(\.\d{6})\d+", r"\1", text)
    try:
        return timestamp(text)
    except SourceError:
        return None


def _real(value):
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value):
        return None
    return float(value)


def _percent(value):
    """A number that is already a percentage. Model shares go through ``_fraction``."""
    number = _real(value)
    return round(number, 2) if number is not None and 0 <= number <= 100 else None


def _fraction(value):
    """A 0-1 share, returned as a percentage."""
    number = _real(value)
    return round(number * 100, 2) if number is not None and 0 <= number <= 1 else None


def _number(value):
    number = _real(value)
    return round(number, 4) if number is not None else None


def _integer(value):
    return value if isinstance(value, int) and not isinstance(value, bool) and value >= 0 else None


def _pair(value):
    """Already-percent pairs (willreset ranges) as [low, high]."""
    if not isinstance(value, (list, tuple)) or len(value) != 2:
        return None
    low, high = _percent(value[0]), _percent(value[1])
    return [low, high] if low is not None and high is not None and low <= high else None


def _fraction_pair(value):
    if not isinstance(value, dict):
        return None
    low, high = _fraction(value.get("lower")), _fraction(value.get("upper"))
    return [low, high] if low is not None and high is not None and low <= high else None


def _text(value, limit=SUMMARY_LIMIT):
    if not isinstance(value, str):
        return None
    text = re.sub(r"\s+", " ", value).strip()
    if not text:
        return None
    return (text[:limit] + "…") if len(text) > limit else text


def _url(value):
    return value[:200] if isinstance(value, str) and value.startswith("https://") else None


START_KEYS = ("start_at", "start", "from", "open", "window_start")
END_KEYS = ("end_at", "end", "until", "to", "close", "window_end", "expected_at")


def _machine_window(value):
    """An unambiguous instant, or a window with its edges and focal instant.

    The announcement's own timestamp is not a landing time, so a bare ``at`` is
    only read when nothing better is there. The site's wording of the window
    (label, time zone, what the focal instant means) rides along unchanged.
    """
    if isinstance(value, str):
        at = _stamp(value)
        return {"close_at": at} if at else None
    if not isinstance(value, dict):
        return None
    out = {}
    for names, edge in ((START_KEYS, "open_at"), (END_KEYS, "close_at")):
        for key in names:
            if _stamp(value.get(key)):
                out[edge] = _stamp(value[key])
                break
    target = _stamp(value.get("target_at"))
    if target:
        out["target_at"] = target
    if not out and _stamp(value.get("at")):
        out["close_at"] = _stamp(value["at"])
    if not out:
        return None
    for source_key, name, limit in (("label", "label", 80), ("time_zone", "time_zone", 40),
                                    ("timezone", "time_zone", 40), ("target_kind", "target_kind", 16)):
        text = _text(value.get(source_key), limit)
        if text and name not in out:
            out[name] = text
    return out


# ------------------------------------------------------------------ willreset

def normalize_willreset(payload, now):
    row = {"source": "willreset", "name": SOURCES["willreset"]["name"],
           "updated_at": _stamp(payload.get("computed_at")),
           "model_version": _text(payload.get("model_version"), 60),
           "raw_24h": _fraction(payload.get("raw_24")), "raw_48h": _fraction(payload.get("raw_48")),
           "band_24h": _pair(payload.get("range_24")), "band_48h": _pair(payload.get("range_48")),
           "headline_24h": _percent(payload.get("prob_24")), "headline_48h": _percent(payload.get("prob_48")),
           "answered": _text(payload.get("answer"), 40)}
    promise = payload.get("promise")
    if isinstance(promise, dict) and promise.get("active"):
        floor = _percent(promise.get("percent"))
        row["promise"] = {"label": _text(promise.get("label"), 120), "quote": _text(promise.get("quote"), 200),
                         "url": _url(promise.get("url")), "at": _stamp(promise.get("at")),
                         "floor_percent": floor,
                         # The site's own rule: a named clock scores 93, a bare
                         # promise 83. The clock itself stays inside prose.
                         "has_clock": floor == 93,
                         "basis": "third_party_promise_overlay"}
    row["self_reported"] = {"confidence": _text(payload.get("confidence"), 20),
                            "note": _text(payload.get("confidence_note")), "backtest": None, "calibration": None}
    row["cadence"] = {"interval_sample": _integer(payload.get("sample")),
                      "sample_basis": "all_verified_intervals",
                      "median_gap_days": _number(payload.get("median_gap_days")),
                      "mean_gap_days": _number(payload.get("mean_gap_days")),
                      "longest_gap_days": _number(payload.get("longest_gap_days")),
                      "age_days": _number(payload.get("age_days"))}
    row["last_reset"] = {"at": _stamp(payload.get("last_reset_at")), "post_id": _text(payload.get("last_reset_id"), 40),
                        "url": _url(payload.get("last_reset_url")), "text": _text(payload.get("last_reset_text"), 120)}
    hour = payload.get("peak_hour_utc")
    row["typical_window"] = {"label": _text(payload.get("peak_label"), 40), "timezone": "UTC",
                             "start_hour": hour if isinstance(hour, int) and not isinstance(hour, bool) else None,
                             "end_hour": None}
    return row


# ------------------------------------------------------------------ codex-reset.com

def _announced_window(payload, alert):
    """The clocked window of an announced reset, from the site's own signal.

    ``official_signal.window`` carries ``start_at`` (the announcement), ``end_at``
    and ``target_at`` (what the post named, e.g. "around 4pm PST"). The signal's
    top-level ``at`` is the post's own time and must not become a landing time.
    ``teased_window`` is the older shape; an active alert repeats the same window.
    """
    signal = payload.get("official_signal")
    window = _machine_window(signal.get("window")) if isinstance(signal, dict) else None
    if window is None:
        window = _machine_window(payload.get("teased_window"))
    if window is None and isinstance(alert, dict) and alert.get("state") == "active":
        window = _machine_window(alert.get("window"))
    return signal if isinstance(signal, dict) else None, window


def _promise(payload, probabilities, alert):
    signal, window = _announced_window(payload, alert)
    floor = _percent(probabilities.get("commitment_floor_percent"))
    if window is None and (signal is None or floor is None):
        return None
    meta = signal or {}
    score = meta.get("score") if isinstance(meta.get("score"), dict) else {}
    promise = {"basis": "third_party_announced_window" if window else "third_party_promise_overlay",
               "label": (window or {}).get("label"), "quote": _text(meta.get("summary"), 200),
               "url": _url(meta.get("url")), "at": _stamp(meta.get("at")), "floor_percent": floor,
               "has_clock": window is not None,
               "signal": {"type": _text(meta.get("signal_type"), 30), "tier": _text(meta.get("signal_tier"), 20),
                          "score": _percent(score.get("value"))}}
    if window:
        promise.update(window)
    return promise


def normalize_codex_reset(payload, now):
    probabilities = payload.get("probabilities")
    if not isinstance(probabilities, dict):
        raise SourceError("unsupported_forecast_contract")
    model = payload.get("model")
    row = {"source": "codex_reset", "name": SOURCES["codex_reset"]["name"],
           "updated_at": _stamp(payload.get("updated_at")),
           "model_version": _text(model.get("version"), 60) if isinstance(model, dict) else None,
           "raw_24h": _fraction(probabilities.get("raw_24h")), "raw_48h": _fraction(probabilities.get("raw_48h")),
           # These ranges arrive as fractions, unlike willreset's.
           "band_24h": _fraction_pair(probabilities.get("range_24h")),
           "band_48h": _fraction_pair(probabilities.get("range_48h")),
           "headline_24h": _percent(probabilities.get("rounded_24h")),
           "headline_48h": _percent(probabilities.get("rounded_48h")),
           "signal_state": None, "latest_hint": None}
    alert = payload.get("latest_alert")
    promise = _promise(payload, probabilities, alert)
    if promise:
        row["promise"] = promise
    backtest = payload.get("backtest")
    calibration = None
    if isinstance(backtest, dict):
        calibration = {"24h": {"brier": _number(backtest.get("brier")),
                               "sample": _integer(backtest.get("sample_size")),
                               "state": _text(backtest.get("status"), 20)},
                       "baseline_brier": _number(backtest.get("baseline_brier"))}
    row["self_reported"] = {"confidence": _text(payload.get("confidence"), 20),
                            "note": _text(payload.get("confidence_note")),
                            "backtest": calibration, "calibration": None}
    cadence = payload.get("cadence")
    wait = payload.get("wait_comparison")
    row["cadence"] = {"interval_sample": _integer(wait.get("sample")) if isinstance(wait, dict) else None,
                      "sample_basis": "recent_completed_intervals",
                      "recent_median_gap_days": _number(cadence.get("recent_median_days")) if isinstance(cadence, dict) else None,
                      "recent_interval_sample": _integer(cadence.get("recent_sample")) if isinstance(cadence, dict) else None,
                      "weighted_mean_gap_days": _number(cadence.get("weighted_mean_days")) if isinstance(cadence, dict) else None,
                      "median_gap_days": _number(wait.get("median_days")) if isinstance(wait, dict) else None,
                      "mean_gap_days": _number(wait.get("mean_days")) if isinstance(wait, dict) else None,
                      "longest_gap_days": _number(wait.get("longest_days")) if isinstance(wait, dict) else None,
                      "age_days": _number(payload.get("age_days"))}
    # The real last reset. A live alert is a watch on an announced one and goes
    # under "alert", so a pending announcement never reads as a landed reset.
    row["last_reset"] = {"at": _stamp(payload.get("last_reset_at")), "post_id": None, "url": None, "text": None}
    if isinstance(alert, dict):
        score = alert.get("score")
        row["alert"] = {"id": _text(alert.get("id"), 40), "kind": _text(alert.get("kind"), 20),
                        "state": _text(alert.get("state"), 30),
                        "at": _stamp(alert.get("observed_at") or alert.get("source_at")),
                        "summary": _text(alert.get("summary"), 120), "url": _url(alert.get("url")),
                        "confirmed_by": _text(alert.get("confirmation_source"), 40),
                        "score": _percent(score) if not isinstance(score, dict) else _percent(score.get("value"))}
    window = payload.get("time_window")
    if isinstance(window, dict):
        row["typical_window"] = {"label": _text(window.get("label"), 40), "timezone": _text(window.get("timezone"), 20),
                                 "start_hour": _integer(window.get("start_hour")),
                                 "end_hour": _integer(window.get("end_hour"))}
    context = payload.get("context")
    if isinstance(context, dict):
        row["signal_state"] = _text(context.get("state"), 30)
        primary = context.get("primary_post")
        if isinstance(primary, dict):
            row["latest_hint"] = {"quote": _text(primary.get("quote"), 120), "url": _url(primary.get("url")),
                                  "at": _stamp(primary.get("at")), "signal": _text(primary.get("signal"), 20)}
    return row


# ------------------------------------------------------------------ codexreset.org

ORG_REQUIRED = ("baseScore24h", "score24h", "score48h", "algorithmVersion",
                "forecastConfidence", "nextReassessmentAt", "horizonCalibration")


def _org_head(page):
    """score24h also repeats 400+ times in the history series, so reads stay
    inside the live forecast object head."""
    anchor = page.find("forecast:$R[")
    if anchor < 0:
        raise SourceError("forecast_object_not_found")
    head = page[anchor:anchor + 6000]
    cut = head.find("semanticSignals")
    if cut < 0:
        raise SourceError("forecast_object_not_found")
    head = head[:cut]
    if any(key not in head for key in ORG_REQUIRED):
        raise SourceError("unsupported_forecast_contract")
    return head


def _org_calibration(head):
    out = {}
    for horizon in ("24h", "48h"):
        pattern = r'"' + horizon + r'":[^{]{0,20}\{brierScore:([\d.]+),calibrationSampleSize:(\d+),calibrationState:"([^"]+)"'
        match = re.search(pattern, head)
        if match:
            out[horizon] = {"brier": float(match.group(1)), "sample": int(match.group(2)), "state": match.group(3)}
    if "24h" not in out:
        raise SourceError("unsupported_forecast_contract")
    return out


def normalize_codexreset_org(page, now):
    head = _org_head(page)

    def literal(key):
        match = re.search(re.escape(key) + r":(\d+)", head)
        return int(match.group(1)) if match else None

    def string(key):
        match = re.search(re.escape(key) + r':"([^"]{1,120})"', head)
        return match.group(1) if match else None

    score24, score48 = literal("score24h"), literal("score48h")
    if score24 is None or score48 is None:
        raise SourceError("unsupported_forecast_contract")
    calibration = _org_calibration(head)
    row = {"source": "codexreset_org", "name": SOURCES["codexreset_org"]["name"],
           # nextReassessmentAt is when the site recomputes, not when it last did;
           # this source reports no observation time we can trust for freshness.
           "updated_at": None, "reassessed_at": _stamp(string("nextReassessmentAt")),
           "model_version": _text(string("algorithmVersion"), 60),
           "raw_24h": round(float(score24), 2), "raw_48h": round(float(score48), 2),
           "headline_24h": round(float(score24), 2), "headline_48h": round(float(score48), 2),
           "base_24h": literal("baseScore24h"), "base_48h": literal("baseScore48h"),
           "band_24h": None, "band_48h": None, "promise": None, "signal_state": None,
           "latest_hint": None, "typical_window": None, "last_reset": None}
    row["self_reported"] = {"confidence": _text(string("forecastConfidence"), 20), "note": None,
                            "backtest": None, "calibration": calibration}
    row["cadence"] = {"interval_sample": calibration["24h"]["sample"],
                      "sample_basis": "calibration_backtest_sample",
                      "median_gap_days": None, "mean_gap_days": None, "longest_gap_days": None, "age_days": None}
    return row


NORMALIZERS = {"willreset": normalize_willreset, "codex_reset": normalize_codex_reset,
               "codexreset_org": normalize_codexreset_org}


# ------------------------------------------------------------------ fetching

def error_row(key, code):
    return {"source": key, "name": SOURCES[key]["name"], "status": "error", "reason": code,
            "provenance": SOURCES[key]["forecast"], "updated_at": None,
            "raw_24h": None, "raw_48h": None, "self_reported": None, "cadence": None}


def default_fetchers(with_history):
    """History feeds are heavy; the orchestrator asks for them only on a live refresh."""
    from .forecast_history import normalize_history

    def json_forecast(key, probe, normalizer):
        def run(now):
            payload = get_json(SOURCES[key]["forecast"], headers=JSON_HEADERS, timeout=25)
            if not isinstance(payload, dict) or probe not in payload:
                raise SourceError("unsupported_forecast_contract")
            return normalizer(payload, now)
        return run

    def json_history(key):
        def run():
            return normalize_history(key, get_json(SOURCES[key]["history"], headers=JSON_HEADERS, timeout=25))
        return run

    def html_forecast(now):
        page = get_text(SOURCES["codexreset_org"]["forecast"], headers=HTML_HEADERS,
                        timeout=25, max_bytes=4 * 1024 * 1024)
        return normalize_codexreset_org(page, now)

    return {
        "willreset": {"forecast": json_forecast("willreset", "raw_24", normalize_willreset),
                      "history": json_history("willreset") if with_history else None},
        "codex_reset": {"forecast": json_forecast("codex_reset", "probabilities", normalize_codex_reset),
                        "history": json_history("codex_reset") if with_history else None},
        "codexreset_org": {"forecast": html_forecast, "history": None},
    }
