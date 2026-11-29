"""SIXT Sixth Sense HarmonyOS NEXT v1 HTTP Server (Python 3.13 stdlib, zero external deps).

Serves ONLY the strictly-typed /v1/* JSON endpoints defined in contracts/api_contract.md.
"""

from __future__ import annotations

import argparse
import json
import re
import time
import traceback
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any, Dict, Optional
from urllib.parse import parse_qs, unquote, urlencode, urlparse

from .car_search import parse_car_search_query_params
from .config import settings
from .llm_gateway import LLMGatewayError
from .mcp_client import SixtMCPError
from .orchestrator import ConflictStateError, SessionNotFoundError
from .v1_router import (
    APP_VERSION,
    handle_cancel,
    handle_car_search,
    handle_confirm,
    handle_copilot,
    handle_copilot_voice,
    handle_get_trip,
    handle_heal,
    handle_health,
    handle_sense,
    handle_transcribe,
)

MAX_CONTENT_LENGTH = 5 * 1024 * 1024  # 5 MiB (accommodates <=800 KB base64 photos in SenseRequest)

_MAX_DEBUG_STR_LEN = 500
_SENSITIVE_HEADERS = frozenset(
    {
        "authorization",
        "proxy-authorization",
        "cookie",
        "set-cookie",
        "x-api-key",
        "api-key",
        "x-auth-token",
        "x-access-token",
        "x-csrf-token",
    }
)
_SENSITIVE_EXACT_KEYS = frozenset(
    {
        "api_key",
        "apikey",
        "x-api-key",
        "x_api_key",
        "token",
        "access_token",
        "refresh_token",
        "auth_token",
        "id_token",
        "session_token",
        "bearer_token",
        "csrf_token",
        "secret",
        "password",
        "passwd",
        "pwd",
        "passphrase",
        "authorization",
        "proxy_authorization",
        "proxy-authorization",
        "cookie",
        "set_cookie",
        "set-cookie",
        "private_key",
        "credential",
        "credentials",
    }
)
_SENSITIVE_KEY_PARTS = frozenset(
    {"secret", "password", "passwd", "passphrase", "authorization", "cookie", "apikey"}
)
_RAW_SECRET_RE = re.compile(
    r'("?(?:api[_-]?key|x-api-key|token|access_token|refresh_token|auth_token|secret|password|passwd|authorization|cookie)"?\s*[:=]\s*)"([^"\\]*(?:\\.[^"\\]*)*)"',
    re.IGNORECASE,
)


class PayloadTooLargeError(ValueError):
    """Raised when an HTTP request Content-Length exceeds MAX_CONTENT_LENGTH."""


def _is_sensitive_key(key: Any) -> bool:
    """Returns True for secret/credential header or JSON keys without matching benign fields like tokens_shared/key_id."""
    k = str(key).strip().lower()
    if k in _SENSITIVE_HEADERS or k in _SENSITIVE_EXACT_KEYS:
        return True
    parts = [p for p in re.split(r"[^a-z0-9]+", k) if p]
    if any(p in _SENSITIVE_KEY_PARTS for p in parts):
        return True
    if "token" in parts:
        return True
    if "api" in parts and "key" in parts:
        return True
    if "private" in parts and "key" in parts:
        return True
    return False


def _normalize_v1_path(path: str) -> str:
    """Normalize trailing slashes on /v1/* routes while preserving '/' and non-/v1 paths."""
    if path.startswith("/v1/") and path.endswith("/"):
        normalized = path.rstrip("/")
        return normalized or "/"
    return path


def _redact_path_for_debug(raw_path: str) -> str:
    parsed = urlparse(raw_path)
    if not parsed.query:
        return raw_path
    qs = parse_qs(parsed.query, keep_blank_values=True)
    redacted_pairs = []
    for k, vals in qs.items():
        if _is_sensitive_key(k):
            redacted_pairs.append((k, "<redacted>"))
        else:
            for v in vals:
                redacted_pairs.append((k, v))
    return f"{parsed.path}?{urlencode(redacted_pairs)}"


