"""Claude "limit resets" (banked resets): the reset cards of a claude.ai plan.

claude.ai lists stored resets under Settings > Usage > "Limit resets". The web
usage endpoint returns them only when asked with ``?cedar_ember=1``; without the
parameter the same key is present but null. Anthropic documents none of this:
the field names come from one community sample (hamed-elfayome/Claude-Usage-Tracker
issue 358, November 2026) and the block name is described as internal, so every
field here is optional and a changed contract degrades this one metric without
touching the quota windows.

Grants are expanded into one card per remaining reset so the result has the
same shape as Codex's reset cards (``available_count`` + ``cards[]`` with
``expires_at``). Reminders, the menu-bar ticker, the pet, the collection ledger
and device sync all read that shape and so need no Claude-specific code.
"""

from .model import SourceError, timestamp

QUERY = "cedar_ember=1"
BLOCK_KEY = "cedar_ember"
CONTRACT = "claude_limit_resets_community_reported"
MAX_GRANTS = 20
MAX_CARDS = 24
UPCOMING_LIMIT = 5


def when(value):
    """An ISO instant, or None. A bad time on one grant must not sink the others."""
    if not isinstance(value, str) or not value.strip():
        return None
    try:
        return timestamp(value.strip())
    except SourceError:
        return None


def _flag(value):
    return value if isinstance(value, bool) else None


def _text(value, limit):
    if not isinstance(value, str):
        return None
    text = " ".join(value.split())
    return text[:limit] if text else None


def _count(value):
    if isinstance(value, float) and value.is_integer():
        value = int(value)
    return value if isinstance(value, int) and not isinstance(value, bool) and 0 <= value <= 1000 else None


def _clears(value):
    if not isinstance(value, list):
        return []
    return [text for text in (_text(item, 32) for item in value[:8]) if text]


def _blocking(value):
    """Why a grant cannot be used right now, as the plan itself words it."""
    if not isinstance(value, list):
        return None
    reasons = [text for text in (_text(item, 60) for item in value[:3]) if text]
    return ", ".join(reasons) or None


def _grant(raw, now):
    """(verdict, grant): held, upcoming, spent, expired or skipped (unreadable)."""
    if not isinstance(raw, dict):
        return "skipped", None
    left = _count(raw.get("resets_left"))
    if left is None:
        return "skipped", None
    if left == 0:
        return "spent", None
    ends, starts = when(raw.get("ends_at")), when(raw.get("starts_at"))
    if ends is not None and ends["epoch_seconds"] <= now:
        # An unused reset is lost when its grant ends.
        return "expired", None
    grant = {"id": _text(raw.get("id"), 64), "label": _text(raw.get("label"), 120),
             "type": _text(raw.get("type"), 24), "left": left,
             "total": _count(raw.get("resets_total")), "starts_at": starts, "ends_at": ends,
             "clears": _clears(raw.get("clears")), "usable_now": _flag(raw.get("usable_now")),
             "requires_limit": _flag(raw.get("use_requires_limit")), "paused": _flag(raw.get("paused")),
             "gives_back_weekly": _flag(raw.get("gives_back_weekly")),
             "unavailable": _text(raw.get("unavailable_reason"), 80) or _blocking(raw.get("blocking"))}
    return ("upcoming" if starts is not None and starts["epoch_seconds"] > now else "held"), grant


def _card(grant):
    ends = grant["ends_at"]
    return {"status": "available", "reset_type": grant["type"], "granted_at": grant["starts_at"],
            "expires_at": ends, "expiration_state": "no_expiry_reported" if ends is None else "active",
            "grant_id": grant["id"], "label": grant["label"], "clears": grant["clears"],
            "usable_now": grant["usable_now"], "use_requires_limit": grant["requires_limit"],
            "gives_back_weekly": grant["gives_back_weekly"], "unavailable_reason": grant["unavailable"]}


def normalize_reset_cards(block, now):
    """The ``cedar_ember`` block as a ``reset_cards`` metric value."""
    grants = block.get("grants") if isinstance(block, dict) else None
    if not isinstance(grants, list):
        raise SourceError("unsupported_claude_reset_contract")
    held, upcoming, counts = [], [], {"skipped": 0, "expired": 0}
    for raw in grants[:MAX_GRANTS]:
        verdict, grant = _grant(raw, now)
        if verdict in counts:
            counts[verdict] += 1
        elif verdict == "held":
            held.append(grant)
        elif verdict == "upcoming":
            upcoming.append(grant)
    skipped, expired = counts["skipped"], counts["expired"]
    if grants and skipped == len(grants[:MAX_GRANTS]):
        # Every grant was unreadable: that is a contract change, not "no cards".
        raise SourceError("unsupported_claude_reset_contract")
    cards = []
    for grant in sorted(held, key=lambda g: (g["ends_at"] or {"epoch_seconds": float("inf")})["epoch_seconds"]):
        cards.extend(_card(grant) for _ in range(grant["left"]))
    count = sum(grant["left"] for grant in held)
    known = [grant for grant in held if grant["usable_now"] is not None]
    usable = sum(grant["left"] for grant in known if grant["usable_now"] and not grant["paused"]) \
        if len(known) == len(held) else None
    expiries = [grant["ends_at"] for grant in held if grant["ends_at"] is not None]
    return {"available_count": count, "cards": cards[:MAX_CARDS],
            "details_state": "returned" if len(cards) <= MAX_CARDS else "truncated",
            "next_known_expiry": min(expiries, key=lambda stamp: stamp["epoch_seconds"]) if expiries else None,
            "usable_now_count": usable,
            "upcoming": [{"id": grant["id"], "label": grant["label"], "type": grant["type"], "resets": grant["left"],
                          "starts_at": grant["starts_at"], "ends_at": grant["ends_at"]}
                         for grant in upcoming[:UPCOMING_LIMIT]],
            "eligible": _flag(block.get("eligible")), "ineligible_reason": _text(block.get("ineligible_reason"), 60),
            "at_limit": _flag(block.get("at_limit")), "cooldown_until": when(block.get("cooldown_until")),
            "paused": _flag(block.get("paused_held")),
            "expired_grants": expired, "skipped_grants": skipped, "contract": CONTRACT}
