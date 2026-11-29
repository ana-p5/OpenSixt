"""Direct REST car search by filters (fast_mock + live SIXT Stage MCP).

Provides a classical REST interface over SIXT Stage MCP Steps 1-3
(SuggestLocations -> SelectLocation -> GetOffers) without creating a draft
booking or requiring the client to speak MCP directly.
"""

from __future__ import annotations

import re
import threading
import time
from datetime import date, datetime, timedelta
from typing import Any, Dict, List, Optional, Tuple

from . import orchestrator
from .mcp_client import SixtMCPError, mcp_client
from .v1_serializer import build_vehicle_offer

# Live verified SIXT CDN prefixes (cars use /sideview/, trucks/vans use direct /user_upload/)
_SIXT_CAR_CDN = "https://www.sixt.com/fileadmin2/files/global/sideview/user_upload/fleet/png/1050x600"
_SIXT_TRUCK_CDN = "https://www.sixt.com/fileadmin2/files/global/user_upload/fleet/png/1050x600"
_SIXT_CDN = _SIXT_CAR_CDN

_DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
_TIME_RE = re.compile(r"^\d{2}:\d{2}$")
_VALID_TRANSMISSIONS = frozenset({"", "automatic", "manual"})
_VALID_SORTS = frozenset({"", "price_asc", "price_desc"})
_VALID_VEHICLE_TYPES = frozenset({0, 1, 2})

_LOC_CACHE_LOCK = threading.Lock()
_LOC_CACHE: Dict[Tuple[str, int, str], Tuple[float, Dict[str, Any]]] = {}
_LOC_CACHE_TTL_SECONDS = 600.0
_LOC_CACHE_MAX_ENTRIES = 256

_MOCK_PAGE_SIZE = 8


