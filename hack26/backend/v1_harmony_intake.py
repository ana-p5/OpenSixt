"""Native HarmonyOS NEXT Signal Intake, Strict SenseRequest Validation,
Stateful Fast-Mock Engine (<50ms), and Live HarmonyOS Staging Pipeline.

Pure Python 3.13 stdlib ONLY (zero pip dependencies, zero desktop file I/O).
Implements Phase 2 of BACKEND_V1_PLAN.md and contracts/api_contract.md.
"""

from __future__ import annotations

import base64
import copy
import math
import re
import struct
import time
import urllib.parse
import uuid
from datetime import date, datetime, timedelta, timezone
from typing import Any, Dict, List, Optional, Tuple

from . import context_engine, orchestrator, world_data
from .config import settings
from .event_bus import event_bus

ALLOWED_DEMO_PRESETS = frozenset({"", "alpine_ski", "lake_como", "ikea_move"})

# Live verified SIXT CDN prefixes (cars use /sideview/, trucks/vans use direct /user_upload/)
_SIXT_CAR_CDN = "https://www.sixt.com/fileadmin2/files/global/sideview/user_upload/fleet/png/1050x600"
_SIXT_TRUCK_CDN = "https://www.sixt.com/fileadmin2/files/global/user_upload/fleet/png/1050x600"
_SIXT_CDN = _SIXT_CAR_CDN

MAX_AGENT_MEMORIES = 25
MAX_AGENT_MEMORY_CHARS = 500

_PII_PATTERNS: Tuple[re.Pattern[str], ...] = (
    # Emails
    re.compile(r"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b"),
    # IBANs
    re.compile(r"\b[A-Z]{2}\d{2}(?:\s?[A-Z0-9]{4}){2,7}\b", re.IGNORECASE),
    # Credit/debit card numbers (13-19 digits separated by spaces or dashes)
    re.compile(r"\b(?:\d[ -]*?){13,19}\b"),
    # International or local phone numbers
    re.compile(r"(?:\+|00)\d[\d\s().-]{6,}\d"),
    re.compile(r"\b0\d{2,4}[\s/-]\d{5,}\b"),
    # Passport / SSN / Driver license / ID numbers
    re.compile(
        r"\b(?:passport|ssn|social\s+security|driver'?s?\s+licen[cs]e|licen[cs]e|national\s+id|tax\s+id)\s*(?:#|no\.?|number)?\s*[:=]?\s*[A-Z0-9-]{4,}\b",
        re.IGNORECASE,
    ),
    # Street addresses with house number + German/EU postal code
    re.compile(r"\b\d{5}\s+[A-ZÄÖÜ][a-zäöüß]+(?:\s+[A-ZÄÖÜ][a-zäöüß]+)?\b"),
)


def _strip_pii_text(text: str) -> str:
    """Redacts emails, phones, IBANs, card numbers, IDs, and postal addresses locally on-device."""
    cleaned = str(text or "")
    for pat in _PII_PATTERNS:
        cleaned = pat.sub("", cleaned)
    cleaned = re.sub(r"\s+", " ", cleaned).strip(" ,;:-")
    return cleaned


def _sanitize_agent_memories(raw_memories: List[str]) -> Tuple[List[str], int]:
    """Sanitizes, strips PII, deduplicates, and caps agent_memories gracefully.

    Returns (sanitized_memories, dropped_noise_count).
    """
    out: List[str] = []
    seen = set()
    dropped = 0
    for idx, raw in enumerate(raw_memories):
        if len(out) >= MAX_AGENT_MEMORIES:
            dropped += len(raw_memories) - idx
            break
        collapsed = re.sub(r"\s+", " ", raw).strip()
        if not collapsed:
            dropped += 1
            continue
        if len(collapsed) > MAX_AGENT_MEMORY_CHARS:
            collapsed = collapsed[:MAX_AGENT_MEMORY_CHARS].rstrip()
        scrubbed = _strip_pii_text(collapsed)
        if not scrubbed:
            dropped += 1
            continue
        key = scrubbed.lower()
        if key in seen:
            dropped += 1
            continue
        seen.add(key)
        out.append(scrubbed)
    return out, dropped

_CLUTTER_KEYWORDS = (
    "dentist",
    "doctor",
    "physician",
    "gym",
    "workout",
    "pilates",
    "yoga",
    "standup",
    "stand-up",
    "daily sync",
    "sprint retro",
    "1:1",
    "one-on-one",
    "payroll",
    "haircut",
    "laundry",
    "groceries",
    "pharmacy",
    "therapy",
    "vet ",
    "invoice",
    "billing",
    "coffee catchup",
)

_TRIP_EVENT_KEYWORDS = (
    "flight",
    "airport",
    "arrival",
    "landing",
    "muc",
    "fra",
    "ber",
    "lh",
    "train",
    "station",
    "hotel",
    "airbnb",
    "villa",
    "chalet",
    "resort",
    "check-in",
    "ski",
    "snow",
    "alps",
    "arlberg",
    "anton",
    "como",
    "bellagio",
    "varenna",
    "ikea",
    "move",
    "moving",
    "trip",
    "roadtrip",
    "road trip",
    "vacation",
    "holiday",
    "anniversary",
    "weekend",
    "rental",
    "sixt",
    "drive",
    "pickup",
    "pick-up",
    "ferry",
    "mountain",
    "lake",
    "austria",
    "italy",
    "switzerland",
    "france",
    "munich",
    "berlin",
    "frankfurt",
    "hamburg",
    "stuttgart",
    "zurich",
    "innsbruck",
    "salzburg",
    "zermatt",
    "garmisch",
    "cortina",
    "chamonix",
    "kitzbühel",
    "kitzbuehel",
    "vienna",
    "milan",
    "venice",
    "verona",
    "bolzano",
    "garda",
    "gardasee",
    "riva",
    "hauptbahnhof",
    "mitte",
)

_FLIGHT_RE = re.compile(
    r"\b(?:flight|airport|arrival|landing|muc|lh)\b|\b(?:lh|ba|af|lx|ew|os|kl|az|ua|dl|aa)\s*-?\s*\d{2,4}\b",
    re.IGNORECASE,
)

_FLIGHT_NUMBER_RE = re.compile(r"\b(LH|BA|AF|LX|EW|OS|KL|AZ|UA|DL|AA)\s*-?\s*(\d{2,4})\b", re.IGNORECASE)

_KNOWN_DESTINATIONS: Tuple[Tuple[str, str], ...] = (
    ("st. anton am arlberg", "St. Anton am Arlberg, Austria"),
    ("st. anton", "St. Anton am Arlberg, Austria"),
    ("st anton", "St. Anton am Arlberg, Austria"),
    ("arlberg", "St. Anton am Arlberg, Austria"),
    ("bellagio", "Bellagio, Lake Como, Italy"),
    ("lake como", "Bellagio, Lake Como, Italy"),
    ("varenna", "Bellagio, Lake Como, Italy"),
    ("riva del garda", "Riva del Garda, Lake Garda, Italy"),
    ("lake garda", "Riva del Garda, Lake Garda, Italy"),
    ("gardasee", "Riva del Garda, Lake Garda, Italy"),
    ("ikea brunnthal", "IKEA Brunnthal, Munich"),
    ("ikea münchen-brunnthal", "IKEA Brunnthal, Munich"),
    ("ikea muenchen-brunnthal", "IKEA Brunnthal, Munich"),
    ("brunnthal", "IKEA Brunnthal, Munich"),
    ("berlin hauptbahnhof", "Berlin Hauptbahnhof, Germany"),
    ("berlin mitte", "Berlin Mitte, Germany"),
    ("zermatt", "Zermatt, Switzerland"),
    ("innsbruck", "Innsbruck, Austria"),
    ("salzburg", "Salzburg, Austria"),
    ("cortina", "Cortina d'Ampezzo, Italy"),
    ("dolomites", "Cortina d'Ampezzo, Dolomites, Italy"),
    ("chamonix", "Chamonix, France"),
    ("kitzbühel", "Kitzbühel, Austria"),
    ("kitzbuehel", "Kitzbühel, Austria"),
    ("garmisch", "Garmisch-Partenkirchen, Germany"),
    ("vienna", "Vienna, Austria"),
    ("milan", "Milan, Italy"),
    ("venice", "Venice, Italy"),
    ("verona", "Verona, Italy"),
    ("bolzano", "Bolzano, South Tyrol, Italy"),
    ("zurich", "Zurich, Switzerland"),
    ("geneva", "Geneva, Switzerland"),
)

_SCENIC_POIS: Dict[str, Dict[str, Any]] = {
    "alpine_ski": {
        "name": "Flexenpass Gallery Sunset Overlook",
        "location": "Flexenpass, Arlberg, Austria",
        "detour_minutes": 12,
        "pitch": "Dramatic alpine rock-gallery overlook 12 minutes above St. Anton with golden-hour peak views.",
    },
    "lake_como": {
        "name": "Varenna Cliffside Espresso Terrace",
        "location": "Varenna, Lake Como, Italy",
        "detour_minutes": 15,
        "pitch": "Sun-drenched lakeside terrace perched above Bellagio ferry point, ideal for a top-down coffee stop.",
    },
    "ikea_move": {
        "name": "IKEA Brunnthal North Loading Dock",
        "location": "IKEA München-Brunnthal, Germany",
        "detour_minutes": 4,
        "pitch": "Wide commercial van loading lane with flat trolley ramp and direct exit back onto the A8.",
    },
}

_PRESET_PROFILES: Dict[str, Dict[str, Any]] = {
    "alpine_ski": {
        "id": "alpine_ski",
        "title": "Alpine Ski Crew",
        "bay_hint": "Munich Airport Terminal 2 · Parking Deck P20 · Bay 14",
        "persona": {
            "first_name": "Lukas",
            "last_name": "Weber",
            "email": "lukas.weber@example.com",
            "phone_number": "+4915123456789",
            "date_of_birth": "1997-05-14",
            "street": "Leopoldstrasse 42",
            "city": "Munich",
            "zip_code": "80802",
            "country_code": "DE",
            "age": 29,
        },
        "chaos_events": [
            {
                "id": "flight_delay_blizzard",
                "label": "Flight LH 123 Delayed +2h & Arlberg Blizzard Alert",
                "badge": "Self-Healing Demo",
                "description": "Lufthansa LH 123 delayed +2h; Tyrol severe snow warning triggered.",
                "pickup_delta_minutes": 120,
                "return_delta_minutes": 120,
                "set_protection": "maximum",
                "reason": "Detected LH 123 delay (+2h) and blizzard advisory in Tyrol. Shifted pickup +2h at MUC T2 with All Inclusive protection.",
            },
            {
                "id": "a8_traffic_extend",
                "label": "A8 Traffic Jam (+45m) → Auto-Extend Return +1h",
                "badge": "In-Car Co-Pilot",
                "description": "Heavy congestion near Rosenheim on A8 westbound; extends return window +1h.",
                "pickup_delta_minutes": 0,
                "return_delta_minutes": 60,
                "mode": "scenic_detour",
                "reason": "Detected +48 min jam on A8 near Rosenheim. Extended your return window by +1h automatically.",
            },
        ],
    },
    "lake_como": {
        "id": "lake_como",
        "title": "Lake Como Anniversary",
        "bay_hint": "Munich Central Station · Arnulfstrasse Garage · Bay 07",
        "persona": {
            "first_name": "Elena",
            "last_name": "Richter",
            "email": "elena.richter@example.com",
            "phone_number": "+4915187654321",
            "date_of_birth": "1995-09-21",
            "street": "Maximilianstrasse 18",
            "city": "Munich",
            "zip_code": "80539",
            "country_code": "DE",
            "age": 31,
        },
        "chaos_events": [
            {
                "id": "brenner_rain",
                "label": "Brenner Pass Sudden Rainstorm → Shift +30m & Extend Return +1h",
                "badge": "Self-Healing Demo",
                "description": "Heavy rain across Brenner Pass slows coastal approach.",
                "pickup_delta_minutes": 30,
                "return_delta_minutes": 60,
                "set_protection": "maximum",
                "reason": "Weather radar detected Brenner Pass storm. Shifted pickup +30m and extended return window +1h.",
            }
        ],
    },
    "ikea_move": {
        "id": "ikea_move",
        "title": "Weekend IKEA & Studio Move",
        "bay_hint": "SIXT Munich East · Commercial Van Yard · Lane B",
        "persona": {
            "first_name": "Max",
            "last_name": "Keller",
            "email": "max.keller@example.com",
            "phone_number": "+4916055443322",
            "date_of_birth": "1999-03-11",
            "street": "Hohenzollernstrasse 88",
            "city": "Munich",
            "zip_code": "80796",
            "country_code": "DE",
            "age": 27,
        },
        "chaos_events": [
            {
                "id": "ikea_delay",
                "label": "IKEA Click & Collect Delayed +2h → Shift Van Slot",
                "badge": "Self-Healing Demo",
                "description": "IKEA Brunnthal Click & Collect order pushed back by 2 hours.",
                "pickup_delta_minutes": 120,
                "return_delta_minutes": 120,
                "reason": "IKEA Brunnthal pickup pushed +2h. Shifted your van reservation +2h automatically.",
            }
        ],
    },
    "harmony_custom": {
        "id": "harmony_custom",
        "title": "HarmonyOS Live Trip",
        "bay_hint": "SIXT Express Pickup Bay",
        "persona": {
            "first_name": "Alex",
            "last_name": "Berger",
            "email": "alex.berger@example.com",
            "phone_number": "+4915123456789",
            "date_of_birth": "1996-06-15",
            "street": "Arcisstrasse 21",
            "city": "Munich",
            "zip_code": "80333",
            "country_code": "DE",
            "age": 30,
        },
        "chaos_events": [
            {
                "id": "flight_delay",
                "label": "Departure Delay (+2h) → Auto-Rebook",
                "badge": "Self-Healing Demo",
                "description": "Shifts pickup and return window forward by 2 hours.",
                "pickup_delta_minutes": 120,
                "return_delta_minutes": 120,
                "reason": "Departure shifted +2h. Cancelled previous slot and rebooked seamlessly.",
            }
        ],
    },
}


