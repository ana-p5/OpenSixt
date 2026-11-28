# SIXT Sixth Sense (HarmonyOS NEXT) — 4-Person Team & Agent Handoff

> **Mission:** Build a flagship **HarmonyOS NEXT (ArkTS, API 12+)** app that showcases what *only* HarmonyOS can do—on-device context sensing, zero-funnel Service Widgets, Lock-Screen Live Views, Celia Intents, Knock-to-Share co-driver taps, and Phone-to-Cockpit App Continuation—backed by a live **SIXT Stage MCP** rental engine.  
> **Single Source of Truth for API & Types:** `contracts/api_contract.md` (paste Section 1 verbatim into `harmony-app/entry/src/main/ets/common/Types.ets`).

---

## 1. Shared Rules (Zero Merge Conflicts)

1. **Strict Folder Ownership:** Only edit files inside your owned folder (table below).
2. **3 Shared Frozen Files** (coordinate in group chat before touching):
   * `contracts/api_contract.md`
   * `harmony-app/entry/src/main/module.json5` (declare ALL permissions & extensions upfront at Hour 0!)
   * `harmony-app/entry/src/main/ets/common/Types.ets` & `ApiClient.ets` & `AppState.ets`
3. **Never Wait on Live SIXT MCP During UI Dev:** Set `fast_mock: true` in `POST /v1/sense` for `<50ms` stateful responses while building UI; flip to `fast_mock: false` for integration testing and the live demo.
4. **Git Branches:** `person1/backend-v1`, `person2/os-context`, `person3/harmony-surfaces`, `person4/arkui-voice`. Merge to `main` at the 3 integration checkpoints.

### Repo Layout & Ownership
```text
hack26/
├── contracts/api_contract.md          # Frozen v1 API & strict ArkTS DTOs (ALL READ THIS FIRST)
├── BACKEND_V1_PLAN.md                 # Person 1 full backend implementation plan
├── backend/                           # [PERSON 1] Python 3.13 VPS server (7 /v1/* endpoints)
└── harmony-app/                       # DevEco Studio ArkTS Project (Stage Model, API 12+)
    └── entry/src/main/
        ├── module.json5               # [SHARED] Permissions + FormExtensionAbility + continuable:true
        ├── resources/base/profile/
        │   ├── form_config.json       # [PERSON 3] FormKit widget config
        │   └── insight_intent.json    # [PERSON 3] Celia / Intents Kit schema
        └── ets/
            ├── common/                # [SHARED] Types.ets, ApiClient.ets, AppState.ets
            ├── entryability/          # [PERSON 3 + 2] EntryAbility.ets (onContinue + Share Want)
            ├── services/              # [PERSON 2] Calendar, Photo/OCR, Location/Geofence, Share, Privacy
            ├── widgets/               # [PERSON 3] FormKit Widget, LiveViewKit, Intents, Continuation
            ├── pages/                 # [PERSON 4] ShadowVaultPage, CoPilotPage, CockpitPage
            └── components/            # [PERSON 4] VoiceOrb, LivingCarCard, DemoDrawer
```

### Shared `module.json5` Permissions (Commit Once at Hour 0)
Declare upfront:
* `ohos.permission.INTERNET`
* `ohos.permission.READ_CALENDAR`, `ohos.permission.WRITE_CALENDAR`
* `ohos.permission.LOCATION`, `ohos.permission.APPROXIMATELY_LOCATION`
* `ohos.permission.MICROPHONE`, `ohos.permission.CAMERA`
* On `EntryAbility`: `"continuable": true` + Share receiver `skills`
* On `SixthSenseFormAbility`: `type: "form"` (`FormExtensionAbility`)

---

## 2. Individual Role Briefs & Ready-to-Paste Agent Prompts

---

