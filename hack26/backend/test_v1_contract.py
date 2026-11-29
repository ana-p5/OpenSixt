#!/usr/bin/env python3
"""Automated Contract, Concurrency, Hardening & Live SIXT Stage MCP Test Suite for HarmonyOS NEXT v1 API.

Strictly verifies contracts/api_contract.md and OpenSixt/entry/src/main/ets/common/Types.ets:
- Pure Python 3.13 stdlib ONLY (zero pip dependencies)
- Spins up real backend.server.create_server("127.0.0.1", 0) on an ephemeral loopback port
- Independent ArkTS Types.ets ground-truth schema validator (all 31 TripState keys + 11 nested structs,
  CarSearchResponse, HealthResponse, ApiError) PLUS backend.v1_serializer runtime validators on EVERY 200 response
- Fast-mock suite (<50ms per endpoint, <500ms full lifecycle), presets + native HarmonyOS signals,
  agent_memories intake/PII/validation, Knock-to-Share "AD" on staged/confirmed/cancelled trips,
  all 4 heal triggers on staged + confirmed + repeated calls, car search edge cases & pagination,
  HTTP hardening (malformed/non-object JSON, 413 oversized Content-Length, trailing slashes, unknown routes),
  multi-device concurrent load testing across all endpoints
- Optional --live-mcp end-to-end test against live Nominatim/OSRM/Open-Meteo + SIXT Stage MCP
  with guaranteed try/finally cleanup (zero orphaned reservations)

Usage:
    python3 backend/test_v1_contract.py                  # default: --fast-mock-only
    python3 backend/test_v1_contract.py --fast-mock-only # fast-mock + regression + concurrency
    python3 backend/test_v1_contract.py --live-mcp       # all of the above + live SIXT Stage MCP
"""

from __future__ import annotations

import argparse
import concurrent.futures
import copy
import json
import math
import socket
import sys
import threading
import time
import traceback
import urllib.error
import urllib.parse
import urllib.request
from datetime import date, datetime, timedelta
from pathlib import Path
from typing import Any, Dict, List, Optional, Set, Tuple

# Ensure repository root (/home/ff/hack26) is importable regardless of cwd
_REPO_ROOT = Path(__file__).resolve().parent.parent
if str(_REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(_REPO_ROOT))

from backend.orchestrator import sessions
from backend.server import create_server
from backend.v1_serializer import validate_car_search_response, validate_health_response, validate_trip_state


# ==============================================================================
# Independent Canonical ArkTS Types.ets Contract Definitions
# (Mirrors /home/ff/OpenSixt/entry/src/main/ets/common/Types.ets verbatim)
# ==============================================================================