# ==============================================================================
# 1. Strict SenseRequest Validation
# ==============================================================================

def _require_str(value: Any, field_name: str) -> str:
    if not isinstance(value, str):
        raise ValueError(f"{field_name} must be a string")
    return value


def _require_number(value: Any, field_name: str) -> float:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise ValueError(f"{field_name} must be a number")
    fval = float(value)
    if not math.isfinite(fval):
        raise ValueError(f"{field_name} must be a finite number")
    return fval


def validate_sense_request(body: Dict[str, Any]) -> Dict[str, Any]:
    """Strictly validates a SenseRequest JSON body against contracts/api_contract.md."""
    if not isinstance(body, dict):
        raise ValueError("Request body must be a JSON object")

    device_id = _require_str(body.get("device_id", ""), "device_id")

    raw_cal = body.get("calendar_events", [])
    if not isinstance(raw_cal, list):
        raise ValueError("calendar_events must be a list")
    calendar_events: List[Dict[str, str]] = []
    for idx, item in enumerate(raw_cal):
        if not isinstance(item, dict):
            raise ValueError(f"calendar_events[{idx}] must be an object")
        calendar_events.append(
            {
                "title": _require_str(item.get("title", ""), f"calendar_events[{idx}].title"),
                "location": _require_str(item.get("location", ""), f"calendar_events[{idx}].location"),
                "start_iso": _require_str(item.get("start_iso", ""), f"calendar_events[{idx}].start_iso"),
                "end_iso": _require_str(item.get("end_iso", ""), f"calendar_events[{idx}].end_iso"),
            }
        )

    raw_ocr = body.get("ocr_texts", [])
    if not isinstance(raw_ocr, list):
        raise ValueError("ocr_texts must be a list")
    ocr_texts: List[str] = []
    for idx, text in enumerate(raw_ocr):
        ocr_texts.append(_require_str(text, f"ocr_texts[{idx}]"))

    raw_photos = body.get("photos", [])
    if not isinstance(raw_photos, list):
        raise ValueError("photos must be a list")
    photos: List[Dict[str, str]] = []
    for idx, item in enumerate(raw_photos):
        if not isinstance(item, dict):
            raise ValueError(f"photos[{idx}] must be an object")
        photos.append(
            {
                "filename": _require_str(item.get("filename", ""), f"photos[{idx}].filename"),
                "image_b64": _require_str(item.get("image_b64", ""), f"photos[{idx}].image_b64"),
                "ocr_text": _require_str(item.get("ocr_text", ""), f"photos[{idx}].ocr_text"),
                "captured_iso": _require_str(item.get("captured_iso", ""), f"photos[{idx}].captured_iso"),
            }
        )

    raw_loc = body.get("location", None)
    location: Optional[Dict[str, Any]]
    if raw_loc is None:
        location = None
    else:
        if not isinstance(raw_loc, dict):
            raise ValueError("location must be an object or null")
        if "latitude" not in raw_loc or "longitude" not in raw_loc:
            raise ValueError("location must include numeric latitude and longitude")
        location = {
            "latitude": _require_number(raw_loc["latitude"], "location.latitude"),
            "longitude": _require_number(raw_loc["longitude"], "location.longitude"),
            "place_hint": _require_str(raw_loc.get("place_hint", ""), "location.place_hint"),
            "geofence_event": _require_str(raw_loc.get("geofence_event", ""), "location.geofence_event"),
        }

    raw_shared = body.get("shared_items", [])
    if not isinstance(raw_shared, list):
        raise ValueError("shared_items must be a list")
    shared_items: List[Dict[str, str]] = []
    for idx, item in enumerate(raw_shared):
        if not isinstance(item, dict):
            raise ValueError(f"shared_items[{idx}] must be an object")
        shared_items.append(
            {
                "source": _require_str(item.get("source", ""), f"shared_items[{idx}].source"),
                "title": _require_str(item.get("title", ""), f"shared_items[{idx}].title"),
                "text": _require_str(item.get("text", ""), f"shared_items[{idx}].text"),
                "url": _require_str(item.get("url", ""), f"shared_items[{idx}].url"),
            }
        )

    raw_agent_memories = body.get("agent_memories", [])
    if not isinstance(raw_agent_memories, list):
        raise ValueError("agent_memories must be a list of strings")
    agent_memories = [_require_str(m, f"agent_memories[{idx}]") for idx, m in enumerate(raw_agent_memories)]

    voice_prompt = _require_str(body.get("voice_prompt", ""), "voice_prompt")

    demo_preset = _require_str(body.get("demo_preset", ""), "demo_preset")
    if demo_preset not in ALLOWED_DEMO_PRESETS:
        raise ValueError(
            f"Unknown demo_preset {demo_preset!r}; expected one of '', 'alpine_ski', 'lake_como', 'ikea_move'"
        )

    raw_fast_mock = body.get("fast_mock", False)
    if not isinstance(raw_fast_mock, bool):
        raise ValueError("fast_mock must be a boolean")

    return {
        "device_id": device_id,
        "calendar_events": calendar_events,
        "ocr_texts": ocr_texts,
        "photos": photos,
        "location": location,
        "shared_items": shared_items,
        "agent_memories": agent_memories,
        "voice_prompt": voice_prompt,
        "demo_preset": demo_preset,
        "fast_mock": raw_fast_mock,
    }


# ==============================================================================
# 2. Pure-Python Helpers (Dates, Images, Geo, Presets, TTS)
# ==============================================================================

def _format_tz_offset(dt: datetime) -> str:
    off = dt.utcoffset()
    if off is None:
        return "+01:00"
    total_sec = int(off.total_seconds())
    sign = "+" if total_sec >= 0 else "-"
    total_sec = abs(total_sec)
    hh, rem = divmod(total_sec, 3600)
    mm = rem // 60
    return f"{sign}{hh:02d}:{mm:02d}"


def _parse_iso_datetime(raw: str) -> Tuple[Optional[datetime], bool]:
    """Parses ISO-8601 string (supporting 'Z' -> '+00:00'). Returns (dt, has_explicit_time)."""
    text = (raw or "").strip()
    if not text:
        return None, False
    has_time = "T" in text or " " in text
    normalized = text
    if normalized.endswith(("Z", "z")):
        normalized = normalized[:-1] + "+00:00"
    try:
        dt = datetime.fromisoformat(normalized)
        return dt, has_time
    except ValueError:
        return None, False


def _is_future_datetime(dt: datetime) -> bool:
    if dt.tzinfo is not None:
        now = datetime.now(timezone.utc)
        return dt.astimezone(timezone.utc) >= (now - timedelta(hours=6))
    return dt >= (datetime.now() - timedelta(hours=6))


def _is_clutter_event(title: str, location: str) -> bool:
    combined = f"{title} {location}".lower()
    if any(kw in combined for kw in _TRIP_EVENT_KEYWORDS):
        return False
    return any(kw in combined for kw in _CLUTTER_KEYWORDS)


def _is_trip_event(title: str, location: str) -> bool:
    combined = f"{title} {location}".lower()
    return any(kw in combined for kw in _TRIP_EVENT_KEYWORDS)


def _inspect_image_b64(image_b64: str) -> Dict[str, Any]:
    """Pure-Python JPEG/PNG header inspection + data URL normalization."""
    raw = (image_b64 or "").strip()
    if not raw:
        return {"data_url": "", "mime_type": "", "width": 0, "height": 0, "size_kb": 0.0}

    explicit_mime = ""
    payload_b64 = raw
    if raw.startswith("data:"):
        header, _, rest = raw.partition(",")
        payload_b64 = rest.strip()
        m_mime = re.match(r"data:([^;]+);base64", header, re.IGNORECASE)
        if m_mime:
            explicit_mime = m_mime.group(1).lower()

    data = b""
    try:
        padded = payload_b64 + "=" * (-len(payload_b64) % 4)
        data = base64.b64decode(padded, validate=False)
    except Exception:
        data = b""

    width = 0
    height = 0
    detected_mime = explicit_mime or "image/jpeg"

    if len(data) >= 24 and data[:8] == b"\x89PNG\r\n\x1a\n":
        detected_mime = "image/png"
        try:
            width, height = struct.unpack(">II", data[16:24])
        except struct.error:
            pass
    elif len(data) >= 4 and data[:2] == b"\xff\xd8":
        detected_mime = "image/jpeg"
        pos = 2
        n = len(data)
        while pos + 4 <= n:
            if data[pos] != 0xFF:
                pos += 1
                continue
            while pos < n and data[pos] == 0xFF:
                pos += 1
            if pos >= n:
                break
            marker = data[pos]
            pos += 1
            if marker in (0xD8, 0xD9, 0x01) or (0xD0 <= marker <= 0xD7):
                continue
            if pos + 2 > n:
                break
            seg_len = struct.unpack(">H", data[pos : pos + 2])[0]
            if seg_len < 2 or pos + seg_len > n:
                break
            if marker in (0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF):
                if pos + 7 <= n:
                    try:
                        height, width = struct.unpack(">HH", data[pos + 3 : pos + 7])
                    except struct.error:
                        pass
                break
            pos += seg_len

    data_url = raw if raw.startswith("data:") else f"data:{detected_mime};base64,{payload_b64}"
    size_kb = round(len(data) / 1024.0, 1) if data else round((len(payload_b64) * 3 / 4) / 1024.0, 1)
    return {
        "data_url": data_url,
        "mime_type": detected_mime,
        "width": width,
        "height": height,
        "size_kb": size_kb,
    }


def _infer_country_from_geo(lat: float, lon: float, place_hint: str) -> Tuple[str, str]:
    hint = (place_hint or "").lower()
    hint_rules: Tuple[Tuple[Tuple[str, ...], str, str], ...] = (
        (("munich", "münchen", "muc", "frankfurt", "berlin", "hamburg", "stuttgart", "cologne", "köln", "düsseldorf", "dusseldorf", "brunnthal", "garmisch", "germany", "deutschland"), "DE", "Germany"),
        (("vienna", "wien", "innsbruck", "salzburg", "st. anton", "st anton", "arlberg", "kitzbühel", "kitzbuehel", "tyrol", "tirol", "austria", "österreich"), "AT", "Austria"),
        (("zurich", "zürich", "geneva", "genf", "zermatt", "basel", "bern", "switzerland", "schweiz"), "CH", "Switzerland"),
        (("milan", "milano", "como", "bellagio", "varenna", "garda", "gardasee", "riva del garda", "venice", "verona", "bolzano", "cortina", "rome", "italy", "italia"), "IT", "Italy"),
        (("paris", "chamonix", "nice", "lyon", "marseille", "france"), "FR", "France"),
    )
    for needles, cc, country in hint_rules:
        if any(n in hint for n in needles):
            return cc, country

    # Pure-Python European bounding box fallback
    if 47.45 <= lat <= 55.10 and 5.85 <= lon <= 15.10:
        return "DE", "Germany"
    if 45.80 <= lat <= 47.82 and 5.95 <= lon <= 10.50:
        return "CH", "Switzerland"
    if 46.37 <= lat <= 49.02 and 9.53 <= lon <= 17.16:
        return "AT", "Austria"
    if 36.60 <= lat <= 47.10 and 6.60 <= lon <= 18.55:
        return "IT", "Italy"
    if 41.30 <= lat <= 51.10 and -5.20 <= lon <= 8.25:
        return "FR", "France"
    return "DE", "Germany"


def _clean_pickup_query(raw: str) -> str:
    cleaned = re.sub(r"^sixt\s+", "", str(raw or "").strip(), flags=re.IGNORECASE).strip()
    if cleaned.lower() == "munich east":
        return "Munich"
    return cleaned


def _infer_pickup_from_text(text: str) -> Optional[str]:
    low = (text or "").lower()
    _other_hbf_cities = (
        "berlin",
        "frankfurt",
        "hamburg",
        "stuttgart",
        "cologne",
        "köln",
        "düsseldorf",
        "dusseldorf",
        "zurich",
        "zürich",
        "vienna",
        "wien",
    )
    if any(k in low for k in ("berlin hauptbahnhof", "berlin hbf", "berlin central station", "berlin central train station")):
        return "Berlin Hauptbahnhof"
    if any(k in low for k in ("frankfurt hauptbahnhof", "frankfurt hbf", "frankfurt central")):
        return "Frankfurt Central Station"
    if any(k in low for k in ("hamburg hauptbahnhof", "hamburg hbf", "hamburg central")):
        return "Hamburg Central Station"
    if any(k in low for k in ("munich airport", "muc t2", "muc terminal", "muc airport")) or re.search(r"\bmuc\b", low):
        return "Munich Airport"
    if any(k in low for k in ("munich central", "münchen hauptbahnhof", "munich hauptbahnhof", "münchen hbf", "munich hbf")):
        return "Munich Central Station"
    if "sixt munich east" in low or "munich east" in low:
        return "Munich"
    if (
        ("hauptbahnhof" in low or re.search(r"\bhbf\b", low))
        and ("munich" in low or "münchen" in low or not any(c in low for c in _other_hbf_cities))
    ):
        return "Munich Central Station"
    if "frankfurt airport" in low or re.search(r"\bfra\b", low):
        return "Frankfurt Airport"
    if "berlin" in low and ("airport" in low or "brandenburg" in low or re.search(r"\bber\b", low)):
        return "Berlin Brandenburg Airport"
    for city, canonical in (
        ("munich", "Munich"),
        ("münchen", "Munich"),
        ("berlin", "Berlin"),
        ("frankfurt", "Frankfurt"),
        ("hamburg", "Hamburg"),
        ("stuttgart", "Stuttgart"),
        ("cologne", "Cologne"),
        ("köln", "Cologne"),
        ("düsseldorf", "Düsseldorf"),
        ("dusseldorf", "Düsseldorf"),
        ("zurich", "Zurich"),
    ):
        if city in low and not re.search(rf"\b(?:to|visiting|heading to)\s+{re.escape(city)}\b", low):
            return canonical
    return None


