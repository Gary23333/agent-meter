"""Other vendors' reset announcements.

The catalogue shape follows the public Claude reset tracker's live feed (providers -> events with
id/date/kind/scope/note/url/verification); the first five events are taken from it as published, the
banked-reset rows are shaped after its documented optional fields and are not captured output.
"""

import unittest

from agent_meter import reset_news as rn
from agent_meter.model import SourceError, timestamp

NOW = 1796153100.0   # 2026-12-01 19:25 UTC
DAY = 86400
X = "https://x.com/ClaudeDevs/status/"

EVENTS = [
    {"id": "2044868953206612154", "date": "2026-04-16T20:02:04Z", "kind": "reset", "scope": "all",
     "note": "Fixed a bug where subscription rate limits weren't adjusted for long-context requests on Opus 4.7, "
             "then reset 5-hour and weekly limits.", "url": X + "2044868953206612154", "verification": "curated"},
    {"id": "2047371123185287223", "date": "2026-04-23T17:44:48Z", "kind": "reset", "scope": "all",
     "note": "Published a post-mortem on three Claude Code quality regressions, fixed in v2.1.116+, and reset "
             "usage limits for all subscribers.", "url": X + "2047371123185287223", "verification": "curated"},
    {"id": "2052064938840228237", "date": "2026-05-06T16:36:21Z", "kind": "policy", "scope": "paid plans",
     "note": "Doubled Claude Code's 5-hour limits on Pro, Max, Team and seat-based Enterprise, removed the "
             "peak-hours reduction, and raised Opus API limits.", "url": X + "2052064938840228237",
     "verification": "curated"},
    {"id": "2054639777685934564", "date": "2026-05-13T19:07:51Z", "kind": "policy", "scope": "paid plans",
     "note": "Raised Claude Code weekly limits 50% through July 13 for Pro, Max, Team and seat-based Enterprise "
             "users, on top of the doubled 5-hour limits.", "url": X + "2054639777685934564",
     "verification": "curated"},
    {"id": "2055347539923308703", "date": "2026-05-15T18:00:14Z", "kind": "reset", "scope": "all",
     "note": "A Friday reset of everyone's 5-hour and weekly rate limits, with no incident attached.",
     "url": X + "2055347539923308703", "verification": "curated"},
]
BANKED = {"id": "2120275296637321476", "date": "2026-11-10T21:59:58Z", "kind": "banked", "scope": "paid plans",
          "note": "One free full reset for all Pro, Max, Ultra and Team users, usable until December 10 at 2:00 PM PT.",
          "url": X + "2120275296637321476", "verification": "curated", "usableUntil": "2026-12-10T22:00:00Z"}
BANKED_AS_FLAVOUR = dict(BANKED, id="2119873095129550880", kind="reset", resetType="banked",
                         date="2026-11-09T19:21:45Z", usableUntil="2027-03-09T07:59:59Z")


def catalogue(*events, codex=None):
    providers = {"claude": {"name": "Claude", "product": "Claude Code", "account": "ClaudeDevs",
                            "accountUrl": "https://x.com/ClaudeDevs", "events": list(events)}}
    if codex is not None:
        providers["codex"] = {"name": "Codex", "product": "Codex", "account": "thsottiaux", "events": codex}
    return {"providers": providers}


