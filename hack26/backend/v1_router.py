"""Strict HarmonyOS NEXT v1 API router for SIXT Sixth Sense.

Implements ONLY the strictly-typed /v1/* endpoints defined in contracts/api_contract.md:
- GET  /v1/health
- POST /v1/sense
- POST /v1/copilot
- POST /v1/copilot/voice
- POST /v1/transcribe
- POST /v1/confirm
- POST /v1/heal
- POST /v1/cancel
- GET  /v1/trip/{session_id}
- POST /v1/cars/search (and GET /v1/cars query-param alias)
"""

from __future__ import annotations

from typing import Any, Dict

from .car_search import search_cars
from .config import settings
from .copilot_agent import run_copilot_turn
from .llm_gateway import llm_client
from .mcp_client import mcp_client
from .orchestrator import (
    ConflictStateError,
    SessionNotFoundError,
    cancel_confirm,
    cancel_preview,
    configure_trip,
    confirm_booking,
    copilot_converse,
    sessions,
    swap_offer,
    trigger_self_heal_v1,
)
from .v1_harmony_intake import (
    create_fast_mock_session,
    stage_live_harmony_session,
    validate_sense_request,
)
from .v1_serializer import serialize_trip_state

APP_VERSION = "1.0.0"

_VALID_HEAL_TRIGGERS = ("flight_delay", "traffic_jam", "weather_alert", "geofence_arrival")


def _require_session_id(body: Dict[str, Any]) -> str:
    if not isinstance(body, dict):
        raise ValueError("Request body must be a JSON object")
    sid = body.get("session_id")
    if not isinstance(sid, str) or not sid.strip():
        raise ValueError("Missing or empty session_id")
    return sid.strip()


def _optional_str(body: Dict[str, Any], key: str) -> str:
    if not isinstance(body, dict):
        raise ValueError("Request body must be a JSON object")
    val = body.get(key, "")
    if val is None:
        return ""
    if not isinstance(val, str):
        raise ValueError(f"{key} must be a string")
    return val.strip()


def _optional_bool(body: Dict[str, Any], key: str, default: bool) -> bool:
    if not isinstance(body, dict):
        raise ValueError("Request body must be a JSON object")
    if key not in body:
        return default
    val = body[key]
    if not isinstance(val, bool):
        raise ValueError(f"{key} must be a boolean")
    return val


def handle_health() -> Dict[str, Any]:
    """GET /v1/health -> HealthResponse (fast, cached reachability check <= 3s)."""
    return {
        "ok": True,
        "version": APP_VERSION,
        "mcp_live": bool(mcp_client.check_reachable(timeout=3)),
        "llm_live": bool(settings.has_llm_key),
    }


def handle_sense(body: Dict[str, Any]) -> Dict[str, Any]:
    """POST /v1/sense -> TripState (fast_mock <50ms or live SIXT Stage Steps 1-9)."""
    req = validate_sense_request(body)
    if req["fast_mock"]:
        session = create_fast_mock_session(req)
    else:
        session = stage_live_harmony_session(req)
    with sessions.lock_for(session["session_id"]):
        return serialize_trip_state(session)


def handle_copilot(body: Dict[str, Any]) -> Dict[str, Any]:
    """POST /v1/copilot -> TripState (unified structured UI/Widget/Knock-to-Share + voice/text)."""
    sid = _require_session_id(body)
    message = _optional_str(body, "message")
    swap_offer_id = _optional_str(body, "swap_offer_id")
    add_addon_code = _optional_str(body, "add_addon_code")
    remove_addon_code = _optional_str(body, "remove_addon_code")
    protection_id = _optional_str(body, "protection_id")
    mileage_plan_number = _optional_str(body, "mileage_plan_number")

    if add_addon_code and add_addon_code.upper() == "AD":
        add_addon_code = "AD"

    has_structured = any((swap_offer_id, add_addon_code, remove_addon_code, protection_id, mileage_plan_number))
    if not has_structured and not message:
        raise ValueError("Copilot request requires a message or at least one structured action")

    is_knock_share_ad_only = (
        add_addon_code == "AD"
        and not swap_offer_id
        and not remove_addon_code
        and not protection_id
        and not mileage_plan_number
    )

    s = sessions.get(sid)
    if not s:
        raise SessionNotFoundError("Unknown session_id")

    with sessions.lock_for(sid):
        s = sessions.get(sid)
        if not s:
            raise SessionNotFoundError("Unknown session_id")
        if s.get("status") == "cancelled":
            raise ConflictStateError("Reservation has already been cancelled")
        if s.get("status") == "confirmed" and has_structured and not is_knock_share_ad_only:
            raise ConflictStateError("Cannot modify a confirmed reservation")

        # 1. Vehicle swap
        if swap_offer_id:
            s = swap_offer(sid, swap_offer_id)

        # 2. Structured trip configuration (mileage, protection, add-ons incl. Knock-to-Share "AD")
        if any((mileage_plan_number, protection_id, add_addon_code, remove_addon_code)):
            s = configure_trip(
                sid,
                mileage_plan_number=mileage_plan_number or None,
                protection_id=protection_id or None,
                add_charge_code=add_addon_code or None,
                remove_charge_code=remove_addon_code or None,
            )

        # 3. Voice / text transcript (including voice confirm delegation)
        if message:
            s = copilot_converse(sid, message)

        return serialize_trip_state(s)