def _infer_destination_from_text(text: str) -> Optional[str]:
    low = (text or "").lower()
    for needle, canonical in _KNOWN_DESTINATIONS:
        if needle in low:
            return canonical
    return None


def _build_native_preset_payload(preset_id: str) -> Dict[str, Any]:
    """Builds pure in-memory native HarmonyOS preset signals with dynamic future dates."""
    today = date.today()
    if preset_id == "lake_como":
        p_d = (today + timedelta(days=6)).isoformat()
        r_d = (today + timedelta(days=9)).isoformat()
        return {
            "calendar_events": [
                {
                    "title": "Weekly Product Standup",
                    "location": "Office Room 4B",
                    "start_iso": f"{(today + timedelta(days=1)).isoformat()}T09:30:00+01:00",
                    "end_iso": f"{(today + timedelta(days=1)).isoformat()}T10:00:00+01:00",
                },
                {
                    "title": "Dentist Cleaning",
                    "location": "Schwabing Clinic",
                    "start_iso": f"{(today + timedelta(days=2)).isoformat()}T15:00:00+01:00",
                    "end_iso": f"{(today + timedelta(days=2)).isoformat()}T15:45:00+01:00",
                },
                {
                    "title": "Pilates Class",
                    "location": "Studio Mitte",
                    "start_iso": f"{(today + timedelta(days=3)).isoformat()}T18:00:00+01:00",
                    "end_iso": f"{(today + timedelta(days=3)).isoformat()}T19:00:00+01:00",
                },
                {
                    "title": "Lake Como Anniversary Escape · Bellagio Villa (2 guests)",
                    "location": "Munich Central Station",
                    "start_iso": f"{p_d}T09:30:00+01:00",
                    "end_iso": f"{r_d}T19:00:00+01:00",
                },
            ],
            "ocr_texts": [
                "GRAND HOTEL VILLA SERBELLONI BELLAGIO CHECK-IN",
                "AUTOMATIC CONVERTIBLE · 2 LEATHER WEEKENDERS",
            ],
            "photos": [],
            "location": {
                "latitude": 48.1402,
                "longitude": 11.5583,
                "place_hint": "Munich Central Station",
                "geofence_event": "ARRIVED_STATION",
            },
            "shared_items": [
                {
                    "source": "reel",
                    "title": "Top-down Porsche 911 Cabrio cruising Lake Como coast",
                    "text": "#lakecomo #bellagio #varenna #convertible #porsche911",
                    "url": "https://reels.example/como-911-cabrio",
                },
                {
                    "source": "mail",
                    "title": "Bellagio Villa Confirmation",
                    "text": "2 travelers driving from Munich Central Station to Bellagio, Lake Como, Italy. Light luggage, convertible vibe, cross-border Italy.",
                    "url": "",
                },
            ],
            "voice_prompt": "",
        }

    if preset_id == "ikea_move":
        p_d = (today + timedelta(days=3)).isoformat()
        r_d = (today + timedelta(days=4)).isoformat()
        return {
            "calendar_events": [
                {
                    "title": "Sprint Retro Standup",
                    "location": "Zoom",
                    "start_iso": f"{(today + timedelta(days=1)).isoformat()}T11:00:00+01:00",
                    "end_iso": f"{(today + timedelta(days=1)).isoformat()}T11:45:00+01:00",
                },
                {
                    "title": "Gym Upper Body",
                    "location": "FitX Munich",
                    "start_iso": f"{(today + timedelta(days=2)).isoformat()}T19:00:00+01:00",
                    "end_iso": f"{(today + timedelta(days=2)).isoformat()}T20:15:00+01:00",
                },
                {
                    "title": "IKEA Brunnthal Click & Collect · Studio Move (2 helpers)",
                    "location": "SIXT Munich East",
                    "start_iso": f"{p_d}T09:00:00+01:00",
                    "end_iso": f"{r_d}T18:00:00+01:00",
                },
            ],
            "ocr_texts": [
                "IKEA PAX WARDROBE 236 CM · 14 MOVING BOXES",
                "CARGO VAN REQUIRED · AUTOMATIC PREFERRED",
            ],
            "photos": [],
            "location": {
                "latitude": 48.1351,
                "longitude": 11.5820,
                "place_hint": "Munich",
                "geofence_event": "EXIT_HOME",
            },
            "shared_items": [
                {
                    "source": "browser",
                    "title": "IKEA München-Brunnthal Click & Collect #88412",
                    "text": "PAX wardrobe 236 cm + sofa + 14 moving boxes. Need Mercedes Sprinter cargo van in Munich to IKEA Brunnthal.",
                    "url": "https://www.ikea.com/de/de/stores/muenchen-brunnthal/",
                }
            ],
            "voice_prompt": "",
        }

    # Default: alpine_ski
    p_d = (today + timedelta(days=5)).isoformat()
    r_d = (today + timedelta(days=8)).isoformat()
    return {
        "calendar_events": [
            {
                "title": "Dentist Checkup",
                "location": "Maxvorstadt Dental",
                "start_iso": f"{(today + timedelta(days=1)).isoformat()}T14:00:00+01:00",
                "end_iso": f"{(today + timedelta(days=1)).isoformat()}T14:45:00+01:00",
            },
            {
                "title": "Weekly Engineering Standup",
                "location": "HQ Room 2A",
                "start_iso": f"{(today + timedelta(days=2)).isoformat()}T10:00:00+01:00",
                "end_iso": f"{(today + timedelta(days=2)).isoformat()}T10:30:00+01:00",
            },
            {
                "title": "Gym Leg Day",
                "location": "Elements Fitness",
                "start_iso": f"{(today + timedelta(days=3)).isoformat()}T18:30:00+01:00",
                "end_iso": f"{(today + timedelta(days=3)).isoformat()}T19:45:00+01:00",
            },
            {
                "title": "Flight LH123 -> MUC · St. Anton Ski Crew (4 friends)",
                "location": "Munich Airport T2",
                "start_iso": f"{p_d}T18:30:00+01:00",
                "end_iso": f"{r_d}T18:00:00+01:00",
            },
        ],
        "ocr_texts": [
            "LUFTHANSA LH123 ARRIVAL MUC T2 18:30",
            "AUTOMATIC ONLY · 2 SNOWBOARDS + 1 SKI BAG · 4 DUFFELS",
        ],
        "photos": [],
        "location": {
            "latitude": 48.3537,
            "longitude": 11.7750,
            "place_hint": "Munich Airport",
            "geofence_event": "ENTER_MUC_AIRPORT",
        },
        "shared_items": [
            {
                "source": "reel",
                "title": "Porsche Cayenne carving fresh St. Anton powder",
                "text": "#stanton #arlberg #porschecayenne #skiing #flexenpass",
                "url": "https://reels.example/cayenne-arlberg",
            },
            {
                "source": "chat",
                "title": "Alpine Ski Crew",
                "text": "4 friends flying into Munich Airport heading to St. Anton am Arlberg. Need AWD SUV, automatic only, ski rack and snow chains.",
                "url": "",
            },
        ],
        "voice_prompt": "",
    }


def _clean_spoken_reply(text: str, max_words: int = 45) -> str:
    cleaned = re.sub(r"[*_`#>\-]+", " ", str(text or ""))
    cleaned = re.sub(r"\s+", " ", cleaned).strip()
    words = cleaned.split()
    if len(words) <= max_words:
        return cleaned
    truncated = " ".join(words[:max_words]).rstrip(",;:-")
    if not truncated.endswith((".", "!", "?")):
        truncated += "."
    return truncated


def _resolve_scenic_poi(scenario_id: str, destination: str, reel_pois: List[Dict[str, Any]]) -> Optional[Dict[str, Any]]:
    dest_low = (destination or "").lower()
    if scenario_id in _SCENIC_POIS:
        if scenario_id == "alpine_ski" and any(k in dest_low for k in ("anton", "arlberg", "tyrol", "tirol", "austria")):
            return dict(_SCENIC_POIS["alpine_ski"])
        if scenario_id == "lake_como" and any(k in dest_low for k in ("como", "bellagio", "varenna", "italy")):
            return dict(_SCENIC_POIS["lake_como"])
        if scenario_id == "ikea_move" and any(k in dest_low for k in ("ikea", "brunnthal", "munich")):
            return dict(_SCENIC_POIS["ikea_move"])
    if any(k in dest_low for k in ("anton", "arlberg")):
        return dict(_SCENIC_POIS["alpine_ski"])
    if any(k in dest_low for k in ("como", "bellagio", "varenna")):
        return dict(_SCENIC_POIS["lake_como"])
    if any(k in dest_low for k in ("ikea", "brunnthal")):
        return dict(_SCENIC_POIS["ikea_move"])
    if reel_pois:
        first = reel_pois[0]
        if isinstance(first, dict) and first.get("name"):
            return {
                "name": str(first["name"]),
                "location": str(first.get("location") or destination),
                "detour_minutes": int(first.get("detour_minutes") or 10),
                "pitch": str(first.get("pitch") or "Scenic detour matched to your saved HarmonyOS Reel."),
            }
    return None


def _build_privacy_tokens(intent: Dict[str, Any], flight_numbers: List[str]) -> List[str]:
    tokens: List[str] = []
    pickup = intent.get("pickup_query") or "Munich"
    if pickup == "Munich Airport":
        tokens.append("MUC Airport")
    else:
        tokens.append(pickup)

    pax = int(intent.get("passengers") or 2)
    tokens.append(f"{pax} pax")

    if intent.get("vehicle_type") == 2:
        tokens.append("Cargo Van")
    elif intent.get("transmission") == "automatic":
        tokens.append("Automatic")
    elif intent.get("transmission") == "manual":
        tokens.append("Manual")

    if intent.get("prefer_electric"):
        tokens.append("Electric EV")

    if intent.get("memory_traits"):
        tokens.append("AI memory prefs")

    if intent.get("cross_border"):
        dest_cc = ((intent.get("dest_geo") or {}).get("country_code") or "").upper()
        cc_label = dest_cc or (intent.get("cross_border_country") or "Intl")
        tokens.append(f"Cross-border {cc_label}")

    if flight_numbers:
        tokens.append(f"Flight {flight_numbers[0]}")

    for kw in intent.get("desired_addons_keywords") or []:
        if kw == "ski" and "Ski gear" not in tokens:
            tokens.append("Ski gear")
        elif kw == "snow" and "Winter cover" not in tokens:
            tokens.append("Winter cover")
        elif kw == "child seat" and "Child seat" not in tokens:
            tokens.append("Child seat")
        elif kw == "booster" and "Booster seat" not in tokens:
            tokens.append("Booster seat")
        elif kw == "additional driver" and "Co-driver" not in tokens:
            tokens.append("Co-driver")
        elif kw == "gps" and "Navigation" not in tokens:
            tokens.append("Navigation")

    if intent.get("mileage_recommendation") == "unlimited" and "Unlimited km" not in tokens:
        tokens.append("Unlimited km")

    return list(dict.fromkeys(tokens))[:10]


# ==============================================================================
# 3. Native HarmonyOS Structured Signal Extraction
# ==============================================================================

