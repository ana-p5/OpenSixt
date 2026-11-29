"""Full-fledged Multi-Turn Natural-Language Voice + Text Copilot Agent for SIXT Sixth Sense.

Powered by OpenAI-compatible tool calling on the SIXT LLM Gateway (primary: claude-haiku-5.5,
automatic fallback: azure/gpt-4.1-mini). Executes real SIXT fleet searches, vehicle swaps,
protection/mileage/add-on changes, schedule & station re-staging, booking confirmation,
self-healing disruption handling, and 2-step cancellation while preserving strict TripState
contracts (exact 31 keys, plain-text spoken_reply <= 45 words).
"""

from __future__ import annotations

import copy
import json
import re
import time
from datetime import date, datetime, timedelta
from typing import Any, Dict, List, Optional, Tuple

from . import car_search, orchestrator
from .config import settings
from .event_bus import event_bus
from .llm_gateway import llm_client
from .mcp_client import SixtMCPError, mcp_client
from .orchestrator import ConflictStateError, SessionNotFoundError, sessions
from .v1_serializer import sanitize_spoken_reply, serialize_trip_state

MAX_TOOL_ROUNDS = 5
MAX_HISTORY_TURNS = 16  # 16 user/assistant pairs -> 32 messages max

_DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
_TIME_RE = re.compile(r"^\d{1,2}:\d{2}$")


# ============================================================
# Tool Schemas (7 Executable Tools)
# ============================================================

COPILOT_TOOLS: List[Dict[str, Any]] = [
    {
        "type": "function",
        "function": {
            "name": "search_fleet",
            "description": (
                "Search available SIXT vehicles for the current trip station and dates. "
                "Use this when the user asks for a different car brand, model, electric vehicle (EV), "
                "body style (SUV, convertible, station wagon, minivan/7-seater, luxury sedan, van), "
                "transmission, passenger/bag capacity, or budget/price tier not already in alternatives. "
                "Matching offers are automatically merged into the session so you can immediately call swap_vehicle."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "car_group_types": {
                        "type": "array",
                        "items": {"type": "string"},
                        "description": (
                            "Optional SIXT car group types such as SUV, PREMIUM_SUV, FULL_SIZE_SUV, "
                            "LUXURY_SUV, CONVERTIBLE, LUXURY_CONVERTIBLE, STATION_WAGON, MINI_VAN, "
                            "LUXURY_SEDAN, SMALL_SEDAN, HATCHBACK, PREMIUM_ELECTRIC_CAR, VAN."
                        ),
                    },
                    "electric_only": {
                        "type": "boolean",
                        "description": "True to search only fully electric (EV) vehicles.",
                    },
                    "transmission": {
                        "type": "string",
                        "enum": ["automatic", "manual"],
                        "description": "Optional transmission filter.",
                    },
                    "min_passengers": {
                        "type": "integer",
                        "description": "Minimum number of seats/passengers required.",
                    },
                    "min_bags": {
                        "type": "integer",
                        "description": "Minimum luggage/bag capacity required.",
                    },
                    "max_price": {
                        "type": "number",
                        "description": "Optional maximum total rental price in trip currency.",
                    },
                    "sort": {
                        "type": "string",
                        "enum": ["price_asc", "price_desc"],
                        "description": "Sort results cheapest-first (price_asc) or most-premium-first (price_desc).",
                    },
                    "query": {
                        "type": "string",
                        "description": "Optional keyword/brand/model filter such as 'BMW', 'Porsche', 'iX1', 'Audi', 'Multivan', '7-seater'.",
                    },
                },
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "swap_vehicle",
            "description": (
                "Swap the currently staged vehicle to another offer_id from the session's alternatives, "
                "dream_upgrade, or recent search_fleet results. Only works while status is 'staged'. "
                "Returns the refreshed mileage_plans, protections, and addons IDs for the new vehicle — "
                "always call this in a separate round BEFORE configure_options."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "offer_id": {
                        "type": "string",
                        "description": "Exact offer_id of the target vehicle.",
                    },
                },
                "required": ["offer_id"],
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "configure_options",
            "description": (
                "Update protection package, mileage plan, and/or add or remove trip add-ons "
                "(e.g. SR=Ski rack, SC=Snow chains, CS=Child seat, AD=Additional driver, UF=Cross-border permit). "
                "Use exact IDs/codes from the live session state or the refreshed mileage_plans/protections/addons "
                "returned by swap_vehicle or update_trip_schedule. Never batch this in the same round as swap_vehicle "
                "or update_trip_schedule. On confirmed bookings, only adding 'AD' (co-driver) is allowed."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "protection_id": {
                        "type": "string",
                        "description": "Exact protection package id from protections list.",
                    },
                    "mileage_plan_number": {
                        "type": "string",
                        "description": "Exact mileage plan id/number from mileage_plans list.",
                    },
                    "add_addon_codes": {
                        "type": "array",
                        "items": {"type": "string"},
                        "description": "List of addon codes to add (e.g. ['SR', 'CS']).",
                    },
                    "remove_addon_codes": {
                        "type": "array",
                        "items": {"type": "string"},
                        "description": "List of addon codes to remove (e.g. ['SC']).",
                    },
                },
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "update_trip_schedule",
            "description": (
                "Change pickup/return date, pickup/return time, or pickup station/location. "
                "On a staged trip, re-stages the booking while preserving preferences and add-ons and returns "
                "refreshed mileage_plans, protections, and addons IDs — call this BEFORE configure_options. "
                "On a confirmed trip, triggers self-healing flight_delay rebooking for time shifts."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "pickup_date": {
                        "type": "string",
                        "description": "New pickup date in YYYY-MM-DD format.",
                    },
                    "pickup_time": {
                        "type": "string",
                        "description": "New pickup time in 24h HH:MM format (e.g. '10:00').",
                    },
                    "return_date": {
                        "type": "string",
                        "description": "New return date in YYYY-MM-DD format.",
                    },
                    "return_time": {
                        "type": "string",
                        "description": "New return time in 24h HH:MM format (e.g. '18:00').",
                    },
                    "pickup_location": {
                        "type": "string",
                        "description": "New pickup city or SIXT station name (e.g. 'Munich Central Station', 'Frankfurt Airport').",
                    },
                },
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "confirm_booking",
            "description": (
                "Confirm and finalize the staged SIXT reservation (Step 10 ConfirmBooking). "
                "ONLY call this when the user explicitly asks to confirm, book, or lock in the rental."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "sms_opt_in": {
                        "type": "boolean",
                        "description": "Whether to opt into SMS/WhatsApp trip updates (default true).",
                    },
                },
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "handle_disruption",
            "description": (
                "Trigger SIXT Sixth Sense self-healing for a live travel disruption: "
                "flight_delay (+2h shift + max protection), traffic_jam (+1h return extension), "
                "weather_alert (+30m pickup / +1h return + max protection), or geofence_arrival (express bay & cabin pre-heat)."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "trigger": {
                        "type": "string",
                        "enum": ["flight_delay", "traffic_jam", "weather_alert", "geofence_arrival"],
                        "description": "Disruption trigger type.",
                    },
                    "detail": {
                        "type": "string",
                        "description": "Short context description (e.g. 'Flight LH123 delayed 2 hours').",
                    },
                },
                "required": ["trigger"],
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "cancel_booking",
            "description": (
                "2-step cancellation for a confirmed reservation. ALWAYS call with confirm=false first "
                "to check and report the cancellation fee to the user. ONLY call with confirm=true "
                "after the user explicitly confirms they want to cancel."
            ),
            "parameters": {
                "type": "object",
                "properties": {
                    "confirm": {
                        "type": "boolean",
                        "description": "False to preview cancellation fee; True ONLY after explicit user confirmation.",
                    },
                },
                "required": ["confirm"],
            },
        },
    },
]


