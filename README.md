# OpenSixt — SIXT Sixth Sense (HarmonyOS)

HarmonyOS app (API 20+, targets 6.1.0(23)) for the team's "SIXT Sixth Sense" trip assistant. The app talks to the team backend through the `v1` API contract; shared types live in `entry/src/main/ets/common/Types.ets`.

## Setup

1. Backend config (local only, git-ignored):
   ```bash
   cp entry/src/main/resources/rawfile/backend.example.json entry/src/main/resources/rawfile/backend.json
   ```
   - `base_url`: backend base URL (e.g. the current tunnel URL; never commit it)
   - `demo_session_id`: optional session to show before the app has staged one
   - `use_mock`: `true` renders a local **MOCK** trip (labelled "MOCK DATA" on the widget) instead of calling the backend
   - `fast_mock` (optional, default `true`): sent with `POST /v1/sense`; `false` uses the live SIXT Stage MCP
   - The backend URL and `fast_mock` can also be changed at runtime in the app's test panel (stored on the device, no rebuild), e.g. when the cloudflared tunnel URL changes.
2. Build and install:
   ```bash
   devecocli build
   devecocli run --skip-build --module entry --device <serial>
   ```
   If `ohpm install` times out, the network may be blocking IPv6: prefix the build with `NODE_OPTIONS=--dns-result-order=ipv4first`.

## OS surfaces (Person 3) — `entry/src/main/ets/widgets/`

| Surface | Kit | Files | Data |
|---|---|---|---|
| **SIXT One Tap** 2×2 widget | FormKit | `pages/OneTapCard.ets`, `SearchRequestProvider.ets` | whole trip from the home screen: Find my car → Searching (AI stages, `POST /v1/sense`) → Success! [Confirm] (`POST /v1/confirm`) → Booked [Start ride] → On the road [End ride] → Ride is over → Find my car. Start/End ride are simulated on the device (backend has no unlock/ride endpoint). Card tap opens the app (`screen=booking`, `session_id`) |
| **SIXT Trip** 2×4 widget | FormKit | `pages/WidgetCard.ets` | `widget_card` + Confirm / Swap |
| **SIXT Status** 2×2 widget | FormKit | `pages/CompactCard.ets` | badge, car, pickup countdown / bay |
| **SIXT Trip Dashboard** 4×4 widget | FormKit | `pages/DashboardCard.ets` | + `world` weather/route, add-ons, Open Co-Pilot |
| **SIXT Key** interactive 2×2 widget | FormKit LiveForm (API 20) | `pages/KeyCard.ets`, `liveform/*` | tap or Confirm → car drives out of the card frame |
| **Live View** capsule + lock-screen card | LiveViewKit | `LiveViewService.ets`, `WidgetController.syncLiveView` | follows the whole trip: Searching → staged/confirmed (`live_view`) → on the road (time left until `return_at`) → self-healed (`alert_banner`) → Ride over / Cancelled |

- One Tap: the search runs in `SixthSenseFormAbility` (`WidgetController.startSearch`); the request comes from `SearchRequestProvider.build()` — Person 2 replaces its body with the PrivacyFirewall request. Opening the app from a widget or Live View sets AppStorage `widgetScreen`, `widgetSessionId`, `widgetLaunchSeq` (`WidgetLaunch.ets`) for the app UI to route on.
- All widgets are served by `SixthSenseFormAbility` and refresh from `GET /v1/trip/{session_id}` (on add, every 30 min, after actions).
- Actions: Confirm → `POST /v1/confirm`; Swap → `POST /v1/copilot` (`swap_offer_id`); taps open the app (`screen` param: `copilot` / `cockpit`).
- The car image is downloaded and passed as a `memory://` form image (widgets cannot load network images); fallback is a bundled SIXT car SVG.
- App integration (Person 4): `WidgetUpdater.pushTripToWidget(ctx, trip)` on every `TripState` change and `LiveViewService.startOrUpdateLiveView(ctx, trip.live_view)` (app must be in the foreground to start a Live View).
- The Live View state is shared between the app and widget processes via preferences, so either can update it; it is synced after every widget update.
- Live View has no car-rental scenario; it uses `PICK_UP`. Release use needs AGC approval (mainland China only); it works locally for development.
- The interactive widget animation only runs on devices that support it (others return error 801 and keep the normal widget).
- `pages/SixtHomePage.ets` is the start screen (SIXT one-tap trip planner with on-device needs extraction); `pages/Index.ets` (`SurfacesTestPanel`) is reachable via Settings → Widgets & Live View panel (backend URL + `fast_mock` toggle, and buttons for sense → swap → confirm → heal → two-step cancel against the team backend, each pushing the result to all widgets and the Live View).
- Photos on "Plan my trip" (`TripPlanner.collectPhotos`): the app asks for full photo library access (`ohos.permission.READ_IMAGEVIDEO`). If granted, `MediaVisionService.scanRecentLibrary` reads the text of up to 50 of the newest photos from the last 14 days on the phone, and passes on the text of the 3 strongest trip photos (at most 400 characters each). Otherwise the photo picker opens with a trip text hint and a 14-day filter. Photos never leave the phone. **READ_IMAGEVIDEO is a `system_basic` permission that needs an ACL in the signing profile**; whether a DevEco auto-signed debug build can install and use it is not yet verified. If the HAP fails to install, remove that permission from `module.json5`.

## Open backend gaps (for Person 1)

- No endpoint to unlock the car / start or end the ride: `digital_key.locked` never changes and `status` has no `active`/`completed`. The widgets simulate Start ride / End ride on the device; a `POST /v1/key` or ride-status field would make it real.
- Car image URLs (`vehicle.image_url` / `widget_card.car_image_url`) return HTTP 404.

## Development platform issues

- `ohpm install` timed out over IPv6 on the venue network; worked with `NODE_OPTIONS=--dns-result-order=ipv4first`.
