"""Native credit <-> token equivalence from local per-response billing logs.

Pure projection over local WorkBuddy session files. Never touches currency or
exchange rates, never collects from the network, and never mixes platforms'
credit units. Only model identifiers, numeric token fields, ``credit`` /
``original_credit`` and the standalone ``credit-usage`` counter records are
read; prompt/message text and tool-result echoes are never read or summed.

Why three token/credit regimes must be separated (verified on this machine,
2026-12-24, 12,417 rawUsage records):
- ``credit > 0``: actual platform credit deduction for that model response.
  Empirical ratio ``sum(tokens) / sum(credit)`` is exact for the window.
- ``credit == 0``: free-quota / promotional responses. They produced real
  tokens for 0 credits, so tokens-per-credit is undefined (NOT 0). They are
  only folded into a clearly labelled "blended including free calls" ratio
  for the same SKU, never into the paid-only ratio.
- ``credit is None``: credit was not reported (locally all ``custom-local:``
  bring-your-own-key rows). Those tokens never enter credit ratios.

Linear unit rates (native credits per 1M tokens) are fitted without intercept
with pure-stdlib least squares and validated by exact Decimal ROUND_HALF_UP to
0.01 credits, because platforms round each response's deduction to 2 decimals.
When rates change over time (verified e.g. 2026-12-10 for ``hy4std`` and
multiple 2026 shifts for ``deepseek-v4.1-flash``), contiguous time segments are
fitted separately instead of publishing a misleading all-period average.
"""
from datetime import datetime
from decimal import Decimal, InvalidOperation, ROUND_HALF_UP
import json
import math
from pathlib import Path
from typing import NamedTuple, Optional
from zoneinfo import ZoneInfo

from .model import DISPLAY_ZONE, SourceError, period_bounds, timestamp
from .record_cache import records_cache as _cache

SCHEMA = 1
BASIS = "native_credits_to_tokens_no_currency_conversion"
UNIT = "workbuddy_credits"
PERIODS = ("today", "7d", "30d", "all")
CENT = Decimal("0.01")
MILLION = Decimal(1_000_000)

# 16 MiB shared record cache holds all local files' compact tuples comfortably.
CACHE_NAMESPACE_PREFIX = "credit_tokens_wb_v1"

# Standalone counter records without model tokens (verified: team_member, AudioTranscribe).
AUX_MARKER = b'"credit-usage"'
RAW_MARKER = b'"rawUsage"'


class BillingRecord(NamedTuple):
    ts: float
    sku: str
    model: str
    display: str
    fresh: int
    cache_read: int
    cache_write: int
    output: int
    thinking: int
    credit: Optional[Decimal]
    original_credit: Optional[Decimal]
    has_quota: bool

    @property
    def total_tokens(self):
        return self.fresh + self.cache_read + self.cache_write + self.output


def _token_int(value):
    if isinstance(value, bool) or not isinstance(value, int) or value < 0:
        return None
    return value


def _decimal_or_none(value):
    if isinstance(value, bool) or not isinstance(value, (int, float, Decimal)):
        return None
    try:
        d = Decimal(str(value))
    except (InvalidOperation, ValueError):
        return None
    return d if d.is_finite() else None


def _short_label(value, limit=48):
    if not isinstance(value, str):
        return ""
    text = value.strip()
    return text if 0 < len(text) <= limit else ""