# ============================================================
# Internal Helpers
# ============================================================


def _norm_status(s: Dict[str, Any]) -> str:
    raw = str(s.get("status") or "").strip().lower()
    if raw == "confirmed":
        return "confirmed"
    if raw in ("cancelled", "canceled"):
        return "cancelled"
    return "staged"


def _clean_reply_prose(text: str) -> str:
    """Strips markdown, bullets, code fences, and newlines while keeping crisp 1-3 spoken sentences."""
    if not text:
        return ""
    cleaned = str(text)
    cleaned = re.sub(r"\[([^\]]+)\]\([^)]+\)", r"\1", cleaned)
    cleaned = cleaned.replace("```", " ").replace("`", "")
    cleaned = re.sub(r"(?m)^\s*(?:[-*•]+|\d+[.)])\s+", "", cleaned)
    cleaned = cleaned.replace("**", "").replace("__", "").replace("*", "")
    cleaned = cleaned.replace("#", "")
    cleaned = re.sub(r"(?m)^\s*>\s*", "", cleaned)
    cleaned = re.sub(r"[\r\n]+", " ", cleaned)
    cleaned = re.sub(r"\s+", " ", cleaned).strip().strip('"').strip("'")
    return cleaned


def _format_hhmm(raw: str, field_name: str) -> str:
    txt = str(raw or "").strip()
    if not _TIME_RE.match(txt):
        raise ValueError(f"{field_name} must be HH:MM (24h), got {raw!r}")
    hh, mm = txt.split(":", 1)
    hh_i, mm_i = int(hh), int(mm)
    if not (0 <= hh_i <= 23 and 0 <= mm_i <= 59):
        raise ValueError(f"{field_name} is out of range: {raw!r}")
    return f"{hh_i:02d}:{mm_i:02d}"


def _validate_date(raw: str, field_name: str) -> str:
    txt = str(raw or "").strip()
    if not _DATE_RE.match(txt):
        raise ValueError(f"{field_name} must be YYYY-MM-DD, got {raw!r}")
    date.fromisoformat(txt)
    return txt


def _build_system_prompt(s: Dict[str, Any]) -> str:
    """Builds a crisp, grounded system prompt containing the LIVE session state."""
    trip = serialize_trip_state(s)
    today = date.today()
    veh = trip["vehicle"]
    world = trip["world"]
    intent = s.get("intent") or {}
    driver_first = str((intent.get("driver") or {}).get("first_name") or "").strip()

    lines: List[str] = [
        "You are SIXT Sixth Sense, a friendly, sharp, natural mobility concierge.",
        f"Today is {today.strftime('%A, %Y-%m-%d')}.",
        "",
        "CONVERSATION RULES:",
        "- ALWAYS reply in the EXACT language the user used (English or German, natural everyday phrasing).",
        "- Plain spoken text ONLY: 1 to 3 concise sentences, under 40 words total when possible.",
        "- ZERO markdown, ZERO asterisks, ZERO bullet points, ZERO numbered lists, ZERO emojis, ZERO raw offer IDs or internal codes in your reply.",
        "- Take action directly with tools whenever the user asks for a change, search, quote, schedule shift, disruption fix, confirmation, or cancellation.",
        "- IMPORTANT: Swapping a vehicle (swap_vehicle) or changing dates/station (update_trip_schedule) creates a fresh booking whose mileage_plans, protections, and addons IDs may change. ALWAYS call swap_vehicle or update_trip_schedule FIRST in its own tool round (never in the same parallel batch as configure_options), then read the refreshed mileage_plans, protections, and addons IDs returned by that tool before calling configure_options in the next round.",
        "- When swapping cars: check alternatives/dream_upgrade below first; if not listed, call search_fleet first and then swap_vehicle with the matching offer_id.",
        "- ONLY call confirm_booking when the user clearly asks to confirm/book/lock in the rental. Never confirm unprompted.",
        "- For cancellation: ALWAYS call cancel_booking(confirm=false) first to report the fee; ONLY call cancel_booking(confirm=true) after explicit confirmation.",
        "- Never invent prices, cars, or reservation numbers. Always state real numbers from the live state or tool results.",
        "",
        "LIVE SESSION STATE:",
        f"- Status: {trip['status']} (mode: {trip['mode']})",
    ]
    if driver_first:
        lines.append(f"- Driver first name: {driver_first}")
    if trip["reservation_id"]:
        lines.append(f"- Reservation ID: {trip['reservation_id']}")

    ev_tag = "Electric" if veh["is_electric"] else "ICE/Hybrid"
    lines.append(
        f"- Current vehicle: {veh['title']} ({veh['subtitle']}) | {veh['passengers']} seats, {veh['bags']} bags, "
        f"{veh['transmission']}, {ev_tag} | Base: {veh['base_price']:.2f} {veh['currency']} | Total: {trip['total_price']}"
    )
    lines.append(
        f"- Schedule & station: Pickup {trip['pickup_at']} at {trip['pickup_station']} | Return {trip['return_at']}"
    )

    # Dream upgrade & alternatives
    alt_items: List[str] = []
    if trip["dream_upgrade"]:
        du = trip["dream_upgrade"]
        alt_items.append(
            f"[DREAM UPGRADE] offer_id={du['offer_id']} | {du['title']} ({du['subtitle']}, "
            f"{du['passengers']} seats, {du['bags']} bags, {du['transmission']}, "
            f"{'EV' if du['is_electric'] else 'non-EV'}, base {du['base_price']:.2f} {du['currency']})"
        )
    for alt in (trip["alternatives"] or [])[:12]:
        if alt.get("offer_id") == veh.get("offer_id"):
            continue
        alt_items.append(
            f"offer_id={alt['offer_id']} | {alt['title']} ({alt['subtitle']}, "
            f"{alt['passengers']} seats, {alt['bags']} bags, {alt['transmission']}, "
            f"{'EV' if alt['is_electric'] else 'non-EV'}, base {alt['base_price']:.2f} {alt['currency']})"
        )
    if alt_items:
        lines.append("- Ready alternatives (can swap_vehicle immediately): " + " ; ".join(alt_items))

    # Protections
    prot_parts = [
        f"{p['id']}={p['label']} ({p['price_label']}){' [SELECTED]' if p['selected'] else ''}"
        for p in (trip["protections"] or [])
    ]
    if prot_parts:
        lines.append("- Protections: " + " ; ".join(prot_parts))

    # Mileage plans
    mp_parts = [
        f"{m['id']}={m['label']} ({m['price_label']}){' [SELECTED]' if m['selected'] else ''}"
        for m in (trip["mileage_plans"] or [])
    ]
    if mp_parts:
        lines.append("- Mileage plans: " + " ; ".join(mp_parts))

    # Add-ons
    addon_parts = [
        f"{a['id']}={a['label']} ({a['price_label']}){' [SELECTED]' if a['selected'] else ''}"
        for a in (trip["addons"] or [])
    ]
    if addon_parts:
        lines.append("- Add-ons: " + " ; ".join(addon_parts))

    # World context
    weather_bits = f"{world['weather_label']} ({world['temp_min_c']:.0f}..{world['temp_max_c']:.0f}C, winter={world['is_winter']})"
    cb_str = f"Yes ({world['cross_border_country']})" if world["cross_border"] else "No"
    lines.append(
        f"- Route & weather: {world['origin_name'] or trip['pickup_station']} -> {world['destination_name'] or 'local'} "
        f"({world['one_way_km']} km one-way / {world['roundtrip_km']} km round-trip, {world['drive_minutes']} min drive) | "
        f"Cross-border: {cb_str} | Weather: {weather_bits}"
    )

    if trip["digital_key"]:
        dk = trip["digital_key"]
        lines.append(
            f"- Digital key: {dk['key_id']} ({dk['protocol']}) at {dk['bay_hint']} | "
            f"locked={dk['locked']}, climate_on={dk['climate_on']}, cabin={dk['cabin_temp_c']}C"
        )
    if trip["scenic_poi"]:
        poi = trip["scenic_poi"]
        lines.append(
            f"- Scenic POI: {poi['name']} ({poi['location']}, +{poi['detour_minutes']} min detour) — {poi['pitch']}"
        )
    if trip["cancel_fee"]:
        lines.append(f"- Previewed cancel fee: {trip['cancel_fee']}")
    if trip["last_heal_summary"]:
        lines.append(f"- Last self-heal: {trip['last_heal_summary']}")

    return "\n".join(lines)


