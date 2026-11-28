// SIXT Sixth Sense — Zero-to-One-Click Booking Surface.
// Strictly follows UI_SPEC.md: single viewport, zero scroll on the main canvas,
// 1 orange primary CTA, <= 3 lines on the car stage, and all secondary/demo/settings
// tools tucked behind the top-right overflow menu (⋯).
import { common } from '@kit.AbilityKit';
import { BackendConfig } from '../common/BackendConfig';
import { TripApi, TripApiError } from '../common/TripApi';
import { CopilotRequest, HealRequest, PhotoInput, TripState } from '../common/Types';
import { CarBrowseSheet } from '../components/CarBrowseSheet';
import {
  COLOR_CARD,
  COLOR_DANGER,
  COLOR_ELEVATED,
  COLOR_GREEN,
  COLOR_GREEN_DIM,
  COLOR_HAIRLINE,
  COLOR_HEAL_BLUE,
  COLOR_MUTED,
  COLOR_OBSIDIAN,
  COLOR_ORANGE,
  COLOR_SURFACE,
  COLOR_TEXT_PRIMARY,
  COLOR_TEXT_SECONDARY
} from '../components/Theme';
import { AgentMemoryService } from '../services/AgentMemoryService';
import { CalendarService } from '../services/CalendarService';
import { ContextResult } from '../services/ContextResult';
import { ContinuationService } from '../services/ContinuationService';
import { DemoDataService } from '../services/DemoDataService';
import { HealAlertService } from '../services/HealAlertService';
import { MediaVisionService } from '../services/MediaVisionService';
import { p2Error, p2Info, p2Warn } from '../services/P2Log';
import { ShareService } from '../services/ShareService';
import { TripPlanner, TripPlanResult } from '../services/TripPlanner';
import { TripWatchConfig, TripWatchService, WatchCheckReport } from '../services/TripWatchService';
import { VoiceCoPilotService } from '../services/VoiceCoPilotService';
import { SEARCH_RUNNING, TripSessionStore, WidgetController } from '../widgets/WidgetController';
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

@Entry
@Component
struct SixtHomePage {
  // Widget / Live View / Continuation launch triggers
  @StorageProp(KEY_WIDGET_SEQ) @Watch('onWidgetLaunch') widgetLaunchSeq: number = 0;

  // Core booking state
  @State activeTrip: TripState | null = null;
  @State busy: boolean = false;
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
  @State photosRead: number = 0;
  @State memoryCount: number = 0;
  @State backendUrl: string = '';
  @State fastMock: boolean = true;
  @State menuNote: string = '';

  private lastHandledLaunchSeq: number = -1;

  aboutToAppear(): void {
    const config: BackendConfig = BackendConfig.load(this.ctx());
    this.backendUrl = config.baseUrl;
    this.fastMock = config.fastMock;
    this.photosRead = MediaVisionService.picked().length;
    this.memoryCount = AgentMemoryService.memories().length;

    const launchSession: string = AppStorage.get<string>(KEY_WIDGET_SESSION) ?? '';
    if (launchSession.length > 0 && launchSession !== 'mock-session') {
      this.lastHandledLaunchSeq = this.widgetLaunchSeq;
      this.hydrateFromSession(launchSession);
    }
  }

  // Every time the app comes back to the foreground, adopt whatever the widget did meanwhile
  // (new search, Book now, Unlock/Lock, reset) so app and widget always show the same trip.
  onPageShow(): void {
    this.syncFromWidget();
  }

  private syncFromWidget(): void {
    if (this.busy) {
      return;
    }
    const ctx: common.UIAbilityContext = this.ctx();
    this.keyLocked = !WidgetController.isKeyUnlocked(ctx);
    if (WidgetController.searchState(ctx) === SEARCH_RUNNING) {
      this.followWidgetSearch();
      return;
    }
    const sessionId: string = TripSessionStore.getSessionId(ctx, BackendConfig.load(ctx));
    if (sessionId.length === 0 || sessionId === 'mock-session') {
      if (this.activeTrip !== null) {
        this.activeTrip = null;
      }
      return;
    }
    this.hydrateFromSession(sessionId, true);
  }