def _parse_file(path):
    """Parse one JSONL file; return (billing_records, aux_records, stats).

    Records are compact tuples so the bounded process-wide cache keeps them
    small. ``credit`` stays Decimal (exact 2-decimal invoice amounts).
    """
    records = []
    aux = []
    stats = {"malformed_lines": 0, "missing_token_fields": 0, "negative_credit_records": 0,
             "cache_identity_mismatches": 0, "anthropic_dialect_records": 0}
    with open(path, "rb") as handle:
        for line in handle:
            has_raw = RAW_MARKER in line
            has_aux = not has_raw and AUX_MARKER in line
            if not has_raw and not has_aux:
                continue
            try:
                obj = json.loads(line)
            except ValueError:
                stats["malformed_lines"] += 1
                continue
            if not isinstance(obj, dict):
                continue
            provider = obj.get("providerData")
            if not isinstance(provider, dict):
                continue
            ts = obj.get("timestamp")
            if isinstance(ts, bool) or not isinstance(ts, (int, float)) or not math.isfinite(ts):
                stats["malformed_lines"] += 1
                continue
            t = ts / 1000.0 if ts > 1e11 else float(ts)

            if has_aux:
                if obj.get("type") != "credit-usage":
                    continue
                c = _decimal_or_none(provider.get("credit"))
                if c is None or c < 0:
                    continue
                source = _short_label(provider.get("source"), 40) or "unknown"
                aux.append((t, source, c))
                continue

            raw = provider.get("rawUsage")
            if not isinstance(raw, dict):
                continue
            prompt_raw = _token_int(raw.get("prompt_tokens"))
            output_raw = _token_int(raw.get("completion_tokens"))
            if prompt_raw is None and output_raw is None:
                stats["missing_token_fields"] += 1
            prompt = prompt_raw or 0
            output = output_raw or 0
            hit = _token_int(raw.get("prompt_cache_hit_tokens"))
            miss = _token_int(raw.get("prompt_cache_miss_tokens"))
            read = _token_int(raw.get("cache_read_input_tokens"))
            write = _token_int(raw.get("cache_creation_input_tokens"))
            if hit is not None or miss is not None:
                if hit is None or miss is None or hit + miss != prompt:
                    stats["cache_identity_mismatches"] += 1
                fresh, cache_read = (miss or 0), (hit or 0)
                cache_write = _token_int(raw.get("prompt_cache_write_tokens")) or 0
            elif read or write:
                stats["anthropic_dialect_records"] += 1
                fresh, cache_read, cache_write = max(0, prompt - (read or 0) - (write or 0)), (read or 0), (write or 0)
            else:
                fresh, cache_read, cache_write = prompt, 0, 0
            thinking = _token_int(raw.get("completion_thinking_tokens")) or 0

            model = _short_label(provider.get("model"), 120) or "unknown"
            sku = _short_label(provider.get("requestModelId"), 120) or model
            display = _short_label(provider.get("requestModelName"), 80)
            credit = _decimal_or_none(raw.get("credit"))
            if credit is not None and credit < 0:
                stats["negative_credit_records"] += 1
            original = _decimal_or_none(raw.get("original_credit"))
            if original is not None and original < 0:
                original = None
            records.append(BillingRecord(t, sku, model, display, fresh, cache_read, cache_write,
                                         output, thinking, credit, original, bool(raw.get("quota"))))
    return records, aux, stats


def load_workbuddy_billing(root):
    """Read local WorkBuddy JSONL billing records with bounded per-file caching."""
    root = Path(root)
    if not root.is_dir():
        raise SourceError("workbuddy_projects_not_found")
    namespace = (CACHE_NAMESPACE_PREFIX, str(root))
    records, aux, seen = [], [], set()
    stats = {k: 0 for k in ("malformed_lines", "missing_token_fields", "negative_credit_records",
                            "cache_identity_mismatches", "anthropic_dialect_records")}
    files_read = 0
    for path in sorted(root.glob("**/*.jsonl")):
        seen.add(str(path))
        try:
            cached = _cache.read(path, _parse_file, namespace)
        except OSError:
            continue
        files_read += 1
        records.extend(cached[0])
        aux.extend(cached[1])
        for key in stats:
            stats[key] += cached[2].get(key, 0)
    _cache.prune(seen, namespace)
    records.sort(key=lambda r: (r.ts, r.sku))
    aux.sort(key=lambda r: (r[0], r[1]))
    stats["files_seen"] = files_read
    return records, aux, stats


# --- Pure numeric helpers (stdlib only) -------------------------------------


def _dec_text(value):
    return format(value, "f")


def _solve3(matrix, vector):
    m = [list(matrix[i]) + [vector[i]] for i in range(3)]
    for i in range(3):
        pivot = max(range(i, 3), key=lambda r: abs(m[r][i]))
        m[i], m[pivot] = m[pivot], m[i]
        if abs(m[i][i]) < 1e-15:
            return None
        div = m[i][i]
        m[i] = [x / div for x in m[i]]
        for r in range(3):
            if r != i and abs(m[r][i]) > 1e-15:
                factor = m[r][i]
                m[r] = [m[r][c] - factor * m[i][c] for c in range(4)]
    out = [m[i][3] for i in range(3)]
    return out if all(math.isfinite(x) for x in out) else None