def _merge_search_offers_into_session(
    s: Dict[str, Any],
    offers: List[Dict[str, Any]],
    offer_matrix_id: str,
) -> None:
    """Merges VehicleOffer dicts from car_search into s['alternate_offers'] preserving swap compatibility."""
    existing = list(s.get("alternate_offers") or [])
    existing_by_id: Dict[str, Dict[str, Any]] = {}
    ordered_ids: List[str] = []
    for item in existing:
        if isinstance(item, dict) and item.get("offer_id"):
            oid = str(item["offer_id"])
            existing_by_id[oid] = item
            ordered_ids.append(oid)

    new_ids: List[str] = []
    for o in offers:
        oid = str(o.get("offer_id") or "").strip()
        if not oid:
            continue
        compat: Dict[str, Any] = {
            "offer_id": oid,
            "offer_matrix_id": offer_matrix_id or s.get("offer_matrix_id") or "",
            "title": o.get("title", "SIXT Vehicle"),
            "subtitle": o.get("subtitle", ""),
            "transmission": o.get("transmission", "Automatic"),
            "passengers": int(o.get("passengers", 5) or 5),
            "bags": int(o.get("bags", 2) or 2),
            "is_electric": bool(o.get("is_electric", False)),
            "price_total": float(o.get("base_price", 0.0) or 0.0),
            "base_price": float(o.get("base_price", 0.0) or 0.0),
            "currency": o.get("currency", s.get("currency") or "EUR"),
            "image": o.get("image_url", ""),
            "image_url": o.get("image_url", ""),
        }
        existing_by_id[oid] = compat
        if oid not in new_ids:
            new_ids.append(oid)

    # Put newly searched matches first so they are easy to see, while retaining prior alternatives
    merged_ids = new_ids + [oid for oid in ordered_ids if oid not in set(new_ids)]
    s["alternate_offers"] = [existing_by_id[oid] for oid in merged_ids[:20]]


