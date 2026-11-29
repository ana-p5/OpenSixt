# SIXT Sixth Sense — Zero-to-One-Click UI Spec

> **Core Rule:** This app is a **zero-to-one-click booking surface**, not a dashboard, not a configurator, and not a status report. Every element added to the main screen must earn its pixel—**if the user does not need it to tap once and drive away, it does not belong on the main screen.**

---

## 1. Product Philosophy

- **0 clicks (Proactive OS Surfaces):** Home-screen One Tap widget & Lock-Screen Live View surface the ready car automatically from on-device context.
- **1 click (Main App):** Open the app → see **one** clear action → tap once to book.
- **No information overload:** Never explain the AI pipeline, never show raw sensor counts, never list add-on/protection matrices (the car card only shows small icons for the chosen options), never display multi-line rationales on the main screen. The whole magic is that **SIXT already figured it out**.

---

## 2. Strict Information Budget (Hard Limits)

Every state of the main screen (`SixtHomePage.ets`) MUST obey these limits:

| Rule | Hard Limit |
| --- | --- |
| **Scrolling on main screen** | **0** — the entire primary state must fit cleanly in **one viewport** with generous breathing room. |
| **Primary CTA buttons** | **Exactly 1** full-width focal button (`#FF5F00` SIXT Orange). |
| **Text lines on the car stage** | **Max 3**: (1) Car name, (2) 1-line pickup (`MUC · Fri 19:00`), (3) Total price (`352 EUR`). |
| **Secondary controls** | **At most 1–2** quiet, low-contrast controls (e.g. a single Voice Mic icon button, or a subtle `Cancel` / `Share` text action). |
| **Mandatory honesty badge** | Only a tiny `MOCK` tag when running in mock mode (per hackathon rules). |

### Strictly Banned from the Main Screen
Never place any of the following on the primary viewport:
- ❌ Progress checklists or multi-step logs (`Step 1… Step 2… Step 3…`)
- ❌ Privacy summaries / scanned-item counters / `why_car`, `why_protection`, `why_mileage` paragraphs
- ❌ Add-on, protection, or mileage-plan pill grids (allowed: one row of small icon-only chips for the **chosen** protection, mileage plan and add-ons, plus a small `Edit` / `Show` chip that opens the full **Add-ons & options** panel)
- ❌ Fleet search / filter drawers (`CarBrowseSheet`) on the main canvas
- ❌ Text input boxes or Quick-Action chip walls
- ❌ Demo data buttons, Watchdog debug triggers, Backend URL inputs, or `fast_mock` switches
- ❌ Scenic POI cards, split-cost cards, or telemetry readouts

---

## 3. Visual System

- **Canvas:** Pure Obsidian `#08090C` (calm, dark, automotive).
- **Accent:** SIXT Orange `#FF5F00` — reserved **exclusively** for the single primary CTA and the `SIXT` wordmark (plus `#1E6FD9` only when a live Self-Heal alert banner is active, and `#2E9E4F` for confirmed state).
- **Typography:** Large, confident display text for the car name and price; muted `#8A8F98` for the single pickup line. Lots of empty obsidian space.
- **Image fallback:** Always fall back seamlessly to `$r('app.media.sixt_car')` if the remote car PNG returns 404—never render a blank box.

---

## 4. The 3 Main Screen States (Single Viewport, Zero Scroll)

### Top Bar (All States)
- Left: **`SIXT`** wordmark (bold orange).
- Right: subtle **`⋯`** icon (opens the secondary Utility Sheet; nothing else in the header).
- Optional tiny `MOCK` pill next to `SIXT` only when `mode === 'fast_mock'`.

---

### State 1 — Idle (Zero Context / Ready to Sense)
```text
SIXT                                     ⋯


              [ Car Silhouette ]


              (   Get my car   )


         Private · on-device context
```
- **1 tap** (`Get my car`) runs on-device context + local needs extraction + `POST /v1/sense`, updates widgets & Live View silently, and transitions straight to **State 2**.
- While searching: location pin, calendar and photo icons spin one after another (left to right, looping) above a blinking `SEARCHING`; the button reads `Searching…`. The icons are decorative and do not track planner steps. No step list. The One Tap widget shows the same.

---