# Rich deterministic catalog for fast_mock=True covering SUVs, sedans, wagons,
# convertibles, EVs, hatchbacks, manuals, and vans/trucks (vehicle_type=2).
# All image_url values are verified HTTP 200 OK PNGs from SIXT's live fleet CDN.
_FAST_MOCK_CATALOG: Tuple[Dict[str, Any], ...] = (
    {
        "offer_id": "FM-CAR-01",
        "title": "Fiat 500",
        "subtitle": "Hatchback · Manual",
        "group_type": "HATCHBACK",
        "vehicle_type": 1,
        "transmission": "Manual",
        "passengers": 4,
        "bags": 1,
        "is_electric": False,
        "has_navigation": False,
        "daily_rate": 29.0,
        "image_url": f"{_SIXT_CAR_CDN}/fiat-500-hatch-2d-white-2023-JV.png",
    },
    {
        "offer_id": "FM-CAR-02",
        "title": "VW Golf",
        "subtitle": "Compact Hatchback · Manual",
        "group_type": "HATCHBACK",
        "vehicle_type": 1,
        "transmission": "Manual",
        "passengers": 5,
        "bags": 2,
        "is_electric": False,
        "has_navigation": True,
        "daily_rate": 38.0,
        "image_url": f"{_SIXT_CAR_CDN}/vw-golf-5d-grey-2024.png",
    },
    {
        "offer_id": "FM-CAR-03",
        "title": "BMW 1 Series",
        "subtitle": "Compact Sedan · Automatic",
        "group_type": "SMALL_SEDAN",
        "vehicle_type": 1,
        "transmission": "Automatic",
        "passengers": 5,
        "bags": 2,
        "is_electric": False,
        "has_navigation": True,
        "daily_rate": 46.0,
        "image_url": f"{_SIXT_CAR_CDN}/seat-ibiza-hatch-4d-grey-2021-JV.png",
    },
    {
        "offer_id": "FM-CAR-04",
        "title": "BMW 3 Series Touring",
        "subtitle": "Station Wagon · Automatic",
        "group_type": "STATION_WAGON",
        "vehicle_type": 1,
        "transmission": "Automatic",
        "passengers": 5,
        "bags": 4,
        "is_electric": False,
        "has_navigation": True,
        "daily_rate": 63.0,
        "image_url": f"{_SIXT_CAR_CDN}/bmw-5-touring-stw-black-2024.png",
    },
    {
        "offer_id": "FM-CAR-05",
        "title": "BMW iX1 xDrive30",
        "subtitle": "Electric SUV · Automatic",
        "group_type": "SUV",
        "vehicle_type": 1,
        "transmission": "Automatic",
        "passengers": 5,
        "bags": 4,
        "is_electric": True,
        "has_navigation": True,
        "daily_rate": 68.0,
        "image_url": f"{_SIXT_CAR_CDN}/bmw-ix1-suv-silver-2023.png",
    },
    {
        "offer_id": "FM-CAR-06",
        "title": "BMW X3 xDrive",
        "subtitle": "SUV · Automatic",
        "group_type": "SUV",
        "vehicle_type": 1,
        "transmission": "Automatic",
        "passengers": 5,
        "bags": 4,
        "is_electric": False,
        "has_navigation": True,
        "daily_rate": 71.5,
        "image_url": f"{_SIXT_CAR_CDN}/bmw-ix1-suv-silver-2023.png",
    },
    {
        "offer_id": "FM-CAR-07",
        "title": "BMW i4 eDrive40",
        "subtitle": "Electric Gran Coupe · Automatic",
        "group_type": "PREMIUM_ELECTRIC_CAR",
        "vehicle_type": 1,
        "transmission": "Automatic",
        "passengers": 5,
        "bags": 3,
        "is_electric": True,
        "has_navigation": True,
        "daily_rate": 78.0,
        "image_url": f"{_SIXT_CAR_CDN}/bmw-i4-4d-white-2023.png",
    },
    {
        "offer_id": "FM-CAR-08",
        "title": "Audi Q5 quattro",
        "subtitle": "Premium SUV · Automatic",
        "group_type": "PREMIUM_SUV",
        "vehicle_type": 1,
        "transmission": "Automatic",
        "passengers": 5,
        "bags": 4,
        "is_electric": False,
        "has_navigation": True,
        "daily_rate": 79.0,
        "image_url": f"{_SIXT_CAR_CDN}/audi-q2-suv-silver-2021.png",
    },
    {
        "offer_id": "FM-CAR-09",
        "title": "VW Multivan 7-Seater",
        "subtitle": "Full-Size MPV · Automatic",
        "group_type": "MINI_VAN",
        "vehicle_type": 1,
        "transmission": "Automatic",
        "passengers": 7,
        "bags": 5,
        "is_electric": False,
        "has_navigation": True,
        "daily_rate": 82.0,
        "image_url": f"{_SIXT_CAR_CDN}/vw-touran-van-grey-2021.png",
    },
    {
        "offer_id": "FM-CAR-10",
        "title": "BMW Z4 Roadster",
        "subtitle": "Convertible · Automatic",
        "group_type": "CONVERTIBLE",
        "vehicle_type": 1,
        "transmission": "Automatic",
        "passengers": 2,
        "bags": 2,
        "is_electric": False,
        "has_navigation": True,
        "daily_rate": 89.0,
        "image_url": f"{_SIXT_CAR_CDN}/bmw-2er-cabrio-2d-weiss-offen-2017.png",
    },
    {
        "offer_id": "FM-CAR-11",
        "title": "BMW 5 Series Sedan",
        "subtitle": "Luxury Sedan · Automatic",
        "group_type": "LUXURY_SEDAN",
        "vehicle_type": 1,
        "transmission": "Automatic",
        "passengers": 5,
        "bags": 4,
        "is_electric": False,
        "has_navigation": True,
        "daily_rate": 96.0,
        "image_url": f"{_SIXT_CAR_CDN}/bmw-5-sedan-4d-grey-2024-JV.png",
    },
    {
        "offer_id": "FM-CAR-12",
        "title": "BMW X5 xDrive",
        "subtitle": "Full-Size SUV · Automatic",
        "group_type": "FULL_SIZE_SUV",
        "vehicle_type": 1,
        "transmission": "Automatic",
        "passengers": 5,
        "bags": 5,
        "is_electric": False,
        "has_navigation": True,
        "daily_rate": 105.0,
        "image_url": f"{_SIXT_CAR_CDN}/bmw-x7-m60-suv-grey-2025.png",
    },
    {
        "offer_id": "FM-CAR-13",
        "title": "Porsche Cayenne",
        "subtitle": "Luxury SUV · Automatic",
        "group_type": "LUXURY_SUV",
        "vehicle_type": 1,
        "transmission": "Automatic",
        "passengers": 5,
        "bags": 5,
        "is_electric": False,
        "has_navigation": True,
        "daily_rate": 119.0,
        "image_url": f"{_SIXT_CAR_CDN}/bmw-x7-m60-suv-grey-2025.png",
    },
    {
        "offer_id": "FM-CAR-14",
        "title": "Porsche Taycan",
        "subtitle": "Electric Luxury Sedan · Automatic",
        "group_type": "LUXURY_ELECTRIC_CAR",
        "vehicle_type": 1,
        "transmission": "Automatic",
        "passengers": 4,
        "bags": 3,
        "is_electric": True,
        "has_navigation": True,
        "daily_rate": 135.0,
        "image_url": f"{_SIXT_CAR_CDN}/audi-a6-etron-sportback-silver-2025.png",
    },
    {
        "offer_id": "FM-CAR-15",
        "title": "Porsche 911 Cabrio",
        "subtitle": "Luxury Convertible · Automatic",
        "group_type": "LUXURY_CONVERTIBLE",
        "vehicle_type": 1,
        "transmission": "Automatic",
        "passengers": 2,
        "bags": 2,
        "is_electric": False,
        "has_navigation": True,
        "daily_rate": 165.0,
        "image_url": f"{_SIXT_CAR_CDN}/bmw-8-convertible-2d-black-2023-JV.png",
    },
    # Commercial vans / trucks (vehicle_type == 2)
    {
        "offer_id": "FM-VAN-01",
        "title": "VW Transporter",
        "subtitle": "Compact Van · Automatic",
        "group_type": "MINI_VAN",
        "vehicle_type": 2,
        "transmission": "Automatic",
        "passengers": 3,
        "bags": 4,
        "is_electric": False,
        "has_navigation": True,
        "daily_rate": 54.0,
        "image_url": f"{_SIXT_TRUCK_CDN}/vw-transporter-cargo-white-2026-sx.png",
    },
    {
        "offer_id": "FM-VAN-02",
        "title": "Mercedes-Benz eVito",
        "subtitle": "Electric Cargo Van · Automatic",
        "group_type": "VAN",
        "vehicle_type": 2,
        "transmission": "Automatic",
        "passengers": 3,
        "bags": 5,
        "is_electric": True,
        "has_navigation": True,
        "daily_rate": 62.0,
        "image_url": f"{_SIXT_TRUCK_CDN}/vw-id-buzz-van-white-2023-sx.png",
    },
    {
        "offer_id": "FM-VAN-03",
        "title": "VW Crafter Cargo",
        "subtitle": "Cargo Van · Manual",
        "group_type": "VAN",
        "vehicle_type": 2,
        "transmission": "Manual",
        "passengers": 3,
        "bags": 6,
        "is_electric": False,
        "has_navigation": False,
        "daily_rate": 66.0,
        "image_url": f"{_SIXT_TRUCK_CDN}/vw-crafter-kasten-short-high-white-2019-sx.png",
    },
    {
        "offer_id": "FM-VAN-04",
        "title": "Mercedes-Benz Sprinter",
        "subtitle": "Cargo Van · Automatic",
        "group_type": "VAN",
        "vehicle_type": 2,
        "transmission": "Automatic",
        "passengers": 3,
        "bags": 6,
        "is_electric": False,
        "has_navigation": True,
        "daily_rate": 72.0,
        "image_url": f"{_SIXT_TRUCK_CDN}/mb-sprinter-box-silver-sx-2021.png",
    },
    {
        "offer_id": "FM-VAN-05",
        "title": "Iveco Daily Box Van",
        "subtitle": "Box Van · Tail Lift",
        "group_type": "VAN",
        "vehicle_type": 2,
        "transmission": "Automatic",
        "passengers": 3,
        "bags": 8,
        "is_electric": False,
        "has_navigation": True,
        "daily_rate": 94.0,
        "image_url": f"{_SIXT_TRUCK_CDN}/iveco-daily-koffer70-weiss-2019-sx.png",
    },
)