def _execute_search_fleet(
    session_id: str,
    args: Dict[str, Any],
) -> Dict[str, Any]:
    s = sessions.get(session_id)
    if not s:
        raise SessionNotFoundError("Unknown session_id")

    intent = s.get("intent") or {}
    loc = s.get("location") or {}
    summary = s.get("summary") or {}
    pickup_loc = (
        str(loc.get("title") or loc.get("branch_name") or summary.get("pickup_location") or intent.get("pickup_query") or "Munich Airport")
        .strip()
    )
    pickup_date = str(intent.get("pickup_date") or "").strip()
    return_date = str(intent.get("return_date") or "").strip()
    pickup_time = str(intent.get("pickup_time") or "10:00").strip()[:5]
    return_time = str(intent.get("return_time") or "18:00").strip()[:5]

    raw_groups = args.get("car_group_types")
    car_group_types: List[str] = []
    if isinstance(raw_groups, list):
        car_group_types = [str(g).strip().upper() for g in raw_groups if isinstance(g, str) and g.strip()]

    query = str(args.get("query") or "").strip()
    query_low = query.lower()

    vehicle_type = int(intent.get("vehicle_type") or 1)
    if (
        (car_group_types == ["VAN"])
        or any(k in query_low for k in ("sprinter", "crafter", "transporter", "box van", "cargo", "iveco", "evito", "moving van"))
    ):
        vehicle_type = 2
    elif car_group_types and all(g != "VAN" for g in car_group_types):
        vehicle_type = 1

    is_fast_mock = s.get("mode") != "live_sixt_stage"
    search_body: Dict[str, Any] = {
        "pickup_location": pickup_loc,
        "return_location": pickup_loc,
        "pickup_date": pickup_date,
        "return_date": return_date,
        "pickup_time": pickup_time,
        "return_time": return_time,
        "vehicle_type": vehicle_type,
        "fast_mock": is_fast_mock,
        "page": 1,
    }
    if car_group_types:
        search_body["car_group_types"] = car_group_types
    if args.get("electric_only") is True:
        search_body["electric_only"] = True
    if args.get("transmission") in ("automatic", "manual"):
        search_body["transmission"] = args["transmission"]
    if isinstance(args.get("min_passengers"), int) and args["min_passengers"] > 0:
        search_body["min_passengers"] = int(args["min_passengers"])
    if isinstance(args.get("min_bags"), int) and args["min_bags"] > 0:
        search_body["min_bags"] = int(args["min_bags"])
    if isinstance(args.get("max_price"), (int, float)) and float(args["max_price"]) > 0:
        search_body["max_price"] = float(args["max_price"])
    if args.get("sort") in ("price_asc", "price_desc"):
        search_body["sort"] = args["sort"]

    res = car_search.search_cars(search_body)
    offers = list(res.get("offers") or [])
    omid = str(res.get("offer_matrix_id") or s.get("offer_matrix_id") or "")

    # Fetch page 2 as well if more results exist and we have a text query (or few matches)
    if res.get("has_more") and (query or len(offers) < 6):
        try:
            page2_body = dict(search_body)
            page2_body["page"] = 2
            if omid and not is_fast_mock:
                page2_body["offer_matrix_id"] = omid
            res2 = car_search.search_cars(page2_body)
            seen = {o["offer_id"] for o in offers if o.get("offer_id")}
            for o in res2.get("offers") or []:
                if o.get("offer_id") and o["offer_id"] not in seen:
                    offers.append(o)
                    seen.add(o["offer_id"])
        except Exception:
            pass

    note = ""
    filtered = offers
    if query:
        tokens = [t for t in re.split(r"[^a-z0-9äöüß]+", query_low) if t and t not in ("a", "an", "the", "car", "auto", "with")]
        if tokens:
            def _haystack(o: Dict[str, Any]) -> str:
                return (
                    f"{o.get('title', '')} {o.get('subtitle', '')} {o.get('transmission', '')} "
                    f"{'electric ev elektro' if o.get('is_electric') else ''} "
                    f"{o.get('passengers', 0)} seats {o.get('passengers', 0)}-seater"
                ).lower()

            exact = [o for o in offers if all(tok in _haystack(o) for tok in tokens)]
            if exact:
                filtered = exact
            else:
                partial = [o for o in offers if any(tok in _haystack(o) for tok in tokens)]
                if partial:
                    filtered = partial
                elif offers:
                    note = f"No exact match for '{query}'; showing closest available vehicles."

    # If strict filters returned zero offers, retry once without car_group_types so user still gets helpful options
    if not filtered and car_group_types:
        relaxed_body = dict(search_body)
        relaxed_body.pop("car_group_types", None)
        try:
            res_rel = car_search.search_cars(relaxed_body)
            filtered = list(res_rel.get("offers") or [])
            omid = str(res_rel.get("offer_matrix_id") or omid)
            if filtered:
                note = "Exact category unavailable; showing closest available vehicles."
        except Exception:
            pass

    if filtered:
        _merge_search_offers_into_session(s, filtered[:10], omid)
        sessions.update(session_id, s)

    top6 = [
        {
            "offer_id": o["offer_id"],
            "title": o["title"],
            "subtitle": o["subtitle"],
            "passengers": o["passengers"],
            "bags": o["bags"],
            "transmission": o["transmission"],
            "is_electric": o["is_electric"],
            "total_price": f"{float(o['base_price']):.2f} {o.get('currency', 'EUR')}",
        }
        for o in filtered[:6]
    ]
    out: Dict[str, Any] = {
        "ok": True,
        "station": res.get("pickup_station") or pickup_loc,
        "pickup_at": res.get("pickup_at") or f"{pickup_date} {pickup_time}",
        "return_at": res.get("return_at") or f"{return_date} {return_time}",
        "count": len(top6),
        "vehicles": top6,
    }
    if note:
        out["note"] = note
    return out


def _execute_swap_vehicle(
    session_id: str,
    args: Dict[str, Any],
    actions: List[str],
) -> Dict[str, Any]:
    offer_id = str(args.get("offer_id") or "").strip()
    if not offer_id:
        return {"ok": False, "error": "Missing offer_id"}

    s = orchestrator.swap_offer(session_id, offer_id)
    trip = serialize_trip_state(s)
    car_title = trip["vehicle"]["title"]
    actions.append(f"Swapped to {car_title}")
    return {
        "ok": True,
        "vehicle": {
            "offer_id": trip["vehicle"]["offer_id"],
            "title": car_title,
            "subtitle": trip["vehicle"]["subtitle"],
            "passengers": trip["vehicle"]["passengers"],
            "bags": trip["vehicle"]["bags"],
            "transmission": trip["vehicle"]["transmission"],
            "is_electric": trip["vehicle"]["is_electric"],
        },
        "total_price": trip["total_price"],
        "status": trip["status"],
        "mileage_plans": trip["mileage_plans"],
        "protections": trip["protections"],
        "addons": trip["addons"],
    }


def _find_label(items: List[Dict[str, Any]], key: str, value: str, label_keys: Tuple[str, ...]) -> str:
    val_norm = str(value).strip().upper()
    for item in items:
        if str(item.get(key) or "").strip().upper() == val_norm:
            for lk in label_keys:
                if item.get(lk):
                    return str(item[lk]).strip()
    return value


