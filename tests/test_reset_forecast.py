import json
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from unittest import mock

from agent_meter import reset_forecast as rf
from agent_meter.collector import collect
from agent_meter.model import METRICS, SourceError
from agent_meter.transport import get_text

# 2026-10-15 10:00:00 UTC
NOW = 1792058400.0
# The next 3-6 UTC announcement band after NOW.
NEXT_BAND_OPEN = 1792119600.0


def willreset_payload():
    # raw_24 is the cadence model; prob_24 is the same site's promise floor.
    return {"computed_at": "2026-10-15T10:00:00.123456789Z", "model_version": "cadence-v1",
            "prob_24": 83, "prob_48": 88, "raw_24": 0.3944119973223973, "raw_48": 0.6332631710129518,
            "range_24": [30, 60], "range_48": [50, 85], "confidence": "medium",
            "confidence_note": "Tibo promised a future global reset without a clock.",
            "last_reset_at": "2026-10-15T06:28:13Z", "last_reset_id": "2110618732666257557",
            "last_reset_url": "https://x.com/thsottiaux/status/2110618732666257557",
            "last_reset_text": "Done and dusted", "age_days": 0.14,
            "mean_gap_days": 6.34, "median_gap_days": 2.97, "longest_gap_days": 67.74, "sample": 62,
            "peak_hour_utc": 4, "peak_label": "4 AM–7 AM UTC",
            "promise": {"active": True, "percent": 83, "label": "Explicit future reset, no clock",
                        "quote": "Done and dusted", "url": "https://x.com/thsottiaux/status/2110618732666257557",
                        "at": "2026-10-15T06:28:13Z"},
            "did_reset_today": True, "answer": "yes"}


def codex_reset_payload():
    return {"mode": "model", "updated_at": "2026-10-15T10:00:00.000Z",
            "probabilities": {"raw_24h": 0.1841749019564571, "raw_48h": 0.33442940940224364,
                              "rounded_24h": 18, "rounded_48h": 33, "model_24h": 18, "model_48h": 33,
                              "tease_floor_24h": None, "commitment_floor_percent": None,
                              "range_24h": {"lower": 0.098, "upper": 0.32},
                              "range_48h": {"lower": 0.215, "upper": 0.48}},
            "confidence": "low",
            "confidence_note": "Experimental: walk-forward backtest has not beaten both baselines yet.",
            "last_reset_at": "2026-10-15T06:13:01.000Z", "age_days": 0.2,
            "official_signal": None, "teased_window": None,
            "time_window": {"start_hour": 3, "end_hour": 6, "label": "3 AM - 6 AM", "timezone": "UTC"},
            "cadence": {"recent_median_days": 4, "recent_sample": 5, "weighted_mean_days": 4.9, "accelerating": False},
            "wait_comparison": {"sample": 8, "median_days": 4.3, "mean_days": 5.6, "longest_days": 14.4},
            "context": {"state": "QUIET",
                        "primary_post": {"id": "2109045220411351517", "at": "2026-10-10T22:15:39.000Z",
                                         "url": "https://x.com/thsottiaux/status/2109045220411351517",
                                         "quote": "Day 6/ Reset", "signal": "DONE"}},
            "latest_alert": {"id": "2110595554036400151", "kind": "reset", "state": "confirmed",
                             "source_at": "2026-10-15T06:13:01.000Z", "observed_at": "2026-10-15T06:13:01.000Z",
                             "summary": "Reset observed by operator; awaiting Tibo's confirmation.",
                             "url": "https://x.com/thsottiaux/status/2110595554036400151",
                             "confirmation_source": "operator_observed"},
            "backtest": {"sample_size": 353, "brier": 0.124, "baseline_brier": 0.125, "status": "experimental"},
            "model": {"version": "rate-v3", "base_daily_rate": 0.184}}


ORG_HEAD = ('forecast:$R[256]={activeFeatures:$R[257]=[$R[258]={evidenceKind:"reset-signal",'
            'historicalOccurrences:27,hits24h:17,hits48h:21}],algorithmVersion:"gpt-5.6-medium-hybrid-v2",'
            'baseScore24h:27,baseScore48h:47,calculationBreakdown:$R[259]={method:"gpt-direct",'
            'previousScore24h:20,previousScore48h:38},calibrationSampleSize:81,calibrationState:"experimental",'
            'horizonCalibration:$R[260]={"24h":$R[261]={brierScore:0.178,calibrationSampleSize:82,'
            'calibrationState:"calibrated"},"48h":$R[262]={brierScore:0.270,calibrationSampleSize:81,'
            'calibrationState:"experimental"}},forecastConfidence:"medium",model:"gpt-5.6-sol",'
            'nextReassessmentAt:"2026-10-15T17:01:06.654Z",reasoningEffort:"medium",score24h:25,score48h:40,'
            'semanticSignals:$R[263]=[{score24h:99,score48h:99}]}')

NORMALIZE = {"willreset": lambda: rf.normalize_willreset(willreset_payload(), NOW),
             "codex_reset": lambda: rf.normalize_codex_reset(codex_reset_payload(), NOW),
             "codexreset_org": lambda: rf.normalize_codexreset_org(ORG_HEAD, NOW)}


def rows(*names):
    out = []
    for name in names:
        row = NORMALIZE[name]()
        row.update({"status": "available", "provenance": "https://example.invalid"})
        out.append(row)
    return out