def _opt_str(body: Dict[str, Any], key: str, default: str = "") -> str:
    if key not in body or body[key] is None:
        return default
    val = body[key]
    if not isinstance(val, str):
        raise ValueError(f"{key} must be a string")
    return val.strip()


def _opt_bool(body: Dict[str, Any], key: str, default: bool = False) -> bool:
    if key not in body or body[key] is None:
        return default
    val = body[key]
    if not isinstance(val, bool):
        raise ValueError(f"{key} must be a boolean")
    return val


def _opt_int(body: Dict[str, Any], key: str, default: int = 0) -> int:
    if key not in body or body[key] is None:
        return default
    val = body[key]
    if isinstance(val, bool) or not isinstance(val, int):
        raise ValueError(f"{key} must be an integer")
    return val


def _opt_number(body: Dict[str, Any], key: str, default: float = 0.0) -> float:
    if key not in body or body[key] is None:
        return default
    val = body[key]
    if isinstance(val, bool) or not isinstance(val, (int, float)):
        raise ValueError(f"{key} must be a number")
    return float(val)


def _validate_iso_date(raw: str, field_name: str) -> date:
    if not _DATE_RE.match(raw):
        raise ValueError(f"{field_name} must match YYYY-MM-DD, got {raw!r}")
    try:
        return date.fromisoformat(raw)
    except ValueError as exc:
        raise ValueError(f"{field_name} is not a valid calendar date: {raw!r}") from exc