def _execute_configure_options(
    session_id: str,
    args: Dict[str, Any],
    actions: List[str],
) -> Dict[str, Any]:
    s = sessions.get(session_id)
    if not s:
        raise SessionNotFoundError("Unknown session_id")

    protection_id = str(args.get("protection_id") or "").strip() or None
    mileage_plan_number = str(args.get("mileage_plan_number") or "").strip() or None

    raw_adds = args.get("add_addon_codes") or []
    add_codes: List[str] = []
    if isinstance(raw_adds, list):
        for c in raw_adds:
            tok = str(c or "").strip().upper()
            if tok and tok not in add_codes:
                add_codes.append(tok)
    elif isinstance(raw_adds, str) and raw_adds.strip():
        add_codes.append(raw_adds.strip().upper())

    raw_rems = args.get("remove_addon_codes") or []
    rem_codes: List[str] = []
    if isinstance(raw_rems, list):
        for c in raw_rems:
            tok = str(c or "").strip().upper()
            if tok and tok not in rem_codes:
                rem_codes.append(tok)
    elif isinstance(raw_rems, str) and raw_rems.strip():
        rem_codes.append(raw_rems.strip().upper())

    if not any((protection_id, mileage_plan_number, add_codes, rem_codes)):
        return {"ok": False, "error": "No configuration options specified"}

    # Snapshot labels before mutation for crisp action pills
    avail_pkgs = list(s.get("available_packages") or [])
    avail_plans = list(s.get("available_mileage_plans") or [])
    avail_addons = list(s.get("available_addons") or [])

    # Confirmed session: allow AD-only cleanly
    if _norm_status(s) == "confirmed":
        if add_codes == ["AD"] and not protection_id and not mileage_plan_number and not rem_codes:
            s = orchestrator.configure_trip(session_id, add_charge_code="AD")
            actions.append("Added Additional driver")
            trip = serialize_trip_state(s)
            return {
                "ok": True,
                "status": trip["status"],
                "total_price": trip["total_price"],
                "addons": [a["label"] for a in trip["addons"] if a["selected"]],
            }
        raise ConflictStateError("Cannot modify options on an already confirmed reservation (only co-driver AD can be linked)")

    # Pair calls efficiently: first call carries protection + mileage + first add + first remove
    first_add = add_codes[0] if add_codes else None
    first_rem = rem_codes[0] if rem_codes else None
    s = orchestrator.configure_trip(
        session_id,
        mileage_plan_number=mileage_plan_number,
        protection_id=protection_id,
        add_charge_code=first_add,
        remove_charge_code=first_rem,
    )

    if protection_id:
        lbl = _find_label(avail_pkgs, "id", protection_id, ("name", "title", "label"))
        actions.append(f"Protection: {lbl}")
    if mileage_plan_number:
        lbl = _find_label(avail_plans, "plan_number", mileage_plan_number, ("title", "label", "name"))
        actions.append(f"Mileage: {lbl}")
    if first_add:
        lbl = _find_label(avail_addons, "charge_code", first_add, ("title", "name", "label"))
        actions.append(f"Added {lbl}")
    if first_rem:
        lbl = _find_label(avail_addons, "charge_code", first_rem, ("title", "name", "label"))
        actions.append(f"Removed {lbl}")

    # Apply any additional add/remove codes cleanly
    rest_adds = add_codes[1:]
    rest_rems = rem_codes[1:]
    max_rest = max(len(rest_adds), len(rest_rems))
    for i in range(max_rest):
        ac = rest_adds[i] if i < len(rest_adds) else None
        rc = rest_rems[i] if i < len(rest_rems) else None
        s = orchestrator.configure_trip(
            session_id,
            add_charge_code=ac,
            remove_charge_code=rc,
        )
        if ac:
            lbl = _find_label(avail_addons, "charge_code", ac, ("title", "name", "label"))
            actions.append(f"Added {lbl}")
        if rc:
            lbl = _find_label(avail_addons, "charge_code", rc, ("title", "name", "label"))
            actions.append(f"Removed {lbl}")

    trip = serialize_trip_state(s)
    selected_prot = next((p["label"] for p in trip["protections"] if p["selected"]), "")
    selected_mp = next((m["label"] for m in trip["mileage_plans"] if m["selected"]), "")
    selected_addons = [a["label"] for a in trip["addons"] if a["selected"]]
    return {
        "ok": True,
        "protection": selected_prot,
        "mileage_plan": selected_mp,
        "selected_addons": selected_addons,
        "total_price": trip["total_price"],
        "status": trip["status"],
        "mileage_plans": trip["mileage_plans"],
        "protections": trip["protections"],
        "addons": trip["addons"],
    }


def _resolve_live_branch_for_restage(pickup_query: str, vehicle_type: int) -> Dict[str, Any]:
    """Resolves a new pickup station via SuggestLocations -> SelectLocation for live re-staging."""
    clean_q = re.sub(r"^sixt\s+", "", str(pickup_query or "").strip(), flags=re.IGNORECASE).strip() or "Munich"
    sugg = mcp_client.call_tool(
        "SuggestLocations",
        {"query": clean_q, "vehicle_type": vehicle_type, "language": "en"},
        step_label="Copilot Re-Stage · SuggestLocations",
    )
    suggestions = sugg.get("suggestions") or []
    if not suggestions:
        raise LookupError(f"No SIXT branches found for '{pickup_query}'")

    sixt_branches = [
        item["location"]
        for item in suggestions
        if isinstance(item, dict) and item.get("location", {}).get("is_sixt_branch")
    ]
    if not sixt_branches:
        sixt_branches = [item["location"] for item in suggestions if isinstance(item, dict) and item.get("location")]
    branch = sixt_branches[0]
    location_id = branch["location_id"]

    selected_loc = mcp_client.call_tool(
        "SelectLocation",
        {"location_id": location_id, "vehicle_type": vehicle_type, "language": "en"},
        step_label="Copilot Re-Stage · SelectLocation",
    )
    loc_sel_id = selected_loc.get("location_selection_id")
    if not loc_sel_id:
        nearby = selected_loc.get("branches") or selected_loc.get("locations") or selected_loc.get("suggestions") or []
        fb_id = ""
        for entry in nearby:
            if not isinstance(entry, dict):
                continue
            cand = entry.get("location") if isinstance(entry.get("location"), dict) else entry
            if cand.get("location_id"):
                fb_id = str(cand["location_id"])
                break
        if not fb_id:
            raise SixtMCPError(f"Could not select SIXT branch for '{pickup_query}'")
        selected_loc = mcp_client.call_tool(
            "SelectLocation",
            {"location_id": fb_id, "vehicle_type": vehicle_type, "language": "en"},
            step_label="Copilot Re-Stage · SelectLocation (Branch)",
        )
        loc_sel_id = selected_loc.get("location_selection_id")
        if not loc_sel_id:
            raise SixtMCPError(f"Could not select SIXT branch for '{pickup_query}'")

    pos = selected_loc.get("position") or {}
    branch_name = str(selected_loc.get("title") or branch.get("title") or clean_q).strip()
    raw_oh = branch.get("opening_hours") or selected_loc.get("opening_hours")
    return {
        "location_id": location_id,
        "location_selection_id": str(loc_sel_id),
        "title": branch_name,
        "branch_name": branch_name,
        "formatted_address": selected_loc.get("formatted_address") or f"{branch_name}, Germany",
        "lat": float(pos["latitude"]) if pos.get("latitude") is not None else 48.1351,
        "lon": float(pos["longitude"]) if pos.get("longitude") is not None else 11.5820,
        "opening_hours": orchestrator._format_opening_hours(raw_oh),
        "raw_opening_hours": raw_oh,
        "bay_hint": f"{branch_name} · SIXT Express Bay",
    }


