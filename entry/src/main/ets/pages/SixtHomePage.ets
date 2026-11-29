// SIXT Sixth Sense — Zero-to-One-Click Booking Surface.
// Strictly follows UI_SPEC.md: single viewport, zero scroll on the main canvas,
// 1 orange primary CTA, <= 3 lines on the car stage, and all secondary/demo/settings
// tools tucked behind the top-right overflow menu (⋯).
import { common } from '@kit.AbilityKit';
import { BackendConfig } from '../common/BackendConfig';
import { TripApi } from '../common/TripApi';
import { ConfigOption, CopilotRequest, HealRequest, PhotoInput, TripState } from '../common/Types';
import { CarBrowseSheet } from '../components/CarBrowseSheet';
import { addonSymbol, mileageSymbol, protectionSymbol } from '../components/OptionIcons';
import {
  COLOR_BG_BOTTOM,
  COLOR_BG_MID,
  COLOR_BG_TOP,
  COLOR_CARD,
  COLOR_CHIP,
  COLOR_DANGER,
  COLOR_ELEVATED,
  COLOR_GREEN,
  COLOR_GREEN_DIM,
  COLOR_HAIRLINE,
  COLOR_HEAL_BLUE,
  COLOR_MUTED,
  COLOR_OBSIDIAN,
  COLOR_ORANGE,
  COLOR_ORANGE_DIM,
  COLOR_STAGE_GLOW,
  COLOR_SURFACE,
  COLOR_TEXT_PRIMARY,
  COLOR_TEXT_SECONDARY,
  CONTROL_HEIGHT,
  CTA_HEIGHT,
  RADIUS_SHEET,
  SPACE_GUTTER,
  TOP_BAR_HEIGHT,
  TYPE_BODY,
  TYPE_CAPTION,
  TYPE_DISPLAY,
  TYPE_PRICE,
  TYPE_SUB,
  TYPE_TITLE,
  PriceValue,
  STUDIO_COPPER,
  STUDIO_COPPER_CLEAR,
  STUDIO_STOPS_BOTTOM,
  STUDIO_STOPS_FLOOR,
  STUDIO_STOPS_MID,
  STUDIO_STOPS_TOP,
  countdownLabel,
  currencySymbol,
  formatMoney,
  formatPriceLabel,
  parsePrice,
  prettyTripTime,
  rentalDays
} from '../components/Theme';
import { CalendarService } from '../services/CalendarService';
import { ContextResult } from '../services/ContextResult';
import { ContinuationService } from '../services/ContinuationService';
import { HealAlertService } from '../services/HealAlertService';
import { MediaVisionService } from '../services/MediaVisionService';
import { p2Error, p2Info, p2Warn } from '../services/P2Log';
import { ShareService } from '../services/ShareService';
import { TripPlanner, TripPlanResult } from '../services/TripPlanner';
import { ProfileLoadResult, TripProfile, TripProfileService } from '../services/TripProfiles';
import { TripWatchConfig, TripWatchService, WatchCheckReport } from '../services/TripWatchService';
import { VoiceCoPilotService } from '../services/VoiceCoPilotService';
import { LiveViewService } from '../widgets/LiveViewService';
import { SEARCH_ERROR, SEARCH_FOUND, SEARCH_RUNNING, TripSessionStore, WidgetController } from '../widgets/WidgetController';
import { KEY_WIDGET_SEQ, KEY_WIDGET_SESSION } from '../widgets/WidgetLaunch';
import { WidgetUpdater } from '../widgets/WidgetUpdater';

const TAG: string = 'SixtHome';
const MAX_PHOTOS: number = 5;

function isConfirmVoiceCommand(transcript: string): boolean {
  const low: string = transcript.trim().toLowerCase();
  return low === 'lock it in' ||
    low === 'book it' ||
    low === 'book now' ||
    low === 'confirm' ||
    low === 'confirm booking' ||
    low.includes('lock it in') ||
    low.includes('book this car');
}

function emptyCopilotRequest(sessionId: string): CopilotRequest {
  return {
    session_id: sessionId,
    message: '',
    swap_offer_id: '',
    add_addon_code: '',
    remove_addon_code: '',
    protection_id: '',
    mileage_plan_number: ''
  };
}

// Start-screen line-up: official SIXT fleet photos served by the SIXT CDN (same source the
// backend uses for offers). Loaded at runtime; the bundled car illustration is the fallback.
// Front three-quarter views (not side views), so the line-up faces the viewer.
const SHOWCASE_CENTER: string =
  'https://www.sixt.com/fileadmin2/files/global/user_upload/fleet/png/1050x600/bmw-m440i-grancoupe-4d-grey-2023.png';
const SHOWCASE_LEFT: string =
  'https://www.sixt.com/fileadmin2/files/global/user_upload/fleet/png/1050x600/hyundai-kona-suv-black-2024.png';
const SHOWCASE_RIGHT: string =
  'https://www.sixt.com/fileadmin2/files/global/user_upload/fleet/png/1050x600/audi-q7-suv-4d-white-2023-JV.png';

// Shared styles (ArkUI @Extend = reusable modifiers; arguments re-evaluate on state changes).
@Extend(Button)
function ctaStyle(filled: boolean) {
  .width('100%')
  .height(CTA_HEIGHT)
  .fontSize(TYPE_BODY + 2)
  .fontWeight(FontWeight.Bold)
  .fontColor(COLOR_TEXT_PRIMARY)
  .backgroundColor(filled ? COLOR_ORANGE : COLOR_CARD)
  .border({ width: filled ? 0 : 1, color: COLOR_HAIRLINE })
}

@Extend(Text)
function pillStyle(fg: ResourceColor, bg: ResourceColor) {
  .fontSize(TYPE_CAPTION + 1)
  .fontWeight(FontWeight.Medium)
  .fontColor(fg)
  .backgroundColor(bg)
  .padding({ left: 14, right: 14, top: 6, bottom: 6 })
  .borderRadius(20)
  .maxLines(1)
  .textOverflow({ overflow: TextOverflow.Ellipsis })
}

@Extend(Text)
function quietStyle(accent: boolean) {
  .fontSize(TYPE_CAPTION + 1)
  .fontColor(accent ? COLOR_ORANGE : COLOR_MUTED)
  .textAlign(TextAlign.Center)
  .maxLines(2)
  .width('100%')
}

@Entry
@Component
struct SixtHomePage {
  // Widget / Live View / Continuation launch triggers
  @StorageProp(KEY_WIDGET_SEQ) @Watch('onWidgetLaunch') widgetLaunchSeq: number = 0;

  // Core booking state
  @State activeTrip: TripState | null = null;
  @State @Watch('onBusyChange') busy: boolean = false;
  // Headlight brightness on the start screen (blinks while searching).
  @State lightLevel: number = 1;
  @State busyLabel: string = '';
  @State quietNote: string = '';
  @State carImageFailed: boolean = false;
  @State lastCarImageUrl: string = '';

  // Voice ASR / TTS state
  @State listening: boolean = false;
  @State partialTranscript: string = '';
  @State autoTts: boolean = true;
  @State showVoiceFallbackSheet: boolean = false;
  @State voiceFallbackDraft: string = '';

  // Booked state (simulated key + 2-step cancel)
  @State keyLocked: boolean = true;
  @State cancelArmed: boolean = false;
  @State cancelFeePreview: string = '';

  // Secondary overflow sheet (⋯) — strictly off the main screen
  @State showMenu: boolean = false;
  @State showFleetBrowse: boolean = false;
  // Add-ons & options panel (protection, mileage, add-ons of the current offer).
  @State showOptions: boolean = false;
  @State optionBusyId: string = ''; // option being changed ('' = none)
  @State optionsNote: string = '';
  // Booking confirmation screen (shown once right after "Book now") and the pickup countdown clock.
  @State showBookingDone: boolean = false;
  @State calendarAdded: boolean = false;
  @State nowMs: number = Date.now();
  // When the digital key starts to work (shared with the widgets, see WidgetController.keyFromMs).
  @State keyFromMs: number = 0;
  private clockTimer: number = -1;
  @State photosRead: number = 0;
  @State activeProfileId: string = ''; // loaded test profile ('' = none)
  @State backendUrl: string = '';
  @State fastMock: boolean = true;
  @State menuNote: string = '';