def _validate_hhmm(raw: str, field_name: str) -> str:
    if not _TIME_RE.match(raw):
        raise ValueError(f"{field_name} must match HH:MM, got {raw!r}")
    try:
        datetime.strptime(raw, "%H:%M")
    except ValueError as exc:
        raise ValueError(f"{field_name} is not a valid 24h time: {raw!r}") from exc
    return raw


def _parse_bool_query(raw: str, field_name: str) -> bool:
    low = raw.strip().lower()
    if low in ("true", "1", "yes"):
        return True
    if low in ("false", "0", "no", ""):
        return False
    raise ValueError(f"{field_name} must be a boolean ('true' or 'false'), got {raw!r}")


def _parse_int_query(raw: str, field_name: str) -> int:
    text = raw.strip()
    if not text:
        return 0
    try:
        return int(text)
    except ValueError as exc:
        raise ValueError(f"{field_name} must be an integer, got {raw!r}") from exc


def _parse_float_query(raw: str, field_name: str) -> float:
    text = raw.strip()
    if not text:
        return 0.0
    try:
        return float(text)
    except ValueError as exc:
        raise ValueError(f"{field_name} must be a number, got {raw!r}") from exc


def parse_car_search_query_params(query_params: Dict[str, List[str]]) -> Dict[str, Any]:
    """Converts URL query parameters from GET /v1/cars into a CarSearchRequest dict."""
    body: Dict[str, Any] = {}

    def _first(name: str) -> Optional[str]:
        vals = query_params.get(name)
        if not vals:
            return None
        return vals[0]

    for key in (
        "pickup_location",
        "return_location",
        "pickup_date",
        "return_date",
        "pickup_time",
        "return_time",
        "transmission",
        "sort",
        "language",
        "offer_matrix_id",
    ):
        v = _first(key)
        if v is not None:
            body[key] = v

    for key in ("electric_only", "has_navigation", "fast_mock"):
        v = _first(key)
        if v is not None:
            body[key] = _parse_bool_query(v, key)

    for key in ("vehicle_type", "min_passengers", "min_bags", "driver_age", "page"):
        v = _first(key)
        if v is not None:
            body[key] = _parse_int_query(v, key)

    v_max = _first("max_price")
    if v_max is not None:
        body["max_price"] = _parse_float_query(v_max, "max_price")

    raw_groups = query_params.get("car_group_types")
    if raw_groups:
        groups: List[str] = []
        for entry in raw_groups:
            for part in entry.split(","):
                tok = part.strip()
                if tok:
                    groups.append(tok)
        body["car_group_types"] = groups

    return body


