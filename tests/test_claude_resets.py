"""Claude "limit resets" (reset cards) from the claude.ai usage endpoint.

Anthropic documents no API for them. The fixtures follow the one community sample of the
`cedar_ember` block (Claude-Usage-Tracker issue 358) and are not captured from a live account.
"""

import unittest
from datetime import datetime, timezone
from unittest.mock import patch

from agent_meter import collection, pet, sync_payload
from agent_meter.claude_code import collect_claude_web, normalize_claude
from agent_meter.claude_resets import normalize_reset_cards
from agent_meter.model import SourceError, timestamp

NOW = datetime(2026, 12, 2, 4, 0, tzinfo=timezone.utc).timestamp()
DAY = 86400
FULL_ENDS = "2026-12-10T22:00:00+00:00"
FABLE_ENDS = "2027-03-09T07:59:59+00:00"


def full_grant(**extra):
    grant = {"id": "full-reset-2611", "label": "One full limit reset (November 2026)", "type": "full",
             "resets_total": 1, "resets_left": 1, "starts_at": "2026-11-10T22:00:00+00:00", "ends_at": FULL_ENDS,
             "clears": ["five_hour", "seven_day", "seven_day_overage_included"],
             "percent_used": {"five_hour": 12, "seven_day": 61}, "usable_now": True, "use_requires_limit": False,
             "paused": False, "gives_back_weekly": False, "unavailable_reason": None, "blocking": [], "arm": None}
    grant.update(extra)
    return grant


def fable_grant(**extra):
    grant = {"id": "fable-52-launch", "label": "Fable reset", "type": "fable", "resets_total": 3, "resets_left": 2,
             "starts_at": "2026-11-09T18:00:00+00:00", "ends_at": FABLE_ENDS, "clears": ["five_hour"],
             "usable_now": True, "use_requires_limit": False, "paused": False, "gives_back_weekly": True,
             "unavailable_reason": None, "blocking": []}
    grant.update(extra)
    return grant


def block(*grants, **extra):
    out = {"eligible": True, "ineligible_reason": None, "at_limit": False, "cooldown_until": None,
           "exhausted": [], "next_grant_id": None, "paused_held": False,
           "weekly_resets_at": "2026-12-08T23:00:00+00:00", "grants": list(grants)}
    out.update(extra)
    return out


def usage(cedar="absent", **extra):
    payload = {"five_hour": {"utilization": 37, "resets_at": "2026-12-02T05:00:00+00:00"},
               "seven_day": {"utilization": 12, "resets_at": "2026-12-08T00:00:00+00:00"},
               "extra_usage": {"is_enabled": False}}
    if cedar != "absent":
        payload["cedar_ember"] = cedar
    payload.update(extra)
    return payload


