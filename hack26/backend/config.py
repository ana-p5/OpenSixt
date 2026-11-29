"""Configuration and runtime settings for SIXT Sixth Sense."""

from __future__ import annotations

import os
from pathlib import Path
from typing import Dict

ROOT_DIR = Path(__file__).resolve().parent.parent
BACKEND_DIR = ROOT_DIR / "backend"


def load_dotenv(env_path: Path | None = None) -> Dict[str, str]:
    """Minimal zero-dependency .env parser."""
    path = env_path or (ROOT_DIR / ".env")
    loaded: Dict[str, str] = {}
    if not path.exists():
        return loaded
    for raw_line in path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, val = line.split("=", 1)
        key = key.strip()
        val = val.strip().strip('"').strip("'")
        if key:
            loaded[key] = val
            os.environ.setdefault(key, val)
    return loaded


load_dotenv()


class Settings:
    def __init__(self) -> None:
        self.llm_gw_api_key: str = os.environ.get("LLM_GW_API_KEY", "").strip()
        self.llm_gw_base_url: str = os.environ.get(
            "LLM_GW_BASE_URL", "https://llm.orange.sixt.com/v1"
        ).rstrip("/")
        self.llm_model: str = os.environ.get("LLM_MODEL", "claude-haiku-5.5").strip()
        self.sixt_mcp_url: str = os.environ.get(
            "SIXT_MCP_URL",
            "https://hackatum26-mcp-stage.goorange.sixt.com/customer/mcp",
        ).strip()
        self.host: str = os.environ.get("HOST", "127.0.0.1").strip()
        self.port: int = int(os.environ.get("PORT", "8765"))
        self.debug: bool = os.environ.get("DEBUG", "").strip().lower() in ("1", "true", "yes", "on")

    def update(self, llm_gw_api_key: str | None = None, llm_model: str | None = None) -> None:
        if llm_gw_api_key is not None:
            self.llm_gw_api_key = llm_gw_api_key.strip()
        if llm_model is not None and llm_model.strip():
            self.llm_model = llm_model.strip()

    @property
    def has_llm_key(self) -> bool:
        return bool(self.llm_gw_api_key)

    def public_dict(self) -> Dict[str, object]:
        return {
            "has_llm_key": self.has_llm_key,
            "llm_model": self.llm_model,
            "llm_gw_base_url": self.llm_gw_base_url,
            "sixt_mcp_url": self.sixt_mcp_url,
            "available_models": [
                "claude-haiku-5.5",
                "vertex_ai/gemini-4-hydrogen",
                "azure/gpt-6.1-terra",
                "azure/gpt-6-luna",
            ],
        }


settings = Settings()