class NormalizeTests(unittest.TestCase):
    def test_nine_digit_fraction_still_parses(self):
        row = rf.normalize_willreset(willreset_payload(), NOW)
        self.assertEqual(row["updated_at"]["utc"], "2026-10-15T10:00:00.123456+00:00")

    def test_cadence_and_promise_floor_stay_separate(self):
        row = rf.normalize_willreset(willreset_payload(), NOW)
        self.assertEqual((row["raw_24h"], row["headline_24h"]), (39.44, 83.0))
        self.assertFalse(row["promise"]["has_clock"])
        self.assertEqual(row["band_24h"], [30.0, 60.0])

    def test_fraction_units_are_converted_per_source(self):
        row = rf.normalize_codex_reset(codex_reset_payload(), NOW)
        self.assertEqual((row["raw_24h"], row["band_24h"]), (18.42, [9.8, 32.0]))
        self.assertEqual(row["self_reported"]["backtest"]["24h"]["state"], "experimental")
        self.assertEqual(row["signal_state"], "QUIET")

    def test_org_reads_only_the_live_forecast_object(self):
        row = rf.normalize_codexreset_org(ORG_HEAD, NOW)
        # The repeated score24h:99 inside semanticSignals must not be picked up.
        self.assertEqual((row["raw_24h"], row["raw_48h"], row["base_24h"]), (25.0, 40.0, 27))
        self.assertEqual(row["self_reported"]["calibration"]["24h"]["state"], "calibrated")
        self.assertIsNone(row["updated_at"])

    def test_org_contract_change_raises_without_guessing(self):
        for page in ("no forecast here", ORG_HEAD.replace("score24h:25,", ""),
                     ORG_HEAD.split("semanticSignals")[0]):
            with self.assertRaises(SourceError):
                rf.normalize_codexreset_org(page, NOW)

    def test_zero_is_a_measurement_not_an_absence(self):
        self.assertEqual(rf._percent(0.0), 0.0)
        self.assertEqual(rf._pair([0, 0]), [0.0, 0.0])

    def test_new_metrics_belong_to_the_contract(self):
        for name in ("reset_forecast", "known_reset_countdown"):
            self.assertIn(name, METRICS)


class CombineTests(unittest.TestCase):
    def test_published_answers_are_pooled_and_internals_stay_metadata(self):
        pooled = rf.combine(rows("willreset", "codex_reset", "codexreset_org"), NOW)
        band = pooled["horizons"]["24h"]
        # willreset publishes 83 while its cadence internals say 39.44; the site's
        # own answer is what a reader of that site sees, so it is what we pool.
        self.assertEqual((band["min"], band["max"], band["n"]), (18.0, 83.0, 3))
        self.assertEqual(pooled["pooled_field"], "each site's own published answer")
        self.assertEqual([item["basis"] for item in band["values"]], ["published_answer"] * 3)
        self.assertEqual(rows("willreset")[0]["raw_24h"], 39.44)

    def test_a_source_without_a_published_answer_falls_back_to_its_model(self):
        row = rows("willreset")[0]
        row["headline_24h"] = row["headline_48h"] = None
        pooled = rf.combine([row], NOW)
        band = pooled["horizons"]["24h"]
        self.assertEqual((band["min"], band["values"][0]["basis"]), (39.44, "cadence_model_fallback"))

    def test_weighted_median_follows_self_reported_quality(self):
        pooled = rf.combine(rows("willreset", "codex_reset", "codexreset_org"), NOW)
        self.assertEqual(pooled["horizons"]["24h"]["weighted_median"], 25.0)
        by = rows("willreset", "codex_reset", "codexreset_org")
        rf.combine(by, NOW)
        scored = {row["source"]: row for row in by}
        self.assertGreater(scored["codexreset_org"]["weight_components"]["weight"],
                           scored["codex_reset"]["weight_components"]["weight"])
        self.assertIn("updated_at_unreported", scored["codexreset_org"]["weight_components"]["notes"])
        self.assertEqual(scored["codex_reset"]["weight_components"]["sample_basis"], "recent_completed_intervals")
        self.assertEqual(scored["codexreset_org"]["weight_components"]["sample_basis"], "calibration_backtest_sample")

    def test_two_sources_are_labelled_split(self):
        pooled = rf.combine(rows("willreset", "codex_reset"), NOW)
        self.assertEqual(pooled["horizons"]["24h"]["agreement"], "split")
        self.assertEqual(pooled["horizons"]["24h"]["n"], 2)

    def test_close_agreement_and_no_usable_source(self):
        self.assertEqual(rf.combine(rows("codex_reset", "codexreset_org"), NOW)["horizons"]["24h"]["agreement"], "close")
        dead = [{"source": "willreset", "status": "error", "reason": "connection_failed", "raw_24h": None}]
        self.assertEqual(rf.combine(dead, NOW)["status"], "no_usable_source")

    def test_stale_source_is_dropped_not_zero_weighted(self):
        row = rf.normalize_willreset(willreset_payload(), NOW)
        row.update({"status": "available", "updated_at": rf.timestamp(NOW - 60 * 3600)})
        self.assertIsNone(rf.score_source(row, NOW)[0])
        self.assertEqual(rf.score_source(row, NOW)[1]["excluded"], "forecast_source_stale")


class CountdownTests(unittest.TestCase):
    def test_unclocked_promise_gives_no_seconds(self):
        targets = rf.countdown_targets(rows("willreset"), NOW)
        self.assertEqual([t["precision"] for t in targets], ["label_only"])
        self.assertTrue(all(t["seconds_remaining_close"] is None for t in targets))

    def test_machine_readable_window_counts_down(self):
        row = rows("codex_reset")[0]
        row["promise"] = {"label": "Landing within the next 2 hours", "quote": "q",
                          "url": "https://x.com/thsottiaux/status/1", "at": rf.timestamp(NOW),
                          "has_clock": True, "floor_percent": 93,
                          "open_at": rf.timestamp(NOW), "close_at": rf.timestamp(NOW + 7200),
                          "basis": "third_party_announced_window"}
        announced = [t for t in rf.countdown_targets([row], NOW) if t["kind"] == "promised_reset"]
        self.assertEqual(len(announced), 1)
        self.assertEqual(announced[0]["state"], "inside_window")
        self.assertEqual(announced[0]["seconds_remaining_close"], 7200.0)

    def test_elapsed_announcement_waits_for_landing_instead_of_hiding(self):
        row = rows("codex_reset")[0]
        row["promise"] = {"has_clock": True, "open_at": rf.timestamp(NOW - 7200),
                          "close_at": rf.timestamp(NOW - 60), "basis": "third_party_announced_window"}
        target = [t for t in rf.countdown_targets([row], NOW) if t["kind"] == "promised_reset"][0]
        self.assertEqual(target["state"], "elapsed_awaiting_landing")
        self.assertLess(target["seconds_remaining_close"], 0)

    def test_next_occurrence_rolls_to_tomorrow(self):
        target = [t for t in rf.countdown_targets(rows("codex_reset"), NOW) if t["precision"] == "window"][0]
        self.assertEqual((target["open_at"]["utc"], target["close_at"]["utc"]),
                         ("2026-10-16T03:00:00+00:00", "2026-10-16T06:00:00+00:00"))
        self.assertEqual(target["seconds_remaining_open"], NEXT_BAND_OPEN - NOW)

    def test_same_band_from_two_sources_is_one_target_not_two(self):
        pair = rows("codex_reset", "codex_reset")
        pair[1].update({"source": "willreset", "name": "Will Codex Reset"})
        bands = [t for t in rf.countdown_targets(pair, NOW) if t["precision"] == "window"]
        self.assertEqual(len(bands), 1)
        self.assertEqual(bands[0]["sources"], ["codex_reset", "willreset"])