### PERSON 1 — Backend, SIXT MCP, World APIs & VPS Hosting
* **Owns:** `backend/`, `run.sh`, VPS + `cloudflared` HTTPS tunnel
* **What You Build:**
  * Implement the 7 `/v1/*` endpoints in `contracts/api_contract.md` strictly following `BACKEND_V1_PLAN.md`.
  * Strict ArkTS JSON responses (zero `null` on non-nullable fields, zero extra keys, valid ISO-8601 `calendar_writeback`, TTS-clean `spoken_reply`).
  * Stateful `fast_mock: true` (<50ms) + real `fast_mock: false` (SIXT Stage MCP Steps 1–10 + live Nominatim/OSRM/Open-Meteo + SIXT LLM Gateway).
  * Host on VPS in `tmux` (`./run.sh` + `cloudflared tunnel --url http://127.0.0.1:8765`) and post the `https://xxxx.trycloudflare.com` URL in team chat.
* **Done Looks Like:** `backend/test_v1_contract.py` passes strict schema checks, `fast_mock` (<50ms), 4-device concurrency, and a full live SIXT Stage MCP run with 0 orphaned reservations; `GET /v1/health` returns `200 OK` from teammates' phones.

#### Copy-Paste Prompt for Person 1's Agent
```text
Implement the HarmonyOS-only v1 backend in /home/ff/hack26 strictly following BACKEND_V1_PLAN.md and contracts/api_contract.md. Remove legacy web frontend/API/browser-test clutter so the repo is cleanly focused on the 7 /v1/* endpoints. Guarantee strict ArkTS JSON compliance (no null on non-nullable fields, exact key sets, valid ISO-8601 calendar_writeback, plain spoken_reply for TTS), stateful fast_mock (<50ms), 4-device concurrency, and a full live SIXT Stage MCP test (sense -> copilot -> confirm -> trip -> heal -> 2-step cancel with zero orphaned bookings).
```

---

