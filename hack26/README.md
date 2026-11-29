# SIXT Sixth Sense · HarmonyOS NEXT Backend (`v1`)

> **HarmonyOS NEXT is the product.** This repository hosts the thin, strictly-typed Python 3.13 stdlib backend behind `/v1/*` — combining on-device HarmonyOS Kit signal intake, live **Nominatim / OSRM / Open-Meteo** world intelligence, the **SIXT LLM Gateway**, and the live **SIXT Stage MCP Server** (Steps 1–10 + Self-Healing + 2-Step Cancel).

- **Authoritative Contract:** [`contracts/api_contract.md`](contracts/api_contract.md) (strict ArkTS `Types.ets`, API 12+, zero `any`/`unknown`)
- **Implementation Plan:** [`BACKEND_V1_PLAN.md`](BACKEND_V1_PLAN.md)
- **Runtime:** Python 3.13 standard library only (zero `pip` or Node dependencies)

---

## Endpoints (`/v1/*`)

| Method & Path | Request DTO | Response DTO | Behavior |
| :--- | :--- | :--- | :--- |
| `GET /v1/health` | — | `HealthResponse` | Fast cached reachability check (`<= 3s`) returning `{ ok, version, mcp_live, llm_live }`. |
| `POST /v1/sense` | `SenseRequest` | `TripState` | Ingests structured HarmonyOS signals (`CalendarKit`, `CoreVisionKit`, `MediaLibraryKit`, `LocationKit`, `ShareKit`, `CoreSpeechKit`, and optional third-party `agent_memories: string[]`) or `demo_preset`. `fast_mock: true` responds in `<50ms`; `fast_mock: false` runs live world APIs + SIXT Stage MCP Steps 1–9. |
| `POST /v1/copilot` | `CopilotRequest` | `TripState` | Unified handler for structured UI/Widget/Knock-to-Share actions (`swap_offer_id`, `add_addon_code` e.g. `"AD"`, `remove_addon_code`, `protection_id`, `mileage_plan_number`) and voice/text `message`. Knock-to-Share co-driver (`add_addon_code: "AD"` alone) is also supported on `confirmed` trips without disturbing the reservation; all other structured mutations on `confirmed` or `cancelled` trips return `409 Conflict`. |
| `POST /v1/confirm` | `ConfirmRequest` | `TripState` | Strict Step-10 `ConfirmBooking` gate. Populates `reservation_id`, `digital_key` (`NearLink + NFC`), `calendar_writeback`, `widget_card`, and `live_view`. |
| `POST /v1/heal` | `HealRequest` | `TripState` | Autonomous self-healing for `flight_delay`, `traffic_jam`, `weather_alert`, and `geofence_arrival` (cancels old live reservation cleanly and rebooks healed window preserving vehicle & add-ons). |
| `POST /v1/cancel` | `CancelRequest` | `TripState` | Unified 2-step cancel: `confirm: false` previews `cancel_fee`; `confirm: true` finalizes cancellation cleanly (`0` orphaned reservations). |
| `GET /v1/trip/{session_id}` | — | `TripState` | Thread-safe snapshot for `@kit.FormKit` Widget refresh, `@kit.LiveViewKit`, and `UIAbility.onContinue` handoff. |
| `POST /v1/cars/search` *(alias: `GET /v1/cars?...`)* | `CarSearchRequest` *(or query params on `GET /v1/cars`)* | `CarSearchResponse` | Direct classical REST vehicle search & filtering (`transmission`, `electric_only`, `has_navigation`, `min_passengers`, `min_bags`, `car_group_types`, `max_price`, `sort`, pagination via `page` + `offer_matrix_id`) in `fast_mock` or live SIXT Stage mode without staging a booking session. |

> **HTTP Hardening:** Trailing slashes on `/v1/*` routes are normalized automatically (while `/` and unknown routes return `404`), CORS `*` + `OPTIONS` preflight and `Cache-Control: no-store` are enforced on all responses, and request bodies are capped at **5 MiB** (`413 Request Entity Too Large` if exceeded).

---

## VPS & HarmonyOS Team Quick Start

```bash
# 1. Optional: configure SIXT LLM Gateway key for multimodal vision + natural TTS copy
cp .env.example .env
# edit .env and set LLM_GW_API_KEY=...

# 2. Start the backend inside tmux (reachable on LAN or via tunnel)
tmux new -s sixt-v1
HOST=0.0.0.0 PORT=8765 ./run.sh

# Optional: enable verbose HTTP debug logging (-d / --debug, or DEBUG=1)
# Sensitive headers/keys (Authorization, Cookie, X-Api-Key, token, secret, password, etc.)
# are automatically redacted and oversized base64 strings are truncated in debug logs.
HOST=0.0.0.0 PORT=8765 ./run.sh --debug
# or directly: python3 -m backend.server -d

# 3. Expose over HTTPS for HarmonyOS NEXT phones / DevEco Studio emulators
# (in another tmux pane/window)
cloudflared tunnel --url http://127.0.0.1:8765
```