class HistoryTests(unittest.TestCase):
    WILL = {"events": [{"id": "1", "kind": "reset", "announced_at": "2026-10-15T06:28:13Z",
                        "summary": "Done and dusted", "body": "Done and dusted https://t.co/x",
                        "source_url": "https://x.com/thsottiaux/status/1", "scope": "global",
                        "confidence": "high"},
                       {"id": "2", "kind": "banked", "announced_at": "2026-10-13T05:06:10Z",
                        "summary": "Side order", "body": "leak", "source_url": "https://x.com/thsottiaux/status/2"}]}
    RADAR = {"events": [{"id": "1", "group": "reset", "announced_at": "2026-10-15T06:13:01.000Z",
                         "effective_at": None,
                         "official_window": {"start": "2026-10-15T04:56:07.000Z", "end": "2026-10-15T06:56:07.000Z"},
                         "summary": "Day 10 of the 28-day series",
                         "url": "https://x.com/thsottiaux/status/1", "scope": "global",
                         "confidence": "high", "confirmed": True, "banked_grant": False},
                        {"id": "3", "group": "credits", "announced_at": "not-a-time", "summary": "no usable time"}]}

    def test_ids_merge_and_bodies_stay_out(self):
        merged = rf.merge_history({"willreset": rf.normalize_history("willreset", self.WILL),
                                   "codex_reset": rf.normalize_history("codex_reset", self.RADAR)})
        first = [e for e in merged if e["post_id"] == "1"][0]
        self.assertEqual(first["sources"], ["codex_reset", "willreset"])
        # The earlier of the two reports of the same event wins the announced time.
        self.assertEqual(first["announced_at"]["utc"], "2026-10-15T06:13:01+00:00")
        self.assertTrue(all("body" not in event for event in merged))
        self.assertEqual(first["official_window"]["close_at"]["utc"], "2026-10-15T06:56:07+00:00")
        # The third radar event has an unparseable time and must not become a row.
        self.assertEqual([e["post_id"] for e in merged], ["1", "2"])

    def test_history_without_any_usable_event_fails(self):
        with self.assertRaises(SourceError):
            rf.normalize_history("willreset", {"events": [{"id": None}]})
        with self.assertRaises(SourceError):
            rf.normalize_history("willreset", {"nope": 1})


class LandingStateTests(unittest.TestCase):
    """An announcement is not a landing: the sites say which is which."""

    TIMELINE = {"events": [
        {"id": "30", "type": "reset", "group": "reset", "announced_at": "2026-12-01T06:13:50.000Z", "scope": "global",
         "confidence": "medium", "source": "live", "announcement_state": "none", "observation_result": "unknown",
         "reset_verification_status": "pending", "reset_kind": None, "banked_grant": False,
         "summary": "Global reset tomorrow around 4pm PST. We're so back",
         "url": "https://x.com/thsottiaux/status/30"},
        {"id": "29", "type": "credits", "group": "credits", "announced_at": "2026-11-26T06:01:43.000Z",
         "confidence": "high", "source": "observed", "observation_result": None, "reset_verification_status": None,
         "reset_kind": "banked", "banked_grant": False,
         "summary": "The banked reset Tibo announced landed on our monitoring accounts."},
        {"id": "28", "type": "reset", "group": "reset", "announced_at": "2026-10-28T06:35:38.000Z",
         "confidence": "medium", "source": "operator-observed", "announcement_state": "announced",
         "observation_result": "reset_observed", "reset_verification_status": "pending", "summary": "Lands by midnight PST."},
        {"id": "27", "type": "reset", "announced_at": "2026-10-01T00:00:00.000Z", "confidence": "high", "source": "archive"},
        {"id": "26", "type": "reset", "announced_at": "2026-09-30T00:00:00.000Z", "confidence": "high"},
    ]}

    def states(self):
        return {e["post_id"]: e["landing"] for e in rf.normalize_history("codex_reset", self.TIMELINE)}

    def test_the_sites_own_vocabulary_maps_to_four_states(self):
        self.assertEqual(self.states(), {"30": "pending", "29": "observed", "28": "observed",
                                         "27": "verified", "26": "unknown"})

    def test_the_kind_of_reset_is_kept(self):
        events = {e["post_id"]: e for e in rf.normalize_history("codex_reset", self.TIMELINE)}
        self.assertEqual((events["29"]["reset_kind"], events["30"]["reset_kind"]), ("banked", None))
        self.assertEqual(events["29"]["kind"], "credits")

    def test_two_sites_merge_to_the_best_evidence_whichever_order(self):
        will = rf.normalize_history("willreset", {"events": [{"id": "30", "kind": "reset", "confidence": "high",
                                                              "announced_at": "2026-12-01T06:20:00Z"}]})
        radar = rf.normalize_history("codex_reset", self.TIMELINE)
        for order in ((will, radar), (radar, will)):
            merged = rf.merge_history({"a": order[0], "b": order[1]})
            self.assertEqual({e["post_id"]: e for e in merged}["30"]["landing"], "pending")
        observed = [dict(e, landing="observed") if e["post_id"] == "30" else e for e in radar]
        merged = rf.merge_history({"a": will, "b": observed})
        self.assertEqual({e["post_id"]: e for e in merged}["30"]["landing"], "observed")

    def test_the_announcement_above_does_not_hide_the_landing_below(self):
        now = rf.timestamp("2026-12-01T19:25:00+00:00")["epoch_seconds"]
        value = {"history_events": rf.merge_history({"codex_reset": rf.normalize_history("codex_reset", self.TIMELINE)})}
        # Dec 1 is only announced; nothing has landed within a day of it.
        self.assertIsNone(rf.recent_landing(value, now))
        later = rf.timestamp("2026-10-28T20:00:00+00:00")["epoch_seconds"]
        landed = rf.recent_landing(value, later)
        self.assertEqual(landed["post_id"], "28")

    def test_a_landing_needs_a_confident_reset_not_a_banked_post(self):
        events = rf.normalize_history("codex_reset", self.TIMELINE)
        banked = [e for e in events if e["post_id"] == "29"][0]
        self.assertEqual((banked["landing"], rf.recent_landing({"history_events": [banked]}, banked["announced_at"]["epoch_seconds"] + 60)),
                         ("observed", None))