def validate_car_search_request(body: Dict[str, Any]) -> Dict[str, Any]:
    """Strictly validates and normalizes a CarSearchRequest payload."""
    if not isinstance(body, dict):
        raise ValueError("Request body must be a JSON object")

    pickup_location = _opt_str(body, "pickup_location") or "Munich Airport"
    return_location = _opt_str(body, "return_location") or pickup_location

    default_p = date.today() + timedelta(days=5)
    raw_p_date = _opt_str(body, "pickup_date")
    p_date_obj = _validate_iso_date(raw_p_date, "pickup_date") if raw_p_date else default_p

    raw_r_date = _opt_str(body, "return_date")
    r_date_obj = _validate_iso_date(raw_r_date, "return_date") if raw_r_date else (p_date_obj + timedelta(days=3))
    if r_date_obj < p_date_obj:
        raise ValueError("return_date must be on or after pickup_date")

    raw_p_time = _opt_str(body, "pickup_time")
    pickup_time = _validate_hhmm(raw_p_time, "pickup_time") if raw_p_time else "10:00"

    raw_r_time = _opt_str(body, "return_time")
    return_time = _validate_hhmm(raw_r_time, "return_time") if raw_r_time else "18:00"

    if r_date_obj == p_date_obj and return_time <= pickup_time:
        raise ValueError("return_time must be after pickup_time when pickup_date equals return_date")

    vehicle_type = _opt_int(body, "vehicle_type", default=1)
    if vehicle_type not in _VALID_VEHICLE_TYPES:
        raise ValueError("vehicle_type must be 1 (car) or 2 (truck/van)")
    if vehicle_type == 0:
        vehicle_type = 1

    transmission = _opt_str(body, "transmission").lower()
    if transmission not in _VALID_TRANSMISSIONS:
        raise ValueError("transmission must be '', 'automatic', or 'manual'")

    electric_only = _opt_bool(body, "electric_only", default=False)
    has_navigation = _opt_bool(body, "has_navigation", default=False)

    min_passengers = _opt_int(body, "min_passengers", default=0)
    if min_passengers < 0:
        raise ValueError("min_passengers must be >= 0")

    min_bags = _opt_int(body, "min_bags", default=0)
    if min_bags < 0:
        raise ValueError("min_bags must be >= 0")

    raw_groups = body.get("car_group_types", [])
    if raw_groups is None:
        raw_groups = []
    if not isinstance(raw_groups, list):
        raise ValueError("car_group_types must be a list of strings")
    car_group_types: List[str] = []
    for idx, g in enumerate(raw_groups):
        if not isinstance(g, str):
            raise ValueError(f"car_group_types[{idx}] must be a string")
        cleaned = g.strip().upper()
        if cleaned and cleaned not in car_group_types:
            car_group_types.append(cleaned)

    max_price = _opt_number(body, "max_price", default=0.0)
    if max_price < 0:
        raise ValueError("max_price must be >= 0")

    sort = _opt_str(body, "sort").lower()
    if sort not in _VALID_SORTS:
        raise ValueError("sort must be '', 'price_asc', or 'price_desc'")

    driver_age = _opt_int(body, "driver_age", default=29)
    if driver_age == 0:
        driver_age = 29
    elif driver_age < 18 or driver_age > 100:
        raise ValueError("driver_age must be 0 (default) or between 18 and 100")

    language = _opt_str(body, "language") or "en"

    page = _opt_int(body, "page", default=1)
    if page < 0:
        raise ValueError("page must be >= 1 (or 0 for default page 1)")
    if page == 0:
        page = 1

    offer_matrix_id = _opt_str(body, "offer_matrix_id")
    fast_mock = _opt_bool(body, "fast_mock", default=False)

    return {
        "pickup_location": pickup_location,
        "return_location": return_location,
        "pickup_date": p_date_obj.isoformat(),
        "return_date": r_date_obj.isoformat(),
        "pickup_time": pickup_time,
        "return_time": return_time,
        "vehicle_type": vehicle_type,
        "transmission": transmission,
        "electric_only": electric_only,
        "has_navigation": has_navigation,
        "min_passengers": min_passengers,
        "min_bags": min_bags,
        "car_group_types": car_group_types,
        "max_price": max_price,
        "sort": sort,
        "driver_age": driver_age,
        "language": language,
        "page": page,
        "offer_matrix_id": offer_matrix_id,
        "fast_mock": fast_mock,
    }


def _rental_days(pickup_date: str, return_date: str, pickup_time: str, return_time: str) -> int:
    p_d = date.fromisoformat(pickup_date)
    r_d = date.fromisoformat(return_date)
    days = max(1, (r_d - p_d).days)
    if return_time > pickup_time:
        days += 1
    return max(1, days)


def _matches_group(item_group: str, requested_groups: List[str]) -> bool:
    if not requested_groups:
        return True
    ig = item_group.upper()
    for rg in requested_groups:
        if ig == rg or rg in ig:
            return True
    return False