  private lastHandledLaunchSeq: number = -1;
  // The app's own "Get my car" is running (the shared state then follows this screen).
  private planning: boolean = false;
  // This screen is mirroring a search the One Tap widget started (polls the shared state).
  private followingSharedSearch: boolean = false;
  private sharedPollTimer: number = -1;

  aboutToAppear(): void {
    const config: BackendConfig = BackendConfig.load(this.ctx());
    this.backendUrl = config.baseUrl;
    this.fastMock = config.fastMock;
    this.photosRead = MediaVisionService.picked().length;
    this.activeProfileId = TripProfileService.activeId(this.ctx());

    // Ticks the "Unlocks in …" countdown while a trip is booked.
    this.clockTimer = setInterval(() => {
      if (this.activeTrip !== null && this.activeTrip.status === 'confirmed') {
        this.nowMs = Date.now();
      }
    }, 1000);

    const launchSession: string = AppStorage.get<string>(KEY_WIDGET_SESSION) ?? '';
    if (launchSession.length > 0 && launchSession !== 'mock-session') {
      this.lastHandledLaunchSeq = this.widgetLaunchSeq;
      this.hydrateFromSession(launchSession);
    }
  }

  // Back in the foreground (e.g. from the home screen): show what the widget did meanwhile.
  onPageShow(): void {
    this.syncFromShared();
  }

  aboutToDisappear(): void {
    if (this.clockTimer !== -1) {
      clearInterval(this.clockTimer);
      this.clockTimer = -1;
    }
    this.stopSharedPoll();
    VoiceCoPilotService.stopListening();
    VoiceCoPilotService.stopSpeaking();
    ShareService.unregisterKnockShare();
    TripWatchService.stopForegroundTimer();
  }

