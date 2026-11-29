"""Strict HarmonyOS NEXT v1 TripState Serializer, Surface Projectors & Runtime Validators.

Converts any internal session dict (live SIXT Stage MCP or fast_mock) into an exact,
strict-ArkTS-compliant TripState payload matching contracts/api_contract.md verbatim:
- Exact 31 top-level keys, zero extra keys
- Non-nullable defaults everywhere except the 3 explicitly nullable fields:
  dream_upgrade, digital_key, scenic_poi
- Pre-computed HarmonyOS native surface payloads:
  calendar_writeback (@kit.CalendarKit), widget_card (@kit.FormKit),
  live_view (@kit.LiveViewKit), knock_share (@kit.ShareKit),
  continuation (UIAbility.onContinue), and TTS-clean spoken_reply (@kit.CoreSpeechKit)
- Pure Python 3.13 stdlib only (zero external dependencies)
"""

from __future__ import annotations

import math
import re
from datetime import date, datetime, timedelta, timezone
from typing import Any, Dict, Iterable, List, Optional, Sequence, Set, Tuple

try:
    from zoneinfo import ZoneInfo
except ImportError:  # pragma: no cover
    ZoneInfo = None  # type: ignore[assignment]


# ============================================================
# Exact ArkTS Contract Key Sets & Enum Constants
# ============================================================

TRIP_STATE_KEYS: Set[str] = {
    "session_id",
    "mode",
    "status",
    "spoken_reply",
    "reservation_id",
    "vehicle",
    "dream_upgrade",
    "alternatives",
    "total_price",
    "currency",
    "pickup_at",
    "return_at",
    "pickup_station",
    "mileage_plans",
    "protections",
    "addons",
    "why_car",
    "why_protection",
    "why_mileage",
    "world",
    "privacy",
    "digital_key",
    "scenic_poi",
    "calendar_writeback",
    "widget_card",
    "live_view",
    "knock_share",
    "continuation",
    "cancel_fee",
    "last_heal_summary",
    "mcp_steps_completed",
}

NULLABLE_TRIP_STATE_KEYS: Set[str] = {"dream_upgrade", "digital_key", "scenic_poi"}

VEHICLE_OFFER_KEYS: Set[str] = {
    "offer_id",
    "title",
    "subtitle",
    "image_url",
    "transmission",
    "passengers",
    "bags",
    "is_electric",
    "base_price",
    "currency",
}

CONFIG_OPTION_KEYS: Set[str] = {"id", "label", "price_label", "selected"}

WORLD_CONTEXT_KEYS: Set[str] = {
    "origin_name",
    "destination_name",
    "one_way_km",
    "roundtrip_km",
    "drive_minutes",
    "cross_border",
    "cross_border_country",
    "weather_label",
    "temp_min_c",
    "temp_max_c",
    "is_winter",
}

PRIVACY_SUMMARY_KEYS: Set[str] = {
    "raw_items_scanned",
    "clutter_discarded",
    "pii_leaked",
    "tokens_shared",
}

DIGITAL_KEY_KEYS: Set[str] = {
    "key_id",
    "protocol",
    "bay_hint",
    "locked",
    "climate_on",
    "cabin_temp_c",
}

SCENIC_POI_KEYS: Set[str] = {"name", "location", "detour_minutes", "pitch"}

CALENDAR_EVENT_KEYS: Set[str] = {"title", "location", "start_iso", "end_iso"}

WIDGET_CARD_KEYS: Set[str] = {
    "session_id",
    "badge",
    "car_title",
    "car_image_url",
    "total_price",
    "pickup_summary",
    "primary_cta",
    "upgrade_hint",
}

LIVE_VIEW_KEYS: Set[str] = {
    "active",
    "capsule_text",
    "title",
    "subtitle",
    "progress_percent",
    "alert_banner",
}

KNOCK_SHARE_KEYS: Set[str] = {
    "session_id",
    "action",
    "trip_title",
    "car_title",
    "split_estimate",
}

CONTINUATION_KEYS: Set[str] = {"session_id", "active_screen", "reservation_id"}

HEALTH_RESPONSE_KEYS: Set[str] = {"ok", "version", "mcp_live", "llm_live"}

API_ERROR_KEYS: Set[str] = {"error"}

CAR_SEARCH_RESPONSE_KEYS: Set[str] = {
    "mode",
    "offer_matrix_id",
    "pickup_station",
    "return_station",
    "pickup_at",
    "return_at",
    "total_offers",
    "page",
    "total_pages",
    "has_more",
    "offers",
}

VALID_MODES: Set[str] = {"live_sixt_stage", "fast_mock"}
VALID_STATUSES: Set[str] = {"staged", "confirmed", "cancelled"}
VALID_TRANSMISSIONS: Set[str] = {"Automatic", "Manual"}
VALID_WIDGET_BADGES: Set[str] = {"STAGED", "CONFIRMED", "SELF-HEALED", "CANCELLED"}
VALID_WIDGET_CTAS: Set[str] = {"Confirm", "Unlock Key", "Re-Stage"}
VALID_ACTIVE_SCREENS: Set[str] = {"vault", "copilot", "cockpit"}

_PICKUP_AT_RE = re.compile(r"^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$")
_MARKDOWN_LINK_RE = re.compile(r"\[([^\]]+)\]\([^)]+\)")
_BULLET_PREFIX_RE = re.compile(r"(?m)^\s*(?:[-*•]+|\d+[.)])\s+")
_SENTENCE_SPLIT_RE = re.compile(r"(?<=[.!?])\s+")
_PRICE_NUM_RE = re.compile(r"(-?\d+(?:\.\d+)?)")
_BAY_RE = re.compile(r"\b(Bay\s+[A-Za-z0-9-]+)\b", re.IGNORECASE)

_DEFAULT_TZ = timezone(timedelta(hours=1))


# ============================================================
# Low-Level Coercion & Formatting Helpers
# ============================================================


def _safe_str(val: Any, default: str = "") -> str:
    if val is None:
        return default
    if isinstance(val, str):
        return val.strip()
    return str(val).strip()


def _safe_int(val: Any, default: int = 0) -> int:
    if val is None or isinstance(val, bool):
        return default
    if isinstance(val, int):
        return val
    if isinstance(val, float):
        if not math.isfinite(val):
            return default
        return int(round(val))
    try:
        fval = float(str(val).strip())
        if not math.isfinite(fval):
            return default
        return int(round(fval))
    except (TypeError, ValueError):
        return default


def _safe_float(val: Any, default: float = 0.0, digits: Optional[int] = None) -> float:
    if val is None or isinstance(val, bool):
        res = float(default)
    elif isinstance(val, (int, float)):
        fval = float(val)
        res = fval if math.isfinite(fval) else float(default)
    else:
        m = _PRICE_NUM_RE.search(str(val).replace(",", ""))
        if m:
            try:
                fval = float(m.group(1))
                res = fval if math.isfinite(fval) else float(default)
            except ValueError:
                res = float(default)
        else:
            res = float(default)
    return round(res, digits) if digits is not None else res


def _safe_bool(val: Any, default: bool = False) -> bool:
    if val is None:
        return default
    if isinstance(val, bool):
        return val
    if isinstance(val, (int, float)):
        return bool(val)
    low = str(val).strip().lower()
    if low in ("true", "1", "yes", "on"):
        return True
    if low in ("false", "0", "no", "off", ""):
        return False
    return default


def _normalize_mode(raw_mode: Any) -> str:
    m = _safe_str(raw_mode).lower()
    if m == "live_sixt_stage":
        return "live_sixt_stage"
    if m in ("fast_mock", "offline_fallback", "mock", "sim"):
        return "fast_mock"
    return "fast_mock"


def _normalize_status(raw_status: Any) -> str:
    st = _safe_str(raw_status).lower()
    if st in ("staged", "staged_awaiting_confirmation", "draft"):
        return "staged"
    if st in ("confirmed", "booked", "active"):
        return "confirmed"
    if st in ("cancelled", "canceled"):
        return "cancelled"
    return "staged"


def _normalize_transmission(raw: Any) -> str:
    low = _safe_str(raw).lower()
    if "manual" in low:
        return "Manual"
    return "Automatic"


def _get_berlin_tz(dt: datetime) -> timezone:
    if ZoneInfo is not None:
        try:
            tz = ZoneInfo("Europe/Berlin")
            aware = dt.replace(tzinfo=tz)
            off = aware.utcoffset()
            if off is not None:
                return timezone(off)
        except Exception:
            pass
    return _DEFAULT_TZ


