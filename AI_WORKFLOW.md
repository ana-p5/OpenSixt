# AI Workflow

This project uses AI-assisted development. Keep this document current and public-safe. Do not include credentials, tokens, personal data, private endpoints, or confidential prompts.

## Tools used

| Model, agent, MCP server, or Agent Skill | Version or source | Role in the project |
| --- | --- | --- |
| Claude Code (Claude Opus 5.5) | Anthropic, Claude desktop app (Code tab) | Implementation, build/debug, documentation |
| `ohos-app-dev` Agent Skill | Bundled with the hackathon starter | Build/install/verify workflow for the ordinary app |
| `devecocli` | 1.3.12 | Build, docs search, device install/launch |

## Important prompts and instructions

- `AGENTS.md` - repository-wide hackathon constraints and working agreement.
- Team API contract `v1` ("SIXT Sixth Sense", shared by a teammate): 6 endpoints returning a flat `TripState`. Types mirrored in `entry/src/main/ets/common/Types.ets`.
- Person 3 task: "Have a look at the API contract and from the GET request do the widgets. Use whatever fields u need."

## AI-assisted work log

| Date | Tool/model | Request or task | Generated or changed | Human review and validation |
| --- | --- | --- | --- | --- |
| 2026-11-28 | Claude Code (Opus 5.5) | Init git repo, push scaffolding | `.gitignore` additions (signing material, macOS) | User confirmed push to GitHub |
| 2026-11-28 | Claude Code (Opus 5.5) | FormKit home-screen widget driven by `GET /v1/trip/{session_id}` | `common/Types.ets`, `common/TripApi.ets`, `common/BackendConfig.ets`, `widgets/*`, `form_config.json`, `module.json5` (form extension + INTERNET) | `devecocli build` passes; installed on DevEco emulator "Phone API24"; `bm dump` shows form extension registered. Widget rendering and tap actions not yet verified on the home screen |
| 2026-11-28 | Claude Code (Opus 5.5) | Rename app to SIXT; implement all widget variants and Live View | 2×2, 4×4, API 20 interactive (LiveForm) widgets, `WidgetUpdater`, `LiveViewService`, surfaces test panel, `TripApi.senseDemo/heal` | `devecocli build` passes; installed on DevEco emulator; both form and liveForm extensions registered (`bm dump`); 2×4 widget seen rendering live backend data on home screen. 2×2/4×4/interactive widgets and Live View not yet checked by the user |
| 2026-11-28 | Claude Code (Opus 5.5) | Connect the app to the team backend | Runtime backend URL / `fast_mock` overrides, `TripApi.health/cancel`, full-flow test panel | Contract check script ran all 8 v1 endpoints (fast_mock): every response matched `Types.ets` exactly (no missing/extra keys), 404 for unknown session. App built and installed; in-app flow not yet exercised by the user |
| 2026-11-28 | Claude Code (Opus 5.5) | One Tap booking widget: tap → AI search → car found → open booking | `OneTapCard.ets`, search state machine in `WidgetController`, `SearchRequestProvider`, `WidgetLaunch` (AppStorage handoff), EntryAbility onCreate/onNewWant hook | Build passes, installed on emulator. Live `POST /v1/sense` measured at ~10 s via curl; widget flow (incl. whether the form extension survives a 10 s live search) not yet exercised |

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

- [Concise lesson that would help reproduce or improve the work.]

## AI feature disclosure

Complete this section only if AI is part of the product itself; otherwise write "Not applicable."

- Model or service: [Name/version/provider]
- Inference flow: [On-device, remote, or hybrid; inputs and outputs]
- Data handling and privacy: [What leaves the device, retention, consent, and safeguards]
- Failure and fallback behavior: [How errors, latency, offline use, and unsafe output are handled]
- Evaluation: [Test cases, quality measures, human review, and known model limitations]
