# OpenSixt — SIXT Sixth Sense (HarmonyOS NEXT)

**TL;DR:** Native **HarmonyOS NEXT** (API 23 / 20+) app (`entry/`) + zero-dependency Python backend (`hack26/`) that senses your upcoming trip on-device and books a tailored SIXT car in one tap — in-app or from the home-screen widget.

- **Challenge theme:** **Intelligence** (paired with **Unification**: FormKit widgets, Knock-to-Share, distributed `onContinue`)
- **Prebuilt package:** `entry/build/default/outputs/default/entry-default-signed.hap`
- **Docs:** [UI_SPEC.md](UI_SPEC.md) · [api_contract.md](api_contract.md) · [AI_WORKFLOW.md](AI_WORKFLOW.md) · [hack26/README.md](hack26/README.md)

## How It Works (Short Version)

1. **On-device sensing (`entry/`):** Reads Calendar (`CalendarKit`), photo OCR (`CoreVisionKit`), GPS (`LocationKit`), and shared items. `PrivacyFirewall` strips PII locally (**0 raw photos uploaded**) and `LocalNeedsService` (`localChatModel` + EN/DE rule fallback) extracts trip needs.
2. **Backend orchestration (`hack26/`):** Thin Python 3.13 stdlib server calls Nominatim/OSRM/Open-Meteo + **SIXT Stage MCP** (`/v1/sense`, `/v1/copilot`) to stage the best car, protection, mileage, and add-ons — synced between the app and FormKit widgets.
3. **Confirm & self-heal:** One tap confirms the booking (`/v1/confirm`), writes it to HarmonyOS Calendar, starts the pickup countdown & simulated key, and runs a `WorkScheduler` watchdog that self-heals on flight delays or bad weather (`/v1/heal`).

## Quick Start

### 1. Backend (`hack26/` — Python 3.13, zero `pip` installs)
```bash
cd hack26
cp .env.example .env            # optional: set LLM_GW_API_KEY
HOST=0.0.0.0 PORT=8765 ./run.sh # serves /v1/* on :8765
# Optional HTTPS tunnel for phone/emulator:
cloudflared tunnel --url http://127.0.0.1:8765
```

### 2. Frontend (`entry/` — HarmonyOS NEXT, DevEco Studio / SDK `6.1.0(23)`)
```bash
# Install the prebuilt signed .hap:
hdc install entry/build/default/outputs/default/entry-default-signed.hap

# Or build & run from source:
cp entry/src/main/resources/rawfile/backend.example.json entry/src/main/resources/rawfile/backend.json
# Edit backend.json -> set "base_url" (and "fast_mock": false for live SIXT Stage, true for <50ms mock)
NODE_OPTIONS=--dns-result-order=ipv4first devecocli build
devecocli run --skip-build --module entry --device <serial>
```
*(No rebuild needed to switch servers: open `⋯` → **Settings** in the app and set the backend URL at runtime.)*

---

## Detailed Architecture & Reference

### Architecture