def extract_harmony_signals(req: Dict[str, Any]) -> Dict[str, Any]:
    """Extracts structured HarmonyOS Kit signals natively without string-smashing hacks."""
    clean_req = validate_sense_request(req)
    device_id = clean_req["device_id"] or "harmony-device"

    sanitized_memories, dropped_memories = _sanitize_agent_memories(clean_req["agent_memories"])

    has_trip_signals = bool(
        clean_req["calendar_events"]
        or clean_req["ocr_texts"]
        or clean_req["photos"]
        or clean_req["location"] is not None
        or clean_req["shared_items"]
        or clean_req["voice_prompt"].strip()
    )
    use_preset = (not has_trip_signals and bool(clean_req["demo_preset"])) or (
        not has_trip_signals and not sanitized_memories
    )

    used_preset = ""
    if use_preset:
        used_preset = clean_req["demo_preset"] or "alpine_ski"
        preset_payload = _build_native_preset_payload(used_preset)
        calendar_events = preset_payload["calendar_events"]
        ocr_texts = preset_payload["ocr_texts"]
        photos_in = preset_payload["photos"]
        location_in = preset_payload["location"]
        shared_items = preset_payload["shared_items"]
        agent_memories = sanitized_memories
        voice_prompt = preset_payload["voice_prompt"]
    else:
        calendar_events = clean_req["calendar_events"]
        ocr_texts = clean_req["ocr_texts"]
        photos_in = clean_req["photos"]
        location_in = clean_req["location"]
        shared_items = clean_req["shared_items"]
        agent_memories = sanitized_memories
        voice_prompt = clean_req["voice_prompt"].strip()

    # Track privacy counts accurately (including dropped/blank/excess memory items)
    raw_items_scanned = (
        len(calendar_events)
        + len(ocr_texts)
        + len(photos_in)
        + len(shared_items)
        + len(clean_req["agent_memories"])
        + (1 if location_in is not None else 0)
        + (1 if voice_prompt else 0)
    )
    clutter_discarded = dropped_memories

    # --- A. Calendar (@kit.CalendarKit) ---
    parsed_cal_entries: List[Dict[str, Any]] = []
    for ev in calendar_events:
        title = ev["title"].strip()
        loc = ev["location"].strip()
        if _is_clutter_event(title, loc):
            clutter_discarded += 1
            continue
        start_dt, has_start_time = _parse_iso_datetime(ev["start_iso"])
        end_dt, has_end_time = _parse_iso_datetime(ev["end_iso"])
        parsed_cal_entries.append(
            {
                "event": ev,
                "title": title,
                "location": loc,
                "start_dt": start_dt,
                "has_start_time": has_start_time,
                "end_dt": end_dt,
                "has_end_time": has_end_time,
                "is_trip": _is_trip_event(title, loc),
                "is_future": _is_future_datetime(start_dt) if start_dt else False,
            }
        )

    def _cal_sort_key(entry: Dict[str, Any]) -> Tuple[int, float]:
        dt = entry["start_dt"]
        if dt is None:
            return (1, float("inf"))
        ts = dt.astimezone(timezone.utc).timestamp() if dt.tzinfo else dt.timestamp()
        return (0, ts)

    chosen_cal: Optional[Dict[str, Any]] = None
    if parsed_cal_entries:
        trip_entries = [e for e in parsed_cal_entries if e["is_trip"]]
        pool = trip_entries if trip_entries else parsed_cal_entries
        future_pool = [e for e in pool if e["is_future"] and e["start_dt"] is not None]
        if future_pool:
            chosen_cal = min(future_pool, key=_cal_sort_key)
        else:
            valid_pool = [e for e in pool if e["start_dt"] is not None]
            chosen_cal = min(valid_pool, key=_cal_sort_key) if valid_pool else pool[0]

    tz_offset = "+01:00"
    cal_pickup_date: Optional[str] = None
    cal_pickup_time: Optional[str] = None
    cal_return_date: Optional[str] = None
    cal_return_time: Optional[str] = None
    cal_flight_buffered = False
    cal_pickup_query: Optional[str] = None
    cal_destination: Optional[str] = None
    cal_passengers: Optional[int] = None
    cal_title = ""

    if chosen_cal:
        cal_title = chosen_cal["title"]
        cal_loc = chosen_cal["location"]
        combined_cal = f"{cal_title} {cal_loc}"
        start_dt = chosen_cal["start_dt"]
        end_dt = chosen_cal["end_dt"]

        if start_dt is not None:
            tz_offset = _format_tz_offset(start_dt)
            is_flight = bool(_FLIGHT_RE.search(combined_cal))
            if is_flight and chosen_cal["has_start_time"]:
                pickup_dt = start_dt + timedelta(minutes=30)
                cal_flight_buffered = True
            else:
                pickup_dt = start_dt
            cal_pickup_date = pickup_dt.strftime("%Y-%m-%d")
            cal_pickup_time = pickup_dt.strftime("%H:%M") if chosen_cal["has_start_time"] else "10:00"

            if end_dt is not None and end_dt > pickup_dt:
                cal_return_date = end_dt.strftime("%Y-%m-%d")
                cal_return_time = end_dt.strftime("%H:%M") if chosen_cal["has_end_time"] else "18:00"
            elif end_dt is not None and end_dt.strftime("%Y-%m-%d") == cal_pickup_date and chosen_cal["has_end_time"]:
                cal_return_date = end_dt.strftime("%Y-%m-%d")
                cal_return_time = end_dt.strftime("%H:%M")

        cal_pickup_query = _infer_pickup_from_text(cal_loc) or _infer_pickup_from_text(cal_title)
        cal_destination = _infer_destination_from_text(cal_title) or _infer_destination_from_text(cal_loc)

        m_cal_pax = re.search(
            r"(\d+)\s*(?:friends|people|travelers|passengers|guests|adults|helpers|pax|of us)",
            combined_cal,
            re.IGNORECASE,
        )
        if m_cal_pax:
            cal_passengers = max(1, min(7, int(m_cal_pax.group(1))))

    # --- B. Location (@kit.LocationKit) ---
    loc_pickup_query: Optional[str] = None
    loc_bay_hint: Optional[str] = None
    origin_geo: Optional[Dict[str, Any]] = None
    geofence_event = ""

    if location_in is not None:
        lat = float(location_in["latitude"])
        lon = float(location_in["longitude"])
        place_hint = location_in["place_hint"].strip()
        geofence_event = location_in["geofence_event"].strip()
        gf_upper = geofence_event.upper()

        if gf_upper == "ENTER_MUC_AIRPORT":
            loc_pickup_query = "Munich Airport"
            loc_bay_hint = "Munich Airport Terminal 2 · Parking Deck P20 · Bay 14"
        elif gf_upper == "ARRIVED_STATION":
            loc_pickup_query = _clean_pickup_query(place_hint) or "Munich Central Station"
            if "central" in loc_pickup_query.lower() or "hauptbahnhof" in loc_pickup_query.lower():
                if "berlin" in loc_pickup_query.lower():
                    loc_bay_hint = "Berlin Hauptbahnhof · SIXT Express Bay"
                else:
                    loc_bay_hint = "Munich Central Station · Arnulfstrasse Garage · Bay 07"
            else:
                loc_bay_hint = f"{loc_pickup_query} · SIXT Express Bay"
        elif gf_upper == "EXIT_HOME":
            loc_pickup_query = _clean_pickup_query(place_hint) or "Munich"
        elif place_hint:
            loc_pickup_query = _clean_pickup_query(place_hint)

        if not loc_pickup_query and place_hint:
            loc_pickup_query = _clean_pickup_query(place_hint)

        coords_valid = (
            -90.0 <= lat <= 90.0
            and -180.0 <= lon <= 180.0
            and not (lat == 0.0 and lon == 0.0)
        )
        if coords_valid:
            cc, country = _infer_country_from_geo(lat, lon, place_hint or loc_pickup_query or "")
            disp = place_hint or loc_pickup_query or f"{lat:.4f}, {lon:.4f}"
            if gf_upper == "ENTER_MUC_AIRPORT" and "munich airport" not in disp.lower():
                disp = "Munich Airport (MUC), Germany"
            origin_geo = {
                "lat": lat,
                "lon": lon,
                "country_code": cc,
                "country": country,
                "display_name": disp,
                "source": "harmony_location_kit",
            }
            if not loc_pickup_query:
                if abs(lat - 48.3537) < 0.08 and abs(lon - 11.7750) < 0.10:
                    loc_pickup_query = "Munich Airport"
                elif abs(lat - 48.1402) < 0.08 and abs(lon - 11.5583) < 0.10:
                    loc_pickup_query = "Munich"

    # --- C. OCR & Photos (@kit.CoreVisionKit & @kit.MediaLibraryKit) ---
    all_ocr_lines: List[str] = [t.strip() for t in ocr_texts if t.strip()]
    processed_photos: List[Dict[str, Any]] = []
    photo_cargo_liters = 0

    for idx, p in enumerate(photos_in):
        p_ocr = p["ocr_text"].strip()
        if p_ocr:
            all_ocr_lines.append(p_ocr)
        img_meta = _inspect_image_b64(p["image_b64"]) if p["image_b64"].strip() else {
            "data_url": "",
            "mime_type": "",
            "width": 0,
            "height": 0,
            "size_kb": 0.0,
        }
        p_low = f"{p['filename']} {p_ocr}".lower()
        est_liters = 0
        if any(w in p_low for w in ("moving box", "pax", "wardrobe", "236", "sofa", "furniture", "ikea")):
            est_liters = 2800
        elif any(w in p_low for w in ("snowboard", "ski", "boot bag", "duffel")):
            est_liters = 590
        elif any(w in p_low for w in ("weekender", "suitcase", "luggage", "bag")):
            est_liters = 180
        photo_cargo_liters += est_liters

        dims_badge = (
            f"{img_meta['width']}x{img_meta['height']} · {img_meta['size_kb']} KB"
            if img_meta["width"] > 0
            else (f"{img_meta['size_kb']} KB" if img_meta["size_kb"] > 0 else "HarmonyOS Photo")
        )
        processed_photos.append(
            {
                "filename": p["filename"] or f"photo_{idx + 1}.jpg",
                "label": p["filename"] or f"HarmonyOS Photo {idx + 1}",
                "ocr_text": p_ocr,
                "captured_iso": p["captured_iso"],
                "visual_summary": p_ocr or f"On-device image {p['filename'] or idx + 1}",
                "inferred_volume_liters": est_liters,
                "exif_badge": dims_badge,
                "width": img_meta["width"],
                "height": img_meta["height"],
                "size_kb": img_meta["size_kb"],
                "mime_type": img_meta["mime_type"],
                "data_url": img_meta["data_url"],
            }
        )

    ocr_corpus = "\n".join(all_ocr_lines + agent_memories)
    ocr_low = ocr_corpus.lower()
    mem_low = "\n".join(agent_memories).lower()

    flight_numbers = [f"{m.group(1).upper()}{m.group(2)}" for m in _FLIGHT_NUMBER_RE.finditer(ocr_corpus + "\n" + cal_title)]
    flight_numbers = list(dict.fromkeys(flight_numbers))

    _no_manual_cues = (
        "no manual",
        "avoid manual",
        "never manual",
        "never drives manual",
        "hate manual",
        "hates manual",
        "dislike manual",
        "can't drive manual",
        "cannot drive manual",
        "doesn't drive manual",
        "does not drive manual",
        "no stick",
        "avoid stick",
    )
    ocr_transmission: Optional[str] = None
    if "automatic" in ocr_low or any(c in ocr_low for c in _no_manual_cues):
        ocr_transmission = "automatic"
    elif ("manual" in ocr_low or "stick shift" in ocr_low) and "automatic" not in ocr_low:
        ocr_transmission = "manual"

    _no_electric_cues = ("no electric", "not electric", "avoid electric", "no ev", "avoid ev")
    _electric_cues = (
        "electric only",
        "want electric",
        "ev only",
        "prefer electric",
        "prefers electric",
        "electric car",
        "electric vehicle",
        "electric suv",
        "electric drive",
        "prefers ev",
        "prefer ev",
        "drives ev",
        "drive ev",
        "battery electric",
        "zero emission",
        "zero-emission",
        "tesla",
        "taycan",
        "ix1",
        "e-tron",
    )
    ocr_prefer_electric = any(c in ocr_low for c in _electric_cues) and not any(n in ocr_low for n in _no_electric_cues)

    ocr_addons: List[str] = []
    if any(w in ocr_low for w in ("ski", "snowboard")):
        ocr_addons.append("ski")
    if any(w in ocr_low for w in ("snow chain", "snow", "winter", "blizzard")):
        ocr_addons.append("snow")
    if any(w in ocr_low for w in ("child seat", "baby", "toddler", "infant", "isofix", "stroller", "kid")):
        ocr_addons.append("child seat")
    if "booster" in ocr_low:
        ocr_addons.append("booster")
    if any(w in ocr_low for w in ("additional driver", "co-driver", "second driver", "spouse drives", "partner drives", "split driving", "share driving")):
        ocr_addons.append("additional driver")
    if any(w in ocr_low for w in ("gps", "satnav", "built-in navigation")):
        ocr_addons.append("gps")
    if any(w in ocr_low for w in ("prepaid fuel", "refuel service")):
        ocr_addons.append("refuel")

    # Memory-specific structured preferences (protection, mileage, brands, vehicle class, non-PII trait summary)
    mem_protection_pref: Optional[str] = None
    if mem_low:
        if any(w in mem_low for w in ("no extra protection", "no extra insurance", "decline insurance", "declines insurance", "own credit card insurance", "amex insurance")):
            mem_protection_pref = "none"
        elif any(w in mem_low for w in ("basic protection", "minimal protection", "budget insurance", "minimal coverage")):
            mem_protection_pref = "basic"
        elif any(w in mem_low for w in ("full insurance", "full protection", "all inclusive", "all-inclusive", "zero deductible", "0 deductible", "maximum protection", "max protection", "full cover")):
            mem_protection_pref = "maximum"
        elif any(w in mem_low for w in ("smart protection", "balanced protection", "mid-tier protection")):
            mem_protection_pref = "balanced"

    mem_mileage_rec: Optional[str] = None
    if any(w in mem_low for w in ("unlimited mileage", "unlimited km", "unlimited kilometers", "unlimited kilometres", "no mileage cap")):
        mem_mileage_rec = "unlimited"

    mem_preferred_brands: List[str] = []
    for brand in ("porsche", "bmw", "mercedes", "audi", "volvo", "tesla", "vw", "volkswagen", "skoda"):
        if re.search(rf"\b{re.escape(brand)}\b", mem_low):
            mem_preferred_brands.append(brand)

    mem_group_hint: Optional[str] = None
    if any(w in mem_low for w in ("cargo van", "sprinter", "moving van")):
        mem_group_hint = "van"
    elif any(w in mem_low for w in ("convertible", "cabrio", "roadster")):
        mem_group_hint = "convertible"
    elif any(w in mem_low for w in ("minivan", "7-seater", "7 seater", "mpv", "multivan")):
        mem_group_hint = "mpv"
    elif any(w in mem_low for w in ("suv", "4x4", "awd", "all-wheel", "crossover")):
        mem_group_hint = "suv"
    elif any(w in mem_low for w in ("station wagon", "touring", "estate", "kombi")):
        mem_group_hint = "wagon"

    memory_traits: List[str] = []
    if mem_low:
        if any(c in mem_low for c in _electric_cues) and not any(n in mem_low for n in _no_electric_cues):
            memory_traits.append("electric vehicle preference")
        if "automatic" in mem_low or any(c in mem_low for c in _no_manual_cues):
            memory_traits.append("automatic transmission")
        elif "manual" in mem_low or "stick shift" in mem_low:
            memory_traits.append("manual transmission")
        if mem_group_hint:
            memory_traits.append(f"{mem_group_hint.upper() if mem_group_hint in ('suv', 'mpv') else mem_group_hint} preference")
        if mem_preferred_brands:
            memory_traits.append(f"{mem_preferred_brands[0].upper() if mem_preferred_brands[0] in ('bmw', 'vw') else mem_preferred_brands[0].title()} preference")
        if any(w in mem_low for w in ("child seat", "baby", "toddler", "infant", "isofix", "stroller", "kid")):
            memory_traits.append("child seat")
        if any(w in mem_low for w in ("additional driver", "co-driver", "second driver", "spouse drives", "partner drives")):
            memory_traits.append("co-driver")
        if any(w in mem_low for w in ("ski", "snowboard")):
            memory_traits.append("ski gear")
        if mem_protection_pref == "maximum":
            memory_traits.append("zero-deductible cover")
        elif mem_protection_pref in ("basic", "none", "balanced"):
            memory_traits.append(f"{mem_protection_pref} protection")
        if mem_mileage_rec == "unlimited":
            memory_traits.append("unlimited mileage")
        if not memory_traits:
            memory_traits.append("stored mobility preferences")

    ocr_is_van = any(
        w in ocr_low
        for w in ("cargo van", "transporter", "sprinter", "pax wardrobe", "236 cm", "moving box", "ikea pax")
    )
    ocr_is_convertible = any(w in ocr_low for w in ("convertible", "cabrio", "roadster"))
    ocr_passengers: Optional[int] = None
    m_ocr_pax = re.search(
        r"(?:passengers|pax|guests|people)\s*[:=]\s*(\d+)|(\d+)\s*(?:passengers|friends|people|adults|guests|pax)",
        ocr_low,
    )
    if m_ocr_pax:
        raw_pax = m_ocr_pax.group(1) or m_ocr_pax.group(2)
        ocr_passengers = max(1, min(7, int(raw_pax)))

    ocr_bags: Optional[int] = None
    m_ocr_bags = re.search(r"(\d+)\s*(?:duffel|suitcase|bag|weekender)", ocr_low)
    if m_ocr_bags:
        ocr_bags = max(1, min(6, int(m_ocr_bags.group(1))))

    if photo_cargo_liters == 0:
        if ocr_is_van:
            photo_cargo_liters = 2800
        elif "ski" in ocr_addons:
            photo_cargo_liters = 590
        elif ocr_bags:
            photo_cargo_liters = ocr_bags * 65

    ocr_pickup_query = _infer_pickup_from_text(ocr_corpus)
    ocr_destination = _infer_destination_from_text(ocr_corpus)

    # OCR flight arrival time fallback if calendar didn't provide one
    ocr_pickup_time: Optional[str] = None
    if not cal_pickup_time:
        m_ocr_arr = re.search(r"(?:arrival|arrives|landing|lh\s*\d+)[^\n]{0,30}?(\d{1,2}):(\d{2})", ocr_low)
        if m_ocr_arr:
            hh, mm = int(m_ocr_arr.group(1)), int(m_ocr_arr.group(2))
            tot = hh * 60 + mm + 30
            ocr_pickup_time = f"{(tot // 60) % 24:02d}:{tot % 60:02d}"

    # --- D. Shared Items & Voice (@kit.ShareKit & @kit.CoreSpeechKit) ---
    sig_chats: List[Dict[str, Any]] = []
    sig_browser: List[Dict[str, Any]] = []
    sig_reels: List[Dict[str, Any]] = []

    if chosen_cal:
        sig_chats.append(
            {
                "sender": "CalendarKit",
                "thread": "HarmonyOS Calendar",
                "text": f"{chosen_cal['title']} @ {chosen_cal['location']} ({chosen_cal['event']['start_iso']} to {chosen_cal['event']['end_iso']})",
                "is_trip_signal": True,
            }
        )
    for line in all_ocr_lines:
        sig_chats.append(
            {
                "sender": "CoreVisionKit OCR",
                "thread": "HarmonyOS OCR",
                "text": line,
                "is_trip_signal": True,
            }
        )

    shared_addons: List[str] = []
    for item in shared_items:
        src = (item["source"] or "chat").strip().lower()
        title = item["title"].strip()
        text = item["text"].strip()
        url = item["url"].strip()
        combined_item = f"{title} {text} {url}".strip()
        item_low = combined_item.lower()

        if src == "reel":
            hashtags = re.findall(r"#\w+", combined_item)
            vibe_tags: List[str] = []
            if any(w in item_low for w in ("porsche", "cayenne", "luxury", "range rover", "amg")):
                vibe_tags.append("luxury_upgrade")
            if any(w in item_low for w in ("suv", "cayenne", "x5", "x3", "q5", "powder", "ski")):
                vibe_tags.append("premium_suv")
            if any(w in item_low for w in ("convertible", "cabrio", "911", "roadster", "top-down")):
                vibe_tags.append("convertible")
            if any(w in item_low for w in ("van", "sprinter", "box van", "transporter")):
                vibe_tags.append("van")

            reel_poi = None
            if any(w in item_low for w in ("flexenpass", "arlberg", "stanton", "st. anton")):
                reel_poi = dict(_SCENIC_POIS["alpine_ski"])
            elif any(w in item_low for w in ("varenna", "bellagio", "lakecomo", "lake como")):
                reel_poi = dict(_SCENIC_POIS["lake_como"])
            elif any(w in item_low for w in ("ikea", "brunnthal")):
                reel_poi = dict(_SCENIC_POIS["ikea_move"])

            sig_reels.append(
                {
                    "title": title or text[:60],
                    "text": text,
                    "url": url,
                    "hashtags": hashtags,
                    "vibe_tags": vibe_tags,
                    "location_tag": _infer_destination_from_text(combined_item) or "",
                    "watch_signal": "HarmonyOS ShareKit Reel",
                    "poi": reel_poi,
                    "is_trip_signal": True,
                }
            )
        elif src == "browser":
            domain = urllib.parse.urlparse(url).netloc if url else "harmony-browser"
            sig_browser.append(
                {
                    "domain": domain,
                    "title": title,
                    "url": url,
                    "text": text,
                    "is_trip_signal": True,
                }
            )
            if text:
                sig_chats.append(
                    {
                        "sender": "ShareKit Browser",
                        "thread": domain,
                        "text": f"{title}: {text}".strip(": "),
                        "is_trip_signal": True,
                    }
                )
        else:
            if src == "knock_share" and any(w in item_low for w in ("driver", "drive", "split", "co-driver", "friend")):
                shared_addons.append("additional driver")
            sig_chats.append(
                {
                    "sender": f"ShareKit ({src})",
                    "thread": title or src,
                    "text": f"{title}: {text}".strip(": "),
                    "is_trip_signal": True,
                }
            )

    for mem in agent_memories:
        sig_chats.append(
            {
                "sender": "AI Agent Memory",
                "thread": "Third-Party AI Memory",
                "text": mem,
                "is_trip_signal": True,
            }
        )

    if voice_prompt:
        sig_chats.append(
            {
                "sender": "CoreSpeechKit Voice",
                "thread": "HarmonyOS Voice",
                "text": voice_prompt,
                "is_trip_signal": True,
            }
        )

    # Determine scenario_id & persona profile
    combined_all_low = " ".join(
        [cal_title, ocr_corpus, voice_prompt]
        + [f"{s['title']} {s['text']}" for s in shared_items]
    ).lower()

    if used_preset:
        scenario_id = used_preset
    elif clean_req["demo_preset"]:
        scenario_id = clean_req["demo_preset"]
    elif any(k in combined_all_low for k in ("ikea", "brunnthal", "pax wardrobe", "236 cm", "cargo van", "moving boxes")):
        scenario_id = "ikea_move"
    elif any(k in combined_all_low for k in ("lake como", "bellagio", "varenna", "911 cabrio")):
        scenario_id = "lake_como"
    elif any(k in combined_all_low for k in ("st. anton", "st anton", "arlberg", "snowboard", "ski crew")):
        scenario_id = "alpine_ski"
    else:
        scenario_id = "harmony_custom"

    profile = copy.deepcopy(_PRESET_PROFILES.get(scenario_id, _PRESET_PROFILES["harmony_custom"]))
    bay_hint = loc_bay_hint or profile["bay_hint"]

    overrides: Dict[str, Any] = {
        "pickup_date": cal_pickup_date,
        "pickup_time": cal_pickup_time or ocr_pickup_time,
        "return_date": cal_return_date,
        "return_time": cal_return_time,
        "tz_offset": tz_offset,
        "flight_buffered": cal_flight_buffered,
        "pickup_query": loc_pickup_query or cal_pickup_query or ocr_pickup_query,
        "destination": cal_destination or ocr_destination,
        "passengers": cal_passengers or ocr_passengers,
        "min_bags": ocr_bags,
        "transmission": ocr_transmission,
        "prefer_electric": ocr_prefer_electric,
        "addons_keywords": list(dict.fromkeys(ocr_addons + shared_addons)),
        "is_van": ocr_is_van,
        "is_convertible": ocr_is_convertible,
        "mem_protection_pref": mem_protection_pref,
        "mem_mileage_rec": mem_mileage_rec,
        "mem_preferred_brands": mem_preferred_brands,
        "mem_group_hint": mem_group_hint,
        "memory_traits": memory_traits,
        "cargo_liters": photo_cargo_liters,
        "flight_numbers": flight_numbers,
        "bay_hint": bay_hint,
        "geofence_event": geofence_event,
    }

    return {
        "device_id": device_id,
        "scenario_id": scenario_id,
        "used_preset": used_preset,
        "profile": profile,
        "signals": {
            "chats": sig_chats,
            "browser_history": sig_browser,
            "reels": sig_reels,
            "photos": processed_photos,
            "calendar_events": calendar_events,
            "ocr_texts": ocr_texts,
            "location": location_in,
            "shared_items": shared_items,
            "agent_memories": agent_memories,
            "voice_prompt": voice_prompt,
        },
        "origin_geo": origin_geo,
        "overrides": overrides,
        "privacy_counts": {
            "raw_items_scanned": raw_items_scanned,
            "clutter_discarded": clutter_discarded,
            "signals_retained": max(0, raw_items_scanned - clutter_discarded),
        },
    }