def _parse_datetime_parts(raw: Any, fallback_date: Optional[str] = None, fallback_time: str = "10:00") -> Optional[datetime]:
    """Parses ISO-8601, 'YYYY-MM-DD HH:MM[:SS]', or date+time strings into a datetime."""
    text = _safe_str(raw)
    if text:
        # Try ISO-8601 directly first (handles T, Z, +01:00, etc.)
        iso_cand = text[:-1] + "+00:00" if text.endswith("Z") else text
        try:
            return datetime.fromisoformat(iso_cand)
        except ValueError:
            pass
        for fmt in ("%Y-%m-%d %H:%M:%S", "%Y-%m-%d %H:%M", "%Y-%m-%dT%H:%M:%S", "%Y-%m-%dT%H:%M"):
            try:
                return datetime.strptime(text[:19], fmt)
            except ValueError:
                continue
        if len(text) >= 10:
            try:
                d = date.fromisoformat(text[:10])
                hhmm = fallback_time[:5] if len(fallback_time) >= 5 else "10:00"
                return datetime.strptime(f"{d.isoformat()} {hhmm}", "%Y-%m-%d %H:%M")
            except ValueError:
                pass

    if fallback_date:
        d_str = _safe_str(fallback_date)[:10]
        t_str = _safe_str(fallback_time, "10:00")[:5]
        if len(t_str) == 4 and ":" in t_str:
            t_str = "0" + t_str
        try:
            return datetime.strptime(f"{d_str} {t_str}", "%Y-%m-%d %H:%M")
        except ValueError:
            pass
    return None


def _resolve_trip_datetimes(session: Dict[str, Any]) -> Tuple[datetime, datetime]:
    summary = session.get("summary") or {}
    intent = session.get("intent") or {}
    cal = session.get("calendar_writeback") or {}

    default_p_date = (date.today() + timedelta(days=6)).isoformat()
    default_r_date = (date.today() + timedelta(days=9)).isoformat()

    p_dt = (
        _parse_datetime_parts(session.get("pickup_at"))
        or _parse_datetime_parts(summary.get("pickup_at"))
        or _parse_datetime_parts(None, intent.get("pickup_date"), _safe_str(intent.get("pickup_time"), "10:00"))
        or _parse_datetime_parts(cal.get("start_iso"))
        or datetime.strptime(f"{default_p_date} 10:00", "%Y-%m-%d %H:%M")
    )
    r_dt = (
        _parse_datetime_parts(session.get("return_at"))
        or _parse_datetime_parts(summary.get("return_at"))
        or _parse_datetime_parts(None, intent.get("return_date"), _safe_str(intent.get("return_time"), "18:00"))
        or _parse_datetime_parts(cal.get("end_iso"))
        or datetime.strptime(f"{default_r_date} 18:00", "%Y-%m-%d %H:%M")
    )
    return p_dt, r_dt


def _format_pickup_return(dt: datetime) -> str:
    return dt.strftime("%Y-%m-%d %H:%M")


def _format_iso_with_offset(dt: datetime) -> str:
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=_get_berlin_tz(dt))
    return dt.isoformat(timespec="seconds")


def _extract_pickup_station(session: Dict[str, Any]) -> str:
    summary = session.get("summary") or {}
    location = session.get("location") or {}
    intent = session.get("intent") or {}
    return (
        _safe_str(session.get("pickup_station"))
        or _safe_str(summary.get("pickup_location"))
        or _safe_str(location.get("title") or location.get("branch_name"))
        or _safe_str(intent.get("pickup_query"))
        or ""
    )


def _abbreviate_station(station: str, max_len: int = 16) -> str:
    s = _safe_str(station)
    if not s:
        return "SIXT"
    low = s.lower()
    if "munich airport" in low or "muc" in low:
        if "t2" in low or "terminal 2" in low:
            return "MUC T2"
        if "t1" in low or "terminal 1" in low:
            return "MUC T1"
        return "MUC Airport"
    if "munich central" in low or "hauptbahnhof" in low or "hbf" in low:
        return "Munich Hbf"
    if len(s) <= max_len:
        return s
    return s[: max_len - 1].rstrip() + "…"


def _extract_bay_short(bay_hint: str) -> str:
    m = _BAY_RE.search(_safe_str(bay_hint))
    if m:
        return m.group(1).strip()
    return ""


def _extract_last_heal_summary(session: Dict[str, Any]) -> str:
    explicit = _safe_str(session.get("last_heal_summary"))
    if explicit:
        return explicit
    history = session.get("chaos_history") or []
    if isinstance(history, list) and history:
        latest = history[-1]
        if isinstance(latest, dict):
            return _safe_str(latest.get("reason") or latest.get("label") or "")
    return ""


def _extract_cancel_fee(session: Dict[str, Any], currency: str) -> str:
    explicit = _safe_str(session.get("cancel_fee"))
    if explicit:
        return explicit
    preview = session.get("cancel_preview")
    if isinstance(preview, dict):
        cost = preview.get("cancellation_cost")
        if isinstance(cost, dict):
            amt = _safe_float(cost.get("amount"), 0.0, digits=2)
            cur = _safe_str(cost.get("currency")) or currency or "EUR"
            return f"{amt:.2f} {cur}"
        if cost is not None:
            amt = _safe_float(cost, 0.0, digits=2)
            cur = _safe_str(preview.get("currency")) or currency or "EUR"
            return f"{amt:.2f} {cur}"
    return ""


def _extract_total_price_and_currency(session: Dict[str, Any], vehicle: Dict[str, Any]) -> Tuple[str, str]:
    summary = session.get("summary") or {}
    pricing = session.get("pricing") or {}
    currency = (
        _safe_str(session.get("currency"))
        or _safe_str(summary.get("currency"))
        or _safe_str(pricing.get("currency"))
        or _safe_str(vehicle.get("currency"))
        or "EUR"
    )
    raw_total = (
        _safe_str(summary.get("total_price"))
        or _safe_str(session.get("total_price"))
        or _safe_str(pricing.get("total_formatted"))
    )
    if raw_total:
        # Ensure currency code is present if raw_total is bare numeric
        if not any(ch.isalpha() for ch in raw_total):
            num = _safe_float(raw_total, 0.0, digits=2)
            return f"{num:.2f} {currency}", currency
        return raw_total, currency

    base = _safe_float(vehicle.get("base_price"), 0.0, digits=2)
    return f"{base:.2f} {currency}", currency


def _extract_mcp_offer_image(offer: Dict[str, Any]) -> str:
    imgs = offer.get("vehicle_images_v2") or []
    if isinstance(imgs, list):
        for entry in imgs:
            if not isinstance(entry, dict):
                continue
            for img in entry.get("images") or []:
                if not isinstance(img, dict):
                    continue
                for key in ("large_url", "medium_url", "small_url"):
                    url = _safe_str(img.get(key))
                    if url:
                        return url
    return ""


def _extract_offer_price_and_currency(offer: Dict[str, Any], fallback_currency: str) -> Tuple[float, str]:
    cur = _safe_str(offer.get("currency")) or fallback_currency or "EUR"
    if offer.get("base_price") is not None:
        return _safe_float(offer.get("base_price"), 0.0, digits=2), cur

    pt = offer.get("price_total")
    if isinstance(pt, dict):
        disp = pt.get("display_amount") or pt
        val = disp.get("value") if disp.get("value") is not None else disp.get("amount")
        nested_cur = _safe_str(disp.get("currency_code") or disp.get("currency"))
        if nested_cur:
            cur = nested_cur
        return _safe_float(val, 0.0, digits=2), cur
    if pt is not None:
        return _safe_float(pt, 0.0, digits=2), cur

    if offer.get("price") is not None:
        return _safe_float(offer.get("price"), 0.0, digits=2), cur
    return 0.0, cur


# ============================================================
# Exported Pure Projection Helpers
# ============================================================