def _search_fast_mock(req: Dict[str, Any]) -> Dict[str, Any]:
    days = _rental_days(req["pickup_date"], req["return_date"], req["pickup_time"], req["return_time"])
    matched: List[Dict[str, Any]] = []

    for item in _FAST_MOCK_CATALOG:
        if item["vehicle_type"] != req["vehicle_type"]:
            continue
        if req["transmission"] and item["transmission"].lower() != req["transmission"]:
            continue
        if req["electric_only"] and not item["is_electric"]:
            continue
        if req["has_navigation"] and not item["has_navigation"]:
            continue
        if req["min_passengers"] > 0 and item["passengers"] < req["min_passengers"]:
            continue
        if req["min_bags"] > 0 and item["bags"] < req["min_bags"]:
            continue
        if req["car_group_types"] and not _matches_group(item["group_type"], req["car_group_types"]):
            continue

        total = round(float(item["daily_rate"]) * days, 2)
        if req["max_price"] > 0 and total > req["max_price"]:
            continue

        matched.append(
            build_vehicle_offer(
                {
                    "offer_id": item["offer_id"],
                    "title": item["title"],
                    "subtitle": item["subtitle"],
                    "image_url": item["image_url"],
                    "transmission": item["transmission"],
                    "passengers": item["passengers"],
                    "bags": item["bags"],
                    "is_electric": item["is_electric"],
                    "base_price": total,
                    "currency": "EUR",
                },
                fallback_currency="EUR",
            )
        )

    if req["sort"] == "price_desc":
        matched.sort(key=lambda o: o["base_price"], reverse=True)
    else:
        matched.sort(key=lambda o: o["base_price"])

    total_offers = len(matched)
    total_pages = (total_offers + _MOCK_PAGE_SIZE - 1) // _MOCK_PAGE_SIZE if total_offers > 0 else 0
    page = req["page"]
    start = (page - 1) * _MOCK_PAGE_SIZE
    page_offers = matched[start : start + _MOCK_PAGE_SIZE]
    has_more = page < total_pages

    return {
        "mode": "fast_mock",
        "offer_matrix_id": req["offer_matrix_id"] or "fm-search-matrix",
        "pickup_station": req["pickup_location"],
        "return_station": req["return_location"],
        "pickup_at": f"{req['pickup_date']} {req['pickup_time']}",
        "return_at": f"{req['return_date']} {req['return_time']}",
        "total_offers": total_offers,
        "page": page,
        "total_pages": total_pages,
        "has_more": has_more,
        "offers": page_offers,
    }


def _resolve_live_location(query: str, vehicle_type: int, language: str) -> Dict[str, str]:
    """Resolves free-text query -> SIXT location_selection_id + branch title (with TTL cache)."""
    cache_key = (query.strip().lower(), vehicle_type, language.strip().lower())
    now = time.time()
    with _LOC_CACHE_LOCK:
        cached = _LOC_CACHE.get(cache_key)
        if cached and (now - cached[0]) < _LOC_CACHE_TTL_SECONDS:
            return dict(cached[1])

    sugg = mcp_client.call_tool(
        "SuggestLocations",
        {"query": query, "vehicle_type": vehicle_type, "language": language},
        step_label="REST CarSearch · SuggestLocations",
    )
    suggestions = sugg.get("suggestions") or []
    if not suggestions:
        raise LookupError(f"No SIXT branches found for location {query!r}")

    branch = next(
        (s["location"] for s in suggestions if isinstance(s, dict) and s.get("location", {}).get("is_sixt_branch")),
        suggestions[0]["location"],
    )
    location_id = branch["location_id"]

    selected = mcp_client.call_tool(
        "SelectLocation",
        {"location_id": location_id, "vehicle_type": vehicle_type, "language": language},
        step_label="REST CarSearch · SelectLocation",
    )

    loc_sel_id = selected.get("location_selection_id")
    if not loc_sel_id:
        # City/address resolution may return nearby branches; select the closest branch automatically.
        nearby = selected.get("branches") or selected.get("locations") or selected.get("suggestions") or []
        fallback_loc_id = ""
        for entry in nearby:
            if not isinstance(entry, dict):
                continue
            cand = entry.get("location") if isinstance(entry.get("location"), dict) else entry
            if cand.get("location_id"):
                fallback_loc_id = str(cand["location_id"])
                break
        if not fallback_loc_id:
            raise SixtMCPError(f"SelectLocation did not return a location_selection_id for {query!r}")
        selected = mcp_client.call_tool(
            "SelectLocation",
            {"location_id": fallback_loc_id, "vehicle_type": vehicle_type, "language": language},
            step_label="REST CarSearch · SelectLocation (Branch)",
        )
        loc_sel_id = selected.get("location_selection_id")
        if not loc_sel_id:
            raise SixtMCPError(f"SelectLocation failed to resolve a branch for {query!r}")

    station_title = str(selected.get("title") or branch.get("title") or query).strip()
    raw_oh = branch.get("opening_hours") or selected.get("opening_hours")
    resolved: Dict[str, Any] = {
        "location_selection_id": str(loc_sel_id),
        "title": station_title,
        "raw_opening_hours": raw_oh,
    }
    with _LOC_CACHE_LOCK:
        _LOC_CACHE[cache_key] = (now, resolved)
        if len(_LOC_CACHE) > _LOC_CACHE_MAX_ENTRIES:
            expired = [k for k, (ts, _) in _LOC_CACHE.items() if (now - ts) >= _LOC_CACHE_TTL_SECONDS]
            for k in expired:
                _LOC_CACHE.pop(k, None)
            while len(_LOC_CACHE) > _LOC_CACHE_MAX_ENTRIES:
                oldest = min(_LOC_CACHE.items(), key=lambda kv: kv[1][0])[0]
                _LOC_CACHE.pop(oldest, None)
    return dict(resolved)


