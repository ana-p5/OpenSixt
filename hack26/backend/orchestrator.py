"""Autonomous SIXT MCP Orchestrator, 30-Second Voice Co-Pilot, and Self-Healing Engine.

Executes Steps 1-9 of the live SIXT Stage MCP automatically from sanitized Trip Intent,
strictly gates Step 10 (ConfirmBooking) behind explicit user confirmation, supports
real-time conversational tweaks, and executes GetBooking + 2-step CancelBooking for
self-healing disruptions and clean test-booking teardown.
"""

from __future__ import annotations

import copy
import re
import threading
import time
import uuid
from datetime import date, datetime, timedelta
from typing import Any, Dict, List, Optional, Tuple

from .config import settings
from .event_bus import event_bus
from .llm_gateway import llm_client
from .mcp_client import SixtMCPError, mcp_client


class SessionNotFoundError(LookupError):
    """Raised when a session_id does not exist."""


class ConflictStateError(ValueError):
    """Raised when an action conflicts with the session's current lifecycle state."""


class SessionStore:
    def __init__(self, max_sessions: int = 500, stale_ttl_seconds: float = 6 * 3600.0) -> None:
        self._lock = threading.Lock()
        self._sessions: Dict[str, Dict[str, Any]] = {}
        self._session_locks: Dict[str, threading.RLock] = {}
        self._last_access: Dict[str, float] = {}
        self._max_sessions = max(10, int(max_sessions))
        self._stale_ttl_seconds = float(stale_ttl_seconds)

    def _evict_if_needed_locked(self, now: float, protect_sid: Optional[str] = None) -> None:
        # 1. Drop expired cancelled or staged sessions past stale TTL
        if self._stale_ttl_seconds > 0:
            expired = [
                sid
                for sid, s in self._sessions.items()
                if sid != protect_sid
                and (now - self._last_access.get(sid, 0.0)) >= self._stale_ttl_seconds
                and s.get("status") != "confirmed"
            ]
            for sid in expired:
                self._sessions.pop(sid, None)
                self._last_access.pop(sid, None)
                self._session_locks.pop(sid, None)

        # 2. Enforce hard capacity bound (evict cancelled -> staged -> oldest confirmed)
        while len(self._sessions) > self._max_sessions:
            candidates = [sid for sid in self._sessions if sid != protect_sid]
            if not candidates:
                break

            def _evict_rank(sid: str) -> Tuple[int, float]:
                st = (self._sessions.get(sid) or {}).get("status") or ""
                if st == "cancelled":
                    pri = 0
                elif st != "confirmed":
                    pri = 1
                else:
                    pri = 2
                return (pri, self._last_access.get(sid, 0.0))

            victim = min(candidates, key=_evict_rank)
            self._sessions.pop(victim, None)
            self._last_access.pop(victim, None)
            self._session_locks.pop(victim, None)

        # 3. Clean up any orphaned lock entries
        orphan_locks = [sid for sid in self._session_locks if sid not in self._sessions]
        for sid in orphan_locks:
            self._session_locks.pop(sid, None)

    def lock_for(self, sid: str) -> threading.RLock:
        with self._lock:
            if sid not in self._sessions:
                # Never allocate persistent lock entries for nonexistent session IDs
                return threading.RLock()
            lk = self._session_locks.get(sid)
            if lk is None:
                lk = threading.RLock()
                self._session_locks[sid] = lk
            return lk

    def create(self, data: Dict[str, Any]) -> Dict[str, Any]:
        sid = data.get("session_id") or str(uuid.uuid4())[:12]
        data["session_id"] = sid
        now = time.time()
        with self._lock:
            self._sessions[sid] = data
            self._last_access[sid] = now
            if sid not in self._session_locks:
                self._session_locks[sid] = threading.RLock()
            self._evict_if_needed_locked(now, protect_sid=sid)
        return data

    def get(self, sid: str) -> Optional[Dict[str, Any]]:
        with self._lock:
            s = self._sessions.get(sid)
            if s is not None:
                self._last_access[sid] = time.time()
            return s

    def update(self, sid: str, data: Dict[str, Any]) -> Dict[str, Any]:
        now = time.time()
        with self._lock:
            self._sessions[sid] = data
            self._last_access[sid] = now
            if sid not in self._session_locks:
                self._session_locks[sid] = threading.RLock()
        return data

    def list_active_reservations(self) -> List[Dict[str, Any]]:
        out = []
        with self._lock:
            items = list(self._sessions.values())
        for s in items:
            sid = s.get("session_id")
            if not sid:
                continue
            with self.lock_for(sid):
                if s.get("reservation_id") and s.get("status") != "cancelled":
                    out.append(
                        {
                            "session_id": s["session_id"],
                            "reservation_id": s["reservation_id"],
                            "scenario_id": s.get("scenario_id"),
                            "vehicle": (s.get("summary") or {}).get("vehicle", {}).get("title"),
                            "total_price": (s.get("summary") or {}).get("total_price"),
                            "status": s.get("status"),
                        }
                    )
        return out


sessions = SessionStore()


def _emit_step(
    step_num: int,
    title: str,
    detail: str,
    status: str = "running",
    steps_log: Optional[List[Dict[str, Any]]] = None,
) -> None:
    payload = {"step": step_num, "title": title, "detail": detail, "status": status}
    event_bus.emit("orchestrator_step", payload)
    if steps_log is not None:
        steps_log.append(payload)


def _parse_price_amount(val: Any) -> float:
    if val is None:
        return 0.0
    if isinstance(val, (int, float)):
        return float(val)
    if isinstance(val, dict):
        return _parse_price_amount(val.get("amount") if val.get("amount") is not None else val.get("value"))
    m = re.search(r"(\d+(?:\.\d+)?)", str(val).replace(",", ""))
    return float(m.group(1)) if m else 0.0


def _rental_days(intent: Dict[str, Any]) -> int:
    try:
        p_d = date.fromisoformat(str(intent.get("pickup_date") or "")[:10])
        r_d = date.fromisoformat(str(intent.get("return_date") or "")[:10])
        raw_days = (r_d - p_d).days
        if raw_days <= 0:
            return 1
        days = raw_days
        p_t = str(intent.get("pickup_time") or "10:00")[:5]
        r_t = str(intent.get("return_time") or "18:00")[:5]
        if r_t > p_t:
            days += 1
        return max(1, days)
    except ValueError:
        return 3


def _offer_price(offer: Dict[str, Any]) -> float:
    try:
        return float(offer.get("price_total", {}).get("display_amount", {}).get("value", 99999))
    except (TypeError, ValueError):
        return 99999.0


def _offer_image(offer: Dict[str, Any]) -> str:
    imgs = offer.get("vehicle_images_v2") or []
    if isinstance(imgs, list):
        for entry in imgs:
            if not isinstance(entry, dict):
                continue
            for img in entry.get("images") or []:
                if not isinstance(img, dict):
                    continue
                for key in ("large_url", "medium_url", "small_url"):
                    if img.get(key):
                        return str(img[key]).strip()
    direct_imgs = offer.get("images")
    if isinstance(direct_imgs, list):
        for img in direct_imgs:
            if isinstance(img, str) and img.strip():
                return img.strip()
            if isinstance(img, dict):
                for key in ("large_url", "medium_url", "small_url", "url"):
                    if img.get(key):
                        return str(img[key]).strip()
    return str(offer.get("image_url") or offer.get("image") or "").strip()


def _compact_offer(offer: Dict[str, Any]) -> Dict[str, Any]:
    price_obj = offer.get("price_total", {}).get("display_amount", {})
    day_obj = offer.get("price_per_day", {}).get("display_amount", {})
    return {
        "offer_id": offer.get("offer_id"),
        "offer_matrix_id": offer.get("offer_matrix_id"),
        "title": offer.get("title", "SIXT Vehicle"),
        "subtitle": offer.get("subtitle", ""),
        "body_style": offer.get("body_style", ""),
        "group_type": offer.get("group_type", ""),
        "transmission": offer.get("transmission_display") or offer.get("transmission_type", ""),
        "passengers": offer.get("passengers_count", 5),
        "bags": offer.get("bags_count", 2),
        "is_electric": bool(offer.get("is_electric")),
        "is_hybrid": bool(offer.get("is_hybrid")),
        "price_total": price_obj.get("value"),
        "currency": price_obj.get("currency_code", "EUR"),
        "price_per_day": day_obj.get("value"),
        "image": _offer_image(offer),
    }


def _score_offer(offer: Dict[str, Any], intent: Dict[str, Any], for_upgrade: bool = False) -> float:
    score = 0.0
    gt = (offer.get("group_type") or "").upper()
    title_low = (offer.get("title") or "").lower()
    body_low = (offer.get("body_style") or "").lower()
    prefs = [g.upper() for g in (intent["upgrade_car_groups"] if for_upgrade else intent["preferred_car_groups"])]
    price = _offer_price(offer)
    vtype = int(intent.get("vehicle_type") or 1)

    wants_convertible = any("CONVERTIBLE" in p for p in prefs)
    wants_suv = any("SUV" in p for p in prefs)
    is_convertible_offer = (
        "CONVERTIBLE" in gt
        or any(w in title_low or w in body_low for w in ("convertible", "cabrio", "roadster"))
    )
    is_coupe_offer = (
        "COUPE" in gt
        or any(w in title_low or w in body_low for w in ("coupe", "coupé", "gran coupe", "gran coupé"))
    )

    best_group_score = 0.0
    for idx, p in enumerate(prefs):
        if gt == p:
            best_group_score = max(best_group_score, 45.0 - idx * 3.0)
        elif any(tag in gt and tag in p for tag in ("SUV", "CONVERTIBLE", "COUPE", "VAN", "WAGON", "SEDAN")):
            # SIXT Stage MCP often uses canonical base group_type (e.g. 'SUV') for PREMIUM_SUV / FULL_SIZE_SUV
            best_group_score = max(best_group_score, 43.0 - idx * 3.0)
        elif any(tag.lower() in body_low and tag in p for tag in ("SUV", "CONVERTIBLE", "COUPE", "VAN", "WAGON")):
            best_group_score = max(best_group_score, 32.0 - idx * 2.0)

    if best_group_score > 0.0:
        score += best_group_score
    elif wants_convertible and is_convertible_offer:
        score += 40.0
    elif wants_convertible and is_coupe_offer:
        # Sporty / grand-touring coupe fallback when winter fleet has no convertibles
        score += 34.0

    pax = int(offer.get("passengers_count") or 0)
    bags = int(offer.get("bags_count") or 0)
    req_pax = int(intent.get("passengers") or 2)
    req_bags = int(intent.get("min_bags") or 2)
    if pax >= req_pax:
        score += 18.0
    else:
        score -= 25.0

    if bags >= req_bags:
        score += 16.0
    elif bags >= max(1, req_bags - 1):
        score += 4.0
    else:
        score -= 10.0

    # Prefer genuinely spacious SUVs/wagons/MPVs over tiny 3-bag subcompacts for ski/family/gear trips
    addons_kw = [str(k).lower() for k in (intent.get("desired_addons_keywords") or [])]
    needs_spacious = (
        vtype == 1
        and not wants_convertible
        and (
            req_pax >= 4
            or req_bags >= 3
            or "ski" in addons_kw
            or "child seat" in addons_kw
            or wants_suv
        )
    )
    if needs_spacious and not for_upgrade:
        bag_cap = max(req_bags, 4)
        score += min(bags, bag_cap) * 2.5
        if bags <= 3 and any(s in title_low for s in ("mini ", "fiat 500", "smart ", "aygo", "corsa", "polo")):
            score -= 8.0

    # For commercial cargo vans (vehicle_type == 2), prefer full/mid-size cargo vans over tiny city delivery vans
    if vtype == 2 and not for_upgrade:
        if any(v in title_low for v in ("sprinter", "crafter", "id. buzz", "id buzz", "transporter", "vito", "daily", "transit", "master", "ducato", "boxer")):
            score += 14.0
        elif any(s in title_low for s in ("berlingo", "caddy", "kangoo", "combo", "doblo", "partner")):
            score -= 6.0

    if intent.get("prefer_electric") and offer.get("is_electric"):
        score += 35.0

    if intent.get("transmission") and (offer.get("transmission_type") or "").lower() == intent["transmission"]:
        score += 12.0

    # Dream-brand bonus from watched Reels & sanitized AI agent memories
    dream_reel = (intent.get("dream_reel_title") or "").lower()
    pref_brands = [str(b).lower() for b in (intent.get("preferred_brands") or []) if b]
    for brand in ("porsche", "bmw", "mercedes", "audi", "range rover", "land rover", "volvo", "sprinter", "tesla", "vw", "volkswagen", "skoda"):
        if brand in dream_reel and brand in title_low:
            score += 35.0 if for_upgrade else 15.0
        if brand in pref_brands and brand in title_low:
            score += 22.0 if not for_upgrade else 18.0

    if for_upgrade:
        # Prefer noticeably more premium / dream-tier vehicle
        if any(k in gt for k in ("LUXURY", "PREMIUM", "SPECIAL", "FULL_SIZE")):
            score += 28.0
        if any(b in title_low for b in ("porsche", "bmw x5", "bmw x3", "bmw 5", "bmw z4", "audi q", "mercedes", "land rover", "range rover")):
            score += 20.0
        score += min(price / 25.0, 18.0)
    else:
        # Smooth, gentle price tie-breaker so vehicle fit beats arbitrary price cliffs
        score -= min(max(price, 0.0), 1500.0) * 0.008

    return score


def _pick_offers(offers: List[Dict[str, Any]], intent: Dict[str, Any]) -> Tuple[Dict[str, Any], Optional[Dict[str, Any]], List[Dict[str, Any]]]:
    ranked_primary = sorted(offers, key=lambda o: _score_offer(o, intent, for_upgrade=False), reverse=True)
    primary = ranked_primary[0]

    remaining = [o for o in offers if o.get("offer_id") != primary.get("offer_id")]
    upgrade = None
    if remaining:
        ranked_upgrade = sorted(remaining, key=lambda o: _score_offer(o, intent, for_upgrade=True), reverse=True)
        # Prefer an upgrade that costs more than primary or has luxury vibe
        higher = [o for o in ranked_upgrade if _offer_price(o) >= _offer_price(primary)]
        upgrade = higher[0] if higher else ranked_upgrade[0]

    alternates = [primary]
    if upgrade:
        alternates.append(upgrade)
    for o in ranked_primary:
        if o.get("offer_id") not in {x.get("offer_id") for x in alternates}:
            alternates.append(o)
        if len(alternates) >= 5:
            break

    return primary, upgrade, alternates