  // The widget is searching: show the same "Finding your car…" until it finishes.
  private followWidgetSearch(): void {
    this.busy = true;
    this.busyLabel = 'Finding your car…';
    this.activeTrip = null;
    const poll = (): void => {
      if (WidgetController.searchState(this.ctx()) === SEARCH_RUNNING) {
        setTimeout(poll, 1000);
        return;
      }
      this.busy = false;
      this.busyLabel = '';
      this.syncFromWidget();
    };
    setTimeout(poll, 1000);
  }

  aboutToDisappear(): void {
    VoiceCoPilotService.stopListening();
    VoiceCoPilotService.stopSpeaking();
    ShareService.unregisterKnockShare();
    TripWatchService.stopForegroundTimer();
  }

  private ctx(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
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

  // quiet: refresh without the "Loading your car…" state (used when returning to the app).
  private async hydrateFromSession(sessionId: string, quiet: boolean = false): Promise<void> {
    const client: TripApi | null = this.api();
    if (client === null || this.busy) {
      return;
    }
    this.busy = true;
    if (!quiet) {
      this.busyLabel = 'Loading your car…';
      this.quietNote = '';
    }
    try {
      const trip: TripState = await client.getTrip(sessionId);
      if (trip.status === 'cancelled') {
        this.activeTrip = null;
      } else {
        await this.applyTrip(trip, false, false);
      }
    } catch (err) {
      if (err instanceof TripApiError && (err as TripApiError).status === 404) {
        // The backend forgot this session (e.g. restarted): start fresh in app and widget.
        this.activeTrip = null;
        await WidgetController.clearTrip(this.ctx());
      }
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
    this.cancelArmed = false;
    this.cancelFeePreview = '';
    this.quietNote = '';
    // Simulated key state is shared with the One Tap widget (the backend never unlocks).
    this.keyLocked = !WidgetController.isKeyUnlocked(this.ctx());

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
    this.busy = true;
    this.busyLabel = 'Finding your car…';
    this.quietNote = '';
    // Widget + Live View show the same "Finding your car…" while the app searches.
    await WidgetController.markSearching(this.ctx());
    try {
      const res: TripPlanResult = await TripPlanner.plan(this.ctx(), (_step: number) => {
        // Silent pipeline per UI_SPEC.md (no multi-step checklist on screen).
      });
      if (res.trip !== null) {
        // TripPlanner already pushed to widgets & Live View.
        await this.applyTrip(res.trip as TripState, false, true);
      } else {
        this.quietNote = res.error.length > 0 ? res.error : 'No car found';
        await WidgetController.markSearchFailed(this.ctx(), this.quietNote);
      }
    } catch (err) {
      this.quietNote = (err as Error).message;
      await WidgetController.markSearchFailed(this.ctx(), this.quietNote);
    } finally {
      this.busy = false;
      this.busyLabel = '';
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

  private async swapDreamUpgrade(): Promise<void> {
    if (this.busy || this.activeTrip === null || this.activeTrip.dream_upgrade === null) {
      return;
    }
    const req: CopilotRequest = emptyCopilotRequest(this.activeTrip.session_id);
    req.swap_offer_id = this.activeTrip.dream_upgrade.offer_id;
    await this.runCopilotRequest(req);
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

  private toggleKeyLock(): void {
    this.keyLocked = !this.keyLocked;
    this.quietNote = this.keyLocked ? 'Locked · Simulated key' : 'Unlocked · Simulated key';
    // Mirror on the widgets and the Live View ("SIXT · Unlocked" / "SIXT · Active booking").
    WidgetController.setKeyUnlocked(this.ctx(), !this.keyLocked).catch((err: Error) => {
      p2Warn(TAG, `Widget key sync warning: ${err.message}`);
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
        await this.applyTrip(res, false, false);
        this.activeTrip = null;
        this.quietNote = 'Booking cancelled';
        await WidgetController.clearTrip(this.ctx(), 'Booking cancelled');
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

  private toggleAgentMemories(): void {
    if (AgentMemoryService.memories().length > 0) {
      AgentMemoryService.clear();
      this.memoryCount = 0;
      this.menuNote = 'AI memories cleared';
    } else {
      AgentMemoryService.injectDemoMemories();
      this.memoryCount = AgentMemoryService.memories().length;
      this.menuNote = `Loaded ${this.memoryCount} demo AI memories`;
    }
  }

  private async runMenuDemo(label: string, action: () => Promise<string>): Promise<void> {
    this.menuNote = `${label}…`;
    try {
      this.menuNote = await action();
    } catch (err) {
      this.menuNote = `${label} failed: ${(err as Error).message}`;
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
          this.bookedStage(this.activeTrip as TripState)
        } else {
          this.stagedStage(this.activeTrip as TripState)
        }
      }
      .width('100%')
      .height('100%')
      .padding({ left: 24, right: 24, top: 20, bottom: 28 })
      .backgroundColor(COLOR_OBSIDIAN)

      if (this.showVoiceFallbackSheet) {
        this.voiceFallbackOverlay()
      }

      if (this.showMenu) {
        this.overflowMenuOverlay()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(COLOR_OBSIDIAN)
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
      Text('⋯')
        .fontSize(24)
        .fontWeight(FontWeight.Bold)
        .fontColor(COLOR_MUTED)
        .padding({ left: 10, right: 4, top: 4, bottom: 4 })
        .onClick(() => {
          this.showFleetBrowse = false;
          this.showMenu = true;
        })
    }
    .width('100%')
  }

  @Builder
  carSpotlight(imageUrl: string) {
    if (imageUrl.length > 0 && !this.carImageFailed) {
      Image(imageUrl)
        .alt($r('app.media.sixt_car'))
        .width('100%')
        .height(175)
        .objectFit(ImageFit.Contain)
        .onError(() => {
          this.carImageFailed = true;
        })
    } else {
      Image($r('app.media.sixt_car'))
        .width('82%')
        .height(145)
        .objectFit(ImageFit.Contain)
    }
  }

  // State 1 — Idle (Zero-Friction Trigger)
  @Builder
  idleStage() {
    Column({ space: 24 }) {
      Blank()
      Image($r('app.media.sixt_car'))
        .width('72%')
        .height(120)
        .objectFit(ImageFit.Contain)
        .opacity(this.busy ? 0.95 : 0.8)

      Button(this.busy ? (this.busyLabel.length > 0 ? this.busyLabel : 'Finding your car…') : 'Get my car',
        { type: ButtonType.Capsule })
        .width('100%')
        .height(60)
        .fontSize(19)
        .fontWeight(FontWeight.Bold)
        .fontColor(COLOR_TEXT_PRIMARY)
        .backgroundColor(COLOR_ORANGE)
        .enabled(!this.busy)
        .onClick(() => {
          this.getMyCar();
        })

      Text(this.quietNote.length > 0 ? this.quietNote : 'Private · on-device context')
        .fontSize(13)
        .fontColor(this.quietNote.length > 0 ? COLOR_ORANGE : COLOR_MUTED)
        .textAlign(TextAlign.Center)
        .maxLines(2)
      Blank()
    }
    .width('100%')
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Center)
  }

  // State 2 — Staged (One-Click Booking + Single Voice Mic)
  @Builder
  stagedStage(trip: TripState) {
    Column({ space: 14 }) {
      Blank()
      this.carSpotlight(trip.vehicle.image_url)

      Column({ space: 6 }) {
        Text(trip.vehicle.title)
          .fontSize(28)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_TEXT_PRIMARY)
          .textAlign(TextAlign.Center)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })

        Text(this.pickupOneLiner(trip))
          .fontSize(14)
          .fontColor(COLOR_MUTED)
          .textAlign(TextAlign.Center)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })

        Text(trip.total_price)
          .fontSize(24)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_TEXT_PRIMARY)
          .margin({ top: 4 })

        if (trip.dream_upgrade !== null) {
          Text(`Swap to ${trip.dream_upgrade.title} →`)
            .fontSize(13)
            .fontColor(COLOR_ORANGE)
            .margin({ top: 4 })
            .onClick(() => {
              this.swapDreamUpgrade();
            })
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Center)

      Blank()

      Button(this.busy ? (this.busyLabel.length > 0 ? this.busyLabel : 'Booking…') : 'Book now',
        { type: ButtonType.Capsule })
        .width('100%')
        .height(58)
        .fontSize(19)
        .fontWeight(FontWeight.Bold)
        .fontColor(COLOR_TEXT_PRIMARY)
        .backgroundColor(COLOR_ORANGE)
        .enabled(!this.busy)
        .onClick(() => {
          this.bookNow();
        })

      // Single circular Voice Mic control (CoreSpeechKit ASR)
      Column({ space: 6 }) {
        Button(this.listening ? '■' : '🎙', { type: ButtonType.Circle })
          .width(52)
          .height(52)
          .fontSize(20)
          .fontColor(COLOR_TEXT_PRIMARY)
          .backgroundColor(this.listening ? COLOR_ORANGE : COLOR_CARD)
          .border({ width: 1, color: this.listening ? COLOR_ORANGE : COLOR_HAIRLINE })
          .enabled(!this.busy)
          .onClick(() => {
            this.toggleVoiceMic();
          })

        if (this.listening || this.partialTranscript.length > 0 || this.quietNote.length > 0) {
          Text(this.partialTranscript.length > 0
            ? `"${this.partialTranscript}"`
            : (this.listening ? 'Listening…' : this.quietNote))
            .fontSize(12)
            .fontColor(this.listening ? COLOR_ORANGE : COLOR_MUTED)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Center)
      .margin({ top: 6 })
    }
    .width('100%')
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Center)
  }

  // State 3 — Booked (Drive Away / Digital Key)
  @Builder
  bookedStage(trip: TripState) {
    Column({ space: 16 }) {
      Text(this.bookedStatusLabel(trip))
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.isHealed(trip) ? COLOR_TEXT_PRIMARY : COLOR_GREEN)
        .backgroundColor(this.isHealed(trip) ? COLOR_HEAL_BLUE : COLOR_GREEN_DIM)
        .padding({ left: 14, right: 14, top: 6, bottom: 6 })
        .borderRadius(20)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ top: 12 })