def _is_no_offers_mcp_error(exc: SixtMCPError) -> bool:
    low = str(exc).lower()
    return "no offers found" in low or "no vehicles available" in low


def _is_branch_closed_mcp_error(exc: SixtMCPError) -> bool:
    return orchestrator._is_branch_closed_error(exc)


def _empty_live_search_response(
    req: Dict[str, Any],
    pickup_station: str,
    return_station: str,
    pickup_at: str,
    return_at: str,
    offer_matrix_id: str = "",
) -> Dict[str, Any]:
    return {
        "mode": "live_sixt_stage",
        "offer_matrix_id": offer_matrix_id,
        "pickup_station": pickup_station,
        "return_station": return_station,
        "pickup_at": pickup_at,
        "return_at": return_at,
        "total_offers": 0,
        "page": req["page"],
        "total_pages": 0,
        "has_more": False,
        "offers": [],
    }


def _try_live_offers_with_branch_recovery(
    base_args: Dict[str, Any],
    raw_oh: Any,
    req: Dict[str, Any],
    pickup_loc: Dict[str, Any],
    return_loc: Dict[str, Any],
) -> Tuple[Optional[Dict[str, Any]], str, str, str, str, Optional[Dict[str, Any]]]:
    """Runs GetOffers with closed-branch window recovery; returns (res, p_d, p_t, r_d, r_t, empty_resp)."""
    eff_p_date = base_args["pickup_date"]
    eff_p_time = base_args["pickup_time"]
    eff_r_date = base_args["return_date"]
    eff_r_time = base_args["return_time"]
    try:
        res = mcp_client.call_tool("GetOffers", base_args, step_label="REST CarSearch · GetOffers")
        return res, eff_p_date, eff_p_time, eff_r_date, eff_r_time, None
    except SixtMCPError as exc:
        if _is_no_offers_mcp_error(exc):
            return (
                None,
                eff_p_date,
                eff_p_time,
                eff_r_date,
                eff_r_time,
                _empty_live_search_response(
                    req,
                    pickup_loc["title"],
                    return_loc["title"],
                    f"{eff_p_date} {eff_p_time}",
                    f"{eff_r_date} {eff_r_time}",
                    offer_matrix_id=req["offer_matrix_id"],
                ),
            )
        if not _is_branch_closed_mcp_error(exc):
            raise

        candidates = orchestrator._build_branch_recovery_windows(
            eff_p_date,
            eff_p_time,
            eff_r_date,
            eff_r_time,
            raw_oh=raw_oh,
        )
        last_exc: Exception = exc
        for cand_p_d, cand_p_t, cand_r_d, cand_r_t in candidates:
            retry_args = dict(base_args)
            retry_args["pickup_date"] = cand_p_d
            retry_args["pickup_time"] = cand_p_t
            retry_args["return_date"] = cand_r_d
            retry_args["return_time"] = cand_r_t
            retry_args.pop("offer_matrix_id", None)
            try:
                res = mcp_client.call_tool(
                    "GetOffers",
                    retry_args,
                    step_label=f"REST CarSearch · GetOffers (Adjusted {cand_p_d} {cand_p_t})",
                )
                return res, cand_p_d, cand_p_t, cand_r_d, cand_r_t, None
            except SixtMCPError as retry_exc:
                last_exc = retry_exc
                if _is_no_offers_mcp_error(retry_exc):
                    return (
                        None,
                        cand_p_d,
                        cand_p_t,
                        cand_r_d,
                        cand_r_t,
                        _empty_live_search_response(
                            req,
                            pickup_loc["title"],
                            return_loc["title"],
                            f"{cand_p_d} {cand_p_t}",
                            f"{cand_r_d} {cand_r_t}",
                        ),
                    )
                if not _is_branch_closed_mcp_error(retry_exc):
                    raise
        raise last_exc


