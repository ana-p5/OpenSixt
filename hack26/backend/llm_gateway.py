"""SIXT LLM Gateway client (OpenAI-compatible) with rate-limit guard & graceful fallback."""

from __future__ import annotations

import base64
import http.client
import json
import math
import struct
import threading
import time
import urllib.error
import urllib.request
from collections import deque
from typing import Any, Deque, Dict, List, Optional

from .config import settings
from .event_bus import event_bus


class LLMGatewayError(RuntimeError):
    pass


def _redact_secret(text: str) -> str:
    msg = str(text or "")
    key = settings.llm_gw_api_key
    if key and key in msg:
        msg = msg.replace(key, "[REDACTED]")
    return msg


class LLMGatewayClient:
    """Calls https://llm.orange.sixt.com/v1/chat/completions with built-in 60 req/min guard."""

    def __init__(self, max_rpm: int = 48) -> None:
        self._lock = threading.Lock()
        self._timestamps: Deque[float] = deque()
        self._max_rpm = max_rpm

    def _throttle(self) -> None:
        wait = 0.0
        with self._lock:
            now = time.time()
            while self._timestamps and now - self._timestamps[0] > 60.0:
                self._timestamps.popleft()
            if len(self._timestamps) >= self._max_rpm:
                wait = min(max(0.0, 60.0 - (now - self._timestamps[0]) + 0.25), 5.0)
        if wait > 0:
            time.sleep(wait)
        with self._lock:
            now = time.time()
            while self._timestamps and now - self._timestamps[0] > 60.0:
                self._timestamps.popleft()
            self._timestamps.append(now)

    def chat(
        self,
        messages: List[Dict[str, Any]],
        model: Optional[str] = None,
        temperature: Optional[float] = None,
        max_tokens: int = 1200,
        json_mode: bool = False,
        response_format: Optional[Dict[str, Any]] = None,
        timeout: int = 45,
        required: bool = False,
    ) -> Optional[str]:
        """Calls the SIXT LLM Gateway.

        When required=True, raises LLMGatewayError if the API key is missing,
        the gateway fails, or the response is empty (no silent fallback).
        """
        if not settings.has_llm_key:
            if required:
                raise LLMGatewayError("LLM_GW_API_KEY is not configured; SIXT LLM Gateway is required")
            return None

        chosen_model = model or settings.llm_model
        self._throttle()

        url = f"{settings.llm_gw_base_url}/chat/completions"
        payload: Dict[str, Any] = {
            "model": chosen_model,
            "messages": messages,
            "max_tokens": max_tokens,
        }
        if temperature is not None:
            payload["temperature"] = temperature
        if response_format is not None:
            payload["response_format"] = response_format
        elif json_mode:
            payload["response_format"] = {"type": "json_object"}

        def _do_request(req_payload: Dict[str, Any]) -> Dict[str, Any]:
            req = urllib.request.Request(
                url,
                data=json.dumps(req_payload).encode("utf-8"),
                headers={
                    "Content-Type": "application/json",
                    "Authorization": f"Bearer {settings.llm_gw_api_key}",
                    "User-Agent": "sixt-sixth-sense/1.0",
                },
                method="POST",
            )
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                raw = resp.read().decode("utf-8", errors="replace")
                return json.loads(raw)

        started = time.time()
        try:
            try:
                data = _do_request(payload)
            except urllib.error.HTTPError as http_exc:
                err_body = ""
                try:
                    err_body = http_exc.read().decode("utf-8", errors="replace")
                except Exception:
                    err_body = str(http_exc.reason or "")
                # Some Vertex/Claude models on the gateway reject `temperature` with HTTP 400
                if http_exc.code == 400 and "temperature" in payload and "temperature" in err_body.lower():
                    retry_payload = dict(payload)
                    retry_payload.pop("temperature", None)
                    data = _do_request(retry_payload)
                else:
                    raise LLMGatewayError(
                        f"SIXT LLM Gateway HTTP {http_exc.code}: {_redact_secret(err_body[:400])}"
                    ) from http_exc

            choices = data.get("choices") or []
            first_choice = choices[0] if isinstance(choices, list) and choices and isinstance(choices[0], dict) else {}
            content = (first_choice.get("message") or {}).get("content", "")
            elapsed_ms = int((time.time() - started) * 1000)
            event_bus.emit(
                "llm_call",
                {
                    "model": chosen_model,
                    "status": "ok",
                    "latency_ms": elapsed_ms,
                    "usage": data.get("usage", {}),
                },
            )
            if isinstance(content, str) and content.strip():
                return content
            if required:
                raise LLMGatewayError(f"SIXT LLM Gateway returned empty content (model={chosen_model})")
            return None
        except (
            LLMGatewayError,
            urllib.error.URLError,
            urllib.error.HTTPError,
            http.client.HTTPException,
            TimeoutError,
            OSError,
            json.JSONDecodeError,
            ValueError,
        ) as exc:
            elapsed_ms = int((time.time() - started) * 1000)
            safe_err = _redact_secret(str(exc))
            event_bus.emit(
                "llm_call",
                {
                    "model": chosen_model,
                    "status": "error" if required else "fallback",
                    "latency_ms": elapsed_ms,
                    "error": safe_err,
                },
            )
            if required:
                if isinstance(exc, LLMGatewayError):
                    raise
                raise LLMGatewayError(f"SIXT LLM Gateway request failed: {safe_err}") from exc
            return None

    def chat_json(
        self,
        messages: List[Dict[str, Any]],
        model: Optional[str] = None,
        temperature: Optional[float] = None,
        max_tokens: int = 1400,
        json_schema: Optional[Dict[str, Any]] = None,
        required: bool = False,
        timeout: int = 45,
    ) -> Optional[Dict[str, Any]]:
        rf: Optional[Dict[str, Any]] = None
        if json_schema is not None:
            rf = {"type": "json_schema", "json_schema": json_schema}
        raw = self.chat(
            messages=messages,
            model=model,
            temperature=temperature,
            max_tokens=max_tokens,
            json_mode=(rf is None),
            response_format=rf,
            timeout=timeout,
            required=required,
        )
        if not raw:
            if required:
                raise LLMGatewayError("SIXT LLM Gateway returned empty JSON response")
            return None
        cleaned = raw.strip()
        if cleaned.startswith("```"):
            lines = cleaned.splitlines()
            if len(lines) >= 2:
                cleaned = "\n".join(lines[1:-1] if lines[-1].strip().startswith("```") else lines[1:])
        parsed: Any = None
        try:
            parsed = json.loads(cleaned)
        except json.JSONDecodeError:
            start = cleaned.find("{")
            end = cleaned.rfind("}")
            if start != -1 and end != -1 and end > start:
                try:
                    parsed = json.loads(cleaned[start : end + 1])
                except json.JSONDecodeError:
                    parsed = None
        if isinstance(parsed, dict):
            return parsed
        if required:
            raise LLMGatewayError(f"SIXT LLM Gateway did not return a valid JSON object: {cleaned[:240]}")
        return None

    def _post_chat_completions(
        self,
        payload: Dict[str, Any],
        timeout: float = 30.0,
    ) -> Dict[str, Any]:
        """Executes a single POST /chat/completions request with temperature-400 retry."""
        url = f"{settings.llm_gw_base_url}/chat/completions"

        def _do_request(req_payload: Dict[str, Any]) -> Dict[str, Any]:
            req = urllib.request.Request(
                url,
                data=json.dumps(req_payload).encode("utf-8"),
                headers={
                    "Content-Type": "application/json",
                    "Authorization": f"Bearer {settings.llm_gw_api_key}",
                    "User-Agent": "sixt-sixth-sense/1.0",
                },
                method="POST",
            )
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                raw = resp.read().decode("utf-8", errors="replace")
                return json.loads(raw)

        try:
            return _do_request(payload)
        except urllib.error.HTTPError as http_exc:
            err_body = ""
            try:
                err_body = http_exc.read().decode("utf-8", errors="replace")
            except Exception:
                err_body = str(http_exc.reason or "")
            if http_exc.code == 400 and "temperature" in payload and "temperature" in err_body.lower():
                retry_payload = dict(payload)
                retry_payload.pop("temperature", None)
                return _do_request(retry_payload)
            raise LLMGatewayError(
                f"SIXT LLM Gateway HTTP {http_exc.code}: {_redact_secret(err_body[:400])}"
            ) from http_exc

    @staticmethod
    def _extract_message_text(content: Any) -> str:
        if isinstance(content, str):
            return content
        if isinstance(content, list):
            parts: List[str] = []
            for block in content:
                if isinstance(block, str):
                    parts.append(block)
                elif isinstance(block, dict):
                    txt = block.get("text")
                    if isinstance(txt, str):
                        parts.append(txt)
            return "".join(parts)
        return ""

    def chat_tools(
        self,
        messages: List[Dict[str, Any]],
        tools: List[Dict[str, Any]],
        model: Optional[str] = None,
        tool_choice: str = "auto",
        temperature: float = 0.25,
        max_tokens: int = 600,
        timeout: float = 30.0,
    ) -> Optional[Dict[str, Any]]:
        """Calls /chat/completions with OpenAI-compatible tool calling and automatic fallback."""
        if not settings.has_llm_key:
            return None

        primary_model = (model or settings.llm_model or "claude-haiku-5.5").strip()
        fallback_model = "azure/gpt-4.1-mini"
        candidate_models = [primary_model]
        if primary_model != fallback_model:
            candidate_models.append(fallback_model)

        for idx, chosen_model in enumerate(candidate_models):
            self._throttle()
            payload: Dict[str, Any] = {
                "model": chosen_model,
                "messages": messages,
                "max_tokens": max_tokens,
                "temperature": temperature,
            }
            if tools:
                payload["tools"] = tools
                payload["tool_choice"] = tool_choice

            started = time.time()
            try:
                data = self._post_chat_completions(payload, timeout=timeout)
                choices = data.get("choices") or []
                first_choice = choices[0] if isinstance(choices, list) and choices and isinstance(choices[0], dict) else {}
                raw_msg = first_choice.get("message")
                if not isinstance(raw_msg, dict):
                    raise LLMGatewayError(f"SIXT LLM Gateway returned no assistant message (model={chosen_model})")

                text_content = self._extract_message_text(raw_msg.get("content"))
                raw_tool_calls = raw_msg.get("tool_calls")
                tool_calls = raw_tool_calls if isinstance(raw_tool_calls, list) and raw_tool_calls else []

                if not text_content.strip() and not tool_calls:
                    raise LLMGatewayError(f"SIXT LLM Gateway returned empty tool message (model={chosen_model})")

                normalized_msg: Dict[str, Any] = {
                    "role": str(raw_msg.get("role") or "assistant"),
                    "content": text_content,
                }
                if tool_calls:
                    normalized_msg["tool_calls"] = tool_calls

                elapsed_ms = int((time.time() - started) * 1000)
                event_bus.emit(
                    "llm_call",
                    {
                        "operation": "chat_tools",
                        "model": chosen_model,
                        "fallback_used": idx > 0,
                        "status": "ok",
                        "latency_ms": elapsed_ms,
                        "tool_calls_count": len(tool_calls),
                        "usage": data.get("usage", {}),
                    },
                )
                return normalized_msg
            except (
                LLMGatewayError,
                urllib.error.URLError,
                urllib.error.HTTPError,
                http.client.HTTPException,
                TimeoutError,
                OSError,
                json.JSONDecodeError,
                ValueError,
            ) as exc:
                elapsed_ms = int((time.time() - started) * 1000)
                safe_err = _redact_secret(str(exc))
                event_bus.emit(
                    "llm_call",
                    {
                        "operation": "chat_tools",
                        "model": chosen_model,
                        "fallback_used": idx > 0,
                        "status": "fallback",
                        "latency_ms": elapsed_ms,
                        "error": safe_err,
                    },
                )
                continue

        return None

    @staticmethod
    def _is_silent_wav(raw_b64: str, audio_format: str) -> bool:
        """Detects pure silence / dead-mic PCM16 WAV payloads in <1ms to prevent STT hallucinations."""
        if audio_format != "wav":
            return False
        try:
            padded = raw_b64 + "=" * (-len(raw_b64) % 4)
            data = base64.b64decode(padded, validate=False)
        except Exception:
            return False
        if len(data) < 44 or data[:4] != b"RIFF" or data[8:12] != b"WAVE":
            return False
        # Parse RIFF chunks to locate fmt (PCM16) and data payload
        pos = 12
        audio_fmt = 0
        bits_per_sample = 0
        pcm_data: Optional[bytes] = None
        n = len(data)
        while pos + 8 <= n:
            chunk_id = data[pos : pos + 4]
            chunk_size = struct.unpack("<I", data[pos + 4 : pos + 8])[0]
            chunk_start = pos + 8
            chunk_end = min(n, chunk_start + chunk_size)
            if chunk_id == b"fmt " and chunk_end - chunk_start >= 16:
                audio_fmt = struct.unpack("<H", data[chunk_start : chunk_start + 2])[0]
                bits_per_sample = struct.unpack("<H", data[chunk_start + 14 : chunk_start + 16])[0]
            elif chunk_id == b"data":
                pcm_data = data[chunk_start:chunk_end]
                break
            pos = chunk_start + chunk_size + (chunk_size & 1)
        if audio_fmt != 1 or bits_per_sample != 16 or pcm_data is None:
            return False
        sample_count = len(pcm_data) // 2
        if sample_count == 0:
            return True
        # Sample up to ~4000 evenly spaced points for sub-millisecond check
        step = max(1, sample_count // 4000)
        peak = 0
        sq_sum = 0.0
        checked = 0
        for idx in range(0, sample_count, step):
            val = struct.unpack_from("<h", pcm_data, idx * 2)[0]
            aval = abs(val)
            if aval > peak:
                peak = aval
            norm = val / 32768.0
            sq_sum += norm * norm
            checked += 1
        rms = math.sqrt(sq_sum / checked) if checked else 0.0
        return peak < 80 and rms < 0.001

    def transcribe_audio(
        self,
        audio_b64: str,
        audio_format: str = "wav",
        language_hint: str = "",
        model: str = "vertex_ai/gemini-3.1-flash-lite",
        timeout: float = 25.0,
    ) -> str:
        """Transcribes spoken English/German audio via Vertex Gemini input_audio on the SIXT LLM Gateway."""
        if not settings.has_llm_key:
            return ""
        raw_b64 = str(audio_b64 or "").strip()
        if not raw_b64:
            return ""
        if raw_b64.startswith("data:") and "," in raw_b64:
            raw_b64 = raw_b64.split(",", 1)[1].strip()
        if not raw_b64:
            return ""

        fmt = (audio_format or "wav").strip().lower().lstrip(".") or "wav"
        if self._is_silent_wav(raw_b64, fmt):
            event_bus.emit(
                "llm_call",
                {
                    "operation": "transcribe_audio",
                    "model": "local_silence_gate",
                    "status": "ok",
                    "latency_ms": 0,
                    "result": "[NO_SPEECH]",
                },
            )
            return ""

        hint = (language_hint or "").strip()
        sys_prompt = (
            "You are a verbatim speech-to-text transcriber for English and German speech. "
            "Output ONLY the exact spoken words in the language spoken, with zero commentary, "
            "zero labels, zero quotes, and zero formatting. "
            "NEVER invent, guess, or hallucinate words when there is no clear human speech. "
            "If the audio is silent, background noise only, or completely unintelligible, "
            "reply with the exact string [NO_SPEECH] and nothing else."
        )
        if hint:
            sys_prompt += f" Preferred language hint: {hint}."

        messages: List[Dict[str, Any]] = [
            {"role": "system", "content": sys_prompt},
            {
                "role": "user",
                "content": [
                    {"type": "text", "text": "Transcribe the spoken speech verbatim."},
                    {"type": "input_audio", "input_audio": {"data": raw_b64, "format": fmt}},
                ],
            },
        ]

        primary_model = (model or "vertex_ai/gemini-3.1-flash-lite").strip()
        fallback_model = "vertex_ai/gemini-2.5-flash"
        candidate_models = [primary_model]
        if primary_model != fallback_model:
            candidate_models.append(fallback_model)

        for idx, chosen_model in enumerate(candidate_models):
            self._throttle()
            payload: Dict[str, Any] = {
                "model": chosen_model,
                "messages": messages,
                "max_tokens": 300,
                "temperature": 0.0,
            }
            started = time.time()
            try:
                data = self._post_chat_completions(payload, timeout=timeout)
                choices = data.get("choices") or []
                first_choice = choices[0] if isinstance(choices, list) and choices and isinstance(choices[0], dict) else {}
                raw_msg = first_choice.get("message") or {}
                text = self._extract_message_text(raw_msg.get("content")).strip()
                elapsed_ms = int((time.time() - started) * 1000)
                event_bus.emit(
                    "llm_call",
                    {
                        "operation": "transcribe_audio",
                        "model": chosen_model,
                        "fallback_used": idx > 0,
                        "status": "ok",
                        "latency_ms": elapsed_ms,
                        "usage": data.get("usage", {}),
                    },
                )
                cleaned = text.strip().strip('"').strip("'").strip()
                if not cleaned:
                    return ""
                low = cleaned.lower()
                if low == "[no_speech]" or low == "no_speech" or "[no_speech]" in low:
                    return ""
                return cleaned
            except (
                LLMGatewayError,
                urllib.error.URLError,
                urllib.error.HTTPError,
                http.client.HTTPException,
                TimeoutError,
                OSError,
                json.JSONDecodeError,
                ValueError,
            ) as exc:
                elapsed_ms = int((time.time() - started) * 1000)
                safe_err = _redact_secret(str(exc))
                event_bus.emit(
                    "llm_call",
                    {
                        "operation": "transcribe_audio",
                        "model": chosen_model,
                        "fallback_used": idx > 0,
                        "status": "fallback",
                        "latency_ms": elapsed_ms,
                        "error": safe_err,
                    },
                )
                continue

        return ""


llm_client = LLMGatewayClient()