# ==============================================================================
# 4. Shared Intent & World Builder (Offline Fast-Mock vs Live World APIs)
# ==============================================================================

def _apply_structured_overrides(extracted: Dict[str, Any], harmony: Dict[str, Any]) -> Dict[str, Any]:
    """Applies high-confidence HarmonyOS Kit overrides with precedence over NLP/LLM guesses."""
    ov = harmony["overrides"]

    if ov.get("pickup_query"):
        extracted["pickup_query"] = _clean_pickup_query(ov["pickup_query"]) or extracted.get("pickup_query") or "Munich"
    else:
        extracted["pickup_query"] = _clean_pickup_query(extracted.get("pickup_query") or "") or "Munich"
    if ov.get("destination"):
        extracted["destination"] = ov["destination"]
    if ov.get("pickup_date"):
        extracted["pickup_date"] = ov["pickup_date"]
    if ov.get("pickup_time"):
        extracted["pickup_time"] = ov["pickup_time"]
    if ov.get("return_date"):
        extracted["return_date"] = ov["return_date"]
    if ov.get("return_time"):
        extracted["return_time"] = ov["return_time"]
    if ov.get("passengers") is not None:
        extracted["passengers"] = max(int(extracted.get("passengers") or 2), int(ov["passengers"]))
    if ov.get("min_bags") is not None:
        extracted["min_bags"] = max(int(extracted.get("min_bags") or 2), int(ov["min_bags"]))
    if ov.get("transmission"):
        extracted["transmission"] = ov["transmission"]
    if ov.get("prefer_electric"):
        extracted["prefer_electric"] = True
    if ov.get("mem_preferred_brands"):
        extracted["preferred_brands"] = list(ov["mem_preferred_brands"])

    if ov.get("is_van"):
        extracted["vehicle_type"] = 2
        extracted["preferred_car_groups"] = ["VAN", "MINI_VAN", "PICKUP_TRUCKS"]
        extracted["upgrade_car_groups"] = ["VAN"]
    elif ov.get("is_convertible") and int(extracted.get("passengers") or 2) <= 2:
        extracted["vehicle_type"] = 1
        extracted["preferred_car_groups"] = [
            "CONVERTIBLE",
            "LUXURY_CONVERTIBLE",
            "MIDSIZE_CONVERTIBLE",
            "PREMIUM_COUPE",
            "LUXURY_COUPE",
            "LUXURY_SEDAN",
        ]
        extracted["upgrade_car_groups"] = ["LUXURY_CONVERTIBLE", "LUXURY_COUPE", "LUXURY_SEDAN"]
    elif ov.get("mem_group_hint") == "suv":
        extracted["vehicle_type"] = 1
        extracted["preferred_car_groups"] = ["SUV", "MIDSIZE_SUV", "PREMIUM_SUV", "FULL_SIZE_SUV", "LUXURY_SUV"]
        extracted["upgrade_car_groups"] = ["LUXURY_SUV", "FULL_SIZE_LUXURY_SUV", "PREMIUM_SUV"]
    elif ov.get("mem_group_hint") == "mpv":
        extracted["vehicle_type"] = 1
        extracted["passengers"] = max(int(extracted.get("passengers") or 2), 6)
        extracted["preferred_car_groups"] = ["VAN", "MINI_VAN", "FULL_SIZE_SUV"]
    elif ov.get("mem_group_hint") == "wagon":
        extracted["vehicle_type"] = 1
        extracted["preferred_car_groups"] = ["STATION_WAGON", "SUV", "PREMIUM_SEDAN"]

    merged_addons = list(dict.fromkeys((extracted.get("desired_addons_keywords") or []) + (ov.get("addons_keywords") or [])))
    extracted["desired_addons_keywords"] = merged_addons

    # Ensure strictly future dates for SIXT Stage compatibility (same-day allowed when return_time > pickup_time)
    def_p, def_r = context_engine._default_dates()
    p_date = context_engine._sanitize_future_date(extracted.get("pickup_date"), def_p)
    r_date = context_engine._sanitize_future_date(extracted.get("return_date"), def_r)
    p_time = (extracted.get("pickup_time") or "10:00")[:5]
    r_time = (extracted.get("return_time") or "18:00")[:5]
    if r_date < p_date or (r_date == p_date and r_time <= p_time):
        r_date = (date.fromisoformat(p_date) + timedelta(days=2)).isoformat()
    extracted["pickup_date"] = p_date
    extracted["return_date"] = r_date
    extracted["pickup_time"] = p_time
    extracted["return_time"] = r_time
    extracted["tz_offset"] = ov.get("tz_offset") or "+01:00"
    return extracted


