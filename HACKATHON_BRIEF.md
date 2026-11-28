# Hackathon Brief

## Pitch

**User problem:** Booking a rental car for a real multi-person trip (flights, ski/luggage gear, winter cross-border travel, automatic-only preferences) forces travelers to manually copy details across calendar, email, photos, and rental apps — and re-book manually when flights are delayed or destination weather deteriorates.

**Desired demonstration:** Show **SIXT Sixth Sense**, a zero-form, privacy-first HarmonyOS NEXT car rental assistant that:
1. Senses trip needs on-device from Calendar, photo OCR, GPS/geofence, shared links, and AI agent memories while stripping PII locally and uploading zero raw photos.
2. Stages a tailored SIXT car via one tap (in-app or directly from the **SIXT One Tap** home-screen widget) with transparent provenance and a 1-tap **Dream Upgrade** swap.
3. Lets the traveler refine the booking via **Voice Co-Pilot** (or quick chips/text), explicitly confirm (Step 10) with automatic HarmonyOS Calendar writeback, and follow the trip across 5 FormKit widgets + Lock-Screen Live View.
4. Proactively monitors the confirmed trip via a native **WorkScheduler** watchdog (live Open-Meteo weather + Calendar flight-shift detection) and runs **Self-Heal** with native notification, haptics, TTS briefing, dialer handoff, and in-place Calendar/widget/Live View updates.

**Lead challenge theme:** **Intelligence** (reinforced by **Unification** across home-screen widgets, Lock-Screen Live View, Knock-to-Share, and distributed continuation).

**Distinctive platform capability:** Deep native HarmonyOS NEXT (API 23 / 20+) integration combining `@kit.DataAugmentationKit` (`localChatModel`), `@kit.CoreVisionKit` (on-device OCR), `@kit.CoreSpeechKit` (ASR + TTS), `@kit.CalendarKit` (read/write/in-place update), `@kit.LocationKit` (GPS + MUC GNSS geofence), `@kit.ShareKit` (incoming Wants + Knock-to-Share), `@kit.BackgroundTasksKit` (`WorkScheduler`), `@kit.NotificationKit`, `@kit.SensorServiceKit`, `@kit.TelephonyKit`, `@kit.FormKit` (5 widgets including API 20 `LiveFormExtensionAbility`), `@kit.LiveViewKit`, and distributed `UIAbility.onContinue`.

## Target

- Platform: HarmonyOS NEXT
- API level: Targets `6.1.0(23)` (API 23; API 20+ compatible)
- Device type: Phone (primary); `tablet`, `car`, and `wearable` declared in `module.json5` with `continuable: true`
- Validation target: DevEco Studio Phone Emulator (API 24) and HarmonyOS NEXT API 23 physical phone

## Intended user flow

1. **Seed or use real on-device clues:** User has upcoming travel events in HarmonyOS Calendar, optionally picks trip photos for on-device OCR (`MediaVisionService`) or toggles AI Agent Memories (`AgentMemoryService`), or taps **Demo** to populate fictional Alpine Ski data via real OS APIs.
2. **One-tap privacy-safe sensing:** User taps **Plan my trip** in `SixtHomePage` (or **Find my car** on the 2×2 **SIXT One Tap** home-screen widget). `PrivacyFirewall` scrubs PII locally, `LocalNeedsService` extracts structured trip needs on-device (`localChatModel` or rule fallback), and `TripPlanner` sends only scrubbed needs/window/memories to `POST /v1/sense`.
3. **Review & Dream Upgrade:** App renders the staged SIXT vehicle, transparent provenance (`why_car`, `why_protection`, `why_mileage`), live world context (OSRM route + Open-Meteo weather), privacy proof (`0 photos sent · 0 PII leaked`), and a 1-tap **Dream Upgrade** swap (`POST /v1/copilot`).
4. **Multimodal Co-Pilot customization:** User taps the Mic button (`CoreSpeechKit` ASR) or Quick-Action chips/pills to adjust add-ons (e.g., Ski rack), protection, or mileage; `trip.spoken_reply` is spoken via `CoreSpeechKit` TTS and pushed to all widgets + Live View.
5. **Confirm & Cockpit:** User taps **Confirm & Lock In** (`POST /v1/confirm`, Step 10). The app writes the rental to HarmonyOS Calendar, pushes the confirmed state to all 5 FormKit widgets and the Live View capsule, registers Knock-to-Share (`ADD_CO_DRIVER`), activates the Cockpit (reservation ID, bay hint, Digital Key, scenic POI), and starts `TripWatchService` (`WorkScheduler` + foreground watchdog).
6. **Proactive Self-Heal:** When the watchdog detects a flight delay or severe weather shift (or via the labeled demo trigger), `POST /v1/heal` re-stages/rebooks the trip and triggers `HealAlertService`: in-place Calendar update, high-priority notification, haptic pulse, TTS briefing, optional SIXT dialer launch, and blue alert banner across widgets + Live View.
7. **Distributed Handoff & Clean Teardown:** `EntryAbility.onContinue` hands the active session to another HarmonyOS device (`GET /v1/trip/{session_id}`). After testing, the user runs the **2-step cancel** (`POST /v1/cancel` preview → confirm) to keep SIXT Stage clean.