class NormalizeTests(unittest.TestCase):
    def test_events_become_one_shape_newest_first(self):
        out = rn.normalize_claude_resets(catalogue(*EVENTS, BANKED), NOW)
        self.assertEqual([e["post_id"] for e in out["events"]][:2], ["2120275296637321476", "2055347539923308703"])
        first = out["events"][0]
        self.assertEqual((first["id"], first["provider"], first["kind"], first["scope"]),
                         ("claude:2120275296637321476", "claude", "banked", "paid plans"))
        self.assertEqual(first["sources"], ["claude_resets"])
        self.assertEqual(first["url"], X + "2120275296637321476")
        self.assertEqual(first["usable_until"]["utc"], "2026-12-10T22:00:00+00:00")
        self.assertEqual(first["announced_at"]["utc"], "2026-11-10T21:59:58+00:00")

    def test_banked_is_recognised_as_a_kind_or_as_a_flavour_of_reset(self):
        out = rn.normalize_claude_resets(catalogue(BANKED_AS_FLAVOUR, EVENTS[0]), NOW)
        by = {e["post_id"]: e for e in out["events"]}
        self.assertEqual(by["2119873095129550880"]["kind"], "banked")
        self.assertEqual(by["2119873095129550880"]["reset_type"], "banked")
        self.assertEqual(by["2044868953206612154"]["kind"], "reset")

    def test_a_kind_it_does_not_know_is_kept_in_the_trackers_own_words(self):
        out = rn.normalize_claude_resets(catalogue(dict(EVENTS[0], kind="Limit Change")), NOW)
        self.assertEqual(out["events"][0]["kind"], "limit_change")
        out = rn.normalize_claude_resets(catalogue(dict(EVENTS[0], kind=None)), NOW)
        self.assertEqual(out["events"][0]["kind"], "event")

    def test_the_provider_summary_counts_resets_and_banked_separately(self):
        row = rn.normalize_claude_resets(catalogue(*EVENTS, BANKED, BANKED_AS_FLAVOUR), NOW)["providers"]["claude"]
        self.assertEqual((row["events"], row["resets"], row["banked"]), (7, 3, 2))
        self.assertEqual(row["last_reset_at"]["utc"], "2026-05-15T18:00:14+00:00")
        self.assertEqual(row["last_banked_at"]["utc"], "2026-11-10T21:59:58+00:00")
        self.assertEqual((row["account"], row["account_url"]), ("ClaudeDevs", "https://x.com/ClaudeDevs"))

    def test_codex_is_not_repeated_as_news(self):
        out = rn.normalize_claude_resets(catalogue(EVENTS[0], codex=[dict(EVENTS[1], id="999")]), NOW)
        self.assertEqual({e["provider"] for e in out["events"]}, {"claude"})
        self.assertNotIn("codex", out["providers"])

    def test_unusable_events_are_skipped_not_guessed(self):
        junk = [{"id": None, "date": "2026-05-15T18:00:14Z"}, {"id": "7", "date": "yesterday"},
                {"id": "8", "date": "2026-05-15"}, "x", None,
                dict(EVENTS[0], id="9", url="http://insecure.example/x", note="n" * 600)]
        out = rn.normalize_claude_resets(catalogue(*junk, EVENTS[1]), NOW)
        by = {e["post_id"]: e for e in out["events"]}
        self.assertEqual(sorted(by), ["2047371123185287223", "9"])
        self.assertIsNone(by["9"]["url"])
        self.assertLessEqual(len(by["9"]["summary"]), 241)

    def test_a_changed_contract_is_reported_not_papered_over(self):
        for bad in ([], {}, {"providers": []}, {"providers": {"claude": {"events": "x"}}},
                    {"providers": {"claude": {"events": []}}}, catalogue({"id": None}), catalogue(codex=[EVENTS[0]])):
            with self.assertRaisesRegex(SourceError, "unsupported_news_contract"):
                rn.normalize_claude_resets(bad, NOW)

    def test_each_provider_is_capped(self):
        many = [dict(EVENTS[0], id=str(1000 + i), date=timestamp(NOW - i * DAY)["utc"].replace("+00:00", "Z"))
                for i in range(50)]
        out = rn.normalize_claude_resets(catalogue(*many), NOW)
        self.assertEqual(len(out["events"]), rn.PER_PROVIDER_LIMIT)
        self.assertEqual(out["events"][0]["post_id"], "1000")


class MergeTests(unittest.TestCase):
    def test_the_same_post_from_two_feeds_is_one_event_with_both_sources(self):
        first = rn.normalize_claude_resets(catalogue(EVENTS[0]), NOW)
        second = rn.normalize_claude_resets(catalogue(dict(EVENTS[0], note=None, url=None)), NOW)
        second["events"][0]["sources"] = ["other_tracker"]
        merged = rn.merge_news({"claude_resets": first, "other": second})
        self.assertEqual(len(merged["events"]), 1)
        self.assertEqual(merged["events"][0]["sources"], ["claude_resets", "other_tracker"])
        self.assertTrue(merged["events"][0]["summary"])
        self.assertIn("claude", merged["providers"])

    def test_the_list_is_capped_and_ordered(self):
        feed = {"events": [{"id": "claude:%d" % i, "post_id": str(i), "provider": "claude", "kind": "reset",
                            "announced_at": timestamp(NOW - i * 60), "sources": ["claude_resets"]}
                           for i in range(60)], "providers": {}}
        merged = rn.merge_news({"claude_resets": feed})
        self.assertEqual(len(merged["events"]), rn.NEWS_LIMIT)
        self.assertEqual(merged["events"][0]["post_id"], "0")

    def test_no_feeds_is_an_empty_list(self):
        self.assertEqual(rn.merge_news({}), {"events": [], "providers": {}})


class FetchTests(unittest.TestCase):
    def test_the_default_fetcher_reads_the_public_catalogue_without_credentials(self):
        from unittest import mock
        with mock.patch("agent_meter.reset_news.get_json", return_value=catalogue(EVENTS[0])) as get:
            out = rn.default_news_fetchers()["claude_resets"](NOW)
        url = get.call_args.args[0]
        self.assertEqual(url, "https://claude-resets.com/api/resets")
        self.assertEqual(set(get.call_args.kwargs), {"headers", "timeout"})
        self.assertNotIn("Cookie", get.call_args.kwargs["headers"])
        self.assertNotIn("Authorization", get.call_args.kwargs["headers"])
        self.assertEqual(len(out["events"]), 1)


if __name__ == "__main__":
    unittest.main()