def _offline_geocode(query: str) -> Dict[str, Any]:
    key = (query or "").strip().lower()
    if key:
        for fk, fv in world_data._FALLBACK_GEO.items():
            if fk in key or key in fk:
                return {**fv, "source": "fast_mock_geo"}
    cc, country = _infer_country_from_geo(48.1351, 11.5820, query)
    return {
        "lat": 48.1351,
        "lon": 11.5820,
        "country_code": cc,
        "country": country,
        "display_name": query or "Munich, Germany",
        "source": "fast_mock_geo",
    }


def _offline_world_enrichment(
    origin_query: str,
    destination_query: str,
    origin_geo_override: Optional[Dict[str, Any]],
    scenario_id: str,
) -> Dict[str, Any]:
    """Zero-network <1ms world enrichment for fast_mock mode."""
    origin_geo = dict(origin_geo_override) if origin_geo_override else _offline_geocode(origin_query)
    dest_geo = _offline_geocode(destination_query)

    # Known crisp road distances matching real OSRM routes
    dest_low = (destination_query or "").lower()
    if any(k in dest_low for k in ("anton", "arlberg")):
        one_way_km = 216.4
        one_way_min = 162
    elif any(k in dest_low for k in ("como", "bellagio", "varenna")):
        one_way_km = 428.5
        one_way_min = 308
    elif any(k in dest_low for k in ("ikea", "brunnthal")):
        one_way_km = 19.6
        one_way_min = 24
    else:
        raw_km = world_data._haversine_km(origin_geo["lat"], origin_geo["lon"], dest_geo["lat"], dest_geo["lon"]) * 1.32
        one_way_km = round(max(18.0, raw_km), 1)
        one_way_min = max(22, int(round(one_way_km / 1.25)))

    roundtrip_km = int(round(one_way_km * 2.0 + 35))
    route = {
        "one_way_km": one_way_km,
        "roundtrip_km": roundtrip_km,
        "one_way_minutes": one_way_min,
        "source": "fast_mock_route",
    }

    if scenario_id == "alpine_ski" or any(k in dest_low for k in ("anton", "arlberg", "zermatt", "chamonix", "kitzbühel", "kitzbuehel", "innsbruck", "cortina")):
        weather = {
            "condition": "Moderate snowfall",
            "temp_min_c": -6.2,
            "temp_max_c": -1.4,
            "snowfall_cm": 11.5,
            "precip_mm": 4.2,
            "max_wind_kmh": 34.0,
            "is_winter_conditions": True,
            "road_risk_level": "high",
            "summary": "Fast-Mock Alpine Weather: Moderate snowfall (-6.2°C to -1.4°C, 11.5 cm snowfall, wind 34 km/h)",
            "source": "fast_mock_weather",
        }
    elif scenario_id == "lake_como" or any(k in dest_low for k in ("como", "bellagio", "garda", "gardasee", "riva", "milan", "venice", "verona")):
        weather = {
            "condition": "Mainly clear",
            "temp_min_c": 11.4,
            "temp_max_c": 19.8,
            "snowfall_cm": 0.0,
            "precip_mm": 0.5,
            "max_wind_kmh": 14.0,
            "is_winter_conditions": False,
            "road_risk_level": "medium",
            "summary": "Fast-Mock Lake Weather: Mainly clear (11.4°C to 19.8°C, wind 14 km/h)",
            "source": "fast_mock_weather",
        }
    else:
        weather = {
            "condition": "Partly cloudy",
            "temp_min_c": 4.5,
            "temp_max_c": 11.2,
            "snowfall_cm": 0.0,
            "precip_mm": 1.2,
            "max_wind_kmh": 16.0,
            "is_winter_conditions": False,
            "road_risk_level": "medium",
            "summary": "Fast-Mock Regional Weather: Partly cloudy (4.5°C to 11.2°C, wind 16 km/h)",
            "source": "fast_mock_weather",
        }

    cross_border = origin_geo["country_code"] != dest_geo["country_code"]
    return {
        "origin_geo": origin_geo,
        "dest_geo": dest_geo,
        "route": route,
        "weather": weather,
        "cross_border": cross_border,
        "cross_border_country": dest_geo["country"] if cross_border else None,
        "live_sources": [origin_geo["source"], route["source"], weather["source"]],
    }


def _assemble_context_res(
    harmony: Dict[str, Any],
    extracted: Dict[str, Any],
    world: Dict[str, Any],
    ai_engine: str,
) -> Dict[str, Any]:
    signals = harmony["signals"]
    ov = harmony["overrides"]
    profile = harmony["profile"]
    p_counts = harmony["privacy_counts"]

    route_km = int(world["route"]["roundtrip_km"])
    weather = world["weather"]
    cross_border = bool(world["cross_border"])
    cross_country = world["cross_border_country"]

    addons_kw = list(dict.fromkeys(extracted.get("desired_addons_keywords") or []))
    if cross_border and "cross border" not in addons_kw:
        addons_kw.append("cross border")
    if weather.get("is_winter_conditions"):
        if "winter" not in addons_kw and "snow" not in addons_kw:
            addons_kw.append("snow")

    risk = weather.get("road_risk_level", "medium")
    mem_prot = ov.get("mem_protection_pref")
    if mem_prot == "maximum":
        prot_pref = "maximum"
    elif mem_prot in ("basic", "none", "balanced") and risk not in ("high",) and not weather.get("is_winter_conditions"):
        prot_pref = mem_prot
    elif risk in ("high", "medium_high") or weather.get("is_winter_conditions") or cross_border:
        prot_pref = "maximum"
    else:
        prot_pref = "balanced"

    mileage_rec = "unlimited" if (route_km >= 650 or ov.get("mem_mileage_rec") == "unlimited") else "smart_fit"
    memory_traits = list(ov.get("memory_traits") or [])
    sig_reels = signals.get("reels") or []
    pois = [r["poi"] for r in sig_reels if r.get("poi")]
    dream_reel = next(
        (r for r in sig_reels if any(t in (r.get("vibe_tags") or []) for t in ("luxury_upgrade", "premium_suv", "convertible", "van"))),
        None,
    )
    cargo_liters = max(int(ov.get("cargo_liters") or 0), sum(int(p.get("inferred_volume_liters", 0)) for p in (signals.get("photos") or [])))

    p_date = extracted["pickup_date"]
    r_date = extracted["return_date"]
    p_time = extracted["pickup_time"]
    r_time = extracted["return_time"]
    tz_offset = extracted.get("tz_offset") or "+01:00"
    bay_hint = ov.get("bay_hint") or f"{extracted['pickup_query']} · SIXT Express Bay"

    raw_why_car = _strip_pii_text(extracted.get("why_car_rationale") or "")
    if raw_why_car:
        if memory_traits and "memory" not in raw_why_car.lower():
            why_car_rationale = f"{raw_why_car.rstrip('.')} (AI memory cues: {', '.join(memory_traits[:3])})."
        else:
            why_car_rationale = raw_why_car
    else:
        mem_clause = f"; AI agent memory: {', '.join(memory_traits[:3])}" if memory_traits else ""
        why_car_rationale = (
            f"Matched to HarmonyOS signals: {int(extracted.get('passengers') or 2)} seats"
            + (f", {cargo_liters}L+ gear space" if cargo_liters > 0 else "")
            + (", electric drive" if extracted.get("prefer_electric") else "")
            + (", automatic-only" if extracted.get("transmission") == "automatic" else "")
            + (", manual preference" if extracted.get("transmission") == "manual" else "")
            + (", cargo van fit" if int(extracted.get("vehicle_type") or 1) == 2 else "")
            + mem_clause
            + "."
        )

    intent: Dict[str, Any] = {
        "trip_title": extracted.get("trip_title") or f"{extracted['pickup_query']} → {extracted['destination'].split(',')[0]}",
        "trip_subtitle": f"{extracted['pickup_query']} → {extracted['destination']}",
        "pickup_query": extracted["pickup_query"],
        "destination": extracted["destination"],
        "pickup_date": p_date,
        "pickup_time": p_time,
        "return_date": r_date,
        "return_time": r_time,
        "tz_offset": tz_offset,
        "passengers": int(extracted.get("passengers") or 2),
        "min_bags": int(extracted.get("min_bags") or 2),
        "cargo_liters": cargo_liters,
        "min_cargo_liters": cargo_liters,
        "transmission": extracted.get("transmission"),
        "vehicle_type": int(extracted.get("vehicle_type") or 1),
        "prefer_electric": bool(extracted.get("prefer_electric", False)),
        "preferred_brands": list(extracted.get("preferred_brands") or ov.get("mem_preferred_brands") or []),
        "memory_traits": memory_traits,
        "preferred_car_groups": extracted.get("preferred_car_groups") or ["SUV", "MIDSIZE_SUV", "PREMIUM_SEDAN"],
        "upgrade_car_groups": extracted.get("upgrade_car_groups") or ["LUXURY_SUV", "PREMIUM_SUV", "LUXURY_SEDAN"],
        "desired_addons_keywords": addons_kw,
        "protection_preference": prot_pref,
        "estimated_roundtrip_km": route_km,
        "one_way_km": world["route"]["one_way_km"],
        "one_way_minutes": world["route"]["one_way_minutes"],
        "mileage_recommendation": mileage_rec,
        "weather_summary": weather["summary"],
        "weather_live": weather,
        "route_live": world["route"],
        "origin_geo": world["origin_geo"],
        "dest_geo": world["dest_geo"],
        "world_live_sources": world["live_sources"],
        "road_risk_level": risk,
        "cross_border": cross_border,
        "cross_border_country": cross_country,
        "bay_hint": bay_hint,
        "driver": copy.deepcopy(profile["persona"]),
        "dream_reel_title": (dream_reel["title"] if dream_reel else None) or extracted.get("dream_reel_title"),
        "reel_pois": pois,
        "ai_engine": ai_engine,
        "trip_summary": _strip_pii_text(extracted.get("trip_summary") or "")
        or (
            f"{int(extracted.get('passengers') or 2)} travelers · {extracted['pickup_query']} → "
            f"{extracted['destination']} ({p_date} to {r_date}, ~{route_km} km round-trip)."
        ),
        "why_car_rationale": why_car_rationale,
        "why_protection_rationale": (
            f"{weather['condition']} ({weather['temp_min_c']}°C to {weather['temp_max_c']}°C). "
            + (
                "All Inclusive zero-deductible cover selected from AI memory and trip conditions."
                if prot_pref == "maximum" and mem_prot == "maximum"
                else (
                    "All Inclusive zero-deductible cover selected for winter/cross-border conditions."
                    if prot_pref == "maximum"
                    else (
                        "Basic protection selected per AI agent memory preference."
                        if prot_pref == "basic"
                        else (
                            "No extra protection selected per AI agent memory preference."
                            if prot_pref == "none"
                            else "Smart Protection selected for balanced regional coverage."
                        )
                    )
                )
            )
        ),
        "why_mileage_rationale": (
            f"Route is {world['route']['one_way_km']} km each way (~{route_km} km round-trip, {world['route']['one_way_minutes']} min). "
            + (
                "Unlimited kilometers selected per AI memory preference and distance buffer."
                if mileage_rec == "unlimited" and ov.get("mem_mileage_rec") == "unlimited"
                else (
                    "Unlimited kilometers prevents distance overage fees."
                    if mileage_rec == "unlimited"
                    else "Included kilometer allowance covers the trip with comfortable margin."
                )
            )
        ),
    }

    tokens_shared = _build_privacy_tokens(intent, ov.get("flight_numbers") or [])
    raw_scanned = int(p_counts["raw_items_scanned"])
    clutter_disc = int(p_counts["clutter_discarded"])
    retained = int(p_counts["signals_retained"])

    privacy_firewall: Dict[str, Any] = {
        "raw_items_scanned": raw_scanned,
        "raw_items_filtered": raw_scanned,
        "clutter_discarded": clutter_disc,
        "noise_discarded": clutter_disc,
        "signals_retained": retained,
        "pii_leaked": 0,
        "pii_leaked_to_sixt": 0,
        "tokens_shared": tokens_shared,
        "shared_with_sixt_mcp": {
            "pickup_query": intent["pickup_query"],
            "pickup_date": intent["pickup_date"],
            "pickup_time": intent["pickup_time"],
            "return_date": intent["return_date"],
            "return_time": intent["return_time"],
            "passengers": intent["passengers"],
            "min_bags": intent["min_bags"],
            "transmission": intent["transmission"],
            "vehicle_type": intent["vehicle_type"],
            "car_group_preferences": intent["preferred_car_groups"][:4],
            "protection_tier": intent["protection_preference"],
            "addon_intents": intent["desired_addons_keywords"],
            "live_route_km": intent["estimated_roundtrip_km"],
            "cross_border": intent["cross_border"],
        },
        "local_only_redacted": [
            f"{len(signals.get('calendar_events') or [])} CalendarKit events filtered on-device ({clutter_disc} clutter dropped)",
            f"{len(signals.get('ocr_texts') or [])} CoreVisionKit OCR notes distilled locally",
            f"{len(signals.get('photos') or [])} MediaLibraryKit photos processed without PII leakage",
            f"{len(signals.get('shared_items') or [])} ShareKit items distilled into anonymous tokens",
            f"{len(signals.get('agent_memories') or [])} third-party AI agent memories distilled locally (PII redacted)",
        ],
        "privacy_mode": "HarmonyOS On-Device Edge Distillation",
    }

    baseline_cap_km = 900
    overage_km = max(0, route_km - baseline_cap_km)
    margin_km = max(0, baseline_cap_km - route_km)
    est_overage_eur = round(overage_km * 0.36, 2)
    origin_cc = world["origin_geo"].get("country_code", "DE")
    dest_cc = world["dest_geo"].get("country_code", "DE")

    world_intel: Dict[str, Any] = {
        "origin_geo": world["origin_geo"],
        "dest_geo": world["dest_geo"],
        "route": world["route"],
        "weather": world["weather"],
        "cross_border": cross_border,
        "cross_border_country": cross_country,
        "live_sources": world["live_sources"],
        "quantified_rationale": [
            {
                "label": "Route & Mileage Break-Even",
                "metric": f"{world['route']['one_way_km']} km one-way · ~{route_km} km round-trip ({world['route']['one_way_minutes']} min)",
                "explanation": (
                    f"Estimated {route_km} km route exceeds a {baseline_cap_km} km cap by {overage_km} km."
                    if overage_km > 0
                    else f"Estimated {route_km} km route fits inside a {baseline_cap_km} km cap with {margin_km} km buffer."
                ),
                "savings_or_impact": (
                    f"Unlimited km avoids ~{est_overage_eur:.2f} EUR overage"
                    if overage_km > 0
                    else f"{margin_km} km safety margin under base allowance"
                ),
            },
            {
                "label": "Weather & Protection",
                "metric": f"{weather['temp_min_c']}°C to {weather['temp_max_c']}°C · {weather['snowfall_cm']} cm snow",
                "explanation": f"{weather['condition']} at destination (road risk: {risk}).",
                "savings_or_impact": (
                    "All Inclusive Protection (€0 deductible) selected"
                    if prot_pref == "maximum"
                    else "Smart Protection (€0 glass & tire deductible) selected"
                ),
            },
            {
                "label": "Cross-Border Compliance",
                "metric": f"{origin_cc} -> {dest_cc}" + (f" ({cross_country})" if cross_border and cross_country else " (Domestic)"),
                "explanation": (
                    f"Crosses international border from {origin_cc} into {dest_cc}."
                    if cross_border
                    else f"Remains within {origin_cc} domestic borders."
                ),
                "savings_or_impact": "Cross-Border Permit (UF) auto-included" if cross_border else "No cross-border surcharge required",
            },
        ],
    }

    llm_poi_name = str(extracted.get("scenic_poi_name") or "").strip()
    if llm_poi_name and not pois:
        pois = [
            {
                "name": llm_poi_name,
                "location": str(extracted.get("scenic_poi_location") or intent["destination"]).strip(),
                "detour_minutes": 12,
                "pitch": str(extracted.get("scenic_poi_pitch") or f"Recommended scenic stop near {intent['destination']}.").strip(),
            }
        ]
    scenic_poi = _resolve_scenic_poi(harmony["scenario_id"], intent["destination"], pois)

    return {
        "scenario_id": harmony["scenario_id"],
        "device_id": harmony["device_id"],
        "scenario": profile,
        "signals": signals,
        "intent": intent,
        "world_intel": world_intel,
        "privacy_firewall": privacy_firewall,
        "scenic_poi": scenic_poi,
    }


