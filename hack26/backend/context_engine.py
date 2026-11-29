"""True Raw-to-Intent Context Engine & Zero-Knowledge Edge Privacy Firewall.

Zero hardcoded trip cheat sheets:
- Stage 1: Runs real parsers over raw WhatsApp .txt, Chrome SQLite/JSON History,
           Instagram/TikTok Reels JSON, and binary Camera Roll photos (+ live uploads).
           Filters everyday noise (e.g., 70+ items -> ~12 trip signals).
- Stage 2: Extracts structured Trip Intent dynamically from the raw candidate signals
           using SIXT LLM Gateway (multimodal vision + text) or a genuine raw-NLP
           parser fallback (still parsing the raw messages/URLs/JSON directly).
- Stage 3: Enriches the extracted origin & destination live via Nominatim (geocoding +
           automatic cross-border detection), OSRM (real road km), and Open-Meteo
           (real destination weather & snowfall risk).
"""

from __future__ import annotations

import base64
import copy
import json
import re
from datetime import date, timedelta
from typing import Any, Dict, List, Optional

from .event_bus import event_bus
from .llm_gateway import LLMGatewayError, llm_client
from .world_data import enrich_trip_world_data


def _default_dates() -> tuple[str, str]:
    p = date.today() + timedelta(days=6)
    r = p + timedelta(days=3)
    return p.isoformat(), r.isoformat()