class CollectTests(unittest.TestCase):
    def fetchers(self, available=("willreset", "codex_reset", "codexreset_org"), with_history=True, calls=None):
        def forecast(key):
            def run(now):
                if calls is not None:
                    calls.append(key)
                if key not in available:
                    raise SourceError("connection_failed")
                return NORMALIZE[key]()
            return run

        def history(key):
            def run():
                return rf.normalize_history(key, HistoryTests.WILL if key == "willreset" else HistoryTests.RADAR)
            return run

        return {key: {"forecast": forecast(key),
                      "history": history(key) if (key in available and key != "codexreset_org" and with_history) else None}
                for key in rf.SOURCES}

    def test_three_sources_available_and_reset_time_stays_untouched(self):
        out = rf.collect_reset_forecast(now=NOW, fetchers=self.fetchers())
        self.assertEqual(out["status"], "available")
        self.assertEqual(out["scope"], "external_forecast")
        self.assertEqual(out["metrics"]["reset_time"]["status"], "not_provided")
        self.assertEqual(out["metrics"]["reset_forecast"]["status"], "available")
        self.assertEqual(out["metrics"]["known_reset_countdown"]["status"], "available")
        self.assertEqual(out["diagnostics"]["sources_available"], 3)
        self.assertEqual(len(out["metrics"]["reset_forecast"]["value"]["history_events"]), 2)

    def test_one_source_down_is_partial_not_silent(self):
        out = rf.collect_reset_forecast(now=NOW, fetchers=self.fetchers(available=("willreset", "codex_reset")))
        self.assertEqual(out["status"], "partial")
        self.assertEqual(out["diagnostics"]["sources_available"], 2)
        failed = [r for r in out["metrics"]["reset_forecast"]["value"]["sources"] if r["source"] == "codexreset_org"][0]
        self.assertEqual(failed["reason"], "connection_failed")

    def test_no_countdown_is_not_provided_never_zero(self):
        # Only the HTML source answers: it publishes neither a band nor a promise.
        out = rf.collect_reset_forecast(now=NOW, fetchers=self.fetchers(available=("codexreset_org",)))
        self.assertEqual(out["metrics"]["reset_forecast"]["status"], "available")
        self.assertEqual(out["metrics"]["known_reset_countdown"]["status"], "not_provided")
        self.assertIsNone(out["metrics"]["known_reset_countdown"]["value"])
        self.assertEqual(out["metrics"]["known_reset_countdown"]["reason"], "no_machine_readable_reset_time")

    def test_no_cache_and_no_network_raises_one_safe_code(self):
        with self.assertRaisesRegex(SourceError, "reset_forecast_sources_unavailable"):
            rf.collect_reset_forecast(now=NOW, fetchers=self.fetchers(available=()))

    def test_cache_throttles_and_stale_values_survive_a_total_failure(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = str(Path(tmp)/"reset-forecast.json")
            first = rf.collect_reset_forecast(now=NOW, fetchers=self.fetchers(), cache_path=path)
            self.assertEqual(first["metrics"]["reset_forecast"]["value"]["cache_state"], "fresh")
            calls = []
            dead = self.fetchers(available=(), calls=calls)
            second = rf.collect_reset_forecast(now=NOW + 60, fetchers=dead, cache_path=path)
            self.assertEqual(calls, [])
            self.assertEqual(second["metrics"]["reset_forecast"]["value"]["cache_state"], "served_from_cache")
            third = rf.collect_reset_forecast(now=NOW + 46 * 60, fetchers=dead, cache_path=path)
            self.assertEqual(third["metrics"]["reset_forecast"]["status"], "stale")
            self.assertEqual(len(third["metrics"]["reset_forecast"]["value"]["sources"]), 3)
            self.assertEqual(third["status"], "partial")

    def test_a_failed_source_is_retried_early_and_a_healthy_one_is_left_alone(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = str(Path(tmp)/"reset-forecast.json")
            rf.collect_reset_forecast(now=NOW, fetchers=self.fetchers(available=("willreset",), with_history=False),
                                      cache_path=path)
            calls = []
            rf.collect_reset_forecast(now=NOW + 6 * 60, fetchers=self.fetchers(with_history=False, calls=calls),
                                      cache_path=path)
            # willreset read fine 6 minutes ago and is not asked again; the two that failed are.
            self.assertEqual(sorted(calls), ["codex_reset", "codexreset_org"])
            calls.clear()
            rf.collect_reset_forecast(now=NOW + 8 * 60, fetchers=self.fetchers(with_history=False, calls=calls),
                                      cache_path=path)
            self.assertEqual(calls, [])

    def test_countdowns_recount_on_every_read(self):
        out = rf.collect_reset_forecast(now=NOW, fetchers=self.fetchers())
        snapshot = rf.refresh_forecast_countdowns({"sources": [out]}, NOW + 3600)
        target = snapshot["sources"][0]["metrics"]["known_reset_countdown"]["value"]["targets"][0]
        self.assertEqual(target["seconds_remaining_open"], NEXT_BAND_OPEN - NOW - 3600)


# ---------------------------------------------------------------- announced windows (Dec 2026 contract)

SIGNAL = {"tweet_id": "2127647342405054646", "summary": "Global reset tomorrow around 4pm PST. We're so back",
          "at": "2026-12-01T06:13:50.000Z", "url": "https://x.com/thsottiaux/status/2127647342405054646",
          "kind": "signal", "signal_type": "dated_commitment", "signal_tier": "likely",
          "score": {"band": "dated_commitment", "base": 93, "modifiers": [], "value": 93},
          "window": {"label": "around 4 PM PT on Dec 1", "start_at": "2026-12-01T06:13:50.000Z",
                     "end_at": "2026-12-02T01:00:00.000Z", "time_zone": "America/Los_Angeles",
                     "target_kind": "center", "target_at": "2026-12-02T00:00:00.000Z"}}
ALERT = {"id": "2127647342405054646", "kind": "watch", "state": "active", "source_at": "2026-12-01T06:13:50.000Z",
         "summary": "Global reset tomorrow around 4pm PST. We're so back",
         "url": "https://x.com/thsottiaux/status/2127647342405054646", "score": 93, "window": SIGNAL["window"]}
# 2026-12-01 19:25 UTC: about 4.6 hours before the announced centre.
ANNOUNCED_NOW = 1796153100.0
TARGET = 1796169600.0     # 2026-12-02T00:00:00Z
WINDOW_CLOSE = 1796173200.0   # 2026-12-02T01:00:00Z


def announced_payload():
    payload = codex_reset_payload()
    payload.update({"official_signal": SIGNAL, "latest_alert": ALERT, "updated_at": "2026-12-01T19:24:48.622Z",
                    "last_reset_at": "2026-10-28T06:35:38.000Z"})
    payload["probabilities"] = dict(payload["probabilities"], commitment_floor_percent=93)
    return payload


class UnitTests(unittest.TestCase):
    def test_a_published_one_percent_is_not_read_as_a_fraction(self):
        self.assertEqual((rf._percent(1), rf._percent(0.5), rf._percent(0)), (1.0, 0.5, 0.0))
        self.assertEqual((rf._fraction(1), rf._fraction(0.5), rf._fraction(0.184)), (100.0, 50.0, 18.4))
        row = rf.normalize_willreset(dict(willreset_payload(), prob_24=1, prob_48=0.5), NOW)
        self.assertEqual((row["headline_24h"], row["headline_48h"]), (1.0, 0.5))

    def test_numbers_that_cannot_be_probabilities_are_dropped_not_passed_through(self):
        for bad in (150, -1, True, None, float("nan"), float("inf"), "30"):
            self.assertIsNone(rf._percent(bad), bad)
        for bad in (1.5, -0.1, True, None, float("nan")):
            self.assertIsNone(rf._fraction(bad), bad)
        self.assertIsNone(rf._pair([40, 20]))
        self.assertIsNone(rf._pair([0, 120]))


class AnnouncedWindowTests(unittest.TestCase):
    def row(self, **extra):
        payload = announced_payload()
        payload.update(extra)
        row = rf.normalize_codex_reset(payload, ANNOUNCED_NOW)
        row.update({"status": "available", "provenance": "https://example.invalid"})
        return row

    def test_the_window_comes_from_the_signal_not_from_the_post_time(self):
        promise = self.row()["promise"]
        self.assertTrue(promise["has_clock"])
        self.assertEqual(promise["close_at"]["epoch_seconds"], WINDOW_CLOSE)
        self.assertEqual(promise["target_at"]["epoch_seconds"], TARGET)
        self.assertEqual((promise["time_zone"], promise["target_kind"]), ("America/Los_Angeles", "center"))
        self.assertEqual(promise["label"], "around 4 PM PT on Dec 1")
        self.assertEqual(promise["floor_percent"], 93.0)
        self.assertEqual(promise["signal"], {"type": "dated_commitment", "tier": "likely", "score": 93.0})
        self.assertEqual(promise["url"], SIGNAL["url"])
        # The post's own time (06:13) used to be read as the window's end.
        self.assertNotEqual(promise["close_at"]["epoch_seconds"], rf.timestamp("2026-12-01T06:13:50+00:00")["epoch_seconds"])

    def test_a_centred_window_opens_as_far_before_the_target_as_it_closes_after(self):
        target = [t for t in rf.countdown_targets([self.row()], ANNOUNCED_NOW) if t["kind"] == "promised_reset"][0]
        self.assertEqual((target["open_at"]["epoch_seconds"], target["close_at"]["epoch_seconds"]),
                         (TARGET - 3600, WINDOW_CLOSE))
        self.assertEqual(target["band_basis"], "target_center_symmetric")
        self.assertEqual(target["state"], "upcoming")
        self.assertEqual(target["seconds_remaining_target"], TARGET - ANNOUNCED_NOW)
        self.assertEqual(target["post_id"], "2127647342405054646")

    def test_the_state_walks_upcoming_inside_elapsed_then_retires(self):
        row = self.row()
        seen = []
        for now in (ANNOUNCED_NOW, TARGET - 600, WINDOW_CLOSE + 60, WINDOW_CLOSE + 11 * 3600, WINDOW_CLOSE + 13 * 3600):
            targets = [t for t in rf.countdown_targets([row], now) if t["kind"] == "promised_reset"]
            seen.append(targets[0]["state"] if targets else None)
        self.assertEqual(seen, ["upcoming", "inside_window", "elapsed_awaiting_landing",
                                "elapsed_awaiting_landing", None])

    def test_a_signal_without_a_window_is_an_unclocked_promise_not_a_fake_window(self):
        bare = {key: value for key, value in SIGNAL.items() if key != "window"}
        row = self.row(official_signal=bare, latest_alert=None)
        self.assertFalse(row["promise"]["has_clock"])
        self.assertNotIn("close_at", row["promise"])
        self.assertEqual(row["promise"]["floor_percent"], 93.0)
        self.assertEqual([t for t in rf.countdown_targets([row], ANNOUNCED_NOW) if t["kind"] == "promised_reset"], [])
        self.assertEqual(len(rf.promises([row])), 1)

    def test_no_signal_and_no_commitment_means_no_promise(self):
        payload = codex_reset_payload()
        self.assertNotIn("promise", rf.normalize_codex_reset(payload, NOW))

    def test_the_older_teased_window_shape_still_counts_down(self):
        payload = codex_reset_payload()
        payload["teased_window"] = {"start": "2026-10-15T10:00:00.000Z", "end": "2026-10-15T12:00:00.000Z"}
        row = rf.normalize_codex_reset(payload, NOW)
        row.update({"status": "available"})
        target = [t for t in rf.countdown_targets([row], NOW) if t["kind"] == "promised_reset"][0]
        self.assertEqual((target["state"], target["seconds_remaining_close"]), ("inside_window", 7200.0))

    def test_an_active_alert_window_stands_in_when_the_signal_has_none(self):
        row = self.row(official_signal=None)
        self.assertEqual(row["promise"]["target_at"]["epoch_seconds"], TARGET)

    def test_a_live_alert_is_not_the_last_reset(self):
        row = self.row()
        self.assertEqual(row["last_reset"]["at"]["epoch_seconds"], rf.timestamp("2026-10-28T06:35:38+00:00")["epoch_seconds"])
        self.assertEqual((row["alert"]["kind"], row["alert"]["state"], row["alert"]["score"]), ("watch", "active", 93.0))

    def test_two_sources_naming_the_same_window_are_one_target(self):
        first, second = self.row(), self.row()
        second.update({"source": "willreset", "name": "Will Codex Reset"})
        targets = [t for t in rf.countdown_targets([first, second], ANNOUNCED_NOW) if t["kind"] == "promised_reset"]
        self.assertEqual(len(targets), 1)
        self.assertEqual(targets[0]["sources"], ["codex_reset", "willreset"])

    def test_hours_in_another_zone_are_not_read_as_utc(self):
        row = self.row()
        row["typical_window"] = {"label": "4 AM - 7 AM PT", "timezone": "America/Los_Angeles", "start_hour": 4, "end_hour": 7}
        typical = [t for t in rf.countdown_targets([row], ANNOUNCED_NOW) if t["kind"] == "typical_window"]
        self.assertEqual([t["precision"] for t in typical], ["label_only"])
        self.assertIsNone(typical[0]["seconds_remaining_close"])

    def test_refresh_retires_a_lapsed_countdown_and_keeps_the_rest(self):
        out = rf.collect_reset_forecast(now=ANNOUNCED_NOW, fetchers={
            "codex_reset": {"forecast": lambda now: self.row(), "history": None}})
        snapshot = {"sources": [out]}
        countdown = out["metrics"]["known_reset_countdown"]
        self.assertEqual([t["kind"] for t in countdown["value"]["targets"]], ["promised_reset", "typical_window"])
        rf.refresh_forecast_countdowns(snapshot, WINDOW_CLOSE + 13 * 3600)
        self.assertEqual([t["kind"] for t in countdown["value"]["targets"]], ["typical_window"])
        # only the usual announcement hours are left; with those gone too the metric reports nothing
        countdown["value"]["targets"] = []
        rf.refresh_forecast_countdowns({"sources": [out]}, WINDOW_CLOSE + 14 * 3600)
        self.assertEqual((countdown["status"], countdown["value"]), ("not_provided", None))


class PoolUnitTests(unittest.TestCase):
    def test_weighted_median_is_the_first_value_reaching_half(self):
        self.assertEqual(rf.weighted_median([(10, 0.3), (20, 0.2), (30, 0.5)]), 20)
        self.assertEqual(rf.weighted_median([(10, 1.0)]), 10)
        self.assertEqual(rf.weighted_median([(10, 0.6), (20, 0.4)]), 10)

    def test_an_exact_half_does_not_flip_on_float_noise(self):
        weights = [0.1, 0.2, 0.1, 0.1, 0.1]           # the first four sum to 0.5000000000000001 or 0.49999999999999994
        entries = [(10 * (i + 1), w) for i, w in enumerate(weights)] + [(60, 0.4)]
        self.assertEqual(rf.weighted_median(entries), 40)

    def test_a_kept_stale_reading_ages_from_when_it_was_read_when_the_site_gives_no_time(self):
        row = rows("codexreset_org")[0]
        row.update(status="stale", observed_at=rf.timestamp(NOW - 30 * 3600))
        weight, parts = rf.score_source(row, NOW)
        self.assertEqual(parts["freshness_weight"], 0.5)
        self.assertEqual(parts["age_hours"], 30.0)
        fresh = rows("codexreset_org")[0]
        self.assertEqual(rf.score_source(fresh, NOW)[1]["freshness_weight"], 1.0)


class RefreshStateTests(unittest.TestCase):
    """Each tracker keeps its own state: last good reading, failures, when to try again."""

    def feeds(self, available=("willreset", "codex_reset", "codexreset_org"), history=True, calls=None):
        return CollectTests().fetchers(available=available, with_history=history, calls=calls)

    def run_at(self, path, minutes, **options):
        return rf.collect_reset_forecast(now=NOW + minutes * 60, cache_path=path, fetchers=self.feeds(**options))

    def test_history_survives_a_refresh_that_does_not_fetch_it(self):
        # The old cache kept history only when there was no cache at all, so the second live
        # refresh wrote an empty history and the card stayed empty for good.
        with tempfile.TemporaryDirectory() as tmp:
            path = str(Path(tmp) / "reset-forecast.json")
            first = self.run_at(path, 0)
            self.assertEqual(len(first["metrics"]["reset_forecast"]["value"]["history_events"]), 2)
            later = self.run_at(path, 46, history=False)
            value = later["metrics"]["reset_forecast"]["value"]
            self.assertEqual(value["cache_state"], "fresh")
            self.assertEqual(len(value["history_events"]), 2)
            self.assertEqual(sorted(value["history_sources"]), ["codex_reset", "willreset"])

    def test_a_failed_history_read_keeps_the_history_it_had(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = str(Path(tmp) / "reset-forecast.json")
            self.run_at(path, 0)
            broken = self.feeds()
            broken["codex_reset"]["history"] = lambda: (_ for _ in ()).throw(SourceError("http_502"))
            out = rf.collect_reset_forecast(now=NOW + 46 * 60, cache_path=path, fetchers=broken)
            self.assertEqual(len(out["metrics"]["reset_forecast"]["value"]["history_events"]), 2)
            self.assertEqual(json.loads(Path(path).read_text())["tasks"]["codex_reset"]["history_error"], "http_502")

    def test_a_failed_refresh_keeps_the_last_good_reading_as_stale(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = str(Path(tmp) / "reset-forecast.json")
            self.run_at(path, 0)
            out = self.run_at(path, 46, available=("willreset", "codex_reset"))
            rows_ = {r["source"]: r for r in out["metrics"]["reset_forecast"]["value"]["sources"]}
            self.assertEqual(rows_["willreset"]["status"], "available")
            self.assertEqual(rows_["codexreset_org"]["status"], "stale")
            self.assertEqual(rows_["codexreset_org"]["reason"], "connection_failed")
            self.assertEqual(rows_["codexreset_org"]["health"]["failures"], 1)
            self.assertIsNotNone(rows_["codexreset_org"]["weight"])
            self.assertEqual(out["status"], "partial")
            self.assertEqual(out["diagnostics"]["sources_available"], 2)
            self.assertEqual(out["metrics"]["reset_forecast"]["value"]["cache_state"], "fresh")

    def test_a_reading_older_than_two_days_is_not_kept(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = str(Path(tmp) / "reset-forecast.json")
            self.run_at(path, 0)
            out = self.run_at(path, 49 * 60, available=("willreset", "codex_reset"))
            gone = [r for r in out["metrics"]["reset_forecast"]["value"]["sources"] if r["source"] == "codexreset_org"][0]
            self.assertEqual((gone["status"], gone["reason"]), ("error", "connection_failed"))

    def test_everything_down_after_a_good_run_is_stale_not_an_error(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = str(Path(tmp) / "reset-forecast.json")
            self.run_at(path, 0)
            out = self.run_at(path, 46, available=())
            self.assertEqual(out["metrics"]["reset_forecast"]["status"], "stale")
            self.assertEqual(out["metrics"]["reset_forecast"]["value"]["cache_state"], "stale")
            self.assertEqual(out["metrics"]["reset_forecast"]["value"]["ensemble"]["status"], "available")

    def test_a_dead_source_is_probed_with_back_off(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = str(Path(tmp) / "reset-forecast.json")
            attempts = []
            for minute in (0, 5, 15, 35, 75, 120):
                calls = []
                self.run_at(path, minute, available=("willreset", "codex_reset"), history=False, calls=calls)
                if "codexreset_org" in calls:
                    attempts.append(minute)
            # 5, 10, 20, 40 minutes, then the normal 45.
            self.assertEqual(attempts, [0, 5, 15, 35, 75, 120])
            calls = []
            self.run_at(path, 125, available=("willreset", "codex_reset"), history=False, calls=calls)
            self.assertNotIn("codexreset_org", calls)
            state = json.loads(Path(path).read_text())["tasks"]["codexreset_org"]
            self.assertEqual(state["failures"], 6)

    def test_failures_are_persisted_so_a_new_process_still_backs_off(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = str(Path(tmp) / "reset-forecast.json")
            with self.assertRaisesRegex(SourceError, "reset_forecast_sources_unavailable"):
                self.run_at(path, 0, available=())
            calls = []
            with self.assertRaises(SourceError):
                self.run_at(path, 2, available=(), calls=calls)
            self.assertEqual(calls, [])

    def test_a_clock_that_moved_backwards_does_not_freeze_a_source(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = str(Path(tmp) / "reset-forecast.json")
            self.run_at(path, 0)
            calls = []
            self.run_at(path, -30, calls=calls)
            self.assertEqual(len(calls), 3)

    def test_the_first_cache_layout_is_converted_not_thrown_away(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "reset-forecast.json"
            old = [dict(NORMALIZE["codex_reset"](), status="available", reason=None,
                        provenance="https://codex-reset.com/api/forecast"),
                   rf.error_row("willreset", "http_502"), rf.error_row("codexreset_org", "connection_failed")]
            history = {"codex_reset": rf.normalize_history("codex_reset", HistoryTests.RADAR)}
            path.write_text(json.dumps({"saved_at": NOW, "rows": old, "history": history, "throttle_minutes": 5}))
            calls = []
            out = rf.collect_reset_forecast(now=NOW + 6 * 60, cache_path=str(path), fetchers=self.feeds(calls=calls))
            # codex_reset was good a few minutes ago and is not asked again; the two failures are.
            self.assertEqual(sorted(calls), ["codexreset_org", "willreset"])
            self.assertIn("codex_reset", out["metrics"]["reset_forecast"]["value"]["history_sources"])
            self.assertEqual(json.loads(path.read_text())["schema"], rf.CACHE_SCHEMA)

    def test_an_unreadable_cache_is_ignored(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "reset-forecast.json"
            for junk in ("not json", "[]", json.dumps({"schema": 2, "tasks": {"willreset": {"kind": "x"}}})):
                path.write_text(junk)
                out = rf.collect_reset_forecast(now=NOW, cache_path=str(path), fetchers=self.feeds())
                self.assertEqual(out["status"], "available")

    def test_all_readings_too_old_to_pool_report_why(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = str(Path(tmp) / "reset-forecast.json")
            old = self.feeds(available=("willreset",), history=False)
            old["willreset"]["forecast"] = lambda now: dict(NORMALIZE["willreset"](),
                                                          updated_at=rf.timestamp(now - 60 * 3600))
            out = rf.collect_reset_forecast(now=NOW, cache_path=path, fetchers=old)
            self.assertEqual(out["metrics"]["reset_forecast"]["status"], "error")
            self.assertEqual(out["metrics"]["reset_forecast"]["reason"], "forecast_source_stale")

    def test_an_announced_reset_that_landed_has_no_countdown_left(self):
        announced = {"codex_reset": {"forecast": lambda now: dict(
            rf.normalize_codex_reset(announced_payload(), now), status="available"),
            "history": lambda: [{"post_id": "2127647342405054646", "kind": "reset", "confidence": "high",
                                 "landing": landing, "announced_at": rf.timestamp(ANNOUNCED_NOW - 3600),
                                 "sources": ["codex_reset"]}]}}
        for landing, expected in (("pending", ["promised_reset", "typical_window"]), ("observed", ["typical_window"])):
            out = rf.collect_reset_forecast(now=ANNOUNCED_NOW, fetchers=announced)
            kinds = [t["kind"] for t in out["metrics"]["known_reset_countdown"]["value"]["targets"]]
            self.assertEqual(kinds, expected, landing)
            announced["codex_reset"]["history"] = (lambda: [{"post_id": "2127647342405054646", "kind": "reset",
                                                             "confidence": "high", "landing": "observed",
                                                             "announced_at": rf.timestamp(ANNOUNCED_NOW - 3600),
                                                             "sources": ["codex_reset"]}])


class NewsCollectTests(unittest.TestCase):
    def news(self, calls=None, fail=None):
        def run(now):
            if calls is not None:
                calls.append(now)
            if fail:
                raise SourceError(fail)
            return {"events": [{"id": "claude:1", "post_id": "1", "provider": "claude", "kind": "reset",
                                "announced_at": rf.timestamp(NOW - 3600), "sources": ["claude_resets"],
                                "summary": "x", "url": None, "scope": "all", "usable_until": None,
                                "reset_type": None, "verification": None}],
                    "providers": {"claude": {"name": "Claude", "resets": 1, "banked": 0, "events": 1,
                                             "last_reset_at": rf.timestamp(NOW - 3600), "last_banked_at": None}}}
        return {"claude_resets": run}

    def test_news_rides_along_without_touching_the_forecast(self):
        out = rf.collect_reset_forecast(now=NOW, fetchers=CollectTests().fetchers(), news_fetchers=self.news())
        news = out["metrics"]["reset_forecast"]["value"]["news"]
        self.assertEqual([e["id"] for e in news["events"]], ["claude:1"])
        self.assertEqual(news["feeds"][0]["status"], "available")
        self.assertEqual(out["status"], "available")
        self.assertEqual(out["diagnostics"]["news_feeds_available"], 1)

    def test_a_failing_feed_is_reported_and_does_not_degrade_the_forecast(self):
        out = rf.collect_reset_forecast(now=NOW, fetchers=CollectTests().fetchers(), news_fetchers=self.news(fail="http_503"))
        value = out["metrics"]["reset_forecast"]["value"]
        self.assertEqual((value["news"]["feeds"][0]["status"], value["news"]["feeds"][0]["reason"]), ("error", "http_503"))
        self.assertEqual(value["news"]["events"], [])
        self.assertEqual(out["status"], "available")

    def test_the_last_good_news_is_kept_when_the_feed_goes_down(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = str(Path(tmp) / "reset-forecast.json")
            rf.collect_reset_forecast(now=NOW, fetchers=CollectTests().fetchers(), cache_path=path,
                                      news_fetchers=self.news())
            out = rf.collect_reset_forecast(now=NOW + 46 * 60, fetchers=CollectTests().fetchers(), cache_path=path,
                                            news_fetchers=self.news(fail="connection_failed"))
            news = out["metrics"]["reset_forecast"]["value"]["news"]
            self.assertEqual(len(news["events"]), 1)
            self.assertEqual((news["feeds"][0]["status"], news["feeds"][0]["reason"]), ("stale", "connection_failed"))

    def test_news_is_read_on_the_forecast_schedule_not_every_snapshot(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = str(Path(tmp) / "reset-forecast.json")
            calls = []
            for minute in (0, 1, 30, 46):
                rf.collect_reset_forecast(now=NOW + minute * 60, fetchers=CollectTests().fetchers(), cache_path=path,
                                          news_fetchers=self.news(calls))
            self.assertEqual(len(calls), 2)

    def test_switching_news_off_reads_nothing(self):
        calls = []
        out = rf.collect_reset_forecast(now=NOW, fetchers=CollectTests().fetchers(), news_fetchers=self.news(calls),
                                        news_enabled=False)
        self.assertEqual(calls, [])
        self.assertIsNone(out["metrics"]["reset_forecast"]["value"]["news"])

    def test_injected_trackers_never_pull_the_real_news_feed(self):
        with mock.patch.object(rf, "default_news_fetchers", side_effect=AssertionError("network route used")):
            out = rf.collect_reset_forecast(now=NOW, fetchers=CollectTests().fetchers())
        self.assertIsNone(out["metrics"]["reset_forecast"]["value"]["news"])

    def test_the_config_switch_and_the_app_switch_both_turn_news_off(self):
        from agent_meter.collector import reset_news_enabled
        self.assertTrue(reset_news_enabled({}, {}))
        self.assertTrue(reset_news_enabled({"enable_reset_news": True}, {"disabled_sources": ["claude"]}))
        self.assertFalse(reset_news_enabled({"enable_reset_news": False}, {}))
        self.assertFalse(reset_news_enabled({}, {"disabled_sources": ["reset_news"]}))
        self.assertTrue(reset_news_enabled({}, None))


class ServiceTests(unittest.TestCase):
    def config(self, tmp, **extra):
        out = {"app_roots": [], "runtime_dir": tmp, "enable_reset_news": False}
        out.update(extra)
        return out

    def test_collector_runs_the_source_offline_and_keeps_it_out_of_coverage(self):
        with tempfile.TemporaryDirectory() as tmp:
            with mock.patch.object(rf, "default_fetchers",
                                   lambda with_history: CollectTests().fetchers(with_history=with_history)):
                service = collect(self.config(tmp), now=NOW)
            src = [s for s in service["sources"] if s["id"] == "reset_forecast"]
            self.assertEqual(len(src), 1)
            self.assertEqual(src[0]["metrics"]["reset_forecast"]["status"], "available")
            self.assertTrue((Path(tmp)/"reset-forecast.json").is_file())
            self.assertNotIn("reset_forecast", [r["application"]["provider"] for r in service["coverage"]])
            # news was switched off by this test's config, so no feed block is reported
            self.assertIsNone(src[0]["metrics"]["reset_forecast"]["value"]["news"])

    def test_config_switch_stops_the_network_route(self):
        with tempfile.TemporaryDirectory() as tmp:
            service = collect(self.config(tmp, enable_reset_forecast=False), now=NOW)
            src = [s for s in service["sources"] if s["id"] == "reset_forecast"][0]
            self.assertEqual(src["status"], "not_connected")
            self.assertEqual(src["metrics"]["reset_forecast"]["reason"], "disabled_in_config")

    def test_the_app_preference_switch_stops_it_too(self):
        with tempfile.TemporaryDirectory() as tmp:
            with mock.patch.object(rf, "default_fetchers", lambda with_history: {}):
                service = collect(self.config(tmp, preferences={"disabled_sources": ["reset_forecast"]}), now=NOW)
            src = [s for s in service["sources"] if s["id"] == "reset_forecast"][0]
            self.assertEqual(src["status"], "not_connected")


class TransportTests(unittest.TestCase):
    def test_text_route_keeps_the_same_url_guards(self):
        for url in ("http://example.com/page", "https://user:secret@example.com/page"):
            with self.assertRaises(SourceError):
                get_text(url)
        with self.assertRaisesRegex(SourceError, "non_loopback_endpoint"):
            get_text("http://example.com/page", local=True)

    def test_oversized_page_is_rejected_not_truncated(self):
        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                body = b"<html>" + b"x" * 4096 + b"</html>"
                self.send_response(200)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *args):
                pass

        server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            url = "http://127.0.0.1:" + str(server.server_address[1]) + "/"
            self.assertEqual(len(get_text(url, local=True)), 6 + 4096 + 7)
            with self.assertRaisesRegex(SourceError, "response_too_large"):
                get_text(url, local=True, max_bytes=1024)
        finally:
            server.shutdown()
            server.server_close()
            thread.join()


if __name__ == "__main__":
    unittest.main()