# ==============================================================================
# 5. Stateful Fast-Mock Engine (<50ms, Zero External Network / LLM / Disk I/O)
# ==============================================================================

def _build_fast_mock_fleet(scenario_id: str, intent: Dict[str, Any]) -> Tuple[Dict[str, Any], Dict[str, Any], List[Dict[str, Any]]]:
    days = orchestrator._rental_days(intent)
    pax = int(intent.get("passengers") or 2)
    bags = int(intent.get("min_bags") or 2)
    trans = "Automatic" if (intent.get("transmission") or "automatic").lower() == "automatic" else "Manual"
    prefs = [g.upper() for g in (intent.get("preferred_car_groups") or [])]
    kws = [k.lower() for k in (intent.get("desired_addons_keywords") or [])]

    def _offer(
        oid: str,
        title: str,
        subtitle: str,
        grp: str,
        png: str,
        price: float,
        o_pax: int,
        o_bags: int,
        is_ev: bool = False,
        o_trans: Optional[str] = None,
        cdn_base: str = _SIXT_CAR_CDN,
    ) -> Dict[str, Any]:
        return {
            "offer_id": oid,
            "offer_matrix_id": "fm-matrix",
            "title": title,
            "subtitle": subtitle,
            "body_style": subtitle,
            "group_type": grp,
            "transmission": o_trans or trans,
            "passengers": o_pax,
            "bags": o_bags,
            "is_electric": is_ev,
            "is_hybrid": False,
            "price_total": round(price, 2),
            "currency": "EUR",
            "price_per_day": round(price / max(1, days), 2),
            "image": f"{cdn_base}/{png}",
        }

    is_van = intent.get("vehicle_type") == 2 or scenario_id == "ikea_move"
    is_convertible = (scenario_id == "lake_como" or any("CONVERTIBLE" in g for g in prefs)) and pax <= 2 and not is_van
    is_mpv = (pax >= 6 or (any(g in ("VAN", "MINI_VAN") for g in prefs) and intent.get("vehicle_type") == 1)) and not is_van
    is_suv = scenario_id == "alpine_ski" or any("SUV" in g for g in prefs) or "ski" in kws or pax >= 4 or bags >= 4

    if is_van:
        primary = _offer("FM-PRIMARY", "Mercedes-Benz Sprinter", "Cargo Van · Automatic", "VAN", "mb-sprinter-box-silver-sx-2021.png", 98.40, 3, 6, False, "Automatic", _SIXT_TRUCK_CDN)
        upgrade = _offer("FM-UPGRADE", "Iveco Daily Box Van", "Box Van · Tail Lift", "VAN", "iveco-daily-koffer70-weiss-2019-sx.png", 129.00, 3, 8, False, "Automatic", _SIXT_TRUCK_CDN)
        alts = [
            _offer("FM-ALT-1", "VW Crafter Cargo", "Cargo Van · High Roof", "VAN", "vw-crafter-kasten-short-high-white-2019-sx.png", 94.00, 3, 6, False, "Manual", _SIXT_TRUCK_CDN),
            _offer("FM-ALT-2", "VW Transporter", "Compact Van · Easy Park", "MINI_VAN", "vw-transporter-cargo-white-2026-sx.png", 79.00, 3, 4, False, "Automatic", _SIXT_TRUCK_CDN),
            _offer("FM-ALT-3", "Mercedes-Benz eVito", "Electric Cargo Van · Automatic", "VAN", "vw-id-buzz-van-white-2023-sx.png", 89.00, 3, 5, True, "Automatic", _SIXT_TRUCK_CDN),
        ]
    elif is_convertible:
        primary = _offer("FM-PRIMARY", "BMW Z4 Roadster", "Convertible · Automatic", "CONVERTIBLE", "bmw-2er-cabrio-2d-weiss-offen-2017.png", 268.00, 2, 2, False, "Automatic")
        upgrade = _offer("FM-UPGRADE", "Porsche 911 Cabrio", "Luxury Convertible · Dream Upgrade", "LUXURY_CONVERTIBLE", "bmw-8-convertible-2d-black-2023-JV.png", 495.00, 2, 2, False, "Automatic")
        alts = [
            _offer("FM-ALT-1", "BMW 4 Series Convertible", "4-Seat Convertible · Automatic", "MIDSIZE_CONVERTIBLE", "mazda-mx5-2d-grau-offen-2018.png", 289.00, 4, 2, False, "Automatic"),
            _offer("FM-ALT-2", "Porsche Taycan", "Electric GT · Automatic", "LUXURY_SEDAN", "audi-a6-etron-sportback-silver-2025.png", 395.00, 4, 3, True, "Automatic"),
            _offer("FM-ALT-3", "BMW 3 Series Touring", "Station Wagon · Smart Value", "STATION_WAGON", "bmw-5-touring-stw-black-2024.png", 189.00, 5, 4, False, "Automatic"),
        ]
    elif is_mpv:
        primary = _offer("FM-PRIMARY", "VW Multivan 7-Seater", "Full-Size MPV · Automatic", "VAN", "vw-touran-van-grey-2021.png", 245.00, 7, 5, False, "Automatic")
        upgrade = _offer("FM-UPGRADE", "Mercedes-Benz V-Class", "Luxury 7-Seater · Automatic", "LUXURY_VAN", "vw-caddy-maxi-silver-2021.png", 339.00, 7, 6, False, "Automatic")
        alts = [
            _offer("FM-ALT-1", "BMW X5 xDrive", "Full-Size SUV · Automatic", "FULL_SIZE_SUV", "bmw-x7-m60-suv-grey-2025.png", 299.00, 5, 5, False, "Automatic"),
            _offer("FM-ALT-2", "BMW X3 xDrive", "Premium SUV · Automatic", "SUV", "bmw-ix1-suv-silver-2023.png", 214.50, 5, 4, False, "Automatic"),
            _offer("FM-ALT-3", "BMW 3 Series Touring", "Station Wagon · Smart Value", "STATION_WAGON", "bmw-5-touring-stw-black-2024.png", 189.00, 5, 4, False, "Automatic"),
        ]
    elif is_suv:
        primary = _offer("FM-PRIMARY", "BMW X3 xDrive", "SUV · Automatic", "SUV", "bmw-ix1-suv-silver-2023.png", 214.50, 5, 4, False, "Automatic")
        upgrade = _offer("FM-UPGRADE", "Porsche Cayenne", "Luxury SUV · Dream Upgrade", "LUXURY_SUV", "bmw-x7-m60-suv-grey-2025.png", 349.00, 5, 5, False, "Automatic")
        alts = [
            _offer("FM-ALT-1", "Audi Q5 quattro", "Premium AWD SUV · Automatic", "PREMIUM_SUV", "audi-q2-suv-silver-2021.png", 238.00, 5, 4, False, "Automatic"),
            _offer("FM-ALT-2", "BMW iX1 xDrive30", "Electric AWD SUV · Automatic", "SUV", "bmw-ix1-suv-silver-2023.png", 229.00, 5, 4, True, "Automatic"),
            _offer("FM-ALT-3", "BMW 1 Series", "Compact · Smart Value", "COMPACT", "seat-ibiza-hatch-4d-grey-2021-JV.png", 149.00, 5, 2, False, "Automatic"),
        ]
    else:
        primary = _offer("FM-PRIMARY", "BMW 3 Series Touring", "Station Wagon · Automatic", "STATION_WAGON", "bmw-5-touring-stw-black-2024.png", 189.00, 5, 4, False, trans)
        upgrade = _offer("FM-UPGRADE", "BMW 5 Series Sedan", "Luxury Sedan · Automatic", "LUXURY_SEDAN", "bmw-5-sedan-4d-grey-2024-JV.png", 289.00, 5, 4, False, "Automatic")
        alts = [
            _offer("FM-ALT-1", "BMW X3 xDrive", "SUV · Automatic", "SUV", "bmw-ix1-suv-silver-2023.png", 214.50, 5, 4, False, "Automatic"),
            _offer("FM-ALT-2", "BMW i4 eDrive40", "Electric Gran Coupe · Automatic", "PREMIUM_SEDAN", "bmw-i4-4d-white-2023.png", 235.00, 5, 3, True, "Automatic"),
            _offer("FM-ALT-3", "BMW 1 Series", "Compact · Smart Value", "COMPACT", "seat-ibiza-hatch-4d-grey-2021-JV.png", 135.00, 5, 2, False, trans),
        ]

    # If user explicitly asked for electric (e.g. via AI agent memories or voice), promote the EV alternative to primary
    if intent.get("prefer_electric") and not primary["is_electric"]:
        ev_idx = next((i for i, a in enumerate(alts) if a.get("is_electric")), None)
        if ev_idx is not None:
            ev_car = alts[ev_idx]
            alts[ev_idx] = primary
            primary = ev_car
    else:
        # Honor brand preference from AI agent memories when not overriding EV selection
        pref_brands = [str(b).lower() for b in (intent.get("preferred_brands") or []) if b]
        if pref_brands and not any(b in primary["title"].lower() for b in pref_brands):
            brand_idx = next(
                (i for i, a in enumerate(alts) if any(b in a["title"].lower() for b in pref_brands)),
                None,
            )
            if brand_idx is not None:
                brand_car = alts[brand_idx]
                alts[brand_idx] = primary
                primary = brand_car

    return primary, upgrade, alts


