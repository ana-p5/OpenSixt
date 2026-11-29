// SIXT Sixth Sense — Zero-to-One-Click Booking Surface.
// Strictly follows UI_SPEC.md: single viewport, zero scroll on the main canvas,
// 1 orange primary CTA, <= 3 lines on the car stage, and all secondary/demo/settings
// tools tucked behind the top-right overflow menu (⋯).
import { common } from '@kit.AbilityKit';
import { BackendConfig } from '../common/BackendConfig';
import { TripApi } from '../common/TripApi';
import {
  ConfigOption,
  CopilotRequest,
  CopilotVoiceRequest,
  CopilotVoiceResponse,
  HealRequest,
  PhotoInput,
  TripState
} from '../common/Types';
import { CarBrowseSheet } from '../components/CarBrowseSheet';
import { CopilotChatTurn, CopilotSheet } from '../components/CopilotSheet';
import { addonSymbol, mileageSymbol, protectionSymbol } from '../components/OptionIcons';
import { ProfileSwitcherSection, demoPhotoResource } from '../components/ProfileSwitcherSection';
import {
  COLOR_BG_BOTTOM,
  COLOR_BG_MID,
  COLOR_BG_TOP,
  COLOR_CARD,
  COLOR_CHIP,
  COLOR_DANGER,
  COLOR_ELEVATED,
  COLOR_GREEN,
  COLOR_HAIRLINE,
  COLOR_HEAL_BLUE,
  COLOR_MUTED,
  COLOR_OBSIDIAN,
  COLOR_ORANGE,
  COLOR_ORANGE_DIM,
  COLOR_SURFACE,
  COLOR_TEXT_PRIMARY,
  COLOR_TEXT_SECONDARY,
  CONTROL_HEIGHT,
  CTA_HEIGHT,
  SPACE_GUTTER,
  TOP_BAR_HEIGHT,
  TYPE_BODY,
  TYPE_CAPTION,
  TYPE_SUB,
  PriceValue,
  STUDIO_COPPER,
  STUDIO_COPPER_CLEAR,
  STUDIO_STOPS_BOTTOM,
  STUDIO_STOPS_FLOOR,
  STUDIO_STOPS_MID,
  STUDIO_STOPS_TOP,
  formatMoney,
  formatPriceLabel,
  parsePrice,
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
import {
  ProfileLoadResult,
  ProfilePhoto,
  SeedAllResult,
  TripProfile,
  TripProfileService
} from '../services/TripProfiles';
import { TripWatchConfig, TripWatchService, WatchCheckReport } from '../services/TripWatchService';
import { RecordedAudio, VoiceCoPilotService } from '../services/VoiceCoPilotService';
import { LiveViewService } from '../widgets/LiveViewService';
import { SEARCH_ERROR, SEARCH_FOUND, SEARCH_RUNNING, TripSessionStore, WidgetController } from '../widgets/WidgetController';
import { KEY_WIDGET_SEQ, KEY_WIDGET_SESSION } from '../widgets/WidgetLaunch';
import { WidgetUpdater } from '../widgets/WidgetUpdater';

const TAG: string = 'SixtHome';
const MAX_PHOTOS: number = 5;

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

  // Conversational Voice + Text Copilot state
  @State autoTts: boolean = true;
  @State showCopilot: boolean = false;
  @State copilotTurns: CopilotChatTurn[] = [];
  @State copilotRecording: boolean = false;
  @State copilotThinking: boolean = false;
  @State copilotMicLevel: number = 0;
  @State copilotRecordingMs: number = 0;
  @State copilotStatusNote: string = '';
  @State copilotVoiceMuted: boolean = false;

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
  @State photosRead: number = 0;
  @State activeProfileId: string = ''; // loaded test profile ('' = none)
  @State savedGalleryIds: string[] = []; // profiles whose screenshots are already saved to Gallery
  @State profileBusy: boolean = false;
  @State inspectedPhoto: ProfilePhoto | null = null;
  @State inspectedProfileName: string = '';
  @State backendUrl: string = '';
  @State fastMock: boolean = false;
  @State menuNote: string = '';

  private lastHandledLaunchSeq: number = -1;
  private copilotTurnSeq: number = 0;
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
    this.savedGalleryIds = TripProfileService.savedGalleryIds(this.ctx());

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

  onBackPress(): boolean {
    if (this.inspectedPhoto !== null) {
      this.inspectedPhoto = null;
      return true;
    }
    if (this.showCopilot) {
      this.closeCopilot();
      return true;
    }
    if (this.showFleetBrowse) {
      this.showFleetBrowse = false;
      return true;
    }
    if (this.showMenu) {
      this.showMenu = false;
      return true;
    }
    if (this.showOptions) {
      this.showOptions = false;
      return true;
    }
    return false;
  }

  aboutToDisappear(): void {
    this.stopSharedPoll();
    this.copilotRecording = false;
    this.copilotMicLevel = 0;
    this.copilotRecordingMs = 0;
    this.showCopilot = false;
    this.copilotTurns = [];
    VoiceCoPilotService.shutdown().catch((err: Error) => {
      p2Warn(TAG, `VoiceCoPilotService shutdown warning: ${err.message}`);
    });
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
        if (current === null ||
          current.session_id !== trip.session_id ||
          current.status !== trip.status ||
          current.pickup_at !== trip.pickup_at ||
          current.total_price !== trip.total_price ||
          current.last_heal_summary !== trip.last_heal_summary ||
          current.vehicle.offer_id !== trip.vehicle.offer_id) {
          this.applyTrip(trip, false, false);
        }
        this.keyLocked = WidgetController.isKeyLocked(ctx);
        return;
      }
    }
    if (this.activeTrip !== null) {
      this.activeTrip = null;
      this.showOptions = false;
      this.resetCopilotState();
      this.cancelArmed = false;
      this.cancelFeePreview = '';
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
    this.showOptions = false;
    this.resetCopilotState();
    this.cancelFeePreview = '';
    this.cancelArmed = false;
    this.keyLocked = true;
    TripWatchService.stopWatching(true, this.ctx());
    ShareService.unregisterKnockShare();
    ContinuationService.clearActiveTrip();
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
    const prevSessionId: string = this.activeTrip !== null ? this.activeTrip.session_id : '';
    if (prevSessionId.length > 0 && prevSessionId !== trip.session_id) {
      this.copilotTurns = [];
      this.copilotStatusNote = '';
    }
    const url: string = trip.vehicle.image_url;
    if (url !== this.lastCarImageUrl) {
      this.lastCarImageUrl = url;
      this.carImageFailed = false;
    }
    this.activeTrip = trip;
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

    if (speakReply && this.autoTts && !this.copilotVoiceMuted && trip.spoken_reply.length > 0) {
      VoiceCoPilotService.speak(trip.spoken_reply).catch((err: Error) => {
        p2Warn(TAG, `TTS speak warning: ${err.message}`);
      });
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
      if (confirmed.calendar_writeback.title.length > 0) {
        CalendarService.writeRentalEvent(confirmed.calendar_writeback, this.ctx()).catch((err: Error) => {
          p2Warn(TAG, `Calendar writeback warning: ${err.message}`);
        });
      }
      await this.applyTrip(confirmed, true, true);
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
    const subLow: string = trip.vehicle.subtitle.toLowerCase();
    const titleLow: string = trip.vehicle.title.toLowerCase();
    const isVan: boolean = (subLow.includes('van') && !subLow.includes('minivan') && !subLow.includes('mini_van')) ||
      subLow.includes('cargo') ||
      subLow.includes('truck') ||
      titleLow.includes('sprinter') ||
      titleLow.includes('crafter') ||
      titleLow.includes('cargo');
    const vehicleType: string = isVan ? 'van' : 'car';
    const params: string[] = [
      `zen_pu_title=${station}`,
      `zen_do_title=${station}`,
      `zen_pu_time=${iso(trip.pickup_at)}`,
      `zen_do_time=${iso(trip.return_at)}`,
      `zen_vehicle_type=${vehicleType}`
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

  private async runCopilotRequest(req: CopilotRequest): Promise<boolean> {
    if (this.busy) {
      return false;
    }
    const client: TripApi | null = this.api();
    if (client === null) {
      this.quietNote = 'Backend URL not set (open ⋯)';
      return false;
    }
    this.busy = true;
    this.busyLabel = 'Updating…';
    this.quietNote = '';
    try {
      const updated: TripState = await client.copilot(req);
      await this.applyTrip(updated, true, true);
      return true;
    } catch (err) {
      this.quietNote = (err as Error).message;
      return false;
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

  private resetCopilotState(): void {
    this.cancelCopilotRecording();
    this.showCopilot = false;
    this.copilotTurns = [];
    this.copilotThinking = false;
    this.copilotStatusNote = '';
  }

  private openCopilot(): void {
    if (this.busy || this.activeTrip === null || this.activeTrip.status === 'cancelled') {
      return;
    }
    this.copilotStatusNote = '';
    this.showCopilot = true;
  }

  private closeCopilot(): void {
    this.cancelCopilotRecording();
    this.showCopilot = false;
  }

  private cancelCopilotRecording(): void {
    this.copilotRecording = false;
    this.copilotMicLevel = 0;
    this.copilotRecordingMs = 0;
    if (VoiceCoPilotService.isRecording()) {
      VoiceCoPilotService.cancelRecording().catch((err: Error) => {
        p2Warn(TAG, `cancelRecording warning: ${err.message}`);
      });
    }
  }

  private copilotSubtitle(trip: TripState): string {
    const station: string = trip.pickup_station.trim();
    const total: string = this.totalLabel();
    if (station.length > 0 && total.length > 0) {
      return `${station} · ${total}`;
    }
    return station.length > 0 ? station : total;
  }

  private async toggleCopilotRecording(): Promise<void> {
    if (this.copilotThinking || this.activeTrip === null) {
      return;
    }
    if (!this.copilotRecording) {
      this.copilotStatusNote = '';
      this.copilotMicLevel = 0;
      this.copilotRecordingMs = 0;
      const started: boolean = await VoiceCoPilotService.startRecording(
        this.ctx(),
        (rms: number, elapsedMs: number): void => {
          this.copilotMicLevel = rms;
          this.copilotRecordingMs = elapsedMs;
        }
      );
      if (started) {
        this.copilotRecording = true;
      } else {
        const status: string = VoiceCoPilotService.lastStatus();
        this.copilotStatusNote = status.length > 0
          ? status
          : 'Microphone unavailable — type your request below';
      }
      return;
    }

    this.copilotRecording = false;
    this.copilotMicLevel = 0;
    this.copilotRecordingMs = 0;
    const recorded: RecordedAudio | null = await VoiceCoPilotService.stopRecording();
    if (recorded === null) {
      const status: string = VoiceCoPilotService.lastStatus();
      this.copilotStatusNote = status.length > 0
        ? status
        : 'No audio captured — try speaking again or type below';
      return;
    }

    const client: TripApi | null = this.api();
    if (client === null) {
      this.copilotStatusNote = 'Backend URL not set (open ⋯)';
      return;
    }
    const sessionId: string = this.activeTrip.session_id;
    this.copilotThinking = true;
    this.copilotStatusNote = '';
    try {
      const body: CopilotVoiceRequest = {
        session_id: sessionId,
        audio_b64: recorded.wavBase64,
        audio_format: 'wav',
        message: ''
      };
      const res: CopilotVoiceResponse = await client.copilotVoice(body);
      await this.handleCopilotVoiceResponse(res, true, '');
    } catch (err) {
      this.copilotStatusNote = (err as Error).message;
      p2Warn(TAG, `copilotVoice audio failed: ${this.copilotStatusNote}`);
    } finally {
      this.copilotThinking = false;
    }
  }

  private async sendCopilotText(rawText: string): Promise<void> {
    const clean: string = rawText.trim();
    if (clean.length === 0 || this.copilotThinking || this.activeTrip === null) {
      return;
    }
    if (this.copilotRecording) {
      this.cancelCopilotRecording();
    }
    const client: TripApi | null = this.api();
    if (client === null) {
      this.copilotStatusNote = 'Backend URL not set (open ⋯)';
      return;
    }
    const sessionId: string = this.activeTrip.session_id;
    this.copilotThinking = true;
    this.copilotStatusNote = '';
    try {
      const body: CopilotVoiceRequest = {
        session_id: sessionId,
        audio_b64: '',
        audio_format: 'wav',
        message: clean
      };
      const res: CopilotVoiceResponse = await client.copilotVoice(body);
      await this.handleCopilotVoiceResponse(res, false, clean);
    } catch (err) {
      this.copilotStatusNote = (err as Error).message;
      p2Warn(TAG, `copilotVoice text failed: ${this.copilotStatusNote}`);
    } finally {
      this.copilotThinking = false;
    }
  }

  private async handleCopilotVoiceResponse(
    res: CopilotVoiceResponse,
    viaVoice: boolean,
    fallbackUserText: string
  ): Promise<void> {
    const prevStatus: string = this.activeTrip !== null ? this.activeTrip.status : '';
    const appended: CopilotChatTurn[] = [];
    const userText: string = res.transcript.trim().length > 0
      ? res.transcript.trim()
      : fallbackUserText.trim();
    if (userText.length > 0) {
      this.copilotTurnSeq += 1;
      appended.push(new CopilotChatTurn(`turn-${this.copilotTurnSeq}-u`, 'user', userText, [], viaVoice));
    }
    const assistantText: string = res.reply.trim().length > 0
      ? res.reply.trim()
      : res.trip.spoken_reply.trim();
    const actionsList: string[] = res.actions !== null && res.actions !== undefined
      ? res.actions.slice(0)
      : [];
    if (assistantText.length > 0 || actionsList.length > 0) {
      this.copilotTurnSeq += 1;
      appended.push(new CopilotChatTurn(`turn-${this.copilotTurnSeq}-a`, 'assistant', assistantText, actionsList, false));
    }
    if (appended.length > 0) {
      this.copilotTurns = this.copilotTurns.concat(appended);
    }

    if (res.trip.status === 'cancelled') {
      await LiveViewService.stopLiveView(this.ctx());
      await this.applyTrip(res.trip, true, false);
      this.resetCopilotState();
      this.activeTrip = null;
      this.quietNote = 'Booking cancelled';
    } else if (prevStatus === 'staged' && res.trip.status === 'confirmed') {
      if (res.trip.calendar_writeback.title.length > 0) {
        CalendarService.writeRentalEvent(res.trip.calendar_writeback, this.ctx()).catch((err: Error) => {
          p2Warn(TAG, `Calendar writeback warning: ${err.message}`);
        });
      }
      await this.applyTrip(res.trip, true, false);
      p2Info(TAG, `copilot booked reservation=${res.trip.reservation_id}`);
    } else {
      await this.applyTrip(res.trip, true, false);
    }

    if (!this.copilotVoiceMuted && res.trip.spoken_reply.length > 0) {
      VoiceCoPilotService.speak(res.trip.spoken_reply).catch((err: Error) => {
        p2Warn(TAG, `TTS speak warning: ${err.message}`);
      });
    }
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
    const ok: boolean = await this.runCopilotRequest(req);
    if (ok) {
      this.quietNote = 'Co-driver added';
    }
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
        this.resetCopilotState();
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

  private simulatedDelayDetail(trip: TripState): string {
    const calTitle: string = trip.calendar_writeback.title.trim();
    const subject: string = calTitle.length > 0
      ? calTitle
      : (trip.pickup_station.trim().length > 0 ? trip.pickup_station.trim() : 'Trip pickup');
    return `${subject} delayed +120m`;
  }

  private simulatedWeatherDetail(trip: TripState): string {
    const dest: string = trip.world.destination_name.trim();
    const place: string = dest.length > 0
      ? dest
      : (trip.pickup_station.trim().length > 0 ? trip.pickup_station.trim() : 'destination');
    const condition: string = trip.world.is_winter ? 'Heavy snowfall' : 'Severe storm';
    return `${condition} at ${place}`;
  }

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
  private async loadProfile(profile: TripProfile, forceSaveGallery: boolean = false): Promise<void> {
    if (this.busy || this.profileBusy) {
      return;
    }
    this.profileBusy = true;
    this.menuNote = forceSaveGallery
      ? `Saving ${profile.name} to Gallery…`
      : `Switching to ${profile.name}…`;
    try {
      const res: ProfileLoadResult = await TripProfileService.load(this.ctx(), profile, forceSaveGallery);
      this.activeProfileId = profile.id;
      this.savedGalleryIds = TripProfileService.savedGalleryIds(this.ctx());
      this.photosRead = MediaVisionService.picked().length;
      this.clearSharedTrip();
      this.menuNote = '';
      if (res.galleryCached) {
        this.quietNote = res.calendar
          ? `Switched to ${profile.name} (instant · Gallery synced)`
          : `Switched to ${profile.name} (instant · Gallery synced · no calendar)`;
      } else {
        const calNote: string = res.calendar ? '' : ', no calendar';
        this.quietNote = `Loaded ${profile.name} (${res.photos}/${res.photosWanted} gallery photos saved${calNote})`;
      }
      this.showMenu = false;
    } catch (err) {
      this.menuNote = `${profile.name} failed: ${(err as Error).message}`;
    } finally {
      this.profileBusy = false;
    }
  }

  private async seedAllGalleries(): Promise<void> {
    if (this.busy || this.profileBusy) {
      return;
    }
    this.profileBusy = true;
    this.menuNote = 'Saving all 5 profile galleries (1 system dialog)…';
    try {
      const res: SeedAllResult = await TripProfileService.seedAllGalleries(this.ctx());
      this.savedGalleryIds = TripProfileService.savedGalleryIds(this.ctx());
      if (res.savedPhotos > 0) {
        this.menuNote =
          `Synced ${res.savedPhotos}/${res.totalPhotos} gallery photos across ` +
          `${res.savedProfileIds.length} profile(s) · 1-tap switch ready`;
      } else {
        this.menuNote = 'Gallery save cancelled — tap any profile to save on demand';
      }
    } catch (err) {
      this.menuNote = `Gallery sync failed: ${(err as Error).message}`;
    } finally {
      this.profileBusy = false;
    }
  }

  private async clearProfile(): Promise<void> {
    if (this.busy || this.profileBusy) {
      return;
    }
    this.profileBusy = true;
    this.menuNote = 'Clearing test profile…';
    try {
      const removed: number = await TripProfileService.clear(this.ctx());
      this.activeProfileId = '';
      this.savedGalleryIds = TripProfileService.savedGalleryIds(this.ctx());
      this.photosRead = MediaVisionService.picked().length;
      this.clearSharedTrip();
      this.quietNote = '';
      this.menuNote = `Test profile cleared (${removed} calendar event(s) removed; screenshots stay in Gallery)`;
    } catch (err) {
      this.menuNote = `Clearing failed: ${(err as Error).message}`;
    } finally {
      this.profileBusy = false;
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

      if (this.showOptions && this.activeTrip !== null && this.activeTrip.status !== 'cancelled') {
        this.tripOptionsOverlay()
      }

      if (this.showMenu) {
        this.overflowMenuOverlay()
      }

      if (this.showCopilot && this.activeTrip !== null && this.activeTrip.status !== 'cancelled') {
        CopilotSheet({
          tripTitle: this.activeTrip.vehicle.title,
          tripSubtitle: this.copilotSubtitle(this.activeTrip),
          tripStatus: this.activeTrip.status,
          turns: this.copilotTurns,
          recording: this.copilotRecording,
          thinking: this.copilotThinking,
          micLevel: this.copilotMicLevel,
          recordingMs: this.copilotRecordingMs,
          statusNote: this.copilotStatusNote,
          voiceMuted: this.copilotVoiceMuted,
          onToggleRecord: (): void => {
            this.toggleCopilotRecording();
          },
          onCancelRecord: (): void => {
            this.cancelCopilotRecording();
          },
          onSendText: (text: string): void => {
            this.sendCopilotText(text);
          },
          onToggleMute: (): void => {
            this.copilotVoiceMuted = !this.copilotVoiceMuted;
            this.autoTts = !this.copilotVoiceMuted;
          },
          onClose: (): void => {
            this.closeCopilot();
          }
        })
      }

      if (this.inspectedPhoto !== null) {
        this.photoLightboxOverlay()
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
        this.menuNote = '';
        this.photosRead = MediaVisionService.picked().length;
        this.savedGalleryIds = TripProfileService.savedGalleryIds(this.ctx());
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
        ForEach(this.activeTrip.protections.filter((o: ConfigOption) => o.selected), (_o: ConfigOption) => {
          this.optionIcon(protectionSymbol())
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

  // Quiet secondary pill to open the conversational Voice + Text Copilot overlay.
  @Builder
  askSixtButton() {
    Button({ type: ButtonType.Capsule }) {
      Row({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.mic'))
          .fontSize(15)
          .fontColor([COLOR_ORANGE])
        Text('Ask SIXT')
          .fontSize(TYPE_SUB)
          .fontWeight(FontWeight.Medium)
          .fontColor(COLOR_TEXT_PRIMARY)
      }
      .alignItems(VerticalAlign.Center)
    }
    .height(42)
    .padding({ left: 20, right: 20 })
    .backgroundColor(COLOR_ELEVATED)
    .border({ width: 1, color: COLOR_HAIRLINE })
    .enabled(!this.busy)
    .opacity(this.busy ? 0.5 : 1)
    .onClick((): void => {
      this.openCopilot();
    })
  }

  // State 2 — Staged (One-Click Booking + Quiet Ask SIXT Copilot Pill)
  @Builder
  stagedStage() {
    Column({ space: 12 }) {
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
      this.askSixtButton()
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

  // State 3 — Booked (Drive Away / Digital Key + Quiet Ask SIXT Copilot Pill)
  @Builder
  bookedStage() {
    Column({ space: 12 }) {
      this.carCard()
      Button(this.keyLocked ? 'Unlock' : 'Lock', { type: ButtonType.Capsule })
        .ctaStyle(this.keyLocked)
        .enabled(!this.busy)
        .onClick(() => {
          this.toggleKeyLock();
        })
      this.askSixtButton()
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
      Text(this.quietNote.length > 0 ? this.quietNote : 'Simulated key')
        .quietStyle(false)
    }
    .width('100%')
    .layoutWeight(1)
    .padding({ left: SPACE_GUTTER, right: SPACE_GUTTER, top: 8, bottom: 20 })
    .alignItems(HorizontalAlign.Center)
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
  photoLightboxOverlay() {
    if (this.inspectedPhoto !== null) {
      Column({ space: 14 }) {
        Row({ space: 12 }) {
          Column({ space: 2 }) {
            Text(this.inspectedProfileName)
              .fontSize(15)
              .fontWeight(FontWeight.Bold)
              .fontColor(COLOR_TEXT_PRIMARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(this.inspectedPhoto.capturedLabel)
              .fontSize(12)
              .fontColor(COLOR_MUTED)
              .maxLines(1)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Text('Close')
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(COLOR_ORANGE)
            .padding({ left: 10, top: 8, bottom: 8 })
            .onClick((): void => {
              this.inspectedPhoto = null;
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Image(demoPhotoResource(this.inspectedPhoto.name))
          .width('100%')
          .layoutWeight(1)
          .objectFit(ImageFit.Contain)
          .borderRadius(14)

        Column({ space: 10 }) {
          Row({ space: 8 }) {
            Text(this.inspectedPhoto.label)
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .fontColor(COLOR_TEXT_PRIMARY)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
          }
          .width('100%')

          Row({ space: 6 }) {
            SymbolGlyph(this.inspectedPhoto.isTripClue
              ? $r('sys.symbol.checkmark_circle_fill')
              : $r('sys.symbol.checkmark_shield'))
              .fontSize(14)
              .fontColor([this.inspectedPhoto.isTripClue ? COLOR_ORANGE : COLOR_TEXT_SECONDARY])
            Text(this.inspectedPhoto.isTripClue
              ? 'Trip screenshot · read locally by OCR'
              : 'Everyday gallery photo · ignored by OCR')
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.inspectedPhoto.isTripClue ? COLOR_ORANGE : COLOR_TEXT_SECONDARY)
              .layoutWeight(1)
          }
          .width('100%')
          .padding({ left: 12, right: 12, top: 8, bottom: 8 })
          .backgroundColor(this.inspectedPhoto.isTripClue ? COLOR_ORANGE_DIM : COLOR_ELEVATED)
          .borderRadius(12)
          .border({ width: 1, color: this.inspectedPhoto.isTripClue ? COLOR_ORANGE : COLOR_HAIRLINE })
          .alignItems(VerticalAlign.Center)

          Button('Close', { type: ButtonType.Capsule })
            .width('100%')
            .height(CONTROL_HEIGHT)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(COLOR_TEXT_PRIMARY)
            .backgroundColor(COLOR_ELEVATED)
            .border({ width: 1, color: COLOR_HAIRLINE })
            .onClick((): void => {
              this.inspectedPhoto = null;
            })
        }
        .width('100%')
        .padding(16)
        .backgroundColor(COLOR_CARD)
        .borderRadius(16)
        .border({ width: 1, color: COLOR_HAIRLINE })
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .height('100%')
      .padding({ left: SPACE_GUTTER, right: SPACE_GUTTER, top: 16, bottom: 24 })
      .backgroundColor('#EE08090C')
    }
  }

  // One option in the panel: icon, name, price, check mark when chosen. Tappable only before booking.
  @Builder
  optionRow(kind: string, opt: ConfigOption) {
    Row({ space: 12 }) {
      SymbolGlyph(kind === 'protection' ? protectionSymbol() : (kind === 'mileage' ? mileageSymbol() : addonSymbol(opt)))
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
            Text('Mock trip profiles')
              .fontSize(12)
              .fontColor(COLOR_MUTED)
              .width('100%')
              .textAlign(TextAlign.Center)
              .margin({ top: 6 })
            ProfileSwitcherSection({
              activeProfileId: this.activeProfileId,
              savedGalleryIds: this.savedGalleryIds,
              busy: this.busy || this.profileBusy,
              onSelectProfile: (profile: TripProfile): void => {
                this.loadProfile(profile, false);
              },
              onResaveActive: (profile: TripProfile): void => {
                this.loadProfile(profile, true);
              },
              onSeedAll: (): void => {
                this.seedAllGalleries();
              },
              onClear: (): void => {
                this.clearProfile();
              },
              onInspectPhoto: (photo: ProfilePhoto, profile: TripProfile): void => {
                this.inspectedPhoto = photo;
                this.inspectedProfileName = profile.name;
              }
            })

            // Demo & Self-Heal triggers (only with a trip on screen)
            if (this.activeTrip !== null) {
              Text('Demo & Self-Heal')
                .fontSize(12)
                .fontColor(COLOR_MUTED)
                .width('100%')
                .margin({ top: 6 })
              if (this.activeTrip !== null && this.activeTrip.status !== 'cancelled') {
                this.menuButton('Simulate Flight Delay (+2h)', false, () => {
                  if (this.activeTrip !== null) {
                    this.triggerSimulatedHeal('flight_delay', this.simulatedDelayDetail(this.activeTrip));
                  }
                })
                this.menuButton('Simulate Weather Alert', false, () => {
                  if (this.activeTrip !== null) {
                    this.triggerSimulatedHeal('weather_alert', this.simulatedWeatherDetail(this.activeTrip));
                  }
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
                  this.copilotVoiceMuted = !isOn;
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