## Acceptance checks

- [ ] `devecocli build` / `hvigorw assembleHap` succeeds for API 23 (`6.1.0(23)`) with strict ArkTS and `codelinter` clean.
- [ ] Local Hypium unit tests (`entry/src/test/LocalUnit.test.ets`) pass for `PrivacyFirewall.scrubPii`, `TripNeeds`, `extractFlightCode`, and `WidgetController.fromTrip`.
- [ ] One-tap **Plan my trip** executes `PrivacyFirewall` → `LocalNeedsService` → `POST /v1/sense` with `photos: []`, `pii_leaked: 0`, and displays a staged `TripState` with car image fallback on 404.
- [ ] Dream Upgrade swap, add-on/protection/mileage toggles, and Voice/Chip Co-Pilot update the trip via `POST /v1/copilot` and sync all pinned FormKit widgets and the Live View capsule.
- [ ] Confirm (`POST /v1/confirm`) writes the booking to HarmonyOS Calendar, starts `TripWatchService`, and opens the Cockpit.
- [ ] Self-Heal (`POST /v1/heal`) updates Calendar in place, fires native Notification + Haptics + TTS, and displays the blue alert banner on widgets and Live View.
- [ ] 2-step cancel previews `cancel_fee`, finalizes cancellation, stops Watchdog and Live View, and clears continuation state.

## Scope boundaries

- **In scope:** Native HarmonyOS NEXT ArkTS client, on-device context collection & PII firewall, on-device needs extraction (`localChatModel` + rule fallback), Voice Co-Pilot (ASR + TTS + chips/text), full `v1` backend integration (including direct REST fleet browse `POST /v1/cars/search`), 5 FormKit widgets (incl. One Tap & API 20 LiveForm), LiveViewKit lifecycle sync, WorkScheduler Trip Watchdog & Self-Heal alert suite, Knock-to-Share co-driver flow, distributed `onContinue` handoff, and Hypium local unit tests.
- **Out of scope:** Production AppGallery Connect signing/release approval (LiveViewKit production listing is mainland-China gated), real payment processing, real OEM vehicle telematics/NFC key provisioning, and automated UI testing of multi-device hardware transfers without two physical phones.
- **Mocked or simulated behavior:**
  - `fast_mock: true` backend mode (clearly badged **`MOCK DATA`** on app and widgets) alongside real `fast_mock: false` SIXT Stage MCP mode.
  - `DemoDataService` / `DemoFixtures` fictional Alpine Ski data when OS permissions are denied or demo buttons are tapped (listed under simulated sources in the UI).
  - Transparent keyword-rule fallback when `DataAugmentationKit` `localChatModel` is unavailable on emulators/devices (badged **Rule-based** vs. **On-device AI**).
  - Digital Key lock/climate controls (`SIMULATED TELEMETRY`) and One Tap widget Start/End Ride state (SIXT Stage has no vehicle telematics endpoint).
  - Manual **Simulate Flight Delay** / **Simulate Weather Alert** buttons for live demos when no runtime Aviationstack key is set (live Open-Meteo weather and Calendar flight-shift detection remain real).
  - Rotating One Tap widget searching stage messages (timer animation while `POST /v1/sense` runs) and bundled car SVG fallback when SIXT CDN image URLs return HTTP 404.

## First-minute narrative

*"Planning a ski weekend for four shouldn't mean filling out twenty rental fields or scrambling at the gate when Lufthansa delays your flight. On this HarmonyOS NEXT phone, SIXT Sixth Sense reads your Calendar, boarding-pass OCR, GPS, and AI memories completely on-device — scrubbing all PII locally and uploading zero photos. One tap on the home screen or inside the app stages the exact automatic AWD SUV with a ski rack and winter protection from SIXT, explains why, and updates your Live View capsule and widgets simultaneously. Ask the Voice Co-Pilot for a Dream Upgrade or tap Confirm — your rental lands straight in HarmonyOS Calendar and activates a native WorkScheduler watchdog. If your flight slips two hours or heavy snow hits St. Anton, Sixth Sense automatically self-heals the booking, updates your calendar in place, buzzes your phone with a spoken briefing, and turns your Lock-Screen Live View blue before you even reach Munich Airport."*