      Blank()
      this.carSpotlight(trip.vehicle.image_url)

      Column({ space: 6 }) {
        Text(trip.vehicle.title)
          .fontSize(28)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_TEXT_PRIMARY)
          .textAlign(TextAlign.Center)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })

        Text(this.pickupOneLiner(trip))
          .fontSize(14)
          .fontColor(COLOR_MUTED)
          .textAlign(TextAlign.Center)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Center)

      Blank()

      Column({ space: 8 }) {
        Button(this.keyLocked ? 'Unlock' : 'Lock', { type: ButtonType.Capsule })
          .width('100%')
          .height(58)
          .fontSize(19)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_TEXT_PRIMARY)
          .backgroundColor(this.keyLocked ? COLOR_ORANGE : COLOR_CARD)
          .border({ width: this.keyLocked ? 0 : 1, color: COLOR_HAIRLINE })
          .enabled(!this.busy)
          .onClick(() => {
            this.toggleKeyLock();
          })

        Text(this.quietNote.length > 0 ? this.quietNote : 'Simulated key')
          .fontSize(12)
          .fontColor(COLOR_MUTED)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Center)

      Row({ space: 20 }) {
        Text('Share key')
          .fontSize(13)
          .fontColor(COLOR_TEXT_SECONDARY)
          .onClick(() => {
            this.shareCoDriverKey();
          })
        Text('·')
          .fontSize(13)
          .fontColor(COLOR_MUTED)
        Text(this.cancelArmed ? `Confirm cancel (${this.cancelFeePreview})` : 'Cancel')
          .fontSize(13)
          .fontColor(this.cancelArmed ? COLOR_DANGER : COLOR_MUTED)
          .onClick(() => {
            this.handleCancelTap();
          })
      }
      .margin({ top: 6 })
    }
    .width('100%')
    .layoutWeight(1)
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
            .height(42)
            .fontSize(14)
            .fontColor(COLOR_TEXT_PRIMARY)
            .placeholderColor(COLOR_MUTED)
            .backgroundColor(COLOR_OBSIDIAN)
            .onChange((val: string) => {
              this.voiceFallbackDraft = val;
            })
          Button('Send', { type: ButtonType.Capsule })
            .height(42)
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
      .padding(20)
      .backgroundColor(COLOR_CARD)
      .borderRadius({ topLeft: 20, topRight: 20 })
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
      .height(42)
      .fontSize(14)
      .fontColor(COLOR_TEXT_PRIMARY)
      .backgroundColor(accent ? COLOR_ORANGE : COLOR_ELEVATED)
      .onClick(onTap)
  }

  @Builder
  overflowMenuOverlay() {
    Column() {
      Row() {
        Text(this.showFleetBrowse ? 'Browse fleet' : 'Options')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_TEXT_PRIMARY)
        Blank()
        Text('Done')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(COLOR_ORANGE)
          .onClick(() => {
            this.showFleetBrowse = false;
            this.showMenu = false;
          })
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 20, bottom: 14 })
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
                .width('100%')
            }

            // Context inputs
            Text('Context')
              .fontSize(12)
              .fontColor(COLOR_MUTED)
              .width('100%')
            this.menuButton(`Add trip photos (${this.photosRead} read locally)`, false, () => {
              this.addPhotos();
            })
            this.menuButton(
              this.memoryCount > 0 ? `Clear AI memories (${this.memoryCount})` : 'Load demo AI memories',
              false,
              () => {
                this.toggleAgentMemories();
              }
            )
            this.menuButton('Browse SIXT fleet', false, () => {
              this.showFleetBrowse = true;
            })

            // Demo & Self-Heal triggers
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
            this.menuButton('Add demo trip to calendar', false, () => {
              this.runMenuDemo('Calendar', async (): Promise<string> => {
                const n: number = await DemoDataService.addCalendarEvents(this.ctx());
                return `Added ${n} demo calendar event(s)`;
              });
            })
            this.menuButton('Save demo photos to gallery', false, () => {
              this.runMenuDemo('Gallery', async (): Promise<string> => {
                const n: number = await DemoDataService.savePhotosToGallery(this.ctx());
                return `Saved ${n} demo photo(s)`;
              });
            })
            this.menuButton('Add demo shared booking', false, () => {
              DemoDataService.addSharedBooking();
              this.menuNote = 'Demo shared booking added';
            })
            this.menuButton('Remove demo calendar events', false, () => {
              this.runMenuDemo('Cleanup', async (): Promise<string> => {
                const n: number = await DemoDataService.removeCalendarEvents(this.ctx());
                return `Removed ${n} demo event(s)`;
              });
            })
            if (this.activeTrip !== null) {
              this.menuButton('Start over (clear screen)', false, () => {
                this.activeTrip = null;
                this.quietNote = '';
                this.showMenu = false;
                // Same reset on the widget and Live View.
                WidgetController.clearTrip(this.ctx()).catch((err: Error) => {
                  p2Warn(TAG, `Widget reset warning: ${err.message}`);
                });
              })
            }

            // Settings
            Text('Settings')
              .fontSize(12)
              .fontColor(COLOR_MUTED)
              .width('100%')
              .margin({ top: 6 })
            TextInput({ text: this.backendUrl, placeholder: 'https://<tunnel-host>' })
              .height(40)
              .fontSize(13)
              .fontColor(COLOR_TEXT_PRIMARY)
              .placeholderColor(COLOR_MUTED)
              .backgroundColor(COLOR_OBSIDIAN)
              .onChange((val: string) => {
                this.backendUrl = val;
              })
            this.menuButton('Save backend URL', true, () => {
              BackendConfig.setBaseUrl(this.ctx(), this.backendUrl);
              this.menuNote = 'Backend URL saved';
            })
            Row() {
              Text('Fast mock (instant demo)')
                .fontSize(13)
                .fontColor(COLOR_TEXT_PRIMARY)
                .layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.fastMock })
                .selectedColor(COLOR_ORANGE)
                .onChange((isOn: boolean) => {
                  this.fastMock = isOn;
                  BackendConfig.setFastMock(this.ctx(), isOn);
                })
            }
            .width('100%')
            Row() {
              Text('Voice replies (TTS)')
                .fontSize(13)
                .fontColor(COLOR_TEXT_PRIMARY)
                .layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.autoTts })
                .selectedColor(COLOR_ORANGE)
                .onChange((isOn: boolean) => {
                  this.autoTts = isOn;
                })
            }
            .width('100%')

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
            .margin({ top: 8, bottom: 24 })
          }
          .width('100%')
          .padding({ left: 20, right: 20, top: 16, bottom: 32 })
        }
        .layoutWeight(1)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(COLOR_SURFACE)
  }
}
