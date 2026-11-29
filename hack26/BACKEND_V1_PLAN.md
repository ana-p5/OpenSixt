# SIXT Sixth Sense — HarmonyOS-First Backend `v1` Implementation Plan

> **Handoff Target:** Fresh chat / `/teamwork` run  
> **Working Directory:** `/home/ff/hack26`  
> **Runtime:** Python 3.13 stdlib (zero pip/Node dependencies; runs on a Linux VPS behind `cloudflared tunnel` or HTTPS reverse proxy for a 4-person HarmonyOS NEXT team)  
> **Authoritative Contract:** `/home/ff/hack26/contracts/api_contract.md`

---

## 1. Objective & Architectural Context

We are going **all-in on HarmonyOS NEXT (ArkTS / API 12+)** as the flagship client for a 4-person hackathon team. The Python backend in `/home/ff/hack26/backend/` already has working live integrations for:
* **SIXT Stage MCP Server** (`backend/mcp_client.py`, `backend/orchestrator.py`) — 10-step booking, live offers, `GetBooking`, 2-step `CancelBooking`, and Self-Healing rebooking.
* **SIXT LLM Gateway** (`backend/llm_gateway.py`) — OpenAI-compatible client with 60 req/min rate-limit guard (`LLM_GW_API_KEY` in `.env`).
* **Live World APIs** (`backend/world_data.py`) — OpenStreetMap Nominatim (geocoding + automatic cross-border detection), OSRM (real road km & drive time), and Open-Meteo (live destination weather & snowfall risk).
* **HTTP Server** (`backend/server.py`) — multi-threaded stdlib `ThreadingHTTPServer` with CORS enabled.

**Problem to solve:** The existing `/api/*` endpoints were built for a web demo (17 endpoints, bloated ~35-key untyped `SessionResponse` with duplicate aliases and desktop file-upload workarounds). **Strict ArkTS** forbids `any`/`unknown`/`Record<string, unknown>` and needs a clean, flat, strictly-typed JSON surface tailored to native HarmonyOS Kits.

**Goal:** Replace the legacy web-demo API/frontend with a clean, **HarmonyOS-only `/v1/*` backend** matching `contracts/api_contract.md` with:
1. **100% strict ArkTS schema compliance** (exact key sets, zero `null` on non-nullable fields, zero duplicate keys).
2. **True structured HarmonyOS native intake** (`calendar_events`, `ocr_texts`, `photos`, `location` GPS/geofence, `shared_items`, `voice_prompt`) — no string-smashing hacks!
3. **Pre-computed HarmonyOS OS surface payloads** in every `TripState` (`widget_card` for `FormKit`, `live_view` for `LiveViewKit`, `calendar_writeback` for `CalendarKit`, `knock_share` for `ShareKit`, `continuation` for `onContinue`, and TTS-clean `spoken_reply` for `CoreSpeechKit`).
4. **Full stateful `fast_mock: true` mode** (<50ms latency, zero external calls) so 3 HarmonyOS devs can build & test the entire UI lifecycle rapidly without waiting on SIXT Stage MCP, alongside **`fast_mock: false`** running 100% live against SIXT Stage MCP + live world APIs.
5. **Clean HarmonyOS-only codebase:** Remove legacy web routes (`/api/*`), web frontend (`frontend/`), and browser test harnesses (`tests/`, `tools/`, `backend/test_e2e.py`) — we are no longer building a web app. Do NOT spend time maintaining or testing legacy web code.

---

## 2. Exact Endpoints to Implement (`contracts/api_contract.md`)