### PERSON 2 — HarmonyOS Native Context & OS Kits Engineer
* **Owns:** `harmony-app/entry/src/main/ets/services/`
* **What You Build:**
  1. `CalendarService.ets` (`@kit.CalendarKit`):
     * `readUpcomingTripEvents(): Promise<CalendarEventInput[]>` (reads next 14 days from system calendar with runtime permission request + graceful demo fallback if denied/empty).
     * `writeRentalEvent(ev: CalendarEventInput): Promise<boolean>` (writes confirmed SIXT pickup right back into the user's real HarmonyOS Calendar!).
  2. `MediaVisionService.ets` (`@kit.MediaLibraryKit` + `@kit.CoreVisionKit`):
     * `pickAndScanPhoto(): Promise<PhotoInput | null>` — opens permissionless `PhotoViewPicker`, runs **on-device OCR** (`@kit.CoreVisionKit`) locally to extract boarding-pass / itinerary text *before* any network call, and resizes image to JPEG base64 `<= 800 KB`.
  3. `LocationService.ets` (`@kit.LocationKit`):
     * `getCurrentLocation(): Promise<DeviceLocationInput | null>` — gets real GPS + reverse geocoding.
     * `registerAirportGeofence(onEnter: () => void)` — registers MUC Airport geofence (`48.3537, 11.7750`, radius `1500m`) + exposes a `simulateGeofenceEnter()` helper for stage demos.
  4. `ShareService.ets` (`@kit.ShareKit`):
     * Parses incoming `Want` shared flight emails/links into `SharedItemInput`.
     * Implements **Knock-to-Share** (`knockShare` listener / trigger) so tapping two phones sends `KnockSharePayload` and triggers `POST /v1/copilot` with `add_addon_code: "AD"` (Additional Driver).
  5. `AgentMemoryService.ets` + `PrivacyFirewall.ets`:
     * Stores/collects booking-relevant third-party AI agent memories/instructions (`agent_memories: string[]`, e.g. preferences from ChatGPT conversations) with a clearly labeled demo fixture fallback.
     * Aggregates all native services + `agent_memories`, strips raw PII locally, and returns a clean `SenseRequest` ready for `ApiClient.sense(...)`.
* **Done Looks Like:** Every service compiles in strict ArkTS (zero `any`/`unknown`), handles denied permissions gracefully without crashing, and exports clean typed async functions Person 4 can call with 1 line.

#### Copy-Paste Prompt for Person 2's Agent
```text
You are building the native HarmonyOS NEXT (ArkTS, API 12+ Stage Model) OS Context Services inside harmony-app/entry/src/main/ets/services/ strictly matching the input DTOs in contracts/api_contract.md (CalendarEventInput, DeviceLocationInput, PhotoInput, SharedItemInput, SenseRequest, KnockSharePayload). Implement:
1. CalendarService.ets using @kit.CalendarKit (read upcoming 14-day events + write confirmed calendar_writeback event).
2. MediaVisionService.ets using @kit.MediaLibraryKit (PhotoViewPicker) + @kit.CoreVisionKit (on-device OCR) returning PhotoInput with resized JPEG base64 (<=800KB) and local ocr_text.
3. LocationService.ets using @kit.LocationKit (current location + MUC airport geofence + simulateGeofenceEnter()).
4. ShareService.ets using @kit.ShareKit (incoming Want text/URL parser + Knock-to-Share helper for adding co-driver 'AD').
5. PrivacyFirewall.ets assembling a clean SenseRequest with graceful fallbacks if permissions are denied or running in emulator.
Strictly follow ArkTS typing rules (no any, no unknown, no untyped Record).
```

---

### PERSON 3 — HarmonyOS "Show-Off" Surfaces Engineer (Widgets, Live View, Intents, Continuation)
* **Owns:** `harmony-app/entry/src/main/ets/widgets/`, `resources/base/profile/form_config.json`, `insight_intent.json`, and `onContinue` in `EntryAbility.ets`
* **What You Build:**
  1. **Interactive Service Widget (`@kit.FormKit`):**
     * `SixthSenseFormAbility.ets` (`FormExtensionAbility`) + `WidgetCard.ets` (2×4 or 4×4 sleek dark-obsidian + `#FF5F00` SIXT orange card).
     * Binds directly to `WidgetCardData` from `contracts/api_contract.md`.
     * Supports 1-tap `postCardAction` buttons right from the HarmonyOS Home Screen (**Confirm Car**, **Open Co-Pilot**, or **Unlock Key**).
     * `WidgetUpdater.ets`: helper `pushTripToWidget(trip: TripState)` so Person 4 calls 1 line whenever `TripState` changes.
  2. **Lock-Screen Live View Capsule (`@kit.LiveViewKit`):**
     * `LiveViewService.ets`: `startOrUpdateLiveView(data: LiveViewData)` and `stopLiveView()`.
     * Shows compact status-bar pill (`capsule_text`, e.g. `"SIXT · Bay 14"` or `"Rebooked 21:00"`) and expanded lock-screen card with `alert_banner` when `/v1/heal` fires. Gracefully no-ops / shows in-app Live View preview banner if running on an emulator without LiveView support.
  3. **Celia / Intents Kit (`insight_intent.json` + `IntentExecutor.ets`):**
     * Registers `StageRental` and `ExtendRental` intents so Celia / system search can invoke the app directly into Co-Pilot or Self-Heal.
  4. **Distributed App Continuation (`ContinuationService.ets` + `EntryAbility.ets`):**
     * Implements `onContinue(wantParam)` serializing `ContinuationPacket` (`session_id`, `active_screen`, `reservation_id`).
     * On receiving device's `onCreate(want)`: reads `session_id`, calls `GET /v1/trip/{session_id}`, hydrates `AppState`, and jumps straight to the active screen (Phone → Tablet / HiCar Cockpit handoff!).
* **Done Looks Like:** Home-screen widget renders live `TripState` and updates on Confirm/Heal; Live View triggers cleanly on device (with graceful emulator fallback); `onContinue` restores exact trip state via `GET /v1/trip/{session_id}`.

#### Copy-Paste Prompt for Person 3's Agent
```text
You are building the flagship HarmonyOS NEXT (ArkTS, API 12+ Stage Model) OS surfaces inside harmony-app/entry/src/main/ets/widgets/ and resources/base/profile/, strictly matching WidgetCardData, LiveViewData, ContinuationPacket, and TripState in contracts/api_contract.md. Implement:
1. FormKit Service Widget (SixthSenseFormAbility.ets, WidgetCard.ets, form_config.json, WidgetUpdater.ets) in a bold obsidian (#08090C) + SIXT orange (#FF5F00) style with 1-tap Confirm/Open actions via postCardAction.
2. LiveViewService.ets using @kit.LiveViewKit (start/update/stop lock-screen capsule from LiveViewData, including Self-Healing alert_banner, with a safe fallback flag when unsupported on emulator).
3. insight_intent.json + IntentExecutor.ets registering StageRental and ExtendRental intents.
4. ContinuationService.ets + EntryAbility.ets onContinue/onCreate hooks transferring ContinuationPacket (session_id, active_screen) and hydrating via GET /v1/trip/{session_id}.
Strictly follow ArkTS typing rules (no any, no unknown) and keep all public helpers cleanly typed for AppState/UI integration.
```

---

### PERSON 4 — Core ArkUI, 30s Voice Co-Pilot & Stage Demo Lead
* **Owns:** `harmony-app/entry/src/main/ets/pages/`, `components/`, `common/ApiClient.ets`, `common/AppState.ets`
* **What You Build:**
  1. **Shared Networking & State (`common/`):**
     * `Types.ets` (copied verbatim from `contracts/api_contract.md`).
     * `ApiClient.ets` using `@kit.NetworkKit` (`http.createHttp()`) wrapping all 7 `/v1/*` endpoints, with a runtime-editable `baseUrl` (for pasting Person 1's `cloudflared` URL without rebuilding!) and `fastMock` toggle.
     * `AppState.ets` holding current `TripState`, calling Person 3's `WidgetUpdater` + `LiveViewService` automatically on every state change.
  2. **Native Voice Co-Pilot (`VoiceCoPilotService.ets`):**
     * Uses `@kit.CoreSpeechKit` (`speechRecognizer` ASR + `textToSpeech` TTS) to speak `trip.spoken_reply` automatically and send user speech straight to `POST /v1/copilot`.
     * Includes instant **Quick-Action Chips** (*"Lock it in"*, *"Upgrade to Dream Car"*, *"Remove extra driver"*, *"Unlimited km"*) so the stage demo never fails in a loud auditorium.
  3. **Bold, Opinionated 3-Screen ArkUI (Zero Generic Templates!):**
     * **Visual Identity:** High-contrast automotive HUD — pure obsidian `#08090C`, razor hairline dividers, bold tabular price typography, aggressive SIXT orange `#FF5F00` focal CTAs, real SIXT CDN vehicle photography on a dramatic spotlight stage.
     * **Screen 1 — Shadow Sense (`ShadowVaultPage.ets`):** Live tiles showing real signals pulled from Person 2's `CalendarKit`, `CoreVisionKit` OCR, `LocationKit` GPS, and `ShareKit` + a compact **On-Device Privacy Firewall** strip (`0 PII Leaked`) + big **Sense My Trip** CTA (and preset selector for fallback).
     * **Screen 2 — 30s Voice Co-Pilot (`CoPilotPage.ets`):** Staged real SIXT car image, live Open-Meteo weather + OSRM km badges, 1-tap Dream Upgrade card, interactive Add-on/Protection pills, animated **Voice Orb**, and explicit **Step-10 Lock In** button (triggers `POST /v1/confirm` + Person 2's `CalendarService.writeRentalEvent()`!).
     * **Screen 3 — In-Car Cockpit (`CockpitPage.ets`):** Real SIXT `reservation_id`, interactive NearLink/NFC **Digital Car Key** (Unlock / Flash / Pre-Heat), **Knock-to-Share Co-Driver** card, **Scenic Detour POI** card, and **Self-Healing Trigger** button (`POST /v1/heal`).
  4. **Hidden Demo Director Drawer (long-press SIXT logo):**
     * Edit Backend URL, toggle `fast_mock`, fire `simulateGeofenceEnter()`, trigger `flight_delay` Self-Heal, and run 2-step **Cancel Test Booking** (`POST /v1/cancel`) cleanly after every demo!
* **Done Looks Like:** Zero-friction 3-minute live demo from Sense → Voice Tweak → Confirm → Calendar Writeback → Home-Screen Widget / Live View → Self-Heal → Clean Cancel.

#### Copy-Paste Prompt for Person 4's Agent
```text
You are building the core HarmonyOS NEXT (ArkTS, API 12+ Stage Model) UI, ApiClient, and Voice Co-Pilot inside harmony-app/entry/src/main/ets/ (common/, pages/, components/) strictly matching contracts/api_contract.md. Implement:
1. common/Types.ets (exact strict ArkTS interfaces from contracts/api_contract.md), common/ApiClient.ets using @kit.NetworkKit for all 7 /v1/* endpoints (with editable baseUrl and fastMock toggle), and common/AppState.ets.
2. components/VoiceCoPilotService.ets using @kit.CoreSpeechKit (speechRecognizer + textToSpeech speaking trip.spoken_reply) plus quick-reply chips fallback.
3. Three bold, opinionated automotive-HUD ArkUI pages (obsidian #08090C, SIXT orange #FF5F00, crisp tabular typography, zero clutter):
   - ShadowVaultPage.ets (calls Person 2's PrivacyFirewall -> POST /v1/sense, displays real Calendar/OCR/GPS clues & 0-PII firewall).
   - CoPilotPage.ets (displays staged SIXT car image, live Open-Meteo/OSRM badges, Dream Upgrade swap, Voice Orb, and explicit Step-10 Confirm + Calendar writeback).
   - CockpitPage.ets (displays live reservation_id, NearLink/NFC Digital Key controls, Knock-to-Share co-driver button, Scenic POI card, Self-Heal button, and 2-step Cancel Test Booking).
4. Hidden Demo Director sheet (long-press top brand badge) to change backend URL, toggle fast_mock, or fire demo triggers.
Strictly follow ArkTS typing rules (no any, no unknown).
```

---

## 3. Sync Checkpoints & 3-Minute Stage Demo Flow

### Sync Checkpoints
1. **Minute 30 (Skeleton Merge):** DevEco project created, `module.json5` + `Types.ets` + `ApiClient.ets` + stubbed services pushed to `main`; Person 1 posts live `https://xxxx.trycloudflare.com` URL and everyone verifies `GET /v1/health`.
2. **Midpoint (Real Kits Merge):** Person 2's real `CalendarKit`/`CoreVisionKit`/`LocationKit` and Person 3's `FormKit` Widget + `LiveViewKit` wired into Person 4's `AppState`; flip `fast_mock: false` to test live SIXT Stage MCP end-to-end.
3. **T-2 Hours (Feature Freeze):** Full end-to-end rehearsal on hardware/emulator + record a 90-second backup video + verify 2-step `/v1/cancel` cleans up every test booking.

### The 3-Minute Stage Pitch Sequence
1. **0:00–0:45 (On-Device HarmonyOS Context):** Open real system Calendar (trip event is there), pick a boarding pass / gear photo → watch **CoreVisionKit OCR** extract text locally in <100ms → Privacy Firewall shows `0 PII Leaked` → `POST /v1/sense` stages a real car on SIXT Stage MCP.
2. **0:45–1:30 (Zero-Funnel Widget + 30s Native Voice):** Show the **FormKit Service Widget** on the Home Screen, talk to the **CoreSpeechKit Voice Orb** (*"Upgrade to the dream car"* or tap two phones via **Knock-to-Share** to add a co-driver), say **"Lock it in"** → real SIXT reservation ID returns and writes straight into system **CalendarKit**.
3. **1:30–2:30 (Lock-Screen Live View + Self-Healing + Continuation):** Show the **LiveViewKit** capsule on the lock screen → trigger **Flight Delay (+2h)** → watch `/v1/heal` cancel & rebook on SIXT Stage and morph the lock-screen capsule live → (if 2 devices) **App Continuation** hands off into the Cockpit HUD.
4. **2:30–3:00 (Clean Teardown):** Tap **Cancel Test Booking** (`POST /v1/cancel` preview → confirm) to show clean real SIXT Stage management.