```mermaid
flowchart TD
    subgraph Device["On-Device HarmonyOS NEXT App (Strict ArkTS · API 23 / 20+)"]
        subgraph Context["On-Device Context & Privacy Firewall"]
            CAL["CalendarService — @kit.CalendarKit"]
            OCR["MediaVisionService — @kit.MediaLibraryKit + @kit.CoreVisionKit"]
            LOC["LocationService — @kit.LocationKit GPS + reverse geocoding"]
            SHR["ShareService — @kit.ShareKit Want + Knock-to-Share"]
            MEM["AgentMemoryService — 3rd-Party AI Memories"]
            FW["PrivacyFirewall — Local PII Scrub · Clutter Filter · 0 Photos Sent"]
            CAL --> FW
            OCR --> FW
            LOC --> FW
            SHR --> FW
            MEM --> FW
        end

        subgraph AI["On-Device AI & Planning"]
            LLM["LocalNeedsService — @kit.DataAugmentationKit localChatModel + Rule Fallback"]
            PLAN["TripPlanner — Needs-Only SenseRequest + ArkData Cache"]
            FW --> LLM --> PLAN
        end

        subgraph UI["Zero-to-One-Click UI & Voice Co-Pilot"]
            HOME["SixtHomePage (Single-Viewport Booking) + ⋯ Overflow Sheet + CarBrowseSheet"]
            VOICE["VoiceCoPilotService — @kit.CoreSpeechKit ASR"]
            CONT["ContinuationService + EntryAbility.onContinue — Distributed Handoff"]
            PLAN --> HOME
            VOICE <--> HOME
            CONT <--> HOME
        end

        subgraph Watchdog["Proactive Trip Watchdog & Self-Heal"]
            WATCH["TripWatchService + TripWatchWorkAbility — @kit.BackgroundTasksKit WorkScheduler + Open-Meteo"]
            ALERT["HealAlertService — NotificationKit · SensorServiceKit · CoreSpeechKit"]
            WATCH --> ALERT
            ALERT --> CAL
        end

        subgraph Surfaces["OS Surfaces (:form & System UI)"]
            WIG["SixthSenseFormAbility & WidgetController — @kit.FormKit 5 Widgets + API 20 LiveForm"]
            LV["LiveViewService — @kit.LiveViewKit Capsule & Lock Screen"]
            HOME --> WIG
            ALERT --> WIG
            WIG --> LV
        end
    end

    API["TripApi (v1 REST Client) — @kit.NetworkKit"]
    BE["Team Backend (/v1/*) — SIXT Stage MCP Steps 1-10 + OSRM + Open-Meteo"]

    PLAN --> API
    HOME --> API
    WATCH --> API
    WIG --> API
    API <--> BE
```

### Repository File Map

| Area | Path | Responsibility |
| --- | --- | --- |
| **API & Config** | `entry/src/main/ets/common/Types.ets`, `TripApi.ets`, `BackendConfig.ets` | Strict-ArkTS `v1` DTOs, HTTP client for all 7 endpoints + `/v1/health`, runtime/rawfile backend config |
| **Entry & Handoff** | `entry/src/main/ets/entryability/EntryAbility.ets`, `services/ContinuationService.ets` | Ability lifecycle, Share Want intake, Widget launch routing, distributed `onContinue` handoff |
| **Main UI & Overflow** | `entry/src/main/ets/pages/SixtHomePage.ets`, `components/Theme.ets`, `components/CarBrowseSheet.ets`, `pages/Index.ets`, `pages/DevServicesPage.ets` | Zero-to-one-click booking screen (`UI_SPEC.md`: Get my car → Book now + Voice Mic → Unlock), with Photos/OCR, AI Memory, Fleet Browse, Demo/Self-Heal, Settings, and Dev links behind `⋯` |
| **On-Device Context** | `entry/src/main/ets/services/CalendarService.ets`, `MediaVisionService.ets`, `LocationService.ets`, `ShareService.ets`, `AgentMemoryService.ets`, `PrivacyFirewall.ets`, `PermissionService.ets` | Native kit readers, local OCR, GPS + MUC airport geofence, Knock-to-Share, local PII redaction (0 photos uploaded) |
| **On-Device AI** | `entry/src/main/ets/services/LocalNeedsService.ets`, `TripPlanner.ets`, `DemoDataService.ets`, `DemoFixtures.ets` | `DataAugmentationKit` `localChatModel` + transparent EN/DE keyword rules, cross-process cached needs, fictional demo data seeding |
| **Voice Co-Pilot** | `entry/src/main/ets/services/VoiceCoPilotService.ets` | On-device `@kit.CoreSpeechKit` `speechRecognizer` (ASR) with graceful emulator fallback; replies are shown, never read aloud |
| **Proactive Self-Heal** | `entry/src/main/ets/services/TripWatchService.ets`, `HealAlertService.ets`, `workscheduler/TripWatchWorkAbility.ets` | `@kit.BackgroundTasksKit` WorkScheduler (20 min OS cycle) + foreground poll, live Open-Meteo weather, Calendar flight-shift watch, Notification/Haptics alert suite |
| **OS Surfaces** | `entry/src/main/ets/widgets/SixthSenseFormAbility.ets`, `WidgetController.ets`, `WidgetUpdater.ets`, `WidgetPlanRunner.ets`, `LiveViewService.ets`, `pages/*`, `liveform/*` | 5 FormKit home-screen widgets (One Tap 2×2, Trip 2×4, Status 2×2, Dashboard 4×4, API 20 Interactive Key 2×2) and LiveViewKit status-bar capsule / lock-screen progress card. One Tap "Find my car" sends a FormKit `call` event that starts `EntryAbility` in the background (no window, `ohos.permission.KEEP_BACKGROUND_RUNNING`); `WidgetPlanRunner` runs the same `TripPlanner.plan()` as the in-app **Get my car** button, without permission dialogs (only already-granted access), and reports each planner step on the widget |
| **Tests** | `entry/src/test/LocalUnit.test.ets`, `entry/src/ohosTest/ets/test/Ability.test.ets` | Host-side Hypium pure-logic unit tests (`LocalUnit`) and on-device instrumented test target (`ohosTest`) |