| # | Route | Request DTO | Response DTO | Behavior |
| :- | :--- | :--- | :--- | :--- |
| 0 | `GET /v1/health` | — | `HealthResponse` | Returns `{ ok, version, mcp_live, llm_live }`. Fast, never hangs if MCP is offline. |
| 1 | `POST /v1/sense` | `SenseRequest` | `TripState` | Ingests structured HarmonyOS signals (or `demo_preset`). If `fast_mock: true`, creates a stateful mock session in <50ms. Otherwise runs live world APIs + SIXT MCP Steps 1–9 and pauses at `status: "staged"`. |
| 2 | `POST /v1/copilot` | `CopilotRequest` | `TripState` | Unified handler for **both** structured UI/Widget/Knock-to-Share actions (`swap_offer_id`, `add_addon_code` e.g. `"AD"`, `remove_addon_code`, `protection_id`, `mileage_plan_number`) **and** voice/text `message` transcripts. Returns updated `TripState` + concise `spoken_reply` for `CoreSpeechKit` TTS. |
| 3 | `POST /v1/confirm` | `ConfirmRequest` | `TripState` | **Strict Step-10 Confirmation Gate.** Runs `ConfirmBooking` on SIXT Stage MCP (or mock transition). Populates `reservation_id`, `digital_key` (`NearLink + NFC`), `calendar_writeback`, updated `widget_card` (`badge: "CONFIRMED"`) & `live_view` (`progress_percent: 85`). Rejects with `409` if already cancelled. |
| 4 | `POST /v1/heal` | `HealRequest` | `TripState` | Handles `trigger` (`"flight_delay" \| "traffic_jam" \| "weather_alert" \| "geofence_arrival"`) + `detail`. On live confirmed bookings: runs 2-step cancel on old reservation + rebooks healed window preserving vehicle. Updates `live_view.alert_banner`, `widget_card.badge = "SELF-HEALED"`, `last_heal_summary`, and `spoken_reply`. |
| 5 | `POST /v1/cancel` | `CancelRequest` | `TripState` | Unified 2-step cancel. `confirm: false` runs `GetBooking` + `CancelBooking(confirmed=false)` and fills `cancel_fee`. `confirm: true` runs `CancelBooking(confirmed=true)` (auto-previewing first if not yet previewed), sets `status: "cancelled"`, `live_view.active = false`, `widget_card.badge = "CANCELLED"`. |
| 6 | `GET /v1/trip/{session_id}` | — | `TripState` | Thread-safe snapshot of current `TripState` for `FormKit` Widget refresh, `LiveViewKit`, and `UIAbility.onContinue` handoff. Returns `404` if unknown. |

### Error Handling Contract
All errors on `/v1/*` MUST return `{ "error": "<message>" }` with strict status codes:
* `400 Bad Request`: invalid JSON, missing `session_id`, invalid field types, empty `copilot` request with no action and no message.
* `404 Not Found`: unknown `session_id` or unknown `/v1/*` route.
* `409 Conflict`: mutating a `confirmed`/`cancelled` booking via `/v1/copilot`, confirming a `cancelled` booking, cancelling a `staged` (unconfirmed) booking or an already `cancelled` booking.
* `502 Bad Gateway`: upstream SIXT Stage MCP error (only when live call fails unrecoverably).

---

## 3. Strict ArkTS Serialization Invariants (Non-Negotiable)

ArkTS strict typing will fail if fields are omitted, mistyped, or unexpectedly `null`. Enforce these invariants in a central validator/serializer:

1. **Exact top-level keys on `TripState`** (match `contracts/api_contract.md` verbatim — zero extra keys, zero web legacy keys).
2. **Non-nullable defaults:**
   * Every `string` field is always a `string` (`""` when empty, never `null`).
   * Every `number` field is always `int`/`float` (`0` when unknown, never `null`).
   * Every `boolean` field is always `true`/`false`.
   * Every array (`alternatives`, `mileage_plans`, `protections`, `addons`, `tokens_shared`) is always `[]`, never `null`.
