# AI Workflow

This project uses AI-assisted development. Keep this document current and public-safe. Do not include credentials, tokens, personal data, private endpoints, or confidential prompts.

## Tools used

| Model, agent, MCP server, or Agent Skill | Version or source | Role in the project |
| --- | --- | --- |
| Claude Code (CLI / Desktop Code tab) with Claude Opus 5.5 | Anthropic, model ID `claude-opus-5-5` | Person 2 (on-device context services) and Person 3 (FormKit widgets, Live View, documentation): planning, implementation, build/lint |
| `ohos-app-dev` Agent Skill | Bundled with the hackathon starter | Build/install/verify workflow for the ordinary app |
| `devecocli` | 1.3.12 | Build, docs search, device install/launch |
| Antigravity with Gemini 4 Neon | Google DeepMind | Person 2 compliance pass against `api_contract.md` and `TEAM_HANDOFF.md`; branch integration and merge-conflict resolution (`feature/trip-widget` with `origin/main`) |

## Important prompts and instructions

- `AGENTS.md` - repository-wide hackathon constraints and working agreement.
- Team API contract `v1` ("SIXT Sixth Sense", `api_contract.md`): 6 endpoints (+ health) returning a flat `TripState`. Types mirrored in `entry/src/main/ets/common/Types.ets`.
- Person 3 task: "Have a look at the API contract and from the GET request do the widgets. Use whatever fields u need."

## AI-assisted work log