def _sanitize_raw_body_for_debug(raw: str) -> str:
    redacted = _RAW_SECRET_RE.sub(r'\1"<redacted>"', raw)
    if len(redacted) > _MAX_DEBUG_STR_LEN:
        return f"{redacted[:_MAX_DEBUG_STR_LEN]}... <{len(redacted)} chars total>"
    return redacted


def _sanitize_for_debug(obj: Any) -> Any:
    """Recursively redact sensitive keys and truncate oversized string values for readable logs."""
    if isinstance(obj, str):
        if len(obj) > _MAX_DEBUG_STR_LEN:
            return f"{obj[:_MAX_DEBUG_STR_LEN]}... <{len(obj)} chars total>"
        return obj
    if isinstance(obj, dict):
        return {
            k: ("<redacted>" if _is_sensitive_key(k) else _sanitize_for_debug(v))
            for k, v in obj.items()
        }
    if isinstance(obj, list):
        return [_sanitize_for_debug(v) for v in obj]
    return obj


def _format_debug_json(obj: Any, indent: str = "  ") -> str:
    rendered = json.dumps(_sanitize_for_debug(obj), ensure_ascii=False, indent=2)
    return "\n".join(f"{indent}{line}" for line in rendered.splitlines())


class SixthSenseServer(ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True
    debug: bool = False


class V1RequestHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    @property
    def _is_debug(self) -> bool:
        return bool(getattr(self.server, "debug", False))

    def log_message(self, format: str, *args: Any) -> None:
        print(f"[SIXT-v1] {self.address_string()} - {format % args}", flush=True)

    def log_request(self, code: int | str = "-", size: int | str = "-") -> None:
        if isinstance(code, HTTPStatus):
            code = code.value
        cmd = getattr(self, "command", "")
        raw_path = getattr(self, "path", "")
        ver = getattr(self, "request_version", "")
        if cmd and raw_path:
            req_line = f"{cmd} {_redact_path_for_debug(raw_path)} {ver}".strip()
        else:
            req_line = getattr(self, "requestline", "")
        self.log_message('"%s" %s %s', req_line, str(code), str(size))

    def _debug_log_request(
        self,
        *,
        query_params: Dict[str, Any],
        path_params: Optional[Dict[str, str]] = None,
        body: Any = None,
        raw_body: Optional[str] = None,
    ) -> None:
        if not self._is_debug:
            return
        headers = {
            k: ("<redacted>" if _is_sensitive_key(k) else v)
            for k, v in self.headers.items()
        }
        safe_path = _redact_path_for_debug(self.path)
        safe_query = _sanitize_for_debug(query_params)
        lines = [
            f"[SIXT-v1 DEBUG] >>> {self.command} {safe_path} (from {self.client_address[0]}:{self.client_address[1]})",
            f"  headers:      {json.dumps(headers, ensure_ascii=False)}",
            f"  query_params: {json.dumps(safe_query, ensure_ascii=False)}",
        ]
        if path_params:
            lines.append(f"  path_params:  {json.dumps(_sanitize_for_debug(path_params), ensure_ascii=False)}")
        if body is not None:
            lines.append("  body:")
            lines.append(_format_debug_json(body, indent="    "))
        elif raw_body is not None:
            preview = _sanitize_raw_body_for_debug(raw_body)
            lines.append(f"  raw_body:     {preview!r}")
        print("\n".join(lines), flush=True)

    def _debug_log_response(self, status: int, data: Optional[Dict[str, Any]] = None) -> None:
        if not self._is_debug:
            return
        t0 = getattr(self, "_req_start", None)
        elapsed = f" ({(time.perf_counter() - t0) * 1000.0:.1f}ms)" if t0 is not None else ""
        try:
            phrase = HTTPStatus(status).phrase
        except ValueError:
            phrase = ""
        safe_path = _redact_path_for_debug(self.path)
        lines = [f"[SIXT-v1 DEBUG] <<< {status} {phrase}{elapsed} {self.command} {safe_path}"]
        if data is not None:
            lines.append("  response:")
            lines.append(_format_debug_json(data, indent="    "))
        print("\n".join(lines), flush=True)

    def _send_cors_headers(self) -> None:
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "Content-Type")

    def do_OPTIONS(self) -> None:
        self._req_start = time.perf_counter()
        parsed = urlparse(self.path)
        self._debug_log_request(query_params=parse_qs(parsed.query, keep_blank_values=True))
        try:
            self.send_response(HTTPStatus.NO_CONTENT)
            self._send_cors_headers()
            self.send_header("Content-Length", "0")
            self.end_headers()
            self._debug_log_response(HTTPStatus.NO_CONTENT)
        except (BrokenPipeError, ConnectionResetError):
            self.close_connection = True

    def _send_json(self, data: Dict[str, Any], status: int = HTTPStatus.OK) -> None:
        body = json.dumps(data, ensure_ascii=False, allow_nan=False).encode("utf-8")
        try:
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self._send_cors_headers()
            if self.close_connection:
                self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(body)
            self._debug_log_response(int(status), data)
        except (BrokenPipeError, ConnectionResetError):
            self.close_connection = True

    def _read_raw_body(self) -> str:
        raw_values = self.headers.get_all("Content-Length") or []
        if not raw_values:
            return ""
        cleaned_values = [v.strip() for v in raw_values]
        if len(set(cleaned_values)) > 1:
            self.close_connection = True
            raise ValueError("Conflicting Content-Length headers")
        raw_len = cleaned_values[0]
        if not raw_len:
            return ""
        try:
            length = int(raw_len)
        except ValueError as exc:
            self.close_connection = True
            raise ValueError("Invalid Content-Length header") from exc
        if length < 0:
            self.close_connection = True
            raise ValueError("Invalid Content-Length header: must be non-negative")
        if length > MAX_CONTENT_LENGTH:
            self.close_connection = True
            raise PayloadTooLargeError(
                f"Request body too large ({length} bytes; maximum allowed is {MAX_CONTENT_LENGTH} bytes)"
            )
        if length == 0:
            return ""
        return self.rfile.read(length).decode("utf-8", errors="replace")

    def _parse_json_body(self, raw: str) -> Dict[str, Any]:
        if not raw.strip():
            return {}
        parsed = json.loads(raw)
        if not isinstance(parsed, dict):
            raise ValueError("JSON body must be an object")
        return parsed

    def do_GET(self) -> None:
        self._req_start = time.perf_counter()
        parsed = urlparse(self.path)
        path = _normalize_v1_path(parsed.path)
        query_params = parse_qs(parsed.query, keep_blank_values=True)
        path_params: Dict[str, str] = {}
        raw_sid = ""
        if path.startswith("/v1/trip/"):
            raw_sid = unquote(path[len("/v1/trip/") :])
            path_params["session_id"] = raw_sid

        self._debug_log_request(query_params=query_params, path_params=path_params or None)

        try:
            if path == "/v1/health":
                self._send_json(handle_health())
                return

            if path == "/v1/cars":
                self._send_json(handle_car_search(parse_car_search_query_params(query_params)))
                return

            if path.startswith("/v1/trip/"):
                self._send_json(handle_get_trip(raw_sid))
                return

            self._send_json({"error": f"Unknown route: {path}"}, status=HTTPStatus.NOT_FOUND)
        except (SessionNotFoundError, LookupError) as exc:
            self._send_json({"error": str(exc)}, status=HTTPStatus.NOT_FOUND)
        except ConflictStateError as exc:
            self._send_json({"error": str(exc)}, status=HTTPStatus.CONFLICT)
        except ValueError as exc:
            self._send_json({"error": str(exc)}, status=HTTPStatus.BAD_REQUEST)
        except (SixtMCPError, LLMGatewayError) as exc:
            self._send_json({"error": str(exc)}, status=HTTPStatus.BAD_GATEWAY)
        except (BrokenPipeError, ConnectionResetError):
            self.close_connection = True
        except Exception as exc:
            traceback.print_exc()
            self._send_json({"error": f"Internal error: {exc}"}, status=HTTPStatus.INTERNAL_SERVER_ERROR)

    def do_POST(self) -> None:
        self._req_start = time.perf_counter()
        parsed = urlparse(self.path)
        path = _normalize_v1_path(parsed.path)
        query_params = parse_qs(parsed.query, keep_blank_values=True)

        raw = ""
        try:
            raw = self._read_raw_body()
            body = self._parse_json_body(raw)
        except (BrokenPipeError, ConnectionResetError):
            self.close_connection = True
            return
        except PayloadTooLargeError as exc:
            self.close_connection = True
            self._debug_log_request(query_params=query_params)
            self._send_json({"error": str(exc)}, status=HTTPStatus.REQUEST_ENTITY_TOO_LARGE)
            return
        except json.JSONDecodeError as exc:
            self._debug_log_request(query_params=query_params, raw_body=raw)
            self._send_json({"error": f"Invalid JSON body: {exc}"}, status=HTTPStatus.BAD_REQUEST)
            return
        except ValueError as exc:
            self._debug_log_request(query_params=query_params, raw_body=raw)
            self._send_json({"error": str(exc)}, status=HTTPStatus.BAD_REQUEST)
            return

        self._debug_log_request(query_params=query_params, body=body)

        try:
            if path == "/v1/sense":
                self._send_json(handle_sense(body))
                return
            if path == "/v1/copilot":
                self._send_json(handle_copilot(body))
                return
            if path == "/v1/copilot/voice":
                self._send_json(handle_copilot_voice(body))
                return
            if path == "/v1/transcribe":
                self._send_json(handle_transcribe(body))
                return
            if path == "/v1/confirm":
                self._send_json(handle_confirm(body))
                return
            if path == "/v1/heal":
                self._send_json(handle_heal(body))
                return
            if path == "/v1/cancel":
                self._send_json(handle_cancel(body))
                return
            if path == "/v1/cars/search":
                self._send_json(handle_car_search(body))
                return

            self._send_json({"error": f"Unknown route: {path}"}, status=HTTPStatus.NOT_FOUND)
        except ConflictStateError as exc:
            self._send_json({"error": str(exc)}, status=HTTPStatus.CONFLICT)
        except (SessionNotFoundError, LookupError) as exc:
            self._send_json({"error": str(exc)}, status=HTTPStatus.NOT_FOUND)
        except (KeyError, ValueError, json.JSONDecodeError) as exc:
            self._send_json({"error": str(exc)}, status=HTTPStatus.BAD_REQUEST)
        except (SixtMCPError, LLMGatewayError) as exc:
            self._send_json({"error": str(exc)}, status=HTTPStatus.BAD_GATEWAY)
        except (BrokenPipeError, ConnectionResetError):
            self.close_connection = True
        except Exception as exc:
            traceback.print_exc()
            self._send_json({"error": f"Internal error: {exc}"}, status=HTTPStatus.INTERNAL_SERVER_ERROR)