---

## Real vs. Simulated Capabilities

**No local fallback values:** when the phone does not know something (pickup station, times, driver age, language, currency, destination), the app sends or shows it empty and the backend applies its own defaults. One exception: without a written pickup place, the phone's current place (GPS) is used as the pickup. Fixed demo data exists only in the test profiles and the labeled demo/simulate buttons.

| Capability | Status | Implementation Details |
| --- | --- | --- |
| **Calendar read, writeback & in-place update** | **Real** | `@kit.CalendarKit` reads upcoming 14-day events, writes confirmed SIXT rentals, and updates existing events in place on Self-Heal (`updateEvent`). No demo fallback: if permission is denied or the calendar is empty, no calendar events are sent; an event without a valid start or end time is sent with an empty `start_iso`/`end_iso` (no made-up times), and a rental without a valid pickup time is not written. |
| **Photo selection & On-device OCR** | **Real** | `@kit.MediaLibraryKit` (`PhotoViewPicker`) + `@kit.CoreVisionKit` `textRecognition` runs strictly on-device; raw images never leave the phone (`photos: []`). Fictional test-profile screenshots (`rawfile/demo/*.png`, banner "DEMO DATA - NOT REAL · PROFILE <ID>") are saved to the gallery when a test profile is loaded (`⋯` → Test profiles, `services/TripProfiles.ets`); the library search only uses demo screenshots of the loaded profile. **Get my car** (`TripPlanner.collectPhotos`) first asks for full photo library access (`ohos.permission.READ_IMAGEVIDEO`): if granted, `MediaVisionService.scanRecentLibrary` reads the text of up to 50 of the newest photos from the last 14 days on the phone and keeps the 3 strongest trip photos (≤ 400 characters each); without full access, only photos added via `⋯` → **Add trip photos** are used (no picker opens during Get my car). READ_IMAGEVIDEO is `system_basic` + ACL: whether an auto-signed debug build can install and use it is **unverified**; if the HAP fails to install, remove it from `module.json5`. |
| **GPS & reverse geocoding** | **Real** | `@kit.LocationKit` (`getCurrentLocation`, `getAddressesFromLocation`); no geofence, so `geofence_event` is always `""`. No simulated fallback: when location permission or the location switch is off, or there is no GPS fix, the request carries `location: null` (the One Tap widget, running in the background, uses the last real location instead). |
| **Share receiver & Knock-to-Share** | **Real (with button fallback)** | `@kit.ShareKit` (`systemShare` incoming Wants + `harmonyShare` Knock-to-Share registration). Because emulators lack NFC/NearLink hardware, the Cockpit also exposes a one-tap **Add Co-Driver (`AD`)** button executing the same `POST /v1/copilot` call. |
| **On-device AI needs extraction** | **Real + Rule Fallback** | `@kit.DataAugmentationKit` `localChatModel` checked via `canIUse('SystemCapability.DataAugmentation.LocalChatModel')`. Transparent EN/DE keyword rules run automatically on unsupported devices/emulators; UI labels **On-device AI** vs. **Rule-based**. |
| **Voice Co-Pilot (ASR)** | **Real + Text/Chip Fallback** | `@kit.CoreSpeechKit` `speechRecognizer` (`ohos.permission.MICROPHONE`); no text-to-speech. Gracefully degrades on emulators without speech engines; Quick-Action chips and text input remain available at all times. |
| **Proactive Watchdog & Self-Heal Alerts** | **Real (mixed triggers)** | Real `@kit.BackgroundTasksKit` `WorkScheduler` (20 min cycle), real keyless Open-Meteo live weather HTTP check, real `@kit.CalendarKit` flight-shift watch, and real `@kit.NotificationKit` and `@kit.SensorServiceKit` vibration (alerts are not read aloud). Optional runtime Aviationstack flight key; manual **Simulate Flight Delay / Weather Alert** buttons are clearly labeled for stage demos. |
| **Home-Screen Widgets (5 variants) & LiveForm** | **Real (with 801 fallback)** | `@kit.FormKit` (`SixthSenseFormAbility`) serves One Tap 2×2, Trip 2×4, Status 2×2, Dashboard 4×4, and API 20 Interactive Key 2×2 (`SixthSenseLiveFormAbility`). Emulators returning error `801` fall back to an in-card animation. |
| **Live View capsule & lock-screen card** | **Real (debug)** | `@kit.LiveViewKit` tracks Searching → Staged → Confirmed → On the road → Self-Healed → Ride over using event `PICK_UP`. Works locally in development; production distribution requires AGC approval (mainland China). |
| **Distributed App Continuation** | **Real** | `UIAbility.onContinue` (`continuable: true`) serializes `ContinuationPacket` (`session_id`, `active_screen`, `reservation_id`) and hydrates via `GET /v1/trip/{session_id}` on the receiving device. Requires two signed HarmonyOS devices to exercise end-to-end. |
| **Third-party AI Agent Memories** | **Simulated demo preset + real user input** | `AgentMemoryService` accepts real text memories and loads clearly labeled demo ChatGPT memories with each test profile (`SIMULATED`), scrubbed by `PrivacyFirewall` before leaving the device. |
| **Digital Key lock/climate & One Tap Start/End Ride** | **Simulated** | The SIXT Stage backend has no vehicle telematics or ride-start/end endpoint; lock/climate controls (`SIMULATED TELEMETRY`) and widget Start/End Ride transitions are tracked locally on-device. The key only works from the booked pickup time (countdown in the app and on the One Tap widget); `⋯` → **Demo: skip to pickup time** unlocks it early for demos. |
| **Backend fast mock** | **Simulated (labeled)** | `fast_mock: true` returns fast synthetic SIXT responses labeled **`MOCK DATA`** on UI and widgets; switching `fast_mock: false` calls the live SIXT Stage MCP. |
| **Vehicle images fallback** | **Fallback** | Some SIXT Stage CDN image URLs return HTTP 404; both app pages and widgets fall back cleanly to the bundled `$r('app.media.sixt_car')` illustration. |

