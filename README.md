# OpenSixt — SIXT Sixth Sense (HarmonyOS)

HarmonyOS app (API 20+, targets 6.1.1(24)) for the team's "SIXT Sixth Sense" trip assistant. The app talks to the team backend through the `v1` API contract; shared types live in `entry/src/main/ets/common/Types.ets`.

## Setup

1. Backend config (local only, git-ignored):
   ```bash
   cp entry/src/main/resources/rawfile/backend.example.json entry/src/main/resources/rawfile/backend.json
   ```
   - `base_url`: backend base URL (e.g. the current tunnel URL; never commit it)
   - `demo_session_id`: optional session to show before the app has staged one
   - `use_mock`: `true` renders a local **MOCK** trip (labelled "MOCK DATA" on the widget) instead of calling the backend
2. Build and install:
   ```bash
   devecocli build
   devecocli run --skip-build --module entry --device <serial>
   ```
   If `ohpm install` times out, the network may be blocking IPv6: prefix the build with `NODE_OPTIONS=--dns-result-order=ipv4first`.

## Service widget (`@kit.FormKit`)

`entry/src/main/ets/widgets/` — 2×4 home-screen card for the staged rental.

- Data: `GET /v1/trip/{session_id}` → `TripState.widget_card` (+ `vehicle.subtitle`, `dream_upgrade.offer_id`, `mode`).
- Actions: **Confirm** → `POST /v1/confirm`; **Swap** (shown when `upgrade_hint` is set) → `POST /v1/copilot` with `swap_offer_id`; card tap opens the app.
- Refresh: on add, every 30 min (`updateDuration`), and after actions. The car image is downloaded and passed to the card as a `memory://` image, because widgets cannot load network images directly.
- App integration: after `POST /v1/sense`, call `TripSessionStore.setSessionId(ctx, trip.session_id)` and `WidgetController.refreshAll(ctx)` (from `widgets/WidgetController.ets`).

## Development platform issues

- `ohpm install` timed out over IPv6 on the venue network; worked with `NODE_OPTIONS=--dns-result-order=ipv4first`.