def _search_live_sixt(req: Dict[str, Any]) -> Dict[str, Any]:
    pickup_loc = _resolve_live_location(req["pickup_location"], req["vehicle_type"], req["language"])
    same_station = req["return_location"].lower() == req["pickup_location"].lower()
    return_loc = pickup_loc if same_station else _resolve_live_location(req["return_location"], req["vehicle_type"], req["language"])

    eff_p_date = req["pickup_date"]
    eff_r_date = req["return_date"]
    eff_p_time = req["pickup_time"]
    eff_r_time = req["return_time"]

    args: Dict[str, Any] = {
        "pickup_location_selection_id": pickup_loc["location_selection_id"],
        "return_location_selection_id": return_loc["location_selection_id"],
        "pickup_date": eff_p_date,
        "return_date": eff_r_date,
        "pickup_time": eff_p_time,
        "return_time": eff_r_time,
        "vehicle_type": req["vehicle_type"],
        "language": req["language"],
        "driver_age": req["driver_age"],
        "page": req["page"],
    }
    if req["transmission"]:
        args["transmission_type"] = req["transmission"]
    if req["electric_only"]:
        args["show_electric_only"] = True
    if req["has_navigation"]:
        args["has_navigation"] = True
    if req["min_passengers"] > 0:
        args["min_passengers_count"] = req["min_passengers"]
    if req["min_bags"] > 0:
        args["min_bags_count"] = req["min_bags"]
    if req["car_group_types"]:
        args["car_group_types"] = list(req["car_group_types"])
    if req["offer_matrix_id"]:
        args["offer_matrix_id"] = req["offer_matrix_id"]
    elif req["sort"] == "price_desc" and req["page"] == 1:
        args["show_most_expensive"] = True

    try:
        res, eff_p_date, eff_p_time, eff_r_date, eff_r_time, empty_resp = _try_live_offers_with_branch_recovery(
            args,
            pickup_loc.get("raw_opening_hours"),
            req,
            pickup_loc,
            return_loc,
        )
    except SixtMCPError as branch_exc:
        if not _is_branch_closed_mcp_error(branch_exc) or "airport" in str(pickup_loc.get("title") or "").lower():
            raise
        # City branch closed across all fallback windows: fall back to nearest major open airport branch.
        fb_query = orchestrator._airport_fallback_query(str(pickup_loc.get("title") or ""), req["pickup_location"])
        try:
            fb_loc = _resolve_live_location(fb_query, req["vehicle_type"], req["language"])
        except Exception:
            if fb_query == "Munich Airport":
                raise branch_exc
            fb_loc = _resolve_live_location("Munich Airport", req["vehicle_type"], req["language"])
        pickup_loc = fb_loc
        if same_station:
            return_loc = fb_loc
        fb_args = dict(args)
        fb_args["pickup_location_selection_id"] = pickup_loc["location_selection_id"]
        fb_args["return_location_selection_id"] = return_loc["location_selection_id"]
        fb_args.pop("offer_matrix_id", None)
        res, eff_p_date, eff_p_time, eff_r_date, eff_r_time, empty_resp = _try_live_offers_with_branch_recovery(
            fb_args,
            pickup_loc.get("raw_opening_hours"),
            req,
            pickup_loc,
            return_loc,
        )

    if empty_resp is not None:
        return empty_resp
    assert res is not None

    raw_offers = res.get("offers") or []
    offers = [build_vehicle_offer(o, fallback_currency="EUR") for o in raw_offers if isinstance(o, dict)]

    max_price = req["max_price"]
    if max_price > 0:
        offers = [o for o in offers if o["base_price"] <= max_price]

    if req["sort"] == "price_asc":
        offers.sort(key=lambda o: o["base_price"])
    elif req["sort"] == "price_desc":
        offers.sort(key=lambda o: o["base_price"], reverse=True)

    reported_total = int(res.get("total_offers") if res.get("total_offers") is not None else len(offers))
    total_offers = len(offers) if max_price > 0 else reported_total
    page = int(res.get("page") or req["page"])
    total_pages = int(res.get("total_pages") if res.get("total_pages") is not None else (1 if offers else 0))
    has_more = bool(res.get("has_more", False))

    return {
        "mode": "live_sixt_stage",
        "offer_matrix_id": str(res.get("offer_matrix_id") or req["offer_matrix_id"] or ""),
        "pickup_station": str(res.get("pickup_location") or pickup_loc["title"]),
        "return_station": str(res.get("return_location") or return_loc["title"]),
        "pickup_at": f"{eff_p_date} {eff_p_time}",
        "return_at": f"{eff_r_date} {eff_r_time}",
        "total_offers": max(0, total_offers),
        "page": max(1, page),
        "total_pages": max(0, total_pages),
        "has_more": has_more,
        "offers": offers,
    }


def search_cars(body: Dict[str, Any]) -> Dict[str, Any]:
    """Validates filters and queries either fast_mock catalog or live SIXT Stage MCP."""
    req = validate_car_search_request(body)
    if req["fast_mock"]:
        return _search_fast_mock(req)
    return _search_live_sixt(req)