---

## Backend `v1` API Contract

The app communicates with the team backend (`entry/src/main/ets/common/TripApi.ets`) over 7 endpoints plus health check (full schemas in [api_contract.md](api_contract.md)):

| Method & Path | Purpose |
| --- | --- |
| `GET /v1/health` | Backend liveness, live MCP, and LLM status check |
| `POST /v1/sense` | Privacy-scrubbed on-device needs/signals → staged `TripState` (SIXT Stage MCP Steps 1–9) |
| `POST /v1/copilot` | Voice/text refinement, Dream Upgrade swap, add-on (`SR`, `AD`, `CS`), protection, or mileage update |
| `POST /v1/confirm` | Explicit Step-10 confirmation → `reservation_id`, `calendar_writeback`, `digital_key` |
| `POST /v1/heal` | Proactive self-heal on `flight_delay`, `weather_alert`, `traffic_jam`, or `geofence_arrival` |
| `POST /v1/cancel` | 2-step cancellation (`confirm: false` fee preview → `confirm: true` finalize) |
| `GET /v1/trip/{session_id}` | Stateless trip hydration for FormKit widgets, Live View, and `onContinue` handoff |
| `POST /v1/cars/search` *(alias `GET /v1/cars`)* | Direct REST fleet browsing & filtering without staging a session |

---

## Setup, Build, Lint, Test & Run

