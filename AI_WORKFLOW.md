# AI Workflow

This project uses AI-assisted development. Keep this document current and public-safe. Do not include credentials, tokens, personal data, private endpoints, or confidential prompts.

## Tools used

| Model, agent, MCP server, or Agent Skill | Version or source | Role in the project |
| --- | --- | --- |
| [Tool name] | [Version/source] | [Ideation, implementation, review, testing, debugging, etc.] |
| Claude Code (CLI agent) with Claude Opus 5.5 | Anthropic, model ID `claude-opus-5-5` | Person 2 (on-device context services): repo/instruction review, feature planning, implementation, build and lint |
| Antigravity with Gemini 4 Neon | Google DeepMind | Person 2 compliance pass against `api_contract.md` and `TEAM_HANDOFF.md`: real HarmonyOS NEXT kit implementations, `PrivacyFirewall`, `MediaVisionService`, `ShareService`, permissions, and static verification |

## Important prompts and instructions

- `AGENTS.md` - repository-wide hackathon constraints and working agreement.
- [Summarize the important project prompt or reusable instruction. Include the full public-safe text when practical.]

## AI-assisted work log

| Date | Tool/model | Request or task | Generated or changed | Human review and validation |
| --- | --- | --- | --- | --- |
| [YYYY-MM-DD] | [Tool/model] | [Prompt summary] | [Files/design/code] | [How it was checked] |
| 2026-11-28 | Claude Code / Opus 5.5 | Person 2: review agent instructions; plan the on-device context services and which parts are real vs. mocked on an API 23 phone | Feature plan (calendar, photos + OCR, location/geofence, share receive, knock-to-share, `/v1/sense` orchestration); kit APIs and permissions checked against the installed SDK's API declarations | Plan reviewed and approved by Person 2; build checked with `hvigorw assembleHap` against the team's API 23 settings |
| 2026-11-28 | Claude Code / Opus 5.5 | Person 2 step F0: typed service stubs for the team | `common/Types.ets` (verbatim copy of api_contract.md section 1); `services/*` stubs returning clearly labeled demo fixtures (`DemoFixtures.ets`, `ContextResult.simulated`); branch-only debug page `pages/DevServicesPage.ets` set as start page on `person2-services` | `hvigorw assembleHap` passes with no ArkTS warnings; `codelinter` reports no defects; not yet run on a device |
| 2026-11-28 | Antigravity / Gemini 4 Neon | Make `person2-services` compliant with `api_contract.md` and `TEAM_HANDOFF.md` | Declared required permissions, `continuable: true`, and Share receiver skills in `module.json5` + `string.json`; wired `EntryAbility` (`onCreate`/`onNewWant`) for context & Share Want handling; implemented real HarmonyOS NEXT kit logic in `PermissionService`, `CalendarService` (`@kit.CalendarKit`), `MediaVisionService` (`@kit.MediaLibraryKit` + `@kit.ImageKit` + `@kit.CoreVisionKit`), `LocationService` (`@kit.LocationKit` + MUC geofence), `ShareService` (`@kit.ShareKit` incoming Want + `knockShare`), and `PrivacyFirewall` (local PII stripping + clutter filtering + `SenseRequest` builder); kept `PhotoOcrService`, `ShareReceiverService`, `KnockShareService`, and `SenseService` as thin delegating facades; updated `DevServicesPage.ets` | Verified kit API signatures against official Huawei HarmonyOS docs and ran static contract/ArkTS checks (zero `any`/`unknown`/`Record`, JSON validity, exact DTO field compliance); `hvigorw`/`codelinter`/device execution not available on this Linux host and still need verification in DevEco Studio / on device |
| 2026-11-28 | Claude Code / Opus 5.5 | One-tap SIXT mock UI with on-device needs extraction (Person 4 left; requested by Person 2) | `pages/SixtHomePage.ets` (new start page); `services/LocalNeedsService.ets` (HarmonyOS on-device `localChatModel` + keyword-rule fallback); `services/TripPlanner.ets` (collect -> extract needs -> send needs only as `ocr_texts` to `POST /v1/sense`); `services/DemoDataService.ets` + fictional `rawfile/demo/*.png` (demo data written through real Calendar/gallery APIs); `PrivacyFirewall` no longer uploads photos; backend client `common/TripApi.ets` + `BackendConfig.ets` copied unchanged from `feature/trip-widget` | `hvigorw assembleHap` passes, no ArkTS warnings in the new files; `codelinter` clean; not yet run on a device (local LLM support on the test phone unverified) |

## Workflow

### Ideation and architecture

[Describe how AI influenced the product idea, scope, architecture, and platform-capability choice.]

### Implementation

[Describe the AI-assisted coding workflow and how generated output was reviewed before acceptance.]

### Testing and debugging

[Record builds, linting, tests, device/emulator runs, UI inspection, logs, screenshots, and manual checks.]

## Unsuccessful approaches

- [What was tried, why it failed, and what changed afterward.]

## Known limitations

- [Product, platform, model, data, testing, or tooling limitation.]

## Lessons learned

- [Concise lesson that would help reproduce or improve the work.]

## AI feature disclosure

Complete this section only if AI is part of the product itself; otherwise write "Not applicable."

- Model or service: (1) On-device: HarmonyOS `DataAugmentationKit` `localChatModel` (system-provided local LLM, API 20+; the API does not name the underlying model) and CoreVisionKit `textRecognition` (on-device OCR). (2) Remote: the team backend (Person 1) chooses the car from SIXT Stage data; see the backend's own documentation for its model use.
- Inference flow: Hybrid. On the phone, calendar events, location, shared items and the text read from user-selected photos are turned into a short list of trip needs (people, child seat, automatic, winter, luggage, destination, pickup/return). Only those needs lines are sent to the backend as `SenseRequest.ocr_texts`; the backend returns the suggested car (`TripState`).
- Data handling and privacy: Photos never leave the device (only text is read from them, no recognition of picture content). The one-tap flow sends only the needs lines: no calendar entries, photo text, shared items or coordinates. Free text is scrubbed of common PII patterns on-device (`PrivacyFirewall`). Nothing is stored by the app beyond the session; demo data is fictional and marked DEMO.
- Failure and fallback behavior: If the phone lacks the local LLM capability, `init()` fails, the model times out (45 s) or returns invalid JSON, transparent keyword rules extract the needs instead; the UI shows "Rule-based" vs "On-device AI". Inputs that fell back to demo data are listed in the UI. Backend errors or a missing backend URL are shown as a message; no car is invented.
- Evaluation: Not yet evaluated on a device. Planned: run the one-tap flow on the API 23 test phone with the bundled demo data and compare extracted needs against the expected values (4 people, automatic, winter, 2 snowboards, St. Anton/Austria, pickup Munich Airport).