class NormalizeTests(unittest.TestCase):
    def test_a_full_reset_grant_is_one_card_with_its_expiry(self):
        value = normalize_reset_cards(block(full_grant()), NOW)
        self.assertEqual((value["available_count"], len(value["cards"]), value["details_state"]), (1, 1, "returned"))
        card = value["cards"][0]
        self.assertEqual((card["status"], card["reset_type"], card["grant_id"]), ("available", "full", "full-reset-2611"))
        self.assertEqual(card["expires_at"]["utc"], FULL_ENDS)
        self.assertEqual(card["expiration_state"], "active")
        self.assertEqual(card["clears"], ["five_hour", "seven_day", "seven_day_overage_included"])
        self.assertEqual(value["next_known_expiry"]["utc"], FULL_ENDS)
        self.assertEqual(value["usable_now_count"], 1)
        self.assertIs(value["eligible"], True)

    def test_a_multi_reset_grant_expands_and_cards_sort_by_expiry(self):
        value = normalize_reset_cards(block(fable_grant(), full_grant()), NOW)
        self.assertEqual(value["available_count"], 3)
        self.assertEqual([c["reset_type"] for c in value["cards"]], ["full", "fable", "fable"])
        self.assertEqual(value["cards"][1]["gives_back_weekly"], True)
        self.assertEqual(value["next_known_expiry"]["utc"], FULL_ENDS)

    def test_spent_lapsed_and_future_grants_are_not_held_cards(self):
        grants = [full_grant(resets_left=0), fable_grant(ends_at="2026-12-01T00:00:00+00:00"),
                  fable_grant(id="later", starts_at="2026-12-20T00:00:00+00:00", resets_left=1)]
        value = normalize_reset_cards(block(*grants), NOW)
        self.assertEqual((value["available_count"], value["cards"]), (0, []))
        self.assertEqual(value["expired_grants"], 1)
        self.assertEqual([item["id"] for item in value["upcoming"]], ["later"])

    def test_no_grants_is_a_zero_reading_not_an_absence(self):
        value = normalize_reset_cards(block(eligible=False, ineligible_reason="plan_not_eligible"), NOW)
        self.assertEqual((value["available_count"], value["cards"], value["next_known_expiry"]), (0, [], None))
        self.assertEqual((value["eligible"], value["ineligible_reason"]), (False, "plan_not_eligible"))

    def test_a_grant_without_an_end_time_is_kept_without_inventing_one(self):
        value = normalize_reset_cards(block(full_grant(ends_at=None)), NOW)
        self.assertEqual(value["cards"][0]["expiration_state"], "no_expiry_reported")
        self.assertIsNone(value["cards"][0]["expires_at"])
        self.assertIsNone(value["next_known_expiry"])

    def test_a_paused_or_blocked_card_is_held_but_not_usable_now(self):
        blocked = full_grant(usable_now=False, blocking=["cooldown"], unavailable_reason=None)
        value = normalize_reset_cards(block(blocked, fable_grant()), NOW)
        self.assertEqual(value["available_count"], 3)
        self.assertEqual(value["usable_now_count"], 2)
        self.assertEqual(value["cards"][0]["unavailable_reason"], "cooldown")

    def test_usable_count_is_unknown_when_a_grant_does_not_say(self):
        grant = full_grant()
        del grant["usable_now"]
        self.assertIsNone(normalize_reset_cards(block(grant), NOW)["usable_now_count"])

    def test_unreadable_grants_are_counted_and_only_all_unreadable_is_a_contract_error(self):
        value = normalize_reset_cards(block(full_grant(), {"id": "x", "resets_left": "many"}, "junk"), NOW)
        self.assertEqual((value["available_count"], value["skipped_grants"]), (1, 2))
        with self.assertRaisesRegex(SourceError, "unsupported_claude_reset_contract"):
            normalize_reset_cards(block({"resets_left": "many"}, None), NOW)

    def test_a_block_without_a_grant_list_is_a_contract_error(self):
        for bad in ({"eligible": True}, {"grants": "nope"}, [], "x"):
            with self.assertRaises(SourceError):
                normalize_reset_cards(bad, NOW)

    def test_card_list_is_capped_but_the_count_is_not(self):
        value = normalize_reset_cards(block(fable_grant(resets_left=40, resets_total=40)), NOW)
        self.assertEqual((value["available_count"], len(value["cards"]), value["details_state"]),
                         (40, 24, "truncated"))

    def test_free_text_is_bounded(self):
        value = normalize_reset_cards(block(full_grant(label="x" * 500, unavailable_reason="y" * 500)), NOW)
        self.assertLessEqual(len(value["cards"][0]["label"]), 120)
        self.assertLessEqual(len(value["cards"][0]["unavailable_reason"]), 80)


class MetricTests(unittest.TestCase):
    def test_the_block_becomes_the_reset_cards_metric(self):
        out = normalize_claude(usage(block(full_grant())), {}, NOW, "requested")
        self.assertEqual(out["metrics"]["reset_cards"]["status"], "available")
        self.assertEqual(out["metrics"]["reset_cards"]["value"]["available_count"], 1)
        self.assertEqual(out["status"], "available")

    def test_a_broken_block_costs_only_the_metric(self):
        out = normalize_claude(usage({"grants": 5}), {}, NOW, "requested")
        self.assertEqual((out["metrics"]["reset_cards"]["status"], out["metrics"]["reset_cards"]["reason"]),
                         ("error", "unsupported_claude_reset_contract"))
        self.assertEqual(out["status"], "partial")
        self.assertEqual(out["metrics"]["quota"]["status"], "available")

    def test_each_route_says_why_there_are_no_cards(self):
        cases = [("requested", usage(None), "not_provided", "claude_reset_cards_not_returned"),
                 ("requested", usage(), "not_provided", "claude_reset_cards_not_returned"),
                 ("rejected", usage(), "not_provided", "claude_reset_cards_param_rejected"),
                 ("unavailable", usage(), "not_connected", "claude_reset_cards_need_web_session")]
        for how, payload, status, reason in cases:
            metric = normalize_claude(payload, {}, NOW, how)["metrics"]["reset_cards"]
            self.assertEqual((metric["status"], metric["reason"], metric["value"]), (status, reason, None), how)

    def test_the_oauth_route_default_never_claims_a_zero(self):
        metric = normalize_claude(usage(), {}, NOW)["metrics"]["reset_cards"]
        self.assertIsNone(metric["value"])


