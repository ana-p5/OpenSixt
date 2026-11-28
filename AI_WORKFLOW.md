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

- Model or service: [Name/version/provider]
- Inference flow: [On-device, remote, or hybrid; inputs and outputs]
- Data handling and privacy: [What leaves the device, retention, consent, and safeguards]
- Failure and fallback behavior: [How errors, latency, offline use, and unsafe output are handled]
- Evaluation: [Test cases, quality measures, human review, and known model limitations]