| Date | Tool/model | Request or task | Generated or changed | Human review and validation |
| --- | --- | --- | --- | --- |
| 2026-11-28 | Claude Code (Opus 5.5) | Init git repo, push scaffolding | `.gitignore` additions (signing material, macOS) | User confirmed push to GitHub |
| 2026-11-28 | Claude Code / Opus 5.5 | Person 2: review agent instructions; plan the on-device context services and which parts are real vs. mocked on an API 23 phone | Feature plan (calendar, photos + OCR, location/geofence, share receive, knock-to-share, `/v1/sense` orchestration); kit APIs and permissions checked against the installed SDK's API declarations | Plan reviewed and approved by Person 2; build checked with `hvigorw assembleHap` against the team's API 23 settings |
| 2026-11-28 | Claude Code / Opus 5.5 | Person 2 step F0: typed service stubs for the team | `common/Types.ets` (verbatim copy of api_contract.md section 1); `services/*` stubs returning clearly labeled demo fixtures (`DemoFixtures.ets`, `ContextResult.simulated`); branch-only debug page `pages/DevServicesPage.ets` set as start page on `person2-services` | `hvigorw assembleHap` passes with no ArkTS warnings; `codelinter` reports no defects; not yet run on a device |
| 2026-11-28 | Antigravity / Gemini 4 Neon | Make `person2-services` compliant with `api_contract.md` and `TEAM_HANDOFF.md` | Declared required permissions, `continuable: true`, and Share receiver skills in `module.json5` + `string.json`; wired `EntryAbility` (`onCreate`/`onNewWant`) for context & Share Want handling; implemented real HarmonyOS NEXT kit logic in `PermissionService`, `CalendarService` (`@kit.CalendarKit`), `MediaVisionService` (`@kit.MediaLibraryKit` + `@kit.ImageKit` + `@kit.CoreVisionKit`), `LocationService` (`@kit.LocationKit` + MUC geofence), `ShareService` (`@kit.ShareKit` incoming Want + `knockShare`), and `PrivacyFirewall` (local PII stripping + clutter filtering + `SenseRequest` builder); kept `PhotoOcrService`, `ShareReceiverService`, `KnockShareService`, and `SenseService` as thin delegating facades; updated `DevServicesPage.ets` | Verified kit API signatures against official Huawei HarmonyOS docs and ran static contract/ArkTS checks (zero `any`/`unknown`/`Record`, JSON validity, exact DTO field compliance); `hvigorw`/`codelinter`/device execution not available on this Linux host and still need verification in DevEco Studio / on device |
| 2026-11-28 | Claude Code (Opus 5.5) | FormKit home-screen widget driven by `GET /v1/trip/{session_id}` | `common/Types.ets`, `common/TripApi.ets`, `common/BackendConfig.ets`, `widgets/*`, `form_config.json`, `module.json5` (form extension + INTERNET) | `devecocli build` passes; installed on DevEco emulator "Phone API24"; `bm dump` shows form extension registered. Widget rendering and tap actions not yet verified on the home screen |
| 2026-11-28 | Claude Code (Opus 5.5) | Rename app to SIXT; implement all widget variants and Live View | 2×2, 4×4, API 20 interactive (LiveForm) widgets, `WidgetUpdater`, `LiveViewService`, surfaces test panel, `TripApi.senseDemo/heal` | `devecocli build` passes; installed on DevEco emulator; both form and liveForm extensions registered (`bm dump`); 2×4 widget seen rendering live backend data on home screen. 2×2/4×4/interactive widgets and Live View not yet checked by the user |
| 2026-11-28 | Claude Code (Opus 5.5) | Connect the app to the team backend | Runtime backend URL / `fast_mock` overrides, `TripApi.health/cancel`, full-flow test panel | Contract check script ran all 8 v1 endpoints (fast_mock): every response matched `Types.ets` exactly (no missing/extra keys), 404 for unknown session. App built and installed; in-app flow not yet exercised by the user |
| 2026-11-28 | Claude Code (Opus 5.5) | One Tap booking widget: tap → AI search → car found → open booking | `OneTapCard.ets`, search state machine in `WidgetController`, `SearchRequestProvider`, `WidgetLaunch` (AppStorage handoff), EntryAbility onCreate/onNewWant hook | Build passes, installed on emulator. Live `POST /v1/sense` measured at ~10 s via curl; widget flow (incl. whether the form extension survives a 10 s live search) not yet exercised |
| 2026-11-28 | Antigravity / Gemini 4 Neon | Prepare `feature/trip-widget` for clean merge into `main` | Merged `origin/main` (API 23 target + `person2-services`) into `feature/trip-widget`; resolved conflicts in `Types.ets`, `EntryAbility.ets`, `string.json`, `main_pages.json`, and `AI_WORKFLOW.md`; removed duplicate `requestPermissions` key produced by git auto-merge in `module.json5`; restored `pages/Index` as start page in `EntryAbility.ets`; updated `README.md` target SDK note to `6.1.0(23)` | Verified JSON/JSON5 syntax (no duplicate keys), resource/page/extension path references, relative ArkTS imports, and conflict-free merge status against `origin/main`; `hvigorw`/`devecocli` build and device/emulator run not available on this Linux host and still need verification |
| 2026-11-28 | Antigravity / Gemini 4 Neon | Add third-party AI agent memory data source (`agent_memories: string[]`) to the `SenseRequest` contract and ArkTS services | Added `agent_memories: string[]` to `SenseRequest` in `api_contract.md` (types, contract map, smoke-test curl examples), `TEAM_HANDOFF.md`, and `entry/src/main/ets/common/Types.ets`; added `AgentMemoryService.ets` and `demoAgentMemories()` in `DemoFixtures.ets`; wired PII scrubbing and `simulatedSources` tracking into `PrivacyFirewall.ets`, `SenseService.ets`, and `DevServicesPage.ets`; updated `TripApi.ets` (`senseDemo`) and `SearchRequestProvider.ets` to include `agent_memories: []` | Verified verbatim parity between `api_contract.md` Section 1 and `Types.ets`, validated curl JSON payloads, verified every `SenseRequest` literal across `entry/src/main/ets` includes `agent_memories`, and checked strict ArkTS typing rules (zero `any`/`unknown`/`Record` in code); `hvigorw`/`codelinter` not installed on this Linux host, so DevEco Studio build/lint verification remains pending |
| 2026-11-28 | Antigravity / Gemini 4 Neon | Set public demo backend URL as default in `BackendConfig` on `main` | Set `DEFAULT_BASE_URL` in `entry/src/main/ets/common/BackendConfig.ets` (`useMock` defaults to `false` while keeping `backend.json` and runtime preference overrides working) | Checked strict ArkTS typing and diff; `hvigorw`/device runtime verification pending on build host |
| 2026-11-28 | Claude Code (Opus 5.5) | Show AI-agent usage on the widgets | One Tap: rotating agent stages during search (timer animation, labelled as such in code), AI evidence line from `privacy` after success; 4×4 dashboard shows `why_car` | Confirmed contract/backend have no agent-trace fields; user chose existing fields + animated stages. Build passes, installed; not yet checked on screen by the user |
| 2026-11-28 | Claude Code (Opus 5.5) | One Tap full lifecycle: ride over → Find my car again | `ended` state (return_at passed / cancelled / demo flag), “Ride is over” screen, reset action, test-panel “End ride (demo)” | Contract has no completed status, so end is derived from return_at/cancel; build passes, installed; not yet checked on screen |
| 2026-11-28 | Claude Code (Opus 5.5) | Live View that shows the trip status | Live View now follows the trip lifecycle (searching, staged, confirmed, on the road with time left, self-healed, ride over); fixed cross-process “liveView already exists” failure; stale widget pruning, no repeated 404 image downloads; test-panel “Start ride (demo)” | Exercised on emulator by the agent: Stage → Confirm → Start ride; system log shows `updateLiveView ok … SIXT · 7d 18h left`. Lock-screen appearance not visually checked |
| 2026-11-28 | Claude Code (Opus 5.5) | Fix Live View stuck on “Searching” while widget shows the found car | Root cause from hilog: update rejected with 1003500011 (sequence not increasing; start and update in the same second). Sequence now strictly increasing and shared across processes, Live View calls serialized, late “searching” animation frames dropped | Build passes, installed; the fixed One Tap → Live View sequence not yet re-checked on screen |
| 2026-11-28 | Claude Code (Opus 5.5) | One Tap runs the whole trip from the widget, Live View aligned | Read the team backend repo (`ffaex/hack26`) to align with real states; One Tap phases Success → Confirm (backend) → Booked → Start ride → On the road → End ride (simulated) → Ride is over → Find my car | Agent drove the full cycle on the emulator via widget buttons; each step checked in the UI tree, and hilog showed matching Live View updates (Searching → Staged 19:00 → Bay 14 → 7d 18h left → stop) |
| 2026-11-28 | Antigravity / Gemini 4 Neon | Fix remaining cross-process widget update gaps on `feature/trip-widget-followup` | Evicted preferences cache before writes in `TripSessionStore.write` (`WidgetController.ets`), `LiveViewService.write`/`remember`, and reads+writes in `BackendConfig.ets`; resolved pinned widgets via `formProvider.getPublishedRunningFormInfos()` merged with stored IDs in `WidgetController`; registered `formId` in `SixthSenseFormAbility` `onCastToNormalForm`, `onUpdateForm`, and `onFormEvent`; guarded `KEY_LAST_VIEW` fallback write in `pushAll` with `remember` | Verified API signatures (`getPublishedRunningFormInfos`, `RunningFormInfo`, `removePreferencesFromCacheSync`, `onCastToNormalForm`) against HarmonyOS FormKit/ArkData docs and ran static ArkTS/diff checks; DevEco `hvigorw`/`codelinter` build and emulator verification remain pending on build host |
| 2026-11-28 | Claude Code / Opus 5.5 | One-tap SIXT mock UI with on-device needs extraction (Person 4 left; requested by Person 2) | `pages/SixtHomePage.ets` (new start page); `services/LocalNeedsService.ets` (HarmonyOS on-device `localChatModel` + keyword-rule fallback); `services/TripPlanner.ets` (collect -> extract needs -> send needs only as `ocr_texts` to `POST /v1/sense`); `services/DemoDataService.ets` + fictional `rawfile/demo/*.png` (demo data written through real Calendar/gallery APIs); `PrivacyFirewall` no longer uploads photos; backend client `common/TripApi.ets` + `BackendConfig.ets` copied unchanged from `feature/trip-widget` | `hvigorw assembleHap` passes, no ArkTS warnings in the new files; `codelinter` clean; not yet run on a device (local LLM support on the test phone unverified) |