def create_server(
    host: str | None = None,
    port: int | None = None,
    debug: bool | None = None,
) -> SixthSenseServer:
    addr = (host if host is not None else settings.host, port if port is not None else settings.port)
    srv = SixthSenseServer(addr, V1RequestHandler)
    srv.debug = settings.debug if debug is None else bool(debug)
    return srv


def _parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="SIXT Sixth Sense HarmonyOS NEXT v1 HTTP Server")
    parser.add_argument(
        "-d",
        "--debug",
        action="store_true",
        default=settings.debug,
        help="Log HTTP request headers, query/path params, bodies, and responses",
    )
    return parser.parse_args(argv)


def run_server(argv: list[str] | None = None) -> None:
    args = _parse_args(argv)
    httpd = create_server(debug=args.debug)
    print(f"SIXT Sixth Sense HarmonyOS v{APP_VERSION} running at http://{settings.host}:{settings.port}", flush=True)
    print(f"SIXT Stage MCP: {settings.sixt_mcp_url}", flush=True)
    print(
        f"SIXT LLM Gateway: {'CONFIGURED (' + settings.llm_model + ')' if settings.has_llm_key else 'On-Device Fallback (set LLM_GW_API_KEY in .env)'}",
        flush=True,
    )
    if httpd.debug:
        print("Debug logging: ENABLED (request headers, params, bodies, and responses)", flush=True)
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        print("\nShutting down SIXT Sixth Sense v1...", flush=True)
    finally:
        httpd.server_close()


if __name__ == "__main__":
    run_server()