def _execute_update_trip_schedule(
    session_id: str,
    args: Dict[str, Any],
    actions: List[str],
) -> Dict[str, Any]:
    s = sessions.get(session_id)
    if not s:
        raise SessionNotFoundError("Unknown session_id")

    status = _norm_status(s)
    if status == "cancelled":
        raise ConflictStateError("Reservation has already been cancelled")

    new_p_date = _validate_date(args["pickup_date"], "pickup_date") if args.get("pickup_date") else None
    new_p_time = _format_hhmm(args["pickup_time"], "pickup_time") if args.get("pickup_time") else None
    new_r_date = _validate_date(args["return_date"], "return_date") if args.get("return_date") else None
    new_r_time = _format_hhmm(args["return_time"], "return_time") if args.get("return_time") else None
    new_loc = str(args.get("pickup_location") or "").strip() or None

    if not any((new_p_date, new_p_time, new_r_date, new_r_time, new_loc)):
        return {"ok": False, "error": "No schedule or location changes provided"}

    # Confirmed session -> delegate time shifts to self-healing flight_delay
    if status == "confirmed":
        parts: List[str] = []
        if new_p_date:
            parts.append(f"pickup date {new_p_date}")
        if new_p_time:
            parts.append(f"pickup time {new_p_time}")
        if new_r_date:
            parts.append(f"return date {new_r_date}")
        if new_r_time:
            parts.append(f"return time {new_r_time}")
        if new_loc:
            parts.append(f"station {new_loc}")
        detail = f"Schedule shift requested ({', '.join(parts)})"
        s = orchestrator.trigger_self_heal_v1(session_id, trigger="flight_delay", detail=detail)
        trip = serialize_trip_state(s)
        p_hhmm = trip["pickup_at"].split(" ")[-1]
        actions.append(f"Updated pickup to {p_hhmm}")
        return {
            "ok": True,
            "status": trip["status"],
            "reservation_id": trip["reservation_id"],
            "pickup_station": trip["pickup_station"],
            "pickup_at": trip["pickup_at"],
            "return_at": trip["return_at"],
            "vehicle": trip["vehicle"]["title"],
            "total_price": trip["total_price"],
        }

    # Staged session -> mutate intent copy & re-stage in-place preserving session_id, prefs, and addons
    old_intent = s.get("intent") or {}
    old_days = orchestrator._rental_days(old_intent)
    old_p_dt = datetime.strptime(
        f"{old_intent.get('pickup_date', date.today().isoformat())} {str(old_intent.get('pickup_time', '10:00'))[:5]}",
        "%Y-%m-%d %H:%M",
    )
    old_r_dt = datetime.strptime(
        f"{old_intent.get('return_date', (date.today() + timedelta(days=3)).isoformat())} {str(old_intent.get('return_time', '18:00'))[:5]}",
        "%Y-%m-%d %H:%M",
    )
    orig_delta = max(old_r_dt - old_p_dt, timedelta(hours=4))

    intent = copy.deepcopy(old_intent)
    if new_p_date:
        intent["pickup_date"] = new_p_date
    if new_p_time:
        intent["pickup_time"] = new_p_time
    if new_r_date:
        intent["return_date"] = new_r_date
    if new_r_time:
        intent["return_time"] = new_r_time

    cand_p_dt = datetime.strptime(f"{intent['pickup_date']} {intent['pickup_time'][:5]}", "%Y-%m-%d %H:%M")
    cand_r_dt = datetime.strptime(f"{intent['return_date']} {intent['return_time'][:5]}", "%Y-%m-%d %H:%M")
    if cand_r_dt <= cand_p_dt:
        # Preserve original rental duration cleanly when pickup moves past return
        cand_r_dt = cand_p_dt + orig_delta
        intent["return_date"] = cand_r_dt.strftime("%Y-%m-%d")
        intent["return_time"] = cand_r_dt.strftime("%H:%M")

    location_changed = False
    if new_loc:
        clean_loc = re.sub(r"^sixt\s+", "", new_loc, flags=re.IGNORECASE).strip() or new_loc
        cur_station = str((s.get("location") or {}).get("title") or intent.get("pickup_query") or "").strip()
        if clean_loc.lower() != cur_station.lower():
            location_changed = True
            intent["pickup_query"] = clean_loc

    active_addon_codes = [
        (str(a["charge_code"]), int(a.get("quantity") or 1))
        for a in ((s.get("summary") or {}).get("add_ons") or [])
        if a.get("charge_code")
    ]

    if s.get("mode") == "live_sixt_stage":
        new_location = (
            _resolve_live_branch_for_restage(intent["pickup_query"], int(intent.get("vehicle_type") or 1))
            if location_changed
            else copy.deepcopy(s.get("location") or {})
        )
        loc_sel_id = new_location["location_selection_id"]
        branch_name = str(new_location.get("branch_name") or new_location.get("title") or intent.get("pickup_query") or "")
        raw_oh = new_location.get("raw_opening_hours")

        offer_args: Dict[str, Any] = {
            "pickup_location_selection_id": loc_sel_id,
            "return_location_selection_id": loc_sel_id,
            "pickup_date": intent["pickup_date"],
            "return_date": intent["return_date"],
            "pickup_time": intent["pickup_time"],
            "return_time": intent["return_time"],
            "vehicle_type": int(intent.get("vehicle_type") or 1),
            "language": "en",
            "driver_age": int((intent.get("driver") or {}).get("age", 29)),
        }
        if intent.get("transmission") and offer_args["vehicle_type"] == 1:
            offer_args["transmission_type"] = intent["transmission"]

        offers_res: Dict[str, Any] = {"offers": []}
        offers_list: List[Dict[str, Any]] = []
        try:
            offers_res, offer_args = orchestrator._fetch_offers_with_relaxation(
                dict(offer_args),
                intent,
                raw_oh=raw_oh,
                step_label="Copilot Re-Stage · GetOffers",
            )
            offers_list = offers_res.get("offers") or []
        except SixtMCPError as branch_exc:
            if not orchestrator._is_branch_closed_error(branch_exc):
                raise
            offers_list = []

        if not offers_list and "airport" not in branch_name.lower():
            offers_res = orchestrator._select_open_airport_fallback(
                location_meta=new_location,
                base_offer_args=offer_args,
                intent=intent,
                step_prefix="Copilot Re-Stage",
            )
            offers_list = offers_res.get("offers") or []
        if not offers_list:
            raise SixtMCPError("No offers available for the requested dates or station")

        omid = offers_res["offer_matrix_id"]
        for o in offers_list:
            o["_matrix_id"] = omid

        prev_title = str(((s.get("summary") or {}).get("vehicle") or {}).get("title") or "").lower()
        same_car = next((o for o in offers_list if (o.get("title") or "").lower() == prev_title), None)
        picked_primary, picked_upgrade, picked_alts = orchestrator._pick_offers(offers_list, intent)
        primary_offer = same_car or picked_primary

        draft = orchestrator._configure_draft_booking(
            primary_offer.get("_matrix_id", omid),
            primary_offer["offer_id"],
            intent,
            override_addon_codes=active_addon_codes if active_addon_codes else None,
        )
        primary_compact = orchestrator._compact_offer(primary_offer)
        if isinstance(draft["summary"].get("vehicle"), dict) and not draft["summary"]["vehicle"].get("image") and primary_compact.get("image"):
            draft["summary"]["vehicle"]["image"] = primary_compact["image"]

        upgrade_compact = orchestrator._compact_offer(picked_upgrade) if picked_upgrade else None
        if upgrade_compact and picked_upgrade:
            upgrade_compact["offer_matrix_id"] = picked_upgrade.get("_matrix_id", omid)
        alternates_compact: List[Dict[str, Any]] = []
        for a in picked_alts:
            ca = orchestrator._compact_offer(a)
            ca["offer_matrix_id"] = a.get("_matrix_id", omid)
            alternates_compact.append(ca)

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
    else:
        # Fast-mock parity
        new_days = orchestrator._rental_days(intent)
        s["intent"] = intent
        s["summary"]["pickup_at"] = f"{intent['pickup_date']} {intent['pickup_time']}:00"
        s["summary"]["return_at"] = f"{intent['return_date']} {intent['return_time']}:00"
        if location_changed:
            station_name = intent["pickup_query"]
            loc_meta = s.setdefault("location", {})
            loc_meta["title"] = station_name
            loc_meta["branch_name"] = station_name
            loc_meta["bay_hint"] = f"{station_name} · SIXT Express Bay"
            s["summary"]["pickup_location"] = station_name
            s["summary"]["return_location"] = station_name
        # Scale offline base price proportionally if rental duration changed
        if old_days > 0 and new_days != old_days:
            cur_base = float(s.get("_offline_base_price") or 189.0)
            daily_rate = cur_base / float(old_days)
            orchestrator._recompute_offline_summary_pricing(s, base_vehicle_price=round(daily_rate * new_days, 2))
        else:
            orchestrator._recompute_offline_summary_pricing(s)

    orchestrator._sync_catalog_selections(s)
    s["world_intel"] = orchestrator._refine_world_intel_with_mcp(
        s.get("world_intel") or {},
        s["intent"],
        s.get("available_mileage_plans") or [],
        s["summary"],
    )
    sessions.update(session_id, s)

    trip = serialize_trip_state(s)
    if location_changed:
        actions.append(f"Station: {trip['pickup_station']}")
    if new_p_time and not new_p_date and not new_r_date:
        actions.append(f"Updated pickup to {intent['pickup_time']}")
    elif new_r_time and not new_p_date and not new_r_date and not new_p_time:
        actions.append(f"Updated return to {intent['return_time']}")
    elif new_p_date or new_r_date or new_p_time or new_r_time:
        actions.append(f"Updated schedule ({intent['pickup_date']} {intent['pickup_time']})")

    return {
        "ok": True,
        "status": trip["status"],
        "pickup_station": trip["pickup_station"],
        "pickup_at": trip["pickup_at"],
        "return_at": trip["return_at"],
        "vehicle": trip["vehicle"]["title"],
        "total_price": trip["total_price"],
        "mileage_plans": trip["mileage_plans"],
        "protections": trip["protections"],
        "addons": trip["addons"],
    }