class CollectTests(unittest.TestCase):
    SESSION = {"cookie": "sessionKey=abc", "user_agent": "UA"}
    ORGS = [{"uuid": "11111111-2222-3333-4444-555555555555", "capabilities": ["chat"]}]

    def collect(self, usage_replies):
        urls = []

        def fake(url, token=None, timeout=10, local=False, headers=None, body=None):
            urls.append(url)
            if url.endswith("/organizations"):
                return self.ORGS
            reply = usage_replies.pop(0)
            if isinstance(reply, SourceError):
                raise reply
            return reply

        with patch("agent_meter.claude_code.get_json", fake):
            return collect_claude_web(self.SESSION, NOW), urls

    def test_the_web_route_asks_for_the_stored_resets(self):
        out, urls = self.collect([usage(block(full_grant()))])
        self.assertTrue(urls[-1].endswith("/usage?cedar_ember=1"))
        self.assertEqual(out["metrics"]["reset_cards"]["value"]["available_count"], 1)

    def test_a_refused_parameter_retries_plain_and_keeps_the_quota(self):
        for code in ("http_400", "http_404", "http_422"):
            out, urls = self.collect([SourceError(code), usage()])
            self.assertEqual([u.rsplit("/usage", 1)[1] for u in urls[1:]], ["?cedar_ember=1", ""], code)
            self.assertEqual(out["metrics"]["reset_cards"]["reason"], "claude_reset_cards_param_rejected")
            self.assertEqual(out["metrics"]["quota"]["status"], "available")

    def test_other_errors_are_not_swallowed(self):
        for code in ("not_authenticated", "http_500", "connection_failed"):
            with self.assertRaises(SourceError) as caught:
                self.collect([SourceError(code)])
            self.assertEqual(caught.exception.code, code)


class ConsumerTests(unittest.TestCase):
    """Claude's cards must reach every consumer through the shape Codex already uses."""

    def claude(self):
        out = normalize_claude(usage(block(full_grant(), fable_grant())), {}, NOW, "requested")
        out["id"] = "claude"
        return out

    def test_expiry_reminders_name_claude(self):
        soon = full_grant(ends_at=timestamp(NOW + 20 * 3600)["utc"])
        src = normalize_claude(usage(block(soon)), {}, NOW, "requested")
        src["id"] = "claude"
        keys = [r["id"] for r in pet.compute_reminders({"sources": [src]}, 20, NOW) if r["kind"] == "reset_card"]
        self.assertEqual(keys, ["card|claude|%d|1" % int(NOW + 20 * 3600)])

    def test_device_sync_carries_count_and_expiries(self):
        row = sync_payload._reset_cards(self.claude())
        self.assertEqual(row["count"], 3)
        self.assertEqual(len(row["expiries"]), 3)
        self.assertEqual(row["expiries"][0], timestamp(FULL_ENDS)["epoch_seconds"])

    def test_the_collection_ledger_sees_a_card_being_used(self):
        ledger = collection.empty_ledger()
        before = self.claude()
        collection.track_reset_cards(ledger, [before], NOW)
        used = normalize_claude(usage(block(full_grant(resets_left=0), fable_grant())), {}, NOW + 60, "requested")
        used["id"] = "claude"
        collection.track_reset_cards(ledger, [used], NOW + 60)
        self.assertEqual(ledger["inventory"]["claude"]["count"], 2)
        self.assertEqual(ledger["drops"][-1]["card"], "rc_saved")


if __name__ == "__main__":
    unittest.main()