def handle_copilot_voice(body: Dict[str, Any]) -> Dict[str, Any]:
    """POST /v1/copilot/voice -> {transcript, reply, actions, trip} (STT + multi-turn tool-calling Copilot)."""
    sid = _require_session_id(body)
    audio_b64 = _optional_str(body, "audio_b64")
    audio_format = _optional_str(body, "audio_format") or "wav"
    message = _optional_str(body, "message")

    s = sessions.get(sid)
    if not s:
        raise SessionNotFoundError("Unknown session_id")

    if not audio_b64 and not message:
        raise ValueError("Copilot voice request requires audio_b64 or message")

    if audio_b64:
        transcript = llm_client.transcribe_audio(audio_b64, audio_format=audio_format)
        if not transcript:
            with sessions.lock_for(sid):
                s = sessions.get(sid)
                if not s:
                    raise SessionNotFoundError("Unknown session_id")
                return {
                    "transcript": "",
                    "reply": "I didn't catch that — try speaking a bit closer to the mic.",
                    "actions": [],
                    "trip": serialize_trip_state(s),
                }
        effective_text = transcript
    else:
        effective_text = message

    result = run_copilot_turn(sid, effective_text)
    return {
        "transcript": effective_text,
        "reply": result["reply"],
        "actions": result["actions"],
        "trip": result["trip"],
    }


def handle_transcribe(body: Dict[str, Any]) -> Dict[str, Any]:
    """POST /v1/transcribe -> {transcript} (standalone verbatim EN/DE STT via Gemini input_audio)."""
    audio_b64 = _optional_str(body, "audio_b64")
    if not audio_b64:
        raise ValueError("Missing or empty audio_b64")
    audio_format = _optional_str(body, "audio_format") or "wav"
    language_hint = _optional_str(body, "language_hint")
    transcript = llm_client.transcribe_audio(
        audio_b64,
        audio_format=audio_format,
        language_hint=language_hint,
    )
    return {"transcript": transcript}


def handle_confirm(body: Dict[str, Any]) -> Dict[str, Any]:
    """POST /v1/confirm -> TripState (strict Step-10 ConfirmBooking gate)."""
    sid = _require_session_id(body)
    sms_opt_in = _optional_bool(body, "sms_opt_in", default=True)
    with sessions.lock_for(sid):
        s = confirm_booking(sid, sms_opt_in=sms_opt_in)
        return serialize_trip_state(s)


def handle_heal(body: Dict[str, Any]) -> Dict[str, Any]:
    """POST /v1/heal -> TripState (self-healing disruption & geofence handler)."""
    sid = _require_session_id(body)
    trigger = _optional_str(body, "trigger")
    if not trigger or trigger not in _VALID_HEAL_TRIGGERS:
        raise ValueError(
            f"Invalid or missing trigger: {trigger!r}. Expected one of: {', '.join(_VALID_HEAL_TRIGGERS)}"
        )
    detail = _optional_str(body, "detail")
    with sessions.lock_for(sid):
        s = trigger_self_heal_v1(sid, trigger=trigger, detail=detail)
        return serialize_trip_state(s)


def handle_cancel(body: Dict[str, Any]) -> Dict[str, Any]:
    """POST /v1/cancel -> TripState (unified 2-step cancel: preview when confirm=false, finalize when true)."""
    sid = _require_session_id(body)
    confirm = _optional_bool(body, "confirm", default=False)
    with sessions.lock_for(sid):
        if confirm:
            s = cancel_confirm(sid)
        else:
            s = cancel_preview(sid)
        return serialize_trip_state(s)


def handle_get_trip(session_id: str) -> Dict[str, Any]:
    """GET /v1/trip/{session_id} -> TripState (thread-safe snapshot for Widget/LiveView/onContinue)."""
    if not isinstance(session_id, str):
        raise SessionNotFoundError("Unknown session_id")
    sid = session_id.strip()
    if not sid or "/" in sid or "\\" in sid or "\x00" in sid or ".." in sid or sid == ".":
        raise SessionNotFoundError("Unknown session_id")
    s = sessions.get(sid)
    if not s:
        raise SessionNotFoundError("Unknown session_id")
    with sessions.lock_for(sid):
        s = sessions.get(sid)
        if not s:
            raise SessionNotFoundError("Unknown session_id")
        return serialize_trip_state(s)


def handle_car_search(body: Dict[str, Any]) -> Dict[str, Any]:
    """POST /v1/cars/search or GET /v1/cars -> CarSearchResponse (direct filtered car search)."""
    return search_cars(body)