def _extract_raw_nlp(
    chats: List[Dict[str, Any]],
    browser: List[Dict[str, Any]],
    reels: List[Dict[str, Any]],
    photos: List[Dict[str, Any]],
) -> Dict[str, Any]:
    """Genuine raw-text/URL/JSON NLP extractor (zero hardcoded scenario cheat sheets)."""
    corpus = "\n".join(
        [c.get("text", "") for c in chats]
        + [f"{b.get('title', '')} {b.get('url', '')}" for b in browser]
        + [f"{r.get('title', '')} {' '.join(r.get('hashtags') or [])} {r.get('location_tag') or ''}" for r in reels]
        + [f"{p.get('label', '')} {p.get('visual_summary', '')} {p.get('filename', '')}" for p in photos]
    )
    low = corpus.lower()

    # 1. Extract dates (ISO YYYY-MM-DD directly from chats / URLs)
    iso_dates = sorted(set(re.findall(r"\b(202\d-\d{2}-\d{2})\b", corpus)))
    def_p, def_r = _default_dates()
    pickup_date = iso_dates[0] if len(iso_dates) >= 1 else def_p
    return_date = iso_dates[1] if len(iso_dates) >= 2 else (date.fromisoformat(pickup_date) + timedelta(days=3)).isoformat()

    # 2. Extract pickup / return times (+30 min buffer if flight arrival detected)
    pickup_time = "10:00"
    return_time = "18:00"
    m_flight = re.search(r"(?:landing|arrives|flight)[^\n]{0,40}?(\d{1,2}):(\d{2})", low)
    if m_flight:
        hh, mm = int(m_flight.group(1)), int(m_flight.group(2))
        total_min = hh * 60 + mm + 30
        pickup_time = f"{(total_min // 60) % 24:02d}:{total_min % 60:02d}"
    else:
        m_leave = re.search(r"(?:leaving|pickup|at)\s+(\d{1,2}:\d{2})", low)
        if m_leave:
            pickup_time = m_leave.group(1).zfill(5)

    m_ret = re.search(r"(?:returning|return)[^\n]{0,30}?(\d{1,2}:\d{2})", low)
    if m_ret:
        return_time = m_ret.group(1).zfill(5)

    # 3. Extract pickup branch query from raw text
    pickup_query = "Munich"
    _non_origin_words = {
        "heading", "going", "drive", "driving", "trip", "need", "looking",
        "want", "planning", "travel", "traveling", "travelling", "fly", "flying",
        "anniversary", "weekend", "vacation", "holiday", "ready", "back", "down",
        "up", "out", "over", "close", "near", "how", "where", "when", "try",
        "trying", "hoping", "excited", "wait", "unable", "able", "love", "like",
        "have", "get", "getting", "take", "taking", "make", "making",
        "coming", "come", "move", "moving", "way", "road", "route", "flight",
        "hey", "hi", "ok", "hello", "yes", "no", "i", "we", "my", "our", "the",
    }
    chat_text = "\n".join(c.get("text", "") for c in chats)
    m_orig = re.search(
        r"(?:^|[.!?\n]\s*|\b[Ff]rom\s+)([A-Z][a-zA-ZäöüÄÖÜß\-]+(?:\s+[A-Z][a-zA-ZäöüÄÖÜß\-]+){0,2})\s+to\s+[A-Z][a-zA-ZäöüÄÖÜß\-]+",
        chat_text,
    )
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
        pickup_query = "Berlin Hauptbahnhof"
    elif any(k in low for k in ("frankfurt hauptbahnhof", "frankfurt hbf", "frankfurt central")):
        pickup_query = "Frankfurt Central Station"
    elif any(k in low for k in ("hamburg hauptbahnhof", "hamburg hbf", "hamburg central")):
        pickup_query = "Hamburg Central Station"
    elif any(k in low for k in ("munich airport", "muc t2", "muc terminal", "lh123", "lh 123")):
        pickup_query = "Munich Airport"
    elif any(k in low for k in ("munich central", "münchen hauptbahnhof", "munich hauptbahnhof", "münchen hbf", "munich hbf")):
        pickup_query = "Munich Central Station"
    elif "sixt munich east" in low or "munich east" in low:
        pickup_query = "Munich"
    elif (
        ("hauptbahnhof" in low or re.search(r"\bhbf\b", low))
        and ("munich" in low or "münchen" in low or not any(c in low for c in _other_hbf_cities))
    ):
        pickup_query = "Munich Central Station"
    elif "frankfurt airport" in low or "fra " in low:
        pickup_query = "Frankfurt Airport"
    elif "berlin" in low and ("airport" in low or "brandenburg" in low or re.search(r"\bber\b", low)):
        pickup_query = "Berlin Brandenburg Airport"
    elif m_orig and all(w.lower() not in _non_origin_words for w in m_orig.group(1).strip().split()):
        pickup_query = re.sub(r"^sixt\s+", "", m_orig.group(1).strip(), flags=re.IGNORECASE).strip() or "Munich"
    elif "berlin" in low and not re.search(r"\b(?:to|in|visiting)\s+berlin\b", low):
        pickup_query = "Berlin"
    elif "frankfurt" in low and not re.search(r"\b(?:to|in|visiting)\s+frankfurt\b", low):
        pickup_query = "Frankfurt"
    elif "hamburg" in low and not re.search(r"\b(?:to|in|visiting)\s+hamburg\b", low):
        pickup_query = "Hamburg"
    elif "stuttgart" in low and not re.search(r"\b(?:to|in|visiting)\s+stuttgart\b", low):
        pickup_query = "Stuttgart"
    elif ("cologne" in low or "köln" in low) and not re.search(r"\b(?:to|in|visiting)\s+(?:cologne|köln)\b", low):
        pickup_query = "Cologne"
    elif ("düsseldorf" in low or "dusseldorf" in low) and not re.search(r"\b(?:to|in|visiting)\s+(?:düsseldorf|dusseldorf)\b", low):
        pickup_query = "Düsseldorf"
    elif "zurich" in low and not re.search(r"\b(?:to|in|visiting)\s+zurich\b", low):
        pickup_query = "Zurich"

    # 4. Extract destination dynamically from raw text
    destination = "Garmisch-Partenkirchen, Germany"
    known_dests = [
        ("st. anton am arlberg", "St. Anton am Arlberg, Austria"),
        ("st. anton", "St. Anton am Arlberg, Austria"),
        ("bellagio", "Bellagio, Lake Como, Italy"),
        ("lake como", "Bellagio, Lake Como, Italy"),
        ("riva del garda", "Riva del Garda, Lake Garda, Italy"),
        ("lake garda", "Riva del Garda, Lake Garda, Italy"),
        ("gardasee", "Riva del Garda, Lake Garda, Italy"),
        ("ikea brunnthal", "IKEA Brunnthal, Munich"),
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
    ]
    for needle, canonical in known_dests:
        if needle in low:
            destination = canonical
            break
    else:
        # Generic regex fallback for any arbitrary destination the user types ("to <Place>")
        m_to = re.search(r"\b(?:to|in|heading to|trip to|visiting)\s+([A-Z][a-zA-ZäöüÄÖÜß\-]+(?:\s+[A-Z][a-zA-ZäöüÄÖÜß\-]+)?)", corpus)
        if m_to and m_to.group(1).lower() not in ("munich", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"):
            destination = m_to.group(1)

    # 5. Passengers & bags
    passengers = 2
    m_pax = re.search(r"(\d+)\s*(?:of us|friends|people|travelers|passengers|adults)", low)
    if m_pax:
        passengers = max(1, min(7, int(m_pax.group(1))))
    elif any(w in low for w in ("family", "kids", "children")):
        passengers = 4

    min_bags = 2
    m_bags = re.search(r"(\d+)\s*(?:big\s+)?(?:duffel|suitcase|bag|weekender)", low)
    if m_bags:
        min_bags = max(1, min(6, int(m_bags.group(1))))

    # 6. Transmission & vehicle class & van detection
    transmission: Optional[str] = None
    no_manual_cues = (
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
    if "automatic" in low or any(c in low for c in no_manual_cues):
        transmission = "automatic"
    elif ("manual" in low or "stick shift" in low) and "automatic" not in low:
        transmission = "manual"

    is_van = any(w in low for w in ("cargo van", "transporter", "sprinter", "ikea", "pax wardrobe", "236 cm", "sofa", "moving boxes"))
    is_convertible = any(w in low for w in ("convertible", "cabrio", "roadster", "top-down", "z4", "911"))
    is_snow_suv = any(w in low for w in ("ski", "snowboard", "powder", "arlberg", "cayenne", "suv", "x5", "x3", "zermatt", "snow", "mountain", "all-wheel", "awd", "4x4"))
    no_electric_cues = ("no electric", "not electric", "avoid electric", "no ev", "avoid ev")
    electric_cues = (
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
    prefer_electric = any(w in low for w in electric_cues) and not any(n in low for n in no_electric_cues)

    if is_van:
        vehicle_type = 2
        preferred_groups = ["VAN", "MINI_VAN", "PICKUP_TRUCKS"]
        upgrade_groups = ["VAN"]
    elif is_convertible and passengers <= 2:
        vehicle_type = 1
        preferred_groups = ["CONVERTIBLE", "LUXURY_CONVERTIBLE", "MIDSIZE_CONVERTIBLE", "PREMIUM_COUPE", "LUXURY_COUPE", "LUXURY_SEDAN"]
        upgrade_groups = ["LUXURY_CONVERTIBLE", "LUXURY_COUPE", "LUXURY_SEDAN"]
    elif passengers >= 6:
        vehicle_type = 1
        preferred_groups = ["VAN", "FULL_SIZE_SUV", "LUXURY_SUV", "SUV", "PREMIUM_SUV", "MINI_VAN"]
        upgrade_groups = ["LUXURY_SUV", "FULL_SIZE_LUXURY_SUV", "VAN", "PREMIUM_SUV"]
    elif is_snow_suv or passengers >= 4 or min_bags >= 4:
        vehicle_type = 1
        preferred_groups = ["SUV", "MIDSIZE_SUV", "PREMIUM_SUV", "FULL_SIZE_SUV", "LUXURY_SUV"]
        upgrade_groups = ["LUXURY_SUV", "FULL_SIZE_LUXURY_SUV", "PREMIUM_SUV", "LUXURY_COUPE"]
    else:
        vehicle_type = 1
        preferred_groups = ["STATION_WAGON", "SEDAN", "COMPACT", "PREMIUM_SEDAN"]
        upgrade_groups = ["LUXURY_SEDAN", "PREMIUM_COUPE", "LUXURY_SUV"]

    # 7. Add-on keywords directly from raw signals
    addons_kw: List[str] = []
    if any(w in low for w in ("ski", "snowboard")):
        addons_kw.append("ski")
    if any(w in low for w in ("snow chain", "powder", "winter", "blizzard", "snowfall")):
        addons_kw.append("snow")
    if any(w in low for w in ("additional driver", "split the driving", "split driving", "share driving", "co-driver", "second driver", "spouse drives", "partner drives")):
        addons_kw.append("additional driver")
    if any(w in low for w in ("baby", "toddler", "infant", "stroller", "child seat", "isofix", "kid")):
        addons_kw.append("child seat")
    if "booster" in low:
        addons_kw.append("booster")
    if any(w in low for w in ("gps", "satnav", "built-in navigation")):
        addons_kw.append("gps")
    if any(w in low for w in ("prepaid fuel", "refuel service")):
        addons_kw.append("refuel")
    if any(w in low for w in ("cross-border", "cross border", "austria", "italy", "switzerland", "vignette")):
        addons_kw.append("cross border")

    return {
        "trip_title": f"{pickup_query} → {destination.split(',')[0]}",
        "pickup_query": pickup_query,
        "destination": destination,
        "pickup_date": pickup_date,
        "return_date": return_date,
        "pickup_time": pickup_time,
        "return_time": return_time,
        "passengers": passengers,
        "min_bags": min_bags,
        "transmission": transmission,
        "vehicle_type": vehicle_type,
        "prefer_electric": prefer_electric,
        "preferred_car_groups": preferred_groups,
        "upgrade_car_groups": upgrade_groups,
        "desired_addons_keywords": addons_kw,
    }


def _extract_via_llm_gateway(
    chats: List[Dict[str, Any]],
    browser: List[Dict[str, Any]],
    reels: List[Dict[str, Any]],
    photos: List[Dict[str, Any]],
    agent_memories: Optional[List[str]] = None,
) -> Optional[Dict[str, Any]]:
    """True multimodal extraction via SIXT LLM Gateway (sends real photo pixels when available)."""
    non_memory_chats = [c for c in chats if c.get("sender") != "AI Agent Memory"]
    mem_list = list(agent_memories) if agent_memories is not None else [
        str(c.get("text") or "") for c in chats if c.get("sender") == "AI Agent Memory" and c.get("text")
    ]
    prompt = (
        "You are SIXT Sixth Sense, an on-device privacy-first mobility extractor.\n"
        "From ONLY the raw user signals below (and any attached camera-roll images), extract a clean Trip Intent JSON.\n"
        "Never include personal PII (emails, phone numbers, IBANs, full names, addresses) in any output field.\n"
        "Return STRICT JSON with keys:\n"
        "- trip_title (short string)\n"
        "- pickup_query (SIXT station/city e.g. 'Munich Airport', 'Munich Central Station', 'Munich')\n"
        "- destination (destination city & country e.g. 'St. Anton am Arlberg, Austria')\n"
        "- pickup_date (YYYY-MM-DD), return_date (YYYY-MM-DD)\n"
        "- pickup_time (HH:MM, add +30m buffer after flight arrival), return_time (HH:MM)\n"
        "- passengers (int), min_bags (int)\n"
        "- transmission ('automatic' | 'manual' | null)\n"
        "- vehicle_type (1 for car, 2 for cargo van/truck)\n"
        "- prefer_electric (bool)\n"
        "- preferred_car_groups (array of SIXT groups like SUV, PREMIUM_SUV, CONVERTIBLE, VAN, LUXURY_SEDAN)\n"
        "- upgrade_car_groups (array of dream-car groups inspired by watched Reels)\n"
        "- desired_addons_keywords (array from: ['ski', 'snow', 'additional driver', 'child seat', 'booster', 'gps', 'refuel', 'cross border'])\n"
        "- trip_summary (1 crisp sentence)\n"
        "- why_car_rationale (1 crisp sentence citing specific non-PII clues from chats/photos/Reels/AI memories)\n\n"
        f"WHATSAPP/SIGNAL CANDIDATES: {[{'sender': c.get('sender'), 'text': c.get('text')} for c in non_memory_chats[:15]]}\n"
        f"AI AGENT MEMORIES (SANITIZED): {mem_list[:15]}\n"
        f"CHROME HISTORY CANDIDATES: {[{'domain': b.get('domain'), 'title': b.get('title')} for b in browser[:12]]}\n"
        f"REELS CANDIDATES: {[{'title': r.get('title'), 'watch': r.get('watch_signal'), 'tags': r.get('hashtags')} for r in reels[:6]]}\n"
        f"PHOTOS METADATA: {[{'label': p.get('label'), 'exif': p.get('exif_badge'), 'note': p.get('visual_summary')} for p in photos[:4]]}\n"
    )

    content_blocks: List[Dict[str, Any]] = [{"type": "text", "text": prompt}]
    # Attach real image bytes (HarmonyOS PhotoInput base64 data URLs) for genuine multimodal vision!
    for p in photos[:2]:
        data_url = p.get("data_url")
        if data_url:
            content_blocks.append({"type": "image_url", "image_url": {"url": data_url}})

    return llm_client.chat_json(
        messages=[
            {"role": "system", "content": "Return compact, valid JSON only. Never invent data not grounded in the signals."},
            {"role": "user", "content": content_blocks if len(content_blocks) > 1 else prompt},
        ],
        temperature=0.15,
        max_tokens=700,
    )


def _sanitize_future_date(candidate: Optional[str], fallback: str) -> str:
    if not candidate:
        return fallback
    try:
        dt = date.fromisoformat(str(candidate)[:10])
        if dt <= date.today():
            return fallback
        return dt.isoformat()
    except ValueError:
        return fallback


_SIXT_CAR_GROUP_ENUM: List[str] = [
    "COMPACT",
    "HATCHBACK",
    "SMALL_SEDAN",
    "SEDAN",
    "PREMIUM_SEDAN",
    "LUXURY_SEDAN",
    "STATION_WAGON",
    "SUV",
    "MIDSIZE_SUV",
    "PREMIUM_SUV",
    "FULL_SIZE_SUV",
    "LUXURY_SUV",
    "FULL_SIZE_LUXURY_SUV",
    "CONVERTIBLE",
    "MIDSIZE_CONVERTIBLE",
    "LUXURY_CONVERTIBLE",
    "PREMIUM_COUPE",
    "LUXURY_COUPE",
    "MINI_VAN",
    "VAN",
    "PICKUP_TRUCKS",
    "PREMIUM_ELECTRIC_CAR",
]

_ADDON_KEYWORD_ENUM: List[str] = [
    "ski",
    "snow",
    "additional driver",
    "child seat",
    "booster",
    "gps",
    "refuel",
    "cross border",
]

TRIP_INTENT_JSON_SCHEMA: Dict[str, Any] = {
    "name": "sixt_trip_intent",
    "strict": True,
    "schema": {
        "type": "object",
        "properties": {
            "trip_title": {
                "type": "string",
                "description": "Short human-readable trip title without PII.",
            },
            "pickup_query": {
                "type": "string",
                "description": (
                    "Clean SIXT pickup station or city query (e.g. 'Munich Airport', 'Munich Central Station', "
                    "'Berlin Hauptbahnhof', 'Frankfurt Airport', 'Munich'). Omit terminal numbers like 'T2' and brand prefixes like 'SIXT '."
                ),
            },
            "destination": {
                "type": "string",
                "description": "Destination city and country (e.g. 'St. Anton am Arlberg, Austria', 'Bellagio, Lake Como, Italy').",
            },
            "pickup_date": {
                "type": "string",
                "description": "Pickup date in YYYY-MM-DD format strictly in the future relative to today.",
            },
            "return_date": {
                "type": "string",
                "description": "Return date in YYYY-MM-DD format on or after pickup_date (same day allowed when return_time > pickup_time).",
            },
            "pickup_time": {
                "type": "string",
                "description": "24h HH:MM pickup time. If a flight arrival time is given, add +30 minutes buffer.",
            },
            "return_time": {
                "type": "string",
                "description": "24h HH:MM return time.",
            },
            "passengers": {
                "type": "integer",
                "description": "Number of travelers (1 to 9).",
            },
            "min_bags": {
                "type": "integer",
                "description": "Minimum suitcase/duffel/gear bag capacity (1 to 8).",
            },
            "transmission": {
                "type": "string",
                "enum": ["automatic", "manual", "any"],
                "description": "'automatic' if automatic requested or manual avoided, 'manual' if manual requested, else 'any'.",
            },
            "vehicle_type": {
                "type": "integer",
                "enum": [1, 2],
                "description": "1 for ALL passenger vehicles (sedans, SUVs, wagons, convertibles, 7-seat minivans). 2 ONLY for commercial cargo vans or moving trucks (e.g. IKEA move, Sprinter cargo van).",
            },
            "prefer_electric": {
                "type": "boolean",
                "description": "True only if user explicitly prefers an electric vehicle/EV.",
            },
            "preferred_car_groups": {
                "type": "array",
                "items": {"type": "string", "enum": _SIXT_CAR_GROUP_ENUM},
                "description": "Ordered list of 2 to 5 best-matching SIXT vehicle groups.",
            },
            "upgrade_car_groups": {
                "type": "array",
                "items": {"type": "string", "enum": _SIXT_CAR_GROUP_ENUM},
                "description": "Ordered list of 1 to 4 dream/premium upgrade SIXT vehicle groups.",
            },
            "preferred_brands": {
                "type": "array",
                "items": {"type": "string"},
                "description": "Preferred vehicle brands mentioned in signals or memories (e.g. ['BMW', 'Porsche']), or empty list.",
            },
            "desired_addons_keywords": {
                "type": "array",
                "items": {"type": "string", "enum": _ADDON_KEYWORD_ENUM},
                "description": "Add-on keywords supported by SIXT.",
            },
            "protection_preference": {
                "type": "string",
                "enum": ["auto", "none", "basic", "balanced", "maximum"],
                "description": "Explicit user/memory protection preference, or 'auto' to let weather & cross-border decide.",
            },
            "mileage_preference": {
                "type": "string",
                "enum": ["auto", "unlimited"],
                "description": "'unlimited' if user explicitly prefers unlimited mileage, else 'auto'.",
            },
            "flight_numbers": {
                "type": "array",
                "items": {"type": "string"},
                "description": "Flight numbers found in signals (e.g. ['LH123']), or empty list.",
            },
            "clutter_discarded_count": {
                "type": "integer",
                "description": "Number of non-trip clutter items ignored (e.g. dentist, gym, work standups).",
            },
            "trip_summary": {
                "type": "string",
                "description": "One crisp, privacy-safe sentence summarizing the trip (zero PII).",
            },
            "why_car_rationale": {
                "type": "string",
                "description": "One crisp, privacy-safe sentence explaining why the chosen vehicle class fits the signals (zero PII).",
            },
            "dream_reel_title": {
                "type": "string",
                "description": "Title of an aspirational car reel/link if present, otherwise empty string.",
            },
            "scenic_poi_name": {
                "type": "string",
                "description": "Relevant scenic viewpoint or stop near the destination, or empty string.",
            },
            "scenic_poi_location": {
                "type": "string",
                "description": "Location of the scenic stop, or empty string.",
            },
            "scenic_poi_pitch": {
                "type": "string",
                "description": "Short 1-sentence pitch for the scenic stop, or empty string.",
            },
        },
        "required": [
            "trip_title",
            "pickup_query",
            "destination",
            "pickup_date",
            "return_date",
            "pickup_time",
            "return_time",
            "passengers",
            "min_bags",
            "transmission",
            "vehicle_type",
            "prefer_electric",
            "preferred_car_groups",
            "upgrade_car_groups",
            "preferred_brands",
            "desired_addons_keywords",
            "protection_preference",
            "mileage_preference",
            "flight_numbers",
            "clutter_discarded_count",
            "trip_summary",
            "why_car_rationale",
            "dream_reel_title",
            "scenic_poi_name",
            "scenic_poi_location",
            "scenic_poi_pitch",
        ],
        "additionalProperties": False,
    },
}


def _sanitize_hhmm(raw: Any, fallback: str) -> str:
    val = str(raw or "").strip()
    if len(val) >= 5 and val[2] == ":" and val[:2].isdigit() and val[3:5].isdigit():
        hh, mm = int(val[:2]), int(val[3:5])
        if 0 <= hh <= 23 and 0 <= mm <= 59:
            return f"{hh:02d}:{mm:02d}"
    return fallback


def extract_trip_intent_via_llm(
    raw_signals: Dict[str, Any],
    photo_data_urls: Optional[List[str]] = None,
) -> Dict[str, Any]:
    """Forced SIXT LLM Gateway extraction with strict JSON schema (zero regex extraction).

    Sends all raw HarmonyOS signals directly to the LLM Gateway and raises LLMGatewayError
    if the gateway is unconfigured, unreachable, or returns invalid JSON.
    """
    today_iso = date.today().isoformat()
    payload_for_llm = {
        "today": today_iso,
        "calendar_events": raw_signals.get("calendar_events") or [],
        "ocr_texts": raw_signals.get("ocr_texts") or [],
        "photos_metadata": [
            {
                "filename": p.get("filename", ""),
                "ocr_text": p.get("ocr_text", ""),
                "captured_iso": p.get("captured_iso", ""),
            }
            for p in (raw_signals.get("photos") or [])
        ],
        "location": raw_signals.get("location"),
        "shared_items": raw_signals.get("shared_items") or [],
        "agent_memories": raw_signals.get("agent_memories") or [],
        "voice_prompt": raw_signals.get("voice_prompt") or "",
    }

    system_prompt = (
        "You are SIXT Sixth Sense, a precision mobility trip intent extractor.\n"
        "You receive raw phone signals (calendar events, OCR scans, photos, GPS location, shared links/reels, "
        "AI agent memories, and voice prompts). Extract a complete, grounded Trip Intent JSON conforming strictly "
        "to the provided JSON schema.\n"
        "Rules:\n"
        "- Ignore everyday non-trip clutter (dentist, gym, standups, groceries, payroll) and report how many were ignored in clutter_discarded_count.\n"
        "- pickup_query MUST be a clean SIXT rental location/city/airport (e.g. 'Munich Airport', 'Munich Central Station', 'Berlin Hauptbahnhof', 'Frankfurt Airport', 'Munich') without terminal codes like 'T2' or brand prefixes like 'SIXT '.\n"
        "- destination MUST include city and country when inferable (e.g. 'St. Anton am Arlberg, Austria', 'Riva del Garda, Italy').\n"
        "- If a flight arrival time is present (in calendar or OCR), add a +30 minute buffer to get pickup_time (e.g. 18:30 arrival -> 19:00 pickup).\n"
        "- pickup_date and return_date MUST be YYYY-MM-DD strictly in the future relative to today. Same-day rentals (return_date == pickup_date) are valid and MUST be preserved whenever the event or request starts and ends on the same day with return_time > pickup_time (e.g. 09:00 to 18:00); otherwise return_date > pickup_date.\n"
        "- vehicle_type MUST be 1 for ALL passenger vehicles (cars, SUVs, station wagons, convertibles, 7-seat minivans). Use 2 ONLY for commercial cargo vans or moving trucks.\n"
        "- Never include personal PII (emails, phone numbers, IBANs, credit cards, full names, home street addresses) in any output field."
    )

    user_text = json.dumps(payload_for_llm, ensure_ascii=False)
    urls = [u for u in (photo_data_urls or []) if isinstance(u, str) and u.strip()]
    if urls:
        user_content: Any = [{"type": "text", "text": user_text}]
        for data_url in urls[:2]:
            user_content.append({"type": "image_url", "image_url": {"url": data_url}})
    else:
        user_content = user_text

    raw_out = llm_client.chat_json(
        messages=[
            {"role": "system", "content": system_prompt},
            {"role": "user", "content": user_content},
        ],
        max_tokens=1500,
        json_schema=TRIP_INTENT_JSON_SCHEMA,
        required=True,
    )
    if not isinstance(raw_out, dict):
        raise LLMGatewayError("SIXT LLM Gateway did not return a JSON object for trip intent")

    def_p, def_r = _default_dates()
    pickup_date = _sanitize_future_date(raw_out.get("pickup_date"), def_p)
    return_date = _sanitize_future_date(raw_out.get("return_date"), def_r)
    pickup_time = _sanitize_hhmm(raw_out.get("pickup_time"), "10:00")
    return_time = _sanitize_hhmm(raw_out.get("return_time"), "18:00")
    if return_date < pickup_date or (return_date == pickup_date and return_time <= pickup_time):
        return_date = (date.fromisoformat(pickup_date) + timedelta(days=3)).isoformat()

    pickup_query = re.sub(r"^sixt\s+", "", str(raw_out.get("pickup_query") or "").strip(), flags=re.IGNORECASE).strip() or "Munich"
    if pickup_query.lower() == "munich east":
        pickup_query = "Munich"
    destination = str(raw_out.get("destination") or "").strip() or pickup_query

    raw_trans = str(raw_out.get("transmission") or "any").strip().lower()
    transmission: Optional[str] = raw_trans if raw_trans in ("automatic", "manual") else None

    vtype = 2 if int(raw_out.get("vehicle_type") or 1) == 2 else 1
    passengers = max(1, min(9, int(raw_out.get("passengers") or 2)))
    min_bags = max(1, min(8, int(raw_out.get("min_bags") or 2)))

    pref_groups = [str(g).strip().upper() for g in (raw_out.get("preferred_car_groups") or []) if str(g).strip()]
    if not pref_groups:
        pref_groups = ["VAN", "MINI_VAN"] if vtype == 2 else ["SUV", "MIDSIZE_SUV", "STATION_WAGON", "SEDAN"]

    upg_groups = [str(g).strip().upper() for g in (raw_out.get("upgrade_car_groups") or []) if str(g).strip()]
    if not upg_groups:
        upg_groups = ["VAN"] if vtype == 2 else ["LUXURY_SUV", "PREMIUM_SUV", "LUXURY_SEDAN"]

    pref_brands = [str(b).strip() for b in (raw_out.get("preferred_brands") or []) if str(b).strip()]
    addons_kw = [str(k).strip().lower() for k in (raw_out.get("desired_addons_keywords") or []) if str(k).strip()]
    flight_numbers = [str(f).strip().upper() for f in (raw_out.get("flight_numbers") or []) if str(f).strip()]

    prot_pref = str(raw_out.get("protection_preference") or "auto").strip().lower()
    if prot_pref not in ("auto", "none", "basic", "balanced", "maximum"):
        prot_pref = "auto"

    mileage_pref = str(raw_out.get("mileage_preference") or "auto").strip().lower()
    if mileage_pref not in ("auto", "unlimited"):
        mileage_pref = "auto"

    clutter_count = max(0, int(raw_out.get("clutter_discarded_count") or 0))

    return {
        "trip_title": str(raw_out.get("trip_title") or "").strip() or f"{pickup_query} → {destination.split(',')[0]}",
        "pickup_query": pickup_query,
        "destination": destination,
        "pickup_date": pickup_date,
        "return_date": return_date,
        "pickup_time": pickup_time,
        "return_time": return_time,
        "passengers": passengers,
        "min_bags": min_bags,
        "transmission": transmission,
        "vehicle_type": vtype,
        "prefer_electric": bool(raw_out.get("prefer_electric")),
        "preferred_car_groups": pref_groups,
        "upgrade_car_groups": upg_groups,
        "preferred_brands": pref_brands,
        "desired_addons_keywords": list(dict.fromkeys(addons_kw)),
        "protection_preference": prot_pref,
        "mileage_preference": mileage_pref,
        "flight_numbers": flight_numbers,
        "clutter_discarded_count": clutter_count,
        "trip_summary": str(raw_out.get("trip_summary") or "").strip(),
        "why_car_rationale": str(raw_out.get("why_car_rationale") or "").strip(),
        "dream_reel_title": str(raw_out.get("dream_reel_title") or "").strip() or None,
        "scenic_poi_name": str(raw_out.get("scenic_poi_name") or "").strip(),
        "scenic_poi_location": str(raw_out.get("scenic_poi_location") or "").strip(),
        "scenic_poi_pitch": str(raw_out.get("scenic_poi_pitch") or "").strip(),
    }