3. **Only 3 fields may be `null`:** `dream_upgrade`, `digital_key`, `scenic_poi`.
4. **TTS-ready `spoken_reply`:** Strip markdown (`**`, `` ` ``, bullets), keep concise (1–2 natural spoken sentences, ≤ 45 words) so `@kit.CoreSpeechKit` reads it crisply on stage.
5. **ISO-8601 consistency:**
   * `calendar_writeback.start_iso` and `end_iso` MUST be valid ISO-8601 timestamps (e.g., `"2026-12-04T19:00:00+01:00"`) so `@kit.CalendarKit` `calendar.createEvent()` accepts them directly.
   * `pickup_at` / `return_at` formatted cleanly as `"YYYY-MM-DD HH:MM"`.

---

## 4. Phased Implementation Plan

### Phase 1: Strict `TripState` Serializer & HarmonyOS Surface Projectors (`backend/v1_serializer.py`)
Create `backend/v1_serializer.py` responsible for converting any internal session dict (live or `fast_mock`) into an exact, validated `TripState` matching `contracts/api_contract.md`:
* Implement pure projection helpers:
  * `build_vehicle_offer(offer_dict) -> dict`
  * `build_config_options(available, selected_ids) -> list[dict]` (for `mileage_plans`, `protections`, `addons`)
  * `build_world_context(intent, world_intel) -> dict`
  * `build_privacy_summary(privacy_firewall) -> dict`
  * `build_widget_card(session) -> dict` (`badge`: `"STAGED" | "CONFIRMED" | "SELF-HEALED" | "CANCELLED"`, `primary_cta`: `"Confirm" | "Unlock Key" | "Re-Stage"`, `upgrade_hint`)
  * `build_live_view(session) -> dict` (`capsule_text` ≤ 22 chars so it fits the HarmonyOS status-bar pill!, `progress_percent`: `50` staged, `85` confirmed, `0` cancelled, `alert_banner` populated after `/v1/heal`)
  * `build_calendar_writeback(session) -> dict` (title `"SIXT Pickup: <Car> (<Reservation or Staged>)"`, station location, valid ISO start/end)
  * `build_knock_share(session) -> dict` (`action: "ADD_CO_DRIVER"`, per-person split estimate computed from `total / max(1, passengers)`)
  * `build_continuation(session) -> dict` (`active_screen`: `"copilot"` if staged, `"cockpit"` if confirmed, `"vault"` if cancelled)
  * `sanitize_spoken_reply(text) -> str`
* Add a runtime `validate_trip_state(payload)` helper used in tests to guarantee strict ArkTS type compliance.

### Phase 2: Native HarmonyOS Signal Intake & Stateful `fast_mock` Engine (`backend/v1_harmony_intake.py`)
Create `backend/v1_harmony_intake.py` so structured HarmonyOS OS signals are processed natively instead of flattened into strings:
1. **Structured Signal Parser (`extract_harmony_signals(req: dict)`):**
   * **Calendar (`calendar_events[]`):** Directly extract earliest future `start_iso` / `end_iso` (preserving exact dates & times, adding +30 min pickup buffer if title indicates a flight arrival like `"Flight"` / `"LH"` / `"MUC"`), extract location/destination from `event.location` and `event.title`, and count raw events scanned for `privacy.raw_items_scanned`.
   * **Location (`location`):** Directly read `latitude`, `longitude`, `place_hint`, and `geofence_event` (e.g., `"ENTER_MUC_AIRPORT"` → sets `pickup_query = "Munich Airport"` and skips redundant origin geocoding if coordinates are valid!).
   * **OCR & Photos (`ocr_texts[]`, `photos[]`):** Parse `ocr_texts` + `photo.ocr_text` for flight numbers, automatic-only hints, ski/snowboard/child-seat/cargo needs; pass real `photo.image_b64` through to multimodal SIXT LLM Gateway vision when `LLM_GW_API_KEY` is configured.
   * **Shared Items & Voice (`shared_items[]`, `voice_prompt`):** Extract Reel dream-car vibes, shared hotel/flight URLs, or spoken instructions.
   * **Fallback (`demo_preset`):** When all native signal arrays are empty (or `demo_preset` is explicitly provided alongside empty signals), cleanly load `"alpine_ski"`, `"lake_como"`, or `"ikea_move"` without requiring desktop upload files.
2. **Fast-Mock Stateful Engine (`fast_mock: true`):**
   * Creates an in-memory session in `sessions` (`mode = "fast_mock"`) in **<50ms** with realistic SIXT vehicle CDN images, 3 real-looking alternative offers + 1 dream upgrade, full mileage/protection/addon option lists (including `"AD"`, `"SR"`, `"UF"`, `"CS"`), realistic dynamic pricing recalculation on `/v1/copilot` tweaks, and full stateful transitions across `/v1/copilot`, `/v1/confirm`, `/v1/heal`, `/v1/cancel`, and `/v1/trip/{id}`.
   * Ensures all 3 HarmonyOS teammates can develop and test every screen, Widget, Live View, and Knock-to-Share flow instantaneously even offline or while iterating rapidly.

### Phase 3: Clean `/v1/*` Server (`backend/v1_router.py` + streamlined `backend/server.py`)
Create `backend/v1_router.py` and simplify `backend/server.py` so it serves **only** the 7 `/v1/*` JSON endpoints (plus `OPTIONS` CORS preflight and clean `404` JSON for unknown paths — strip legacy `/api/*` handlers and static HTML/CSS/JS serving):
* **`GET /v1/health`**: Uses cached/fast reachability check (`timeout <= 3s`) so app boot never stalls.
* **`POST /v1/sense`**: Validates `SenseRequest` types → dispatches to `fast_mock` or live orchestrator (wired with native structured `CalendarKit`/`LocationKit`/`CoreVisionKit` overrides) → returns strict `TripState`.
* **`POST /v1/copilot`**:
  * Acquires per-session lock (`sessions.lock_for(session_id)`).
  * Enforces `409 Conflict` if `status == "cancelled"` (or if trying to modify draft config/swap car when `status == "confirmed"`).
  * Processes in deterministic order: `swap_offer_id` → structured config changes (`add_addon_code`, `remove_addon_code`, `protection_id`, `mileage_plan_number`) → voice/text `message` (note: if user says *"lock it in"* / *"confirm"* via voice, delegates cleanly to confirm flow!).
  * Specifically ensures `add_addon_code: "AD"` (from HarmonyOS **Knock-to-Share**) updates `addons`, `total_price`, `knock_share.split_estimate`, and `spoken_reply` (*"Added your co-driver to the reservation — new total is..."*).
* **`POST /v1/confirm`**: Executes Step-10 `ConfirmBooking` with `sms_opt_in` (default `true`). Idempotent if already confirmed; `409` if cancelled.
* **`POST /v1/heal`**: Maps `trigger` (`"flight_delay"`, `"traffic_jam"`, `"weather_alert"`, `"geofence_arrival"`) cleanly to a scenario chaos event or dynamic +2h/+1h window shift (works even on custom/non-preset sessions!). Updates `live_view.alert_banner`, `widget_card.badge = "SELF-HEALED"`, and `spoken_reply`.
* **`POST /v1/cancel`**:
  * Rejects `409` if `status == "staged"` (no reservation created yet) or `status == "cancelled"`.
  * `confirm == false`: runs preview (`GetBooking` + `CancelBooking(confirmed=false)`), sets `cancel_fee`.
  * `confirm == true`: auto-runs preview if missing, then runs `CancelBooking(confirmed=true)`, sets `status = "cancelled"`.
* **`GET /v1/trip/{session_id}`**: Returns latest strict `TripState` (`404` if missing).

### Phase 4: Automated Contract & Concurrency Verification (`backend/test_v1_contract.py`)
Build a dedicated test suite `backend/test_v1_contract.py` (supporting `--fast-mock-only` and `--live-mcp`) that verifies:
1. **Strict ArkTS Schema Validator:** Asserts exact top-level & nested key sets, zero unexpected `null`s, zero extra keys, valid ISO-8601 `calendar_writeback`, and `len(live_view.capsule_text) <= 24` on every single `/v1/*` response.
2. **Full `fast_mock: true` Lifecycle (<500ms total):**
   * `GET /v1/health` → `POST /v1/sense (fast_mock=true)` → `POST /v1/copilot` (`add_addon_code="AD"`, `swap_offer_id`, voice `message`) → `POST /v1/confirm` → `GET /v1/trip/{id}` → `POST /v1/heal (trigger="flight_delay")` → `POST /v1/cancel (confirm=false)` → `POST /v1/cancel (confirm=true)`.
   * Negative/edge cases: `400` bad JSON / empty copilot, `404` unknown session, `409` confirming cancelled / editing confirmed / cancelling unconfirmed.
3. **4-Device Concurrent Load Test:** Spawns 4 concurrent threads simulating all 4 teammates' HarmonyOS phones hitting `/v1/sense` + `/v1/copilot` + `/v1/confirm` + `/v1/trip/{id}` simultaneously and verifies zero cross-session bleed or race errors.
4. **Full Live SIXT Stage MCP + Live World APIs Lifecycle (`--live-mcp`):**
   * Sends a realistic native HarmonyOS `SenseRequest` (`calendar_events` for St. Anton + `ocr_texts` for LH123 & automatic-only + `location` MUC T2 geofence, `demo_preset: ""`, `fast_mock: false`).
   * Verifies live Nominatim + OSRM + Open-Meteo (`world.cross_border == True`, real `one_way_km > 150`) + live SIXT Stage MCP staging (`mode == "live_sixt_stage"`, `mcp_steps_completed == 9`, real SIXT `image_url`).
   * Executes live Knock-to-Share (`add_addon_code: "AD"` or remove/re-add) → live Step-10 `/v1/confirm` (`reservation_id != ""`) → `GET /v1/trip/{id}` → live `/v1/heal (trigger="flight_delay")` → live 2-step `/v1/cancel` (`confirm: false` then `confirm: true`) leaving **zero orphaned reservations** on SIXT Stage!

### Phase 5: Repo Cleanup & VPS Handoff Polish
* Remove obsolete web-demo directories/files (`frontend/`, `tests/`, `tools/`, `backend/test_e2e.py`, and unused desktop file-upload parsers if no longer referenced by `/v1/*`).
* Update `README.md` with concise HarmonyOS + VPS startup instructions (`tmux`, `./run.sh`, `cloudflared tunnel --url http://127.0.0.1:8765`, and `curl` smoke tests against `/v1/health` and `/v1/sense`).

---

## 5. Acceptance Criteria (Done Definition)
- [ ] Only the 7 `/v1/*` endpoints are served by `backend/server.py`, matching `contracts/api_contract.md` verbatim.
- [ ] Every `/v1/*` response passes strict ArkTS type validation (zero `null` on non-nullable fields, zero extra keys, valid ISO-8601 `calendar_writeback`, clean TTS `spoken_reply`).
- [ ] `fast_mock: true` completes every endpoint in <50ms with full stateful lifecycle support.
- [ ] `fast_mock: false` runs end-to-end against live Nominatim, OSRM, Open-Meteo, and SIXT Stage MCP (`sense` → `copilot` → `confirm` → `trip` → `heal` → 2-step `cancel`) with **0 orphaned test reservations**.
- [ ] 4-device concurrent test passes with zero session state bleed.
- [ ] Legacy web frontend and browser test clutter are removed cleanly so the repo is HarmonyOS-only.

---

## 6. Ready-to-Use Handoff Prompt for a New `/teamwork` Chat

Copy-paste this into a new chat:

> `/teamwork [skip-interview] Implement the HarmonyOS-only v1 backend in /home/ff/hack26 strictly following /home/ff/hack26/BACKEND_V1_PLAN.md and /home/ff/hack26/contracts/api_contract.md. Remove legacy web frontend/API/browser-test clutter so the repo is cleanly focused on /v1/*. Verify strict ArkTS schema invariants, fast_mock (<50ms), 4-device concurrency, and a full live SIXT Stage MCP lifecycle (sense -> copilot -> confirm -> trip -> heal -> 2-step cancel cleanup with zero orphaned reservations).`