def _choose_mileage_plan(plans: List[Dict[str, Any]], intent: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    if not plans:
        return None
    km_needed = int(intent.get("estimated_roundtrip_km", 400)) * 1.25
    unlimited_plan = next((p for p in plans if "unlimited" in (p.get("title") or "").lower()), None)

    if intent.get("mileage_recommendation") == "unlimited" and unlimited_plan:
        return unlimited_plan

    # Check if a limited plan safely covers km_needed
    for p in plans:
        title = (p.get("title") or "").lower()
        m = re.search(r"(\d[\d,\.]*)\s*km", title)
        if m:
            cap = float(m.group(1).replace(",", "").replace(".", ""))
            if cap >= km_needed:
                return p

    return unlimited_plan or plans[0]


def _choose_protection(packages: List[Dict[str, Any]], preference: str) -> Optional[Dict[str, Any]]:
    if not packages:
        return None
    pref = (preference or "maximum").lower()
    if pref == "none":
        return next((p for p in packages if float(p.get("price") or 0) == 0), packages[0])
    if pref == "basic":
        return next((p for p in packages if p.get("stars") == 1), packages[0])
    if pref == "balanced":
        return next((p for p in packages if p.get("stars") == 2), packages[-1])
    # maximum: highest star count (All Inclusive / 3 stars)
    return max(packages, key=lambda p: (int(p.get("stars") or 0), float(p.get("price") or 0)))


def _choose_addons(addons: List[Dict[str, Any]], keywords: List[str]) -> List[Dict[str, Any]]:
    selected: List[Dict[str, Any]] = []
    seen_codes = set()
    kw_low = [k.lower() for k in keywords]
    for addon in addons:
        code = addon.get("charge_code")
        if not code or code in seen_codes:
            continue
        title_low = (addon.get("title") or "").lower()
        desc_low = (addon.get("description") or "").lower()
        # Skip individual protection duplicates when full protection package is selected
        if addon.get("is_protection"):
            continue
        matched = False
        for kw in kw_low:
            if (
                kw in title_low
                or (kw == "ski" and code == "SR")
                or (kw == "child seat" and code == "CS")
                or (kw == "booster" and code == "BS")
                or (kw == "additional driver" and code == "AD")
                or (kw == "cross border" and code == "UF")
                or (kw in ("gps", "navigation") and code == "NG")
                or (kw == "refuel" and code == "FF")
            ):
                matched = True
                break
            if kw in ("snow", "winter") and ("winter" in title_low or "snow" in title_low or "chain" in desc_low or code == "SC"):
                matched = True
                break
        if matched:
            seen_codes.add(code)
            selected.append({"charge_code": code, "quantity": 1, "title": addon.get("title"), "price_label": addon.get("price_label")})
    return selected


_OPENING_DAY_NAMES = {
    "1": "Mon",
    "2": "Tue",
    "3": "Wed",
    "4": "Thu",
    "5": "Fri",
    "6": "Sat",
    "7": "Sun",
    "8": "Hol",
}


def _is_branch_closed_error(exc: Exception) -> bool:
    msg = str(exc).upper()
    return any(
        tok in msg
        for tok in (
            "ERROR_BRANCH_CLOSED_AT_PICKUP_TIME",
            "ERROR_BRANCH_CLOSED_AT_RETURN_TIME",
            "BRANCH_CLOSED",
            "STATION_CLOSED",
            "OUTSIDE_OPENING_HOURS",
            "OPENING_HOURS",
            "BRANCH IS CLOSED",
            "CLOSED AT PICKUP",
            "CLOSED AT RETURN",
            "PICKUP_TIME_OUTSIDE",
            "RETURN_TIME_OUTSIDE",
        )
    )


def _is_no_offers_error(exc: Exception) -> bool:
    msg = str(exc).upper()
    return any(
        tok in msg
        for tok in (
            "ERROR_OFFER_NOT_FOUND",
            "OFFER_NOT_FOUND",
            "NO_OFFERS",
            "NO OFFERS",
            "NO_VEHICLES_AVAILABLE",
            "NO VEHICLES AVAILABLE",
            "SOLD_OUT",
        )
    )


def _extract_open_hhmm(raw_oh: Any) -> Tuple[str, str]:
    """Best-effort (open_hhmm, close_hhmm) from SelectLocation opening_hours."""
    if isinstance(raw_oh, dict):
        summaries = raw_oh.get("summaries") or []
        if summaries and isinstance(summaries, list):
            first = summaries[0] or {}
            segs = first.get("opening_hours_segments") or []
            if segs and isinstance(segs, list):
                seg = segs[0] or {}
                st = str(seg.get("start") or "")[:5]
                en = str(seg.get("end") or "")[:5]
                if st == "00:00" and en == "00:00":
                    return "09:00", "18:00"
                if re.match(r"^\d{2}:\d{2}$", st) and re.match(r"^\d{2}:\d{2}$", en):
                    return st, en
    return "09:00", "18:00"


def _shift_hhmm(hhmm: str, delta_minutes: int) -> str:
    try:
        hh, mm = map(int, hhmm[:5].split(":"))
    except Exception:
        return "10:00"
    total = max(0, min(23 * 60 + 30, hh * 60 + mm + delta_minutes))
    return f"{total // 60:02d}:{total % 60:02d}"


def _build_branch_recovery_windows(
    pickup_date: str,
    pickup_time: str,
    return_date: str,
    return_time: str,
    raw_oh: Any = None,
) -> List[Tuple[str, str, str, str]]:
    """Builds deduplicated fallback (p_date, p_time, r_date, r_time) windows for closed branches."""
    p_d = date.fromisoformat(pickup_date)
    r_d = date.fromisoformat(return_date)
    span_days = max(0, (r_d - p_d).days)
    open_hhmm, close_hhmm = _extract_open_hhmm(raw_oh)
    safe_open = _shift_hhmm(open_hhmm, 60)
    safe_close = _shift_hhmm(close_hhmm, -60)
    if safe_close <= safe_open:
        safe_open, safe_close = "10:00", "16:00"

    next_p = p_d + timedelta(days=1)
    next_r = next_p + timedelta(days=span_days)
    next2_p = p_d + timedelta(days=2)
    next2_r = next2_p + timedelta(days=span_days)
    next3_p = p_d + timedelta(days=3)
    next3_r = next3_p + timedelta(days=span_days)
    r_plus1 = r_d + timedelta(days=1)

    same_day = pickup_date == return_date
    cand1_r = min(return_time, safe_close) if return_time > safe_open else safe_close
    if same_day and cand1_r <= safe_open:
        cand1_r = safe_close

    raw_candidates: List[Tuple[str, str, str, str]] = []
    # If pickup is late evening (after safe_close), prefer next open morning early in recovery
    if pickup_time > safe_close:
        raw_candidates.append((next_p.isoformat(), safe_open, next_r.isoformat(), safe_close))
        raw_candidates.append((next_p.isoformat(), "10:00", next_r.isoformat(), "17:00"))
    # Branch opening hours on the same day
    raw_candidates.append((pickup_date, safe_open, return_date, cand1_r))
    # Return-only shift +1d (handles pickup open on weekday/Sat, return closed on Sun)
    if not same_day:
        raw_candidates.append((pickup_date, min(max(pickup_time, safe_open), safe_close), r_plus1.isoformat(), safe_close))
    # Standard midday hours on the same day (works for short Saturday schedules)
    raw_candidates.append((pickup_date, "10:00", return_date, "17:00"))
    raw_candidates.append((pickup_date, "12:00", return_date, "15:00"))
    # Next open morning (+1d, +2d, +3d covers late-night, Sunday, and holiday weekend closures)
    raw_candidates.append((next_p.isoformat(), "10:00", next_r.isoformat(), "17:00"))
    raw_candidates.append((next2_p.isoformat(), "10:00", next2_r.isoformat(), "17:00"))
    raw_candidates.append((next3_p.isoformat(), "10:00", next3_r.isoformat(), "17:00"))

    seen = {(pickup_date, pickup_time, return_date, return_time)}
    out: List[Tuple[str, str, str, str]] = []
    for cand in raw_candidates:
        cp_d, cp_t, cr_d, cr_t = cand
        if cp_d == cr_d and cr_t <= cp_t:
            continue
        if cand not in seen:
            seen.add(cand)
            out.append(cand)
    return out


def _airport_fallback_query(branch_name: str, pickup_query: str = "") -> str:
    combined = f"{branch_name} {pickup_query}".lower()
    for city, airport in (
        ("frankfurt", "Frankfurt Airport"),
        ("berlin", "Berlin Brandenburg Airport"),
        ("hamburg", "Hamburg Airport"),
        ("stuttgart", "Stuttgart Airport"),
        ("cologne", "Cologne Bonn Airport"),
        ("köln", "Cologne Bonn Airport"),
        ("düsseldorf", "Düsseldorf Airport"),
        ("dusseldorf", "Düsseldorf Airport"),
        ("zurich", "Zurich Airport"),
        ("zürich", "Zurich Airport"),
        ("vienna", "Vienna Airport"),
        ("wien", "Vienna Airport"),
    ):
        if city in combined:
            return airport
    return "Munich Airport"


def _select_open_airport_fallback(
    location_meta: Dict[str, Any],
    base_offer_args: Dict[str, Any],
    intent: Dict[str, Any],
    step_prefix: str = "Step",
    steps_log: Optional[List[Dict[str, Any]]] = None,
) -> Dict[str, Any]:
    """Switches a closed city branch to the nearest major airport branch and retries GetOffers."""
    fb_query = _airport_fallback_query(
        str(location_meta.get("branch_name") or location_meta.get("title") or ""),
        str(intent.get("pickup_query") or ""),
    )
    fb_sugg = mcp_client.call_tool(
        "SuggestLocations",
        {"query": fb_query, "vehicle_type": intent["vehicle_type"], "language": "en"},
        step_label=f"{step_prefix} · SuggestLocations (Open Airport Fallback)",
    )
    fb_list = fb_sugg.get("suggestions") or []
    if not fb_list and fb_query != "Munich Airport":
        fb_query = "Munich Airport"
        fb_sugg = mcp_client.call_tool(
            "SuggestLocations",
            {"query": fb_query, "vehicle_type": intent["vehicle_type"], "language": "en"},
            step_label=f"{step_prefix} · SuggestLocations (Munich Airport Fallback)",
        )
        fb_list = fb_sugg.get("suggestions") or []
    if not fb_list:
        raise SixtMCPError(f"No open airport fallback branch found for {fb_query!r}")

    fb_branch = next(
        (s["location"] for s in fb_list if isinstance(s, dict) and s.get("location", {}).get("is_sixt_branch")),
        fb_list[0]["location"],
    )
    fb_sel = mcp_client.call_tool(
        "SelectLocation",
        {
            "location_id": fb_branch["location_id"],
            "vehicle_type": intent["vehicle_type"],
            "language": "en",
        },
        step_label=f"{step_prefix} · SelectLocation (Open Airport Fallback)",
    )
    loc_sel_id = fb_sel["location_selection_id"]
    branch_name = fb_sel.get("title") or fb_branch.get("title") or fb_query
    raw_opening_hours = fb_branch.get("opening_hours") or fb_sel.get("opening_hours")
    pos = fb_sel.get("position") or {}

    location_meta["location_id"] = fb_branch["location_id"]
    location_meta["location_selection_id"] = loc_sel_id
    location_meta["title"] = branch_name
    location_meta["branch_name"] = branch_name
    location_meta["formatted_address"] = fb_sel.get("formatted_address") or f"{branch_name}, Germany"
    if pos.get("latitude") is not None:
        location_meta["lat"] = float(pos["latitude"])
    if pos.get("longitude") is not None:
        location_meta["lon"] = float(pos["longitude"])
    location_meta["opening_hours"] = _format_opening_hours(raw_opening_hours)
    location_meta["raw_opening_hours"] = raw_opening_hours
    location_meta["bay_hint"] = f"{branch_name} · SIXT Express Bay"

    base_offer_args["pickup_location_selection_id"] = loc_sel_id
    base_offer_args["return_location_selection_id"] = loc_sel_id
    offers_res, used_args = _fetch_offers_with_relaxation(
        base_offer_args,
        intent,
        raw_oh=raw_opening_hours,
        step_label=f"{step_prefix} · GetOffers (Airport Fallback)",
        steps_log=steps_log,
    )
    base_offer_args.clear()
    base_offer_args.update(used_args)
    return offers_res


def _fetch_offers_with_relaxation(
    base_offer_args: Dict[str, Any],
    intent: Dict[str, Any],
    raw_oh: Any,
    step_label: str,
    steps_log: Optional[List[Dict[str, Any]]] = None,
) -> Tuple[Dict[str, Any], Dict[str, Any]]:
    """Calls GetOffers with branch-hours recovery and graceful filter relaxation on empty / ERROR_OFFER_NOT_FOUND."""
    attempt_args = dict(base_offer_args)

    def _safe_call(args: Dict[str, Any], lbl: str) -> Dict[str, Any]:
        try:
            return _call_get_offers_with_branch_recovery(
                args,
                intent,
                raw_oh=raw_oh,
                step_label=lbl,
                steps_log=steps_log,
            )
        except SixtMCPError as exc:
            if _is_no_offers_error(exc):
                return {"offers": []}
            raise

    offers_res = _safe_call(attempt_args, step_label)
    offers_list = offers_res.get("offers") or []

    if not offers_list and attempt_args.get("show_electric_only"):
        attempt_args.pop("show_electric_only", None)
        offers_res = _safe_call(attempt_args, f"{step_label} (Relax EV)")
        offers_list = offers_res.get("offers") or []

    if not offers_list and attempt_args.get("transmission_type"):
        attempt_args.pop("transmission_type", None)
        offers_res = _safe_call(attempt_args, f"{step_label} (Broad)")
        offers_list = offers_res.get("offers") or []

    return offers_res, attempt_args


def _city_fallback_queries(pickup_query: str, branch_name: str = "") -> List[str]:
    """Builds broader city / central-station fallback queries when a specific branch has no offers or no suggestions."""
    combined = f"{pickup_query} {branch_name}".lower()
    out: List[str] = []
    if "berlin" in combined:
        if "hauptbahnhof" not in combined and "central train station" not in combined:
            out.append("Berlin Hauptbahnhof")
        out.append("Berlin")
    for needle, city in (
        ("munich", "Munich"),
        ("münchen", "Munich"),
        ("frankfurt", "Frankfurt"),
        ("hamburg", "Hamburg"),
        ("stuttgart", "Stuttgart"),
        ("cologne", "Cologne"),
        ("köln", "Cologne"),
        ("düsseldorf", "Düsseldorf"),
        ("dusseldorf", "Düsseldorf"),
        ("zurich", "Zurich"),
        ("zürich", "Zurich"),
        ("vienna", "Vienna"),
        ("wien", "Vienna"),
    ):
        if needle in combined and city not in out:
            out.append(city)
    parts = [p for p in re.split(r"[\s,/]+", pickup_query.strip()) if p]
    if len(parts) >= 2 and parts[0] not in out:
        out.append(parts[0])
    return out


def _apply_selected_branch_meta(
    location_meta: Dict[str, Any],
    branch: Dict[str, Any],
    selected_loc: Dict[str, Any],
    fallback_title: str,
) -> Tuple[str, str, Any, str]:
    loc_sel_id = selected_loc["location_selection_id"]
    branch_name = selected_loc.get("title") or branch.get("title") or fallback_title
    raw_opening_hours = branch.get("opening_hours") or selected_loc.get("opening_hours")
    pos = selected_loc.get("position") or {}
    bay_hint = f"{branch_name} · SIXT Express Bay"

    location_meta["location_id"] = branch["location_id"]
    location_meta["location_selection_id"] = loc_sel_id
    location_meta["title"] = branch_name
    location_meta["branch_name"] = branch_name
    location_meta["formatted_address"] = selected_loc.get("formatted_address") or f"{branch_name}, Germany"
    if pos.get("latitude") is not None:
        location_meta["lat"] = float(pos["latitude"])
    if pos.get("longitude") is not None:
        location_meta["lon"] = float(pos["longitude"])
    location_meta["opening_hours"] = _format_opening_hours(raw_opening_hours)
    location_meta["raw_opening_hours"] = raw_opening_hours
    location_meta["bay_hint"] = bay_hint
    return loc_sel_id, branch_name, raw_opening_hours, bay_hint


def _call_get_offers_with_branch_recovery(
    base_offer_args: Dict[str, Any],
    intent: Dict[str, Any],
    raw_oh: Any,
    step_label: str,
    steps_log: Optional[List[Dict[str, Any]]] = None,
) -> Dict[str, Any]:
    """Calls GetOffers, automatically adjusting pickup/return window if the branch is closed."""
    try:
        return mcp_client.call_tool("GetOffers", base_offer_args, step_label=step_label)
    except SixtMCPError as first_exc:
        if not _is_branch_closed_error(first_exc):
            raise

        orig_p = f"{base_offer_args['pickup_date']} {base_offer_args['pickup_time']}"
        last_exc: Exception = first_exc
        for p_d, p_t, r_d, r_t in _build_branch_recovery_windows(
            base_offer_args["pickup_date"],
            base_offer_args["pickup_time"],
            base_offer_args["return_date"],
            base_offer_args["return_time"],
            raw_oh=raw_oh,
        ):
            retry_args = dict(base_offer_args)
            retry_args["pickup_date"] = p_d
            retry_args["pickup_time"] = p_t
            retry_args["return_date"] = r_d
            retry_args["return_time"] = r_t
            try:
                res = mcp_client.call_tool(
                    "GetOffers",
                    retry_args,
                    step_label=f"{step_label} (Branch-Hours Adjusted {p_d} {p_t})",
                )
                base_offer_args["pickup_date"] = p_d
                base_offer_args["pickup_time"] = p_t
                base_offer_args["return_date"] = r_d
                base_offer_args["return_time"] = r_t
                intent["pickup_date"] = p_d
                intent["pickup_time"] = p_t
                intent["return_date"] = r_d
                intent["return_time"] = r_t
                intent["branch_hours_adjusted_note"] = (
                    f"Branch was closed at {orig_p}; shifted pickup to {p_d} {p_t}."
                )
                _emit_step(
                    3,
                    "BranchHoursRecovery",
                    intent["branch_hours_adjusted_note"],
                    steps_log=steps_log,
                )
                return res
            except SixtMCPError as retry_exc:
                last_exc = retry_exc
                if not _is_branch_closed_error(retry_exc):
                    raise
        raise last_exc


def _format_opening_hours(raw_oh: Any) -> str:
    if isinstance(raw_oh, str) and raw_oh.strip():
        return raw_oh.strip()
    if isinstance(raw_oh, dict):
        summaries = raw_oh.get("summaries") or []
        if summaries and isinstance(summaries, list):
            first = summaries[0] or {}
            segs = first.get("opening_hours_segments") or []
            if segs and isinstance(segs, list):
                seg = segs[0] or {}
                st = str(seg.get("start") or "06:00")[:5]
                en = str(seg.get("end") or "23:00")[:5]
                if st == "00:00" and en == "00:00":
                    return "Mon–Sun 00:00–24:00 (24h)"
                s_raw = str(first.get("start_day") if first.get("start_day") is not None else "Mon").strip()
                e_raw = str(first.get("end_day") if first.get("end_day") is not None else "Sun").strip()
                s_day = _OPENING_DAY_NAMES.get(s_raw, s_raw.title()[:3])
                e_day = _OPENING_DAY_NAMES.get(e_raw, e_raw.title()[:3])
                if s_day == e_day:
                    return f"{s_day} {st}–{en}"
                return f"{s_day}–{e_day} {st}–{en}"
    return "Mon–Sun 06:00–23:00"


def _default_cockpit_state(bay_hint: Optional[str] = None) -> Dict[str, Any]:
    return {
        "locked": True,
        "lights_flashing": False,
        "climate_on": False,
        "cabin_temp_c": 14.0,
        "bay_hint": bay_hint or "SIXT Express Bay",
    }


def _refine_world_intel_with_mcp(
    world_intel: Dict[str, Any],
    intent: Dict[str, Any],
    plans: List[Dict[str, Any]],
    summary: Dict[str, Any],
) -> Dict[str, Any]:
    wi = copy.deepcopy(world_intel or {})
    rationale = list(wi.get("quantified_rationale") or [])
    if not rationale:
        return wi

    route_km = int(intent.get("estimated_roundtrip_km", 400))
    one_way_km = intent.get("one_way_km", round(route_km / 2, 1))
    one_way_min = intent.get("one_way_minutes", 120)

    limited_cap = None
    extra_rate = 0.36
    unlim_label = ""
    for p in plans or []:
        title = p.get("title") or p.get("label") or ""
        m = re.search(r"(\d[\d,\.]*)\s*km", title.lower())
        if m and limited_cap is None:
            limited_cap = int(float(m.group(1).replace(",", "").replace(".", "")))
            emc = p.get("extra_mileage_cost")
            if isinstance(emc, dict) and emc.get("amount") is not None:
                try:
                    extra_rate = float(emc["amount"])
                except (TypeError, ValueError):
                    pass
            elif isinstance(emc, str):
                m_rate = re.search(r"(\d+(?:\.\d+)?)", emc)
                if m_rate:
                    extra_rate = float(m_rate.group(1))
        if "unlimited" in title.lower():
            unlim_label = p.get("price_label") or ""

    cap = limited_cap or 900
    overage_km = max(0, route_km - cap)
    margin_km = max(0, cap - route_km)
    est_overage = round(overage_km * extra_rate, 2)
    chosen_mp = (summary.get("mileage_plan") or {}).get("label") or (summary.get("mileage_plan") or {}).get("title") or "Matched plan"

    rationale[0] = {
        "label": "OSRM Route & Mileage Break-Even",
        "metric": f"{one_way_km} km one-way · ~{route_km} km round-trip ({one_way_min} min)",
        "explanation": (
            f"SIXT Stage base cap is {cap} km; {route_km} km route exceeds cap by {overage_km} km."
            if overage_km > 0
            else f"SIXT Stage base cap ({cap} km) covers {route_km} km route with {margin_km} km buffer."
        ),
        "savings_or_impact": (
            f"{chosen_mp} avoids ~{est_overage:.2f} EUR overage at €{extra_rate:.2f}/km"
            + (f" ({unlim_label})" if unlim_label else "")
            if overage_km > 0
            else f"{chosen_mp} leaves {margin_km} km safety margin"
        ),
    }
    wi["quantified_rationale"] = rationale
    return wi


def _configure_draft_booking(
    offer_matrix_id: str,
    offer_id: str,
    intent: Dict[str, Any],
    override_protection: Optional[str] = None,
    override_mileage: Optional[str] = None,
    override_addon_codes: Optional[List[Tuple[str, int]]] = None,
    steps_log: Optional[List[Dict[str, Any]]] = None,
) -> Dict[str, Any]:
    """Runs Steps 4-9 on Sixt MCP for a chosen offer."""
    _emit_step(4, "CreateBooking", f"Creating draft reservation for offer {offer_id}", steps_log=steps_log)
    created = mcp_client.call_tool(
        "CreateBooking",
        {"offer_matrix_id": offer_matrix_id, "offer_id": offer_id, "language": "en"},
        step_label="Step 4 · CreateBooking",
    )
    booking_id = created["booking_id"]
    currency = created.get("currency") or "EUR"

    # Step 5: Mileage plan
    _emit_step(5, "Mileage Plan", f"Matching plan to ~{intent['estimated_roundtrip_km']} km round-trip", steps_log=steps_log)
    mp_res = mcp_client.call_tool(
        "GetMileagePlans",
        {"booking_id": booking_id, "currency": currency, "language": "en"},
        step_label="Step 5 · GetMileagePlans",
    )
    plans = mp_res.get("mileage_plans") or created.get("mileage_plans") or []
    chosen_plan = None
    if plans:
        if override_mileage == "unlimited":
            chosen_plan = next((p for p in plans if "unlimited" in (p.get("title") or "").lower()), plans[-1])
        else:
            chosen_plan = _choose_mileage_plan(plans, intent)
        if chosen_plan and not mp_res.get("auto_selected"):
            mcp_client.call_tool(
                "ConfigureMileagePlan",
                {
                    "booking_id": booking_id,
                    "plan_number": str(chosen_plan["plan_number"]),
                    "currency": currency,
                    "language": "en",
                },
                step_label="Step 5 · ConfigureMileagePlan",
            )

    # Step 6: Protection package
    prot_pref = override_protection or intent.get("protection_preference", "maximum")
    _emit_step(6, "Protection Package", f"Tailoring protection ({prot_pref}) to weather & road risk", steps_log=steps_log)
    pp_res = mcp_client.call_tool(
        "GetProtectionPackages",
        {"booking_id": booking_id, "currency": currency, "language": "en"},
        step_label="Step 6 · GetProtectionPackages",
    )
    packages = pp_res.get("packages") or created.get("packages") or []
    chosen_pkg = _choose_protection(packages, prot_pref)
    if chosen_pkg:
        mcp_client.call_tool(
            "ConfigureAddOns",
            {
                "booking_id": booking_id,
                "packages": [str(chosen_pkg["id"])],
                "currency": currency,
                "language": "en",
            },
            step_label="Step 6 · ConfigureAddOns (Protection)",
        )

    # Step 7: Add-ons
    _emit_step(7, "Trip Add-Ons", "Selecting gear & cross-border extras from your life signals", steps_log=steps_log)
    ao_res = mcp_client.call_tool(
        "GetAddOns",
        {"booking_id": booking_id, "currency": currency, "language": "en"},
        step_label="Step 7 · GetAddOns",
    )
    available_addons = ao_res.get("addons") or []
    avail_codes = {str(a.get("charge_code")).upper() for a in available_addons if a.get("charge_code")}
    if override_addon_codes is not None:
        filtered_overrides = [
            (str(c).strip().upper(), int(q))
            for c, q in override_addon_codes
            if str(c).strip().upper() in avail_codes
        ]
        product_options = [{"charge_code": c, "quantity": q} for c, q in filtered_overrides]
        selected_addons_meta = [
            a
            for a in available_addons
            if any(c == str(a.get("charge_code") or "").upper() and q > 0 for c, q in filtered_overrides)
        ]
    else:
        chosen_addons = _choose_addons(available_addons, intent.get("desired_addons_keywords", []))
        product_options = [{"charge_code": a["charge_code"], "quantity": a["quantity"]} for a in chosen_addons]
        selected_addons_meta = chosen_addons

    if product_options:
        mcp_client.call_tool(
            "ConfigureAddOns",
            {
                "booking_id": booking_id,
                "product_options": product_options,
                "currency": currency,
                "language": "en",
            },
            step_label="Step 7 · ConfigureAddOns (Extras)",
        )

    # Step 8: Driver details
    drv = intent["driver"]
    _emit_step(8, "ConfigureDriver", f"Applying local vault driver profile ({drv['first_name']} {drv['last_name']})", steps_log=steps_log)
    mcp_client.call_tool(
        "ConfigureDriver",
        {
            "booking_id": booking_id,
            "first_name": drv["first_name"],
            "last_name": drv["last_name"],
            "email": drv["email"],
            "phone_number": drv["phone_number"].replace(" ", ""),
            "date_of_birth": drv["date_of_birth"],
            "street": drv["street"],
            "city": drv["city"],
            "zip_code": drv["zip_code"],
            "country_code": drv["country_code"],
            "currency": currency,
            "language": "en",
        },
        step_label="Step 8 · ConfigureDriver",
    )

    # Step 9: Summary (strictly pausing before Step 10!)
    _emit_step(9, "GetBookingSummary", "Assembling final staged trip card — awaiting explicit confirmation", steps_log=steps_log)
    summary = mcp_client.call_tool(
        "GetBookingSummary",
        {"booking_id": booking_id, "currency": currency, "language": "en"},
        step_label="Step 9 · GetBookingSummary",
    )

    return {
        "booking_id": booking_id,
        "currency": currency,
        "summary": summary,
        "available_mileage_plans": plans,
        "available_packages": packages,
        "available_addons": available_addons,
        "selected_addons_meta": selected_addons_meta,
    }


def _build_copilot_opening(intent: Dict[str, Any], summary: Dict[str, Any], upgrade_compact: Optional[Dict[str, Any]]) -> str:
    vehicle_title = (summary.get("vehicle") or {}).get("title", "your car")
    total_price = summary.get("total_price", "")
    pickup_loc = summary.get("pickup_location", intent["pickup_query"])
    prot_name = (summary.get("protection") or {}).get("name", "full protection")
    addon_titles = [a.get("title") or a.get("name") for a in (summary.get("add_ons") or []) if a.get("title") or a.get("name")]
    addon_phrase = f" plus {', '.join(addon_titles[:3])}" if addon_titles else ""
    upgrade_phrase = ""
    if upgrade_compact and upgrade_compact.get("title") != vehicle_title:
        upgrade_phrase = (
            f" Or, since you rewatched those Reels, I can swap you into a {upgrade_compact['title']} "
            f"(from {upgrade_compact['price_total']} {upgrade_compact['currency']} base)."
        )

    # Try SIXT LLM Gateway for ultra-natural spoken opener
    llm_reply = llm_client.chat(
        messages=[
            {
                "role": "system",
                "content": (
                    "You are SIXT Sixth Sense Co-Pilot, a charismatic, hyper-concise voice assistant. "
                    "Speak in 2 short, punchy sentences (under 48 words total) suitable for text-to-speech. "
                    "Never use bullet points or markdown. Reference 1-2 specific clues from the user's chats/Reels/weather, "
                    "state the exact staged car, pickup, total price, and invite explicit confirmation or the Reel upgrade."
                ),
            },
            {
                "role": "user",
                "content": (
                    f"User: {intent['driver']['first_name']}. Trip: {intent['trip_title']} ({intent['destination']}). "
                    f"Weather: {intent['weather_summary']}. Dream Reel: {intent.get('dream_reel_title')}. "
                    f"Staged car: {vehicle_title} at {pickup_loc} ({intent['pickup_date']} {intent['pickup_time']}), "
                    f"{prot_name}{addon_phrase}. Total: {total_price}. "
                    f"Optional Reel Upgrade: {upgrade_compact['title'] if upgrade_compact else 'none'}."
                ),
            },
        ],
        temperature=0.5,
        max_tokens=140,
    )
    if llm_reply:
        return llm_reply.strip().strip('"')

    return (
        f"Hey {intent['driver']['first_name']} — saw your {intent['trip_title']} plans and the weather ahead. "
        f"I staged a {vehicle_title} at {pickup_loc} for {intent['pickup_time']} with {prot_name}{addon_phrase} — {total_price} total, pay on arrival."
        f"{upgrade_phrase} Want me to lock it in?"
    )


def _sync_catalog_selections(s: Dict[str, Any]) -> None:
    summary = s.get("summary") or {}
    cur_mp_num = str((summary.get("mileage_plan") or {}).get("plan_number") or "")
    for p in s.get("available_mileage_plans") or []:
        p["is_selected"] = bool(cur_mp_num and str(p.get("plan_number")) == cur_mp_num)

    cur_prot_id = str((summary.get("protection") or {}).get("id") or "")
    for pkg in s.get("available_packages") or []:
        pkg["is_selected"] = bool(cur_prot_id and str(pkg.get("id")) == cur_prot_id)

    active_codes = {a.get("charge_code") for a in (summary.get("add_ons") or []) if a.get("charge_code")}
    for addon in s.get("available_addons") or []:
        addon["is_selected"] = addon.get("charge_code") in active_codes


def stage_from_harmony_context(
    context_res: Dict[str, Any],
    allow_offline_fallback: bool = False,
) -> Dict[str, Any]:
    """Stages Steps 1-9 on live SIXT Stage MCP from a structured HarmonyOS context_res."""
    intent = context_res["intent"]
    scenario_id = context_res.get("scenario_id") or "custom"
    steps_log: List[Dict[str, Any]] = []

    # Step 1: SuggestLocations
    clean_pickup_query = re.sub(r"^sixt\s+", "", str(intent["pickup_query"] or "").strip(), flags=re.IGNORECASE).strip() or "Munich"
    _emit_step(1, "SuggestLocations", f"Finding SIXT branch for '{clean_pickup_query}'", steps_log=steps_log)
    sugg = mcp_client.call_tool(
        "SuggestLocations",
        {
            "query": clean_pickup_query,
            "vehicle_type": intent["vehicle_type"],
            "language": "en",
        },
        step_label="Step 1 · SuggestLocations",
    )
    suggestions = sugg.get("suggestions") or []
    if not suggestions:
        for fb_q in _city_fallback_queries(clean_pickup_query):
            if fb_q.lower() == clean_pickup_query.lower():
                continue
            sugg = mcp_client.call_tool(
                "SuggestLocations",
                {"query": fb_q, "vehicle_type": intent["vehicle_type"], "language": "en"},
                step_label=f"Step 1 · SuggestLocations (Fallback '{fb_q}')",
            )
            suggestions = sugg.get("suggestions") or []
            if suggestions:
                break
    if not suggestions and intent["vehicle_type"] == 2:
        sugg = mcp_client.call_tool(
            "SuggestLocations",
            {"query": "Munich", "vehicle_type": 2, "language": "en"},
            step_label="Step 1 · SuggestLocations (Fallback)",
        )
        suggestions = sugg.get("suggestions") or []
    if not suggestions:
        raise SixtMCPError(f"No SIXT branches found for '{intent['pickup_query']}'")

    sixt_branches = [
        s["location"]
        for s in suggestions
        if isinstance(s, dict) and s.get("location", {}).get("is_sixt_branch")
    ]
    if not sixt_branches:
        sixt_branches = [s["location"] for s in suggestions if isinstance(s, dict) and s.get("location")]
    branch = sixt_branches[0]
    location_id = branch["location_id"]

    # Step 2: SelectLocation
    _emit_step(2, "SelectLocation", f"Selecting {branch.get('title', location_id)}", steps_log=steps_log)
    selected_loc = mcp_client.call_tool(
        "SelectLocation",
        {
            "location_id": location_id,
            "vehicle_type": intent["vehicle_type"],
            "language": "en",
        },
        step_label="Step 2 · SelectLocation",
    )
    loc_sel_id = selected_loc["location_selection_id"]

    pos = selected_loc.get("position") or {}
    branch_name = selected_loc.get("title") or branch.get("title") or clean_pickup_query
    bay_hint = intent.get("bay_hint") or f"{branch_name} · SIXT Express Bay"
    origin_geo = intent.get("origin_geo") or {"lat": 48.1351, "lon": 11.5820}
    raw_opening_hours = branch.get("opening_hours") or selected_loc.get("opening_hours")
    location_meta = {
        "location_id": location_id,
        "location_selection_id": loc_sel_id,
        "title": branch_name,
        "branch_name": branch_name,
        "formatted_address": selected_loc.get("formatted_address") or f"{branch_name}, Germany",
        "lat": float(pos["latitude"]) if pos.get("latitude") is not None else float(origin_geo.get("lat", 48.1351)),
        "lon": float(pos["longitude"]) if pos.get("longitude") is not None else float(origin_geo.get("lon", 11.5820)),
        "opening_hours": _format_opening_hours(raw_opening_hours),
        "raw_opening_hours": raw_opening_hours,
        "bay_hint": bay_hint,
    }

    # Step 3: GetOffers (with filter relaxation -> sibling branches -> city/airport fallback)
    _emit_step(3, "GetOffers", f"Searching live SIXT fleet ({intent['pickup_date']} -> {intent['return_date']})", steps_log=steps_log)
    initial_offer_args: Dict[str, Any] = {
        "pickup_location_selection_id": loc_sel_id,
        "return_location_selection_id": loc_sel_id,
        "pickup_date": intent["pickup_date"],
        "return_date": intent["return_date"],
        "pickup_time": intent["pickup_time"],
        "return_time": intent["return_time"],
        "vehicle_type": intent["vehicle_type"],
        "language": "en",
        "driver_age": int(intent["driver"].get("age", 29)),
    }
    if intent.get("transmission") and intent["vehicle_type"] == 1:
        initial_offer_args["transmission_type"] = intent["transmission"]
    if intent.get("prefer_electric"):
        initial_offer_args["show_electric_only"] = True

    base_offer_args = dict(initial_offer_args)
    offers_res: Dict[str, Any] = {"offers": []}
    offers_list: List[Dict[str, Any]] = []
    tried_branch_ids = {location_id}

    try:
        offers_res, base_offer_args = _fetch_offers_with_relaxation(
            initial_offer_args,
            intent,
            raw_oh=raw_opening_hours,
            step_label="Step 3 · GetOffers",
            steps_log=steps_log,
        )
        offers_list = offers_res.get("offers") or []
    except SixtMCPError as branch_exc:
        if not _is_branch_closed_error(branch_exc):
            raise
        offers_list = []

    # Fallback A: Try sibling branches returned by SuggestLocations (restoring original EV/transmission filters!)
    if not offers_list:
        candidate_fallbacks: List[Dict[str, Any]] = list(sixt_branches[1:4])
        # If the initial query only matched 1 branch (e.g. "Berlin Mitte"), expand with city / central station branches
        if not candidate_fallbacks:
            for city_q in _city_fallback_queries(clean_pickup_query, branch_name):
                try:
                    city_sugg = mcp_client.call_tool(
                        "SuggestLocations",
                        {"query": city_q, "vehicle_type": intent["vehicle_type"], "language": "en"},
                        step_label=f"Step 3b · SuggestLocations (City Fallback '{city_q}')",
                    )
                except SixtMCPError:
                    continue
                for s_item in city_sugg.get("suggestions") or []:
                    loc = s_item.get("location") if isinstance(s_item, dict) else None
                    if loc and loc.get("is_sixt_branch") and loc.get("location_id") not in tried_branch_ids:
                        candidate_fallbacks.append(loc)
                if candidate_fallbacks:
                    break

        for sib_branch in candidate_fallbacks[:3]:
            sib_id = sib_branch.get("location_id")
            if not sib_id or sib_id in tried_branch_ids:
                continue
            tried_branch_ids.add(sib_id)
            try:
                sib_sel = mcp_client.call_tool(
                    "SelectLocation",
                    {
                        "location_id": sib_id,
                        "vehicle_type": intent["vehicle_type"],
                        "language": "en",
                    },
                    step_label=f"Step 3b · SelectLocation ({sib_branch.get('title', sib_id)})",
                )
                sib_sel_id = sib_sel["location_selection_id"]
                sib_raw_oh = sib_branch.get("opening_hours") or sib_sel.get("opening_hours")
                sib_args = dict(initial_offer_args)
                sib_args["pickup_location_selection_id"] = sib_sel_id
                sib_args["return_location_selection_id"] = sib_sel_id
                sib_res, sib_used_args = _fetch_offers_with_relaxation(
                    sib_args,
                    intent,
                    raw_oh=sib_raw_oh,
                    step_label=f"Step 3b · GetOffers ({sib_branch.get('title', sib_id)})",
                    steps_log=steps_log,
                )
                sib_offers = sib_res.get("offers") or []
                if sib_offers:
                    offers_res = sib_res
                    offers_list = sib_offers
                    base_offer_args = sib_used_args
                    loc_sel_id, branch_name, raw_opening_hours, bay_hint = _apply_selected_branch_meta(
                        location_meta,
                        sib_branch,
                        sib_sel,
                        clean_pickup_query,
                    )
                    break
            except SixtMCPError as sib_exc:
                if _is_branch_closed_error(sib_exc) or _is_no_offers_error(sib_exc):
                    continue
                raise

    # Fallback B: Open major airport fallback (restoring original EV/transmission filters first)
    if not offers_list and "airport" not in branch_name.lower():
        airport_args = dict(initial_offer_args)
        offers_res = _select_open_airport_fallback(
            location_meta=location_meta,
            base_offer_args=airport_args,
            intent=intent,
            step_prefix="Step 3b",
            steps_log=steps_log,
        )
        base_offer_args = airport_args
        loc_sel_id = location_meta["location_selection_id"]
        branch_name = location_meta["branch_name"]
        raw_opening_hours = location_meta.get("raw_opening_hours")
        bay_hint = location_meta["bay_hint"]
        offers_list = offers_res.get("offers") or []

    if not offers_list:
        raise SixtMCPError("No offers returned for selected station/dates")

    offer_matrix_id = offers_res["offer_matrix_id"]

    extra_premium_offers: List[Dict[str, Any]] = []
    if intent["vehicle_type"] == 1:
        try:
            prem_args = dict(base_offer_args)
            prem_args["show_most_expensive"] = True
            prem_res = mcp_client.call_tool("GetOffers", prem_args, step_label="Step 3b · GetOffers (Dream Tier)")
            extra_premium_offers = prem_res.get("offers") or []
            for po in extra_premium_offers:
                po["_matrix_id"] = prem_res.get("offer_matrix_id", offer_matrix_id)
        except SixtMCPError:
            extra_premium_offers = []

    for o in offers_list:
        o["_matrix_id"] = offer_matrix_id

    combined_offers: List[Dict[str, Any]] = []
    seen_oids = set()
    for o in offers_list + extra_premium_offers:
        oid = o.get("offer_id")
        if oid and oid not in seen_oids:
            seen_oids.add(oid)
            combined_offers.append(o)

    primary_offer, upgrade_offer, alternate_offers = _pick_offers(combined_offers, intent)

    # Steps 4-9 for primary offer
    draft = _configure_draft_booking(
        offer_matrix_id=primary_offer.get("_matrix_id", offer_matrix_id),
        offer_id=primary_offer["offer_id"],
        intent=intent,
        steps_log=steps_log,
    )

    primary_compact = _compact_offer(primary_offer)
    if isinstance(draft["summary"].get("vehicle"), dict) and not draft["summary"]["vehicle"].get("image") and primary_compact.get("image"):
        draft["summary"]["vehicle"]["image"] = primary_compact["image"]

    upgrade_compact = _compact_offer(upgrade_offer) if upgrade_offer else None
    if upgrade_compact and upgrade_offer:
        upgrade_compact["offer_matrix_id"] = upgrade_offer.get("_matrix_id", offer_matrix_id)

    alternates_compact = []
    for a in alternate_offers:
        ca = _compact_offer(a)
        ca["offer_matrix_id"] = a.get("_matrix_id", offer_matrix_id)
        alternates_compact.append(ca)

    refined_wi = _refine_world_intel_with_mcp(
        context_res["world_intel"],
        intent,
        draft["available_mileage_plans"],
        draft["summary"],
    )
    opening_pitch = _build_copilot_opening(intent, draft["summary"], upgrade_compact)

    session_data: Dict[str, Any] = {
        "mode": "live_sixt_stage",
        "status": "staged_awaiting_confirmation",
        "scenario_id": scenario_id,
        "device_id": context_res.get("device_id", ""),
        "signals": context_res.get("signals") or {},
        "intent": intent,
        "world_intel": refined_wi,
        "privacy_firewall": context_res["privacy_firewall"],
        "location": location_meta,
        "offer_matrix_id": primary_offer.get("_matrix_id", offer_matrix_id),
        "selected_offer": primary_compact,
        "upgrade_offer": upgrade_compact,
        "alternate_offers": alternates_compact,
        "booking_id": draft["booking_id"],
        "currency": draft["currency"],
        "summary": draft["summary"],
        "available_mileage_plans": draft["available_mileage_plans"],
        "available_packages": draft["available_packages"],
        "available_addons": draft["available_addons"],
        "reservation_id": None,
        "live_booking": None,
        "cancel_preview": None,
        "cancel_fee": "",
        "digital_key": None,
        "scenic_poi": context_res.get("scenic_poi"),
        "cockpit_state": _default_cockpit_state(bay_hint=bay_hint),
        "steps": steps_log,
        "copilot_intro": opening_pitch,
        "spoken_reply": opening_pitch,
        "copilot_history": [{"role": "assistant", "text": opening_pitch, "ts": time.time()}],
        "chaos_history": [],
        "is_healed": False,
        "heal_alert_banner": "",
        "last_heal_summary": "",
        "mcp_steps_completed": 9,
    }
    _sync_catalog_selections(session_data)
    sessions.create(session_data)
    _emit_step(9, "Staged Ready", f"{draft['summary']['vehicle']['title']} ready · {draft['summary']['total_price']}", status="done", steps_log=steps_log)
    return session_data


def _recompute_offline_summary_pricing(s: Dict[str, Any], base_vehicle_price: Optional[float] = None) -> None:
    if base_vehicle_price is not None:
        s["_offline_base_price"] = float(base_vehicle_price)
    base_price = float(s.get("_offline_base_price") or 189.0)
    summary = s["summary"]
    days = _rental_days(s.get("intent") or {})

    mp = summary.get("mileage_plan") or {}
    mp_amt = _parse_price_amount(mp.get("price_label"))
    if "/ day" in str(mp.get("price_label") or "").lower():
        mp_amt *= days

    prot = summary.get("protection") or {}
    prot_amt = float(prot.get("price") if prot.get("price") is not None else _parse_price_amount(prot.get("price_label")))
    if prot_amt > 0 and ("/ day" in str(prot.get("price_label") or "").lower() or prot.get("price") is not None):
        prot_amt *= days

    addons_amt = 0.0
    for a in summary.get("add_ons") or []:
        qty = int(a.get("quantity", 1) or 1)
        val = _parse_price_amount(a.get("price_label"))
        if "/ day" in str(a.get("price_label") or "").lower():
            val *= days
        addons_amt += val * qty

    extras_total = round(mp_amt + prot_amt + addons_amt, 2)
    total = round(base_price + extras_total, 2)
    cur = summary.get("currency") or s.get("currency", "EUR")
    summary["total_price"] = f"{total:.2f} {cur}"
    summary["price_breakdown"] = [
        {"label": "RENTAL_CHARGES", "title": "Base vehicle rental", "amount": f"{base_price:.2f} {cur}"},
        {"label": "PROTECTION_AND_EXTRAS", "title": "Protection, mileage & extras", "amount": f"{extras_total:.2f} {cur}"},
        {"label": "TOTAL", "title": "Total (pay on pickup)", "amount": f"{total:.2f} {cur}"},
    ]


def _extract_consent_ids(summary: Dict[str, Any], sms_opt_in: Optional[bool] = None) -> List[str]:
    terms = summary.get("terms") or []
    chosen: List[str] = []
    yes_id = None
    no_id = None
    for t in terms:
        if not isinstance(t, dict):
            continue
        conf = (t.get("confirmation") or "").lower()
        ttype = (t.get("type") or "").lower()
        cid = t.get("consent_id")
        if not cid or conf == "none":
            continue
        if ttype == "text_message_v2":
            if yes_id is None:
                yes_id = cid
        elif ttype == "no_text_message":
            if no_id is None:
                no_id = cid
        elif t.get("required"):
            chosen.append(cid)
    if sms_opt_in is True:
        if yes_id:
            chosen.append(yes_id)
    elif sms_opt_in is False:
        if no_id:
            chosen.append(no_id)
        elif yes_id and not no_id:
            chosen.append(yes_id)
    else:
        if no_id:
            chosen.append(no_id)
        elif yes_id:
            chosen.append(yes_id)
    return list(dict.fromkeys(chosen))


def _resolve_consent_ids(
    summary: Dict[str, Any],
    consent_ids: Optional[List[str]] = None,
    sms_opt_in: Optional[bool] = None,
) -> List[str]:
    terms = summary.get("terms") or []
    yes_sms_ids = [
        t["consent_id"]
        for t in terms
        if isinstance(t, dict) and (t.get("type") or "").lower() == "text_message_v2" and t.get("consent_id")
    ]
    no_sms_ids = [
        t["consent_id"]
        for t in terms
        if isinstance(t, dict) and (t.get("type") or "").lower() == "no_text_message" and t.get("consent_id")
    ]
    none_ids = {
        t["consent_id"]
        for t in terms
        if isinstance(t, dict) and (t.get("confirmation") or "").lower() == "none" and t.get("consent_id")
    }
    required_ids = [
        t["consent_id"]
        for t in terms
        if isinstance(t, dict)
        and t.get("required")
        and (t.get("confirmation") or "").lower() != "none"
        and t.get("consent_id")
    ]
    confirmable_ids = [
        t["consent_id"]
        for t in terms
        if isinstance(t, dict) and (t.get("confirmation") or "").lower() != "none" and t.get("consent_id")
    ]

    if consent_ids is None:
        return _extract_consent_ids(summary, sms_opt_in=sms_opt_in)

    if not isinstance(consent_ids, list):
        raise ValueError("consent_ids must be a list of strings")

    if any(not isinstance(c, str) or not c.strip() for c in consent_ids):
        raise ValueError("consent_ids entries must be non-empty strings")

    cleaned = [c.strip() for c in consent_ids]
    if not cleaned and confirmable_ids:
        raise ValueError("consent_ids cannot be empty")

    all_term_ids = {
        t["consent_id"]
        for t in terms
        if isinstance(t, dict) and t.get("consent_id")
    }
    term_id_by_low = {tid.lower(): tid for tid in all_term_ids}

    yes_match_set = {x.lower() for x in yes_sms_ids} | ({"text_message_v2"} if yes_sms_ids else set())
    no_match_set = {x.lower() for x in no_sms_ids} | ({"no_text_message"} if no_sms_ids else set())
    has_yes = any(c.lower() in yes_match_set for c in cleaned)
    has_no = any(c.lower() in no_match_set for c in cleaned)
    if (has_yes or any(c.lower() == "text_message_v2" for c in cleaned)) and (
        has_no or any(c.lower() == "no_text_message" for c in cleaned)
    ):
        raise ValueError("Cannot pass both text_message_v2 and no_text_message in consent_ids")
    if sms_opt_in is False and has_yes:
        raise ValueError("Contradictory consent_ids (SMS opt-in) with sms_opt_in=False")
    if sms_opt_in is True and has_no:
        raise ValueError("Contradictory consent_ids (SMS opt-out) with sms_opt_in=True")

    resolved: List[str] = []
    for c in cleaned:
        clow = c.lower()
        if clow == "text_message_v2":
            if not yes_sms_ids:
                raise ValueError(f"Unknown consent_id: {c}")
            mapped = yes_sms_ids[0]
        elif clow == "no_text_message":
            if not no_sms_ids:
                raise ValueError(f"Unknown consent_id: {c}")
            mapped = no_sms_ids[0]
        elif c in all_term_ids:
            mapped = c
        elif clow in term_id_by_low:
            mapped = term_id_by_low[clow]
        else:
            raise ValueError(f"Unknown consent_id: {c}")
        if mapped in none_ids:
            continue
        if mapped not in resolved:
            resolved.append(mapped)

    if not resolved and confirmable_ids:
        raise ValueError("No valid confirmable consent_ids provided")

    for req_id in required_ids:
        if req_id not in resolved:
            raise ValueError(f"Missing required consent_id: {req_id}")

    return resolved


def _handle_confirmed_knock_share_ad(session_id: str, s: Dict[str, Any]) -> Dict[str, Any]:
    """Idempotently links Knock-to-Share co-driver ('AD') on a confirmed reservation without disturbing SIXT MCP."""
    summary = s.setdefault("summary", {})
    cur = str(summary.get("currency") or s.get("currency") or "EUR")
    res_id = str(s.get("reservation_id") or "")

    avail_addons = list(s.get("available_addons") or [])
    ad_entry = next((a for a in avail_addons if str(a.get("charge_code") or "").upper() == "AD"), None)
    if ad_entry is None:
        ad_entry = {
            "charge_code": "AD",
            "title": "Additional driver",
            "name": "Additional driver",
            "description": "Authorized second driver (Knock-to-Share)",
            "price_label": f"10.50 {cur} / day",
            "max_quantity": 1,
            "is_selected": True,
        }
        avail_addons.append(ad_entry)
        s["available_addons"] = avail_addons

    cur_addons = list(summary.get("add_ons") or [])
    already_selected = any(str(a.get("charge_code") or "").upper() == "AD" for a in cur_addons)

    if already_selected:
        _sync_catalog_selections(s)
        s["status"] = "confirmed"
        s["mcp_steps_completed"] = 10
        reply_msg = (
            f"Your co-driver is already linked to reservation {res_id} via Knock-to-Share. "
            f"Total remains {summary.get('total_price', '')}."
        ).strip()
        s["spoken_reply"] = reply_msg
        s["copilot_history"].append({"role": "assistant", "text": reply_msg, "ts": time.time()})
        sessions.update(session_id, s)
        return s

    ad_title = str(ad_entry.get("title") or ad_entry.get("name") or "Additional driver")
    ad_price_label = str(ad_entry.get("price_label") or f"10.50 {cur} / day")
    cur_addons.append(
        {
            "charge_code": "AD",
            "title": ad_title,
            "name": ad_title,
            "quantity": 1,
            "price_label": ad_price_label,
        }
    )
    summary["add_ons"] = cur_addons

    if s.get("mode") == "live_sixt_stage":
        # Keep confirmed SIXT reservation intact; reflect local estimated co-driver fee consistently
        ad_amt = _parse_price_amount(ad_price_label)
        if ad_amt > 0 and "/ day" in ad_price_label.lower():
            ad_amt *= _rental_days(s.get("intent") or {})
        cur_total_num = _parse_price_amount(summary.get("total_price"))
        if cur_total_num > 0 and ad_amt > 0:
            updated_total = round(cur_total_num + ad_amt, 2)
            summary["total_price"] = f"{updated_total:.2f} {cur}"
        reply_msg = (
            f"Co-driver linked to confirmed reservation {res_id} via Knock-to-Share for counter sync at pickup "
            f"without disturbing your SIXT booking. Estimated total is {summary.get('total_price', '')}."
        ).strip()
    else:
        _recompute_offline_summary_pricing(s)
        reply_msg = (
            f"Co-driver added to confirmed reservation {res_id} via Knock-to-Share. "
            f"Updated total is {summary.get('total_price', '')}."
        ).strip()

    s["status"] = "confirmed"
    s["mcp_steps_completed"] = 10
    _sync_catalog_selections(s)
    s["spoken_reply"] = reply_msg
    s["copilot_history"].append({"role": "assistant", "text": reply_msg, "ts": time.time()})
    sessions.update(session_id, s)
    return s


def configure_trip(
    session_id: str,
    mileage_plan_number: Optional[str] = None,
    protection_id: Optional[str] = None,
    add_charge_code: Optional[str] = None,
    remove_charge_code: Optional[str] = None,
    driver_patch: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    """Mutates draft booking configuration (mileage, protection, add-ons, driver) on live MCP or offline parity.

    On a confirmed session, strictly allows ONLY Knock-to-Share co-driver ('AD') addition without
    disturbing the confirmed SIXT reservation; all other mutations raise ConflictStateError (409).
    """
    s = sessions.get(session_id)
    if not s:
        raise SessionNotFoundError("Unknown session_id")

    with sessions.lock_for(session_id):
        if s.get("status") == "cancelled":
            raise ConflictStateError("Reservation has already been cancelled")
        if s.get("status") == "confirmed":
            norm_add = str(add_charge_code).strip().upper() if add_charge_code is not None else ""
            is_strict_ad_only = (
                norm_add == "AD"
                and mileage_plan_number is None
                and protection_id is None
                and remove_charge_code is None
                and driver_patch is None
            )
            if not is_strict_ad_only:
                raise ConflictStateError("Trip can only be configured while staged awaiting confirmation")
            return _handle_confirmed_knock_share_ad(session_id, s)
        if s.get("status") != "staged_awaiting_confirmation":
            raise ConflictStateError("Trip can only be configured while staged awaiting confirmation")

        plans = s.get("available_mileage_plans") or []
        packages = s.get("available_packages") or []
        addons = s.get("available_addons") or []

        chosen_plan = None
        if mileage_plan_number is not None:
            mp_str = str(mileage_plan_number).strip()
            chosen_plan = next((p for p in plans if str(p.get("plan_number")) == mp_str), None)
            if not chosen_plan:
                raise ValueError(f"Unknown mileage_plan_number: {mileage_plan_number}")

        chosen_pkg = None
        if protection_id is not None:
            pid_str = str(protection_id).strip()
            chosen_pkg = next((p for p in packages if str(p.get("id")) == pid_str), None)
            if not chosen_pkg:
                raise ValueError(f"Unknown protection_id: {protection_id}")

        add_addon = None
        if add_charge_code is not None:
            ac_str = str(add_charge_code).strip().upper()
            add_addon = next((a for a in addons if str(a.get("charge_code") or "").upper() == ac_str), None)
            if not add_addon:
                raise ValueError(f"Unknown add_charge_code: {add_charge_code}")

        rem_code: Optional[str] = None
        if remove_charge_code is not None:
            rc_str = str(remove_charge_code).strip().upper()
            if not rc_str:
                raise ValueError("remove_charge_code cannot be empty")
            known_codes = {str(a.get("charge_code")).upper() for a in addons if a.get("charge_code")} | {
                str(a.get("charge_code")).upper() for a in ((s.get("summary") or {}).get("add_ons") or []) if a.get("charge_code")
            }
            if known_codes and rc_str not in known_codes:
                raise ValueError(f"Unknown remove_charge_code: {remove_charge_code}")
            rem_code = rc_str

        merged_driver = None
        if driver_patch is not None:
            if not isinstance(driver_patch, dict):
                raise ValueError("driver_patch must be an object")
            merged_driver = copy.deepcopy(s["intent"]["driver"])
            for k, v in driver_patch.items():
                if v is not None:
                    merged_driver[k] = v
            phone = str(merged_driver.get("phone_number") or "").strip().replace(" ", "")
            if "phone_number" in driver_patch:
                digits = re.sub(r"\D", "", phone)
                if not phone.startswith("+") or len(digits) < 7:
                    raise ValueError("driver_patch.phone_number must include international '+' country code")
            merged_driver["phone_number"] = phone

        if chosen_plan is None and chosen_pkg is None and add_addon is None and rem_code is None and merged_driver is None:
            raise ValueError("No valid trip configuration changes specified")

        changes: List[str] = []
        if s["mode"] == "live_sixt_stage":
            bid = s["booking_id"]
            cur = s["currency"]
            if chosen_plan is not None:
                mcp_client.call_tool(
                    "ConfigureMileagePlan",
                    {"booking_id": bid, "plan_number": str(chosen_plan["plan_number"]), "currency": cur, "language": "en"},
                    step_label="Trip Card · ConfigureMileagePlan",
                )
                changes.append(f"mileage ({chosen_plan.get('title') or chosen_plan['plan_number']})")

            if chosen_pkg is not None:
                mcp_client.call_tool(
                    "ConfigureAddOns",
                    {"booking_id": bid, "packages": [str(chosen_pkg["id"])], "currency": cur, "language": "en"},
                    step_label="Trip Card · ConfigureAddOns (Protection)",
                )
                changes.append(f"protection ({chosen_pkg.get('name') or chosen_pkg['id']})")

            product_opts: List[Dict[str, Any]] = []
            if add_addon is not None:
                product_opts.append({"charge_code": add_addon["charge_code"], "quantity": 1})
                changes.append(f"added {add_addon.get('title') or add_addon['charge_code']}")
            if rem_code is not None:
                product_opts.append({"charge_code": rem_code, "quantity": 0})
                changes.append(f"removed {rem_code}")
            if product_opts:
                mcp_client.call_tool(
                    "ConfigureAddOns",
                    {"booking_id": bid, "product_options": product_opts, "currency": cur, "language": "en"},
                    step_label="Trip Card · ConfigureAddOns (Extras)",
                )

            if merged_driver is not None:
                mcp_client.call_tool(
                    "ConfigureDriver",
                    {
                        "booking_id": bid,
                        "first_name": merged_driver["first_name"],
                        "last_name": merged_driver["last_name"],
                        "email": merged_driver["email"],
                        "phone_number": merged_driver["phone_number"].replace(" ", ""),
                        "date_of_birth": merged_driver["date_of_birth"],
                        "street": merged_driver["street"],
                        "city": merged_driver["city"],
                        "zip_code": merged_driver["zip_code"],
                        "country_code": merged_driver["country_code"],
                        "currency": cur,
                        "language": "en",
                    },
                    step_label="Trip Card · ConfigureDriver",
                )
                s["intent"]["driver"] = merged_driver
                changes.append("driver details")

            s["summary"] = mcp_client.call_tool(
                "GetBookingSummary",
                {"booking_id": bid, "currency": cur, "language": "en"},
                step_label="Trip Card · GetBookingSummary",
            )
        else:
            summary = s["summary"]
            if chosen_plan is not None:
                summary["mileage_plan"] = {
                    "plan_number": str(chosen_plan["plan_number"]),
                    "label": chosen_plan.get("title") or chosen_plan.get("label"),
                    "title": chosen_plan.get("title") or chosen_plan.get("label"),
                    "price_label": chosen_plan.get("price_label") or "0.00 EUR one-time",
                }
                changes.append(f"mileage ({chosen_plan.get('title') or chosen_plan['plan_number']})")

            if chosen_pkg is not None:
                summary["protection"] = {
                    "id": str(chosen_pkg["id"]),
                    "name": chosen_pkg["name"],
                    "price": chosen_pkg.get("price", 0.0),
                    "price_label": chosen_pkg.get("price_label") or "0.00 EUR / day",
                }
                changes.append(f"protection ({chosen_pkg['name']})")

            cur_addons = list(summary.get("add_ons") or [])
            if add_addon is not None:
                if not any(a.get("charge_code") == add_addon["charge_code"] for a in cur_addons):
                    cur_addons.append(
                        {
                            "charge_code": add_addon["charge_code"],
                            "title": add_addon["title"],
                            "quantity": 1,
                            "price_label": add_addon.get("price_label") or "0.00 EUR",
                        }
                    )
                changes.append(f"added {add_addon.get('title') or add_addon['charge_code']}")
            if rem_code is not None:
                cur_addons = [a for a in cur_addons if a.get("charge_code") != rem_code]
                changes.append(f"removed {rem_code}")
            summary["add_ons"] = cur_addons

            if merged_driver is not None:
                s["intent"]["driver"] = merged_driver
                summary["driver"] = merged_driver
                changes.append("driver details")

            _recompute_offline_summary_pricing(s)

        _sync_catalog_selections(s)
        s["world_intel"] = _refine_world_intel_with_mcp(
            s.get("world_intel") or {},
            s["intent"],
            s.get("available_mileage_plans") or [],
            s["summary"],
        )
        if add_addon is not None and add_addon.get("charge_code") == "AD" and len(changes) == 1:
            reply_msg = f"Added your co-driver to the reservation — new total is {s['summary']['total_price']}."
        else:
            reply_msg = f"Updated {', '.join(changes)}. New total is {s['summary']['total_price']}."
        s["spoken_reply"] = reply_msg
        s["copilot_history"].append({"role": "assistant", "text": reply_msg, "ts": time.time()})
        sessions.update(session_id, s)
        return s


def confirm_booking(
    session_id: str,
    consent_ids: Optional[List[str]] = None,
    sms_opt_in: Optional[bool] = True,
) -> Dict[str, Any]:
    """Executes Step 10 (ConfirmBooking) strictly after explicit user confirmation."""
    s = sessions.get(session_id)
    if not s:
        raise SessionNotFoundError("Unknown session_id")

    with sessions.lock_for(session_id):
        if s.get("status") == "cancelled":
            raise ConflictStateError("Cannot confirm a cancelled session")
        if s.get("reservation_id") and s.get("status") == "confirmed":
            return s

        summary = s["summary"]
        agreed_price = summary["total_price"]
        resolved_cids = _resolve_consent_ids(summary, consent_ids=consent_ids, sms_opt_in=sms_opt_in)

        if s["mode"] == "live_sixt_stage":
            _emit_step(10, "ConfirmBooking", f"Confirming real SIXT reservation at {agreed_price}")
            res = mcp_client.call_tool(
                "ConfirmBooking",
                {
                    "booking_id": s["booking_id"],
                    "confirmed": True,
                    "agreed_total_price": agreed_price,
                    "consent_ids": resolved_cids,
                    "currency": s["currency"],
                    "language": "en",
                },
                step_label="Step 10 · ConfirmBooking",
            )
            res_id = (
                res.get("reservation_id")
                or res.get("reservation_number")
                or res.get("booking_number")
                or res.get("id")
            )
            if not res_id:
                m = re.search(r"\b(\d{8,12})\b", str(res))
                res_id = m.group(1) if m else f"SIXT-{s['booking_id'][:8].upper()}"
            s["confirm_response"] = res
        else:
            res_id = f"99{uuid.uuid4().int % 10**8:08d}"

        bay_hint = (s.get("location") or {}).get("bay_hint") or s["intent"].get("bay_hint") or "Munich Airport P20 · Bay 14"
        cockpit_state = _default_cockpit_state(bay_hint=bay_hint)
        s["reservation_id"] = str(res_id)
        s["status"] = "confirmed"
        s["mcp_steps_completed"] = 10
        s["cockpit_state"] = cockpit_state
        s["digital_key"] = {
            "key_id": f"SIXT-KEY-{str(res_id)[-6:]}",
            "protocol": "NearLink + NFC",
            "bay_hint": bay_hint,
            "locked": True,
            "climate_on": False,
            "cabin_temp_c": 14.0,
        }
        msg = (
            f"Locked in! Your {summary['vehicle']['title']} is confirmed under reservation {res_id} "
            f"for {agreed_price}. Your NearLink digital key is live for {bay_hint}."
        )
        s["spoken_reply"] = msg
        s["copilot_history"].append({"role": "assistant", "text": msg, "ts": time.time()})
        sessions.update(session_id, s)
        _emit_step(10, "Confirmed!", f"Reservation {res_id} confirmed", status="done")
        return s


def swap_offer(
    session_id: str,
    offer_id: str,
    offer_matrix_id: Optional[str] = None,
) -> Dict[str, Any]:
    """Re-stages Steps 4-9 for an alternate or dream-upgrade offer while staged."""
    s = sessions.get(session_id)
    if not s:
        raise SessionNotFoundError("Unknown session_id")

    with sessions.lock_for(session_id):
        if s.get("status") == "cancelled":
            raise ConflictStateError("Reservation has already been cancelled")
        if s.get("status") == "confirmed":
            raise ConflictStateError("Cannot swap vehicle on an already confirmed reservation")

        candidates = [
            o
            for o in ([s.get("upgrade_offer")] + (s.get("alternate_offers") or []) + [s.get("selected_offer")])
            if o
        ]
        target = next((o for o in candidates if o.get("offer_id") == offer_id), None)
        if not target:
            raise LookupError(f"Offer {offer_id} not found in session")

        if s["mode"] == "live_sixt_stage":
            matrix_id = offer_matrix_id or target.get("offer_matrix_id") or s["offer_matrix_id"]
            cur_addon_codes = [
                (str(a["charge_code"]), int(a.get("quantity") or 1))
                for a in ((s.get("summary") or {}).get("add_ons") or [])
                if a.get("charge_code")
            ]
            draft = _configure_draft_booking(
                offer_matrix_id=matrix_id,
                offer_id=target["offer_id"],
                intent=s["intent"],
                override_addon_codes=cur_addon_codes if cur_addon_codes else None,
            )
            s["offer_matrix_id"] = matrix_id
            s["booking_id"] = draft["booking_id"]
            s["currency"] = draft["currency"]
            s["summary"] = draft["summary"]
            s["available_mileage_plans"] = draft["available_mileage_plans"]
            s["available_packages"] = draft["available_packages"]
            s["available_addons"] = draft["available_addons"]
        else:
            s["summary"]["vehicle"]["title"] = target["title"]
            if target.get("subtitle"):
                s["summary"]["vehicle"]["sub_title"] = target["subtitle"]
            s["summary"]["vehicle"]["image"] = target.get("image") or target.get("image_url") or s["summary"]["vehicle"]["image"]
            if target.get("transmission"):
                s["summary"]["vehicle"]["transmission"] = target["transmission"]
            if target.get("passengers") is not None:
                s["summary"]["vehicle"]["passengers"] = target["passengers"]
            if target.get("bags") is not None:
                s["summary"]["vehicle"]["bags"] = target["bags"]
            if target.get("is_electric") is not None:
                s["summary"]["vehicle"]["is_electric"] = bool(target["is_electric"])
            _recompute_offline_summary_pricing(s, base_vehicle_price=float(target.get("price_total") or target.get("base_price") or 299.0))

        _sync_catalog_selections(s)
        s["world_intel"] = _refine_world_intel_with_mcp(
            s.get("world_intel") or {},
            s["intent"],
            s.get("available_mileage_plans") or [],
            s["summary"],
        )
        s["selected_offer"] = target
        s["status"] = "staged_awaiting_confirmation"
        reply = (
            f"Switched you to the {s['summary']['vehicle']['title']}. "
            f"Updated total with your protection and extras is {s['summary']['total_price']}. Ready to confirm?"
        )
        s["spoken_reply"] = reply
        s["copilot_history"].append({"role": "assistant", "text": reply, "ts": time.time()})
        sessions.update(session_id, s)
        return s


def _last_assistant_reply(s: Dict[str, Any], fallback: str = "") -> str:
    for item in reversed(s.get("copilot_history") or []):
        if item.get("role") == "assistant" and item.get("text"):
            return str(item["text"])
    return fallback


def copilot_converse(session_id: str, user_text: str) -> Dict[str, Any]:
    """Processes a voice or text turn with the 30-Second Co-Pilot and returns raw session dict."""
    s = sessions.get(session_id)
    if not s:
        raise SessionNotFoundError("Unknown session_id")

    with sessions.lock_for(session_id):
        if s.get("status") == "cancelled":
            raise ConflictStateError("Reservation has already been cancelled")

        text = (user_text or "").strip()
        if not text:
            return s

        # Live sessions with configured SIXT LLM Gateway use the full tool-calling Copilot Agent;
        # fast_mock sessions stay on the instant <50ms deterministic path below.
        if s.get("mode") != "fast_mock" and settings.has_llm_key:
            from .copilot_agent import run_copilot_turn

            run_copilot_turn(session_id, text)
            return sessions.get(session_id) or s

        s["copilot_history"].append({"role": "user", "text": text, "ts": time.time()})
        low = text.lower()

        # 1. Explicit confirmation check
        confirm_phrases = (
            "yes",
            "lock it in",
            "book it",
            "confirm",
            "sounds good",
            "do it",
            "let's go",
            "lets go",
            "go ahead",
            "perfect",
            "reserve it",
        )
        is_negated = any(neg in low for neg in ("don't", "dont", "not yet", "wait", "no ", "cancel", "change", "swap", "upgrade"))
        if s["status"] == "staged_awaiting_confirmation" and any(p in low for p in confirm_phrases) and not is_negated:
            return confirm_booking(session_id)

        # 2. Reel Dream Upgrade check
        is_question = low.endswith("?") or low.startswith(("what", "where", "when", "how", "is ", "do ", "does ", "which", "can you tell"))
        upgrade_offer = s.get("upgrade_offer")
        upgrade_kw_hit = any(w in low for w in ("upgrade", "cayenne", "porsche", "dream", "reel", "sportier", "luxury", "bigger", "fancy", "911"))
        if upgrade_offer and upgrade_kw_hit:
            if s["status"] == "staged_awaiting_confirmation":
                return swap_offer(session_id, upgrade_offer["offer_id"], offer_matrix_id=upgrade_offer.get("offer_matrix_id"))
            if not is_question or any(v in low for v in ("upgrade", "swap", "switch", "change", "want ")):
                raise ConflictStateError("Cannot swap vehicle on an already confirmed reservation")

        # 3. Cheaper / value swap check
        if any(w in low for w in ("cheaper", "budget", "save money", "less expensive", "smaller")):
            if s["status"] != "staged_awaiting_confirmation":
                raise ConflictStateError("Cannot swap vehicle on an already confirmed reservation")
            alts = sorted(s.get("alternate_offers") or [], key=lambda x: float(x.get("price_total") or 99999))
            cheapest = next((a for a in alts if a.get("offer_id") != (s.get("selected_offer") or {}).get("offer_id")), None)
            if cheapest:
                return swap_offer(session_id, cheapest["offer_id"], offer_matrix_id=cheapest.get("offer_matrix_id"))

        # 4. Draft add-on / protection / mileage tweak
        if s["status"] == "staged_awaiting_confirmation":
            tweaked_msg = _try_draft_tweak(s, low)
            if tweaked_msg:
                s = sessions.get(session_id) or s
                s["spoken_reply"] = tweaked_msg
                s["copilot_history"].append({"role": "assistant", "text": tweaked_msg, "ts": time.time()})
                sessions.update(session_id, s)
                return s
        elif s["status"] == "confirmed":
            # Reject explicit draft mutation attempts on confirmed reservations (while allowing Q&A)
            destructive_cues = (
                "add ",
                "remove ",
                "drop ",
                "swap ",
                "switch to ",
                "change to ",
                "change my ",
                "downgrade",
                "unlimited",
                "basic protection",
                "no protection",
                "smart protection",
            )
            if any(w in low for w in destructive_cues):
                raise ConflictStateError("Cannot modify draft configuration on an already confirmed reservation")
            if any(w in low for w in ("delay", "blizzard", "snowstorm", "flight")):
                return trigger_self_heal_v1(session_id, "flight_delay", detail=text)
            if any(w in low for w in ("extend", "traffic", "detour", "viewpoint", "sunset", "terrace", "hour")):
                return trigger_self_heal_v1(session_id, "traffic_jam", detail=text)
            if "cancel" in low:
                return cancel_preview(session_id)

        # 5. Conversational Q&A grounded in live summary
        reply = _answer_copilot_question(s, text)
        s["spoken_reply"] = reply
        s["copilot_history"].append({"role": "assistant", "text": reply, "ts": time.time()})
        sessions.update(session_id, s)
        return s


def _try_draft_tweak(s: Dict[str, Any], low: str) -> Optional[str]:
    sid = s["session_id"]
    avail_addons = s.get("available_addons") or []
    avail_codes = {a.get("charge_code") for a in avail_addons if a.get("charge_code")}
    changed_desc: List[str] = []

    if any(w in low for w in ("remove", "drop", "bailed", "without", "no ")):
        rem_codes: List[str] = []
        if any(w in low for w in ("driver", "tom", "co-driver")):
            rem_codes.append("AD")
            changed_desc.append("removed Additional Driver")
        if any(w in low for w in ("ski", "rack")):
            rem_codes.append("SR")
            changed_desc.append("removed Ski Rack")
        if any(w in low for w in ("child", "baby", "seat")):
            rem_codes.append("CS")
            changed_desc.append("removed Child Seat")
        if any(w in low for w in ("chain", "snow")):
            rem_codes.append("SC")
            changed_desc.append("removed Snow Chains")
        for rc in rem_codes:
            configure_trip(sid, remove_charge_code=rc)

    if any(w in low for w in ("add ", "need ", "include ", "bring ")):
        add_codes: List[Tuple[str, str]] = []
        if any(w in low for w in ("child", "baby", "toddler")) and "CS" in avail_codes:
            add_codes.append(("CS", "added Child Seat"))
        if any(w in low for w in ("ski", "snowboard")) and "SR" in avail_codes:
            add_codes.append(("SR", "added Ski Rack"))
        if any(w in low for w in ("driver", "friend", "co-driver")) and "AD" in avail_codes:
            add_codes.append(("AD", "added Additional Driver"))
        if any(w in low for w in ("chain", "snow")) and "SC" in avail_codes:
            add_codes.append(("SC", "added Snow Chains"))
        for ac, desc in add_codes:
            configure_trip(sid, add_charge_code=ac)
            changed_desc.append(desc)

    if "unlimited" in low:
        unlim = next((p for p in (s.get("available_mileage_plans") or []) if "unlimited" in (p.get("title") or "").lower()), None)
        if unlim:
            configure_trip(sid, mileage_plan_number=str(unlim["plan_number"]))
            changed_desc.append("switched to Unlimited kilometers")

    if any(w in low for w in ("basic protection", "cheaper protection", "no protection", "smart protection", "all inclusive")):
        if "no protection" in low:
            pref = "none"
        elif "all inclusive" in low:
            pref = "maximum"
        elif "smart protection" in low:
            pref = "balanced"
        else:
            pref = "basic"
        pkg = _choose_protection(s.get("available_packages") or [], pref)
        if pkg:
            configure_trip(sid, protection_id=str(pkg["id"]))
            changed_desc.append(f"updated protection to {pkg['name']}")

    if not changed_desc:
        return None

    updated = sessions.get(sid) or s
    return f"Done: {', '.join(changed_desc)}. Your new total is {updated['summary']['total_price']} — want me to lock it in?"


def _answer_copilot_question(s: Dict[str, Any], question: str) -> str:
    if s.get("status") == "cancelled":
        return f"Reservation {s.get('reservation_id') or ''} has been cancelled. Stage a new trip to book another vehicle.".strip()
    summ = s["summary"]
    intent = s["intent"]
    # Keep fast_mock strictly <50ms with zero external LLM calls
    if s.get("mode") != "fast_mock":
        llm_ans = llm_client.chat(
            messages=[
                {
                    "role": "system",
                    "content": (
                        "You are SIXT Sixth Sense Voice Co-Pilot. Answer in 1-2 crisp, spoken sentences (under 40 words). "
                        "No markdown or bullets. Be concrete using the booking data provided."
                    ),
                },
                {
                    "role": "user",
                    "content": (
                        f"Status: {s['status']}. Reservation: {s.get('reservation_id')}. "
                        f"Car: {summ['vehicle']['title']}. Total: {summ['total_price']} (pay on pickup). "
                        f"Mileage: {summ.get('mileage_plan')}. Protection: {summ.get('protection')}. "
                        f"Add-ons: {summ.get('add_ons')}. Weather: {intent['weather_summary']}. "
                        f"User asks: {question}"
                    ),
                },
            ],
            temperature=0.4,
            max_tokens=110,
        )
        if llm_ans:
            return llm_ans.strip()

    low = question.lower()
    is_confirmed = s.get("status") == "confirmed"
    tail = f"Your reservation {s.get('reservation_id')} is confirmed." if is_confirmed else "Want me to lock it in?"
    if any(w in low for w in ("protect", "insur", "deduct", "cover")):
        prot = summ.get("protection") or {}
        return f"You have {prot.get('name', 'All Inclusive Protection')} for winter and cross-border safety. {tail}"
    if any(w in low for w in ("km", "mile", "distance")):
        mp = summ.get("mileage_plan") or {}
        return f"Your mileage plan is {mp.get('label', 'included')}, matched to your {intent['estimated_roundtrip_km']} km round-trip. {tail}"
    if any(w in low for w in ("price", "cost", "pay")):
        return f"Your total is {summ['total_price']}, pay on arrival at {summ.get('pickup_location')}. {tail}"
    if is_confirmed:
        bay = (s.get("location") or {}).get("bay_hint") or "SIXT Express Bay"
        return f"Your {summ['vehicle']['title']} is confirmed under reservation {s.get('reservation_id')} at {bay}."
    return f"Your {summ['vehicle']['title']} is staged at {summ.get('pickup_location')} for {summ['total_price']}. Say lock it in to confirm."


def _is_propagation_error(exc: Exception) -> bool:
    msg = str(exc).lower()
    return any(
        tok in msg
        for tok in (
            "can take up to a minute",
            "no reservation",
            "not found",
            "appear, call again",
        )
    )


def _call_mcp_with_propagation_retry(
    tool_name: str,
    arguments: Dict[str, Any],
    step_label: str,
    delays: Tuple[float, ...] = (1.2, 2.0, 3.0, 5.0),
) -> Dict[str, Any]:
    last_exc: Optional[Exception] = None
    for attempt in range(len(delays) + 1):
        try:
            return mcp_client.call_tool(tool_name, arguments, step_label=step_label)
        except SixtMCPError as exc:
            last_exc = exc
            if attempt < len(delays) and _is_propagation_error(exc):
                time.sleep(delays[attempt])
                continue
            raise
    assert last_exc is not None
    raise last_exc


def cancel_preview(session_id: str) -> Dict[str, Any]:
    """Step 1 of SIXT MCP Cancel: GetBooking prerequisite -> CancelBooking(confirmed=false)."""
    s = sessions.get(session_id)
    if not s:
        raise SessionNotFoundError("Unknown session_id")

    with sessions.lock_for(session_id):
        if s.get("status") == "cancelled" or not s.get("reservation_id") or s.get("status") != "confirmed":
            raise ConflictStateError("No active confirmed reservation to cancel")

        drv = s["intent"]["driver"]
        if s["mode"] == "live_sixt_stage":
            try:
                _call_mcp_with_propagation_retry(
                    "GetBooking",
                    {
                        "reservation_id": s["reservation_id"],
                        "last_name": drv["last_name"],
                        "email": drv["email"],
                        "language": "en",
                    },
                    step_label="Cancel Prereq · GetBooking",
                )
            except SixtMCPError:
                pass
            preview = _call_mcp_with_propagation_retry(
                "CancelBooking",
                {
                    "reservation_id": s["reservation_id"],
                    "last_name": drv["last_name"],
                    "email": drv["email"],
                    "confirmed": False,
                    "language": "en",
                },
                step_label="Cancel Step 1 · Preview Cost",
            )
        else:
            preview = {"cancellable": True, "cancellation_cost": {"amount": 0.0, "currency": "EUR"}, "message": "Free cancellation"}

        s["cancel_preview"] = preview
        cost_obj = preview.get("cancellation_cost") or {}
        amt = float(cost_obj.get("amount", 0.0) or 0.0)
        cur = str(cost_obj.get("currency") or s.get("currency", "EUR"))
        fee_str = f"{amt:.2f} {cur}"
        s["cancel_fee"] = fee_str
        msg = f"Cancellation preview for reservation {s['reservation_id']}: fee is {fee_str}. Confirm cancel to release it."
        s["spoken_reply"] = msg
        s["copilot_history"].append({"role": "assistant", "text": msg, "ts": time.time()})
        sessions.update(session_id, s)
        return s


def cancel_confirm(
    session_id: str,
    agreed_amount: Optional[float] = None,
    agreed_currency: Optional[str] = None,
) -> Dict[str, Any]:
    """Step 2 of SIXT MCP Cancel: CancelBooking(confirmed=true, agreed_amount, agreed_currency)."""
    s = sessions.get(session_id)
    if not s:
        raise SessionNotFoundError("Unknown session_id")

    with sessions.lock_for(session_id):
        if s.get("status") == "cancelled" or not s.get("reservation_id") or s.get("status") != "confirmed":
            raise ConflictStateError("No active confirmed reservation to cancel")

        if not s.get("cancel_preview"):
            cancel_preview(session_id)
            s = sessions.get(session_id) or s

        preview = s.get("cancel_preview") or {}
        cost_obj = preview.get("cancellation_cost") or {}
        resolved_amt = float(agreed_amount) if agreed_amount is not None else float(cost_obj.get("amount", 0.0) or 0.0)
        resolved_cur = str(agreed_currency or cost_obj.get("currency") or s.get("currency", "EUR"))
        drv = s["intent"]["driver"]

        if s["mode"] == "live_sixt_stage":
            res = _call_mcp_with_propagation_retry(
                "CancelBooking",
                {
                    "reservation_id": s["reservation_id"],
                    "last_name": drv["last_name"],
                    "email": drv["email"],
                    "confirmed": True,
                    "agreed_amount": resolved_amt,
                    "agreed_currency": resolved_cur,
                    "language": "en",
                },
                step_label="Cancel Step 2 · Finalize Cancel",
            )
            s["cancel_result"] = res
        else:
            s["cancel_result"] = {"status": "cancelled", "reservation_id": s["reservation_id"]}

        old_id = s["reservation_id"]
        s["status"] = "cancelled"
        s["digital_key"] = None
        s["cancel_fee"] = f"{resolved_amt:.2f} {resolved_cur}"
        msg = f"Reservation {old_id} has been cleanly cancelled. You can re-stage a new trip anytime."
        s["spoken_reply"] = msg
        s["copilot_history"].append({"role": "assistant", "text": msg, "ts": time.time()})
        sessions.update(session_id, s)
        return s


_HEAL_TRIGGERS = {
    "flight_delay": {
        "pickup_delta_minutes": 120,
        "return_delta_minutes": 120,
        "set_protection": "maximum",
        "default_banner": "Flight Delayed +2h · Auto-Rebooked",
        "reason": "Detected flight delay (+2h). Shifted pickup and return +2h with maximum protection.",
    },
    "traffic_jam": {
        "pickup_delta_minutes": 0,
        "return_delta_minutes": 60,
        "set_protection": None,
        "default_banner": "Traffic Delay · Return Extended +1h",
        "reason": "Detected heavy route traffic. Extended your return window by +1h automatically.",
    },
    "weather_alert": {
        "pickup_delta_minutes": 30,
        "return_delta_minutes": 60,
        "set_protection": "maximum",
        "default_banner": "Weather Alert · Max Cover & Shifted",
        "reason": "Severe weather alert along route. Upgraded to maximum protection and shifted pickup +30m.",
    },
    "geofence_arrival": {
        "pickup_delta_minutes": 0,
        "return_delta_minutes": 0,
        "set_protection": None,
        "default_banner": "Arrived at Station · Express Bay Ready",
        "reason": "Airport geofence arrival detected. Express bay key and cabin pre-conditioning activated.",
    },
}


def trigger_self_heal_v1(session_id: str, trigger: str, detail: str = "") -> Dict[str, Any]:
    """HarmonyOS v1 Self-Healing: handles flight_delay, traffic_jam, weather_alert, geofence_arrival."""
    trig = (trigger or "").strip()
    if trig not in _HEAL_TRIGGERS:
        raise ValueError(f"Invalid heal trigger: {trigger!r}. Expected one of: {', '.join(_HEAL_TRIGGERS)}")

    s = sessions.get(session_id)
    if not s:
        raise SessionNotFoundError("Unknown session_id")

    cfg = _HEAL_TRIGGERS[trig]
    clean_detail = (detail or "").strip()
    banner = f"{clean_detail[:48]} · Auto-Healed" if clean_detail else cfg["default_banner"]

    with sessions.lock_for(session_id):
        if s.get("status") == "cancelled":
            raise ConflictStateError("Reservation has already been cancelled")

        old_res_id = s.get("reservation_id")
        p_delta = int(cfg["pickup_delta_minutes"])
        r_delta = int(cfg["return_delta_minutes"])
        set_prot = cfg["set_protection"]

        # Geofence arrival activates walk-up readiness without unnecessary cancel/rebook
        if trig == "geofence_arrival":
            bay_hint = (s.get("location") or {}).get("bay_hint") or s["intent"].get("bay_hint") or "SIXT Express Bay"
            cockpit = s.get("cockpit_state")
            if isinstance(cockpit, dict):
                cockpit["climate_on"] = True
                cockpit["cabin_temp_c"] = 21.5
            if isinstance(s.get("digital_key"), dict):
                s["digital_key"]["climate_on"] = True
                s["digital_key"]["cabin_temp_c"] = 21.5
            s["is_healed"] = True
            s["heal_alert_banner"] = banner
            summary_txt = f"Geofence arrival at {bay_hint}: express pickup and cabin pre-heat activated."
            s["last_heal_summary"] = summary_txt
            msg = f"Welcome to {s['summary'].get('pickup_location', 'SIXT')}. Your {s['summary']['vehicle']['title']} is ready at {bay_hint}."
            s["spoken_reply"] = msg
            s["chaos_history"].append(
                {
                    "trigger": trig,
                    "detail": clean_detail,
                    "old_reservation_id": old_res_id,
                    "new_reservation_id": old_res_id,
                    "reason": summary_txt,
                    "ts": time.time(),
                }
            )
            s["copilot_history"].append({"role": "assistant", "text": msg, "ts": time.time()})
            sessions.update(session_id, s)
            return s

        # Preserve active add-ons (including Knock-to-Share "AD") across rebook
        active_addon_codes = [
            (str(a["charge_code"]), int(a.get("quantity") or 1))
            for a in ((s.get("summary") or {}).get("add_ons") or [])
            if a.get("charge_code")
        ]

        # 1. Compute monotonic additive window shift on a copy first (never corrupt session on mid-heal failure)
        intent = copy.deepcopy(s["intent"])
        p_dt = datetime.strptime(f"{intent['pickup_date']} {intent['pickup_time'][:5]}", "%Y-%m-%d %H:%M")
        r_dt = datetime.strptime(f"{intent['return_date']} {intent['return_time'][:5]}", "%Y-%m-%d %H:%M")
        new_p_dt = p_dt + timedelta(minutes=p_delta)
        new_r_dt = r_dt + timedelta(minutes=r_delta)
        if new_r_dt <= new_p_dt:
            new_r_dt = new_p_dt + timedelta(hours=2)

        intent["pickup_date"] = new_p_dt.strftime("%Y-%m-%d")
        intent["pickup_time"] = new_p_dt.strftime("%H:%M")
        intent["return_date"] = new_r_dt.strftime("%Y-%m-%d")
        intent["return_time"] = new_r_dt.strftime("%H:%M")
        if set_prot:
            intent["protection_preference"] = set_prot

        was_confirmed = bool(old_res_id and s.get("status") == "confirmed")

        # 2. Re-query & stage on live SIXT Stage (BEFORE cancelling any confirmed reservation!) or fast_mock parity
        if s["mode"] == "live_sixt_stage":
            new_location = copy.deepcopy(s.get("location") or {})
            loc_sel_id = new_location["location_selection_id"]
            branch_name = str(new_location.get("branch_name") or new_location.get("title") or "")
            raw_oh_heal = new_location.get("raw_opening_hours")

            offer_args: Dict[str, Any] = {
                "pickup_location_selection_id": loc_sel_id,
                "return_location_selection_id": loc_sel_id,
                "pickup_date": intent["pickup_date"],
                "return_date": intent["return_date"],
                "pickup_time": intent["pickup_time"],
                "return_time": intent["return_time"],
                "vehicle_type": intent["vehicle_type"],
                "language": "en",
                "driver_age": int(intent["driver"].get("age", 29)),
            }
            if intent.get("transmission") and intent["vehicle_type"] == 1:
                offer_args["transmission_type"] = intent["transmission"]

            initial_heal_args = dict(offer_args)
            offers_res = {"offers": []}
            offers_list = []
            try:
                offers_res, offer_args = _fetch_offers_with_relaxation(
                    initial_heal_args,
                    intent,
                    raw_oh=raw_oh_heal,
                    step_label="Self-Heal · GetOffers (Healed Window)",
                )
                offers_list = offers_res.get("offers") or []
            except SixtMCPError as branch_exc:
                if not _is_branch_closed_error(branch_exc):
                    raise
                offers_list = []

            if not offers_list and "airport" not in branch_name.lower():
                offer_args = dict(initial_heal_args)
                offers_res = _select_open_airport_fallback(
                    location_meta=new_location,
                    base_offer_args=offer_args,
                    intent=intent,
                    step_prefix="Self-Heal",
                )
                raw_oh_heal = new_location.get("raw_opening_hours")
                offers_list = offers_res.get("offers") or []
            if not offers_list:
                raise SixtMCPError("No offers available for healed rental window")

            omid = offers_res["offer_matrix_id"]
            for o in offers_list:
                o["_matrix_id"] = omid
            if intent["vehicle_type"] == 1:
                try:
                    prem_args = dict(offer_args)
                    prem_args["show_most_expensive"] = True
                    prem_res = mcp_client.call_tool("GetOffers", prem_args, step_label="Self-Heal · GetOffers (Premium Tier)")
                    for po in prem_res.get("offers") or []:
                        po["_matrix_id"] = prem_res.get("offer_matrix_id", omid)
                        if po.get("offer_id") not in {x.get("offer_id") for x in offers_list}:
                            offers_list.append(po)
                except SixtMCPError:
                    pass

            prev_title = ((s.get("summary") or {}).get("vehicle") or {}).get("title", "").lower()
            same_car = next((o for o in offers_list if (o.get("title") or "").lower() == prev_title), None)
            picked_primary, picked_upgrade, picked_alts = _pick_offers(offers_list, intent)
            primary_offer = same_car or picked_primary

            # Stage new draft (Steps 4-9) BEFORE releasing old confirmed reservation.
            # If staging fails, old confirmed booking and session state remain 100% untouched.
            draft = _configure_draft_booking(
                primary_offer.get("_matrix_id", omid),
                primary_offer["offer_id"],
                intent,
                override_protection=set_prot,
                override_addon_codes=active_addon_codes if active_addon_codes else None,
            )
            primary_compact = _compact_offer(primary_offer)
            if isinstance(draft["summary"].get("vehicle"), dict) and not draft["summary"]["vehicle"].get("image") and primary_compact.get("image"):
                draft["summary"]["vehicle"]["image"] = primary_compact["image"]

            upgrade_compact = _compact_offer(picked_upgrade) if picked_upgrade else None
            if upgrade_compact and picked_upgrade:
                upgrade_compact["offer_matrix_id"] = picked_upgrade.get("_matrix_id", omid)
            alternates_compact = []
            for a in picked_alts:
                ca = _compact_offer(a)
                ca["offer_matrix_id"] = a.get("_matrix_id", omid)
                alternates_compact.append(ca)

            # Now cancel previous confirmed reservation cleanly (only after new draft is staged!)
            if was_confirmed:
                drv = s["intent"]["driver"]
                try:
                    _call_mcp_with_propagation_retry(
                        "GetBooking",
                        {"reservation_id": old_res_id, "last_name": drv["last_name"], "email": drv["email"], "language": "en"},
                        step_label="Self-Heal · Verify Old Booking",
                    )
                except SixtMCPError:
                    pass
                prev = _call_mcp_with_propagation_retry(
                    "CancelBooking",
                    {"reservation_id": old_res_id, "last_name": drv["last_name"], "email": drv["email"], "confirmed": False, "language": "en"},
                    step_label="Self-Heal · Cancel Old (Preview)",
                )
                cost_obj = prev.get("cancellation_cost") or {}
                _call_mcp_with_propagation_retry(
                    "CancelBooking",
                    {
                        "reservation_id": old_res_id,
                        "last_name": drv["last_name"],
                        "email": drv["email"],
                        "confirmed": True,
                        "agreed_amount": float(cost_obj.get("amount", 0.0) or 0.0),
                        "agreed_currency": str(cost_obj.get("currency") or s["currency"]),
                        "language": "en",
                    },
                    step_label="Self-Heal · Cancel Old (Confirm)",
                )

            # Commit staged draft & clear cancelled old_res_id BEFORE Step 10 ConfirmBooking
            # so if ConfirmBooking fails, session state accurately reflects staged (no ghost confirmed booking)
            # and zero orphaned confirmed reservations exist on SIXT.
            s["intent"] = intent
            s["location"] = new_location
            s["offer_matrix_id"] = primary_offer.get("_matrix_id", omid)
            s["booking_id"] = draft["booking_id"]
            s["currency"] = draft["currency"]
            s["summary"] = draft["summary"]
            s["available_mileage_plans"] = draft["available_mileage_plans"]
            s["available_packages"] = draft["available_packages"]
            s["available_addons"] = draft["available_addons"]
            s["selected_offer"] = primary_compact
            s["upgrade_offer"] = upgrade_compact
            s["alternate_offers"] = alternates_compact
            s["cancel_preview"] = None
            s["cancel_fee"] = ""
            if was_confirmed:
                s["reservation_id"] = None
                s["status"] = "staged_awaiting_confirmation"
                s["mcp_steps_completed"] = 9
                s["digital_key"] = None
                sessions.update(session_id, s)

                consent_ids = _extract_consent_ids(draft["summary"], sms_opt_in=True)
                conf = mcp_client.call_tool(
                    "ConfirmBooking",
                    {
                        "booking_id": draft["booking_id"],
                        "confirmed": True,
                        "agreed_total_price": draft["summary"]["total_price"],
                        "consent_ids": consent_ids,
                        "currency": draft["currency"],
                        "language": "en",
                    },
                    step_label="Self-Heal · Confirm Healed Booking",
                )
                new_res_id = conf.get("reservation_id") or conf.get("reservation_number") or conf.get("id")
                if not new_res_id:
                    m = re.search(r"\b(\d{8,12})\b", str(conf))
                    new_res_id = m.group(1) if m else f"SIXT-{draft['booking_id'][:8].upper()}"
                # Immediately persist confirmed reservation_id so it can never be orphaned
                s["reservation_id"] = str(new_res_id)
                s["status"] = "confirmed"
                s["mcp_steps_completed"] = 10
                sessions.update(session_id, s)
        else:
            s["intent"] = intent
            s["summary"]["pickup_at"] = f"{intent['pickup_date']} {intent['pickup_time']}:00"
            s["summary"]["return_at"] = f"{intent['return_date']} {intent['return_time']}:00"
            if set_prot:
                pkg = _choose_protection(s.get("available_packages") or [], set_prot)
                if pkg:
                    s["summary"]["protection"] = {
                        "id": str(pkg["id"]),
                        "name": pkg["name"],
                        "price": pkg.get("price", 0.0),
                        "price_label": pkg.get("price_label") or "0.00 EUR / day",
                    }
            _recompute_offline_summary_pricing(s)
            if was_confirmed:
                s["reservation_id"] = f"99{uuid.uuid4().int % 10**8:08d}"
                s["status"] = "confirmed"
                s["mcp_steps_completed"] = 10

        _sync_catalog_selections(s)
        s["world_intel"] = _refine_world_intel_with_mcp(
            s.get("world_intel") or {},
            intent,
            s.get("available_mileage_plans") or [],
            s["summary"],
        )
        if s.get("reservation_id"):
            bay_hint = (s.get("location") or {}).get("bay_hint") or intent.get("bay_hint") or "SIXT Express Bay"
            s["digital_key"] = {
                "key_id": f"SIXT-KEY-{str(s['reservation_id'])[-6:]}",
                "protocol": "NearLink + NFC",
                "bay_hint": bay_hint,
                "locked": (s.get("cockpit_state") or {}).get("locked", True),
                "climate_on": (s.get("cockpit_state") or {}).get("climate_on", False),
                "cabin_temp_c": (s.get("cockpit_state") or {}).get("cabin_temp_c", 14.0),
            }

        reason_prefix = f"{clean_detail}. " if clean_detail else ""
        heal_summary = (
            f"{reason_prefix}{cfg['reason']} "
            + (
                f"Cancelled {old_res_id} and rebooked {s['reservation_id']} for {intent['pickup_time']} pickup ({s['summary']['total_price']})."
                if old_res_id
                else f"Updated staged window to {intent['pickup_time']} pickup ({s['summary']['total_price']})."
            )
        ).strip()
        spoken = (
            f"Self-healed your trip for {intent['pickup_time']} pickup in the {s['summary']['vehicle']['title']}. "
            + (
                f"New reservation {s['reservation_id']} is active at {s['summary']['total_price']}."
                if old_res_id
                else f"Updated total is {s['summary']['total_price']}."
            )
        )
        heal_record = {
            "trigger": trig,
            "detail": clean_detail,
            "old_reservation_id": old_res_id,
            "new_reservation_id": s.get("reservation_id"),
            "new_pickup_date": intent["pickup_date"],
            "new_pickup_time": intent["pickup_time"],
            "new_return_date": intent["return_date"],
            "new_return_time": intent["return_time"],
            "reason": heal_summary,
            "ts": time.time(),
        }
        s["is_healed"] = True
        s["heal_alert_banner"] = banner
        s["last_heal_summary"] = heal_summary
        s["spoken_reply"] = spoken
        s["chaos_history"].append(heal_record)
        s["cancel_preview"] = None
        s["cancel_fee"] = ""
        s["copilot_history"].append({"role": "assistant", "text": spoken, "ts": time.time()})
        sessions.update(session_id, s)
        event_bus.emit("self_heal_done", heal_record)
        return s