### 1. Prerequisites
- **DevEco Studio** with HarmonyOS SDK **`6.1.0(23)`** (API 23; targets API 20+ compatible platform).
- Optional CLI: **`devecocli` 1.3.12** (installed via the hackathon toolchain setup).
- Signing configuration created locally in DevEco Studio (**never commit** `.p12`, `.cer`, `.p7b`, `.csr`, or signing secrets).

### 2. Configure the Backend URL (Local Only, Git-Ignored)

Option A — bundled local config file (git-ignored):
```bash
cp entry/src/main/resources/rawfile/backend.example.json entry/src/main/resources/rawfile/backend.json
```
Edit `entry/src/main/resources/rawfile/backend.json`:
```json
{
  "base_url": "https://<your-backend-host>",
  "demo_session_id": "",
  "use_mock": false,
  "fast_mock": true
}
```
- Set `"fast_mock": true` for `<50 ms` deterministic mock responses (labeled `MOCK DATA`).
- Set `"fast_mock": false` to run against live **SIXT Stage MCP**.
- Without a backend URL (or with `"use_mock": true`) the app and widgets send no requests and show no stand-in trip.

Option B — runtime override (no rebuild required):
- Open the app → **Settings** (or **Widgets & Live View panel**) → enter the current backend URL (e.g., an active LAN IP or tunnel URL) and toggle `fast_mock`. Values persist in cross-process `ArkData` preferences (`sixt_backend`) and are immediately visible to both the main app and the `:form` widget extension.

### 3. Build, Lint, Test & Install

If `ohpm install` times out over IPv6 on restricted networks, prefix CLI commands with `NODE_OPTIONS=--dns-result-order=ipv4first`.

```bash
# Build HAP (using devecocli)
NODE_OPTIONS=--dns-result-order=ipv4first devecocli build

# Lint ArkTS sources
devecocli check lint

# Install and launch on a connected device or DevEco emulator
devecocli device list
devecocli run --skip-build --module entry --device <serial>
```

Alternative inside **DevEco Studio**:
- **Build:** `Build > Build Hap(s)/APP(s) > Build Hap(s)` (or `./hvigorw assembleHap` in a DevEco shell).
- **Local Unit Tests (no device needed):** Right-click `entry/src/test/LocalUnit.test.ets` → **Run 'LocalUnit.test.ets'** (runs Hypium pure-logic tests for `PrivacyFirewall.scrubPii`, `TripNeeds`, `extractFlightCode`, and `WidgetController.fromTrip`).
- **On-Device Instrumented Tests:** Run `entry/src/ohosTest/ets/test/` against a connected HarmonyOS phone or DevEco emulator for hardware/kit verification.

### 4. Live SIXT Stage Booking Hygiene (2-Step Cancel)
When testing with `fast_mock: false` against the live SIXT Stage MCP, always cancel test reservations afterward using the built-in **2-step cancel** flow in the Cockpit or Surfaces Test Panel (`POST /v1/cancel` with `confirm: false` to preview `cancel_fee`, followed by `confirm: true` to finalize cancellation and stop the Watchdog & Live View).

---

## Development Platform Issues & What Worked Well

In line with the hackathon submission rubric, below are concrete HarmonyOS / DevEco tooling and platform issues encountered during development, how we addressed them, and what worked well:

