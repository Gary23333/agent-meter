"""Pooling the trackers' own published answers into a band and a weighted median.

Weights come only from what each site reports about itself (confidence,
calibration state, sample size, freshness). Our opinion of a site never enters,
and a site's unpublished internals are never mixed in: they stay visible as
metadata next to the pooled number.
"""

MAX_SOURCE_AGE_HOURS = 48
# Weight inputs are the sources' own reported quality, not our judgement of them.
CONFIDENCE_WEIGHT = {"high": 1.0, "medium": 0.7, "low": 0.4}
UNKNOWN_CONFIDENCE_WEIGHT = 0.4
CALIBRATION_WEIGHT = {"calibrated": 1.25, "experimental": 0.8}
FRESH_NEAR_HOURS = 6
FRESH_MID_HOURS = 24
# Two answers this far apart (in percentage points) are "split", not "close".
CLOSE_SPREAD = 15
# Cumulative weights are sums of floats; an exact half must not flip on rounding noise.
HALF = 0.5 - 1e-9


def _freshness(age_hours):
    if age_hours is None:
        # No trusted observation time is not a penalty; the payload says so.
        return 1.0, "updated_at_unreported"
    if age_hours <= FRESH_NEAR_HOURS:
        return 1.0, None
    if age_hours <= FRESH_MID_HOURS:
        return 0.7, "updated_at_24h_plus"
    if age_hours <= MAX_SOURCE_AGE_HOURS:
        return 0.5, "updated_at_48h_plus"
    return None, "forecast_source_stale"


def pooled_value(row, horizon):
    """The source's own published answer; internals only when nothing is published."""
    published, model = row.get("headline_" + horizon), row.get("raw_" + horizon)
    if published is not None:
        return published, "published_answer"
    if model is not None:
        return model, "cadence_model_fallback"
    return None, "no_answer"


def _age_hours(row, now):
    """Age of the reading: the site's own update time, else when we last read it.

    A row kept after a failed refresh reports no fresher time than its last read,
    so a source without ``updated_at`` still ages instead of staying "fresh".
    """
    stamp = (row.get("updated_at") or {}).get("epoch_seconds") if isinstance(row.get("updated_at"), dict) else None
    if stamp is None and row.get("status") == "stale":
        stamp = (row.get("observed_at") or {}).get("epoch_seconds") if isinstance(row.get("observed_at"), dict) else None
    return None if stamp is None else max(0.0, round((now - stamp) / 3600, 2))


def score_source(row, now):
    """Weight = self-reported confidence x calibration x sample x freshness."""
    if row.get("status") not in ("available", "stale"):
        return None, {"excluded": row.get("reason") or "source_unavailable"}
    age = _age_hours(row, now)
    fresh, freshness_note = _freshness(age)
    reported = row.get("self_reported") or {}
    confidence = reported.get("confidence")
    confidence_weight = CONFIDENCE_WEIGHT.get(confidence, UNKNOWN_CONFIDENCE_WEIGHT)
    notes = [] if confidence in CONFIDENCE_WEIGHT else ["confidence_unrecognized:" + str(confidence)]
    calibration = (reported.get("calibration") or reported.get("backtest") or {}).get("24h") or {}
    state = calibration.get("state")
    cadence = row.get("cadence") or {}
    sample = cadence.get("interval_sample")
    if sample is None:
        sample_weight, sample_note = 1.0, "interval_sample_unreported"
    elif sample >= 30:
        sample_weight, sample_note = 1.0, None
    elif sample >= 8:
        sample_weight, sample_note = 0.85, None
    else:
        sample_weight, sample_note = 0.6, None
    if freshness_note:
        notes.append(freshness_note)
    if sample_note:
        notes.append(sample_note)
    if fresh is None:
        return None, {"excluded": freshness_note}
    components = {"age_hours": age, "confidence": confidence, "confidence_weight": confidence_weight,
                  "calibration_state": state, "calibration_weight": CALIBRATION_WEIGHT.get(state, 1.0),
                  "calibration_sample": calibration.get("sample"), "calibration_brier": calibration.get("brier"),
                  "interval_sample": sample, "sample_basis": cadence.get("sample_basis"),
                  "sample_weight": sample_weight, "freshness_weight": fresh, "notes": notes,
                  "weight": round(confidence_weight * CALIBRATION_WEIGHT.get(state, 1.0) * sample_weight * fresh, 4)}
    return components["weight"], components


def weighted_median(entries):
    """Lower weighted median of (value, weight) pairs: the first value whose
    cumulative share reaches one half. Entries must already be sorted by value."""
    total = sum(weight for _, weight in entries) or 1.0
    running = 0.0
    for value, weight in entries:
        running += weight / total
        if running >= HALF:
            return value
    return entries[-1][0]


def combine(rows, now):
    usable = []
    for row in rows:
        weight, components = score_source(row, now)
        row["weight_components"] = components
        row["weight"] = weight
        if weight and pooled_value(row, "24h")[0] is not None:
            usable.append(row)
    pooled = {"status": "no_usable_source", "horizons": {}, "sources_used": [], "n_sources": 0}
    if usable:
        pooled = {"status": "available", "pooled_field": "each site's own published answer",
                  "internals_kept_as": "raw_24h and raw_48h per source",
                  "weights_are": "self_reported_quality_only", "median_rule": "lower_weighted_median",
                  "sources_used": [row["source"] for row in usable], "n_sources": len(usable), "horizons": {}}
        for horizon in ("24h", "48h"):
            entries = []
            for row in usable:
                value, basis = pooled_value(row, horizon)
                if value is None:
                    continue
                entries.append((round(value, 2), row["weight"], row["source"], basis))
            if not entries:
                continue
            entries.sort()
            low, high = entries[0][0], entries[-1][0]
            spread = round(high - low, 2)
            median = weighted_median([(value, weight) for value, weight, _, _ in entries])
            pooled["horizons"][horizon] = {"min": low, "max": high, "spread": spread, "n": len(entries),
                                           "weighted_median": round(median, 2),
                                           "values": [{"source": source, "percent": value, "basis": basis}
                                                      for value, _, source, basis in entries],
                                           "agreement": "close" if spread <= CLOSE_SPREAD else "split"}
    return pooled