def create_fast_mock_session(req: Dict[str, Any]) -> Dict[str, Any]:
    """Creates a full stateful fast-mock session in <50ms (zero network/LLM/disk I/O)."""
    harmony = extract_harmony_signals(req)
    signals = harmony["signals"]

    extracted = context_engine._extract_raw_nlp(
        signals["chats"],
        signals["browser_history"],
        signals["reels"],
        signals["photos"],
    )
    extracted = _apply_structured_overrides(extracted, harmony)

    world = _offline_world_enrichment(
        origin_query=extracted["pickup_query"],
        destination_query=extracted["destination"],
        origin_geo_override=harmony["origin_geo"],
        scenario_id=harmony["scenario_id"],
    )

    context_res = _assemble_context_res(
        harmony=harmony,
        extracted=extracted,
        world=world,
        ai_engine="HarmonyOS Fast-Mock Engine",
    )
    intent = context_res["intent"]

    primary, upgrade, alts = _build_fast_mock_fleet(harmony["scenario_id"], intent)
    price = float(primary["price_total"])

    avail_mileage_plans = [
        {
            "plan_number": "1",
            "title": "900 km",
            "description": "Includes 900 km total allowance",
            "extra_mileage_cost": "0.36 EUR",
            "price_label": "0.00 EUR one-time",
            "is_selected": False,
        },
        {
            "plan_number": "2",
            "title": "Unlimited kilometers",
            "description": "Drive with zero distance caps",
            "extra_mileage_cost": "0.00 EUR",
            "price_label": "24.00 EUR one-time",
            "is_selected": False,
        },
    ]
    avail_packages = [
        {
            "id": "999999",
            "name": "Basic / No Extra Protection",
            "stars": 0,
            "price": 0.0,
            "price_label": "0.00 EUR / day",
            "deductible_text": "Standard excess",
            "features": [],
            "is_selected": False,
        },
        {
            "id": "1001616",
            "name": "Basic Protection",
            "stars": 1,
            "price": 11.50,
            "price_label": "11.50 EUR / day",
            "deductible_text": "Reduced excess",
            "features": ["Collision damage waiver"],
            "is_selected": False,
        },
        {
            "id": "1005197",
            "name": "Smart Protection",
            "stars": 2,
            "price": 16.90,
            "price_label": "16.90 EUR / day",
            "deductible_text": "€0 glass & tire deductible",
            "features": ["Glass & tire cover", "Reduced excess"],
            "is_selected": False,
        },
        {
            "id": "1004532",
            "name": "All Inclusive Protection",
            "stars": 3,
            "price": 21.36,
            "price_label": "21.36 EUR / day",
            "deductible_text": "€0 deductible",
            "features": ["Zero deductible", "Glass, tire & interior cover"],
            "is_selected": False,
        },
    ]
    avail_addons = [
        {
            "charge_code": "SR",
            "title": "Ski rack",
            "description": "Roof-mounted rack for skis or snowboards",
            "price_label": "12.00 EUR / day",
            "max_quantity": 1,
            "is_selected": False,
        },
        {
            "charge_code": "SC",
            "title": "Snow chains",
            "description": "Winter snow chains for Alpine passes",
            "price_label": "9.50 EUR / day",
            "max_quantity": 1,
            "is_selected": False,
        },
        {
            "charge_code": "CS",
            "title": "Child seat",
            "description": "ISOFIX child safety seat",
            "price_label": "11.00 EUR / day",
            "max_quantity": 2,
            "is_selected": False,
        },
        {
            "charge_code": "AD",
            "title": "Additional driver",
            "description": "Authorized second driver (Knock-to-Share)",
            "price_label": "10.50 EUR / day",
            "max_quantity": 2,
            "is_selected": False,
        },
        {
            "charge_code": "UF",
            "title": "Cross-border permit",
            "description": "Cross-border authorization",
            "price_label": "15.00 EUR one-time",
            "max_quantity": 1,
            "is_selected": False,
        },
    ]

    chosen_plan = orchestrator._choose_mileage_plan(avail_mileage_plans, intent) or avail_mileage_plans[0]
    chosen_pkg = orchestrator._choose_protection(avail_packages, intent.get("protection_preference", "maximum")) or avail_packages[-1]
    chosen_addons = orchestrator._choose_addons(avail_addons, intent.get("desired_addons_keywords", []))

    fm_booking_id = f"fm-{uuid.uuid4().hex[:10]}"
    summary: Dict[str, Any] = {
        "booking_id": fm_booking_id,
        "vehicle": {
            "title": primary["title"],
            "sub_title": primary["subtitle"],
            "image": primary["image"],
            "transmission": primary["transmission"],
            "passengers": primary["passengers"],
            "bags": primary["bags"],
            "is_electric": primary["is_electric"],
        },
        "pickup_at": f"{intent['pickup_date']} {intent['pickup_time']}:00",
        "return_at": f"{intent['return_date']} {intent['return_time']}:00",
        "pickup_location": intent["pickup_query"],
        "return_location": intent["pickup_query"],
        "mileage_plan": {
            "plan_number": chosen_plan["plan_number"],
            "label": chosen_plan["title"],
            "title": chosen_plan["title"],
            "price_label": chosen_plan["price_label"],
        },
        "protection": {
            "id": chosen_pkg["id"],
            "name": chosen_pkg["name"],
            "price": chosen_pkg["price"],
            "price_label": chosen_pkg["price_label"],
        },
        "add_ons": [
            {
                "charge_code": a["charge_code"],
                "title": a["title"],
                "quantity": a.get("quantity", 1),
                "price_label": a.get("price_label", "0.00 EUR"),
            }
            for a in chosen_addons
        ],
        "total_price": f"{price:.2f} EUR",
        "currency": "EUR",
        "payment_plan": "pay on pickup",
        "driver": intent["driver"],
        "terms": [
            {
                "consent_id": "TEXT_MESSAGE_V2",
                "type": "text_message_v2",
                "required": False,
                "confirmation": "optional",
                "text": "Receive rental updates via SMS/WhatsApp",
            },
            {
                "consent_id": "NO_SMS",
                "type": "no_text_message",
                "required": False,
                "confirmation": "optional",
                "text": "Opt out of SMS updates",
            },
            {
                "consent_id": "DISCLOSURE_CONSENT",
                "type": "disclosure",
                "required": False,
                "confirmation": "none",
                "text": "Privacy and rental disclosure",
            },
        ],
    }

    origin_geo = intent["origin_geo"]
    branch_name = intent["pickup_query"]
    bay_hint = intent["bay_hint"]
    location_meta = {
        "location_id": "BRANCH:11",
        "location_selection_id": "fm-loc",
        "title": branch_name,
        "branch_name": branch_name,
        "formatted_address": origin_geo.get("display_name") or f"{branch_name}, Germany",
        "lat": float(origin_geo.get("lat", 48.1351)),
        "lon": float(origin_geo.get("lon", 11.5820)),
        "opening_hours": "Mon–Sun 06:00–23:00",
        "bay_hint": bay_hint,
    }

    steps_log = [
        {"step": i, "title": title, "detail": "Fast-mock staged", "status": "done"}
        for i, title in enumerate(
            (
                "SuggestLocations",
                "SelectLocation",
                "GetOffers",
                "CreateBooking",
                "Mileage Plan",
                "Protection Package",
                "Trip Add-Ons",
                "ConfigureDriver",
                "GetBookingSummary",
            ),
            start=1,
        )
    ]

    session_data: Dict[str, Any] = {
        "device_id": harmony["device_id"],
        "mode": "fast_mock",
        "status": "staged_awaiting_confirmation",
        "scenario_id": harmony["scenario_id"],
        "scenario": context_res["scenario"],
        "signals": context_res["signals"],
        "intent": intent,
        "world_intel": context_res["world_intel"],
        "privacy_firewall": context_res["privacy_firewall"],
        "scenic_poi": context_res["scenic_poi"],
        "location": location_meta,
        "offer_matrix_id": "fm-matrix",
        "selected_offer": primary,
        "upgrade_offer": upgrade,
        "alternate_offers": alts,
        "booking_id": fm_booking_id,
        "currency": "EUR",
        "summary": summary,
        "available_mileage_plans": avail_mileage_plans,
        "available_packages": avail_packages,
        "available_addons": avail_addons,
        "reservation_id": None,
        "digital_key": None,
        "live_booking": None,
        "cancel_preview": None,
        "cockpit_state": orchestrator._default_cockpit_state(bay_hint=bay_hint),
        "steps": steps_log,
        "mcp_steps_completed": 9,
        "cancel_fee": "",
        "is_healed": False,
        "heal_alert_banner": "",
        "last_heal_summary": "",
        "copilot_intro": "",
        "spoken_reply": "",
        "copilot_history": [],
        "chaos_history": [],
        "_offline_base_price": price,
    }

    orchestrator._recompute_offline_summary_pricing(session_data, base_vehicle_price=price)
    orchestrator._sync_catalog_selections(session_data)

    raw_spoken = (
        f"Staged a {primary['title']} at {branch_name} for {intent['pickup_time']} "
        f"with {chosen_pkg['name']}, {session_data['summary']['total_price']} total pay on arrival. "
        f"Ready to lock it in, or swap to the {upgrade['title']}?"
    )
    spoken = _clean_spoken_reply(raw_spoken, max_words=45)
    session_data["spoken_reply"] = spoken
    session_data["copilot_intro"] = spoken
    session_data["copilot_history"] = [{"role": "assistant", "text": spoken, "ts": time.time()}]

    orchestrator.sessions.create(session_data)
    return session_data


# ==============================================================================
# 6. Live HarmonyOS Staging Pipeline (Forced LLM Gateway + World APIs + MCP 1-9)
# ==============================================================================

def stage_live_harmony_session(req: Dict[str, Any]) -> Dict[str, Any]:
    """Runs forced SIXT LLM Gateway JSON-schema extraction -> Live Nominatim/OSRM/Open-Meteo
    -> Live SIXT Stage MCP Steps 1-9.

    Avoids regex intent extraction completely and never silently degrades to regex or offline mock;
    raises LLMGatewayError or SixtMCPError if either upstream fails.
    """
    clean_req = validate_sense_request(req)
    device_id = clean_req["device_id"] or "harmony-device"

    has_trip_signals = bool(
        clean_req["calendar_events"]
        or clean_req["ocr_texts"]
        or clean_req["photos"]
        or clean_req["location"] is not None
        or clean_req["shared_items"]
        or clean_req["voice_prompt"].strip()
    )
    use_preset = (not has_trip_signals and bool(clean_req["demo_preset"])) or (
        not has_trip_signals and not clean_req["agent_memories"]
    )

    used_preset = ""
    if use_preset:
        used_preset = clean_req["demo_preset"] or "alpine_ski"
        preset_payload = _build_native_preset_payload(used_preset)
        raw_signals: Dict[str, Any] = {
            "calendar_events": preset_payload["calendar_events"],
            "ocr_texts": preset_payload["ocr_texts"],
            "photos": preset_payload["photos"],
            "location": preset_payload["location"],
            "shared_items": preset_payload["shared_items"],
            "agent_memories": clean_req["agent_memories"],
            "voice_prompt": preset_payload["voice_prompt"],
        }
    else:
        raw_signals = {
            "calendar_events": clean_req["calendar_events"],
            "ocr_texts": clean_req["ocr_texts"],
            "photos": clean_req["photos"],
            "location": clean_req["location"],
            "shared_items": clean_req["shared_items"],
            "agent_memories": clean_req["agent_memories"],
            "voice_prompt": clean_req["voice_prompt"].strip(),
        }

    # Extract raw image data URLs (header inspection only, no NLP regex) for multimodal vision
    photo_data_urls: List[str] = []
    for p in raw_signals["photos"]:
        if p.get("image_b64"):
            inspected = _inspect_image_b64(p["image_b64"])
            if inspected["data_url"]:
                photo_data_urls.append(inspected["data_url"])

    # Forced LLM Gateway extraction with strict JSON schema (raises LLMGatewayError on failure)
    extracted = context_engine.extract_trip_intent_via_llm(
        raw_signals,
        photo_data_urls=photo_data_urls,
    )
    ai_engine = "SIXT LLM Gateway (Forced Strict JSON Schema)"

    # If client provided valid GPS coordinates, pass them directly as origin_geo to avoid redundant geocoding
    origin_geo: Optional[Dict[str, Any]] = None
    loc_in = raw_signals["location"]
    if isinstance(loc_in, dict):
        lat = float(loc_in["latitude"])
        lon = float(loc_in["longitude"])
        if -90.0 <= lat <= 90.0 and -180.0 <= lon <= 180.0 and not (lat == 0.0 and lon == 0.0):
            place_hint = str(loc_in.get("place_hint") or "").strip()
            cc, country = _infer_country_from_geo(lat, lon, place_hint or extracted["pickup_query"])
            origin_geo = {
                "lat": lat,
                "lon": lon,
                "country_code": cc,
                "country": country,
                "display_name": place_hint or extracted["pickup_query"] or f"{lat:.4f}, {lon:.4f}",
                "source": "harmony_location_kit",
            }

    raw_items_scanned = (
        len(raw_signals["calendar_events"])
        + len(raw_signals["ocr_texts"])
        + len(raw_signals["photos"])
        + len(raw_signals["shared_items"])
        + len(raw_signals["agent_memories"])
        + (1 if loc_in is not None else 0)
        + (1 if raw_signals["voice_prompt"] else 0)
    )
    clutter_discarded = min(raw_items_scanned, int(extracted.get("clutter_discarded_count") or 0))

    scenario_id = used_preset or "harmony_custom"
    profile = _PRESET_PROFILES.get(scenario_id) or _PRESET_PROFILES["harmony_custom"]

    prot_override = extracted.get("protection_preference")
    mileage_override = extracted.get("mileage_preference")
    harmony: Dict[str, Any] = {
        "device_id": device_id,
        "scenario_id": scenario_id,
        "used_preset": used_preset,
        "profile": profile,
        "signals": {
            "calendar_events": raw_signals["calendar_events"],
            "ocr_texts": raw_signals["ocr_texts"],
            "photos": raw_signals["photos"],
            "shared_items": raw_signals["shared_items"],
            "agent_memories": raw_signals["agent_memories"],
            "reels": [],
        },
        "origin_geo": origin_geo,
        "overrides": {
            "mem_protection_pref": prot_override if prot_override in ("none", "basic", "balanced", "maximum") else None,
            "mem_mileage_rec": "unlimited" if mileage_override == "unlimited" else None,
            "memory_traits": [],
            "cargo_liters": 0,
            "bay_hint": None,
            "flight_numbers": extracted.get("flight_numbers") or [],
        },
        "privacy_counts": {
            "raw_items_scanned": raw_items_scanned,
            "clutter_discarded": clutter_discarded,
            "signals_retained": max(0, raw_items_scanned - clutter_discarded),
        },
    }

    event_bus.emit(
        "shadow_phase",
        {
            "stage": "harmony_signals_extracted",
            "device_id": device_id,
            "scenario_id": scenario_id,
            "origin_geo_source": (origin_geo or {}).get("source", "nominatim"),
            "privacy_counts": harmony["privacy_counts"],
            "ai_engine": ai_engine,
        },
    )

    world = world_data.enrich_trip_world_data(
        origin_query=extracted["pickup_query"],
        destination_query=extracted["destination"],
        pickup_date=extracted["pickup_date"],
        return_date=extracted["return_date"],
        origin_geo_override=origin_geo,
    )

    context_res = _assemble_context_res(
        harmony=harmony,
        extracted=extracted,
        world=world,
        ai_engine=ai_engine,
    )

    return orchestrator.stage_from_harmony_context(context_res, allow_offline_fallback=False)