1. **`ohpm install` hangs / times out over IPv6:** On venue Wi-Fi where IPv6 routing was blackholed, Node.js preferred IPv6 AAAA records for the `ohpm` registry and timed out repeatedly. **Workaround:** Prefix builds with `NODE_OPTIONS=--dns-result-order=ipv4first`.
2. **API 20 Interactive Widget (`LiveForm`) overflow fails on DevEco emulator (error `801`):** Calling `formProvider.requestOverflow` on the DevEco Studio Phone emulator returns BusinessError `801` (capability unsupported). **Workaround:** Catch `801` cleanly and run an in-card fallback animation while preserving true out-of-frame overflow on supported devices.
3. **Cross-process `ArkData` `preferences` caching pitfall (`app` vs. `:form` extension):** HarmonyOS runs `FormExtensionAbility` in a separate `:form` process. Each process caches `preferences` in memory, causing silent stale reads and full-file clobbering when the app and widget processes both wrote keys. **Workaround:** Call `preferences.removePreferencesFromCacheSync(ctx, { name })` immediately before every read and write across `BackendConfig`, `TripSessionStore`, `LiveViewService`, `LocalNeedsService`, and `TripWatchService`.
4. **`LiveViewKit` scenario gap & cross-process sequence error `1003500011`:** LiveViewKit has no car-rental scenario (forcing use of `event: 'PICK_UP'`), requires AppGallery Connect approval for release use (mainland China only; works locally in debug), and rejected rapid updates from the app and `:form` processes with `1003500011` (sequence not strictly increasing when two calls landed in the same second) and `1003500006` (already exists in the other process). **Workaround:** Store a strictly increasing sequence counter in shared preferences, serialize Live View calls in a promise queue, drop late searching animation frames, and retry takeover on `1003500006` / `1003500011`.
5. **`CoreSpeechKit` and `DataAugmentationKit` (`localChatModel`) emulator availability:** DevEco emulators lack system support for `SystemCapability.DataAugmentation.LocalChatModel` and hardware speech pipelines. **Workaround:** Guard all calls with `canIUse(...)` and runtime `try/catch`, automatically falling back to transparent EN/DE keyword rules for needs extraction and quick-action chips / text input for Co-Pilot.
6. **`devecocli` regional restrictions outside mainland China:** Commands including `devecocli auth login`, `devecocli signature generate`, `devecocli check compat`, and `devecocli emulator geolocation/sensor` are region-restricted and fail outside mainland China. **Workaround:** Generate debug signing profiles in DevEco Studio GUI and provide transparent in-app demo controls for sensor/geofence/flight-delay testing on emulators.
7. **Git auto-merge duplicate JSON5 keys in `module.json5`:** Merging two feature branches that added `requestPermissions` at different positions produced a syntactically valid-looking file with two `requestPermissions` keys. **Workaround:** Added explicit duplicate-key JSON/JSON5 validation to branch integration checks.
8. **Application signing issues:** Setting up and maintaining application signing across the team caused repeated friction (machine-local signing configs, restricted CLI signing outside mainland China, and permission/ACL constraints on auto-signed debug builds). **Workaround:** Kept signing material local and out of git (`signingConfigs` configured per machine in DevEco Studio) and coordinated signed builds on machines with working signing profiles.
9. **Cross-platform team development (Linux vs. macOS):** Developing on different machines created workflow friction because one developer was on Linux while another was on macOS, leading to mismatched toolchain availability (DevEco Studio, HarmonyOS SDK, `hvigorw`/`codelinter`, and emulator access) across contributors. **Workaround:** Split work by branch and ran static contract/ArkTS/JSON5 checks on Linux while delegating `hvigorw`/`devecocli` builds, linting, and emulator/device verification to macOS build hosts.

### What Worked Well

- **CLI-driven build, lint, and emulator verification (`devecocli` + `hdc` + `hilog`):** On macOS DevEco hosts, `devecocli build`, `devecocli check lint`, `devecocli run`, `devecocli ui` (layout tree, clicks, screenshots), and `hilog` enabled fast, repeatable terminal and AI-agent verification loops without driving the IDE GUI.
- **First-party `@kit.*` SDK breadth and strict ArkTS typing:** Native kits (`CalendarKit`, `MediaLibraryKit` + `CoreVisionKit` on-device OCR, `LocationKit`, `FormKit`, `BackgroundTasksKit`, `NotificationKit`, `SensorServiceKit`, `ShareKit`) are cleanly typed and integrated out of the box, and strict ArkTS caught DTO/contract mismatches at compile time.
- **FormKit widgets + background `call` handoff:** Starting the full `TripPlanner` from the One Tap home-screen widget via FormKit `call` events (`EntryAbility.callee`) worked cleanly once cross-process `ArkData` cache eviction was in place, keeping widget and app states synchronized.
- **Built-in system symbols and layered app icons:** Using HarmonyOS system symbols (`$r('sys.symbol.*')`) and layered icons allowed consistent, native-looking UI across the main app and widgets without external icon dependencies.