---

## Smoke Tests (`curl`)

```bash
# 1. Boot health check
curl -s http://127.0.0.1:8765/v1/health | python3 -m json.tool

# 2. Fast-mock UI smoke test (<50ms, zero external calls)
curl -s -X POST http://127.0.0.1:8765/v1/sense \
  -H "Content-Type: application/json" \
  -d '{"device_id":"deveco-emu","calendar_events":[],"ocr_texts":[],"photos":[],"location":null,"shared_items":[],"agent_memories":[],"voice_prompt":"","demo_preset":"alpine_ski","fast_mock":true}' \
  | python3 -m json.tool

# 3. Native HarmonyOS Calendar + OCR + GPS + Agent Memories staging (live SIXT Stage MCP Steps 1-9)
curl -s -X POST http://127.0.0.1:8765/v1/sense \
  -H "Content-Type: application/json" \
  -d '{
    "device_id": "huawei-mate-60",
    "calendar_events": [{"title":"Flight LH123 -> MUC · St. Anton Ski Crew (4 friends)","location":"Munich Airport T2","start_iso":"2026-12-04T18:30:00+01:00","end_iso":"2026-12-07T18:00:00+01:00"}],
    "ocr_texts": ["LUFTHANSA LH123 ARRIVAL MUC T2 18:30", "AUTOMATIC ONLY · 2 SNOWBOARDS"],
    "photos": [],
    "location": {"latitude":48.3537,"longitude":11.7750,"place_hint":"Munich Airport","geofence_event":"ENTER_MUC_AIRPORT"},
    "shared_items": [],
    "agent_memories": ["ChatGPT memory: User prefers an automatic AWD SUV with winter tires and ski rack when driving to the Alps"],
    "voice_prompt": "",
    "demo_preset": "",
    "fast_mock": false
  }' | python3 -m json.tool

# 4. Knock-to-Share co-driver ("AD") on either a staged or confirmed trip
curl -s -X POST http://127.0.0.1:8765/v1/copilot \
  -H "Content-Type: application/json" \
  -d '{"session_id":"<SESSION_ID>","message":"","swap_offer_id":"","add_addon_code":"AD","remove_addon_code":"","protection_id":"","mileage_plan_number":""}' \
  | python3 -m json.tool

# 5. Direct REST car search (POST JSON or classical GET query params)
curl -s -X POST http://127.0.0.1:8765/v1/cars/search \
  -H "Content-Type: application/json" \
  -d '{"pickup_location":"Munich Airport","transmission":"automatic","min_passengers":5,"car_group_types":["SUV","PREMIUM_SUV"],"sort":"price_asc","fast_mock":true}' \
  | python3 -m json.tool

curl -s "http://127.0.0.1:8765/v1/cars?pickup_location=Munich+Airport&transmission=automatic&min_passengers=5&car_group_types=SUV,PREMIUM_SUV&sort=price_asc&fast_mock=true" \
  | python3 -m json.tool
```

---

## Automated Verification

```bash
# Fast-mock (<50ms), strict ArkTS schema invariants, negative error codes & 4-device concurrency
python3 -m backend.test_v1_contract --fast-mock-only

# Full suite including live Nominatim + OSRM + Open-Meteo + SIXT Stage MCP
# (sense -> copilot -> confirm -> trip -> heal -> 2-step cancel with 0 orphaned reservations)
python3 -m backend.test_v1_contract --live-mcp
```

---

## Repository Structure

```text
backend/
  car_search.py        # Direct REST car search (POST /v1/cars/search & GET /v1/cars)
  config.py            # Zero-dependency .env loader & runtime settings
  context_engine.py    # On-device raw NLP + multimodal SIXT LLM Gateway extraction
  event_bus.py         # Thread-safe internal telemetry/trace event bus
  llm_gateway.py       # OpenAI-compatible SIXT LLM Gateway client with RPM guard
  mcp_client.py        # Thread-safe Streamable HTTP JSON-RPC 2.0 SIXT Stage MCP client
  orchestrator.py      # 10-step SIXT booking, co-pilot, self-healing & 2-step cancel engine
  server.py            # Multi-threaded Python 3.13 HTTP server serving /v1/* only
  test_v1_contract.py  # Strict ArkTS schema, fast_mock, concurrency & live MCP test suite
  v1_harmony_intake.py # Native HarmonyOS Kit signal intake & <50ms stateful fast_mock engine
  v1_router.py         # Strict DTO validation & /v1/* route handlers
  v1_serializer.py     # Exact 31-key ArkTS TripState serializer, OS surface projectors & validator
  world_data.py        # Live Nominatim geocoding, OSRM routing & Open-Meteo weather
contracts/
  api_contract.md      # Authoritative ArkTS Types.ets & /v1/* API contract
run.sh                 # Starts `python3 -m backend.server`
```