  private ctx(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  // ---- One shared trip with the One Tap widget (WidgetController stores it) ----

  // Mirror the shared state: searching / found or booked trip (same photo, price, key) / error /
  // "Get my car". Skipped while this screen runs its own search or another action.
  private syncFromShared(): void {
    if (this.planning || (this.busy && !this.followingSharedSearch)) {
      return;
    }
    const ctx: common.UIAbilityContext = this.ctx();
    const state: string = WidgetController.searchState(ctx);
    if (state === SEARCH_RUNNING) {
      this.followingSharedSearch = true;
      this.activeTrip = null;
      this.busy = true;
      this.busyLabel = 'Finding your car…';
      this.startSharedPoll();
      return;
    }
    this.stopSharedPoll();
    if (this.followingSharedSearch) {
      this.followingSharedSearch = false;
      this.busy = false;
      this.busyLabel = '';
    }
    if (state === SEARCH_FOUND) {
      const trip: TripState | null = WidgetController.lastTrip(ctx);
      if (trip !== null) {
        const current: TripState | null = this.activeTrip;
        if (current === null || current.session_id !== trip.session_id || current.status !== trip.status) {
          this.applyTrip(trip, false, false);
        }
        this.keyLocked = WidgetController.isKeyLocked(ctx);
        return;
      }
    }
    if (this.activeTrip !== null) {
      this.activeTrip = null;
      this.cancelArmed = false;
    }
    if (state === SEARCH_ERROR) {
      this.quietNote = WidgetController.searchError(ctx);
    }
  }

  private startSharedPoll(): void {
    if (this.sharedPollTimer !== -1) {
      return;
    }
    this.sharedPollTimer = setInterval(() => {
      this.syncFromShared();
    }, 1000);
  }

  private stopSharedPoll(): void {
    if (this.sharedPollTimer !== -1) {
      clearInterval(this.sharedPollTimer);
      this.sharedPollTimer = -1;
    }
  }

  // "Start over" / new test profile: clear the trip here and on the widget.
  private clearSharedTrip(): void {
    this.activeTrip = null;
    this.cancelArmed = false;
    this.keyLocked = true;
    WidgetController.clearTrip(this.ctx()).catch((err: Error) => {
      p2Warn(TAG, `clearTrip warning: ${err.message}`);
    });
  }

  private api(): TripApi | null {
    const config: BackendConfig = BackendConfig.load(this.ctx());
    this.backendUrl = config.baseUrl;
    this.fastMock = config.fastMock;
    if (config.useMock || config.baseUrl.length === 0) {
      return null;
    }
    return new TripApi(config.baseUrl);
  }

  private onWidgetLaunch(): void {
    if (this.widgetLaunchSeq <= 0 || this.widgetLaunchSeq === this.lastHandledLaunchSeq) {
      return;
    }
    this.lastHandledLaunchSeq = this.widgetLaunchSeq;
    let sessionId: string = AppStorage.get<string>(KEY_WIDGET_SESSION) ?? '';
    if (sessionId.length === 0) {
      sessionId = TripSessionStore.getSessionId(this.ctx(), BackendConfig.load(this.ctx()));
    }
    if (sessionId.length > 0 && sessionId !== 'mock-session') {
      this.hydrateFromSession(sessionId);
    }
  }

  private async hydrateFromSession(sessionId: string): Promise<void> {
    const client: TripApi | null = this.api();
    if (client === null || this.busy) {
      return;
    }
    this.busy = true;
    this.busyLabel = 'Loading your car…';
    this.quietNote = '';
    try {
      const trip: TripState = await client.getTrip(sessionId);
      await this.applyTrip(trip, true, false);
    } catch (err) {
      p2Warn(TAG, `hydrateFromSession failed: ${(err as Error).message}`);
    } finally {
      this.busy = false;
      this.busyLabel = '';
    }
  }

  private async applyTrip(trip: TripState, pushSurfaces: boolean, speakReply: boolean): Promise<void> {
    const url: string = trip.vehicle.image_url;
    if (url !== this.lastCarImageUrl) {
      this.lastCarImageUrl = url;
      this.carImageFailed = false;
    }
    this.activeTrip = trip;
    this.keyFromMs = WidgetController.keyFromMs(this.ctx(), trip.session_id, trip.pickup_at);
    this.cancelArmed = false;
    this.cancelFeePreview = '';
    this.quietNote = '';

    if (trip.status === 'cancelled') {
      ContinuationService.clearActiveTrip();
      TripWatchService.stopWatching(true, this.ctx());
      ShareService.unregisterKnockShare();
    } else {
      const screen: string = trip.status === 'confirmed' ? 'cockpit' : 'copilot';
      ContinuationService.setActiveTrip(trip.session_id, screen, trip.reservation_id);
      if (trip.status === 'confirmed') {
        this.armConfirmedServices(trip);
      }
    }

    if (pushSurfaces) {
      try {
        await WidgetUpdater.pushTripToWidget(this.ctx(), trip);
      } catch (err) {
        p2Warn(TAG, `WidgetUpdater push warning: ${(err as Error).message}`);
      }
    }
    // Simulated key shared with the widget (a new trip starts locked).
    this.keyLocked = WidgetController.isKeyLocked(this.ctx());

    if (speakReply && this.autoTts && trip.spoken_reply.length > 0) {
      VoiceCoPilotService.speak(trip.spoken_reply);
    }
  }

  private armConfirmedServices(trip: TripState): void {
    ShareService.registerKnockShare(
      (req: CopilotRequest) => {
        this.runCopilotRequest(req);
      },
      () => {
        return this.activeTrip !== null ? this.activeTrip.knock_share : null;
      }
    );

    const watchCfg: TripWatchConfig = TripWatchService.configFromTrip(trip);
    TripWatchService.startWatching(
      watchCfg,
      (healReq: HealRequest, _report: WatchCheckReport) => {
        TripWatchService.executeAutoHeal(healReq, this.ctx()).then((healed: TripState | null) => {
          if (healed !== null) {
            this.applyTrip(healed, false, true);
          }
        }).catch((err: Error) => {
          p2Warn(TAG, `auto-heal failed: ${err.message}`);
        });
      },
      this.ctx()
    ).catch((err: Error) => {
      p2Warn(TAG, `startWatching warning: ${err.message}`);
    });
  }

  // ---- Primary 1-Tap Actions ----

  private async getMyCar(): Promise<void> {
    if (this.busy) {
      return;
    }
    const ctx: common.UIAbilityContext = this.ctx();
    // The widget shows "Searching" too. false = the widget's own search is already running here.
    if (!await WidgetController.beginSearch(ctx, '')) {
      this.syncFromShared();
      return;
    }
    this.planning = true;
    this.busy = true;
    this.busyLabel = 'Finding your car…';
    this.quietNote = '';
    let failure: string = '';
    try {
      const res: TripPlanResult = await TripPlanner.plan(ctx, (_step: number) => {
        // Silent pipeline per UI_SPEC.md (no multi-step checklist on screen).
      });
      if (res.trip !== null) {
        // TripPlanner already pushed the trip to the widgets (shared state = found).
        await this.applyTrip(res.trip as TripState, false, true);
      } else {
        failure = res.error.length > 0 ? res.error : 'No car found';
      }
    } catch (err) {
      failure = (err as Error).message;
    } finally {
      this.planning = false;
      this.busy = false;
      this.busyLabel = '';
    }
    if (failure.length > 0) {
      this.quietNote = failure;
      await WidgetController.failSearch(ctx, failure);
    }
  }

  private async bookNow(): Promise<void> {
    if (this.busy || this.activeTrip === null) {
      return;
    }
    const client: TripApi | null = this.api();
    if (client === null) {
      this.quietNote = 'Backend URL not set (open ⋯)';
      return;
    }
    const sessionId: string = this.activeTrip.session_id;
    this.busy = true;
    this.busyLabel = 'Booking…';
    this.quietNote = '';
    try {
      const confirmed: TripState = await client.confirm(sessionId);
      this.calendarAdded = false;
      if (confirmed.calendar_writeback.title.length > 0) {
        CalendarService.writeRentalEvent(confirmed.calendar_writeback, this.ctx()).then((ok: boolean) => {
          this.calendarAdded = ok;
        }).catch((err: Error) => {
          p2Warn(TAG, `Calendar writeback warning: ${err.message}`);
        });
      }
      await this.applyTrip(confirmed, true, true);
      this.nowMs = Date.now();
      this.showBookingDone = true;
      p2Info(TAG, `booked reservation=${confirmed.reservation_id}`);
    } catch (err) {
      this.quietNote = `Booking failed: ${(err as Error).message}`;
      p2Error(TAG, this.quietNote);
    } finally {
      this.busy = false;
      this.busyLabel = '';
    }
  }

  // SIXT website offer list prefilled with this trip's pickup station and dates (no account data).
  // Parameter names follow the public sixt.com booking funnel URL. The branch is passed by name
  // only: TripState has no SIXT location id yet, so the site may ask the user to confirm the branch.
  private sixtOffersUrl(trip: TripState): string {
    const iso = (t: string): string => encodeURIComponent(t.trim().replace(' ', 'T'));
    const station: string = encodeURIComponent(trip.pickup_station);
    const params: string[] = [
      `zen_pu_title=${station}`,
      `zen_do_title=${station}`,
      `zen_pu_time=${iso(trip.pickup_at)}`,
      `zen_do_time=${iso(trip.return_at)}`,
      'zen_vehicle_type=car'
    ];
    return `https://www.sixt.com/betafunnel/#/offerlist?${params.join('&')}`;
  }

  private openSixtOffers(): void {
    if (this.activeTrip === null) {
      return;
    }
    const url: string = this.sixtOffersUrl(this.activeTrip);
    p2Info(TAG, 'opening SIXT offer list on sixt.com');
    this.ctx().openLink(url, { appLinkingOnly: false }).catch((err: Error) => {
      this.quietNote = 'Could not open sixt.com';
      p2Error(TAG, `openLink failed: ${JSON.stringify(err)}`);
    });
  }

  private async runCopilotRequest(req: CopilotRequest): Promise<void> {
    if (this.busy) {
      return;
    }
    const client: TripApi | null = this.api();
    if (client === null) {
      this.quietNote = 'Backend URL not set (open ⋯)';
      return;
    }
    this.busy = true;
    this.busyLabel = 'Updating…';
    this.quietNote = '';
    try {
      const updated: TripState = await client.copilot(req);
      await this.applyTrip(updated, true, true);
    } catch (err) {
      this.quietNote = (err as Error).message;
    } finally {
      this.busy = false;
      this.busyLabel = '';
    }
  }

  // Options panel tap: one change per POST /v1/copilot. Protection and mileage pick one option;
  // add-ons toggle. The backend only accepts changes before booking.
  private async changeOption(kind: string, opt: ConfigOption): Promise<void> {
    if (this.activeTrip === null || this.activeTrip.status !== 'staged' || this.busy ||
      this.optionBusyId.length > 0) {
      return;
    }
    const req: CopilotRequest = emptyCopilotRequest(this.activeTrip.session_id);
    if (kind === 'protection') {
      if (opt.selected) {
        return;
      }
      req.protection_id = opt.id;
    } else if (kind === 'mileage') {
      if (opt.selected) {
        return;
      }
      req.mileage_plan_number = opt.id;
    } else if (opt.selected) {
      req.remove_addon_code = opt.id;
    } else {
      req.add_addon_code = opt.id;
    }
    const client: TripApi | null = this.api();
    if (client === null) {
      this.optionsNote = 'Backend URL not set (open ⋯)';
      return;
    }
    this.optionBusyId = `${kind}:${opt.id}`;
    this.optionsNote = '';
    try {
      const updated: TripState = await client.copilot(req);
      await this.applyTrip(updated, true, false);
    } catch (err) {
      this.optionsNote = (err as Error).message;
    } finally {
      this.optionBusyId = '';
    }
  }

  private async handleVoiceInput(transcript: string): Promise<void> {
    const clean: string = transcript.trim();
    if (clean.length === 0 || this.activeTrip === null) {
      return;
    }
    if (isConfirmVoiceCommand(clean) && this.activeTrip.status === 'staged') {
      await this.bookNow();
      return;
    }
    const req: CopilotRequest = emptyCopilotRequest(this.activeTrip.session_id);
    req.message = clean;
    await this.runCopilotRequest(req);
  }

  private async toggleVoiceMic(): Promise<void> {
    if (this.busy || this.activeTrip === null) {
      return;
    }
    if (this.listening) {
      VoiceCoPilotService.stopListening();
      this.listening = false;
      return;
    }
    this.partialTranscript = '';
    this.quietNote = '';
    const started: boolean = await VoiceCoPilotService.startListening(
      this.ctx(),
      (partial: string) => {
        this.partialTranscript = partial;
      },
      (finalText: string) => {
        this.listening = false;
        this.partialTranscript = '';
        this.handleVoiceInput(finalText);
      },
      (_errMsg: string) => {
        this.listening = false;
        this.partialTranscript = '';
        // Graceful fallback on emulator / denied mic: compact 1-line prompt modal.
        this.voiceFallbackDraft = '';
        this.showVoiceFallbackSheet = true;
      }
    );
    if (started) {
      this.listening = true;
    }
  }

  // Milliseconds until pickup (> 0 = the digital key does not work yet).
  private msUntilPickup(): number {
    return this.activeTrip === null ? 0 : Math.max(0, this.keyFromMs - this.nowMs);
  }

  // DEMO: pretend the pickup time has come, so the key works now (app and widgets).
  private async skipToPickup(): Promise<void> {
    if (this.activeTrip === null) {
      return;
    }
    await WidgetController.skipToPickup(this.ctx(), this.activeTrip.session_id);
    this.keyFromMs = 0;
    this.quietNote = 'Demo: skipped to pickup time';
    this.showMenu = false;
  }

  private toggleKeyLock(): void {
    this.keyLocked = !this.keyLocked;
    this.quietNote = this.keyLocked ? 'Locked · Simulated key' : 'Unlocked · Simulated key';
    WidgetController.setKeyLocked(this.ctx(), this.keyLocked).catch((err: Error) => {
      p2Warn(TAG, `setKeyLocked warning: ${err.message}`);
    });
  }

  private async shareCoDriverKey(): Promise<void> {
    if (this.busy || this.activeTrip === null) {
      return;
    }
    const req: CopilotRequest = ShareService.buildCoDriverRequest(this.activeTrip.session_id);
    await this.runCopilotRequest(req);
    this.quietNote = 'Co-driver added';
  }

  private async handleCancelTap(): Promise<void> {
    if (this.busy || this.activeTrip === null) {
      return;
    }
    const client: TripApi | null = this.api();
    if (client === null) {
      return;
    }
    const sessionId: string = this.activeTrip.session_id;
    const confirmNow: boolean = this.cancelArmed;
    this.busy = true;
    this.busyLabel = confirmNow ? 'Cancelling…' : 'Checking fee…';
    try {
      const res: TripState = await client.cancel(sessionId, confirmNow);
      if (!confirmNow) {
        this.cancelArmed = true;
        this.cancelFeePreview = res.cancel_fee.length > 0 ? res.cancel_fee : '0.00 EUR';
      } else {
        this.cancelArmed = false;
        this.cancelFeePreview = '';
        await LiveViewService.stopLiveView(this.ctx());
        await this.applyTrip(res, true, false);
        this.activeTrip = null;
        this.quietNote = 'Booking cancelled';
      }
    } catch (err) {
      this.cancelArmed = false;
      this.quietNote = `Cancel failed: ${(err as Error).message}`;
    } finally {
      this.busy = false;
      this.busyLabel = '';
    }
  }

  // ---- Secondary Overflow Menu (⋯) Actions ----

  private async triggerSimulatedHeal(trigger: string, detail: string): Promise<void> {
    if (this.busy || this.activeTrip === null) {
      this.menuNote = 'Book a car first';
      return;
    }
    const client: TripApi | null = this.api();
    if (client === null) {
      this.menuNote = 'Backend URL not set';
      return;
    }
    this.showMenu = false;
    this.busy = true;
    this.busyLabel = 'Rebooking…';
    try {
      const healed: TripState = await client.heal(this.activeTrip.session_id, trigger, detail);
      await HealAlertService.onTripHealed(healed, this.ctx());
      await this.applyTrip(healed, true, true);
    } catch (err) {
      this.quietNote = `Heal failed: ${(err as Error).message}`;
    } finally {
      this.busy = false;
      this.busyLabel = '';
    }
  }

  private async addPhotos(): Promise<void> {
    this.menuNote = 'Reading photo text on-device…';
    const res: ContextResult<PhotoInput[]> = await MediaVisionService.pickAndScanPhotos(MAX_PHOTOS);
    this.photosRead = MediaVisionService.picked().length;
    this.menuNote = res.value.length > 0 ? `Read ${res.value.length} photo(s) locally` : 'No photo selected';
  }

  // Test profiles: load one trip's fictional data into the real calendar, gallery and AI memory.
  // The menu closes and the screen goes back to "Get my car", so the tester runs it like a user.
  private async loadProfile(profile: TripProfile): Promise<void> {
    if (this.busy) {
      return;
    }
    this.menuNote = `Loading ${profile.name}…`;
    try {
      const res: ProfileLoadResult = await TripProfileService.load(this.ctx(), profile);
      this.activeProfileId = profile.id;
      this.photosRead = MediaVisionService.picked().length;
      const missing: string[] = [];
      if (!res.calendar) {
        missing.push('no calendar');
      }
      if (res.photos < res.photosWanted) {
        missing.push(`${res.photos}/${res.photosWanted} photos`);
      }
      this.clearSharedTrip();
      this.menuNote = '';
      this.quietNote = `Test profile: ${profile.name}${missing.length > 0 ? ` (${missing.join(', ')})` : ''}`;
      this.showMenu = false;
    } catch (err) {
      this.menuNote = `${profile.name} failed: ${(err as Error).message}`;
    }
  }

  private async clearProfile(): Promise<void> {
    this.menuNote = 'Clearing test profile…';
    try {
      const removed: number = await TripProfileService.clear(this.ctx());
      this.activeProfileId = '';
      this.photosRead = MediaVisionService.picked().length;
      this.menuNote = `Test profile cleared (${removed} calendar event(s) removed; screenshots stay in Gallery)`;
    } catch (err) {
      this.menuNote = `Clearing failed: ${(err as Error).message}`;
    }
  }

  private pickupOneLiner(trip: TripState): string {
    if (trip.widget_card.pickup_summary.length > 0) {
      return trip.widget_card.pickup_summary;
    }
    return `${trip.pickup_station} · ${trip.pickup_at}`;
  }

  private bookedStatusLabel(trip: TripState): string {
    if (trip.live_view.alert_banner.length > 0) {
      return trip.live_view.alert_banner;
    }
    if (trip.last_heal_summary.length > 0) {
      return `Rebooked · ${trip.pickup_at}`;
    }
    if (trip.digital_key !== null && trip.digital_key.bay_hint.length > 0) {
      const parts: string[] = trip.digital_key.bay_hint.split('·');
      const bay: string = parts[parts.length - 1].trim();
      return `Booked · ${bay}`;
    }
    return trip.reservation_id.length > 0 ? `Booked · ${trip.reservation_id}` : 'Booked';
  }

  private isHealed(trip: TripState): boolean {
    return trip.live_view.alert_banner.length > 0 ||
      trip.last_heal_summary.length > 0 ||
      trip.widget_card.badge === 'SELF-HEALED';
  }

  // ---- Main Single-Viewport Canvas (Zero Scroll) ----

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column() {
        this.topBar()
        if (this.activeTrip === null || this.activeTrip.status === 'cancelled') {
          this.idleStage()
        } else if (this.activeTrip.status === 'confirmed') {
          this.bookedStage()
        } else {
          this.stagedStage()
        }
      }
      .width('100%')
      .height('100%')
      .padding({ top: 8 })

      if (this.showVoiceFallbackSheet) {
        this.voiceFallbackOverlay()
      }

      if (this.showOptions && this.activeTrip !== null && this.activeTrip.status !== 'cancelled') {
        this.tripOptionsOverlay()
      }

      if (this.showBookingDone && this.activeTrip !== null && this.activeTrip.status === 'confirmed') {
        this.bookingConfirmedOverlay()
      }

      if (this.showMenu) {
        this.overflowMenuOverlay()
      }
    }
    .width('100%')
    .height('100%')
    // Graphite-to-obsidian gradient instead of flat black.
    .linearGradient({
      angle: 180,
      colors: [[COLOR_BG_TOP, 0.0], [COLOR_BG_MID, 0.45], [COLOR_BG_BOTTOM, 1.0]]
    })
  }

  @Builder
  topBar() {
    Row({ space: 8 }) {
      Text('SIXT')
        .fontSize(26)
        .fontWeight(FontWeight.Bolder)
        .fontColor(COLOR_ORANGE)
        .letterSpacing(1)
      if (this.activeTrip !== null && this.activeTrip.mode === 'fast_mock') {
        Text('MOCK')
          .fontSize(10)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_OBSIDIAN)
          .backgroundColor(COLOR_ORANGE)
          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          .borderRadius(4)
      }
      Blank()
      // HarmonyOS system "more" symbol in a 40 vp touch target.
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.dot_grid_1x2'))
          .fontSize(22)
          .fontColor([COLOR_TEXT_SECONDARY])
      }
      .width(40)
      .height(40)
      .backgroundColor(Color.Transparent)
      .onClick(() => {
        this.showFleetBrowse = false;
        this.showMenu = true;
      })
    }
    .width('100%')
    .height(TOP_BAR_HEIGHT)
    .padding({ left: SPACE_GUTTER, right: SPACE_GUTTER - 8 })
    .alignItems(VerticalAlign.Center)
  }

  // Headlights blink while "SEARCHING", glow steadily otherwise.
  onBusyChange(): void {
    const ui: UIContext = this.getUIContext();
    if (this.busy && this.activeTrip === null) {
      this.lightLevel = 1;
      ui.animateTo({ duration: 650, curve: Curve.EaseInOut, iterations: -1, playMode: PlayMode.Alternate }, () => {
        this.lightLevel = 0.2;
      });
    } else {
      ui.animateTo({ duration: 200 }, () => {
        this.lightLevel = 1;
      });
    }
  }

  // ---- Shared stage building blocks ----
  // Builders below read @State directly (no value parameters): ArkUI does not re-render
  // @Builder content that only depends on by-value arguments.

  private price(): PriceValue | null {
    return this.activeTrip !== null ? parsePrice(this.activeTrip.total_price) : null;
  }

  private perDay(): number {
    const p: PriceValue | null = this.price();
    if (p === null || this.activeTrip === null) {
      return 0;
    }
    return p.amount / rentalDays(this.activeTrip.pickup_at, this.activeTrip.return_at);
  }

  private perDayWhole(): string {
    return `${Math.floor(this.perDay())}`;
  }

  private perDayCents(): string {
    const p: PriceValue | null = this.price();
    const cents: string = this.perDay().toFixed(2).split('.')[1];
    return `.${cents} ${p !== null ? currencySymbol(p.code).trim() : ''}`;
  }

  private perDayLabel(): string {
    const p: PriceValue | null = this.price();
    return p !== null ? `${formatMoney(this.perDay(), p.code)} / day` : '';
  }

  private totalLabel(): string {
    const p: PriceValue | null = this.price();
    if (p === null) {
      return this.activeTrip !== null ? formatPriceLabel(this.activeTrip.total_price) : '';
    }
    return `${formatMoney(p.amount, p.code)} total`;
  }

  // ---- Start screen: SIXT fleet line-up; searching headlights ----

  // Path commands are in px: scale the 134x60 design coordinates by the screen density.
  private lightPath(design: string, scale: number = 1): string {
    const k: number = this.getUIContext().vp2px(1) * scale;
    return design.replace(new RegExp('-?\\d+(\\.\\d+)?', 'g'), (n: string) => `${(Number.parseFloat(n) * k).toFixed(1)}`);
  }

  // One angular LED headlight (generic shape, no brand marks); mirrored for the right side.
  // Glow = wide, faint copies of the outline (blur/shadow would light up the whole box).
  @Builder
  headlight(mirror: boolean) {
    Stack() {
      ForEach([[14, 0.08], [9, 0.14], [5, 0.3]], (g: number[]) => {
        Shape() {
          Path()
            .commands(this.lightPath('M6 40 L46 13 L122 7 L128 21 L102 47 L20 53 Z'))
            .fillOpacity(0)
            .stroke(Color.White)
            .strokeOpacity(g[1])
            .strokeWidth(g[0])
            .strokeLineJoin(LineJoinStyle.Round)
        }
        .width(134)
        .height(60)
      }, (g: number[]) => `${g[0]}`)
      Shape() {
        Path()
          .commands(this.lightPath('M6 40 L46 13 L122 7 L128 21 L102 47 L20 53 Z'))
          .fillOpacity(0)
          .stroke(Color.White)
          .strokeWidth(2)
          .strokeLineJoin(LineJoinStyle.Round)
        Path()
          .commands(this.lightPath('M36 28 L46 45 M56 22 L66 42 M94 15 L86 37'))
          .stroke(Color.White)
          .strokeWidth(3)
          .strokeLineCap(LineCapStyle.Round)
      }
      .width(134)
      .height(60)
    }
    .width(134)
    .height(60)
    .scale({ x: mirror ? -1 : 1, y: 1 })
    .opacity(this.lightLevel)
  }

  // Start-screen showcase: three SIXT fleet photos from the SIXT CDN (loaded at runtime,
  // not bundled), arranged like a studio line-up.
  // mirror: flip horizontally so the right-hand car also faces in towards the viewer.
  @Builder
  showcaseCar(url: string, width: number, x: number, y: number, z: number, mirror: boolean) {
    Image(url)
      .alt($r('app.media.sixt_car'))
      .width(width)
      .aspectRatio(1.75)
      .objectFit(ImageFit.Contain)
      .scale({ x: mirror ? -1 : 1, y: 1 })
      .offset({ x: x, y: y })
      .zIndex(z)
  }

  @Builder
  idleStage() {
    Column({ space: 18 }) {
      Text('YOUR NEXT CAR.\nONE TAP.')
        .visibility(this.busy ? Visibility.Hidden : Visibility.Visible)
        .fontSize(30)
        .fontWeight(FontWeight.Bolder)
        .lineHeight(34)
        .fontColor(COLOR_TEXT_PRIMARY)
        .textAlign(TextAlign.Center)
        .width('100%')
        .margin({ top: 8 })

      // Cars (idle) or colour-cycling headlights (searching) directly on the page background.
      Stack() {
        if (this.busy) {
          Column({ space: 22 }) {
            Row({ space: 24 }) {
              this.headlight(false)
              this.headlight(true)
            }
            .scale({ x: 0.85, y: 0.85 })
            Text('SEARCHING')
              .fontSize(28)
              .fontWeight(FontWeight.Bolder)
              .letterSpacing(6)
              .fontColor(COLOR_TEXT_PRIMARY)
              .textShadow({ radius: 18, color: '#CCFFFFFF', offsetX: 0, offsetY: 0 })
              .opacity(this.lightLevel)
          }
          .alignItems(HorizontalAlign.Center)
        } else {
          Stack() {
            this.showcaseCar(SHOWCASE_LEFT, 250, -92, -34, 1, false)
            this.showcaseCar(SHOWCASE_RIGHT, 250, 92, -34, 1, false)
            this.showcaseCar(SHOWCASE_CENTER, 340, 0, 38, 2, false)
          }
          .width('100%')
          .height('100%')
        }
      }
      .width('100%')
      .layoutWeight(1)

      // White-outline CTA (SIXT+ style on dark).
      Button(this.busy ? 'Searching…' : 'Get my car', { type: ButtonType.Capsule })
        .width('100%')
        .height(CTA_HEIGHT)
        .fontSize(TYPE_BODY + 2)
        .fontWeight(FontWeight.Bold)
        .fontColor(COLOR_TEXT_PRIMARY)
        .backgroundColor(Color.Transparent)
        .border({ width: 1.5, color: COLOR_TEXT_PRIMARY })
        .enabled(!this.busy)
        .opacity(this.busy ? 0.5 : 1)
        .onClick(() => {
          this.getMyCar();
        })
      if (this.quietNote.length > 0) {
        Text(this.quietNote)
          .quietStyle(true)
      }
    }
    .width('100%')
    .layoutWeight(1)
    .padding({ left: SPACE_GUTTER, right: SPACE_GUTTER, top: 4, bottom: 24 })
  }

  // ---- Car offer card (SIXT "studio" card) ----

  @Builder
  chip(icon: Resource, label: string) {
    Row({ space: 6 }) {
      SymbolGlyph(icon)
        .fontSize(14)
        .fontColor([COLOR_TEXT_PRIMARY])
      Text(label)
        .fontSize(TYPE_CAPTION + 1)
        .fontColor(COLOR_TEXT_PRIMARY)
    }
    .height(28)
    .padding({ left: 10, right: 10 })
    .borderRadius(14)
    .backgroundColor(COLOR_CHIP)
  }

  private protectionList(): ConfigOption[] {
    return this.activeTrip !== null ? this.activeTrip.protections : [];
  }

  // Icon-only chip for one chosen option (protection, mileage plan or add-on).
  @Builder
  optionIcon(icon: Resource) {
    Row() {
      SymbolGlyph(icon)
        .fontSize(14)
        .fontColor([COLOR_TEXT_PRIMARY])
    }
    .width(28)
    .height(28)
    .justifyContent(FlexAlign.Center)
    .borderRadius(14)
    .backgroundColor(COLOR_CHIP)
    .margin({ right: 6, bottom: 6 })
  }

  // Offer card: one icon per chosen option, then Edit (before booking) or Show (after) opens the panel.
  @Builder
  optionsIconRow() {
    if (this.activeTrip !== null && (this.activeTrip.protections.length > 0 ||
      this.activeTrip.mileage_plans.length > 0 || this.activeTrip.addons.length > 0)) {
      Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center }) {
        ForEach(this.activeTrip.protections.filter((o: ConfigOption) => o.selected), (o: ConfigOption) => {
          this.optionIcon(protectionSymbol(o, this.protectionList()))
        }, (o: ConfigOption) => `p-${o.id}`)
        ForEach(this.activeTrip.mileage_plans.filter((o: ConfigOption) => o.selected), (_o: ConfigOption) => {
          this.optionIcon(mileageSymbol())
        }, (o: ConfigOption) => `m-${o.id}`)
        ForEach(this.activeTrip.addons.filter((o: ConfigOption) => o.selected), (o: ConfigOption) => {
          this.optionIcon(addonSymbol(o))
        }, (o: ConfigOption) => `a-${o.id}`)
        Row({ space: 4 }) {
          SymbolGlyph(this.activeTrip.status === 'staged' ? $r('sys.symbol.square_and_pencil') : $r('sys.symbol.list_bullet'))
            .fontSize(13)
            .fontColor([COLOR_TEXT_PRIMARY])
          Text(this.activeTrip.status === 'staged' ? 'Edit' : 'Show')
            .fontSize(TYPE_CAPTION + 1)
            .fontColor(COLOR_TEXT_PRIMARY)
        }
        .height(28)
        .padding({ left: 10, right: 10 })
        .borderRadius(14)
        .backgroundColor(COLOR_CHIP)
        .margin({ bottom: 6 })
        .onClick(() => {
          this.optionsNote = '';
          this.showOptions = true;
        })
      }
      .width('100%')
      .margin({ top: 2 })
    }
  }

  @Builder
  carCard() {
    if (this.activeTrip !== null) {
      Stack({ alignContent: Alignment.TopStart }) {
        // Studio light: graphite top, blue-grey floor, dark base for the price.
        Column()
          .width('100%')
          .height('100%')
          .linearGradient({
            angle: 180,
            colors: [[STUDIO_STOPS_TOP, 0.0], [STUDIO_STOPS_MID, 0.42], [STUDIO_STOPS_FLOOR, 0.72],
              [STUDIO_STOPS_BOTTOM, 1.0]]
          })
        // Warm copper light from the top-right corner.
        Column()
          .width('100%')
          .height('100%')
          .radialGradient({
            center: ['100%', '0%'],
            radius: '90%',
            colors: [[STUDIO_COPPER, 0.0], [STUDIO_COPPER_CLEAR, 1.0]]
          })

        Column() {
          Text(this.activeTrip.vehicle.title)
            .fontSize(26)
            .fontWeight(FontWeight.Bolder)
            .fontColor(COLOR_TEXT_PRIMARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.activeTrip.vehicle.subtitle)
            .fontSize(TYPE_SUB)
            .fontColor(COLOR_TEXT_PRIMARY)
            .opacity(0.85)
            .maxLines(1)
            .margin({ top: 4 })

          Flex({ wrap: FlexWrap.Wrap }) {
            Text(this.activeTrip.status !== 'confirmed' ? 'Car found'
              : (this.isHealed(this.activeTrip) ? 'Rebooked' : 'Booked'))
              .fontSize(TYPE_CAPTION + 1)
              .fontWeight(FontWeight.Medium)
              .fontColor(COLOR_TEXT_PRIMARY)
              .height(28)
              .padding({ left: 10, right: 10 })
              .borderRadius(14)
              .backgroundColor(this.activeTrip.status === 'confirmed'
                ? (this.isHealed(this.activeTrip) ? COLOR_HEAL_BLUE : COLOR_GREEN) : COLOR_ORANGE)
              .maxLines(1)
              .margin({ right: 8, bottom: 8 })
            this.chip($r('sys.symbol.person'), `${this.activeTrip.vehicle.passengers}`)
            Blank().width(6)
            this.chip($r('sys.symbol.bag'), `${this.activeTrip.vehicle.bags}`)
            Blank().width(6)
            this.chip($r('sys.symbol.steeringwheel'), this.activeTrip.vehicle.transmission === 'Automatic' ? 'Auto' : this.activeTrip.vehicle.transmission)
          }
          .width('100%')
          .margin({ top: 14 })

          this.optionsIconRow()

          if (this.activeTrip.vehicle.image_url.length > 0 && !this.carImageFailed) {
            Image(this.activeTrip.vehicle.image_url)
              .alt($r('app.media.sixt_car'))
              .width('100%')
              .layoutWeight(1)
              .objectFit(ImageFit.Contain)
              .onError(() => {
                this.carImageFailed = true;
              })
          } else {
            Image($r('app.media.sixt_car'))
              .width('70%')
              .layoutWeight(1)
              .objectFit(ImageFit.Contain)
              .alignSelf(ItemAlign.Center)
          }

          // Booked: show where to pick up (bay / heal note); staged: station and time.
          Text(this.activeTrip.status === 'confirmed'
            ? this.bookedStatusLabel(this.activeTrip).replace(new RegExp('^Booked\\s*·\\s*'), '')
            : this.pickupOneLiner(this.activeTrip))
            .fontSize(TYPE_SUB)
            .fontColor(COLOR_TEXT_PRIMARY)
            .opacity(0.85)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          // SIXT price: two equal halves in one row, same size ("57.05 € / day" | "228.21 € total").
          Row() {
            Text(this.perDayLabel())
              .fontSize(19)
              .fontWeight(FontWeight.Bold)
              .fontColor(COLOR_ORANGE)
              .maxLines(1)
              .layoutWeight(1)
            Text(this.totalLabel())
              .fontSize(19)
              .fontWeight(FontWeight.Bold)
              .fontColor(COLOR_TEXT_PRIMARY)
              .textAlign(TextAlign.End)
              .maxLines(1)
              .layoutWeight(1)
          }
          .width('100%')
          .margin({ top: 6 })
        }
        .width('100%')
        .height('100%')
        .padding(20)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .layoutWeight(1)
      .borderRadius(24)
      .clip(true)
    }
  }

  // State 2 — Staged (One-Click Booking + Single Voice Mic)
  @Builder
  stagedStage() {
    Column({ space: 16 }) {
      this.carCard()
      Text('More options on sixt.com')
        .fontSize(TYPE_SUB)
        .fontColor(COLOR_ORANGE)
        .onClick(() => {
          this.openSixtOffers();
        })
      Button(this.busy ? (this.busyLabel.length > 0 ? this.busyLabel : 'Booking…') : 'Book now',
        { type: ButtonType.Capsule })
        .ctaStyle(true)
        .enabled(!this.busy)
        .onClick(() => {
          this.bookNow();
        })
      // Voice "Ask SIXT" is paused for now; status notes (errors, swaps) still show here.
      if (this.quietNote.length > 0) {
        Text(this.quietNote)
          .fontSize(TYPE_CAPTION + 1)
          .fontColor(COLOR_MUTED)
          .maxLines(2)
          .textAlign(TextAlign.Center)
      }
    }
    .width('100%')
    .layoutWeight(1)
    .padding({ left: SPACE_GUTTER, right: SPACE_GUTTER, top: 8, bottom: 20 })
    .alignItems(HorizontalAlign.Center)
  }

  @Builder
  bookingDetailRow(label: string, value: string) {
    Row({ space: 12 }) {
      Text(label)
        .fontSize(13)
        .fontColor(COLOR_MUTED)
        .width(64)
      Text(value)
        .fontSize(14)
        .fontColor(COLOR_TEXT_PRIMARY)
        .layoutWeight(1)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
  }

  // Shown once right after "Book now": what was booked, then Done leads to the booked screen.
  @Builder
  bookingConfirmedOverlay() {
    if (this.activeTrip !== null) {
      Column({ space: 14 }) {
        Blank()
        SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
          .fontSize(64)
          .fontColor([COLOR_GREEN])
        Text('Booking confirmed')
          .fontSize(24)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_TEXT_PRIMARY)
        if (this.activeTrip.reservation_id.length > 0) {
          Text(`Reservation ${this.activeTrip.reservation_id}`)
            .fontSize(14)
            .fontColor(COLOR_TEXT_SECONDARY)
        }
        Column({ space: 10 }) {
          this.bookingDetailRow('Car', this.activeTrip.vehicle.title)
          this.bookingDetailRow('Pickup',
            `${this.activeTrip.pickup_station} · ${prettyTripTime(this.activeTrip.pickup_at)}`)
          this.bookingDetailRow('Return', prettyTripTime(this.activeTrip.return_at))
          this.bookingDetailRow('Total', this.totalLabel())
        }
        .width('100%')
        .padding(16)
        .backgroundColor(COLOR_ELEVATED)
        .borderRadius(16)
        .margin({ top: 8 })
        if (this.calendarAdded) {
          Row({ space: 6 }) {
            SymbolGlyph($r('sys.symbol.calendar_badge_checkmark'))
              .fontSize(16)
              .fontColor([COLOR_TEXT_SECONDARY])
            Text('Added to your calendar')
              .fontSize(13)
              .fontColor(COLOR_TEXT_SECONDARY)
          }
        }
        Text('Your digital key unlocks the car at pickup time.')
          .fontSize(13)
          .fontColor(COLOR_MUTED)
          .textAlign(TextAlign.Center)
        Blank()
        Button('Done', { type: ButtonType.Capsule })
          .ctaStyle(true)
          .onClick(() => {
            this.showBookingDone = false;
          })
      }
      .width('100%')
      .height('100%')
      .padding({ left: SPACE_GUTTER, right: SPACE_GUTTER, top: 24, bottom: 28 })
      .alignItems(HorizontalAlign.Center)
      .backgroundColor(COLOR_SURFACE)
    }
  }

  // State 3 — Booked (Drive Away / Digital Key)
  @Builder
  bookedStage() {
    Column({ space: 16 }) {
      this.carCard()
      // The digital key only works from the pickup time on; until then the button counts down.
      if (this.msUntilPickup() > 0) {
        Button(`Unlocks in ${countdownLabel(this.msUntilPickup())}`, { type: ButtonType.Capsule })
          .ctaStyle(false)
          .enabled(false)
      } else {
        Button(this.keyLocked ? 'Unlock' : 'Lock', { type: ButtonType.Capsule })
          .ctaStyle(this.keyLocked)
          .enabled(!this.busy)
          .onClick(() => {
            this.toggleKeyLock();
          })
      }
      Row({ space: 16 }) {
        Text('Share key')
          .fontSize(TYPE_CAPTION + 1)
          .fontColor(COLOR_TEXT_SECONDARY)
          .onClick(() => {
            this.shareCoDriverKey();
          })
        Text('·')
          .fontSize(TYPE_CAPTION + 1)
          .fontColor(COLOR_MUTED)
        Text(this.cancelArmed ? `Confirm cancel (${formatPriceLabel(this.cancelFeePreview)})` : 'Cancel')
          .fontSize(TYPE_CAPTION + 1)
          .fontColor(this.cancelArmed ? COLOR_DANGER : COLOR_MUTED)
          .onClick(() => {
            this.handleCancelTap();
          })
      }
      .justifyContent(FlexAlign.Center)
      Text(this.quietNote.length > 0 ? this.quietNote
        : (this.msUntilPickup() > 0 && this.activeTrip !== null
          ? `Simulated key · works from ${prettyTripTime(this.activeTrip.pickup_at)}` : 'Simulated key'))
        .quietStyle(false)
    }
    .width('100%')
    .layoutWeight(1)
    .padding({ left: SPACE_GUTTER, right: SPACE_GUTTER, top: 8, bottom: 20 })
    .alignItems(HorizontalAlign.Center)
  }

  // ---- Compact Voice Fallback Prompt (only when ASR unavailable on emulator) ----

  @Builder
  voiceFallbackOverlay() {
    Column() {
      Blank()
      Column({ space: 12 }) {
        Row() {
          Text('Ask SIXT')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_TEXT_PRIMARY)
          Blank()
          Text('Close')
            .fontSize(13)
            .fontColor(COLOR_MUTED)
            .onClick(() => {
              this.showVoiceFallbackSheet = false;
            })
        }
        .width('100%')

        Row({ space: 8 }) {
          TextInput({ text: this.voiceFallbackDraft, placeholder: 'e.g. Upgrade car, add ski rack, lock it in' })
            .layoutWeight(1)
            .height(CONTROL_HEIGHT)
            .fontSize(14)
            .fontColor(COLOR_TEXT_PRIMARY)
            .placeholderColor(COLOR_MUTED)
            .backgroundColor(COLOR_ELEVATED)
            .onChange((val: string) => {
              this.voiceFallbackDraft = val;
            })
          Button('Send', { type: ButtonType.Capsule })
            .height(CONTROL_HEIGHT)
            .fontColor(COLOR_TEXT_PRIMARY)
            .backgroundColor(COLOR_ORANGE)
            .onClick(() => {
              const msg: string = this.voiceFallbackDraft.trim();
              this.showVoiceFallbackSheet = false;
              this.voiceFallbackDraft = '';
              if (msg.length > 0) {
                this.handleVoiceInput(msg);
              }
            })
        }
        .width('100%')
      }
      .width('100%')
      .padding(SPACE_GUTTER)
      .backgroundColor(COLOR_CARD)
      .borderRadius({ topLeft: RADIUS_SHEET, topRight: RADIUS_SHEET })
      .border({ width: { top: 1 }, color: COLOR_HAIRLINE })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#AA000000')
  }

  // ---- Secondary Overflow Sheet (⋯) ----

  @Builder
  menuButton(label: string, accent: boolean, onTap: () => void) {
    Button(label, { type: ButtonType.Capsule })
      .width('100%')
      .height(CONTROL_HEIGHT)
      .fontSize(14)
      .fontColor(COLOR_TEXT_PRIMARY)
      .backgroundColor(accent ? COLOR_ORANGE : COLOR_ELEVATED)
      .onClick(onTap)
  }

  @Builder
  profileRow(profile: TripProfile) {
    Column({ space: 4 }) {
      Row() {
        Text(profile.name)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(COLOR_TEXT_PRIMARY)
        Blank()
        if (this.activeProfileId === profile.id) {
          Text('Loaded')
            .fontSize(11)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_ORANGE)
        }
      }
      .width('100%')
      Text(profile.description)
        .fontSize(12)
        .fontColor(COLOR_MUTED)
        .width('100%')
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 12, bottom: 12 })
    .backgroundColor(COLOR_ELEVATED)
    .borderRadius(16)
    .border({ width: 1, color: this.activeProfileId === profile.id ? COLOR_ORANGE : COLOR_ELEVATED })
    .onClick(() => {
      this.loadProfile(profile);
    })
  }

  // One option in the panel: icon, name, price, check mark when chosen. Tappable only before booking.
  @Builder
  optionRow(kind: string, opt: ConfigOption) {
    Row({ space: 12 }) {
      SymbolGlyph(kind === 'protection' ? protectionSymbol(opt, this.protectionList())
        : (kind === 'mileage' ? mileageSymbol() : addonSymbol(opt)))
        .fontSize(20)
        .fontColor([opt.selected ? COLOR_ORANGE : COLOR_TEXT_SECONDARY])
      Column({ space: 2 }) {
        Text(opt.label)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(COLOR_TEXT_PRIMARY)
          .maxLines(2)
        if (opt.price_label.length > 0) {
          Text(opt.price_label)
            .fontSize(12)
            .fontColor(COLOR_MUTED)
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      if (this.optionBusyId === `${kind}:${opt.id}`) {
        LoadingProgress()
          .width(22)
          .height(22)
          .color(COLOR_ORANGE)
      } else if (opt.selected) {
        SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
          .fontSize(22)
          .fontColor([COLOR_ORANGE])
      } else if (this.activeTrip !== null && this.activeTrip.status === 'staged') {
        SymbolGlyph($r('sys.symbol.circle'))
          .fontSize(22)
          .fontColor([COLOR_MUTED])
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 12, bottom: 12 })
    .backgroundColor(COLOR_ELEVATED)
    .borderRadius(16)
    .border({ width: 1, color: opt.selected ? COLOR_ORANGE : COLOR_ELEVATED })
    .onClick(() => {
      this.changeOption(kind, opt);
    })
  }

  @Builder
  optionsSectionTitle(title: string) {
    Text(title)
      .fontSize(12)
      .fontColor(COLOR_MUTED)
      .width('100%')
      .textAlign(TextAlign.Center)
  }

  // All protection packages, mileage plans and add-ons of the offer (from TripState).
  @Builder
  tripOptionsOverlay() {
    Column() {
      Stack() {
        Text('Add-ons & options')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_TEXT_PRIMARY)
        Row() {
          Text('Done')
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(COLOR_ORANGE)
            .padding({ left: 8, top: 8, bottom: 8 })
            .onClick(() => {
              this.showOptions = false;
            })
        }
        .width('100%')
        .justifyContent(FlexAlign.End)
        .hitTestBehavior(HitTestMode.Transparent)
      }
      .width('100%')
      .height(TOP_BAR_HEIGHT + 12)
      .padding({ left: SPACE_GUTTER, right: SPACE_GUTTER, top: 8 })
      .border({ width: { bottom: 1 }, color: COLOR_HAIRLINE })

      if (this.activeTrip !== null) {
        Scroll() {
          Column({ space: 10 }) {
            Text(this.activeTrip.status === 'staged'
              ? this.totalLabel()
              : `${this.totalLabel()} · booked, options can no longer be changed`)
              .fontSize(13)
              .fontColor(COLOR_TEXT_SECONDARY)
              .width('100%')
              .textAlign(TextAlign.Center)
            if (this.optionsNote.length > 0) {
              Text(this.optionsNote)
                .fontSize(13)
                .fontColor(COLOR_ORANGE)
                .width('100%')
                .textAlign(TextAlign.Center)
            }
            if (this.activeTrip.protections.length > 0) {
              this.optionsSectionTitle('Protection')
              ForEach(this.activeTrip.protections, (o: ConfigOption) => {
                this.optionRow('protection', o)
              }, (o: ConfigOption) => `p-${o.id}-${o.selected}`)
            }
            if (this.activeTrip.mileage_plans.length > 0) {
              this.optionsSectionTitle('Mileage')
              ForEach(this.activeTrip.mileage_plans, (o: ConfigOption) => {
                this.optionRow('mileage', o)
              }, (o: ConfigOption) => `m-${o.id}-${o.selected}`)
            }
            if (this.activeTrip.addons.length > 0) {
              this.optionsSectionTitle('Add-ons')
              ForEach(this.activeTrip.addons, (o: ConfigOption) => {
                this.optionRow('addon', o)
              }, (o: ConfigOption) => `a-${o.id}-${o.selected}`)
            }
          }
          .width('100%')
          .padding({ left: SPACE_GUTTER, right: SPACE_GUTTER, top: 14, bottom: 24 })
        }
        .layoutWeight(1)
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(COLOR_SURFACE)
  }

  @Builder
  overflowMenuOverlay() {
    Column() {
      // Title centered; Done floats on the right without pushing the title off-center.
      Stack() {
        Text(this.showFleetBrowse ? 'Browse fleet' : 'Options')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_TEXT_PRIMARY)
        Row() {
          Text('Done')
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(COLOR_ORANGE)
            .padding({ left: 8, top: 8, bottom: 8 })
            .onClick(() => {
              this.showFleetBrowse = false;
              this.showMenu = false;
            })
        }
        .width('100%')
        .justifyContent(FlexAlign.End)
        .hitTestBehavior(HitTestMode.Transparent)
      }
      .width('100%')
      .height(TOP_BAR_HEIGHT + 12)
      .padding({ left: SPACE_GUTTER, right: SPACE_GUTTER, top: 8 })
      .border({ width: { bottom: 1 }, color: COLOR_HAIRLINE })

      if (this.showFleetBrowse) {
        CarBrowseSheet({
          backendUrl: this.backendUrl,
          fastMock: this.fastMock,
          onClose: () => {
            this.showFleetBrowse = false;
          }
        })
          .layoutWeight(1)
      } else {
        Scroll() {
          Column({ space: 14 }) {
            if (this.menuNote.length > 0) {
              Text(this.menuNote)
                .fontSize(13)
                .fontColor(COLOR_ORANGE)
                .textAlign(TextAlign.Center)
                .width('100%')
            }

            // Context inputs
            Text('Context')
              .fontSize(12)
              .fontColor(COLOR_MUTED)
              .width('100%')
              .textAlign(TextAlign.Center)
            this.menuButton(`Add trip photos (${this.photosRead} read locally)`, false, () => {
              this.addPhotos();
            })
            this.menuButton('Browse SIXT fleet', false, () => {
              this.showFleetBrowse = true;
            })

            // Test profiles (fictional DEMO data through the real calendar and gallery)
            Text('Test profiles')
              .fontSize(12)
              .fontColor(COLOR_MUTED)
              .width('100%')
              .textAlign(TextAlign.Center)
              .margin({ top: 6 })
            ForEach(TripProfileService.all(), (profile: TripProfile) => {
              this.profileRow(profile)
            }, (profile: TripProfile) => profile.id)
            if (this.activeProfileId.length > 0) {
              this.menuButton('Clear test profile', false, () => {
                this.clearProfile();
              })
            }

            // Demo & Self-Heal triggers (only with a trip on screen)
            if (this.activeTrip !== null) {
              Text('Demo & Self-Heal')
                .fontSize(12)
                .fontColor(COLOR_MUTED)
                .width('100%')
                .margin({ top: 6 })
              if (this.activeTrip !== null && this.activeTrip.status !== 'cancelled') {
                this.menuButton('Simulate Flight Delay (+2h)', false, () => {
                  this.triggerSimulatedHeal('flight_delay', 'LH123 delayed +120m');
                })
                this.menuButton('Simulate Weather Alert', false, () => {
                  this.triggerSimulatedHeal('weather_alert', 'Heavy snowfall (-7°C) at St. Anton');
                })
              }
              if (this.activeTrip !== null && this.activeTrip.status === 'confirmed' && this.msUntilPickup() > 0) {
                this.menuButton('Demo: skip to pickup time', false, () => {
                  this.skipToPickup();
                })
              }
              this.menuButton('Start over (clear screen)', false, () => {
                this.clearSharedTrip();
                this.quietNote = '';
                this.showMenu = false;
              })
            }

            // Settings
            Text('Settings')
              .fontSize(12)
              .fontColor(COLOR_MUTED)
              .width('100%')
              .textAlign(TextAlign.Center)
              .margin({ top: 6 })
            TextInput({ text: this.backendUrl, placeholder: 'https://<tunnel-host>' })
              .height(CONTROL_HEIGHT)
              .fontSize(13)
              .fontColor(COLOR_TEXT_PRIMARY)
              .placeholderColor(COLOR_MUTED)
              .backgroundColor(COLOR_ELEVATED)
              .textAlign(TextAlign.Center)
              .onChange((val: string) => {
                this.backendUrl = val;
              })
            this.menuButton('Save backend URL', true, () => {
              BackendConfig.setBaseUrl(this.ctx(), this.backendUrl);
              this.menuNote = 'Backend URL saved';
            })
            Row({ space: 12 }) {
              Text('Fast mock (instant demo)')
                .fontSize(13)
                .fontColor(COLOR_TEXT_PRIMARY)
              Toggle({ type: ToggleType.Switch, isOn: this.fastMock })
                .selectedColor(COLOR_ORANGE)
                .onChange((isOn: boolean) => {
                  this.fastMock = isOn;
                  BackendConfig.setFastMock(this.ctx(), isOn);
                })
            }
            .width('100%')
            .justifyContent(FlexAlign.Center)
            Row({ space: 12 }) {
              Text('Voice replies (TTS)')
                .fontSize(13)
                .fontColor(COLOR_TEXT_PRIMARY)
              Toggle({ type: ToggleType.Switch, isOn: this.autoTts })
                .selectedColor(COLOR_ORANGE)
                .onChange((isOn: boolean) => {
                  this.autoTts = isOn;
                })
            }
            .width('100%')
            .justifyContent(FlexAlign.Center)

            Row({ space: 20 }) {
              Text('Dev services')
                .fontSize(13)
                .fontColor(COLOR_MUTED)
                .decoration({ type: TextDecorationType.Underline })
                .onClick(() => {
                  this.showMenu = false;
                  this.getUIContext().getRouter().pushUrl({ url: 'pages/DevServicesPage' });
                })
              Text('Widgets & Live View')
                .fontSize(13)
                .fontColor(COLOR_MUTED)
                .decoration({ type: TextDecorationType.Underline })
                .onClick(() => {
                  this.showMenu = false;
                  this.getUIContext().getRouter().pushUrl({ url: 'pages/Index' });
                })
            }
            .width('100%')
            .justifyContent(FlexAlign.Center)
            .margin({ top: 8, bottom: 24 })
          }
          .width('100%')
          .padding({ left: SPACE_GUTTER, right: SPACE_GUTTER, top: 16, bottom: 32 })
        }
        .layoutWeight(1)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(COLOR_SURFACE)
  }
}