### State 2 — Staged (One-Click Booking)
```text
SIXT  [MOCK]                             ⋯


              [   Car Image   ]

               BMW X3 xDrive
              MUC · Fri 19:00
                  352 EUR

              (    Book now    )

                   ( 🎙 )
```
- **3 lines only:** Car title, `Station · Day HH:MM`, total price.
- **1 primary CTA:** **`Book now`** → `POST /v1/confirm` + silent Calendar writeback + silent Watchdog start + widgets & Live View update → transitions straight to **State 3**.
- **Voice Co-Pilot (`🎙`):** One circular mic icon below the CTA. Tap to speak (*"Upgrade"*, *"Add ski rack"*, *"Lock it in"*) via `@kit.CoreSpeechKit` ASR; the backend updates the staged car; the reply is not read aloud (no TTS). If ASR is unavailable on an emulator, tapping `🎙` opens a tiny 1-line prompt sheet instead of cluttering the main screen.
- **Dream upgrade (optional):** At most a single quiet 1-line link under the price (`Swap to Porsche Cayenne →`), never a second card.

---

### State 3 — Booked (Drive Away)
```text
SIXT                                     ⋯

           ● Booked · Bay 14
      (or blue pill if Self-Healed)

              [   Car Image   ]

               BMW X3 xDrive
             MUC T2 · Fri 19:00

              (     Unlock     )

           Share key  ·  Cancel
```
- **Booking confirmation:** Right after `Book now` succeeds, a full-screen **Booking confirmed** screen shows the reservation number, car, pickup station and time, return time, total, `Added to your calendar` (only if the calendar write succeeded) and one `Done` button that leads to this state.
- **1 primary CTA:** Until the pickup time (or until **Demo: skip to pickup time** in `⋯`) it is a disabled countdown, **`Unlocks in 2d 4h 12m`** (under a day: `Unlocks in 03:12:05`), with `Simulated key · works from <pickup time>` as subtext. From the pickup time on it becomes **`Unlock`** (toggles lock/unlock with tactile feedback; labeled `Simulated key` in subtle subtext when no physical car is paired).
- **Self-Heal banner:** Only appears if `last_heal_summary` / `alert_banner` is non-empty (1 compact blue pill: e.g. `Flight delayed · Rebooked 21:00`).
- **Footer:** Two quiet text links — `Share key` (Knock-to-Share / add co-driver `AD`) and `Cancel` (2-step inline confirmation: tap once → shows fee → tap `Confirm cancel`).

---

## 5. Everything Else Lives Behind `⋯` (Secondary Sheet)

Tapping `⋯` opens a clean modal/drawer completely separated from the booking surface:
1. **Context inputs:** Add trip photos (local OCR).
2. **Fleet Browse:** Optional `POST /v1/cars/search` browser.
3. **Test profiles:** five fictional trips (Ski weekend, Lake Como getaway, IKEA move, Family holiday, Business trip Berlin), each with a one-line description. Tapping one loads its calendar event, gallery screenshots and AI memories (replacing the previous profile), closes the sheet and returns to **Get my car**; **Clear test profile** removes it again.
4. **Demo & Watchdog** (only with a trip on screen): trigger simulated Flight Delay / Weather Self-Heal, **Demo: skip to pickup time** (only while a booked trip's key countdown is running; makes the key work now in the app and on the One Tap widget), Start over.
5. **Settings & Dev Tools:** Backend URL, `fast_mock` switch, links to `DevServicesPage` and `SurfacesTestPanel`.

---

## 6. OS Surfaces Parity (0-Click / 1-Click)

- **SIXT One Tap Widget (2×2):** Tap once (`Find my car`) → tap once (`Confirm`) → `Booked`. Tapping the car opens State 2/3 directly via `WidgetLaunch`.
- **Live View Capsule:** Max 3 words (`SIXT · Staged 19:00` → `SIXT · Bay 14` → `SIXT · Rebooked 21:00`).
- **App Continuation (`onContinue`):** Hands off directly into State 2 or State 3 on the receiving device with zero setup screens.

---

## 7. Pre-Merge UI Checklist (For Humans & AI Agents)

Before accepting any UI change to `SixtHomePage.ets`:
1. Can a user go from cold launch to confirmed booking in **≤ 2 taps** (or **1 tap** from a widget) with **zero scrolling**?
2. Are there **≤ 3 text lines** describing the car on the main screen?
3. Is there **only 1 orange primary CTA** visible on screen?
4. Are rationales, privacy metrics, demo buttons, and settings hidden behind `⋯`, and is the full add-on/option list only in the **Add-ons & options** panel (opened from the card's `Edit` / `Show` chip)?
