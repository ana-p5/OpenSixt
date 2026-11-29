"""Thread-safe Server-Sent Events (SSE) & trace event bus for live UI streaming."""

from __future__ import annotations

import json
import queue
import threading
import time
from collections import deque
from typing import Any, Deque, Dict, List


class EventBus:
    """Broadcasts MCP calls, privacy firewall tokens, and agent state updates."""

    def __init__(self, max_history: int = 250) -> None:
        self._lock = threading.Lock()
        self._subscribers: List[queue.Queue[Dict[str, Any]]] = []
        self._history: Deque[Dict[str, Any]] = deque(maxlen=max_history)
        self._seq = 0

    def emit(self, event_type: str, data: Dict[str, Any]) -> Dict[str, Any]:
        with self._lock:
            self._seq += 1
            event = {
                "id": self._seq,
                "ts": time.time(),
                "type": event_type,
                "data": data,
            }
            self._history.append(event)
            dead: List[queue.Queue[Dict[str, Any]]] = []
            for q in self._subscribers:
                try:
                    q.put_nowait(event)
                except queue.Full:
                    dead.append(q)
            for q in dead:
                self._subscribers.remove(q)
            return event

    def subscribe(self) -> queue.Queue[Dict[str, Any]]:
        q: queue.Queue[Dict[str, Any]] = queue.Queue(maxsize=200)
        with self._lock:
            self._subscribers.append(q)
        return q

    def unsubscribe(self, q: queue.Queue[Dict[str, Any]]) -> None:
        with self._lock:
            if q in self._subscribers:
                self._subscribers.remove(q)

    def recent(self, limit: int = 80) -> List[Dict[str, Any]]:
        with self._lock:
            items = list(self._history)
        return items[-limit:]

    def clear(self) -> None:
        with self._lock:
            self._history.clear()

    @staticmethod
    def format_sse(event: Dict[str, Any]) -> bytes:
        payload = json.dumps(event, default=str)
        return f"id: {event['id']}\nevent: {event['type']}\ndata: {payload}\n\n".encode("utf-8")


event_bus = EventBus()