_ARKTS_TRIP_STATE_KEYS: Set[str] = {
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
assert len(_ARKTS_TRIP_STATE_KEYS) == 31

_ARKTS_TRIP_STATE_NULLABLE: Set[str] = {"dream_upgrade", "digital_key", "scenic_poi"}

_ARKTS_VEHICLE_OFFER_KEYS: Set[str] = {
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
_ARKTS_CONFIG_OPTION_KEYS: Set[str] = {"id", "label", "price_label", "selected"}
_ARKTS_WORLD_CONTEXT_KEYS: Set[str] = {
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
_ARKTS_PRIVACY_SUMMARY_KEYS: Set[str] = {
    "raw_items_scanned",
    "clutter_discarded",
    "pii_leaked",
    "tokens_shared",
}
_ARKTS_DIGITAL_KEY_KEYS: Set[str] = {
    "key_id",
    "protocol",
    "bay_hint",
    "locked",
    "climate_on",
    "cabin_temp_c",
}
_ARKTS_SCENIC_POI_KEYS: Set[str] = {"name", "location", "detour_minutes", "pitch"}
_ARKTS_CALENDAR_EVENT_KEYS: Set[str] = {"title", "location", "start_iso", "end_iso"}
_ARKTS_WIDGET_CARD_KEYS: Set[str] = {
    "session_id",
    "badge",
    "car_title",
    "car_image_url",
    "total_price",
    "pickup_summary",
    "primary_cta",
    "upgrade_hint",
}
_ARKTS_LIVE_VIEW_KEYS: Set[str] = {
    "active",
    "capsule_text",
    "title",
    "subtitle",
    "progress_percent",
    "alert_banner",
}
_ARKTS_KNOCK_SHARE_KEYS: Set[str] = {
    "session_id",
    "action",
    "trip_title",
    "car_title",
    "split_estimate",
}
_ARKTS_CONTINUATION_KEYS: Set[str] = {"session_id", "active_screen", "reservation_id"}
_ARKTS_CAR_SEARCH_RESPONSE_KEYS: Set[str] = {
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
_ARKTS_HEALTH_RESPONSE_KEYS: Set[str] = {"ok", "version", "mcp_live", "llm_live"}

_MAX_CONTENT_LENGTH_BYTES = 5 * 1024 * 1024  # 5 MiB cap enforced by backend/server.py


def _is_strict_int(v: Any) -> bool:
    return isinstance(v, int) and not isinstance(v, bool)


def _is_strict_number(v: Any) -> bool:
    return isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(float(v))


def _assert_exact_keys(obj: Any, expected: Set[str], path: str) -> None:
    assert isinstance(obj, dict), f"{path}: expected object, got {type(obj).__name__}"
    actual = set(obj.keys())
    missing = sorted(expected - actual)
    extra = sorted(actual - expected)
    assert not missing and not extra, f"{path}: key mismatch (missing={missing}, extra={extra})"


def _assert_arkts_vehicle_offer(obj: Any, path: str) -> None:
    _assert_exact_keys(obj, _ARKTS_VEHICLE_OFFER_KEYS, path)
    for k in ("offer_id", "title", "subtitle", "image_url", "transmission", "currency"):
        assert isinstance(obj[k], str), f"{path}.{k}: expected str, got {type(obj[k]).__name__}"
    assert obj["transmission"] in ("Automatic", "Manual"), f"{path}.transmission invalid: {obj['transmission']!r}"
    for k in ("passengers", "bags"):
        assert _is_strict_int(obj[k]) and obj[k] >= 0, f"{path}.{k}: expected non-neg int, got {obj[k]!r}"
    assert isinstance(obj["is_electric"], bool), f"{path}.is_electric: expected bool, got {obj['is_electric']!r}"
    assert _is_strict_number(obj["base_price"]) and obj["base_price"] >= 0, (
        f"{path}.base_price: expected finite non-neg number, got {obj['base_price']!r}"
    )


def _assert_arkts_config_options(items: Any, path: str) -> None:
    assert isinstance(items, list), f"{path}: expected list, got {type(items).__name__}"
    for idx, item in enumerate(items):
        p = f"{path}[{idx}]"
        _assert_exact_keys(item, _ARKTS_CONFIG_OPTION_KEYS, p)
        for k in ("id", "label", "price_label"):
            assert isinstance(item[k], str), f"{p}.{k}: expected str, got {type(item[k]).__name__}"
        assert isinstance(item["selected"], bool), f"{p}.selected: expected bool, got {item['selected']!r}"


def _assert_arkts_trip_state_independent(data: Dict[str, Any], label: str) -> None:
    """Independent Types.ets parity check (does not rely solely on v1_serializer's key sets)."""
    _assert_exact_keys(data, _ARKTS_TRIP_STATE_KEYS, f"[{label}] TripState")

    for k, v in data.items():
        if v is None:
            assert k in _ARKTS_TRIP_STATE_NULLABLE, f"[{label}] TripState.{k} must not be null"

    for k in (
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
    ):
        assert isinstance(data[k], str), f"[{label}] TripState.{k}: expected str, got {type(data[k]).__name__}"

    assert data["mode"] in ("live_sixt_stage", "fast_mock"), f"[{label}] invalid mode: {data['mode']!r}"
    assert data["status"] in ("staged", "confirmed", "cancelled"), f"[{label}] invalid status: {data['status']!r}"
    if data["status"] == "staged":
        assert data["reservation_id"] == "", f"[{label}] staged trip must have reservation_id=='', got {data['reservation_id']!r}"
    assert _is_strict_int(data["mcp_steps_completed"]), (
        f"[{label}] TripState.mcp_steps_completed must be int, got {data['mcp_steps_completed']!r}"
    )

    _assert_arkts_vehicle_offer(data["vehicle"], f"[{label}] TripState.vehicle")
    if data["dream_upgrade"] is not None:
        _assert_arkts_vehicle_offer(data["dream_upgrade"], f"[{label}] TripState.dream_upgrade")
    assert isinstance(data["alternatives"], list), f"[{label}] TripState.alternatives must be list"
    for idx, alt in enumerate(data["alternatives"]):
        _assert_arkts_vehicle_offer(alt, f"[{label}] TripState.alternatives[{idx}]")

    for cfg_key in ("mileage_plans", "protections", "addons"):
        _assert_arkts_config_options(data[cfg_key], f"[{label}] TripState.{cfg_key}")

    # WorldContext
    w = data["world"]
    _assert_exact_keys(w, _ARKTS_WORLD_CONTEXT_KEYS, f"[{label}] TripState.world")
    for k in ("origin_name", "destination_name", "cross_border_country", "weather_label"):
        assert isinstance(w[k], str), f"[{label}] world.{k} must be str"
    for k in ("one_way_km", "temp_min_c", "temp_max_c"):
        assert _is_strict_number(w[k]), f"[{label}] world.{k} must be finite number, got {w[k]!r}"
    for k in ("roundtrip_km", "drive_minutes"):
        assert _is_strict_int(w[k]) and w[k] >= 0, f"[{label}] world.{k} must be non-neg int, got {w[k]!r}"
    for k in ("cross_border", "is_winter"):
        assert isinstance(w[k], bool), f"[{label}] world.{k} must be bool"

    # PrivacySummary
    pr = data["privacy"]
    _assert_exact_keys(pr, _ARKTS_PRIVACY_SUMMARY_KEYS, f"[{label}] TripState.privacy")
    for k in ("raw_items_scanned", "clutter_discarded", "pii_leaked"):
        assert _is_strict_int(pr[k]) and pr[k] >= 0, f"[{label}] privacy.{k} must be non-neg int"
    assert pr["pii_leaked"] == 0, f"[{label}] privacy.pii_leaked must ALWAYS be 0, got {pr['pii_leaked']}"
    assert isinstance(pr["tokens_shared"], list) and all(isinstance(t, str) for t in pr["tokens_shared"]), (
        f"[{label}] privacy.tokens_shared must be list[str]"
    )

    # DigitalKeyData (nullable)
    if data["digital_key"] is not None:
        dk = data["digital_key"]
        _assert_exact_keys(dk, _ARKTS_DIGITAL_KEY_KEYS, f"[{label}] TripState.digital_key")
        for k in ("key_id", "protocol", "bay_hint"):
            assert isinstance(dk[k], str), f"[{label}] digital_key.{k} must be str"
        for k in ("locked", "climate_on"):
            assert isinstance(dk[k], bool), f"[{label}] digital_key.{k} must be bool"
        assert _is_strict_number(dk["cabin_temp_c"]), f"[{label}] digital_key.cabin_temp_c must be finite number"

    # ScenicPoi (nullable)
    if data["scenic_poi"] is not None:
        sp = data["scenic_poi"]
        _assert_exact_keys(sp, _ARKTS_SCENIC_POI_KEYS, f"[{label}] TripState.scenic_poi")
        for k in ("name", "location", "pitch"):
            assert isinstance(sp[k], str), f"[{label}] scenic_poi.{k} must be str"
        assert _is_strict_int(sp["detour_minutes"]) and sp["detour_minutes"] >= 0, (
            f"[{label}] scenic_poi.detour_minutes must be non-neg int"
        )

    # CalendarEventInput
    cal = data["calendar_writeback"]
    _assert_exact_keys(cal, _ARKTS_CALENDAR_EVENT_KEYS, f"[{label}] TripState.calendar_writeback")
    for k in ("title", "location", "start_iso", "end_iso"):
        assert isinstance(cal[k], str), f"[{label}] calendar_writeback.{k} must be str"

    # WidgetCardData
    wc = data["widget_card"]
    _assert_exact_keys(wc, _ARKTS_WIDGET_CARD_KEYS, f"[{label}] TripState.widget_card")
    for k in _ARKTS_WIDGET_CARD_KEYS:
        assert isinstance(wc[k], str), f"[{label}] widget_card.{k} must be str"

    # LiveViewData
    lv = data["live_view"]
    _assert_exact_keys(lv, _ARKTS_LIVE_VIEW_KEYS, f"[{label}] TripState.live_view")
    assert isinstance(lv["active"], bool), f"[{label}] live_view.active must be bool"
    for k in ("capsule_text", "title", "subtitle", "alert_banner"):
        assert isinstance(lv[k], str), f"[{label}] live_view.{k} must be str"
    assert _is_strict_int(lv["progress_percent"]) and 0 <= lv["progress_percent"] <= 100, (
        f"[{label}] live_view.progress_percent out of range: {lv['progress_percent']!r}"
    )

    # KnockSharePayload
    ks = data["knock_share"]
    _assert_exact_keys(ks, _ARKTS_KNOCK_SHARE_KEYS, f"[{label}] TripState.knock_share")
    for k in _ARKTS_KNOCK_SHARE_KEYS:
        assert isinstance(ks[k], str), f"[{label}] knock_share.{k} must be str"

    # ContinuationPacket
    cont = data["continuation"]
    _assert_exact_keys(cont, _ARKTS_CONTINUATION_KEYS, f"[{label}] TripState.continuation")
    for k in _ARKTS_CONTINUATION_KEYS:
        assert isinstance(cont[k], str), f"[{label}] continuation.{k} must be str"


def _assert_arkts_car_search_independent(data: Dict[str, Any], label: str) -> None:
    _assert_exact_keys(data, _ARKTS_CAR_SEARCH_RESPONSE_KEYS, f"[{label}] CarSearchResponse")
    for k in ("mode", "offer_matrix_id", "pickup_station", "return_station", "pickup_at", "return_at"):
        assert isinstance(data[k], str), f"[{label}] CarSearchResponse.{k} must be str"
    assert data["mode"] in ("live_sixt_stage", "fast_mock"), f"[{label}] invalid CarSearchResponse.mode: {data['mode']!r}"
    for k in ("total_offers", "page", "total_pages"):
        assert _is_strict_int(data[k]) and data[k] >= 0, f"[{label}] CarSearchResponse.{k} must be non-neg int"
    assert isinstance(data["has_more"], bool), f"[{label}] CarSearchResponse.has_more must be bool"
    assert isinstance(data["offers"], list), f"[{label}] CarSearchResponse.offers must be list"
    for idx, offer in enumerate(data["offers"]):
        _assert_arkts_vehicle_offer(offer, f"[{label}] CarSearchResponse.offers[{idx}]")


def _assert_arkts_health_independent(data: Dict[str, Any], label: str) -> None:
    _assert_exact_keys(data, _ARKTS_HEALTH_RESPONSE_KEYS, f"[{label}] HealthResponse")
    for k in ("ok", "mcp_live", "llm_live"):
        assert isinstance(data[k], bool), f"[{label}] HealthResponse.{k} must be bool"
    assert isinstance(data["version"], str), f"[{label}] HealthResponse.version must be str"


# ==============================================================================
# HTTP Client & Strict ArkTS Schema Assertion Helpers
# ==============================================================================


class TestHTTPClient:
    """Thin stdlib HTTP JSON client for loopback testing with millisecond timing."""

    def __init__(self, base_url: str) -> None:
        self.base_url = base_url.rstrip("/")
        parsed = urllib.parse.urlparse(self.base_url)
        self.host = parsed.hostname or "127.0.0.1"
        self.port = int(parsed.port or 80)

    def request_raw(
        self,
        method: str,
        path: str,
        raw_body: Optional[bytes] = None,
        headers: Optional[Dict[str, str]] = None,
        timeout: float = 30.0,
    ) -> Tuple[int, Dict[str, str], bytes, float]:
        url = f"{self.base_url}{path}"
        hdrs = dict(headers or {})
        req = urllib.request.Request(url, data=raw_body, headers=hdrs, method=method)
        t0 = time.perf_counter()
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                status = int(resp.status)
                resp_headers = {k.lower(): v for k, v in resp.headers.items()}
                body_bytes = resp.read()
        except urllib.error.HTTPError as exc:
            status = int(exc.code)
            resp_headers = {k.lower(): v for k, v in exc.headers.items()} if exc.headers else {}
            body_bytes = exc.read()
        elapsed_ms = (time.perf_counter() - t0) * 1000.0
        return status, resp_headers, body_bytes, elapsed_ms

    def request_json(
        self,
        method: str,
        path: str,
        payload: Optional[Dict[str, Any]] = None,
        timeout: float = 30.0,
    ) -> Tuple[int, Dict[str, str], Dict[str, Any], float]:
        raw: Optional[bytes] = None
        headers: Dict[str, str] = {}
        if payload is not None:
            raw = json.dumps(payload, ensure_ascii=False).encode("utf-8")
            headers["Content-Type"] = "application/json"
        status, resp_headers, body_bytes, elapsed_ms = self.request_raw(
            method=method,
            path=path,
            raw_body=raw,
            headers=headers,
            timeout=timeout,
        )
        text = body_bytes.decode("utf-8", errors="replace") if body_bytes else ""
        parsed: Dict[str, Any] = {}
        if text.strip():
            obj = json.loads(text)
            assert isinstance(obj, dict), f"{method} {path}: expected JSON object, got {type(obj).__name__}"
            parsed = obj
        return status, resp_headers, parsed, elapsed_ms

    def raw_socket_request(
        self,
        method: str,
        path: str,
        headers: Optional[Dict[str, str]] = None,
        body: bytes = b"",
        timeout: float = 5.0,
    ) -> Tuple[int, Dict[str, str], bytes]:
        """Low-level stdlib socket HTTP/1.1 helper for testing Content-Length edge cases cleanly."""
        req_lines = [f"{method} {path} HTTP/1.1", f"Host: {self.host}:{self.port}"]
        has_conn = False
        for k, v in (headers or {}).items():
            if k.lower() == "connection":
                has_conn = True
            req_lines.append(f"{k}: {v}")
        if not has_conn:
            req_lines.append("Connection: close")
        raw_req = ("\r\n".join(req_lines) + "\r\n\r\n").encode("latin-1") + body

        with socket.create_connection((self.host, self.port), timeout=timeout) as sock:
            sock.settimeout(timeout)
            sock.sendall(raw_req)
            try:
                sock.shutdown(socket.SHUT_WR)
            except OSError:
                pass
            chunks: List[bytes] = []
            while True:
                try:
                    chunk = sock.recv(65536)
                except (ConnectionResetError, TimeoutError, socket.timeout):
                    break
                if not chunk:
                    break
                chunks.append(chunk)

        raw_resp = b"".join(chunks)
        header_blob, _, resp_body = raw_resp.partition(b"\r\n\r\n")
        header_lines = header_blob.decode("latin-1", errors="replace").split("\r\n")
        assert header_lines and header_lines[0].startswith("HTTP/"), (
            f"Malformed raw HTTP response for {method} {path}: {raw_resp[:200]!r}"
        )
        status_code = int(header_lines[0].split(" ", 2)[1])
        resp_headers: Dict[str, str] = {}
        for line in header_lines[1:]:
            if ":" in line:
                k, v = line.split(":", 1)
                resp_headers[k.strip().lower()] = v.strip()
        return status_code, resp_headers, resp_body


def assert_strict_health(data: Dict[str, Any], label: str) -> None:
    """Validates a HealthResponse strictly against Types.ets and contracts/api_contract.md."""
    errors = validate_health_response(data)
    assert not errors, f"[{label}] HealthResponse schema violation: {errors}"
    _assert_arkts_health_independent(data, label)


def assert_strict_car_search(data: Dict[str, Any], label: str) -> None:
    """Validates a CarSearchResponse strictly against Types.ets and contracts/api_contract.md."""
    errors = validate_car_search_response(data)
    assert not errors, f"[{label}] CarSearchResponse schema violation:\n  - " + "\n  - ".join(errors)
    _assert_arkts_car_search_independent(data, label)


def assert_strict_trip_state(data: Dict[str, Any], label: str) -> None:
    """Validates a TripState strictly against Types.ets, contracts/api_contract.md + independent checks."""
    errors = validate_trip_state(data)
    assert not errors, f"[{label}] TripState ArkTS schema violation:\n  - " + "\n  - ".join(errors)
    _assert_arkts_trip_state_independent(data, label)

    # Independent checks required by Phase 4 spec
    capsule = data["live_view"]["capsule_text"]
    assert isinstance(capsule, str) and len(capsule) <= 22, (
        f"[{label}] live_view.capsule_text exceeds 22 chars: len={len(capsule)} ({capsule!r})"
    )

    start_iso = data["calendar_writeback"]["start_iso"]
    end_iso = data["calendar_writeback"]["end_iso"]
    parsed_start = datetime.fromisoformat(start_iso)
    parsed_end = datetime.fromisoformat(end_iso)
    assert parsed_start.tzinfo is not None, f"[{label}] calendar_writeback.start_iso missing tz: {start_iso!r}"
    assert parsed_end.tzinfo is not None, f"[{label}] calendar_writeback.end_iso missing tz: {end_iso!r}"


def assert_strict_error(
    status: int,
    data: Dict[str, Any],
    expected_status: int,
    label: str,
) -> None:
    """Asserts exact HTTP error status AND exact single-key {"error": "..."} schema."""
    assert status == expected_status, (
        f"[{label}] Expected HTTP {expected_status}, got {status} (body={data!r})"
    )
    assert set(data.keys()) == {"error"}, (
        f"[{label}] Error response must have exact single key {{'error'}}, got keys={sorted(data.keys())} (body={data!r})"
    )
    assert isinstance(data["error"], str) and len(data["error"].strip()) > 0, (
        f"[{label}] Error message must be a non-empty string, got {data['error']!r}"
    )


def make_sense_request(
    *,
    device_id: str = "deveco-emu",
    demo_preset: str = "",
    fast_mock: bool = True,
    calendar_events: Optional[List[Dict[str, str]]] = None,
    ocr_texts: Optional[List[str]] = None,
    photos: Optional[List[Dict[str, str]]] = None,
    location: Optional[Dict[str, Any]] = None,
    shared_items: Optional[List[Dict[str, str]]] = None,
    agent_memories: Optional[List[str]] = None,
    include_agent_memories: bool = True,
    voice_prompt: str = "",
) -> Dict[str, Any]:
    req: Dict[str, Any] = {
        "device_id": device_id,
        "calendar_events": calendar_events if calendar_events is not None else [],
        "ocr_texts": ocr_texts if ocr_texts is not None else [],
        "photos": photos if photos is not None else [],
        "location": location,
        "shared_items": shared_items if shared_items is not None else [],
        "voice_prompt": voice_prompt,
        "demo_preset": demo_preset,
        "fast_mock": fast_mock,
    }
    if include_agent_memories:
        req["agent_memories"] = agent_memories if agent_memories is not None else []
    return req


def make_native_st_anton_request(
    *,
    device_id: str = "mate-60",
    fast_mock: bool = False,
    agent_memories: Optional[List[str]] = None,
) -> Tuple[Dict[str, Any], str, str]:
    p_date = (date.today() + timedelta(days=6)).isoformat()
    r_date = (date.today() + timedelta(days=9)).isoformat()
    req = make_sense_request(
        device_id=device_id,
        calendar_events=[
            {
                "title": "Flight LH123 -> MUC · St. Anton Ski Crew (4 friends)",
                "location": "Munich Airport T2",
                "start_iso": f"{p_date}T18:30:00+01:00",
                "end_iso": f"{r_date}T18:00:00+01:00",
            }
        ],
        ocr_texts=[
            "LUFTHANSA LH123 ARRIVAL MUC T2 18:30",
            "AUTOMATIC ONLY · 2 SNOWBOARDS",
        ],
        photos=[],
        location={
            "latitude": 48.3537,
            "longitude": 11.7750,
            "place_hint": "Munich Airport",
            "geofence_event": "ENTER_MUC_AIRPORT",
        },
        shared_items=[],
        agent_memories=agent_memories if agent_memories is not None else [],
        voice_prompt="",
        demo_preset="",
        fast_mock=fast_mock,
    )
    return req, p_date, r_date


def _find_addon(trip: Dict[str, Any], code: str) -> Optional[Dict[str, Any]]:
    for item in trip.get("addons", []):
        if item.get("id") == code:
            return item
    return None


def _safe_cancel_session(client: TestHTTPClient, session_id: str, timeout: float = 60.0) -> None:
    """Best-effort teardown helper so no active reservation is ever orphaned."""
    if not session_id:
        return
    try:
        status, _, data, _ = client.request_json(
            "POST",
            "/v1/cancel",
            {"session_id": session_id, "confirm": True},
            timeout=timeout,
        )
        if status == 200:
            print(f"    [cleanup] Cancelled session {session_id} -> status={data.get('status')}")
    except Exception as exc:
        print(f"    [cleanup] Warning: failed to cancel {session_id}: {exc}")


# ==============================================================================
# Test Sections
# ==============================================================================


def run_contract_validator_parity_check(client: TestHTTPClient) -> None:
    """Verifies that both v1_serializer validators and Types.ets checks catch schema regressions."""
    print("\n=== 0. ArkTS Types.ets Contract Validator Parity Self-Check ===")

    status, _, sample_trip, _ = client.request_json(
        "POST",
        "/v1/sense",
        make_sense_request(device_id="parity-check", demo_preset="alpine_ski", fast_mock=True),
    )
    assert status == 200
    assert_strict_trip_state(sample_trip, "parity:valid_trip")

    # 1. Extra top-level key rejected
    bad_extra = copy.deepcopy(sample_trip)
    bad_extra["extra_field"] = "nope"
    assert validate_trip_state(bad_extra), "validate_trip_state failed to reject extra top-level key"

    # 2. Missing top-level key rejected
    bad_missing = copy.deepcopy(sample_trip)
    del bad_missing["why_mileage"]
    assert validate_trip_state(bad_missing), "validate_trip_state failed to reject missing top-level key"

    # 3. Null on non-nullable field rejected
    bad_null = copy.deepcopy(sample_trip)
    bad_null["why_car"] = None
    assert validate_trip_state(bad_null), "validate_trip_state failed to reject None on non-nullable field"

    # 4. Bool masquerading as int rejected
    bad_bool_int = copy.deepcopy(sample_trip)
    bad_bool_int["mcp_steps_completed"] = True
    assert validate_trip_state(bad_bool_int), "validate_trip_state failed to reject bool for int field"

    # 5. Non-zero pii_leaked rejected
    bad_pii = copy.deepcopy(sample_trip)
    bad_pii["privacy"]["pii_leaked"] = 1
    assert validate_trip_state(bad_pii), "validate_trip_state failed to reject pii_leaked != 0"

    # 6. Oversized capsule_text (>22 chars) rejected
    bad_capsule = copy.deepcopy(sample_trip)
    bad_capsule["live_view"]["capsule_text"] = "X" * 23
    assert validate_trip_state(bad_capsule), "validate_trip_state failed to reject capsule_text > 22 chars"

    # 7. HealthResponse & CarSearchResponse mutation checks
    bad_health = {"ok": "yes", "version": "1.0.0", "mcp_live": True, "llm_live": False}
    assert validate_health_response(bad_health), "validate_health_response failed to reject non-bool ok"

    status, _, sample_search, _ = client.request_json("GET", "/v1/cars?fast_mock=true")
    assert status == 200
    assert_strict_car_search(sample_search, "parity:valid_car_search")
    bad_search = copy.deepcopy(sample_search)
    bad_search["has_more"] = 1
    assert validate_car_search_response(bad_search), "validate_car_search_response failed to reject int for bool has_more"

    print(
        "  [PASS] Strict ArkTS Types.ets parity verified "
        "(31 TripState keys + 11 nested structs, CarSearchResponse, HealthResponse)"
    )


def run_health_and_warmup(client: TestHTTPClient) -> None:
    print("\n=== 1. Health Check & Fast-Mock Warmup ===")

    status, headers, data, ms = client.request_json("GET", "/v1/health", timeout=15.0)
    assert status == 200, f"GET /v1/health returned {status}: {data}"
    assert_strict_health(data, "GET /v1/health")
    assert data["ok"] is True, f"Expected ok=True, got {data}"
    assert data["version"], f"Expected non-empty version, got {data}"
    assert headers.get("access-control-allow-origin") == "*", "Missing CORS wildcard header on /v1/health"
    assert headers.get("cache-control") == "no-store", f"Expected Cache-Control: no-store, got {headers}"
    print(
        f"  [PASS] GET /v1/health ({ms:.1f}ms) -> version={data['version']} "
        f"mcp_live={data['mcp_live']} llm_live={data['llm_live']}"
    )

    # Single warmup call before strict <50ms timing checks (primes ZoneInfo / regex caches)
    w_status, _, w_data, w_ms = client.request_json(
        "POST",
        "/v1/sense",
        make_sense_request(device_id="warmup-emu", demo_preset="alpine_ski", fast_mock=True),
    )
    assert w_status == 200, f"Warmup /v1/sense failed: {w_status} {w_data}"
    assert_strict_trip_state(w_data, "warmup POST /v1/sense")
    print(f"  [PASS] Warmup POST /v1/sense fast_mock ({w_ms:.1f}ms) -> session_id={w_data['session_id']}")


def run_fast_mock_presets_and_custom(client: TestHTTPClient) -> None:
    print("\n=== 2. Fast-Mock Presets & Custom Native HarmonyOS Signals (<50ms each) ===")

    for preset in ("alpine_ski", "lake_como", "ikea_move"):
        status, _, data, ms = client.request_json(
            "POST",
            "/v1/sense",
            make_sense_request(device_id=f"emu-{preset}", demo_preset=preset, fast_mock=True),
        )
        assert status == 200, f"POST /v1/sense ({preset}) failed: {status} {data}"
        assert_strict_trip_state(data, f"POST /v1/sense ({preset})")
        assert data["mode"] == "fast_mock", f"Expected mode=fast_mock, got {data['mode']}"
        assert data["status"] == "staged", f"Expected status=staged, got {data['status']}"
        assert data["mcp_steps_completed"] == 9, f"Expected 9 steps, got {data['mcp_steps_completed']}"
        assert data["vehicle"]["title"] != "", f"Missing vehicle title for {preset}"
        assert ms < 50.0, f"fast_mock /v1/sense ({preset}) took {ms:.2f}ms (limit <50ms)"
        print(
            f"  [PASS] Preset '{preset}' ({ms:.2f}ms < 50ms) -> "
            f"{data['vehicle']['title']} | {data['world']['destination_name']} | {data['total_price']}"
        )

    # Custom native HarmonyOS SenseRequest (demo_preset="" with CalendarKit + CoreVisionKit + LocationKit)
    custom_req, p_date, _ = make_native_st_anton_request(device_id="mate-60-mock", fast_mock=True)
    status, _, data, ms = client.request_json("POST", "/v1/sense", custom_req)
    assert status == 200, f"POST /v1/sense (custom native) failed: {status} {data}"
    assert_strict_trip_state(data, "POST /v1/sense (custom native fast_mock)")
    assert data["mode"] == "fast_mock"
    assert data["status"] == "staged"
    assert data["pickup_at"] == f"{p_date} 19:00", (
        f"Expected +30m flight buffer -> '{p_date} 19:00', got {data['pickup_at']!r}"
    )
    assert data["world"]["cross_border"] is True, f"Expected cross_border=True, got {data['world']}"
    assert "st. anton" in data["world"]["destination_name"].lower(), (
        f"Expected St. Anton destination, got {data['world']['destination_name']!r}"
    )
    assert ms < 50.0, f"fast_mock /v1/sense (custom native) took {ms:.2f}ms (limit <50ms)"
    print(
        f"  [PASS] Custom Native HarmonyOS fast_mock ({ms:.2f}ms < 50ms) -> "
        f"pickup_at={data['pickup_at']} | dest={data['world']['destination_name']} | cross_border=True"
    )


def run_agent_memories_tests(client: TestHTTPClient) -> None:
    print("\n=== 2b. agent_memories Intake, Selection Influence, PII Safety & Validation ===")

    p_date = (date.today() + timedelta(days=6)).isoformat()
    r_date = (date.today() + timedelta(days=9)).isoformat()
    base_cal = [
        {
            "title": "Weekend Trip to Innsbruck",
            "location": "Munich Airport",
            "start_iso": f"{p_date}T10:00:00+01:00",
            "end_iso": f"{r_date}T18:00:00+01:00",
        }
    ]
    base_loc = {
        "latitude": 48.3537,
        "longitude": 11.7750,
        "place_hint": "Munich Airport",
        "geofence_event": "ENTER_MUC_AIRPORT",
    }

    # 1. Baseline without agent_memories vs memory-enriched selection
    st_base, _, base_trip, ms_base = client.request_json(
        "POST",
        "/v1/sense",
        make_sense_request(
            device_id="mem-baseline",
            calendar_events=base_cal,
            location=base_loc,
            agent_memories=[],
            fast_mock=True,
        ),
    )
    assert st_base == 200, f"Baseline sense failed: {st_base} {base_trip}"
    assert_strict_trip_state(base_trip, "agent_memories:baseline")
    assert ms_base < 50.0, f"Baseline sense took {ms_base:.2f}ms >= 50ms"

    st_mem, _, mem_trip, ms_mem = client.request_json(
        "POST",
        "/v1/sense",
        make_sense_request(
            device_id="mem-enriched",
            calendar_events=base_cal,
            location=base_loc,
            agent_memories=[
                "ChatGPT memory: User wants electric only automatic SUV with ski rack and child seat for mountain trips.",
                "ChatGPT memory: Avoid manual transmission and always select full zero-deductible protection.",
            ],
            fast_mock=True,
        ),
    )
    assert st_mem == 200, f"Memory-enriched sense failed: {st_mem} {mem_trip}"
    assert_strict_trip_state(mem_trip, "agent_memories:enriched")
    assert ms_mem < 50.0, f"Memory-enriched sense took {ms_mem:.2f}ms >= 50ms"
    assert mem_trip["vehicle"]["is_electric"] is True, (
        f"Expected agent_memories to promote an EV primary vehicle, got {mem_trip['vehicle']}"
    )
    assert mem_trip["vehicle"]["transmission"] == "Automatic"
    assert mem_trip["why_car"].strip() != ""
    assert mem_trip["why_car"] != base_trip["why_car"] or mem_trip["vehicle"]["title"] != base_trip["vehicle"]["title"], (
        "Expected agent_memories to influence vehicle selection or why_car rationale"
    )
    assert mem_trip["privacy"]["pii_leaked"] == 0
    assert mem_trip["privacy"]["raw_items_scanned"] > base_trip["privacy"]["raw_items_scanned"], (
        f"Expected raw_items_scanned to count agent_memories: base={base_trip['privacy']['raw_items_scanned']}, "
        f"mem={mem_trip['privacy']['raw_items_scanned']}"
    )
    tokens_joined = " ".join(mem_trip["privacy"]["tokens_shared"]).lower()
    assert "electric" in tokens_joined and "automatic" in tokens_joined, (
        f"Expected memory-derived tokens in privacy.tokens_shared, got {mem_trip['privacy']['tokens_shared']}"
    )
    print(
        f"  [PASS] Valid agent_memories ({ms_mem:.2f}ms) -> {base_trip['vehicle']['title']} => "
        f"{mem_trip['vehicle']['title']} (EV=True) | tokens={mem_trip['privacy']['tokens_shared']}"
    )

    # 2. PII-bearing memory inputs: pii_leaked == 0 and raw PII never leaks into TripState
    pii_tokens = [
        "erika.mustermann@secret-corp.de",
        "+491709876543",
        "C01X00T47",
        "DE89370400440532013000",
    ]
    st_pii, _, pii_trip, ms_pii = client.request_json(
        "POST",
        "/v1/sense",
        make_sense_request(
            device_id="mem-pii-test",
            calendar_events=base_cal,
            location=base_loc,
            agent_memories=[
                f"User Erika Mustermann (email {pii_tokens[0]}, phone {pii_tokens[1]}, "
                f"passport {pii_tokens[2]}, IBAN {pii_tokens[3]}) prefers an automatic SUV with ski rack to St. Anton.",
            ],
            fast_mock=True,
        ),
    )
    assert st_pii == 200, f"PII memory sense failed: {st_pii} {pii_trip}"
    assert_strict_trip_state(pii_trip, "agent_memories:pii")
    assert ms_pii < 50.0, f"PII memory sense took {ms_pii:.2f}ms >= 50ms"
    assert pii_trip["privacy"]["pii_leaked"] == 0
    serialized_trip_json = json.dumps(pii_trip, ensure_ascii=False).lower()
    for secret in pii_tokens:
        assert secret.lower() not in serialized_trip_json, (
            f"Raw PII token {secret!r} leaked into TripState payload!"
        )
    print(f"  [PASS] PII-bearing agent_memories ({ms_pii:.2f}ms) -> pii_leaked=0, 0 raw PII strings in response")

    # 3. Empty list [] vs omitted field (defaults to [])
    st_empty, _, empty_trip, ms_empty = client.request_json(
        "POST",
        "/v1/sense",
        make_sense_request(
            device_id="mem-empty",
            demo_preset="alpine_ski",
            agent_memories=[],
            include_agent_memories=True,
            fast_mock=True,
        ),
    )
    assert st_empty == 200
    assert_strict_trip_state(empty_trip, "agent_memories:empty_list")
    assert ms_empty < 50.0

    omitted_payload = make_sense_request(
        device_id="mem-omitted",
        demo_preset="alpine_ski",
        include_agent_memories=False,
        fast_mock=True,
    )
    assert "agent_memories" not in omitted_payload
    st_omit, _, omit_trip, ms_omit = client.request_json("POST", "/v1/sense", omitted_payload)
    assert st_omit == 200, f"Omitted agent_memories failed: {st_omit} {omit_trip}"
    assert_strict_trip_state(omit_trip, "agent_memories:omitted")
    assert ms_omit < 50.0
    assert omit_trip["vehicle"]["title"] == empty_trip["vehicle"]["title"]
    print(f"  [PASS] agent_memories=[] ({ms_empty:.2f}ms) & omitted ({ms_omit:.2f}ms) -> identical staging")

    # 4. Whitespace-only, noisy, and very long strings handled gracefully
    st_ws, _, ws_trip, _ = client.request_json(
        "POST",
        "/v1/sense",
        make_sense_request(
            device_id="mem-whitespace",
            demo_preset="alpine_ski",
            agent_memories=["", "   ", "\t\n  "],
            fast_mock=True,
        ),
    )
    assert st_ws == 200, f"Whitespace agent_memories failed: {st_ws} {ws_trip}"
    assert_strict_trip_state(ws_trip, "agent_memories:whitespace")
    assert ws_trip["privacy"]["pii_leaked"] == 0

    long_noisy = [
        "   " + ("filler_context " * 800) + "automatic SUV ski rack",
        "noisy symbols !@#$%^&*()_+ [] {} | ; : <> ? " * 100,
    ] + [f"memory note #{i}: prefers comfortable ride" for i in range(40)]
    st_long, _, long_trip, _ = client.request_json(
        "POST",
        "/v1/sense",
        make_sense_request(
            device_id="mem-long-noisy",
            calendar_events=base_cal,
            location=base_loc,
            agent_memories=long_noisy,
            fast_mock=True,
        ),
    )
    assert st_long == 200, f"Long/noisy agent_memories failed: {st_long} {long_trip}"
    assert_strict_trip_state(long_trip, "agent_memories:long_noisy")
    assert long_trip["privacy"]["pii_leaked"] == 0
    print("  [PASS] Whitespace, noisy, and very long agent_memories handled gracefully (valid TripState)")

    # 5. Invalid agent_memories types -> strict 400 Bad Request
    invalid_cases: List[Tuple[str, Any]] = [
        ("string instead of list", "prefer automatic SUV"),
        ("int instead of list", 42),
        ("dict instead of list", {"pref": "suv"}),
        ("list containing int", ["valid memory", 123]),
        ("list containing dict", [{"text": "prefer SUV"}]),
        ("list containing bool", ["valid memory", True]),
        ("list containing None", ["valid memory", None]),
    ]
    for label, bad_val in invalid_cases:
        bad_req = make_sense_request(device_id="mem-bad", demo_preset="alpine_ski", fast_mock=True)
        bad_req["agent_memories"] = bad_val
        st_bad, _, err_body, _ = client.request_json("POST", "/v1/sense", bad_req)
        assert_strict_error(st_bad, err_body, 400, f"agent_memories invalid ({label})")
    print(f"  [PASS] {len(invalid_cases)} invalid agent_memories type payloads -> strict 400")


def run_fast_mock_full_lifecycle(client: TestHTTPClient) -> None:
    print("\n=== 3. Full Fast-Mock Lifecycle (<50ms/call, <500ms total) ===")
    lifecycle_t0 = time.perf_counter()
    sid = ""

    try:
        # Step 1: POST /v1/sense (alpine_ski)
        status, _, staged, ms = client.request_json(
            "POST",
            "/v1/sense",
            make_sense_request(device_id="mate-60", demo_preset="alpine_ski", fast_mock=True),
        )
        assert status == 200, f"sense failed: {status} {staged}"
        assert_strict_trip_state(staged, "lifecycle:sense")
        assert ms < 50.0, f"sense latency {ms:.2f}ms >= 50ms"

        sid = staged["session_id"]
        assert sid != ""
        assert staged["status"] == "staged"
        assert staged["mode"] == "fast_mock"
        assert staged["mcp_steps_completed"] == 9
        assert staged["widget_card"]["badge"] == "STAGED"
        assert staged["live_view"]["progress_percent"] == 50
        assert staged["digital_key"] is None
        assert staged["continuation"]["active_screen"] == "copilot"
        print(
            f"  [PASS] POST /v1/sense ({ms:.2f}ms) -> sid={sid} car={staged['vehicle']['title']} "
            f"total={staged['total_price']}"
        )

        # Step 2: POST /v1/copilot — Knock-to-Share add_addon_code="AD"
        price_before_ad = staged["total_price"]
        split_before_ad = staged["knock_share"]["split_estimate"]
        ad_before = _find_addon(staged, "AD")
        assert ad_before is not None, f"Expected 'AD' addon option in fast_mock: {staged['addons']}"

        status, _, after_ad, ms = client.request_json(
            "POST",
            "/v1/copilot",
            {
                "session_id": sid,
                "message": "",
                "swap_offer_id": "",
                "add_addon_code": "AD",
                "remove_addon_code": "",
                "protection_id": "",
                "mileage_plan_number": "",
            },
        )
        assert status == 200, f"copilot add AD failed: {status} {after_ad}"
        assert_strict_trip_state(after_ad, "lifecycle:copilot(add AD)")
        assert ms < 50.0, f"copilot(add AD) latency {ms:.2f}ms >= 50ms"

        ad_after = _find_addon(after_ad, "AD")
        assert ad_after is not None and ad_after["selected"] is True, f"AD not selected after copilot: {after_ad['addons']}"
        if not ad_before["selected"]:
            assert after_ad["total_price"] != price_before_ad, (
                f"Expected total_price to change when adding AD: before={price_before_ad}, after={after_ad['total_price']}"
            )
            assert after_ad["knock_share"]["split_estimate"] != split_before_ad, (
                f"Expected knock_share.split_estimate to update: before={split_before_ad}, after={after_ad['knock_share']['split_estimate']}"
            )
        reply_low = after_ad["spoken_reply"].lower()
        assert any(tok in reply_low for tok in ("co-driver", "driver", "total", after_ad["total_price"].lower())), (
            f"Expected spoken_reply to mention co-driver/total, got: {after_ad['spoken_reply']!r}"
        )
        print(
            f"  [PASS] POST /v1/copilot add_addon_code='AD' ({ms:.2f}ms) -> "
            f"{price_before_ad} -> {after_ad['total_price']} | split={after_ad['knock_share']['split_estimate']}"
        )

        # Step 3: POST /v1/copilot — swap_offer_id to dream_upgrade
        dream = after_ad["dream_upgrade"]
        assert dream is not None and dream["offer_id"], "Expected non-null dream_upgrade in alpine_ski fast_mock"
        dream_id = dream["offer_id"]
        dream_title = dream["title"]

        status, _, after_swap, ms = client.request_json(
            "POST",
            "/v1/copilot",
            {
                "session_id": sid,
                "message": "",
                "swap_offer_id": dream_id,
                "add_addon_code": "",
                "remove_addon_code": "",
                "protection_id": "",
                "mileage_plan_number": "",
            },
        )
        assert status == 200, f"copilot swap_offer_id failed: {status} {after_swap}"
        assert_strict_trip_state(after_swap, "lifecycle:copilot(swap_offer_id)")
        assert ms < 50.0, f"copilot(swap) latency {ms:.2f}ms >= 50ms"
        assert after_swap["vehicle"]["title"] == dream_title, (
            f"Expected vehicle.title={dream_title!r}, got {after_swap['vehicle']['title']!r}"
        )
        print(
            f"  [PASS] POST /v1/copilot swap_offer_id ({ms:.2f}ms) -> "
            f"swapped to {after_swap['vehicle']['title']} ({after_swap['total_price']})"
        )

        # Step 4: POST /v1/copilot — voice Q&A message
        status, _, after_qa, ms = client.request_json(
            "POST",
            "/v1/copilot",
            {
                "session_id": sid,
                "message": "What protection is included?",
                "swap_offer_id": "",
                "add_addon_code": "",
                "remove_addon_code": "",
                "protection_id": "",
                "mileage_plan_number": "",
            },
        )
        assert status == 200, f"copilot voice message failed: {status} {after_qa}"
        assert_strict_trip_state(after_qa, "lifecycle:copilot(voice Q&A)")
        assert ms < 50.0, f"copilot(voice Q&A) latency {ms:.2f}ms >= 50ms"
        assert after_qa["status"] == "staged", f"Expected still staged after Q&A, got {after_qa['status']}"
        assert len(after_qa["spoken_reply"].strip()) > 0, "Expected non-empty spoken_reply"
        print(f"  [PASS] POST /v1/copilot voice Q&A ({ms:.2f}ms) -> {after_qa['spoken_reply']!r}")

        # Step 5: POST /v1/confirm (sms_opt_in=True)
        status, _, confirmed, ms = client.request_json(
            "POST",
            "/v1/confirm",
            {"session_id": sid, "sms_opt_in": True},
        )
        assert status == 200, f"confirm failed: {status} {confirmed}"
        assert_strict_trip_state(confirmed, "lifecycle:confirm")
        assert ms < 50.0, f"confirm latency {ms:.2f}ms >= 50ms"

        res_id = confirmed["reservation_id"]
        assert confirmed["status"] == "confirmed"
        assert res_id != ""
        assert confirmed["mcp_steps_completed"] == 10
        assert confirmed["digital_key"] is not None
        assert confirmed["digital_key"]["protocol"] == "NearLink + NFC"
        assert confirmed["widget_card"]["badge"] == "CONFIRMED"
        assert confirmed["widget_card"]["primary_cta"] == "Unlock Key"
        assert confirmed["live_view"]["progress_percent"] == 85
        assert confirmed["continuation"]["active_screen"] == "cockpit"
        print(
            f"  [PASS] POST /v1/confirm ({ms:.2f}ms) -> res_id={res_id} "
            f"key={confirmed['digital_key']['key_id']} protocol={confirmed['digital_key']['protocol']}"
        )

        # Step 6: Confirm idempotency (second POST /v1/confirm returns 200 with same reservation_id)
        status, _, confirmed2, ms = client.request_json(
            "POST",
            "/v1/confirm",
            {"session_id": sid, "sms_opt_in": True},
        )
        assert status == 200, f"confirm idempotency failed: {status} {confirmed2}"
        assert_strict_trip_state(confirmed2, "lifecycle:confirm(idempotent)")
        assert ms < 50.0, f"confirm(idempotent) latency {ms:.2f}ms >= 50ms"
        assert confirmed2["reservation_id"] == res_id, (
            f"Confirm not idempotent: {res_id!r} vs {confirmed2['reservation_id']!r}"
        )
        print(f"  [PASS] POST /v1/confirm idempotent ({ms:.2f}ms) -> same res_id={confirmed2['reservation_id']}")

        # Step 7: GET /v1/trip/{id} returns identical strict TripState
        status, _, fetched, ms = client.request_json("GET", f"/v1/trip/{sid}")
        assert status == 200, f"GET /v1/trip/{sid} failed: {status} {fetched}"
        assert_strict_trip_state(fetched, "lifecycle:get_trip")
        assert ms < 50.0, f"get_trip latency {ms:.2f}ms >= 50ms"
        assert fetched == confirmed, "GET /v1/trip/{id} did not return identical TripState to confirmed response"
        print(f"  [PASS] GET /v1/trip/{sid} ({ms:.2f}ms) -> exact TripState parity verified")

        # Step 8a: POST /v1/heal — flight_delay
        old_res_id = confirmed["reservation_id"]
        old_pickup = confirmed["pickup_at"]
        status, _, healed_flight, ms = client.request_json(
            "POST",
            "/v1/heal",
            {"session_id": sid, "trigger": "flight_delay", "detail": "LH123 delayed +120m"},
        )
        assert status == 200, f"heal(flight_delay) failed: {status} {healed_flight}"
        assert_strict_trip_state(healed_flight, "lifecycle:heal(flight_delay)")
        assert ms < 50.0, f"heal(flight_delay) latency {ms:.2f}ms >= 50ms"
        assert healed_flight["status"] == "confirmed"
        assert healed_flight["reservation_id"] != "" and healed_flight["reservation_id"] != old_res_id, (
            f"Expected new reservation_id after flight_delay heal: old={old_res_id}, new={healed_flight['reservation_id']}"
        )
        assert healed_flight["pickup_at"] != old_pickup, (
            f"Expected shifted pickup_at: old={old_pickup}, new={healed_flight['pickup_at']}"
        )
        assert healed_flight["widget_card"]["badge"] == "SELF-HEALED"
        assert healed_flight["live_view"]["alert_banner"] != ""
        assert healed_flight["last_heal_summary"] != ""
        print(
            f"  [PASS] POST /v1/heal flight_delay ({ms:.2f}ms) -> "
            f"res_id {old_res_id}->{healed_flight['reservation_id']} pickup {old_pickup}->{healed_flight['pickup_at']}"
        )

        # Step 8b: POST /v1/heal — traffic_jam
        prev_res = healed_flight["reservation_id"]
        prev_ret = healed_flight["return_at"]
        status, _, healed_traffic, ms = client.request_json(
            "POST",
            "/v1/heal",
            {"session_id": sid, "trigger": "traffic_jam", "detail": "A8 jam near Rosenheim +45m"},
        )
        assert status == 200, f"heal(traffic_jam) failed: {status} {healed_traffic}"
        assert_strict_trip_state(healed_traffic, "lifecycle:heal(traffic_jam)")
        assert ms < 50.0, f"heal(traffic_jam) latency {ms:.2f}ms >= 50ms"
        assert healed_traffic["status"] == "confirmed"
        assert healed_traffic["reservation_id"] != prev_res
        assert healed_traffic["return_at"] != prev_ret, (
            f"Expected return_at to extend on traffic_jam: old={prev_ret}, new={healed_traffic['return_at']}"
        )
        assert healed_traffic["widget_card"]["badge"] == "SELF-HEALED"
        assert healed_traffic["live_view"]["alert_banner"] != ""
        assert healed_traffic["last_heal_summary"] != ""
        print(
            f"  [PASS] POST /v1/heal traffic_jam ({ms:.2f}ms) -> "
            f"return {prev_ret}->{healed_traffic['return_at']}"
        )

        # Step 8c: POST /v1/heal — weather_alert
        prev_res = healed_traffic["reservation_id"]
        prev_pickup = healed_traffic["pickup_at"]
        status, _, healed_weather, ms = client.request_json(
            "POST",
            "/v1/heal",
            {"session_id": sid, "trigger": "weather_alert", "detail": "Arlberg blizzard warning"},
        )
        assert status == 200, f"heal(weather_alert) failed: {status} {healed_weather}"
        assert_strict_trip_state(healed_weather, "lifecycle:heal(weather_alert)")
        assert ms < 50.0, f"heal(weather_alert) latency {ms:.2f}ms >= 50ms"
        assert healed_weather["status"] == "confirmed"
        assert healed_weather["reservation_id"] != prev_res
        assert healed_weather["pickup_at"] != prev_pickup
        assert healed_weather["widget_card"]["badge"] == "SELF-HEALED"
        assert healed_weather["live_view"]["alert_banner"] != ""
        assert healed_weather["last_heal_summary"] != ""
        print(
            f"  [PASS] POST /v1/heal weather_alert ({ms:.2f}ms) -> "
            f"pickup {prev_pickup}->{healed_weather['pickup_at']}"
        )

        # Step 8d: POST /v1/heal — geofence_arrival
        prev_res = healed_weather["reservation_id"]
        status, _, healed_geo, ms = client.request_json(
            "POST",
            "/v1/heal",
            {"session_id": sid, "trigger": "geofence_arrival", "detail": "Arrived at MUC Terminal 2"},
        )
        assert status == 200, f"heal(geofence_arrival) failed: {status} {healed_geo}"
        assert_strict_trip_state(healed_geo, "lifecycle:heal(geofence_arrival)")
        assert ms < 50.0, f"heal(geofence_arrival) latency {ms:.2f}ms >= 50ms"
        assert healed_geo["status"] == "confirmed"
        assert healed_geo["reservation_id"] == prev_res, "geofence_arrival should preserve reservation_id"
        assert healed_geo["digital_key"] is not None and healed_geo["digital_key"]["climate_on"] is True
        assert healed_geo["widget_card"]["badge"] == "SELF-HEALED"
        assert healed_geo["live_view"]["alert_banner"] != ""
        assert healed_geo["last_heal_summary"] != ""
        print(
            f"  [PASS] POST /v1/heal geofence_arrival ({ms:.2f}ms) -> "
            f"climate_on={healed_geo['digital_key']['climate_on']} temp={healed_geo['digital_key']['cabin_temp_c']}°C"
        )

        # Step 9a: POST /v1/cancel (confirm=false)
        status, _, preview, ms = client.request_json(
            "POST",
            "/v1/cancel",
            {"session_id": sid, "confirm": False},
        )
        assert status == 200, f"cancel preview failed: {status} {preview}"
        assert_strict_trip_state(preview, "lifecycle:cancel(confirm=false)")
        assert ms < 50.0, f"cancel(false) latency {ms:.2f}ms >= 50ms"
        assert preview["status"] == "confirmed"
        assert preview["cancel_fee"] == "0.00 EUR", f"Expected cancel_fee='0.00 EUR', got {preview['cancel_fee']!r}"
        print(f"  [PASS] POST /v1/cancel confirm=false ({ms:.2f}ms) -> cancel_fee={preview['cancel_fee']}")

        # Step 9b: POST /v1/cancel (confirm=true)
        status, _, cancelled, ms = client.request_json(
            "POST",
            "/v1/cancel",
            {"session_id": sid, "confirm": True},
        )
        assert status == 200, f"cancel confirm failed: {status} {cancelled}"
        assert_strict_trip_state(cancelled, "lifecycle:cancel(confirm=true)")
        assert ms < 50.0, f"cancel(true) latency {ms:.2f}ms >= 50ms"
        assert cancelled["status"] == "cancelled"
        assert cancelled["live_view"]["active"] is False
        assert cancelled["live_view"]["progress_percent"] == 0
        assert cancelled["widget_card"]["badge"] == "CANCELLED"
        assert cancelled["widget_card"]["primary_cta"] == "Re-Stage"
        assert cancelled["digital_key"] is None
        assert cancelled["continuation"]["active_screen"] == "vault"
        sid = ""  # already cleanly cancelled

        total_ms = (time.perf_counter() - lifecycle_t0) * 1000.0
        assert total_ms < 500.0, f"Full fast_mock lifecycle took {total_ms:.1f}ms (limit <500ms)"
        print(
            f"  [PASS] POST /v1/cancel confirm=true ({ms:.2f}ms) -> status=cancelled | "
            f"FULL LIFECYCLE TOTAL: {total_ms:.1f}ms (< 500ms)"
        )
    finally:
        if sid:
            _safe_cancel_session(client, sid)


def run_voice_confirm_test(client: TestHTTPClient) -> None:
    print("\n=== 4. Voice-Confirm Flow (fast_mock) ===")
    sid = ""
    try:
        status, _, staged, ms = client.request_json(
            "POST",
            "/v1/sense",
            make_sense_request(device_id="mate-voice", demo_preset="lake_como", fast_mock=True),
        )
        assert status == 200
        assert_strict_trip_state(staged, "voice_confirm:sense")
        assert ms < 50.0
        sid = staged["session_id"]

        status, _, confirmed, ms = client.request_json(
            "POST",
            "/v1/copilot",
            {
                "session_id": sid,
                "message": "Yes, lock it in!",
                "swap_offer_id": "",
                "add_addon_code": "",
                "remove_addon_code": "",
                "protection_id": "",
                "mileage_plan_number": "",
            },
        )
        assert status == 200, f"voice confirm failed: {status} {confirmed}"
        assert_strict_trip_state(confirmed, "voice_confirm:copilot")
        assert ms < 50.0, f"voice confirm latency {ms:.2f}ms >= 50ms"
        assert confirmed["status"] == "confirmed", f"Expected confirmed via voice, got {confirmed['status']}"
        assert confirmed["reservation_id"] != ""
        assert confirmed["digital_key"] is not None
        print(
            f"  [PASS] Voice confirm 'Yes, lock it in!' ({ms:.2f}ms) -> "
            f"status=confirmed res_id={confirmed['reservation_id']}"
        )
    finally:
        if sid:
            _safe_cancel_session(client, sid)


def run_knock_to_share_tests(client: TestHTTPClient) -> None:
    """Regression suite for Knock-to-Share co-driver (add_addon_code='AD') across all states."""
    print("\n=== 4b. Knock-to-Share Co-Driver ('AD') Regression Suite (Staged / Confirmed / Cancelled) ===")

    # 1. Staged trip: add_addon_code="AD" succeeds (200 OK, AD selected)
    st, _, staged_s, _ = client.request_json(
        "POST",
        "/v1/sense",
        make_sense_request(device_id="knock-staged", demo_preset="alpine_ski", fast_mock=True),
    )
    assert st == 200
    assert_strict_trip_state(staged_s, "knock:staged_sense")
    staged_sid = staged_s["session_id"]
    st, _, staged_ad, ms = client.request_json(
        "POST",
        "/v1/copilot",
        {
            "session_id": staged_sid,
            "message": "",
            "swap_offer_id": "",
            "add_addon_code": "AD",
            "remove_addon_code": "",
            "protection_id": "",
            "mileage_plan_number": "",
        },
    )
    assert st == 200, f"Staged Knock-to-Share AD failed: {st} {staged_ad}"
    assert_strict_trip_state(staged_ad, "knock:staged_ad")
    assert ms < 50.0
    ad_opt = _find_addon(staged_ad, "AD")
    assert ad_opt is not None and ad_opt["selected"] is True, f"AD not selected on staged trip: {staged_ad['addons']}"
    assert staged_ad["status"] == "staged"
    print(f"  [PASS] Staged trip add_addon_code='AD' ({ms:.2f}ms) -> 200 OK, AD selected")

    # 2. Confirmed trip: add_addon_code="AD" succeeds, preserves reservation_id, idempotent on 2nd call
    sid = ""
    try:
        st, _, fresh, _ = client.request_json(
            "POST",
            "/v1/sense",
            make_sense_request(device_id="knock-confirmed", demo_preset="alpine_ski", fast_mock=True),
        )
        assert st == 200
        assert_strict_trip_state(fresh, "knock:fresh_sense")
        sid = fresh["session_id"]
        dream_id = (fresh["dream_upgrade"] or {}).get("offer_id") or "FM-UPGRADE"
        prot_id = fresh["protections"][0]["id"] if fresh["protections"] else "999999"
        mp_id = fresh["mileage_plans"][0]["id"] if fresh["mileage_plans"] else "1"

        st, _, confirmed, _ = client.request_json("POST", "/v1/confirm", {"session_id": sid, "sms_opt_in": True})
        assert st == 200
        assert_strict_trip_state(confirmed, "knock:confirm")
        orig_res_id = confirmed["reservation_id"]
        assert orig_res_id != ""

        # First confirmed AD call
        st, _, conf_ad1, ms1 = client.request_json(
            "POST",
            "/v1/copilot",
            {
                "session_id": sid,
                "message": "",
                "swap_offer_id": "",
                "add_addon_code": "AD",
                "remove_addon_code": "",
                "protection_id": "",
                "mileage_plan_number": "",
            },
        )
        assert st == 200, f"Confirmed Knock-to-Share AD failed: {st} {conf_ad1}"
        assert_strict_trip_state(conf_ad1, "knock:confirmed_ad_1")
        assert ms1 < 50.0, f"Confirmed AD took {ms1:.2f}ms >= 50ms"
        ad1 = _find_addon(conf_ad1, "AD")
        assert ad1 is not None and ad1["selected"] is True, f"AD not selected on confirmed trip: {conf_ad1['addons']}"
        assert conf_ad1["status"] == "confirmed"
        assert conf_ad1["reservation_id"] == orig_res_id, (
            f"Confirmed AD changed reservation_id: {orig_res_id!r} -> {conf_ad1['reservation_id']!r}"
        )
        assert conf_ad1["mcp_steps_completed"] == 10
        assert conf_ad1["digital_key"] is not None

        # Second confirmed AD call (lowercase "ad" -> case-insensitive + idempotent, no double-charge)
        st, _, conf_ad2, ms2 = client.request_json(
            "POST",
            "/v1/copilot",
            {
                "session_id": sid,
                "message": "",
                "swap_offer_id": "",
                "add_addon_code": "ad",
                "remove_addon_code": "",
                "protection_id": "",
                "mileage_plan_number": "",
            },
        )
        assert st == 200, f"Confirmed Knock-to-Share AD (2nd call) failed: {st} {conf_ad2}"
        assert_strict_trip_state(conf_ad2, "knock:confirmed_ad_2")
        assert ms2 < 50.0
        ad2 = _find_addon(conf_ad2, "AD")
        assert ad2 is not None and ad2["selected"] is True
        assert conf_ad2["status"] == "confirmed"
        assert conf_ad2["reservation_id"] == orig_res_id
        assert conf_ad2["total_price"] == conf_ad1["total_price"], (
            f"Confirmed AD not idempotent (price drifted {conf_ad1['total_price']} -> {conf_ad2['total_price']})"
        )
        print(
            f"  [PASS] Confirmed trip add_addon_code='AD' ({ms1:.2f}ms) + idempotent 'ad' ({ms2:.2f}ms) "
            f"-> res_id={orig_res_id} unchanged, total={conf_ad2['total_price']}"
        )

        # 3. Other structured mutations on confirmed trip MUST still return 409 Conflict
        forbidden_confirmed_payloads: List[Tuple[str, Dict[str, Any]]] = [
            (
                "swap_offer_id on confirmed",
                {"session_id": sid, "swap_offer_id": dream_id},
            ),
            (
                "protection_id on confirmed",
                {"session_id": sid, "protection_id": prot_id},
            ),
            (
                "mileage_plan_number on confirmed",
                {"session_id": sid, "mileage_plan_number": mp_id},
            ),
            (
                "remove_addon_code='AD' on confirmed",
                {"session_id": sid, "remove_addon_code": "AD"},
            ),
            (
                "add_addon_code='SR' on confirmed",
                {"session_id": sid, "add_addon_code": "SR"},
            ),
            (
                "add_addon_code='AD' + swap_offer_id on confirmed",
                {"session_id": sid, "add_addon_code": "AD", "swap_offer_id": dream_id},
            ),
            (
                "add_addon_code='AD' + protection_id on confirmed",
                {"session_id": sid, "add_addon_code": "AD", "protection_id": prot_id},
            ),
            (
                "add_addon_code='AD' + remove_addon_code='SR' on confirmed",
                {"session_id": sid, "add_addon_code": "AD", "remove_addon_code": "SR"},
            ),
        ]
        for label, payload in forbidden_confirmed_payloads:
            st_f, _, err_f, _ = client.request_json("POST", "/v1/copilot", payload)
            assert_strict_error(st_f, err_f, 409, f"knock:{label}")

        # Verify trip state remained intact after all rejected 409 attempts
        st_chk, _, after_409s, _ = client.request_json("GET", f"/v1/trip/{sid}")
        assert st_chk == 200
        assert_strict_trip_state(after_409s, "knock:confirmed_intact_after_409")
        assert after_409s["status"] == "confirmed"
        assert after_409s["reservation_id"] == orig_res_id
        ad_chk = _find_addon(after_409s, "AD")
        assert ad_chk is not None and ad_chk["selected"] is True
        print(
            f"  [PASS] {len(forbidden_confirmed_payloads)} non-AD / mixed structured mutations on confirmed trip -> strict 409"
        )

        # 4. Cancel session -> ALL mutations INCLUDING add_addon_code="AD" MUST return 409 Conflict
        st_c, _, canc, _ = client.request_json("POST", "/v1/cancel", {"session_id": sid, "confirm": True})
        assert st_c == 200
        assert_strict_trip_state(canc, "knock:cancel")
        assert canc["status"] == "cancelled"

        for label, payload in (
            ("add_addon_code='AD' on cancelled", {"session_id": sid, "add_addon_code": "AD"}),
            ("swap_offer_id on cancelled", {"session_id": sid, "swap_offer_id": dream_id}),
            ("protection_id on cancelled", {"session_id": sid, "protection_id": prot_id}),
            ("mileage_plan_number on cancelled", {"session_id": sid, "mileage_plan_number": mp_id}),
            ("remove_addon_code='AD' on cancelled", {"session_id": sid, "remove_addon_code": "AD"}),
        ):
            st_x, _, err_x, _ = client.request_json("POST", "/v1/copilot", payload)
            assert_strict_error(st_x, err_x, 409, f"knock:{label}")
        print("  [PASS] All mutations including add_addon_code='AD' on cancelled trip -> strict 409")
        sid = ""
    finally:
        if sid:
            _safe_cancel_session(client, sid)


def run_heal_regression_tests(client: TestHTTPClient) -> None:
    """Tests all 4 /v1/heal triggers on BOTH staged & confirmed trips, repeated calls, and error states."""
    print("\n=== 4c. POST /v1/heal Regression Suite (Staged + Confirmed + Repeated Calls) ===")

    # 1. All 4 triggers on a STAGED trip
    st, _, staged, _ = client.request_json(
        "POST",
        "/v1/sense",
        make_sense_request(device_id="heal-staged", demo_preset="alpine_ski", fast_mock=True),
    )
    assert st == 200
    assert_strict_trip_state(staged, "heal_reg:staged_init")
    staged_sid = staged["session_id"]

    prev_pickup = staged["pickup_at"]
    prev_return = staged["return_at"]
    for trig, detail, expect_shift in (
        ("flight_delay", "LH123 delayed +120m", "pickup"),
        ("traffic_jam", "A8 traffic jam +45m", "return"),
        ("weather_alert", "Arlberg snowstorm alert", "pickup"),
        ("geofence_arrival", "Entered MUC T2 geofence", "none"),
    ):
        st, _, healed, ms = client.request_json(
            "POST",
            "/v1/heal",
            {"session_id": staged_sid, "trigger": trig, "detail": detail},
        )
        assert st == 200, f"Staged heal({trig}) failed: {st} {healed}"
        assert_strict_trip_state(healed, f"heal_reg:staged:{trig}")
        assert ms < 50.0, f"Staged heal({trig}) took {ms:.2f}ms >= 50ms"
        assert healed["status"] == "staged", f"Expected staged after heal({trig}), got {healed['status']}"
        assert healed["reservation_id"] == ""
        assert healed["mcp_steps_completed"] == 9
        assert healed["digital_key"] is None
        assert healed["widget_card"]["badge"] == "SELF-HEALED"
        assert healed["live_view"]["alert_banner"] != ""
        assert healed["last_heal_summary"] != ""
        if expect_shift == "pickup":
            assert healed["pickup_at"] != prev_pickup, f"Expected pickup_at shift on staged {trig}"
        elif expect_shift == "return":
            assert healed["return_at"] != prev_return, f"Expected return_at shift on staged {trig}"
        else:
            assert healed["pickup_at"] == prev_pickup and healed["return_at"] == prev_return
        assert healed["pickup_at"] < healed["return_at"], (
            f"Corrupt window after staged {trig}: {healed['pickup_at']} >= {healed['return_at']}"
        )
        prev_pickup = healed["pickup_at"]
        prev_return = healed["return_at"]

    # Repeated flight_delay on staged session
    for i in range(2):
        st, _, rep_s, ms = client.request_json(
            "POST",
            "/v1/heal",
            {"session_id": staged_sid, "trigger": "flight_delay", "detail": f"Second delay #{i+1}"},
        )
        assert st == 200
        assert_strict_trip_state(rep_s, f"heal_reg:staged:repeat_{i+1}")
        assert ms < 50.0
        assert rep_s["status"] == "staged"
        assert rep_s["pickup_at"] < rep_s["return_at"]
    print("  [PASS] All 4 /v1/heal triggers + repeated calls on STAGED trip -> valid TripState")

    # 2. All 4 triggers + repeated calls on a CONFIRMED trip
    conf_sid = ""
    try:
        st, _, s_trip, _ = client.request_json(
            "POST",
            "/v1/sense",
            make_sense_request(device_id="heal-confirmed", demo_preset="lake_como", fast_mock=True),
        )
        assert st == 200
        assert_strict_trip_state(s_trip, "heal_reg:conf_sense")
        conf_sid = s_trip["session_id"]

        st, _, c_trip, _ = client.request_json("POST", "/v1/confirm", {"session_id": conf_sid, "sms_opt_in": True})
        assert st == 200
        assert_strict_trip_state(c_trip, "heal_reg:conf_confirm")

        prev_res = c_trip["reservation_id"]
        prev_pickup = c_trip["pickup_at"]
        prev_return = c_trip["return_at"]

        for trig, detail, expect_new_res in (
            ("flight_delay", "Flight LH246 delayed +120m", True),
            ("traffic_jam", "Brenner Pass jam +45m", True),
            ("weather_alert", "Alpine rainstorm warning", True),
            ("geofence_arrival", "Arrived at Munich Hbf", False),
        ):
            st, _, healed, ms = client.request_json(
                "POST",
                "/v1/heal",
                {"session_id": conf_sid, "trigger": trig, "detail": detail},
            )
            assert st == 200, f"Confirmed heal({trig}) failed: {st} {healed}"
            assert_strict_trip_state(healed, f"heal_reg:confirmed:{trig}")
            assert ms < 50.0, f"Confirmed heal({trig}) took {ms:.2f}ms >= 50ms"
            assert healed["status"] == "confirmed"
            assert healed["mcp_steps_completed"] == 10
            assert healed["digital_key"] is not None
            assert healed["widget_card"]["badge"] == "SELF-HEALED"
            assert healed["live_view"]["alert_banner"] != ""
            assert healed["last_heal_summary"] != ""
            if expect_new_res:
                assert healed["reservation_id"] != "" and healed["reservation_id"] != prev_res
            else:
                assert healed["reservation_id"] == prev_res
                assert healed["digital_key"]["climate_on"] is True
            assert healed["pickup_at"] < healed["return_at"]
            prev_res = healed["reservation_id"]
            prev_pickup = healed["pickup_at"]
            prev_return = healed["return_at"]

        # Repeated calls on the same confirmed session (3x flight_delay + 2x geofence_arrival)
        seen_res_ids = {prev_res}
        for i in range(3):
            st, _, rep_c, ms = client.request_json(
                "POST",
                "/v1/heal",
                {"session_id": conf_sid, "trigger": "flight_delay", "detail": f"Rolling delay #{i+1}"},
            )
            assert st == 200
            assert_strict_trip_state(rep_c, f"heal_reg:confirmed:repeat_delay_{i+1}")
            assert ms < 50.0
            assert rep_c["status"] == "confirmed"
            assert rep_c["reservation_id"] not in seen_res_ids
            assert rep_c["pickup_at"] < rep_c["return_at"]
            seen_res_ids.add(rep_c["reservation_id"])
            prev_res = rep_c["reservation_id"]

        for i in range(2):
            st, _, rep_g, ms = client.request_json(
                "POST",
                "/v1/heal",
                {"session_id": conf_sid, "trigger": "geofence_arrival", "detail": f"Beacon ping #{i+1}"},
            )
            assert st == 200
            assert_strict_trip_state(rep_g, f"heal_reg:confirmed:repeat_geo_{i+1}")
            assert ms < 50.0
            assert rep_g["reservation_id"] == prev_res
            assert rep_g["digital_key"] is not None and rep_g["digital_key"]["climate_on"] is True
        print("  [PASS] All 4 /v1/heal triggers + repeated calls on CONFIRMED trip -> stable & valid")

        # 3. Invalid triggers -> 400; unknown session -> 404; cancelled trip -> 409
        for bad_trig in ("", "earthquake", "FLIGHT_DELAY"):
            st_b, _, err_b, _ = client.request_json(
                "POST",
                "/v1/heal",
                {"session_id": conf_sid, "trigger": bad_trig, "detail": "bad"},
            )
            assert_strict_error(st_b, err_b, 400, f"heal_reg:invalid_trigger({bad_trig!r})")

        st_u, _, err_u, _ = client.request_json(
            "POST",
            "/v1/heal",
            {"session_id": "nonexistent-heal-id", "trigger": "flight_delay", "detail": ""},
        )
        assert_strict_error(st_u, err_u, 404, "heal_reg:unknown_session")

        # Cancel then verify all heal triggers return 409 Conflict
        st_canc, _, canc_trip, _ = client.request_json(
            "POST",
            "/v1/cancel",
            {"session_id": conf_sid, "confirm": True},
        )
        assert st_canc == 200
        assert_strict_trip_state(canc_trip, "heal_reg:cancel")
        for trig in ("flight_delay", "traffic_jam", "weather_alert", "geofence_arrival"):
            st_409, _, err_409, _ = client.request_json(
                "POST",
                "/v1/heal",
                {"session_id": conf_sid, "trigger": trig, "detail": "post-cancel"},
            )
            assert_strict_error(st_409, err_409, 409, f"heal_reg:cancelled:{trig}")
        conf_sid = ""
        print("  [PASS] Invalid /v1/heal triggers -> 400, unknown -> 404, cancelled (all 4 triggers) -> 409")
    finally:
        if conf_sid:
            _safe_cancel_session(client, conf_sid)


def run_negative_and_edge_cases(client: TestHTTPClient) -> None:
    print("\n=== 5. Negative, CORS, Legacy-404 & State-Conflict Edge Cases ===")

    # 1. CORS preflight OPTIONS /v1/sense -> 204 + Access-Control-Allow-Origin: *
    status, headers, body_bytes, ms = client.request_raw("OPTIONS", "/v1/sense")
    assert status == 204, f"OPTIONS /v1/sense expected 204, got {status}"
    assert headers.get("access-control-allow-origin") == "*", f"Expected CORS *, got {headers}"
    assert body_bytes == b"", f"Expected empty body on 204, got {body_bytes!r}"
    print(f"  [PASS] OPTIONS /v1/sense -> 204 (CORS={headers.get('access-control-allow-origin')}, {ms:.2f}ms)")

    # 2. Legacy web routes must return 404 with {"error": "..."}
    for legacy_path in ("/api/health", "/"):
        status, _, data, _ = client.request_json("GET", legacy_path)
        assert_strict_error(status, data, 404, f"GET {legacy_path}")
        print(f"  [PASS] GET {legacy_path} -> 404 {data}")

    # 3. Unknown session on GET /v1/trip/nonexistent-id -> 404
    status, _, data, _ = client.request_json("GET", "/v1/trip/nonexistent-id")
    assert_strict_error(status, data, 404, "GET /v1/trip/nonexistent-id")
    print("  [PASS] GET /v1/trip/nonexistent-id -> 404")

    # 4. POST /v1/sense with invalid JSON -> 400
    status, _, body_bytes, _ = client.request_raw(
        "POST",
        "/v1/sense",
        raw_body=b"{not-valid-json",
        headers={"Content-Type": "application/json"},
    )
    bad_json_data = json.loads(body_bytes.decode("utf-8"))
    assert_strict_error(status, bad_json_data, 400, "POST /v1/sense invalid JSON")
    print("  [PASS] POST /v1/sense invalid JSON -> 400")

    # 5. POST /v1/sense with invalid demo_preset: "bogus" -> 400
    status, _, data, _ = client.request_json(
        "POST",
        "/v1/sense",
        make_sense_request(demo_preset="bogus", fast_mock=True),
    )
    assert_strict_error(status, data, 400, "POST /v1/sense demo_preset=bogus")
    print("  [PASS] POST /v1/sense demo_preset='bogus' -> 400")

    # 6. POST /v1/sense with fast_mock: "yes" (non-bool) -> 400
    bad_fm_req = make_sense_request(demo_preset="alpine_ski", fast_mock=True)
    bad_fm_req["fast_mock"] = "yes"  # type: ignore[assignment]
    status, _, data, _ = client.request_json("POST", "/v1/sense", bad_fm_req)
    assert_strict_error(status, data, 400, "POST /v1/sense fast_mock='yes'")
    print("  [PASS] POST /v1/sense fast_mock='yes' -> 400")

    # Stage a session for remaining copilot / heal / conflict tests
    status, _, staged, _ = client.request_json(
        "POST",
        "/v1/sense",
        make_sense_request(device_id="neg-tester", demo_preset="alpine_ski", fast_mock=True),
    )
    assert status == 200
    assert_strict_trip_state(staged, "neg:stage")
    sid = staged["session_id"]

    try:
        # 7. POST /v1/copilot with empty message & empty actions -> 400
        status, _, data, _ = client.request_json(
            "POST",
            "/v1/copilot",
            {
                "session_id": sid,
                "message": "",
                "swap_offer_id": "",
                "add_addon_code": "",
                "remove_addon_code": "",
                "protection_id": "",
                "mileage_plan_number": "",
            },
        )
        assert_strict_error(status, data, 400, "POST /v1/copilot empty")
        print("  [PASS] POST /v1/copilot empty message & actions -> 400")

        # 8. POST /v1/copilot with missing session_id -> 400
        status, _, data, _ = client.request_json(
            "POST",
            "/v1/copilot",
            {"message": "Hello"},
        )
        assert_strict_error(status, data, 400, "POST /v1/copilot missing session_id")
        print("  [PASS] POST /v1/copilot missing session_id -> 400")

        # 9. POST /v1/copilot with unknown session_id -> 404
        status, _, data, _ = client.request_json(
            "POST",
            "/v1/copilot",
            {"session_id": "unknown-session-999", "message": "What car?"},
        )
        assert_strict_error(status, data, 404, "POST /v1/copilot unknown session_id")
        print("  [PASS] POST /v1/copilot unknown session_id -> 404")

        # 10. POST /v1/heal with invalid trigger "alien_invasion" -> 400
        status, _, data, _ = client.request_json(
            "POST",
            "/v1/heal",
            {"session_id": sid, "trigger": "alien_invasion", "detail": "UFO over MUC"},
        )
        assert_strict_error(status, data, 400, "POST /v1/heal alien_invasion")
        print("  [PASS] POST /v1/heal trigger='alien_invasion' -> 400")

        # 11. POST /v1/cancel on a staged (unconfirmed) session -> 409
        status, _, data, _ = client.request_json(
            "POST",
            "/v1/cancel",
            {"session_id": sid, "confirm": False},
        )
        assert_strict_error(status, data, 409, "POST /v1/cancel on staged session")
        print("  [PASS] POST /v1/cancel on staged session -> 409")

        # Confirm the session to test confirmed-state conflicts
        status, _, conf, _ = client.request_json(
            "POST",
            "/v1/confirm",
            {"session_id": sid, "sms_opt_in": True},
        )
        assert status == 200
        assert_strict_trip_state(conf, "neg:confirm")

        # 12. POST /v1/copilot (add_addon_code="SR") on confirmed session -> 409
        status, _, data, _ = client.request_json(
            "POST",
            "/v1/copilot",
            {
                "session_id": sid,
                "message": "",
                "swap_offer_id": "",
                "add_addon_code": "SR",
                "remove_addon_code": "",
                "protection_id": "",
                "mileage_plan_number": "",
            },
        )
        assert_strict_error(status, data, 409, "POST /v1/copilot add_addon_code='SR' on confirmed")
        print("  [PASS] POST /v1/copilot add_addon_code='SR' on confirmed session -> 409")

        # Cancel the session to test cancelled-state conflicts
        status, _, canc, _ = client.request_json(
            "POST",
            "/v1/cancel",
            {"session_id": sid, "confirm": True},
        )
        assert status == 200
        assert_strict_trip_state(canc, "neg:cancel")

        # 13. POST /v1/confirm on cancelled session -> 409
        status, _, data, _ = client.request_json(
            "POST",
            "/v1/confirm",
            {"session_id": sid, "sms_opt_in": True},
        )
        assert_strict_error(status, data, 409, "POST /v1/confirm on cancelled")
        print("  [PASS] POST /v1/confirm on cancelled session -> 409")

        # 14. POST /v1/copilot on cancelled session -> 409
        status, _, data, _ = client.request_json(
            "POST",
            "/v1/copilot",
            {"session_id": sid, "message": "What is my status?"},
        )
        assert_strict_error(status, data, 409, "POST /v1/copilot on cancelled")
        print("  [PASS] POST /v1/copilot on cancelled session -> 409")

        # 15. POST /v1/cancel on already cancelled session -> 409
        status, _, data, _ = client.request_json(
            "POST",
            "/v1/cancel",
            {"session_id": sid, "confirm": True},
        )
        assert_strict_error(status, data, 409, "POST /v1/cancel on cancelled")
        print("  [PASS] POST /v1/cancel on already cancelled session -> 409")

        # 16. POST /v1/heal on cancelled session -> 409
        status, _, data, _ = client.request_json(
            "POST",
            "/v1/heal",
            {"session_id": sid, "trigger": "flight_delay", "detail": "Delayed +2h"},
        )
        assert_strict_error(status, data, 409, "POST /v1/heal on cancelled")
        print("  [PASS] POST /v1/heal on cancelled session -> 409")
        sid = ""
    finally:
        if sid:
            _safe_cancel_session(client, sid)


def run_http_hardening_tests(client: TestHTTPClient) -> None:
    """Tests HTTP server hardening: malformed/non-object JSON, 413 oversized Content-Length,
    negative/invalid Content-Length, unknown routes, and trailing slash normalization."""
    print("\n=== 5b. HTTP Server Hardening (JSON, 413 Content-Length, Unknown Routes, Trailing Slashes) ===")

    # 1. Malformed JSON & non-object JSON payloads -> strict 400
    for path in ("/v1/sense", "/v1/copilot", "/v1/cars/search"):
        for label, raw_bytes in (
            ("malformed JSON", b'{"broken": '),
            ("JSON array []", b"[]"),
            ("JSON string", b'"hello"'),
            ("JSON number", b"12345"),
            ("JSON bool", b"true"),
        ):
            st, _, raw_resp, _ = client.request_raw(
                "POST",
                path,
                raw_body=raw_bytes,
                headers={"Content-Type": "application/json"},
            )
            parsed = json.loads(raw_resp.decode("utf-8"))
            assert_strict_error(st, parsed, 400, f"POST {path} {label}")
    print("  [PASS] Malformed & non-object JSON bodies ([], str, int, bool) -> strict 400")

    # 2. Missing required fields & whitespace-only session_id -> strict 400
    for path in ("/v1/copilot", "/v1/confirm", "/v1/heal", "/v1/cancel"):
        st, _, err, _ = client.request_json("POST", path, {})
        assert_strict_error(st, err, 400, f"POST {path} empty object {{}}")
        st_ws, _, err_ws, _ = client.request_json("POST", path, {"session_id": "   "})
        assert_strict_error(st_ws, err_ws, 400, f"POST {path} whitespace session_id")
    print("  [PASS] Missing required fields & whitespace-only session_id -> strict 400")

    # 3. Oversized Content-Length (> 5 MiB) -> 413 Request Entity Too Large with {"error": ...}
    for label, cl_val in (
        ("5 MiB + 1 byte", str(_MAX_CONTENT_LENGTH_BYTES + 1)),
        ("10 MiB", str(10 * 1024 * 1024)),
    ):
        st_413, hdrs_413, body_413 = client.raw_socket_request(
            "POST",
            "/v1/sense",
            headers={
                "Content-Type": "application/json",
                "Content-Length": cl_val,
            },
            body=b'{"fast_mock":true}',
        )
        parsed_413 = json.loads(body_413.decode("utf-8")) if body_413.strip() else {}
        assert_strict_error(st_413, parsed_413, 413, f"POST /v1/sense oversized Content-Length ({label})")
        assert hdrs_413.get("access-control-allow-origin") == "*", "Missing CORS header on 413 response"
        assert hdrs_413.get("cache-control") == "no-store", "Missing Cache-Control: no-store on 413 response"
    print("  [PASS] Oversized Content-Length (> 5 MiB) -> strict 413 Request Entity Too Large")

    # 4. Negative / non-integer Content-Length -> 400 Bad Request with {"error": ...}
    for label, cl_val in (
        ("negative Content-Length -1", "-1"),
        ("negative Content-Length -500", "-500"),
        ("non-integer Content-Length", "not-a-number"),
    ):
        st_cl, _, body_cl = client.raw_socket_request(
            "POST",
            "/v1/copilot",
            headers={
                "Content-Type": "application/json",
                "Content-Length": cl_val,
            },
            body=b"",
        )
        parsed_cl = json.loads(body_cl.decode("utf-8")) if body_cl.strip() else {}
        assert_strict_error(st_cl, parsed_cl, 400, f"POST /v1/copilot {label}")
    print("  [PASS] Negative & non-integer Content-Length headers -> strict 400")

    # 5. Unknown routes & path-traversal safety -> strict 404
    for method, path, payload in (
        ("GET", "/v1/nope", None),
        ("POST", "/v1/nope", {}),
        ("GET", "/v1/", None),
        ("GET", "/v1/trip/", None),
        ("GET", "/v1/trip/abc%2Fdef", None),
        ("GET", "/unknown/path", None),
        ("POST", "/api/sense", {}),
    ):
        st_404, _, err_404, _ = client.request_json(method, path, payload)
        assert_strict_error(st_404, err_404, 404, f"{method} {path}")
    print("  [PASS] Unknown GET/POST routes (/v1/nope, /v1/, encoded slash, etc.) -> strict 404")

    # 6. Trailing slash normalization on /v1/* routes
    st_h, _, health_ts, _ = client.request_json("GET", "/v1/health/")
    assert st_h == 200, f"GET /v1/health/ expected 200, got {st_h} {health_ts}"
    assert_strict_health(health_ts, "GET /v1/health/")

    st_c, _, cars_ts, _ = client.request_json("GET", "/v1/cars/?fast_mock=true")
    assert st_c == 200, f"GET /v1/cars/ expected 200, got {st_c} {cars_ts}"
    assert_strict_car_search(cars_ts, "GET /v1/cars/")

    st_cs, _, cars_post_ts, _ = client.request_json("POST", "/v1/cars/search/", {"fast_mock": True})
    assert st_cs == 200, f"POST /v1/cars/search/ expected 200, got {st_cs} {cars_post_ts}"
    assert_strict_car_search(cars_post_ts, "POST /v1/cars/search/")

    st_s, _, sense_ts, _ = client.request_json(
        "POST",
        "/v1/sense/",
        make_sense_request(device_id="slash-emu", demo_preset="alpine_ski", fast_mock=True),
    )
    assert st_s == 200, f"POST /v1/sense/ expected 200, got {st_s} {sense_ts}"
    assert_strict_trip_state(sense_ts, "POST /v1/sense/")

    ts_sid = sense_ts["session_id"]
    st_t, _, trip_ts, _ = client.request_json("GET", f"/v1/trip/{ts_sid}/")
    assert st_t == 200, f"GET /v1/trip/{ts_sid}/ expected 200, got {st_t} {trip_ts}"
    assert_strict_trip_state(trip_ts, "GET /v1/trip/{sid}/")
    assert trip_ts["session_id"] == ts_sid
    print("  [PASS] Trailing slash normalization (/v1/health/, /v1/cars/, /v1/cars/search/, /v1/sense/, /v1/trip/{id}/)")


def run_concurrent_4_device_test(base_url: str) -> None:
    print("\n=== 6. Concurrent Multi-Device & Car-Search Load Test (Zero Bleed / Race Safety) ===")

    custom_st_anton_req, _, _ = make_native_st_anton_request(device_id="deveco-emu", fast_mock=True)
    device_specs: List[Tuple[str, Dict[str, Any], str]] = [
        ("mate-60", make_sense_request(device_id="mate-60", demo_preset="alpine_ski", fast_mock=True), "st. anton"),
        ("mate-x5", make_sense_request(device_id="mate-x5", demo_preset="lake_como", fast_mock=True), "como"),
        ("pura-70", make_sense_request(device_id="pura-70", demo_preset="ikea_move", fast_mock=True), "ikea"),
        ("deveco-emu", custom_st_anton_req, "st. anton"),
    ]
    search_workers = 2
    total_workers = len(device_specs) + search_workers
    barrier = threading.Barrier(total_workers)

    def _run_device_flow(spec: Tuple[str, Dict[str, Any], str]) -> Dict[str, str]:
        dev_id, sense_payload, expected_dest_substr = spec
        client = TestHTTPClient(base_url)
        sid = ""
        try:
            # Synchronize all devices + search workers to hammer the server simultaneously
            barrier.wait(timeout=10.0)

            # 1. sense
            st, _, s_trip, _ = client.request_json("POST", "/v1/sense", sense_payload)
            assert st == 200, f"[{dev_id}] sense failed: {st} {s_trip}"
            assert_strict_trip_state(s_trip, f"{dev_id}:sense")
            sid = s_trip["session_id"]
            assert expected_dest_substr in s_trip["world"]["destination_name"].lower(), (
                f"[{dev_id}] Cross-session bleed on sense! expected {expected_dest_substr!r} in {s_trip['world']['destination_name']!r}"
            )
            car_title = s_trip["vehicle"]["title"]
            dest_name = s_trip["world"]["destination_name"]

            # 2. copilot (add AD)
            st, _, c_trip, _ = client.request_json(
                "POST",
                "/v1/copilot",
                {
                    "session_id": sid,
                    "message": "",
                    "swap_offer_id": "",
                    "add_addon_code": "AD",
                    "remove_addon_code": "",
                    "protection_id": "",
                    "mileage_plan_number": "",
                },
            )
            assert st == 200, f"[{dev_id}] copilot(AD) failed: {st} {c_trip}"
            assert_strict_trip_state(c_trip, f"{dev_id}:copilot(AD)")
            assert c_trip["session_id"] == sid
            assert c_trip["vehicle"]["title"] == car_title
            ad = _find_addon(c_trip, "AD")
            assert ad is not None and ad["selected"] is True

            # 3. confirm
            st, _, conf_trip, _ = client.request_json("POST", "/v1/confirm", {"session_id": sid, "sms_opt_in": True})
            assert st == 200, f"[{dev_id}] confirm failed: {st} {conf_trip}"
            assert_strict_trip_state(conf_trip, f"{dev_id}:confirm")
            assert conf_trip["session_id"] == sid
            assert conf_trip["status"] == "confirmed"
            assert conf_trip["vehicle"]["title"] == car_title
            res_id_initial = conf_trip["reservation_id"]
            assert res_id_initial != ""

            # 4. get trip
            st, _, got_trip, _ = client.request_json("GET", f"/v1/trip/{sid}")
            assert st == 200, f"[{dev_id}] get_trip failed: {st} {got_trip}"
            assert_strict_trip_state(got_trip, f"{dev_id}:get_trip")
            assert got_trip["session_id"] == sid
            assert got_trip["reservation_id"] == res_id_initial
            assert got_trip["world"]["destination_name"] == dest_name

            # 5. heal
            st, _, heal_trip, _ = client.request_json(
                "POST",
                "/v1/heal",
                {"session_id": sid, "trigger": "flight_delay", "detail": f"{dev_id} delayed +2h"},
            )
            assert st == 200, f"[{dev_id}] heal failed: {st} {heal_trip}"
            assert_strict_trip_state(heal_trip, f"{dev_id}:heal")
            assert heal_trip["session_id"] == sid
            assert heal_trip["widget_card"]["badge"] == "SELF-HEALED"
            res_id_healed = heal_trip["reservation_id"]
            assert res_id_healed != "" and res_id_healed != res_id_initial

            # 6. cancel(false)
            st, _, prev_trip, _ = client.request_json("POST", "/v1/cancel", {"session_id": sid, "confirm": False})
            assert st == 200, f"[{dev_id}] cancel(false) failed: {st} {prev_trip}"
            assert_strict_trip_state(prev_trip, f"{dev_id}:cancel(false)")
            assert prev_trip["session_id"] == sid
            assert prev_trip["status"] == "confirmed"
            assert prev_trip["cancel_fee"] != ""

            # 7. cancel(true)
            st, _, canc_trip, _ = client.request_json("POST", "/v1/cancel", {"session_id": sid, "confirm": True})
            assert st == 200, f"[{dev_id}] cancel(true) failed: {st} {canc_trip}"
            assert_strict_trip_state(canc_trip, f"{dev_id}:cancel(true)")
            assert canc_trip["session_id"] == sid
            assert canc_trip["status"] == "cancelled"
            assert canc_trip["live_view"]["active"] is False
            sid = ""

            return {
                "device_id": dev_id,
                "session_id": canc_trip["session_id"],
                "reservation_id_initial": res_id_initial,
                "reservation_id_healed": res_id_healed,
                "car_title": car_title,
                "destination": dest_name,
            }
        finally:
            if sid:
                _safe_cancel_session(client, sid)

    def _run_concurrent_car_search(worker_idx: int) -> int:
        client = TestHTTPClient(base_url)
        barrier.wait(timeout=10.0)
        count = 0
        for page in (1, 2):
            st, _, res, _ = client.request_json(
                "POST",
                "/v1/cars/search",
                {"pickup_location": "Munich Airport", "page": page, "sort": "price_asc", "fast_mock": True},
            )
            assert st == 200, f"[search-{worker_idx}] POST /v1/cars/search failed: {st} {res}"
            assert_strict_car_search(res, f"concurrent:search-{worker_idx}:p{page}")
            count += len(res["offers"])
        st_g, _, res_g, _ = client.request_json("GET", "/v1/cars?electric_only=true&fast_mock=true")
        assert st_g == 200
        assert_strict_car_search(res_g, f"concurrent:get_cars-{worker_idx}")
        assert all(o["is_electric"] for o in res_g["offers"])
        return count

    t0 = time.perf_counter()
    with concurrent.futures.ThreadPoolExecutor(max_workers=total_workers) as pool:
        dev_futures = [pool.submit(_run_device_flow, spec) for spec in device_specs]
        search_futures = [pool.submit(_run_concurrent_car_search, i) for i in range(search_workers)]
        results = [f.result() for f in dev_futures]
        search_counts = [f.result() for f in search_futures]
    elapsed_ms = (time.perf_counter() - t0) * 1000.0

    session_ids = {r["session_id"] for r in results}
    res_ids_initial = {r["reservation_id_initial"] for r in results}
    res_ids_healed = {r["reservation_id_healed"] for r in results}
    assert len(session_ids) == 4, f"Expected 4 distinct session_ids, got {session_ids}"
    assert len(res_ids_initial) == 4, f"Expected 4 distinct initial reservation_ids, got {res_ids_initial}"
    assert len(res_ids_healed) == 4, f"Expected 4 distinct healed reservation_ids, got {res_ids_healed}"
    assert res_ids_initial.isdisjoint(res_ids_healed), "Collision between initial and healed reservation_ids"
    assert all(c == 15 for c in search_counts), f"Unexpected concurrent car search totals: {search_counts}"

    for r in results:
        print(
            f"  [PASS] {r['device_id']:10s} -> sid={r['session_id']} "
            f"res={r['reservation_id_initial']}->{r['reservation_id_healed']} "
            f"car={r['car_title']} | dest={r['destination']}"
        )
    print(
        f"  [PASS] {total_workers}-thread concurrent load (4 device lifecycles + {search_workers} car-search workers) "
        f"completed in {elapsed_ms:.1f}ms (0 bleed, 0 errors)"
    )

    active = sessions.list_active_reservations()
    assert len(active) == 0, f"Expected 0 active reservations after fast-mock suite, found: {active}"


def run_car_search_fast_mock_tests(client: TestHTTPClient) -> None:
    print("\n=== 6b. Direct REST Car Search (POST /v1/cars/search & GET /v1/cars, fast_mock) ===")

    p_date = (date.today() + timedelta(days=5)).isoformat()
    r_date = (date.today() + timedelta(days=8)).isoformat()

    # 1. Broad search with pagination (15 mock cars -> page 1 of 2, 8 items, has_more=True)
    status, headers, page1, ms = client.request_json(
        "POST",
        "/v1/cars/search",
        {
            "pickup_location": "Munich Airport",
            "return_location": "",
            "pickup_date": p_date,
            "return_date": r_date,
            "pickup_time": "10:00",
            "return_time": "18:00",
            "vehicle_type": 1,
            "transmission": "",
            "electric_only": False,
            "has_navigation": False,
            "min_passengers": 0,
            "min_bags": 0,
            "car_group_types": [],
            "max_price": 0,
            "sort": "price_asc",
            "driver_age": 29,
            "language": "en",
            "page": 1,
            "offer_matrix_id": "",
            "fast_mock": True,
        },
    )
    assert status == 200, f"POST /v1/cars/search failed: {status} {page1}"
    assert_strict_car_search(page1, "POST /v1/cars/search page1")
    assert headers.get("access-control-allow-origin") == "*"
    assert page1["mode"] == "fast_mock"
    assert page1["total_offers"] == 15
    assert len(page1["offers"]) == 8
    assert page1["page"] == 1 and page1["total_pages"] == 2 and page1["has_more"] is True
    assert page1["offer_matrix_id"] != ""
    prices = [o["base_price"] for o in page1["offers"]]
    assert prices == sorted(prices), f"Expected ascending prices, got {prices}"
    assert ms < 50.0, f"fast_mock car search took {ms:.2f}ms >= 50ms"
    print(f"  [PASS] POST /v1/cars/search page 1 ({ms:.2f}ms) -> {len(page1['offers'])}/{page1['total_offers']} offers")

    # 2. Page 2 using offer_matrix_id (disjoint offers from page 1)
    status, _, page2, ms = client.request_json(
        "POST",
        "/v1/cars/search",
        {
            "pickup_location": "Munich Airport",
            "pickup_date": p_date,
            "return_date": r_date,
            "page": 2,
            "offer_matrix_id": page1["offer_matrix_id"],
            "fast_mock": True,
        },
    )
    assert status == 200
    assert_strict_car_search(page2, "POST /v1/cars/search page2")
    assert len(page2["offers"]) == 7 and page2["page"] == 2 and page2["total_pages"] == 2 and page2["has_more"] is False
    assert page2["offer_matrix_id"] == page1["offer_matrix_id"]
    p1_ids = {o["offer_id"] for o in page1["offers"]}
    p2_ids = {o["offer_id"] for o in page2["offers"]}
    assert p1_ids.isdisjoint(p2_ids), "Page 1 and Page 2 returned overlapping offer_ids"
    print(f"  [PASS] POST /v1/cars/search page 2 ({ms:.2f}ms) -> {len(page2['offers'])} disjoint remaining offers")

    # 2b. page=0 defaults to page 1; out-of-range page returns 200 with offers=[] & has_more=False
    status, _, page0, _ = client.request_json(
        "POST",
        "/v1/cars/search",
        {"pickup_location": "Munich Airport", "page": 0, "fast_mock": True},
    )
    assert status == 200
    assert_strict_car_search(page0, "POST /v1/cars/search page0")
    assert page0["page"] == 1 and len(page0["offers"]) == 8 and page0["has_more"] is True

    for label, method, path, payload in (
        ("POST out-of-range page=99", "POST", "/v1/cars/search", {"page": 99, "offer_matrix_id": page1["offer_matrix_id"], "fast_mock": True}),
        ("GET out-of-range page=99", "GET", "/v1/cars?page=99&fast_mock=true", None),
    ):
        st_oor, _, oor, _ = client.request_json(method, path, payload)
        assert st_oor == 200, f"{label} expected 200, got {st_oor} {oor}"
        assert_strict_car_search(oor, label)
        assert oor["offers"] == [] and oor["has_more"] is False and oor["page"] == 99 and oor["total_pages"] == 2
    print("  [PASS] Pagination edge cases (page=0 -> 1, out-of-range page=99 -> offers=[], has_more=False)")

    # 3. Filtered search: automatic electric SUVs, min 5 passengers, price_desc
    status, _, filtered, ms = client.request_json(
        "POST",
        "/v1/cars/search",
        {
            "pickup_location": "Munich Airport",
            "pickup_date": p_date,
            "return_date": r_date,
            "transmission": "automatic",
            "electric_only": True,
            "min_passengers": 5,
            "car_group_types": ["SUV", "PREMIUM_ELECTRIC_CAR"],
            "sort": "price_desc",
            "fast_mock": True,
        },
    )
    assert status == 200
    assert_strict_car_search(filtered, "POST /v1/cars/search filtered")
    assert len(filtered["offers"]) >= 2
    assert all(o["is_electric"] and o["transmission"] == "Automatic" and o["passengers"] >= 5 for o in filtered["offers"])
    f_prices = [o["base_price"] for o in filtered["offers"]]
    assert f_prices == sorted(f_prices, reverse=True), f"Expected descending prices, got {f_prices}"
    print(f"  [PASS] POST /v1/cars/search EV+5pax+desc ({ms:.2f}ms) -> {[o['title'] for o in filtered['offers']]}")

    # 4. Classical GET /v1/cars query-param alias (vans + max_price)
    status, _, vans, ms = client.request_json(
        "GET",
        "/v1/cars?pickup_location=Munich&vehicle_type=2&transmission=automatic&max_price=350&fast_mock=true",
    )
    assert status == 200, f"GET /v1/cars failed: {status} {vans}"
    assert_strict_car_search(vans, "GET /v1/cars vans")
    assert len(vans["offers"]) >= 1
    assert all(o["transmission"] == "Automatic" and o["base_price"] <= 350.0 for o in vans["offers"])
    print(f"  [PASS] GET /v1/cars?vehicle_type=2&max_price=350 ({ms:.2f}ms) -> {[o['title'] for o in vans['offers']]}")

    # 5. No-match filter returns 200 OK with empty offers list (both POST & GET)
    for label, method, path, payload in (
        ("POST min_passengers=99", "POST", "/v1/cars/search", {"min_passengers": 99, "fast_mock": True}),
        ("POST max_price=1", "POST", "/v1/cars/search", {"max_price": 1, "fast_mock": True}),
        ("GET min_passengers=99", "GET", "/v1/cars?min_passengers=99&fast_mock=true", None),
    ):
        st_e, _, empty, _ = client.request_json(method, path, payload)
        assert st_e == 200
        assert_strict_car_search(empty, label)
        assert (
            empty["offers"] == []
            and empty["total_offers"] == 0
            and empty["total_pages"] == 0
            and empty["has_more"] is False
        ), f"{label} expected empty result fields, got {empty}"
    print("  [PASS] Empty search results (POST & GET) -> 200 OK (offers=[], total_offers=0, total_pages=0, has_more=False)")

    # 6. Comprehensive invalid parameter validation -> strict 400
    invalid_search_cases: List[Tuple[str, str, str, Optional[Dict[str, Any]]]] = [
        ("invalid vehicle_type=3", "POST", "/v1/cars/search", {"vehicle_type": 3, "fast_mock": True}),
        ("invalid vehicle_type=-1", "POST", "/v1/cars/search", {"vehicle_type": -1, "fast_mock": True}),
        ("bool vehicle_type=True", "POST", "/v1/cars/search", {"vehicle_type": True, "fast_mock": True}),
        ("invalid transmission", "POST", "/v1/cars/search", {"transmission": "warp", "fast_mock": True}),
        ("invalid sort", "POST", "/v1/cars/search", {"sort": "random", "fast_mock": True}),
        ("driver_age too young (17)", "POST", "/v1/cars/search", {"driver_age": 17, "fast_mock": True}),
        ("driver_age too old (101)", "POST", "/v1/cars/search", {"driver_age": 101, "fast_mock": True}),
        ("driver_age bool", "POST", "/v1/cars/search", {"driver_age": True, "fast_mock": True}),
        ("malformed pickup_date format", "POST", "/v1/cars/search", {"pickup_date": "2026/12/01", "fast_mock": True}),
        ("impossible calendar date", "POST", "/v1/cars/search", {"pickup_date": "2026-02-30", "fast_mock": True}),
        ("malformed return_date", "POST", "/v1/cars/search", {"return_date": "tomorrow", "fast_mock": True}),
        ("return before pickup", "POST", "/v1/cars/search", {"pickup_date": r_date, "return_date": p_date, "fast_mock": True}),
        ("malformed pickup_time 25:00", "POST", "/v1/cars/search", {"pickup_time": "25:00", "fast_mock": True}),
        ("malformed pickup_time 9:00", "POST", "/v1/cars/search", {"pickup_time": "9:00", "fast_mock": True}),
        ("malformed return_time", "POST", "/v1/cars/search", {"return_time": "evening", "fast_mock": True}),
        (
            "same-day return_time <= pickup_time",
            "POST",
            "/v1/cars/search",
            {"pickup_date": p_date, "return_date": p_date, "pickup_time": "14:00", "return_time": "12:00", "fast_mock": True},
        ),
        ("negative min_passengers", "POST", "/v1/cars/search", {"min_passengers": -2, "fast_mock": True}),
        ("negative min_bags", "POST", "/v1/cars/search", {"min_bags": -1, "fast_mock": True}),
        ("negative max_price", "POST", "/v1/cars/search", {"max_price": -10, "fast_mock": True}),
        ("negative page", "POST", "/v1/cars/search", {"page": -1, "fast_mock": True}),
        ("non-list car_group_types", "POST", "/v1/cars/search", {"car_group_types": "SUV", "fast_mock": True}),
        ("non-str car_group_types elem", "POST", "/v1/cars/search", {"car_group_types": [123], "fast_mock": True}),
        ("GET bad bool electric_only", "GET", "/v1/cars?electric_only=maybe&fast_mock=true", None),
        ("GET bad bool has_navigation", "GET", "/v1/cars?has_navigation=nope&fast_mock=true", None),
        ("GET bad bool fast_mock", "GET", "/v1/cars?fast_mock=definitely", None),
        ("GET bad int vehicle_type=9", "GET", "/v1/cars?vehicle_type=9&fast_mock=true", None),
        ("GET non-int vehicle_type=car", "GET", "/v1/cars?vehicle_type=car&fast_mock=true", None),
        ("GET non-int min_passengers", "GET", "/v1/cars?min_passengers=four&fast_mock=true", None),
        ("GET non-int driver_age", "GET", "/v1/cars?driver_age=adult&fast_mock=true", None),
        ("GET non-int page", "GET", "/v1/cars?page=first&fast_mock=true", None),
        ("GET non-float max_price", "GET", "/v1/cars?max_price=cheap&fast_mock=true", None),
    ]
    for bad_label, method, path, payload in invalid_search_cases:
        st, _, err, _ = client.request_json(method, path, payload)
        assert_strict_error(st, err, 400, f"car_search {bad_label}")
    print(f"  [PASS] {len(invalid_search_cases)} invalid car search param cases (POST & GET) -> strict 400")


def run_audit_regression_tests(client: TestHTTPClient) -> None:
    """Regressions for same-day IKEA van, Family non-cargo-van, Berlin Hbf + ERROR_OFFER_NOT_FOUND,
    Riva del Garda geocoding, and offer scoring."""
    from backend import context_engine, orchestrator, v1_harmony_intake, world_data
    from backend.mcp_client import SixtMCPError

    print("\n=== 6c. Profile Audit Regressions (IKEA Same-Day, Family MPV, Berlin Hbf/Fallback, Garda Geo, Scoring) ===")

    p_date = (date.today() + timedelta(days=6)).isoformat()
    r_date = (date.today() + timedelta(days=9)).isoformat()

    # 1. Same-day IKEA van rental (09:00 -> 18:00) + SIXT prefix stripping
    st_ikea, _, ikea, ms_ikea = client.request_json(
        "POST",
        "/v1/sense",
        make_sense_request(
            device_id="reg-ikea",
            calendar_events=[
                {
                    "title": "IKEA Brunnthal Click & Collect · Studio Move (2 helpers)",
                    "location": "SIXT Munich East",
                    "start_iso": f"{p_date}T09:00:00+01:00",
                    "end_iso": f"{p_date}T18:00:00+01:00",
                }
            ],
            ocr_texts=["IKEA PAX WARDROBE 236 CM · 14 MOVING BOXES", "CARGO VAN REQUIRED · AUTOMATIC PREFERRED"],
            fast_mock=True,
        ),
    )
    assert st_ikea == 200, f"Same-day IKEA sense failed: {st_ikea} {ikea}"
    assert_strict_trip_state(ikea, "reg:ikea_same_day")
    assert ikea["pickup_at"] == f"{p_date} 09:00", f"Expected pickup {p_date} 09:00, got {ikea['pickup_at']!r}"
    assert ikea["return_at"] == f"{p_date} 18:00", f"Expected same-day return {p_date} 18:00, got {ikea['return_at']!r}"
    assert ikea["pickup_station"] == "Munich", f"Expected 'SIXT Munich East' -> 'Munich', got {ikea['pickup_station']!r}"
    assert any(k in ikea["vehicle"]["title"].lower() for k in ("sprinter", "crafter", "transporter", "buzz", "van")), (
        f"Expected cargo van for IKEA, got {ikea['vehicle']}"
    )
    assert orchestrator._rental_days(
        {"pickup_date": p_date, "return_date": p_date, "pickup_time": "09:00", "return_time": "18:00"}
    ) == 1
    assert ms_ikea < 50.0

    # Verify LLM intent extractor preserves same-day (09:00->18:00), bumps invalid same-day (18:00->10:00), strips "SIXT "
    orig_chat_json = context_engine.llm_client.chat_json
    try:
        def _fake_llm_same_day(*_a: Any, **_kw: Any) -> Dict[str, Any]:
            return {
                "trip_title": "IKEA Move",
                "pickup_query": "SIXT Munich East",
                "destination": "IKEA Brunnthal, Germany",
                "pickup_date": p_date,
                "return_date": p_date,
                "pickup_time": "09:00",
                "return_time": "18:00",
                "passengers": 2,
                "min_bags": 4,
                "transmission": "automatic",
                "vehicle_type": 2,
                "prefer_electric": False,
                "preferred_car_groups": ["VAN"],
                "upgrade_car_groups": ["VAN"],
                "preferred_brands": [],
                "desired_addons_keywords": [],
                "protection_preference": "auto",
                "mileage_preference": "auto",
                "flight_numbers": [],
                "clutter_discarded_count": 0,
                "trip_summary": "Same-day IKEA move.",
                "why_car_rationale": "Cargo van needed for 236 cm wardrobe.",
                "dream_reel_title": "",
                "scenic_poi_name": "",
                "scenic_poi_location": "",
                "scenic_poi_pitch": "",
            }

        context_engine.llm_client.chat_json = _fake_llm_same_day  # type: ignore[assignment]
        ext_ok = context_engine.extract_trip_intent_via_llm({"calendar_events": []})
        assert ext_ok["pickup_date"] == p_date and ext_ok["return_date"] == p_date, f"Same-day not preserved: {ext_ok}"
        assert ext_ok["pickup_query"] == "Munich", f"Expected stripped pickup_query 'Munich', got {ext_ok['pickup_query']!r}"

        def _fake_llm_invalid_same_day(*_a: Any, **_kw: Any) -> Dict[str, Any]:
            d = _fake_llm_same_day()
            d["pickup_time"] = "18:00"
            d["return_time"] = "10:00"
            return d

        context_engine.llm_client.chat_json = _fake_llm_invalid_same_day  # type: ignore[assignment]
        ext_bump = context_engine.extract_trip_intent_via_llm({"calendar_events": []})
        assert ext_bump["return_date"] > ext_bump["pickup_date"], f"Expected invalid same-day bumped: {ext_bump}"
    finally:
        context_engine.llm_client.chat_json = orig_chat_json  # type: ignore[assignment]
    print(f"  [PASS] Same-day IKEA van ({ms_ikea:.2f}ms) -> {ikea['pickup_at']}..{ikea['return_at']} | {ikea['vehicle']['title']}")

    # 2. Family with 'minivan' memory never gets a 3-seat cargo van in fast_mock + Lake Garda Italy world
    st_fam, _, fam, ms_fam = client.request_json(
        "POST",
        "/v1/sense",
        make_sense_request(
            device_id="reg-family",
            calendar_events=[
                {
                    "title": "Family Holiday to Riva del Garda, Lake Garda, Italy (4 travelers)",
                    "location": "Munich Airport",
                    "start_iso": f"{p_date}T10:00:00+01:00",
                    "end_iso": f"{r_date}T18:00:00+01:00",
                }
            ],
            ocr_texts=["4 SUITCASES · 2 CHILD SEATS · AUTOMATIC"],
            agent_memories=["Family of 4 prefers automatic minivan or SUV with ISOFIX child seats"],
            fast_mock=True,
        ),
    )
    assert st_fam == 200, f"Family sense failed: {st_fam} {fam}"
    assert_strict_trip_state(fam, "reg:family_non_cargo")
    fam_title_low = fam["vehicle"]["title"].lower()
    assert not any(bad in fam_title_low for bad in ("sprinter", "iveco", "crafter", "cargo")), (
        f"Family assigned commercial cargo van: {fam['vehicle']}"
    )
    assert fam["vehicle"]["passengers"] >= 4 and fam["vehicle"]["bags"] >= 4, f"Family car too small: {fam['vehicle']}"
    assert fam["world"]["cross_border"] is True and fam["world"]["cross_border_country"] == "Italy", (
        f"Expected cross-border Italy for Riva del Garda, got {fam['world']}"
    )
    assert "riva del garda" in fam["world"]["destination_name"].lower() and fam["world"]["one_way_km"] > 200, (
        f"Expected Riva del Garda route >200km, got {fam['world']}"
    )
    assert ms_fam < 50.0
    print(
        f"  [PASS] Family non-cargo-van ({ms_fam:.2f}ms) -> {fam['vehicle']['title']} "
        f"({fam['vehicle']['passengers']}p/{fam['vehicle']['bags']}b) | {fam['world']['destination_name']} (cb=True)"
    )

    # 3. Berlin Hauptbahnhof station parsing + ERROR_OFFER_NOT_FOUND relaxation & sibling branch fallback
    assert v1_harmony_intake._infer_pickup_from_text("Berlin Hauptbahnhof") == "Berlin Hauptbahnhof"
    assert v1_harmony_intake._infer_pickup_from_text("Berlin Hbf") == "Berlin Hauptbahnhof"
    assert v1_harmony_intake._infer_pickup_from_text("Munich Hauptbahnhof") == "Munich Central Station"
    assert v1_harmony_intake._infer_pickup_from_text("Hauptbahnhof") == "Munich Central Station"
    assert v1_harmony_intake._infer_pickup_from_text("SIXT Munich East") == "Munich"

    st_ber, _, ber, ms_ber = client.request_json(
        "POST",
        "/v1/sense",
        make_sense_request(
            device_id="reg-berlin",
            calendar_events=[
                {
                    "title": "Berlin Client Summit · Berlin Mitte (1 guest)",
                    "location": "Berlin Hauptbahnhof",
                    "start_iso": f"{p_date}T09:00:00+01:00",
                    "end_iso": f"{r_date}T17:00:00+01:00",
                }
            ],
            ocr_texts=["ELECTRIC CAR PREFERRED · AUTOMATIC"],
            fast_mock=True,
        ),
    )
    assert st_ber == 200, f"Berlin sense failed: {st_ber} {ber}"
    assert_strict_trip_state(ber, "reg:berlin_hbf")
    assert ber["pickup_station"] == "Berlin Hauptbahnhof", f"Berlin station hijacked: {ber['pickup_station']!r}"
    assert ber["vehicle"]["is_electric"] is True, f"Expected EV for Berlin, got {ber['vehicle']}"

    # Mocked live MCP test: BRANCH:391 raises ERROR_OFFER_NOT_FOUND for EV & Broad -> falls back to BRANCH:6985 with EV!
    orig_mcp_call = orchestrator.mcp_client.call_tool
    orig_llm_chat = orchestrator.llm_client.chat
    mcp_calls: List[Tuple[str, Dict[str, Any]]] = []
    try:
        orchestrator.llm_client.chat = lambda *_a, **_kw: "Staged your Berlin EV at Berlin Central Train Station."  # type: ignore[assignment]

        def _fake_berlin_mcp(tool_name: str, arguments: Dict[str, Any], **_kw: Any) -> Dict[str, Any]:
            mcp_calls.append((tool_name, dict(arguments)))
            if tool_name == "SuggestLocations":
                return {
                    "suggestions": [
                        {"location": {"location_id": "BRANCH:391", "title": "Berlin Mitte/Potsdamer Platz", "is_sixt_branch": True}},
                        {"location": {"location_id": "BRANCH:6985", "title": "Berlin Central Train Station", "is_sixt_branch": True}},
                    ]
                }
            if tool_name == "SelectLocation":
                lid = arguments["location_id"]
                if lid == "BRANCH:391":
                    return {"location_selection_id": "sel-391", "title": "Berlin Mitte/Potsdamer Platz", "position": {"latitude": 52.5096, "longitude": 13.3760}}
                return {"location_selection_id": "sel-6985", "title": "Berlin Central Train Station", "position": {"latitude": 52.5251, "longitude": 13.3694}}
            if tool_name == "GetOffers":
                if arguments.get("pickup_location_selection_id") == "sel-391":
                    raise SixtMCPError("SIXT MCP tool error: ERROR_OFFER_NOT_FOUND")
                if arguments.get("pickup_location_selection_id") == "sel-6985":
                    assert arguments.get("show_electric_only") is True, (
                        f"Expected sibling branch fallback to restore show_electric_only=True, got {arguments}"
                    )
                    return {
                        "offer_matrix_id": "mat-ber-6985",
                        "offers": [
                            {
                                "offer_id": "ev-id7",
                                "title": "VW ID.7",
                                "subtitle": "Electric Sedan",
                                "group_type": "PREMIUM_SEDAN",
                                "transmission_type": "automatic",
                                "transmission_display": "Automatic",
                                "passengers_count": 5,
                                "bags_count": 4,
                                "is_electric": True,
                                "price_total": {"display_amount": {"value": 245.0, "currency_code": "EUR"}},
                                "price_per_day": {"display_amount": {"value": 81.67, "currency_code": "EUR"}},
                            }
                        ],
                    }
            if tool_name == "CreateBooking":
                return {"booking_id": "bk-ber-1", "currency": "EUR"}
            if tool_name == "GetMileagePlans":
                return {"mileage_plans": [{"plan_number": "1", "title": "900 km", "price_label": "0.00 EUR"}], "auto_selected": True}
            if tool_name == "GetProtectionPackages":
                return {"packages": [{"id": "p1", "name": "Smart Protection", "stars": 2, "price": 15.0, "price_label": "15.00 EUR / day"}]}
            if tool_name in ("ConfigureAddOns", "ConfigureDriver"):
                return {"ok": True}
            if tool_name == "GetAddOns":
                return {"addons": []}
            if tool_name == "GetBookingSummary":
                return {
                    "booking_id": "bk-ber-1",
                    "vehicle": {"title": "VW ID.7", "sub_title": "Electric Sedan", "transmission": "Automatic", "passengers": 5, "bags": 4, "is_electric": True},
                    "pickup_at": f"{p_date} 09:00:00",
                    "return_at": f"{r_date} 17:00:00",
                    "pickup_location": "Berlin Central Train Station",
                    "return_location": "Berlin Central Train Station",
                    "mileage_plan": {"plan_number": "1", "label": "900 km", "title": "900 km", "price_label": "0.00 EUR"},
                    "protection": {"id": "p1", "name": "Smart Protection", "price": 15.0, "price_label": "15.00 EUR / day"},
                    "add_ons": [],
                    "total_price": "245.00 EUR",
                    "currency": "EUR",
                    "terms": [],
                }
            raise AssertionError(f"Unexpected MCP call: {tool_name} {arguments}")

        orchestrator.mcp_client.call_tool = _fake_berlin_mcp  # type: ignore[assignment]
        berlin_ctx = {
            "scenario_id": "harmony_custom",
            "device_id": "reg-berlin-live",
            "signals": {},
            "privacy_firewall": {"raw_items_scanned": 3, "clutter_discarded": 0, "pii_leaked": 0, "tokens_shared": ["Berlin", "Electric EV"]},
            "world_intel": {"origin_geo": {"lat": 52.52, "lon": 13.40, "country_code": "DE"}, "dest_geo": {"lat": 52.52, "lon": 13.40, "country_code": "DE"}, "route": {"one_way_km": 5.0, "roundtrip_km": 45, "one_way_minutes": 12}, "weather": {"condition": "Clear", "temp_min_c": 2.0, "temp_max_c": 7.0, "is_winter_conditions": False}, "cross_border": False, "cross_border_country": None, "quantified_rationale": []},
            "intent": {
                "trip_title": "Berlin Business",
                "pickup_query": "Berlin",
                "destination": "Berlin Mitte, Germany",
                "pickup_date": p_date,
                "return_date": r_date,
                "pickup_time": "09:00",
                "return_time": "17:00",
                "passengers": 1,
                "min_bags": 1,
                "transmission": "automatic",
                "vehicle_type": 1,
                "prefer_electric": True,
                "preferred_car_groups": ["PREMIUM_SEDAN", "SEDAN"],
                "upgrade_car_groups": ["LUXURY_SEDAN"],
                "desired_addons_keywords": [],
                "protection_preference": "balanced",
                "estimated_roundtrip_km": 45,
                "weather_summary": "Clear 2C to 7C",
                "driver": v1_harmony_intake._PRESET_PROFILES["harmony_custom"]["persona"],
            },
        }
        staged_ber = orchestrator.stage_from_harmony_context(berlin_ctx)
        assert staged_ber["location"]["location_id"] == "BRANCH:6985", f"Expected fallback to BRANCH:6985, got {staged_ber['location']}"
        assert staged_ber["selected_offer"]["title"] == "VW ID.7" and staged_ber["selected_offer"]["is_electric"] is True
        # Confirm filter relaxation ran on BRANCH:391 BEFORE moving to sibling BRANCH:6985
        b391_calls = [args for name, args in mcp_calls if name == "GetOffers" and args.get("pickup_location_selection_id") == "sel-391"]
        assert len(b391_calls) >= 2 and b391_calls[0].get("show_electric_only") is True and "show_electric_only" not in b391_calls[1], (
            f"Expected filter relaxation on BRANCH:391 before sibling fallback, got {b391_calls}"
        )
    finally:
        orchestrator.mcp_client.call_tool = orig_mcp_call  # type: ignore[assignment]
        orchestrator.llm_client.chat = orig_llm_chat  # type: ignore[assignment]
    print(f"  [PASS] Berlin Hbf ({ms_ber:.2f}ms) + live ERROR_OFFER_NOT_FOUND relaxation -> BRANCH:6985 VW ID.7 EV")

    # 4. Riva del Garda 3-part Nominatim retry + offline _FALLBACK_GEO
    orig_http_get = world_data._http_get_json
    geo_queries_seen: List[str] = []
    with world_data._CACHE_LOCK:
        saved_geo_cache = dict(world_data._GEO_CACHE)
        world_data._GEO_CACHE.clear()
    try:
        def _fake_nominatim(url: str, timeout: int = 8) -> Any:
            qs = urllib.parse.parse_qs(urllib.parse.urlparse(url).query)
            q_val = (qs.get("q") or [""])[0]
            geo_queries_seen.append(q_val)
            if q_val == "Riva del Garda, Lake Garda, Italy":
                return []
            if q_val == "Riva del Garda, Italy":
                return [{"lat": "45.8867", "lon": "10.8458", "display_name": "Riva del Garda, Trentino, Italy", "address": {"country_code": "it", "country": "Italy"}}]
            return []

        world_data._http_get_json = _fake_nominatim  # type: ignore[assignment]
        garda_live = world_data.geocode_place("Riva del Garda, Lake Garda, Italy")
        assert garda_live["country_code"] == "IT" and garda_live["source"] == "live_nominatim", f"Garda retry failed: {garda_live}"
        assert geo_queries_seen == ["Riva del Garda, Lake Garda, Italy", "Riva del Garda, Italy"], (
            f"Expected compact 2-part retry, saw {geo_queries_seen}"
        )

        # Offline fallback check for Lake Garda & Berlin Hauptbahnhof
        world_data._GEO_CACHE.clear()
        world_data._http_get_json = lambda *_a, **_kw: (_ for _ in ()).throw(OSError("offline"))  # type: ignore[assignment]
        garda_fb = world_data.geocode_place("Riva del Garda, Lake Garda, Italy")
        assert garda_fb["country_code"] == "IT" and abs(garda_fb["lat"] - 45.8867) < 0.05, f"Garda fallback wrong: {garda_fb}"
        ber_fb = world_data.geocode_place("Berlin Hauptbahnhof")
        assert ber_fb["country_code"] == "DE" and abs(ber_fb["lat"] - 52.5251) < 0.05, f"Berlin Hbf fallback wrong: {ber_fb}"
    finally:
        world_data._http_get_json = orig_http_get  # type: ignore[assignment]
        with world_data._CACHE_LOCK:
            world_data._GEO_CACHE.clear()
            world_data._GEO_CACHE.update(saved_geo_cache)
    print("  [PASS] Riva del Garda 3-part Nominatim retry + offline _FALLBACK_GEO (IT 45.89, Berlin Hbf 52.53)")

    # 5. Offer scoring regressions (Ski, Como, IKEA, Family, Berlin)
    def _mk_offer(oid: str, title: str, gt: str, body: str, pax: int, bags: int, price: float, ev: bool = False, trans: str = "automatic") -> Dict[str, Any]:
        return {
            "offer_id": oid,
            "title": title,
            "group_type": gt,
            "body_style": body,
            "passengers_count": pax,
            "bags_count": bags,
            "is_electric": ev,
            "transmission_type": trans,
            "price_total": {"display_amount": {"value": price, "currency_code": "EUR"}},
        }

    # Ski: BMW X3 M50 (4 bags, 416.96) beats MINI JCW (3 bags, 353.98) and VW ID.7 Tourer wagon even when LLM outputs PREMIUM_SUV
    ski_offers = [
        _mk_offer("mini", "MINI JCW", "SUV", "SUV", 5, 3, 353.98),
        _mk_offer("x3", "BMW X3 M50", "SUV", "SUV", 5, 4, 416.96),
        _mk_offer("id7", "VW ID.7 Tourer", "STATION_WAGON", "Wagon", 5, 6, 67.98, ev=True),
    ]
    ski_intent = {
        "vehicle_type": 1, "passengers": 4, "min_bags": 4, "transmission": "automatic", "prefer_electric": False,
        "preferred_car_groups": ["PREMIUM_SUV", "FULL_SIZE_SUV", "STATION_WAGON"], "upgrade_car_groups": ["LUXURY_SUV"],
        "desired_addons_keywords": ["ski", "snow"], "preferred_brands": [], "dream_reel_title": None,
    }
    ski_primary, _, _ = orchestrator._pick_offers(ski_offers, ski_intent)
    assert ski_primary["offer_id"] == "x3", f"Ski should pick BMW X3 M50 over MINI JCW / wagon, got {ski_primary['title']}"

    # Como: BMW M440 Gran Coupé (522.96) beats MINI JCW (353.98) when winter fleet has 0 convertibles
    como_offers = [
        _mk_offer("mini", "MINI JCW", "SUV", "SUV", 5, 3, 353.98),
        _mk_offer("m440", "BMW M440 Gran Coupé", "PREMIUM_COUPE", "Coupe", 4, 2, 522.96),
    ]
    como_intent = {
        "vehicle_type": 1, "passengers": 2, "min_bags": 2, "transmission": "automatic", "prefer_electric": False,
        "preferred_car_groups": ["CONVERTIBLE", "LUXURY_CONVERTIBLE"], "upgrade_car_groups": ["LUXURY_COUPE"],
        "desired_addons_keywords": ["cross border"], "preferred_brands": [], "dream_reel_title": None,
    }
    como_primary, _, _ = orchestrator._pick_offers(como_offers, como_intent)
    assert como_primary["offer_id"] == "m440", f"Como should pick BMW M440 Gran Coupé over MINI JCW, got {como_primary['title']}"

    # IKEA: VW Crafter / Mercedes-Benz e Sprinter beats tiny Citroen Berlingo
    ikea_offers = [
        _mk_offer("berlingo", "Citroen Berlingo", "VAN", "Van", 2, 2, 106.0),
        _mk_offer("crafter", "VW Crafter", "VAN", "Van", 3, 6, 115.0),
    ]
    ikea_intent = {
        "vehicle_type": 2, "passengers": 2, "min_bags": 4, "transmission": None, "prefer_electric": False,
        "preferred_car_groups": ["VAN"], "upgrade_car_groups": ["VAN"],
        "desired_addons_keywords": [], "preferred_brands": [], "dream_reel_title": None,
    }
    ikea_primary, _, _ = orchestrator._pick_offers(ikea_offers, ikea_intent)
    assert ikea_primary["offer_id"] == "crafter", f"IKEA should pick VW Crafter over Berlingo, got {ikea_primary['title']}"

    # Family: 4-bag automatic SUV beats 3-bag compact
    fam_offers = [
        _mk_offer("compact", "VW Golf", "COMPACT", "Hatchback", 5, 3, 210.0),
        _mk_offer("suv", "BMW X3", "SUV", "SUV", 5, 4, 395.0),
    ]
    fam_intent = {
        "vehicle_type": 1, "passengers": 4, "min_bags": 4, "transmission": "automatic", "prefer_electric": False,
        "preferred_car_groups": ["SUV", "STATION_WAGON", "MINI_VAN"], "upgrade_car_groups": ["LUXURY_SUV"],
        "desired_addons_keywords": ["child seat"], "preferred_brands": [], "dream_reel_title": None,
    }
    fam_primary, _, _ = orchestrator._pick_offers(fam_offers, fam_intent)
    assert fam_primary["offer_id"] == "suv", f"Family should pick spacious 4-bag SUV, got {fam_primary['title']}"

    # Berlin: EV beats ICE sedan
    ber_offers = [
        _mk_offer("ice", "BMW 320i", "PREMIUM_SEDAN", "Sedan", 5, 3, 190.0, ev=False),
        _mk_offer("ev", "VW ID.7", "PREMIUM_SEDAN", "Sedan", 5, 4, 240.0, ev=True),
    ]
    ber_intent = {
        "vehicle_type": 1, "passengers": 1, "min_bags": 1, "transmission": "automatic", "prefer_electric": True,
        "preferred_car_groups": ["PREMIUM_SEDAN", "SEDAN"], "upgrade_car_groups": ["LUXURY_SEDAN"],
        "desired_addons_keywords": [], "preferred_brands": [], "dream_reel_title": None,
    }
    ber_primary, _, _ = orchestrator._pick_offers(ber_offers, ber_intent)
    assert ber_primary["offer_id"] == "ev", f"Berlin should pick EV, got {ber_primary['title']}"
    print("  [PASS] Offer scoring verified for Ski (BMW X3 M50), Como (BMW M440), IKEA (VW Crafter), Family (4-bag SUV), Berlin (VW ID.7 EV)")


def run_live_car_search_test(client: TestHTTPClient) -> None:
    print("\n=== 7b. Live SIXT Stage MCP Direct REST Car Search (--live-mcp) ===")
    p_date = (date.today() + timedelta(days=5)).isoformat()
    r_date = (date.today() + timedelta(days=8)).isoformat()

    # Filtered SUV search via POST /v1/cars/search
    status, _, res, ms = client.request_json(
        "POST",
        "/v1/cars/search",
        {
            "pickup_location": "Munich Airport",
            "return_location": "",
            "pickup_date": p_date,
            "return_date": r_date,
            "pickup_time": "10:00",
            "return_time": "18:00",
            "vehicle_type": 1,
            "transmission": "automatic",
            "electric_only": False,
            "has_navigation": False,
            "min_passengers": 5,
            "min_bags": 2,
            "car_group_types": ["SUV", "MIDSIZE_SUV", "PREMIUM_SUV", "LUXURY_SUV"],
            "max_price": 0,
            "sort": "price_asc",
            "driver_age": 29,
            "language": "en",
            "page": 1,
            "offer_matrix_id": "",
            "fast_mock": False,
        },
        timeout=60.0,
    )
    assert status == 200, f"Live POST /v1/cars/search failed: {status} {res}"
    assert_strict_car_search(res, "live:POST /v1/cars/search")
    assert res["mode"] == "live_sixt_stage"
    assert len(res["offers"]) > 0
    assert all(o["transmission"] == "Automatic" and o["passengers"] >= 5 and o["bags"] >= 2 for o in res["offers"])
    print(
        f"  [PASS] Live POST /v1/cars/search ({ms/1000:.2f}s) -> "
        f"{len(res['offers'])}/{res['total_offers']} offers (first: {res['offers'][0]['title']} @ {res['offers'][0]['base_price']} {res['offers'][0]['currency']})"
    )

    # Second call uses cached location resolution via GET /v1/cars
    status, _, ev_res, ms2 = client.request_json(
        "GET",
        f"/v1/cars?pickup_location=Munich+Airport&pickup_date={p_date}&return_date={r_date}&electric_only=true&fast_mock=false",
        timeout=60.0,
    )
    assert status == 200, f"Live GET /v1/cars EV failed: {status} {ev_res}"
    assert_strict_car_search(ev_res, "live:GET /v1/cars EV")
    assert ev_res["mode"] == "live_sixt_stage"
    assert all(o["is_electric"] for o in ev_res["offers"])
    print(f"  [PASS] Live GET /v1/cars?electric_only=true ({ms2/1000:.2f}s) -> {len(ev_res['offers'])} EV offers")

    # Impossible filter returns clean 200 with empty offers list (not 502)
    status, _, empty_res, ms3 = client.request_json(
        "GET",
        f"/v1/cars?pickup_location=Munich+Airport&pickup_date={p_date}&return_date={r_date}&min_passengers=99&fast_mock=false",
        timeout=60.0,
    )
    assert status == 200, f"Live empty car search expected 200, got {status} {empty_res}"
    assert_strict_car_search(empty_res, "live:GET /v1/cars empty")
    assert empty_res["offers"] == [] and empty_res["total_offers"] == 0 and empty_res["total_pages"] == 0
    print(f"  [PASS] Live GET /v1/cars?min_passengers=99 ({ms3/1000:.2f}s) -> clean 200 empty offers")


def run_live_mcp_lifecycle(client: TestHTTPClient) -> None:
    print("\n=== 7. Full Live SIXT Stage MCP + Live World APIs Lifecycle (--live-mcp) ===")
    live_req, p_date, _ = make_native_st_anton_request(
        device_id="mate-60",
        fast_mock=False,
        agent_memories=[
            "ChatGPT memory: User prefers an automatic AWD SUV with winter tires and ski rack when driving to the Alps",
            "ChatGPT memory: Avoid manual transmission; likes full zero-deductible protection on mountain trips",
        ],
    )
    sid = ""
    is_confirmed = False
    is_cancelled = False

    # Step 1: POST /v1/sense (live Nominatim + OSRM + Open-Meteo + SIXT Stage MCP Steps 1-9)
    print(f"  ... Calling POST /v1/sense (live_sixt_stage, pickup={p_date} 18:30+30m + agent_memories) ...")
    status, _, staged, ms = client.request_json("POST", "/v1/sense", live_req, timeout=180.0)
    assert status == 200, f"Live POST /v1/sense failed: {status} {staged}"
    assert_strict_trip_state(staged, "live:sense")

    sid = staged["session_id"]
    assert staged["mode"] == "live_sixt_stage", f"Expected live_sixt_stage, got {staged['mode']!r}"
    assert staged["status"] == "staged", f"Expected staged, got {staged['status']!r}"
    assert staged["mcp_steps_completed"] == 9, f"Expected 9 steps, got {staged['mcp_steps_completed']}"
    assert staged["world"]["cross_border"] is True, f"Expected cross_border=True, got {staged['world']}"
    assert staged["world"]["one_way_km"] > 150, f"Expected one_way_km > 150, got {staged['world']['one_way_km']}"
    assert staged["world"]["origin_name"] != "", "Expected non-empty world.origin_name"
    assert staged["world"]["destination_name"] != "", "Expected non-empty world.destination_name"
    assert staged["privacy"]["pii_leaked"] == 0
    assert staged["vehicle"]["image_url"].startswith("http"), (
        f"Expected real SIXT CDN image_url starting with 'http', got {staged['vehicle']['image_url']!r}"
    )
    assert staged["pickup_at"] == f"{p_date} 19:00", (
        f"Expected +30m flight buffer -> '{p_date} 19:00', got {staged['pickup_at']!r}"
    )
    print(
        f"  [PASS] Live POST /v1/sense ({ms/1000:.2f}s) -> sid={sid} "
        f"car={staged['vehicle']['title']} total={staged['total_price']} "
        f"km={staged['world']['one_way_km']} pickup={staged['pickup_at']}"
    )

    # Step 2: Live Knock-to-Share via POST /v1/copilot ("AD") on staged trip
    ad_opt = _find_addon(staged, "AD")
    assert ad_opt is not None, f"Expected 'AD' addon in live SIXT Stage addons: {staged['addons']}"
    if not ad_opt["selected"]:
        status, _, after_ad, ms = client.request_json(
            "POST",
            "/v1/copilot",
            {
                "session_id": sid,
                "message": "",
                "swap_offer_id": "",
                "add_addon_code": "AD",
                "remove_addon_code": "",
                "protection_id": "",
                "mileage_plan_number": "",
            },
            timeout=120.0,
        )
        assert status == 200, f"Live copilot add AD failed: {status} {after_ad}"
        assert_strict_trip_state(after_ad, "live:copilot(add AD)")
        ad_now = _find_addon(after_ad, "AD")
        assert ad_now is not None and ad_now["selected"] is True, f"AD not selected after live add: {after_ad['addons']}"
        print(
            f"  [PASS] Live POST /v1/copilot add_addon_code='AD' ({ms/1000:.2f}s) -> "
            f"total={after_ad['total_price']}"
        )
    else:
        status, _, after_rem, ms_rem = client.request_json(
            "POST",
            "/v1/copilot",
            {
                "session_id": sid,
                "message": "",
                "swap_offer_id": "",
                "add_addon_code": "",
                "remove_addon_code": "AD",
                "protection_id": "",
                "mileage_plan_number": "",
            },
            timeout=120.0,
        )
        assert status == 200, f"Live copilot remove AD failed: {status} {after_rem}"
        assert_strict_trip_state(after_rem, "live:copilot(remove AD)")
        ad_rem = _find_addon(after_rem, "AD")
        assert ad_rem is not None and ad_rem["selected"] is False, f"AD still selected after remove: {after_rem['addons']}"

        status, _, after_ad, ms_add = client.request_json(
            "POST",
            "/v1/copilot",
            {
                "session_id": sid,
                "message": "",
                "swap_offer_id": "",
                "add_addon_code": "AD",
                "remove_addon_code": "",
                "protection_id": "",
                "mileage_plan_number": "",
            },
            timeout=120.0,
        )
        assert status == 200, f"Live copilot re-add AD failed: {status} {after_ad}"
        assert_strict_trip_state(after_ad, "live:copilot(re-add AD)")
        ad_now = _find_addon(after_ad, "AD")
        assert ad_now is not None and ad_now["selected"] is True, f"AD not selected after re-add: {after_ad['addons']}"
        print(
            f"  [PASS] Live POST /v1/copilot remove+add 'AD' ({(ms_rem+ms_add)/1000:.2f}s) -> "
            f"total={after_ad['total_price']}"
        )

    # Step 3..6 wrapped in try/finally to guarantee ZERO orphaned reservations on SIXT Stage
    try:
        # Step 3: Live Step-10 POST /v1/confirm
        print("  ... Calling live Step-10 POST /v1/confirm ...")
        status, _, confirmed, ms = client.request_json(
            "POST",
            "/v1/confirm",
            {"session_id": sid, "sms_opt_in": True},
            timeout=120.0,
        )
        assert status == 200, f"Live POST /v1/confirm failed: {status} {confirmed}"
        assert_strict_trip_state(confirmed, "live:confirm")
        is_confirmed = True

        old_res_id = confirmed["reservation_id"]
        assert confirmed["status"] == "confirmed"
        assert old_res_id != ""
        assert confirmed["mcp_steps_completed"] == 10
        assert confirmed["digital_key"] is not None
        print(
            f"  [PASS] Live POST /v1/confirm ({ms/1000:.2f}s) -> "
            f"reservation_id={old_res_id} key={confirmed['digital_key']['key_id']}"
        )

        # Step 3b: Live confirmed Knock-to-Share ("AD") remains 200 OK & keeps reservation_id intact
        status, _, conf_ad, ms_cad = client.request_json(
            "POST",
            "/v1/copilot",
            {
                "session_id": sid,
                "message": "",
                "swap_offer_id": "",
                "add_addon_code": "AD",
                "remove_addon_code": "",
                "protection_id": "",
                "mileage_plan_number": "",
            },
            timeout=60.0,
        )
        assert status == 200, f"Live confirmed Knock-to-Share AD failed: {status} {conf_ad}"
        assert_strict_trip_state(conf_ad, "live:copilot(confirmed AD)")
        assert conf_ad["status"] == "confirmed"
        assert conf_ad["reservation_id"] == old_res_id
        ad_live_conf = _find_addon(conf_ad, "AD")
        assert ad_live_conf is not None and ad_live_conf["selected"] is True
        print(f"  [PASS] Live confirmed Knock-to-Share 'AD' ({ms_cad:.1f}ms) -> res_id={old_res_id} intact")

        # Step 4: GET /v1/trip/{id}
        status, _, fetched, ms = client.request_json("GET", f"/v1/trip/{sid}", timeout=30.0)
        assert status == 200, f"Live GET /v1/trip/{sid} failed: {status} {fetched}"
        assert_strict_trip_state(fetched, "live:get_trip")
        assert fetched["reservation_id"] == old_res_id
        print(f"  [PASS] Live GET /v1/trip/{sid} ({ms:.1f}ms) -> matches reservation_id={old_res_id}")

        # Step 5: Live POST /v1/heal (flight_delay)
        print("  ... Calling live POST /v1/heal (flight_delay: cancel old + rebook +2h) ...")
        status, _, healed, ms = client.request_json(
            "POST",
            "/v1/heal",
            {"session_id": sid, "trigger": "flight_delay", "detail": "LH123 delayed +120m"},
            timeout=180.0,
        )
        assert status == 200, f"Live POST /v1/heal failed: {status} {healed}"
        assert_strict_trip_state(healed, "live:heal(flight_delay)")
        new_res_id = healed["reservation_id"]
        assert healed["status"] == "confirmed"
        assert new_res_id != "" and new_res_id != old_res_id, (
            f"Expected new live reservation_id after heal: old={old_res_id}, new={new_res_id}"
        )
        assert healed["widget_card"]["badge"] == "SELF-HEALED"
        assert healed["live_view"]["alert_banner"] != ""
        assert healed["last_heal_summary"] != ""
        print(
            f"  [PASS] Live POST /v1/heal ({ms/1000:.2f}s) -> "
            f"reservation_id {old_res_id} -> {new_res_id} | pickup={healed['pickup_at']}"
        )

        # Step 6a: Live 2-step cancel — confirm=false (preview)
        print("  ... Calling live POST /v1/cancel (confirm=false) ...")
        status, _, preview, ms = client.request_json(
            "POST",
            "/v1/cancel",
            {"session_id": sid, "confirm": False},
            timeout=120.0,
        )
        assert status == 200, f"Live cancel preview failed: {status} {preview}"
        assert_strict_trip_state(preview, "live:cancel(confirm=false)")
        assert preview["status"] == "confirmed"
        assert preview["cancel_fee"] != "", f"Expected non-empty cancel_fee, got {preview['cancel_fee']!r}"
        print(f"  [PASS] Live POST /v1/cancel confirm=false ({ms/1000:.2f}s) -> cancel_fee={preview['cancel_fee']}")

        # Step 6b: Live 2-step cancel — confirm=true (finalize)
        print("  ... Calling live POST /v1/cancel (confirm=true) ...")
        status, _, cancelled, ms = client.request_json(
            "POST",
            "/v1/cancel",
            {"session_id": sid, "confirm": True},
            timeout=120.0,
        )
        assert status == 200, f"Live cancel confirm failed: {status} {cancelled}"
        assert_strict_trip_state(cancelled, "live:cancel(confirm=true)")
        assert cancelled["status"] == "cancelled"
        assert cancelled["live_view"]["active"] is False
        assert cancelled["widget_card"]["badge"] == "CANCELLED"
        is_cancelled = True
        print(f"  [PASS] Live POST /v1/cancel confirm=true ({ms/1000:.2f}s) -> status=cancelled (0 orphaned)")
    finally:
        if is_confirmed and not is_cancelled and sid:
            print("  [CLEANUP] Test failed post-confirm — cancelling active live reservation on SIXT Stage...")
            _safe_cancel_session(client, sid, timeout=120.0)

    active = sessions.list_active_reservations()
    assert len(active) == 0, f"Orphaned active reservations detected: {active}"
    print("  [PASS] Verified sessions.list_active_reservations() == [] (ZERO orphaned reservations)")


def run_copilot_voice_and_transcribe_tests(client: TestHTTPClient) -> None:
    """Tests POST /v1/copilot/voice and POST /v1/transcribe (404, 400, silent audio, mocked multi-tool LLM, 409)."""
    from unittest.mock import patch
    from backend.config import settings
    from backend.llm_gateway import llm_client

    print("\n=== 12. Voice + Text Copilot Agent (/v1/copilot/voice & /v1/transcribe) ===")

    # 1. /v1/transcribe validation (400 missing/empty/non-string audio_b64)
    st, _, err, _ = client.request_json("POST", "/v1/transcribe", {})
    assert_strict_error(st, err, 400, "transcribe:missing_audio")

    st, _, err, _ = client.request_json("POST", "/v1/transcribe", {"audio_b64": "   "})
    assert_strict_error(st, err, 400, "transcribe:empty_audio")

    st, _, err, _ = client.request_json("POST", "/v1/transcribe", {"audio_b64": 12345})
    assert_strict_error(st, err, 400, "transcribe:non_string_audio")

    with patch.object(llm_client, "transcribe_audio", return_value="Bitte wechsle auf einen elektrischen BMW"):
        st, _, tr_ok, _ = client.request_json(
            "POST",
            "/v1/transcribe",
            {"audio_b64": "UklGRiQAAABXQVZFZm10IBAAAAABAAEAQB8AAEAfAAABAAgAZGF0YQAAAAA=", "audio_format": "wav"},
        )
    assert st == 200, f"POST /v1/transcribe failed: {st} {tr_ok}"
    assert tr_ok == {"transcript": "Bitte wechsle auf einen elektrischen BMW"}, f"Unexpected transcribe body: {tr_ok}"
    print("  [PASS] POST /v1/transcribe validation & mocked STT response")

    # 2. /v1/copilot/voice 404 unknown session
    st, _, err, _ = client.request_json(
        "POST",
        "/v1/copilot/voice",
        {"session_id": "nonexistent-voice-sid", "message": "Swap to an electric SUV"},
    )
    assert_strict_error(st, err, 404, "copilot_voice:unknown_session")

    # Stage a fast_mock session for voice/agent tests
    st, _, staged, _ = client.request_json(
        "POST",
        "/v1/sense",
        make_sense_request(device_id="voice-copilot-emu", demo_preset="alpine_ski", fast_mock=True),
    )
    assert st == 200
    assert_strict_trip_state(staged, "copilot_voice:staged")
    sid = staged["session_id"]

    # 3. /v1/copilot/voice 400 when neither audio_b64 nor message is provided
    st, _, err, _ = client.request_json(
        "POST",
        "/v1/copilot/voice",
        {"session_id": sid, "audio_b64": "", "message": ""},
    )
    assert_strict_error(st, err, 400, "copilot_voice:empty_payload")

    # 4. Silent / [NO_SPEECH] audio -> HTTP 200 non-mutating response
    with patch.object(llm_client, "transcribe_audio", return_value=""):
        st, _, silent_res, _ = client.request_json(
            "POST",
            "/v1/copilot/voice",
            {
                "session_id": sid,
                "audio_b64": "UklGRiQAAABXQVZFZm10IBAAAAABAAEAQB8AAEAfAAABAAgAZGF0YQAAAAA=",
                "audio_format": "wav",
            },
        )
    assert st == 200, f"Silent audio voice request failed: {st} {silent_res}"
    assert set(silent_res.keys()) == {"transcript", "reply", "actions", "trip"}
    assert silent_res["transcript"] == ""
    assert silent_res["actions"] == []
    assert "catch" in silent_res["reply"].lower()
    assert_strict_trip_state(silent_res["trip"], "copilot_voice:silent_audio")
    assert silent_res["trip"]["vehicle"]["offer_id"] == staged["vehicle"]["offer_id"]
    print("  [PASS] POST /v1/copilot/voice 404, 400, and silent audio non-mutating handling")

    # 5. Mocked multi-round LLM tool-calling turn (search_fleet -> swap_vehicle + configure_options + update_trip_schedule -> final prose)
    orig_key = settings.llm_gw_api_key
    try:
        if not settings.llm_gw_api_key:
            settings.llm_gw_api_key = "mock-test-key"

        tool_round_calls: List[Dict[str, Any]] = []

        def _fake_chat_tools(messages: List[Dict[str, Any]], tools: List[Dict[str, Any]], **kwargs: Any) -> Dict[str, Any]:
            step = len(tool_round_calls)
            tool_round_calls.append({"step": step, "msg_count": len(messages), "tool_count": len(tools)})
            if step == 0:
                return {
                    "role": "assistant",
                    "content": "",
                    "tool_calls": [
                        {
                            "id": "call_search_ev",
                            "type": "function",
                            "function": {
                                "name": "search_fleet",
                                "arguments": json.dumps({"electric_only": True, "query": "BMW iX1"}),
                            },
                        }
                    ],
                }
            if step == 1:
                # Inspect tool result from messages to grab the returned offer_id dynamically
                last_tool_msg = next((m for m in reversed(messages) if m.get("role") == "tool"), None)
                assert last_tool_msg is not None
                tool_data = json.loads(last_tool_msg["content"])
                assert tool_data["ok"] is True and tool_data["count"] >= 1
                ix1_id = tool_data["vehicles"][0]["offer_id"]
                return {
                    "role": "assistant",
                    "content": "",
                    "tool_calls": [
                        {
                            "id": "call_swap",
                            "type": "function",
                            "function": {
                                "name": "swap_vehicle",
                                "arguments": json.dumps({"offer_id": ix1_id}),
                            },
                        },
                        {
                            "id": "call_cfg",
                            "type": "function",
                            "function": {
                                "name": "configure_options",
                                "arguments": json.dumps({"add_addon_codes": ["SR", "CS"]}),
                            },
                        },
                        {
                            "id": "call_sched",
                            "type": "function",
                            "function": {
                                "name": "update_trip_schedule",
                                "arguments": json.dumps({"pickup_time": "10:00"}),
                            },
                        },
                    ],
                }
            # Verify swap_vehicle, configure_options, and update_trip_schedule all return refreshed catalog IDs
            tool_msgs_by_name = {
                m["name"]: json.loads(m["content"])
                for m in messages
                if m.get("role") == "tool" and m.get("name") in ("swap_vehicle", "configure_options", "update_trip_schedule")
            }
            for tname in ("swap_vehicle", "configure_options", "update_trip_schedule"):
                assert tname in tool_msgs_by_name, f"Missing tool output for {tname}"
                for cat_key in ("mileage_plans", "protections", "addons"):
                    assert isinstance(tool_msgs_by_name[tname].get(cat_key), list), (
                        f"{tname} missing refreshed {cat_key}: {tool_msgs_by_name[tname]}"
                    )
            return {
                "role": "assistant",
                "content": "Switched you to the electric BMW iX1 with a ski rack and child seat, and moved pickup to 10:00. Ready whenever you want to confirm.",
            }

        with patch.object(
            llm_client,
            "transcribe_audio",
            return_value="Switch me to an electric BMW iX1, add a ski rack and child seat, and move pickup to 10 AM",
        ), patch.object(llm_client, "chat_tools", side_effect=_fake_chat_tools):
            st, _, voice_res, _ = client.request_json(
                "POST",
                "/v1/copilot/voice",
                {
                    "session_id": sid,
                    "audio_b64": "UklGRiQAAABXQVZFZm10IBAAAAABAAEAQB8AAEAfAAABAAgAZGF0YQAAAAA=",
                    "audio_format": "wav",
                },
            )
        assert st == 200, f"Voice multi-action turn failed: {st} {voice_res}"
        assert set(voice_res.keys()) == {"transcript", "reply", "actions", "trip"}
        assert "BMW iX1" in voice_res["transcript"]
        assert len(tool_round_calls) == 3, f"Expected 3 LLM rounds, got {len(tool_round_calls)}"
        assert any("BMW iX1" in a for a in voice_res["actions"]), f"Missing swap pill: {voice_res['actions']}"
        assert any("Ski rack" in a for a in voice_res["actions"]), f"Missing Ski rack pill: {voice_res['actions']}"
        assert any("Child seat" in a for a in voice_res["actions"]), f"Missing Child seat pill: {voice_res['actions']}"
        assert any("10:00" in a for a in voice_res["actions"]), f"Missing pickup time pill: {voice_res['actions']}"

        trip = voice_res["trip"]
        assert_strict_trip_state(trip, "copilot_voice:multi_tool_turn")
        assert "ix1" in trip["vehicle"]["title"].lower(), f"Expected BMW iX1, got {trip['vehicle']['title']}"
        assert trip["vehicle"]["is_electric"] is True
        assert trip["pickup_at"].endswith(" 10:00"), f"Expected pickup_at 10:00, got {trip['pickup_at']}"
        sr_opt = _find_addon(trip, "SR")
        cs_opt = _find_addon(trip, "CS")
        assert sr_opt is not None and sr_opt["selected"] is True
        assert cs_opt is not None and cs_opt["selected"] is True
        assert len(trip["spoken_reply"].split()) <= 45

        # Verify rolling conversation memory is clean (no raw tool dumps stored)
        sess_obj = sessions.get(sid)
        assert sess_obj is not None
        llm_hist = sess_obj.get("copilot_llm_messages") or []
        assert len(llm_hist) == 2
        assert all(m["role"] in ("user", "assistant") for m in llm_hist)

        # 6. Confirm + cancel session, then verify 409 ConflictStateError on cancelled session
        st_c, _, _, _ = client.request_json("POST", "/v1/confirm", {"session_id": sid, "sms_opt_in": True})
        assert st_c == 200
        st_x, _, _, _ = client.request_json("POST", "/v1/cancel", {"session_id": sid, "confirm": True})
        assert st_x == 200

        st_409, _, err_409, _ = client.request_json(
            "POST",
            "/v1/copilot/voice",
            {"session_id": sid, "message": "Swap to a Porsche"},
        )
        assert_strict_error(st_409, err_409, 409, "copilot_voice:cancelled_session_409")
        print(
            f"  [PASS] POST /v1/copilot/voice multi-tool turn ({len(voice_res['actions'])} actions) "
            f"& 409 ConflictStateError on cancelled session"
        )
    finally:
        settings.llm_gw_api_key = orig_key


# ==============================================================================
# CLI Runner
# ==============================================================================


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        description="SIXT Sixth Sense HarmonyOS NEXT v1 Contract, Concurrency & Live MCP Test Suite"
    )
    mode_group = parser.add_mutually_exclusive_group()
    mode_group.add_argument(
        "--fast-mock-only",
        action="store_true",
        help="Run health, fast_mock presets & lifecycle, regression suites, hardening, and concurrency (default).",
    )
    mode_group.add_argument(
        "--live-mcp",
        action="store_true",
        help="Run the full fast_mock suite PLUS end-to-end live SIXT Stage MCP + live World APIs lifecycle.",
    )
    args = parser.parse_args(argv)
    run_live = bool(args.live_mcp)

    httpd = create_server("127.0.0.1", 0)
    port = int(httpd.server_address[1])
    base_url = f"http://127.0.0.1:{port}"
    server_thread = threading.Thread(target=httpd.serve_forever, name="v1-test-httpd", daemon=True)
    server_thread.start()

    print(f"SIXT Sixth Sense v1 Contract Test Server listening on {base_url}")
    print(f"Mode: {'FULL (--live-mcp)' if run_live else 'FAST-MOCK ONLY (--fast-mock-only)'}")

    client = TestHTTPClient(base_url)
    suite_t0 = time.perf_counter()
    try:
        run_contract_validator_parity_check(client)
        run_health_and_warmup(client)
        run_fast_mock_presets_and_custom(client)
        run_agent_memories_tests(client)
        run_fast_mock_full_lifecycle(client)
        run_voice_confirm_test(client)
        run_knock_to_share_tests(client)
        run_heal_regression_tests(client)
        run_negative_and_edge_cases(client)
        run_http_hardening_tests(client)
        run_concurrent_4_device_test(base_url)
        run_car_search_fast_mock_tests(client)
        run_audit_regression_tests(client)
        run_copilot_voice_and_transcribe_tests(client)
        if run_live:
            run_live_mcp_lifecycle(client)
            run_live_car_search_test(client)

        active = sessions.list_active_reservations()
        assert len(active) == 0, f"Active reservations remaining at exit: {active}"

        total_s = time.perf_counter() - suite_t0
        print(f"\nALL TESTS PASSED in {total_s:.2f}s (0 orphaned reservations).")
        return 0
    except AssertionError as exc:
        print(f"\n[FAIL] Assertion failed: {exc}", file=sys.stderr)
        traceback.print_exc()
        return 1
    except Exception as exc:
        print(f"\n[ERROR] Unexpected exception: {exc}", file=sys.stderr)
        traceback.print_exc()
        return 1
    finally:
        httpd.shutdown()
        httpd.server_close()


if __name__ == "__main__":
    raise SystemExit(main())