def _least_squares(rows, max_sample=2000):
    """Fit credits = a*f + b*cr + c*o (tokens in millions) without intercept."""
    n = len(rows)
    if n < 3:
        return None
    stride_count = min(n, max_sample)
    sample_idx = [i * n // stride_count for i in range(stride_count)]
    ata = [[0.0] * 3 for _ in range(3)]
    atb = [0.0] * 3
    for idx in sample_idx:
        r = rows[idx]
        x = (r.fresh / 1e6, r.cache_read / 1e6, r.output / 1e6)
        y = float(r.credit)
        for i in range(3):
            atb[i] += x[i] * y
            xi = x[i]
            for j in range(3):
                ata[i][j] += xi * x[j]
    diag = max(max(ata[i][i] for i in range(3)), 1e-9)
    for i in range(3):
        ata[i][i] += diag * 1e-8
    return _solve3(ata, atb)


def _fast_mismatches(rows, coef):
    bad = 0
    for r in rows:
        pred = (r.fresh * coef[0] + r.cache_read * coef[1] + r.output * coef[2]) / 1e6
        # Half-cent rounding band with tiny numeric tolerance for split search.
        if abs(pred - float(r.credit)) > 0.0052:
            bad += 1
    return bad


def _fast_eval(rows, c_list):
    """Float match count and abs error with half-up rounding tolerance for snapping."""
    m = 0
    err_sum = 0.0
    for r in rows:
        pred = (r.fresh * c_list[0] + r.cache_read * c_list[1] + r.output * c_list[2]) / 1e6
        err = abs(pred - float(r.credit))
        err_sum += err
        rounded = math.floor(pred * 100.0 + 0.5 + 1e-9) / 100.0
        if abs(rounded - float(r.credit)) < 1e-6:
            m += 1
    return m, err_sum


def _decimal_places(value):
    text = format(Decimal(str(value)).normalize(), "f")
    return len(text.split(".")[1]) if "." in text else 0


def _snap_clean_coefficients(paid, coef):
    """Prefer simpler decimal unit rates when exact-cent accuracy is not degraded."""
    n = len(paid)
    cur = [round(float(c), 6) for c in coef]
    cur_m, cur_err = _fast_eval(paid, cur)
    for places in (0, 1, 2, 3, 4):
        step = 10.0 ** (-places)
        for dim in range(3):
            base_val = round(cur[dim], places)
            best_cand = None
            best_key = None
            for k in (-2, -1, 0, 1, 2):
                cand = round(base_val + k * step, places)
                if cand < 0 or cand == cur[dim]:
                    continue
                trial = list(cur)
                trial[dim] = cand
                m, err_sum = _fast_eval(paid, trial)
                if m < cur_m:
                    continue
                # Never chase invoice rounding noise: mean abs error must stay near the 0.005 half-cent bound.
                mean_err = err_sum / n
                if mean_err > max(0.0025, (cur_err / n) * 1.2):
                    continue
                fewer = _decimal_places(cand) < _decimal_places(cur[dim])
                # Higher match wins; equal match prefers fewer decimals, then smaller abs error.
                key = (m, 1 if fewer else 0, -round(err_sum, 6))
                if best_key is None or key > best_key:
                    best_key = key
                    best_cand = cand
            if best_cand is not None:
                trial = list(cur)
                trial[dim] = best_cand
                m, err_sum = _fast_eval(paid, trial)
                if m > cur_m or (m == cur_m and best_key[1] == 1):
                    cur, cur_m, cur_err = trial, m, err_sum
    return cur


def _fit_paid(rows, snap=False):
    """Full fit summary with exact Decimal ROUND_HALF_UP validation."""
    paid = [r for r in rows if r.credit is not None and r.credit > 0]
    n = len(paid)
    if n < 8:
        return None
    coef = _least_squares(paid)
    if coef is None:
        return None
    if snap:
        coef = _snap_clean_coefficients(paid, coef)
    # Six-decimal precision for validation avoids binary float .005 boundary noise.
    dc = [Decimal(str(round(float(c), 6))) for c in coef]
    exact = 0
    within5 = 0
    rel_errors = []
    sse = 0.0
    mean_y = sum(float(r.credit) for r in paid) / n
    for r in paid:
        raw_dec = (Decimal(r.fresh) * dc[0] + Decimal(r.cache_read) * dc[1] + Decimal(r.output) * dc[2]) / MILLION
        rounded = raw_dec.quantize(CENT, rounding=ROUND_HALF_UP)
        if rounded == r.credit:
            exact += 1
        pred = float(raw_dec)
        obs = float(r.credit)
        err = abs(pred - obs)
        sse += (obs - pred) ** 2
        rel = err / max(obs, 1e-9)
        rel_errors.append(rel)
        if rel <= 0.05:
            within5 += 1
    rel_errors.sort()
    sst = sum((float(r.credit) - mean_y) ** 2 for r in paid)
    c1, c2, c3 = (float(x) for x in dc)
    non_negative = min(c1, c2, c3) >= -0.000001

    def pure_tokens(c):
        return int(round(1e6 / c)) if c > 1e-4 else None

    cr_rates = {"fresh_input": round(c1, 4) + 0.0, "cache_read": round(c2, 4) + 0.0,
                "output": round(c3, 4) + 0.0}
    buying = {"fresh_input": pure_tokens(c1), "cache_read": pure_tokens(c2),
              "output": pure_tokens(c3)}
    return {
        "sample_requests": n,
        "credit_per_1m": cr_rates,
        "tokens_per_credit": buying,
        "exact_match_rate": round(exact / n, 4),
        "median_rel_error": round(rel_errors[len(rel_errors) // 2], 4),
        "within_5pct_rate": round(within5 / n, 4),
        "r2": round(1.0 - sse / sst, 4) if sst > 1e-12 else None,
        "non_negative": non_negative,
    }


def _clean_linear(fit, threshold=0.95):
    """Linear rates are trustworthy on exact-cent matches or near-exact rounding ties."""
    if not fit or not fit["non_negative"]:
        return False
    if fit["exact_match_rate"] >= threshold:
        return True
    return (fit["exact_match_rate"] >= 0.85 and fit["median_rel_error"] <= 0.008
            and fit["within_5pct_rate"] >= 0.98)


def _day_str(ts, zone):
    return datetime.fromtimestamp(ts, zone).date().isoformat()


def _md(iso_day):
    return iso_day[5:7] + "/" + iso_day[8:10]


def _split_regimes(rows, zone, max_segments=4):
    """Deterministic time-contiguous changepoint split for drifting unit rates."""
    ordered = sorted(rows, key=lambda r: r.ts)

    def rec(items, depth):
        n = len(items)
        if n < 36 or depth >= 3:
            return [items]
        coef = _least_squares(items, max_sample=600)
        if coef is None:
            return [items]
        m0 = _fast_mismatches(items, coef)
        if (1.0 - m0 / n) >= 0.95:
            return [items]
        lo = max(12, int(n * 0.15))
        hi = min(n - 12, int(n * 0.85))
        if hi <= lo:
            return [items]
        best_cut = None
        best_pair_err = m0
        candidates = 24
        for k in range(1, candidates):
            cut = lo + (hi - lo) * k // candidates
            left, right = items[:cut], items[cut:]
            cl = _least_squares(left, max_sample=400)
            cr = _least_squares(right, max_sample=400)
            if cl is None or cr is None:
                continue
            err = _fast_mismatches(left, cl) + _fast_mismatches(right, cr)
            if err < best_pair_err - max(8, int(n * 0.04)):
                best_pair_err = err
                best_cut = cut
        # Require the split to explain a meaningful chunk of mismatches.
        if best_cut is None or (m0 - best_pair_err) < max(10, int(n * 0.12)):
            return [items]
        return rec(items[:best_cut], depth + 1) + rec(items[best_cut:], depth + 1)

    leaves = rec(ordered, 0)
    while len(leaves) > max_segments:
        # Merge the smallest adjacent pair, preserving big clean regimes.
        idx = min(range(len(leaves) - 1), key=lambda i: len(leaves[i]) + len(leaves[i + 1]))
        leaves[idx:idx + 2] = [leaves[idx] + leaves[idx + 1]]
    return leaves


def _spread(rows):
    ratios = sorted(r.total_tokens / float(r.credit) for r in rows if r.credit and r.credit > 0 and r.total_tokens > 0)
    if not ratios:
        return None
    def q(p):
        return int(round(ratios[min(len(ratios) - 1, int((len(ratios) - 1) * p))]))
    return {"p25": q(0.25), "p50": q(0.50), "p75": q(0.75)}


def _ratio(numerator, denominator):
    if not denominator or denominator <= 0:
        return None
    return round(numerator / denominator, 1)


def _per_1m_cost(credits_float, tokens_int):
    """Native credits per 1M tokens (integral numerator/denominator from the same requests)."""
    if not tokens_int or tokens_int <= 0 or not credits_float or credits_float <= 0:
        return None
    return round(credits_float * 1_000_000.0 / tokens_int, 4)


def _spread_per_1m(rows):
    """Per-request native credits per 1M total tokens (ascending P25/P50/P75)."""
    vals = sorted(float(r.credit) * 1e6 / r.total_tokens
                  for r in rows if r.credit and r.credit > 0 and r.total_tokens > 0)
    if not vals:
        return None
    def q(p):
        return round(vals[min(len(vals) - 1, int((len(vals) - 1) * p))], 4)
    return {"p25": q(0.25), "p50": q(0.50), "p75": q(0.75)}


def _token_sums(rows):
    return {
        "fresh_input": sum(r.fresh for r in rows),
        "cache_read": sum(r.cache_read for r in rows),
        "cache_write": sum(r.cache_write for r in rows),
        "output": sum(r.output for r in rows),
        "tokens": sum(r.total_tokens for r in rows),
    }


def _monthly_rows(rows, zone):
    by_month = {}
    for r in rows:
        month = datetime.fromtimestamp(r.ts, zone).strftime("%Y-%m")
        by_month.setdefault(month, []).append(r)
    out = []
    for month in sorted(by_month)[-12:]:
        items = by_month[month]
        paid = [r for r in items if r.credit is not None and r.credit > 0]
        free = [r for r in items if r.credit == 0]
        unknown = [r for r in items if r.credit is None]
        platform_explicit = len(paid) + len(free)
        paid_c = sum((r.credit for r in paid), Decimal(0))
        paid_t = sum(r.total_tokens for r in paid)
        free_t = sum(r.total_tokens for r in free)
        fit = _fit_paid(paid, snap=True) if len(paid) >= 12 else None
        fit_reliable = bool(fit is not None and _clean_linear(fit, 0.90))
        if not paid and not free:
            tag = "no_platform_credit"
        elif paid and not free:
            tag = "paid_only"
        elif free and not paid:
            tag = "free_only"
        else:
            tag = "mixed_free_paid"
        out.append({
            "month": month,
            "requests": len(items),
            "paid_requests": len(paid),
            "free_requests": len(free),
            "unknown_credit_requests": len(unknown),
            "free_share_of_explicit": round(len(free) / platform_explicit, 4) if platform_explicit else None,
            "paid_credits": _dec_text(paid_c),
            "paid_tokens": paid_t,
            "free_tokens": free_t,
            "paid_tokens_per_credit": _ratio(paid_t, float(paid_c)) if paid_c > 0 else None,
            "blended_tokens_per_credit": _ratio(paid_t + free_t, float(paid_c)) if paid_c > 0 else None,
            "credit_per_1m_overall": _per_1m_cost(float(paid_c), paid_t),
            "blended_credit_per_1m_overall": _per_1m_cost(float(paid_c), paid_t + free_t),
            "pricing_tag": tag,
            "exact_match_rate": fit["exact_match_rate"] if fit else None,
            "fit_reliable": fit_reliable,
            "fit_credit_per_1m": fit["credit_per_1m"] if fit_reliable else None,
        })
    return out


def _sku_summary(sku, rows, zone):
    paid = [r for r in rows if r.credit is not None and r.credit > 0]
    free = [r for r in rows if r.credit == 0]
    unknown = [r for r in rows if r.credit is None]
    negative = [r for r in rows if r.credit is not None and r.credit < 0]
    paid_c = sum((r.credit for r in paid), Decimal(0))
    free_tok = _token_sums(free)
    paid_tok = _token_sums(paid)
    unk_tok = _token_sums(unknown)
    orig_rows = [r for r in free if r.original_credit is not None and r.original_credit > 0]
    orig_sum = sum((r.original_credit for r in orig_rows), Decimal(0))

    displays = {}
    upstream = {}
    for r in rows:
        if r.display:
            displays[r.display] = displays.get(r.display, 0) + 1
        upstream[r.model] = upstream.get(r.model, 0) + 1
    display_name = max(sorted(displays), key=lambda k: displays[k]) if displays else sku
    upstream_models = [k for k in sorted(upstream, key=lambda k: -upstream[k]) if k != sku][:3]

    if paid:
        kind = "paid"
    elif free and not unknown:
        kind = "free"
    else:
        kind = "unknown_credit"

    paid_n = len(paid)
    overall_fit = _fit_paid(paid, snap=True) if paid_n >= 8 else None
    spread = _spread(paid)
    spread_cost = _spread_per_1m(paid)
    segments_out = []
    if kind != "paid":
        formula_kind = "not_applicable"
        active = None
    elif paid_n < 12:
        formula_kind = "insufficient"
        active = None
    elif _clean_linear(overall_fit):
        formula_kind = "linear"
        active = dict(overall_fit)
        active.update({"label": "本周期整体拟合", "start_day": _day_str(min(r.ts for r in paid), zone),
                      "end_day": _day_str(max(r.ts for r in paid), zone), "share_of_paid": 1.0,
                      "interval_only": False})
    else:
        leaves = _split_regimes(paid, zone)
        for leaf in leaves:
            if not leaf:
                continue
            f = _fit_paid(leaf, snap=True)
            if f is None:
                continue
            s_day = _day_str(leaf[0].ts, zone)
            e_day = _day_str(leaf[-1].ts, zone)
            label = _md(s_day) if s_day == e_day else _md(s_day) + "–" + _md(e_day)
            segments_out.append({
                "label": label, "start_day": s_day, "end_day": e_day,
                "requests": len(leaf), "share_of_paid": round(len(leaf) / paid_n, 4),
                "fit": f,
            })
        clean_segs = [s for s in segments_out if _clean_linear(s["fit"], 0.90) and s["requests"] >= 12]
        if len(segments_out) >= 2 and clean_segs and clean_segs[-1] is segments_out[-1]:
            formula_kind = "segmented"
            last_clean = clean_segs[-1]
            active = dict(last_clean["fit"])
            active.update({"label": "最近吻合区间 · " + last_clean["label"], "start_day": last_clean["start_day"],
                          "end_day": last_clean["end_day"], "share_of_paid": last_clean["share_of_paid"],
                          "interval_only": True})
        else:
            formula_kind = "approximate"
            active = None
            segments_out = []

    quota_requests = sum(1 for r in rows if r.has_quota)
    thinking_tokens = sum(r.thinking for r in paid)
    tokens_per_credit_paid = _ratio(paid_tok["tokens"], float(paid_c)) if paid_c > 0 else None
    blended = _ratio(paid_tok["tokens"] + free_tok["tokens"], float(paid_c)) if paid_c > 0 else None
    byok_requests = sum(1 for r in unknown if r.sku.startswith("custom-local:"))

    return {
        "sku": sku,
        "display_name": display_name,
        "model": rows[0].model,
        "upstream_models": upstream_models,
        "kind": kind,
        "requests": len(rows),
        "tokens": sum(r.total_tokens for r in rows),
        "thinking_tokens_in_output": thinking_tokens,
        "quota_flagged_requests": quota_requests,
        "paid": {
            "requests": paid_n,
            "credits": _dec_text(paid_c),
            "credits_num": float(paid_c),
            **paid_tok,
            "tokens_per_credit": tokens_per_credit_paid,
            "credit_per_1m_overall": _per_1m_cost(float(paid_c), paid_tok["tokens"]),
        },
        "blended_tokens_per_credit": blended,
        "blended_credit_per_1m_overall": _per_1m_cost(float(paid_c), paid_tok["tokens"] + free_tok["tokens"]),
        "free": {
            "requests": len(free),
            **free_tok,
            "original_credit_sum": _dec_text(orig_sum) if orig_rows else None,
            "original_credit_rows": len(orig_rows),
        },
        "unknown_credit": {
            "requests": len(unknown),
            **unk_tok,
            "byok_requests": byok_requests,
        },
        "adjustment_credits": _dec_text(sum((r.credit for r in negative), Decimal(0))) if negative else "0",
        "spread_tokens_per_credit": spread,
        "credit_per_1m_spread": spread_cost,
        "formula": {
            "kind": formula_kind,
            "overall": overall_fit,
            "active": active,
            "segments": segments_out,
        },
        "monthly": _monthly_rows(rows, zone),
    }


def _aux_summary(aux_rows):
    by_source = {}
    total = Decimal(0)
    for _ts, source, c in aux_rows:
        by_source[source] = by_source.get(source, Decimal(0)) + c
        total += c
    return {
        "requests": len(aux_rows),
        "credits": _dec_text(total),
        "credits_num": float(total),
        "by_source": [{"source": src, "requests": sum(1 for _t, s, _c in aux_rows if s == src),
                       "credits": _dec_text(val), "credits_num": float(val)}
                      for src, val in sorted(by_source.items(), key=lambda kv: -kv[1])],
    }


def compute_workbuddy_section(records, aux_records, now, zone=DISPLAY_ZONE, diagnostics=None, status="available"):
    """Pure projection of WorkBuddy billing tuples over standard periods."""
    valid = [r for r in records if r.ts <= now]
    periods = {}
    for p in PERIODS:
        start, end = period_bounds(now, p, zone)
        window = [r for r in valid if (start is None or r.ts >= start) and r.ts <= end]
        aux_w = [a for a in aux_records if a[0] <= end and (start is None or a[0] >= start)]
        by_sku = {}
        for r in window:
            by_sku.setdefault(r.sku, []).append(r)
        models = [_sku_summary(sku, rows, zone) for sku, rows in by_sku.items()]
        models.sort(key=lambda m: (-m["paid"]["credits_num"], -m["tokens"], m["sku"]))
        paid_models = [m for m in models if m["paid"]["requests"] > 0]
        summary = {
            "requests": len(window),
            "tokens": sum(r.total_tokens for r in window),
            "paid_requests": sum(m["paid"]["requests"] for m in models),
            "paid_credits": _dec_text(sum((Decimal(m["paid"]["credits"]) for m in models), Decimal(0))),
            "paid_credits_num": round(sum(m["paid"]["credits_num"] for m in models), 4),
            "paid_tokens": sum(m["paid"]["tokens"] for m in models),
            "free_requests": sum(m["free"]["requests"] for m in models),
            "free_tokens": sum(m["free"]["tokens"] for m in models),
            "unknown_credit_requests": sum(m["unknown_credit"]["requests"] for m in models),
            "unknown_credit_tokens": sum(m["unknown_credit"]["tokens"] for m in models),
            "byok_requests": sum(m["unknown_credit"]["byok_requests"] for m in models),
            "paid_tokens_per_credit": None,
            "blended_tokens_per_credit": None,
            "paid_credit_per_1m_overall": None,
            "blended_credit_per_1m_overall": None,
            "sku_count": len(models),
            "paid_sku_count": len(paid_models),
            "free_only_sku_count": sum(1 for m in models if m["kind"] == "free"),
            "linear_sku_count": sum(1 for m in models if m["formula"]["kind"] == "linear"),
            "segmented_sku_count": sum(1 for m in models if m["formula"]["kind"] == "segmented"),
        }
        pc = summary["paid_credits_num"]
        pt = summary["paid_tokens"]
        ft = summary["free_tokens"]
        summary["paid_tokens_per_credit"] = _ratio(pt, pc) if pc > 0 else None
        summary["blended_tokens_per_credit"] = _ratio(pt + ft, pc) if pc > 0 else None
        summary["paid_credit_per_1m_overall"] = _per_1m_cost(pc, pt)
        summary["blended_credit_per_1m_overall"] = _per_1m_cost(pc, pt + ft)
        periods[p] = {
            "start": timestamp(start) if start is not None else None,
            "end": timestamp(end),
            "summary": summary,
            "models": models,
            "aux": _aux_summary(aux_w),
        }
    return {
        "id": "workbuddy",
        "name": "WorkBuddy",
        "unit": UNIT,
        "capability": "tokens_and_credits",
        "status": status,
        "periods": periods,
        "diagnostics": dict(diagnostics or {}, **{
            "records_read": len(records),
            "negative_credit_records": sum(1 for r in records if r.credit is not None and r.credit < 0),
            "records_after_now_excluded": len(records) - len(valid),
            "coverage": "workbuddy_local_projects",
            "dedup_rule": "one_top_level_rawUsage_per_response",
            "thinking_in_output": True,
            "monetary_conversion_used": False,
        }),
    }


def compute_credit_tokens(records, aux_records, now, zone=DISPLAY_ZONE, diagnostics=None,
                          workbuddy_status="available", snapshot=None):
    """Top-level pure projection for GET /v1/credit-tokens.

    Only WorkBuddy models are computed numerically; other credit-billed tools
    appear as explicit capability notes, never with guessed or summed credits.
    """
    wb = compute_workbuddy_section(records, aux_records, now, zone=zone,
                                   diagnostics=diagnostics, status=workbuddy_status)
    return {
        "schema": SCHEMA,
        "generated_at": timestamp(now),
        "timezone": str(zone),
        "basis": BASIS,
        "currency_conversion": False,
        "scope": "local_ledgers",
        "workbuddy": wb,
        "other_tools": [
            {
                "id": "qoder", "name": "Qoder CN", "convertible": False,
                "local_token_status": "zeroed_in_local_ledger",
                "reason": "本地会话账本只记积分，Token 字段被记为 0（未提供），不能把 0 当成真实 Token 消耗来换算。",
            },
            {
                "id": "account_credit_only", "name": "仅提供账户积分池的工具", "convertible": False,
                "local_token_status": "no_per_request_pair",
                "reason": "账户接口只给积分余额或扣减，缺少「同一请求积分 + 同一请求 Token」成对记录时，只能按外部价格表估算，不能当作实测等效关系。",
            },
        ],
        "notes": {
            "paid_only": "主口径为积分 / 百万 Token：综合均价 = credit>0 的实扣积分 ÷ 同批付费总 Token × 100 万；新输入/缓存读/输出分项单价只在拟合精确吻合账单（fit_reliable / linear / 分段吻合区间）时给出，绝不用总积分硬除某一类 Token。",
            "blended": "含免费摊薄（积分 / 百万 Token）= 实扣积分 ÷（付费 Token + 同 SKU credit=0 免费 Token）× 100 万，数值越低越省积分；不含自带 Key（credit=null）的 Token。综合均价同时受单价与 Token 构成（缓存占比）影响，纯单价变化看分项系数。",
            "free_zero": "credit=0 表示真实消耗了 Token 但扣了 0 积分，积分/百万 Token 与每积分 Token 均无定义，显示为免费产出而非 0。",
            "unknown_credit": "credit 字段缺失（本机全部为 custom-local 自带 Key）不当作 0 积分，也不进入任何积分换算比值。",
            "aux_separate": "credit-usage（团队协作子成员、语音转写等）只有积分扣费、本地无对应模型 Token，单独列示，不分摊到模型头上。",
            "remote_gap": "远端子代理或云端工具的扣费可能没有本地逐响应明细，因此本地模型可解释积分不一定等于平台账户总扣费。",
            "no_fx": "全部系数与比值均使用原生积分单位，未使用人民币或美元汇率换算；费用价格表不参与本页。",
        },
    }


def unavailable_credit_tokens(now, status, reason, zone=DISPLAY_ZONE):
    """Degraded payload when the source is switched off, skipped or missing."""
    section = compute_workbuddy_section([], [], now, zone=zone, status=status)
    section["reason"] = reason
    payload = compute_credit_tokens([], [], now, zone=zone, workbuddy_status=status)
    payload["workbuddy"] = section
    payload["reason"] = reason
    return payload