def sanitize_spoken_reply(text: str, max_words: int = 45) -> str:
    """Strips markdown/bullets/newlines and limits to 1-2 crisp spoken sentences <= max_words."""
    if not text:
        return ""
    cleaned = str(text)
    # Replace markdown links [label](url) -> label
    cleaned = _MARKDOWN_LINK_RE.sub(r"\1", cleaned)
    # Strip code fences and inline backticks
    cleaned = cleaned.replace("```", " ").replace("`", "")
    # Strip bullet / numbered list prefixes at line starts
    cleaned = _BULLET_PREFIX_RE.sub("", cleaned)
    # Strip markdown emphasis, heading hashes, blockquote markers
    cleaned = cleaned.replace("**", "").replace("__", "").replace("*", "")
    cleaned = cleaned.replace("#", "")
    cleaned = re.sub(r"(?m)^\s*>\s*", "", cleaned)
    # Collapse newlines and whitespace
    cleaned = re.sub(r"[\r\n]+", " ", cleaned)
    cleaned = re.sub(r"\s+", " ", cleaned).strip().strip('"').strip("'")
    cleaned = _BULLET_PREFIX_RE.sub("", cleaned).strip()
    if not cleaned:
        return ""

    limit = max(1, int(max_words))
    sentences = [s.strip() for s in _SENTENCE_SPLIT_RE.split(cleaned) if s.strip()]
    if not sentences:
        sentences = [cleaned]

    chosen_sentences: List[str] = []
    word_total = 0
    for sent in sentences[:2]:
        w_count = len(sent.split())
        if chosen_sentences and word_total + w_count > limit:
            break
        if not chosen_sentences and w_count > limit:
            words = sent.split()[:limit]
            truncated = " ".join(words).rstrip(",;:-—– ")
            if truncated and truncated[-1] not in ".!?":
                truncated += "."
            chosen_sentences.append(truncated)
            word_total = len(truncated.split())
            break
        chosen_sentences.append(sent)
        word_total += w_count

    result = " ".join(chosen_sentences).strip()
    # Final hard guard on word count
    words = result.split()
    if len(words) > limit:
        result = " ".join(words[:limit]).rstrip(",;:-—– ")
        if result and result[-1] not in ".!?":
            result += "."
    return result


def build_vehicle_offer(offer_dict: Optional[Dict[str, Any]], fallback_currency: str = "EUR") -> Dict[str, Any]:
    """Projects any internal/MCP/mock vehicle offer dict into an exact VehicleOffer."""
    d = offer_dict if isinstance(offer_dict, dict) else {}
    base_price, currency = _extract_offer_price_and_currency(d, fallback_currency)
    subtitle = (
        _safe_str(d.get("subtitle"))
        or _safe_str(d.get("sub_title"))
        or _safe_str(d.get("body_style"))
        or ""
    )
    image_url = (
        _safe_str(d.get("image_url"))
        or _safe_str(d.get("image"))
        or _extract_mcp_offer_image(d)
        or ""
    )
    transmission = _normalize_transmission(
        d.get("transmission") or d.get("transmission_display") or d.get("transmission_type")
    )
    passengers_raw = d.get("passengers") if d.get("passengers") is not None else d.get("passengers_count")
    bags_raw = d.get("bags") if d.get("bags") is not None else d.get("bags_count")

    return {
        "offer_id": _safe_str(d.get("offer_id")),
        "title": _safe_str(d.get("title")),
        "subtitle": subtitle,
        "image_url": image_url,
        "transmission": transmission,
        "passengers": max(0, _safe_int(passengers_raw, 0)),
        "bags": max(0, _safe_int(bags_raw, 0)),
        "is_electric": _safe_bool(d.get("is_electric"), False),
        "base_price": max(0.0, float(base_price)),
        "currency": currency or fallback_currency or "EUR",
    }


def build_config_options(
    available: Optional[Iterable[Dict[str, Any]]],
    selected_ids: Optional[Iterable[Any]],
    kind: str = "addon",
) -> List[Dict[str, Any]]:
    """Projects mileage plans, protection packages, or addons into strict ConfigOption[]."""
    if not available:
        return []

    kind_norm = _safe_str(kind, "addon").lower()
    sel_set: Optional[Set[str]] = None
    if selected_ids is not None:
        if kind_norm == "addon":
            sel_set = {str(x).strip().upper() for x in selected_ids if x is not None and str(x).strip()}
        else:
            sel_set = {str(x).strip() for x in selected_ids if x is not None and str(x).strip()}

    out: List[Dict[str, Any]] = []
    seen_ids: Set[str] = set()

    for item in available:
        if not isinstance(item, dict):
            continue
        if kind_norm == "addon" and _safe_bool(item.get("is_protection"), False):
            continue

        if kind_norm == "mileage":
            opt_id = _safe_str(item.get("id")) or _safe_str(item.get("plan_number"))
            label = _safe_str(item.get("label") or item.get("title") or item.get("name"))
            price_label = _safe_str(item.get("price_label"))
            if not price_label:
                price_val = item.get("price")
                cur = _safe_str(item.get("currency"), "EUR")
                price_label = f"{_safe_float(price_val, 0.0, digits=2):.2f} {cur}" if price_val is not None else "Included"
        elif kind_norm == "protection":
            opt_id = _safe_str(item.get("id")) or _safe_str(item.get("package_id"))
            label = _safe_str(item.get("label") or item.get("name") or item.get("title"))
            price_label = _safe_str(item.get("price_label"))
            if not price_label:
                price_val = _safe_float(item.get("price"), 0.0, digits=2)
                cur = _safe_str(item.get("currency"), "EUR")
                price_label = f"{price_val:.2f} {cur} / day"
        else:
            opt_id = _safe_str(item.get("id")) or _safe_str(item.get("charge_code"))
            label = _safe_str(item.get("label") or item.get("title") or item.get("name"))
            price_label = _safe_str(item.get("price_label"))
            if not price_label:
                price_val = _safe_float(item.get("price"), 0.0, digits=2)
                cur = _safe_str(item.get("currency"), "EUR")
                price_label = f"{price_val:.2f} {cur}"

        dedup_key = opt_id.upper() if kind_norm == "addon" else opt_id
        if not opt_id or dedup_key in seen_ids:
            continue
        seen_ids.add(dedup_key)

        if sel_set is not None:
            is_selected = dedup_key in sel_set
        else:
            is_selected = _safe_bool(
                item.get("selected") if item.get("selected") is not None else item.get("is_selected"),
                False,
            )

        out.append(
            {
                "id": opt_id,
                "label": label,
                "price_label": price_label,
                "selected": bool(is_selected),
            }
        )
    return out


def build_world_context(
    intent: Optional[Dict[str, Any]],
    world_intel: Optional[Dict[str, Any]],
) -> Dict[str, Any]:
    """Projects intent + live world intelligence into strict WorldContext."""
    it = intent if isinstance(intent, dict) else {}
    wi = world_intel if isinstance(world_intel, dict) else {}

    origin_geo = wi.get("origin_geo") or it.get("origin_geo") or {}
    dest_geo = wi.get("dest_geo") or it.get("dest_geo") or {}
    route = wi.get("route") or it.get("route_live") or {}
    weather = wi.get("weather") or it.get("weather_live") or {}

    origin_name = (
        _safe_str(wi.get("origin_name"))
        or _safe_str(it.get("pickup_query"))
        or _safe_str(origin_geo.get("display_name")).split(",")[0].strip()
        or ""
    )
    destination_name = (
        _safe_str(wi.get("destination_name"))
        or _safe_str(it.get("destination"))
        or _safe_str(dest_geo.get("display_name")).split(",")[0].strip()
        or ""
    )

    one_way_raw = (
        wi.get("one_way_km")
        if wi.get("one_way_km") is not None
        else (route.get("one_way_km") if route.get("one_way_km") is not None else it.get("one_way_km"))
    )
    roundtrip_raw = (
        wi.get("roundtrip_km")
        if wi.get("roundtrip_km") is not None
        else (route.get("roundtrip_km") if route.get("roundtrip_km") is not None else it.get("estimated_roundtrip_km"))
    )
    drive_min_raw = (
        wi.get("drive_minutes")
        if wi.get("drive_minutes") is not None
        else (route.get("one_way_minutes") if route.get("one_way_minutes") is not None else it.get("one_way_minutes"))
    )

    cross_border = _safe_bool(
        wi.get("cross_border") if wi.get("cross_border") is not None else it.get("cross_border"),
        False,
    )
    if cross_border:
        cross_border_country = (
            _safe_str(wi.get("cross_border_country"))
            or _safe_str(it.get("cross_border_country"))
            or _safe_str(dest_geo.get("country"))
            or ""
        )
    else:
        cross_border_country = ""

    temp_min_raw = wi.get("temp_min_c") if wi.get("temp_min_c") is not None else weather.get("temp_min_c")
    temp_max_raw = wi.get("temp_max_c") if wi.get("temp_max_c") is not None else weather.get("temp_max_c")
    temp_min_c = _safe_float(temp_min_raw, 0.0, digits=1)
    temp_max_c = _safe_float(temp_max_raw, 0.0, digits=1)

    is_winter = _safe_bool(
        wi.get("is_winter")
        if wi.get("is_winter") is not None
        else weather.get("is_winter_conditions"),
        False,
    )

    weather_label = _safe_str(wi.get("weather_label"))
    if not weather_label:
        cond = _safe_str(weather.get("condition"))
        if cond:
            rep_temp = temp_min_c if (is_winter or temp_min_c <= 2.0) else temp_max_c
            weather_label = f"{cond} · {rep_temp:.1f}°C"
        else:
            weather_label = _safe_str(it.get("weather_summary"))

    return {
        "origin_name": origin_name,
        "destination_name": destination_name,
        "one_way_km": max(0.0, float(_safe_float(one_way_raw, 0.0, digits=1))),
        "roundtrip_km": max(0, _safe_int(roundtrip_raw, 0)),
        "drive_minutes": max(0, _safe_int(drive_min_raw, 0)),
        "cross_border": bool(cross_border),
        "cross_border_country": cross_border_country,
        "weather_label": weather_label,
        "temp_min_c": float(temp_min_c),
        "temp_max_c": float(temp_max_c),
        "is_winter": bool(is_winter),
    }