def _execute_confirm_booking(
    session_id: str,
    args: Dict[str, Any],
    actions: List[str],
) -> Dict[str, Any]:
    sms_opt_in = args.get("sms_opt_in", True)
    if not isinstance(sms_opt_in, bool):
        sms_opt_in = True
    s = orchestrator.confirm_booking(session_id, sms_opt_in=sms_opt_in)
    trip = serialize_trip_state(s)
    actions.append("Confirmed booking")
    return {
        "ok": True,
        "status": trip["status"],
        "reservation_id": trip["reservation_id"],
        "vehicle": trip["vehicle"]["title"],
        "total_price": trip["total_price"],
        "pickup_station": trip["pickup_station"],
        "pickup_at": trip["pickup_at"],
        "digital_key": trip["digital_key"],
    }


def _execute_handle_disruption(
    session_id: str,
    args: Dict[str, Any],
    actions: List[str],
) -> Dict[str, Any]:
    trigger = str(args.get("trigger") or "").strip()
    detail = str(args.get("detail") or "").strip()
    s = orchestrator.trigger_self_heal_v1(session_id, trigger=trigger, detail=detail)
    trip = serialize_trip_state(s)

    pill_map = {
        "flight_delay": "Shifted for flight delay",
        "traffic_jam": "Extended return +1h",
        "weather_alert": "Weather alert adjusted",
        "geofence_arrival": "Express bay activated",
    }
    actions.append(pill_map.get(trigger, f"Handled {trigger}"))
    return {
        "ok": True,
        "status": trip["status"],
        "reservation_id": trip["reservation_id"],
        "pickup_at": trip["pickup_at"],
        "return_at": trip["return_at"],
        "total_price": trip["total_price"],
        "last_heal_summary": trip["last_heal_summary"],
        "digital_key": trip["digital_key"],
    }


def _execute_cancel_booking(
    session_id: str,
    args: Dict[str, Any],
    actions: List[str],
) -> Dict[str, Any]:
    confirm = bool(args.get("confirm", False))
    if confirm:
        s = orchestrator.cancel_confirm(session_id)
        actions.append("Cancelled booking")
    else:
        s = orchestrator.cancel_preview(session_id)
        actions.append("Checked cancel fee")
    trip = serialize_trip_state(s)
    return {
        "ok": True,
        "confirmed_cancellation": confirm,
        "status": trip["status"],
        "reservation_id": trip["reservation_id"],
        "cancel_fee": trip["cancel_fee"],
    }


