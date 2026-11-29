"""Native Streamable HTTP MCP client for SIXT Stage (hackatum26-mcp-stage.goorange.sixt.com)."""

from __future__ import annotations

import http.client
import json
import threading
import time
import urllib.error
import urllib.request
from typing import Any, Dict, List, Optional, Tuple

from .config import settings
from .event_bus import event_bus


class SixtMCPError(RuntimeError):
    """Raised when the Sixt MCP server returns a JSON-RPC or tool error."""


class SixtMCPClient:
    """Thread-safe Streamable HTTP JSON-RPC 2.0 client for the SIXT MCP server."""

    def __init__(self, url: Optional[str] = None) -> None:
        self.url = url or settings.sixt_mcp_url
        self._req_lock = threading.Lock()
        self._init_lock = threading.RLock()
        self._req_id = 0
        self._session_id: Optional[str] = None
        self._initialized = False
        self._tools_cache: Optional[List[Dict[str, Any]]] = None
        self._connected: Optional[bool] = None
        self._last_check_ts: float = 0.0

    def _next_id(self) -> int:
        with self._req_lock:
            self._req_id += 1
            return self._req_id

    @staticmethod
    def _is_stale_session_error(exc: SixtMCPError) -> bool:
        msg = str(exc).lower()
        return any(tok in msg for tok in ("http 400", "http 404", "http 410", "session"))

    def _post_rpc(self, payload: Dict[str, Any], timeout: int = 25) -> Tuple[int, Dict[str, str], Dict[str, Any]]:
        headers = {
            "Content-Type": "application/json",
            "Accept": "application/json, text/event-stream",
            "User-Agent": "sixt-sixth-sense-mcp/1.0",
        }
        with self._init_lock:
            sid = self._session_id
        if sid:
            headers["Mcp-Session-Id"] = sid

        req = urllib.request.Request(
            self.url,
            data=json.dumps(payload).encode("utf-8"),
            headers=headers,
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                status = resp.status
                resp_headers = {k.lower(): v for k, v in resp.headers.items()}
                if "mcp-session-id" in resp_headers:
                    with self._init_lock:
                        self._session_id = resp_headers["mcp-session-id"]
                raw = resp.read().decode("utf-8", errors="replace").strip()
                parsed = self._parse_rpc_body(raw, resp_headers.get("content-type", ""))
                return status, resp_headers, parsed
        except urllib.error.HTTPError as exc:
            try:
                err_body = exc.read().decode("utf-8", errors="replace")
            except Exception:
                err_body = str(exc.reason or "")
            raise SixtMCPError(f"HTTP {exc.code}: {err_body[:400]}") from exc
        except (urllib.error.URLError, http.client.HTTPException, TimeoutError, OSError) as exc:
            with self._init_lock:
                self._connected = False
            raise SixtMCPError(f"Network error contacting Sixt MCP: {exc}") from exc

    @staticmethod
    def _parse_rpc_body(raw: str, content_type: str) -> Dict[str, Any]:
        if not raw:
            return {}
        if "text/event-stream" in (content_type or "").lower() or raw.startswith("event:") or raw.startswith("data:"):
            # Extract last JSON data payload from SSE stream
            last_obj: Dict[str, Any] = {}
            for line in raw.splitlines():
                if line.startswith("data:"):
                    chunk = line[5:].strip()
                    if chunk and chunk != "[DONE]":
                        try:
                            last_obj = json.loads(chunk)
                        except json.JSONDecodeError:
                            pass
            return last_obj
        try:
            parsed = json.loads(raw)
        except json.JSONDecodeError as exc:
            raise SixtMCPError(f"Invalid JSON from Sixt MCP: {raw[:200]}") from exc
        if not isinstance(parsed, dict):
            raise SixtMCPError(f"Unexpected JSON payload from Sixt MCP: {raw[:200]}")
        return parsed

    def initialize(self, force: bool = False, timeout: int = 25) -> Dict[str, Any]:
        with self._init_lock:
            if self._initialized and not force:
                return {"status": "already_initialized", "session_id": self._session_id}
            if force:
                self._initialized = False
                self._session_id = None
                self._tools_cache = None
            try:
                _, _, res = self._post_rpc(
                    {
                        "jsonrpc": "2.0",
                        "id": self._next_id(),
                        "method": "initialize",
                        "params": {
                            "protocolVersion": "2025-03-26",
                            "capabilities": {},
                            "clientInfo": {"name": "sixt-sixth-sense", "version": "1.0.0"},
                        },
                    },
                    timeout=timeout,
                )
            except SixtMCPError:
                self._connected = False
                raise
            if "error" in res:
                self._connected = False
                raise SixtMCPError(str(res["error"]))
            try:
                self._post_rpc({"jsonrpc": "2.0", "method": "notifications/initialized"}, timeout=timeout)
            except SixtMCPError:
                pass
            self._initialized = True
            self._connected = True
            return res.get("result", {})

    def check_reachable(self, timeout: int = 3, cache_ttl: float = 30.0) -> bool:
        with self._init_lock:
            now = time.time()
            if self._connected is not None and (now - self._last_check_ts) < cache_ttl:
                return bool(self._connected)
            try:
                self.initialize(timeout=timeout)
                self._last_check_ts = time.time()
                return True
            except SixtMCPError:
                self._connected = False
                self._last_check_ts = time.time()
                return False

    def list_tools(self) -> List[Dict[str, Any]]:
        with self._init_lock:
            if self._tools_cache is not None:
                return list(self._tools_cache)
            self.initialize()
            try:
                _, _, res = self._post_rpc(
                    {"jsonrpc": "2.0", "id": self._next_id(), "method": "tools/list", "params": {}}
                )
            except SixtMCPError as exc:
                if self._is_stale_session_error(exc):
                    self.initialize(force=True)
                    _, _, res = self._post_rpc(
                        {"jsonrpc": "2.0", "id": self._next_id(), "method": "tools/list", "params": {}}
                    )
                else:
                    raise
            if "error" in res:
                raise SixtMCPError(str(res["error"]))
            tools = res.get("result", {}).get("tools", [])
            self._tools_cache = tools
            return list(tools)

    def call_tool(self, name: str, arguments: Dict[str, Any], step_label: str = "") -> Dict[str, Any]:
        """Calls a Sixt MCP tool, parses its structured JSON payload, and streams trace events."""
        self.initialize()
        clean_args = {k: v for k, v in arguments.items() if v is not None}
        started = time.time()
        event_bus.emit(
            "mcp_call_start",
            {"tool": name, "step": step_label, "arguments": clean_args},
        )
        try:
            rpc_payload = {
                "jsonrpc": "2.0",
                "id": self._next_id(),
                "method": "tools/call",
                "params": {"name": name, "arguments": clean_args},
            }
            with self._init_lock:
                used_sid = self._session_id
            try:
                _, _, res = self._post_rpc(rpc_payload, timeout=30)
            except SixtMCPError as exc:
                if self._is_stale_session_error(exc):
                    with self._init_lock:
                        if self._session_id == used_sid:
                            self.initialize(force=True)
                        used_sid = self._session_id
                    rpc_payload["id"] = self._next_id()
                    _, _, res = self._post_rpc(rpc_payload, timeout=30)
                else:
                    raise

            if "error" in res:
                rpc_err = SixtMCPError(f"{name} RPC error: {res['error']}")
                if self._is_stale_session_error(rpc_err):
                    with self._init_lock:
                        if self._session_id == used_sid:
                            self.initialize(force=True)
                    rpc_payload["id"] = self._next_id()
                    _, _, res = self._post_rpc(rpc_payload, timeout=30)
                if "error" in res:
                    raise SixtMCPError(f"{name} RPC error: {res['error']}")

            elapsed_ms = int((time.time() - started) * 1000)
            result = res.get("result", {})
            is_error = bool(result.get("isError"))
            parsed_data = self._extract_tool_payload(result)

            event_bus.emit(
                "mcp_call_done",
                {
                    "tool": name,
                    "step": step_label,
                    "status": "error" if is_error else "ok",
                    "latency_ms": elapsed_ms,
                    "arguments": clean_args,
                    "response_preview": self._summarize_payload(parsed_data),
                },
            )
            if is_error:
                raise SixtMCPError(
                    f"{name} returned tool error: {json.dumps(parsed_data, default=str)[:500]}"
                )
            self._connected = True
            return parsed_data
        except Exception as exc:
            elapsed_ms = int((time.time() - started) * 1000)
            event_bus.emit(
                "mcp_call_done",
                {
                    "tool": name,
                    "step": step_label,
                    "status": "error",
                    "latency_ms": elapsed_ms,
                    "arguments": clean_args,
                    "error": str(exc),
                },
            )
            raise

    @staticmethod
    def _extract_tool_payload(result: Dict[str, Any]) -> Dict[str, Any]:
        if isinstance(result.get("structuredContent"), dict):
            return result["structuredContent"]
        content = result.get("content", [])
        texts: List[str] = []
        for item in content:
            if isinstance(item, dict) and item.get("type") == "text":
                texts.append(item.get("text", ""))
        joined = "\n".join(texts).strip()
        if not joined:
            return result
        try:
            parsed = json.loads(joined)
            if isinstance(parsed, dict):
                return parsed
            return {"data": parsed}
        except json.JSONDecodeError:
            return {"text": joined}

    @staticmethod
    def _summarize_payload(payload: Any) -> Any:
        raw = json.dumps(payload, default=str)
        if len(raw) <= 1200:
            return payload
        if isinstance(payload, dict):
            out: Dict[str, Any] = {}
            for k, v in payload.items():
                if isinstance(v, list):
                    out[k] = f"[{len(v)} items]"
                elif isinstance(v, str) and len(v) > 220:
                    out[k] = v[:220] + "…"
                else:
                    out[k] = v
            return out
        return raw[:1200] + "…"

    @property
    def is_connected(self) -> Optional[bool]:
        return self._connected


mcp_client = SixtMCPClient()