## Workflow

### Ideation and architecture

[Describe how AI influenced the product idea, scope, architecture, and platform-capability choice.]

### Implementation

[Describe the AI-assisted coding workflow and how generated output was reviewed before acceptance.]

### Testing and debugging

[Record builds, linting, tests, device/emulator runs, UI inspection, logs, screenshots, and manual checks.]

## Unsuccessful approaches

- `ohpm install` timed out repeatedly: Node connected to the ohpm CDN over IPv6, which was unreachable on the venue network. Building with `NODE_OPTIONS=--dns-result-order=ipv4first` fixed it.

## Known limitations

- Early on 2026-11-28 the team backend did not serve `/v1/*` yet, so widgets used a labelled local MOCK `TripState`; the backend now serves all routes. Trips staged with `fast_mock: true` are labelled MOCK DATA on the widgets.
- The DevEco emulator rejects API 20 interactive-widget overflow (error 801); an in-card animation is used as fallback.
- Backend car image URLs currently return 404; widgets fall back to a bundled car illustration.

## Lessons learned

- Git auto-merge can silently create duplicate JSON keys when two branches add the same section (`requestPermissions`) in different positions of `module.json5`; always run a duplicate-key JSON/JSON5 check after merging HarmonyOS manifests.

## AI feature disclosure

Complete this section only if AI is part of the product itself; otherwise write "Not applicable."

- Model or service: (1) On-device: HarmonyOS `DataAugmentationKit` `localChatModel` (system-provided local LLM, API 20+; the API does not name the underlying model) and CoreVisionKit `textRecognition` (on-device OCR). (2) Remote: the team backend (Person 1) chooses the car from SIXT Stage data; see the backend's own documentation for its model use.
- Inference flow: Hybrid. On the phone, calendar events, location, shared items and the text read from user-selected photos are turned into a short list of trip needs (people, child seat, automatic, winter, luggage, destination, pickup/return). Only those needs lines are sent to the backend as `SenseRequest.ocr_texts`; the backend returns the suggested car (`TripState`).
- Data handling and privacy: Photos never leave the device (only text is read from them, no recognition of picture content). The one-tap flow sends only the needs lines: no calendar entries, photo text, shared items or coordinates. Free text is scrubbed of common PII patterns on-device (`PrivacyFirewall`). Nothing is stored by the app beyond the session; demo data is fictional and marked DEMO.
- Failure and fallback behavior: If the phone lacks the local LLM capability, `init()` fails, the model times out (45 s) or returns invalid JSON, transparent keyword rules extract the needs instead; the UI shows "Rule-based" vs "On-device AI". Inputs that fell back to demo data are listed in the UI. Backend errors or a missing backend URL are shown as a message; no car is invented.
- Evaluation: Not yet evaluated on a device. Planned: run the one-tap flow on the API 23 test phone with the bundled demo data and compare extracted needs against the expected values (4 people, automatic, winter, 2 snowboards, St. Anton/Austria, pickup Munich Airport).