def build_privacy_summary(
    privacy_firewall: Optional[Dict[str, Any]],
    intent: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    """Projects privacy firewall stats into strict PrivacySummary (pii_leaked always 0)."""
    pf = privacy_firewall if isinstance(privacy_firewall, dict) else {}
    it = intent if isinstance(intent, dict) else {}
    funnel = pf.get("funnel_stats") if isinstance(pf.get("funnel_stats"), dict) else {}

    raw_scanned = _safe_int(
        pf.get("raw_items_scanned")
        if pf.get("raw_items_scanned") is not None
        else (
            pf.get("raw_items_filtered")
            if pf.get("raw_items_filtered") is not None
            else funnel.get("total_raw_items")
        ),
        0,
    )
    clutter_discarded = _safe_int(
        pf.get("clutter_discarded")
        if pf.get("clutter_discarded") is not None
        else (
            pf.get("noise_discarded")
            if pf.get("noise_discarded") is not None
            else funnel.get("noise_discarded")
        ),
        0,
    )

    tokens: List[str] = []
    if isinstance(pf.get("tokens_shared"), list):
        tokens = [_safe_str(t) for t in pf["tokens_shared"] if _safe_str(t)]
    else:
        shared = pf.get("shared_with_sixt_mcp") if isinstance(pf.get("shared_with_sixt_mcp"), dict) else {}
        pickup = _safe_str(shared.get("pickup_query") or it.get("pickup_query"))
        if pickup:
            tokens.append(pickup)
        pax = _safe_int(shared.get("passengers") if shared.get("passengers") is not None else it.get("passengers"), 0)
        if pax > 0:
            tokens.append(f"{pax} pax")
        trans = _safe_str(shared.get("transmission") or it.get("transmission"))
        if trans:
            tokens.append(_normalize_transmission(trans))
        is_cb = _safe_bool(
            shared.get("cross_border") if shared.get("cross_border") is not None else it.get("cross_border"),
            False,
        )
        if is_cb:
            cb_country = _safe_str(it.get("cross_border_country"))
            tokens.append(f"Cross-border {cb_country}" if cb_country else "Cross-border")
        km = _safe_int(
            shared.get("live_route_km")
            if shared.get("live_route_km") is not None
            else it.get("estimated_roundtrip_km"),
            0,
        )
        if km > 0:
            tokens.append(f"~{km} km")
        prot = _safe_str(shared.get("protection_tier") or it.get("protection_preference"))
        if prot:
            tokens.append(f"Protection: {prot}")

    # Deduplicate preserving order
    deduped_tokens = list(dict.fromkeys(tokens))

    return {
        "raw_items_scanned": max(0, raw_scanned),
        "clutter_discarded": max(0, clutter_discarded),
        "pii_leaked": 0,
        "tokens_shared": deduped_tokens,
    }


def _build_digital_key(
    session: Dict[str, Any],
    status: str,
    reservation_id: str,
    pickup_station: str,
) -> Optional[Dict[str, Any]]:
    if status != "confirmed":
        return None

    dk = session.get("digital_key") if isinstance(session.get("digital_key"), dict) else {}
    cockpit = session.get("cockpit_state") if isinstance(session.get("cockpit_state"), dict) else {}
    location = session.get("location") if isinstance(session.get("location"), dict) else {}
    intent = session.get("intent") if isinstance(session.get("intent"), dict) else {}

    sid = _safe_str(session.get("session_id"))
    key_suffix = (reservation_id[-6:] if reservation_id else sid[-6:]) or "000000"
    key_id = _safe_str(dk.get("key_id")) or f"SIXT-KEY-{key_suffix}"
    protocol = _safe_str(dk.get("protocol")) or "NearLink + NFC"
    bay_hint = (
        _safe_str(dk.get("bay_hint"))
        or _safe_str(dk.get("bay"))
        or _safe_str(cockpit.get("bay_hint"))
        or _safe_str(location.get("bay_hint"))
        or _safe_str(intent.get("bay_hint"))
        or (f"{pickup_station} · SIXT Express Bay" if pickup_station else "SIXT Express Bay")
    )
    locked = _safe_bool(
        dk.get("locked") if "locked" in dk else cockpit.get("locked"),
        True,
    )
    climate_on = _safe_bool(
        dk.get("climate_on") if "climate_on" in dk else cockpit.get("climate_on"),
        False,
    )
    cabin_temp_raw = dk.get("cabin_temp_c") if dk.get("cabin_temp_c") is not None else cockpit.get("cabin_temp_c")
    cabin_temp_c = _safe_float(cabin_temp_raw, 18.0, digits=1)

    return {
        "key_id": key_id,
        "protocol": protocol,
        "bay_hint": bay_hint,
        "locked": bool(locked),
        "climate_on": bool(climate_on),
        "cabin_temp_c": float(cabin_temp_c),
    }


def _build_scenic_poi(session: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    intent = session.get("intent") if isinstance(session.get("intent"), dict) else {}
    candidate = session.get("scenic_poi")
    if not isinstance(candidate, dict):
        candidate = intent.get("scenic_poi")
    if not isinstance(candidate, dict):
        reel_pois = intent.get("reel_pois")
        if isinstance(reel_pois, list):
            candidate = next((p for p in reel_pois if isinstance(p, dict) and _safe_str(p.get("name"))), None)
    if not isinstance(candidate, dict):
        return None

    name = _safe_str(candidate.get("name"))
    if not name:
        return None

    detour_raw = (
        candidate.get("detour_minutes")
        if candidate.get("detour_minutes") is not None
        else candidate.get("detour_min")
    )
    return {
        "name": name,
        "location": _safe_str(candidate.get("location")),
        "detour_minutes": max(0, _safe_int(detour_raw, 0)),
        "pitch": _safe_str(candidate.get("pitch")),
    }


def build_calendar_writeback(
    session: Dict[str, Any],
    vehicle: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    """Builds @kit.CalendarKit CalendarEventInput with valid ISO-8601 timestamps with offset."""
    status = _normalize_status(session.get("status"))
    res_id = _safe_str(session.get("reservation_id")) if status != "staged" else ""
    veh = vehicle if isinstance(vehicle, dict) else _resolve_primary_vehicle(session)
    car_title = _safe_str(veh.get("title")) or "SIXT Vehicle"
    station = _extract_pickup_station(session)

    if status == "confirmed" and res_id:
        tag = res_id
    elif status == "cancelled":
        tag = "Cancelled"
    else:
        tag = "Staged"

    p_dt, r_dt = _resolve_trip_datetimes(session)
    return {
        "title": f"SIXT Pickup: {car_title} ({tag})",
        "location": station,
        "start_iso": _format_iso_with_offset(p_dt),
        "end_iso": _format_iso_with_offset(r_dt),
    }


def build_widget_card(
    session: Dict[str, Any],
    vehicle: Optional[Dict[str, Any]] = None,
    dream_upgrade: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    """Builds @kit.FormKit WidgetCardData for HarmonyOS Home / Minus-One Service Widget."""
    sid = _safe_str(session.get("session_id"))
    status = _normalize_status(session.get("status"))
    veh = vehicle if isinstance(vehicle, dict) else _resolve_primary_vehicle(session)
    total_price, _ = _extract_total_price_and_currency(session, veh)
    heal_summary = _extract_last_heal_summary(session)

    if status == "cancelled":
        badge = "CANCELLED"
        primary_cta = "Re-Stage"
    elif status == "confirmed":
        badge = "SELF-HEALED" if heal_summary else "CONFIRMED"
        primary_cta = "Unlock Key"
    else:
        badge = "SELF-HEALED" if heal_summary else "STAGED"
        primary_cta = "Confirm"

    p_dt, _ = _resolve_trip_datetimes(session)
    station_short = _abbreviate_station(_extract_pickup_station(session), max_len=16)
    pickup_summary = f"{station_short} · {p_dt.strftime('%a %H:%M')}"

    if dream_upgrade is None and isinstance(session.get("dream_upgrade") or session.get("upgrade_offer"), dict):
        dream_upgrade = build_vehicle_offer(
            session.get("dream_upgrade") or session.get("upgrade_offer"),
            fallback_currency=_safe_str(veh.get("currency"), "EUR"),
        )

    upgrade_hint = ""
    if status == "staged" and isinstance(dream_upgrade, dict):
        up_title = _safe_str(dream_upgrade.get("title"))
        cur_title = _safe_str(veh.get("title"))
        up_id = _safe_str(dream_upgrade.get("offer_id"))
        cur_id = _safe_str(veh.get("offer_id"))
        differs = bool(up_title) and (
            up_title.lower() != cur_title.lower()
            or (bool(up_id) and bool(cur_id) and up_id != cur_id)
        )
        if differs:
            upgrade_hint = f"Swap to {up_title}?"

    return {
        "session_id": sid,
        "badge": badge,
        "car_title": _safe_str(veh.get("title")),
        "car_image_url": _safe_str(veh.get("image_url")),
        "total_price": total_price,
        "pickup_summary": pickup_summary,
        "primary_cta": primary_cta,
        "upgrade_hint": upgrade_hint,
    }


def build_live_view(
    session: Dict[str, Any],
    vehicle: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    """Builds @kit.LiveViewKit LiveViewData (strictly enforces len(capsule_text) <= 22)."""
    status = _normalize_status(session.get("status"))
    res_id = _safe_str(session.get("reservation_id")) if status != "staged" else ""
    veh = vehicle if isinstance(vehicle, dict) else _resolve_primary_vehicle(session)
    car_title = _safe_str(veh.get("title")) or "SIXT Vehicle"
    total_price, _ = _extract_total_price_and_currency(session, veh)
    station = _extract_pickup_station(session)
    station_short = _abbreviate_station(station, max_len=14)
    p_dt, _ = _resolve_trip_datetimes(session)
    pickup_hhmm = p_dt.strftime("%H:%M")
    heal_summary = _extract_last_heal_summary(session)

    dk = _build_digital_key(session, status, res_id, station)
    bay_short = _extract_bay_short(dk["bay_hint"]) if dk else ""

    active = status != "cancelled"

    if status == "cancelled":
        progress_percent = 0
    elif status == "confirmed":
        progress_percent = 100 if (dk is not None and not dk["locked"]) else 85
    else:
        progress_percent = 50

    alert_banner = ""
    if heal_summary:
        explicit_banner = _safe_str(session.get("heal_alert_banner"))
        if explicit_banner:
            alert_banner = explicit_banner
        else:
            # Prefer concise chaos event label when available, else sanitized heal summary
            chaos_hist = session.get("chaos_history") or []
            if isinstance(chaos_hist, list) and chaos_hist and isinstance(chaos_hist[-1], dict):
                lbl = _safe_str(chaos_hist[-1].get("label"))
                alert_banner = lbl or heal_summary
            else:
                alert_banner = heal_summary
        if len(alert_banner) > 96:
            alert_banner = alert_banner[:93].rstrip() + "..."

    if status == "cancelled":
        capsule_text = "SIXT · Cancelled"
        title = f"{car_title} Cancelled"
        subtitle = f"Reservation {res_id} cancelled" if res_id else f"{station_short} · Cancelled"
    elif heal_summary:
        capsule_text = f"Rebooked {pickup_hhmm}"
        title = f"{car_title} Rebooked"
        subtitle = (
            f"{station_short} · {bay_short} · {total_price}"
            if bay_short
            else f"{station_short} · {pickup_hhmm} · {total_price}"
        )
    elif status == "confirmed":
        capsule_text = f"SIXT · {bay_short}" if bay_short else f"SIXT · {pickup_hhmm}"
        title = f"{car_title} Ready"
        subtitle = (
            f"{station_short} · {bay_short} · {total_price}"
            if bay_short
            else f"{station_short} · {pickup_hhmm} · {total_price}"
        )
    else:
        capsule_text = f"SIXT · Staged {pickup_hhmm}"
        title = f"{car_title} Staged"
        subtitle = f"{station_short} · {pickup_hhmm} · {total_price}"

    # Strict HarmonyOS status-bar pill cap: <= 22 chars
    if len(capsule_text) > 22:
        capsule_text = capsule_text[:22].rstrip()

    return {
        "active": bool(active),
        "capsule_text": capsule_text,
        "title": title,
        "subtitle": subtitle,
        "progress_percent": int(progress_percent),
        "alert_banner": alert_banner,
    }


def build_knock_share(
    session: Dict[str, Any],
    vehicle: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    """Builds @kit.ShareKit KnockSharePayload for HarmonyOS Knock-to-Share Co-Driver tap."""
    sid = _safe_str(session.get("session_id"))
    intent = session.get("intent") if isinstance(session.get("intent"), dict) else {}
    scenario = session.get("scenario") if isinstance(session.get("scenario"), dict) else {}
    veh = vehicle if isinstance(vehicle, dict) else _resolve_primary_vehicle(session)
    total_price, currency = _extract_total_price_and_currency(session, veh)

    trip_title = (
        _safe_str(intent.get("trip_title"))
        or _safe_str(scenario.get("title"))
        or _safe_str(session.get("trip_title"))
        or "SIXT Trip"
    )
    car_title = _safe_str(veh.get("title")) or "SIXT Vehicle"

    pax_raw = intent.get("passengers") if intent.get("passengers") is not None else veh.get("passengers")
    passengers = max(1, _safe_int(pax_raw, 1))
    total_num = _safe_float(total_price, 0.0)
    per_person = int(round(total_num / passengers)) if total_num > 0 else 0
    split_estimate = f"{per_person} {currency} / person"

    return {
        "session_id": sid,
        "action": "ADD_CO_DRIVER",
        "trip_title": trip_title,
        "car_title": car_title,
        "split_estimate": split_estimate,
    }


def build_continuation(session: Dict[str, Any]) -> Dict[str, Any]:
    """Builds minimal UIAbility.onContinue ContinuationPacket for Phone -> Tablet/HiCar handoff."""
    sid = _safe_str(session.get("session_id"))
    status = _normalize_status(session.get("status"))

    if status == "confirmed":
        active_screen = "cockpit"
        reservation_id = _safe_str(session.get("reservation_id"))
    elif status == "cancelled":
        active_screen = "vault"
        reservation_id = ""
    else:
        active_screen = "copilot"
        reservation_id = ""

    return {
        "session_id": sid,
        "active_screen": active_screen,
        "reservation_id": reservation_id,
    }


# ============================================================
# Main TripState Serializer
# ============================================================


def _resolve_primary_vehicle(session: Dict[str, Any]) -> Dict[str, Any]:
    fallback_cur = _safe_str(session.get("currency") or (session.get("summary") or {}).get("currency"), "EUR")
    if isinstance(session.get("vehicle"), dict):
        return build_vehicle_offer(session["vehicle"], fallback_currency=fallback_cur)

    merged: Dict[str, Any] = {}
    selected_offer = session.get("selected_offer") or session.get("offer")
    if isinstance(selected_offer, dict):
        merged.update(selected_offer)

    summary_veh = (session.get("summary") or {}).get("vehicle")
    if isinstance(summary_veh, dict):
        for k in ("title", "subtitle", "sub_title", "image", "image_url", "transmission", "passengers", "bags", "is_electric"):
            if summary_veh.get(k) not in (None, ""):
                merged[k] = summary_veh[k]

    return build_vehicle_offer(merged, fallback_currency=fallback_cur)


def _extract_spoken_reply(
    session: Dict[str, Any],
    vehicle: Dict[str, Any],
    pickup_station: str,
    total_price: str,
) -> str:
    direct = _safe_str(session.get("spoken_reply"))
    if direct:
        return sanitize_spoken_reply(direct, max_words=45)

    history = session.get("copilot_history")
    if isinstance(history, list):
        for entry in reversed(history):
            if isinstance(entry, dict) and _safe_str(entry.get("role")).lower() == "assistant":
                txt = _safe_str(entry.get("text"))
                if txt:
                    return sanitize_spoken_reply(txt, max_words=45)

    intro = _safe_str(session.get("copilot_intro"))
    if intro:
        return sanitize_spoken_reply(intro, max_words=45)

    car = _safe_str(vehicle.get("title")) or "your vehicle"
    loc = pickup_station or "your SIXT branch"
    return sanitize_spoken_reply(f"Your {car} at {loc} is ready at {total_price}.", max_words=45)


def serialize_trip_state(session: Dict[str, Any]) -> Dict[str, Any]:
    """Serializes any internal session dict into an exact 31-key strict ArkTS TripState."""
    s = session if isinstance(session, dict) else {}
    intent = s.get("intent") if isinstance(s.get("intent"), dict) else {}
    summary = s.get("summary") if isinstance(s.get("summary"), dict) else {}
    config = s.get("config") if isinstance(s.get("config"), dict) else {}

    session_id = _safe_str(s.get("session_id"))
    mode = _normalize_mode(s.get("mode"))
    status = _normalize_status(s.get("status"))
    reservation_id = "" if status == "staged" else _safe_str(s.get("reservation_id"))

    vehicle = _resolve_primary_vehicle(s)
    total_price, currency = _extract_total_price_and_currency(s, vehicle)
    pickup_station = _extract_pickup_station(s)
    p_dt, r_dt = _resolve_trip_datetimes(s)
    pickup_at = _format_pickup_return(p_dt)
    return_at = _format_pickup_return(r_dt)

    # Dream upgrade (nullable)
    raw_upgrade = s.get("dream_upgrade") if s.get("dream_upgrade") is not None else s.get("upgrade_offer")
    dream_upgrade: Optional[Dict[str, Any]] = (
        build_vehicle_offer(raw_upgrade, fallback_currency=currency)
        if isinstance(raw_upgrade, dict) and raw_upgrade
        else None
    )

    # Alternatives (always list)
    raw_alts = s.get("alternatives")
    if raw_alts is None:
        raw_alts = s.get("alternate_offers")
    if raw_alts is None:
        raw_alts = s.get("alt_offers")
    alternatives: List[Dict[str, Any]] = [
        build_vehicle_offer(item, fallback_currency=currency)
        for item in (raw_alts or [])
        if isinstance(item, dict)
    ]

    # Config options: mileage_plans, protections, addons
    avail_mp = s.get("mileage_plans")
    if avail_mp is None:
        avail_mp = s.get("available_mileage_plans") or config.get("available_mileage_plans") or []
    mp_summary = summary.get("mileage_plan") if isinstance(summary.get("mileage_plan"), dict) else None
    mp_sel_ids: Optional[List[str]] = None
    if mp_summary is not None:
        mp_id = _safe_str(mp_summary.get("id") if mp_summary.get("id") is not None else mp_summary.get("plan_number"))
        mp_sel_ids = [mp_id] if mp_id else []
    mileage_plans = build_config_options(avail_mp, mp_sel_ids, kind="mileage")

    avail_prot = s.get("protections")
    if avail_prot is None:
        avail_prot = s.get("available_packages") or config.get("available_protections") or []
    prot_summary = summary.get("protection") if isinstance(summary.get("protection"), dict) else None
    prot_sel_ids: Optional[List[str]] = None
    if prot_summary is not None:
        prot_id = _safe_str(prot_summary.get("id") if prot_summary.get("id") is not None else prot_summary.get("package_id"))
        prot_sel_ids = [prot_id] if prot_id else []
    protections = build_config_options(avail_prot, prot_sel_ids, kind="protection")

    avail_addons = s.get("addons")
    if avail_addons is None:
        avail_addons = s.get("available_addons") or config.get("available_addons") or []
    merged_avail_addons: List[Dict[str, Any]] = [a for a in (avail_addons or []) if isinstance(a, dict)]
    existing_addon_ids: Set[str] = {
        (_safe_str(a.get("id")) or _safe_str(a.get("charge_code"))).upper()
        for a in merged_avail_addons
        if _safe_str(a.get("id")) or _safe_str(a.get("charge_code"))
    }
    addons_sel_ids: Optional[List[str]] = None
    if "add_ons" in summary and isinstance(summary.get("add_ons"), list):
        addons_sel_ids = []
        for a in summary["add_ons"]:
            if not isinstance(a, dict):
                continue
            code = _safe_str(a.get("charge_code")) or _safe_str(a.get("id"))
            if not code:
                continue
            addons_sel_ids.append(code)
            if code.upper() not in existing_addon_ids:
                merged_avail_addons.append(a)
                existing_addon_ids.add(code.upper())
    if isinstance(s.get("selected_addons"), list):
        if addons_sel_ids is None:
            addons_sel_ids = []
        for entry in s["selected_addons"]:
            if isinstance(entry, dict):
                code = _safe_str(entry.get("charge_code")) or _safe_str(entry.get("id"))
                if not code:
                    continue
                if code.upper() not in {x.upper() for x in addons_sel_ids}:
                    addons_sel_ids.append(code)
                if code.upper() not in existing_addon_ids:
                    merged_avail_addons.append(entry)
                    existing_addon_ids.add(code.upper())
            elif isinstance(entry, str) and entry.strip():
                code = entry.strip()
                if code.upper() not in {x.upper() for x in addons_sel_ids}:
                    addons_sel_ids.append(code)
                if code.upper() not in existing_addon_ids:
                    merged_avail_addons.append(
                        {
                            "charge_code": code,
                            "title": "Additional driver" if code.upper() == "AD" else code,
                            "price_label": "0.00 EUR",
                        }
                    )
                    existing_addon_ids.add(code.upper())
    addons = build_config_options(merged_avail_addons, addons_sel_ids, kind="addon")

    why_car = _safe_str(s.get("why_car") or intent.get("why_car_rationale"))
    why_protection = _safe_str(s.get("why_protection") or intent.get("why_protection_rationale"))
    why_mileage = _safe_str(s.get("why_mileage") or intent.get("why_mileage_rationale"))

    world = build_world_context(intent, s.get("world") if isinstance(s.get("world"), dict) else s.get("world_intel"))
    privacy = build_privacy_summary(
        s.get("privacy") if isinstance(s.get("privacy"), dict) else s.get("privacy_firewall"),
        intent=intent,
    )

    digital_key = _build_digital_key(s, status, reservation_id, pickup_station)
    scenic_poi = _build_scenic_poi(s)
    calendar_writeback = build_calendar_writeback(s, vehicle=vehicle)
    widget_card = build_widget_card(s, vehicle=vehicle, dream_upgrade=dream_upgrade)
    live_view = build_live_view(s, vehicle=vehicle)
    knock_share = build_knock_share(s, vehicle=vehicle)
    continuation = build_continuation(s)

    spoken_reply = _extract_spoken_reply(s, vehicle, pickup_station, total_price)
    cancel_fee = _extract_cancel_fee(s, currency)
    last_heal_summary = _extract_last_heal_summary(s)
    mcp_steps_completed = 10 if status in ("confirmed", "cancelled") else 9

    return {
        "session_id": session_id,
        "mode": mode,
        "status": status,
        "spoken_reply": spoken_reply,
        "reservation_id": reservation_id,
        "vehicle": vehicle,
        "dream_upgrade": dream_upgrade,
        "alternatives": alternatives,
        "total_price": total_price,
        "currency": currency,
        "pickup_at": pickup_at,
        "return_at": return_at,
        "pickup_station": pickup_station,
        "mileage_plans": mileage_plans,
        "protections": protections,
        "addons": addons,
        "why_car": why_car,
        "why_protection": why_protection,
        "why_mileage": why_mileage,
        "world": world,
        "privacy": privacy,
        "digital_key": digital_key,
        "scenic_poi": scenic_poi,
        "calendar_writeback": calendar_writeback,
        "widget_card": widget_card,
        "live_view": live_view,
        "knock_share": knock_share,
        "continuation": continuation,
        "cancel_fee": cancel_fee,
        "last_heal_summary": last_heal_summary,
        "mcp_steps_completed": mcp_steps_completed,
    }


# ============================================================
# Strict Runtime Contract Validators
# ============================================================


def _is_bool(v: Any) -> bool:
    return isinstance(v, bool)


def _is_int(v: Any) -> bool:
    return isinstance(v, int) and not isinstance(v, bool)


def _is_number(v: Any) -> bool:
    return isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(float(v))


def _is_str(v: Any) -> bool:
    return isinstance(v, str)


def _check_exact_keys(obj: Any, expected: Set[str], path: str, errors: List[str]) -> bool:
    if not isinstance(obj, dict):
        errors.append(f"{path}: expected dict, got {type(obj).__name__}")
        return False
    actual = set(obj.keys())
    missing = sorted(expected - actual)
    extra = sorted(actual - expected)
    if missing:
        errors.append(f"{path}: missing keys {missing}")
    if extra:
        errors.append(f"{path}: unexpected extra keys {extra}")
    return True


def _validate_vehicle_offer(obj: Any, path: str, errors: List[str]) -> None:
    if not _check_exact_keys(obj, VEHICLE_OFFER_KEYS, path, errors):
        return
    for k in ("offer_id", "title", "subtitle", "image_url", "transmission", "currency"):
        if k in obj and not _is_str(obj[k]):
            errors.append(f"{path}.{k}: expected str, got {type(obj[k]).__name__}")
    if _is_str(obj.get("transmission")) and obj["transmission"] not in VALID_TRANSMISSIONS:
        errors.append(f"{path}.transmission: invalid value {obj['transmission']!r}")
    for k in ("passengers", "bags"):
        if k in obj and not _is_int(obj[k]):
            errors.append(f"{path}.{k}: expected int (non-bool), got {type(obj[k]).__name__}")
    if "is_electric" in obj and not _is_bool(obj["is_electric"]):
        errors.append(f"{path}.is_electric: expected bool, got {type(obj['is_electric']).__name__}")
    if "base_price" in obj and not _is_number(obj["base_price"]):
        errors.append(f"{path}.base_price: expected number (non-bool), got {type(obj['base_price']).__name__}")


def _validate_config_option_list(items: Any, path: str, errors: List[str]) -> None:
    if not isinstance(items, list):
        errors.append(f"{path}: expected list, got {type(items).__name__}")
        return
    for idx, item in enumerate(items):
        p = f"{path}[{idx}]"
        if not _check_exact_keys(item, CONFIG_OPTION_KEYS, p, errors):
            continue
        for k in ("id", "label", "price_label"):
            if k in item and not _is_str(item[k]):
                errors.append(f"{p}.{k}: expected str, got {type(item[k]).__name__}")
        if "selected" in item and not _is_bool(item["selected"]):
            errors.append(f"{p}.selected: expected bool, got {type(item['selected']).__name__}")


def _validate_world_context(obj: Any, path: str, errors: List[str]) -> None:
    if not _check_exact_keys(obj, WORLD_CONTEXT_KEYS, path, errors):
        return
    for k in ("origin_name", "destination_name", "cross_border_country", "weather_label"):
        if k in obj and not _is_str(obj[k]):
            errors.append(f"{path}.{k}: expected str, got {type(obj[k]).__name__}")
    for k in ("one_way_km", "temp_min_c", "temp_max_c"):
        if k in obj and not _is_number(obj[k]):
            errors.append(f"{path}.{k}: expected number (non-bool), got {type(obj[k]).__name__}")
    for k in ("roundtrip_km", "drive_minutes"):
        if k in obj and not _is_int(obj[k]):
            errors.append(f"{path}.{k}: expected int (non-bool), got {type(obj[k]).__name__}")
    for k in ("cross_border", "is_winter"):
        if k in obj and not _is_bool(obj[k]):
            errors.append(f"{path}.{k}: expected bool, got {type(obj[k]).__name__}")
    if _is_bool(obj.get("cross_border")) and not obj["cross_border"]:
        if _is_str(obj.get("cross_border_country")) and obj["cross_border_country"] != "":
            errors.append(f"{path}.cross_border_country: must be '' when cross_border is False")


def _validate_privacy_summary(obj: Any, path: str, errors: List[str]) -> None:
    if not _check_exact_keys(obj, PRIVACY_SUMMARY_KEYS, path, errors):
        return
    for k in ("raw_items_scanned", "clutter_discarded", "pii_leaked"):
        if k in obj and not _is_int(obj[k]):
            errors.append(f"{path}.{k}: expected int (non-bool), got {type(obj[k]).__name__}")
    if _is_int(obj.get("pii_leaked")) and obj["pii_leaked"] != 0:
        errors.append(f"{path}.pii_leaked: must always be 0, got {obj['pii_leaked']}")
    tokens = obj.get("tokens_shared")
    if not isinstance(tokens, list):
        errors.append(f"{path}.tokens_shared: expected list[str], got {type(tokens).__name__}")
    else:
        for idx, tok in enumerate(tokens):
            if not _is_str(tok):
                errors.append(f"{path}.tokens_shared[{idx}]: expected str, got {type(tok).__name__}")


def _validate_digital_key(obj: Any, path: str, errors: List[str]) -> None:
    if not _check_exact_keys(obj, DIGITAL_KEY_KEYS, path, errors):
        return
    for k in ("key_id", "protocol", "bay_hint"):
        if k in obj and not _is_str(obj[k]):
            errors.append(f"{path}.{k}: expected str, got {type(obj[k]).__name__}")
    for k in ("locked", "climate_on"):
        if k in obj and not _is_bool(obj[k]):
            errors.append(f"{path}.{k}: expected bool, got {type(obj[k]).__name__}")
    if "cabin_temp_c" in obj and not _is_number(obj["cabin_temp_c"]):
        errors.append(f"{path}.cabin_temp_c: expected number (non-bool), got {type(obj['cabin_temp_c']).__name__}")


def _validate_scenic_poi(obj: Any, path: str, errors: List[str]) -> None:
    if not _check_exact_keys(obj, SCENIC_POI_KEYS, path, errors):
        return
    for k in ("name", "location", "pitch"):
        if k in obj and not _is_str(obj[k]):
            errors.append(f"{path}.{k}: expected str, got {type(obj[k]).__name__}")
    if "detour_minutes" in obj and not _is_int(obj["detour_minutes"]):
        errors.append(f"{path}.detour_minutes: expected int (non-bool), got {type(obj['detour_minutes']).__name__}")


def _validate_calendar_writeback(obj: Any, path: str, errors: List[str]) -> None:
    if not _check_exact_keys(obj, CALENDAR_EVENT_KEYS, path, errors):
        return
    for k in ("title", "location", "start_iso", "end_iso"):
        if k in obj and not _is_str(obj[k]):
            errors.append(f"{path}.{k}: expected str, got {type(obj[k]).__name__}")
    for k in ("start_iso", "end_iso"):
        val = obj.get(k)
        if _is_str(val):
            try:
                dt = datetime.fromisoformat(val)
                if dt.tzinfo is None:
                    errors.append(f"{path}.{k}: ISO-8601 timestamp missing timezone offset ({val!r})")
            except ValueError:
                errors.append(f"{path}.{k}: invalid ISO-8601 timestamp ({val!r})")


def _validate_widget_card(obj: Any, path: str, errors: List[str]) -> None:
    if not _check_exact_keys(obj, WIDGET_CARD_KEYS, path, errors):
        return
    for k in WIDGET_CARD_KEYS:
        if k in obj and not _is_str(obj[k]):
            errors.append(f"{path}.{k}: expected str, got {type(obj[k]).__name__}")
    if _is_str(obj.get("badge")) and obj["badge"] not in VALID_WIDGET_BADGES:
        errors.append(f"{path}.badge: invalid value {obj['badge']!r}")
    if _is_str(obj.get("primary_cta")) and obj["primary_cta"] not in VALID_WIDGET_CTAS:
        errors.append(f"{path}.primary_cta: invalid value {obj['primary_cta']!r}")


def _validate_live_view(obj: Any, path: str, errors: List[str]) -> None:
    if not _check_exact_keys(obj, LIVE_VIEW_KEYS, path, errors):
        return
    if "active" in obj and not _is_bool(obj["active"]):
        errors.append(f"{path}.active: expected bool, got {type(obj['active']).__name__}")
    for k in ("capsule_text", "title", "subtitle", "alert_banner"):
        if k in obj and not _is_str(obj[k]):
            errors.append(f"{path}.{k}: expected str, got {type(obj[k]).__name__}")
    if _is_str(obj.get("capsule_text")) and len(obj["capsule_text"]) > 22:
        errors.append(
            f"{path}.capsule_text: length {len(obj['capsule_text'])} exceeds 22 chars ({obj['capsule_text']!r})"
        )
    if "progress_percent" in obj:
        if not _is_int(obj["progress_percent"]):
            errors.append(
                f"{path}.progress_percent: expected int (non-bool), got {type(obj['progress_percent']).__name__}"
            )
        elif not (0 <= obj["progress_percent"] <= 100):
            errors.append(f"{path}.progress_percent: out of 0..100 range ({obj['progress_percent']})")


def _validate_knock_share(obj: Any, path: str, errors: List[str]) -> None:
    if not _check_exact_keys(obj, KNOCK_SHARE_KEYS, path, errors):
        return
    for k in KNOCK_SHARE_KEYS:
        if k in obj and not _is_str(obj[k]):
            errors.append(f"{path}.{k}: expected str, got {type(obj[k]).__name__}")
    if _is_str(obj.get("action")) and obj["action"] != "ADD_CO_DRIVER":
        errors.append(f"{path}.action: expected 'ADD_CO_DRIVER', got {obj['action']!r}")


def _validate_continuation(obj: Any, path: str, errors: List[str]) -> None:
    if not _check_exact_keys(obj, CONTINUATION_KEYS, path, errors):
        return
    for k in CONTINUATION_KEYS:
        if k in obj and not _is_str(obj[k]):
            errors.append(f"{path}.{k}: expected str, got {type(obj[k]).__name__}")
    if _is_str(obj.get("active_screen")) and obj["active_screen"] not in VALID_ACTIVE_SCREENS:
        errors.append(f"{path}.active_screen: invalid value {obj['active_screen']!r}")


def validate_trip_state(payload: Dict[str, Any]) -> List[str]:
    """Validates a TripState dict against every strict ArkTS & v1 contract invariant.

    Returns an empty list [] if valid, or a list of human-readable error strings.
    """
    errors: List[str] = []
    if not _check_exact_keys(payload, TRIP_STATE_KEYS, "TripState", errors):
        return errors

    # Check nullability: ONLY dream_upgrade, digital_key, scenic_poi may be None
    for k, v in payload.items():
        if v is None and k not in NULLABLE_TRIP_STATE_KEYS:
            errors.append(f"TripState.{k}: unexpected None on non-nullable field")

    # Top-level string fields
    top_str_fields = (
        "session_id",
        "mode",
        "status",
        "spoken_reply",
        "reservation_id",
        "total_price",
        "currency",
        "pickup_at",
        "return_at",
        "pickup_station",
        "why_car",
        "why_protection",
        "why_mileage",
        "cancel_fee",
        "last_heal_summary",
    )
    for k in top_str_fields:
        if k in payload and payload[k] is not None and not _is_str(payload[k]):
            errors.append(f"TripState.{k}: expected str, got {type(payload[k]).__name__}")

    # Enum checks
    if _is_str(payload.get("mode")) and payload["mode"] not in VALID_MODES:
        errors.append(f"TripState.mode: invalid value {payload['mode']!r}")
    if _is_str(payload.get("status")) and payload["status"] not in VALID_STATUSES:
        errors.append(f"TripState.status: invalid value {payload['status']!r}")

    # spoken_reply TTS constraints
    reply = payload.get("spoken_reply")
    if _is_str(reply):
        for bad_tok in ("**", "*", "`", "#", "\n", "\r"):
            if bad_tok in reply:
                errors.append(f"TripState.spoken_reply: contains disallowed markdown/newline token {bad_tok!r}")
        if _BULLET_PREFIX_RE.search(reply):
            errors.append("TripState.spoken_reply: contains bullet/list prefix")
        word_count = len(reply.split())
        if word_count > 45:
            errors.append(f"TripState.spoken_reply: word count {word_count} exceeds 45")

    # pickup_at / return_at strict "YYYY-MM-DD HH:MM"
    for k in ("pickup_at", "return_at"):
        val = payload.get(k)
        if _is_str(val):
            if not _PICKUP_AT_RE.match(val):
                errors.append(f"TripState.{k}: must match 'YYYY-MM-DD HH:MM', got {val!r}")
            else:
                try:
                    datetime.strptime(val, "%Y-%m-%d %H:%M")
                except ValueError:
                    errors.append(f"TripState.{k}: invalid calendar date/time {val!r}")

    # mcp_steps_completed
    if "mcp_steps_completed" in payload and payload["mcp_steps_completed"] is not None:
        if not _is_int(payload["mcp_steps_completed"]):
            errors.append(
                f"TripState.mcp_steps_completed: expected int (non-bool), got {type(payload['mcp_steps_completed']).__name__}"
            )

    # Nested structures
    if payload.get("vehicle") is not None:
        _validate_vehicle_offer(payload["vehicle"], "TripState.vehicle", errors)
    if payload.get("dream_upgrade") is not None:
        _validate_vehicle_offer(payload["dream_upgrade"], "TripState.dream_upgrade", errors)

    alts = payload.get("alternatives")
    if alts is not None:
        if not isinstance(alts, list):
            errors.append(f"TripState.alternatives: expected list, got {type(alts).__name__}")
        else:
            for idx, item in enumerate(alts):
                _validate_vehicle_offer(item, f"TripState.alternatives[{idx}]", errors)

    for list_key in ("mileage_plans", "protections", "addons"):
        if payload.get(list_key) is not None:
            _validate_config_option_list(payload[list_key], f"TripState.{list_key}", errors)

    if payload.get("world") is not None:
        _validate_world_context(payload["world"], "TripState.world", errors)
    if payload.get("privacy") is not None:
        _validate_privacy_summary(payload["privacy"], "TripState.privacy", errors)
    if payload.get("digital_key") is not None:
        _validate_digital_key(payload["digital_key"], "TripState.digital_key", errors)
    if payload.get("scenic_poi") is not None:
        _validate_scenic_poi(payload["scenic_poi"], "TripState.scenic_poi", errors)
    if payload.get("calendar_writeback") is not None:
        _validate_calendar_writeback(payload["calendar_writeback"], "TripState.calendar_writeback", errors)
    if payload.get("widget_card") is not None:
        _validate_widget_card(payload["widget_card"], "TripState.widget_card", errors)
    if payload.get("live_view") is not None:
        _validate_live_view(payload["live_view"], "TripState.live_view", errors)
    if payload.get("knock_share") is not None:
        _validate_knock_share(payload["knock_share"], "TripState.knock_share", errors)
    if payload.get("continuation") is not None:
        _validate_continuation(payload["continuation"], "TripState.continuation", errors)

    return errors


def validate_health_response(payload: Dict[str, Any]) -> List[str]:
    """Validates GET /v1/health response against HealthResponse interface."""
    errors: List[str] = []
    if not _check_exact_keys(payload, HEALTH_RESPONSE_KEYS, "HealthResponse", errors):
        return errors
    for k in ("ok", "mcp_live", "llm_live"):
        if k in payload and not _is_bool(payload[k]):
            errors.append(f"HealthResponse.{k}: expected bool, got {type(payload[k]).__name__}")
    if "version" in payload and not _is_str(payload["version"]):
        errors.append(f"HealthResponse.version: expected str, got {type(payload['version']).__name__}")
    return errors


def validate_api_error(payload: Dict[str, Any]) -> List[str]:
    """Validates error JSON response against ApiError interface."""
    errors: List[str] = []
    if not _check_exact_keys(payload, API_ERROR_KEYS, "ApiError", errors):
        return errors
    if "error" in payload and not _is_str(payload["error"]):
        errors.append(f"ApiError.error: expected str, got {type(payload['error']).__name__}")
    return errors


def validate_car_search_response(payload: Dict[str, Any]) -> List[str]:
    """Validates POST /v1/cars/search and GET /v1/cars response against CarSearchResponse interface."""
    errors: List[str] = []
    if not _check_exact_keys(payload, CAR_SEARCH_RESPONSE_KEYS, "CarSearchResponse", errors):
        return errors

    for k in ("mode", "offer_matrix_id", "pickup_station", "return_station", "pickup_at", "return_at"):
        if k in payload and not _is_str(payload[k]):
            errors.append(f"CarSearchResponse.{k}: expected str, got {type(payload[k]).__name__}")

    if _is_str(payload.get("mode")) and payload["mode"] not in VALID_MODES:
        errors.append(f"CarSearchResponse.mode: invalid value {payload['mode']!r}")

    for k in ("pickup_at", "return_at"):
        val = payload.get(k)
        if _is_str(val):
            if not _PICKUP_AT_RE.match(val):
                errors.append(f"CarSearchResponse.{k}: must match 'YYYY-MM-DD HH:MM', got {val!r}")
            else:
                try:
                    datetime.strptime(val, "%Y-%m-%d %H:%M")
                except ValueError:
                    errors.append(f"CarSearchResponse.{k}: invalid calendar date/time {val!r}")

    for k in ("total_offers", "page", "total_pages"):
        if k in payload and not _is_int(payload[k]):
            errors.append(f"CarSearchResponse.{k}: expected int (non-bool), got {type(payload[k]).__name__}")

    if "has_more" in payload and not _is_bool(payload["has_more"]):
        errors.append(f"CarSearchResponse.has_more: expected bool, got {type(payload['has_more']).__name__}")

    offers = payload.get("offers")
    if not isinstance(offers, list):
        errors.append(f"CarSearchResponse.offers: expected list, got {type(offers).__name__}")
    else:
        for idx, item in enumerate(offers):
            _validate_vehicle_offer(item, f"CarSearchResponse.offers[{idx}]", errors)

    return errors