def _dispatch_tool(
    session_id: str,
    fn_name: str,
    fn_args: Dict[str, Any],
    actions: List[str],
) -> Dict[str, Any]:
    """Dispatches one LLM tool call cleanly, preserving ConflictStateError on cancelled sessions."""
    s_before = sessions.get(session_id)
    if not s_before:
        raise SessionNotFoundError("Unknown session_id")
    if _norm_status(s_before) == "cancelled":
        raise ConflictStateError("Reservation has already been cancelled")

    try:
        if fn_name == "search_fleet":
            return _execute_search_fleet(session_id, fn_args)
        if fn_name == "swap_vehicle":
            return _execute_swap_vehicle(session_id, fn_args, actions)
        if fn_name == "configure_options":
            return _execute_configure_options(session_id, fn_args, actions)
        if fn_name == "update_trip_schedule":
            return _execute_update_trip_schedule(session_id, fn_args, actions)
        if fn_name == "confirm_booking":
            return _execute_confirm_booking(session_id, fn_args, actions)
        if fn_name == "handle_disruption":
            return _execute_handle_disruption(session_id, fn_args, actions)
        if fn_name == "cancel_booking":
            return _execute_cancel_booking(session_id, fn_args, actions)
        return {"ok": False, "error": f"Unknown tool: {fn_name}"}
    except ConflictStateError as exc:
        s_now = sessions.get(session_id)
        if s_now and _norm_status(s_now) == "cancelled":
            raise
        return {"ok": False, "error": str(exc)}
    except (ValueError, LookupError, SixtMCPError) as exc:
        return {"ok": False, "error": str(exc)}


def _synthesize_fallback_reply(s: Dict[str, Any], actions: List[str], user_text: str) -> str:
    """Synthesizes a crisp natural reply if the LLM returned empty text after tool calls."""
    trip = serialize_trip_state(s)
    veh_title = trip["vehicle"]["title"] or "your vehicle"
    total_price = trip["total_price"]

    if actions:
        deduped = list(dict.fromkeys(actions))
        summary = ", ".join(deduped)
        if trip["status"] == "cancelled":
            return f"Done: {summary}. Your reservation has been cancelled."
        if trip["status"] == "confirmed":
            return f"All set: {summary}. Your {veh_title} is confirmed at {total_price}."
        return f"All set: {summary}. Your {veh_title} is now {total_price} total."

    return orchestrator._answer_copilot_question(s, user_text)


# ============================================================
# Public Entry Point
# ============================================================


def run_copilot_turn(session_id: str, user_message: str) -> Dict[str, Any]:
    """Runs one multi-turn tool-calling Copilot turn and returns {reply, actions, trip}."""
    s = sessions.get(session_id)
    if not s:
        raise SessionNotFoundError("Unknown session_id")

    with sessions.lock_for(session_id):
        s = sessions.get(session_id)
        if not s:
            raise SessionNotFoundError("Unknown session_id")
        if _norm_status(s) == "cancelled":
            raise ConflictStateError("Reservation has already been cancelled")

        user_text = (user_message or "").strip()
        if not user_text:
            trip = serialize_trip_state(s)
            return {"reply": trip["spoken_reply"], "actions": [], "trip": trip}

        # Graceful offline fallback if no LLM API key is configured at all
        if not settings.has_llm_key:
            s = orchestrator.copilot_converse(session_id, user_text)
            trip = serialize_trip_state(s)
            return {"reply": trip["spoken_reply"], "actions": [], "trip": trip}

        history: List[Dict[str, Any]] = s.setdefault("copilot_llm_messages", [])
        trimmed_history = [
            {"role": m["role"], "content": m["content"]}
            for m in history[-(MAX_HISTORY_TURNS * 2) :]
            if isinstance(m, dict) and m.get("role") in ("user", "assistant") and m.get("content")
        ]

        system_prompt = _build_system_prompt(s)
        working_messages: List[Dict[str, Any]] = [
            {"role": "system", "content": system_prompt},
            *trimmed_history,
            {"role": "user", "content": user_text},
        ]

        actions: List[str] = []
        final_reply = ""
        started = time.time()

        for round_idx in range(MAX_TOOL_ROUNDS):
            msg = llm_client.chat_tools(
                messages=working_messages,
                tools=COPILOT_TOOLS,
                tool_choice="auto",
                temperature=0.25,
                max_tokens=600,
                timeout=30.0,
            )
            if msg is None:
                break

            tool_calls = msg.get("tool_calls") or []
            content = str(msg.get("content") or "").strip()

            if not tool_calls:
                final_reply = content
                break

            assistant_tool_msg: Dict[str, Any] = {
                "role": "assistant",
                "content": content,
                "tool_calls": tool_calls,
            }
            working_messages.append(assistant_tool_msg)

            for tc in tool_calls:
                if not isinstance(tc, dict):
                    continue
                tc_id = str(tc.get("id") or f"call_{round_idx}")
                fn = tc.get("function") if isinstance(tc.get("function"), dict) else {}
                fn_name = str(fn.get("name") or "").strip()
                raw_args = fn.get("arguments")
                if isinstance(raw_args, dict):
                    parsed_args = raw_args
                elif isinstance(raw_args, str) and raw_args.strip():
                    try:
                        parsed_args = json.loads(raw_args)
                        if not isinstance(parsed_args, dict):
                            parsed_args = {}
                    except json.JSONDecodeError:
                        parsed_args = {}
                else:
                    parsed_args = {}

                tool_result = _dispatch_tool(session_id, fn_name, parsed_args, actions)
                working_messages.append(
                    {
                        "role": "tool",
                        "tool_call_id": tc_id,
                        "name": fn_name,
                        "content": json.dumps(tool_result, ensure_ascii=False),
                    }
                )

            s = sessions.get(session_id) or s

        s = sessions.get(session_id) or s
        deduped_actions = list(dict.fromkeys(actions))

        cleaned_reply = _clean_reply_prose(final_reply)
        if not cleaned_reply:
            cleaned_reply = _clean_reply_prose(_synthesize_fallback_reply(s, deduped_actions, user_text))

        spoken_reply = sanitize_spoken_reply(cleaned_reply, max_words=42)
        s["spoken_reply"] = spoken_reply

        # Maintain concise rolling history (last 16 turns, zero bloated raw tool dumps)
        assistant_history_text = (
            f"[Actions: {', '.join(deduped_actions)}] {cleaned_reply}" if deduped_actions else cleaned_reply
        )
        history = s.setdefault("copilot_llm_messages", [])
        history.append({"role": "user", "content": user_text})
        history.append({"role": "assistant", "content": assistant_history_text})
        if len(history) > MAX_HISTORY_TURNS * 2:
            s["copilot_llm_messages"] = history[-(MAX_HISTORY_TURNS * 2) :]

        # Keep copilot_history synchronized
        cop_hist = s.setdefault("copilot_history", [])
        now_ts = time.time()
        cop_hist.append({"role": "user", "text": user_text, "ts": now_ts})
        cop_hist.append({"role": "assistant", "text": cleaned_reply, "ts": now_ts})

        sessions.update(session_id, s)

        event_bus.emit(
            "copilot_agent_turn",
            {
                "session_id": session_id,
                "actions": deduped_actions,
                "latency_ms": int((time.time() - started) * 1000),
            },
        )

        trip = serialize_trip_state(s)
        return {
            "reply": cleaned_reply,
            "actions": deduped_actions,
            "trip": trip,
        }
