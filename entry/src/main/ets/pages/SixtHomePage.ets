// SIXT Sixth Sense flagship automotive HUD.
// Visual system: Obsidian #08090C, Card #14161B, Hairline #262A31,
// SIXT Orange #FF5F00, Confirmed Green #2E9E4F, Self-Heal Blue #1E6FD9.
import { common } from '@kit.AbilityKit';
import { BackendConfig } from '../common/BackendConfig';
import { TripApi } from '../common/TripApi';
import {
  ConfigOption,
  CopilotRequest,
  HealRequest,
  HealthResponse,
  KnockSharePayload,
  PhotoInput,
  TripState,
  VehicleOffer
} from '../common/Types';
import { CarBrowseSheet } from '../components/CarBrowseSheet';
import { CockpitSection } from '../components/CockpitSection';
import {
  COLOR_CARD,
  COLOR_ELEVATED,
  COLOR_GREEN,
  COLOR_GREEN_DIM,
  COLOR_HAIRLINE,
  COLOR_HEAL_BLUE,
  COLOR_HEAL_BLUE_DIM,
  COLOR_MUTED,
  COLOR_OBSIDIAN,
  COLOR_ORANGE,
  COLOR_ORANGE_DIM,
  COLOR_SURFACE,
  COLOR_TEXT_PRIMARY,
  COLOR_TEXT_SECONDARY,
  formatDriveMinutes,
  formatPriceDelta
} from '../components/Theme';
import { VoiceCopilotBar } from '../components/VoiceCopilotBar';
import { AgentMemoryService } from '../services/AgentMemoryService';
import { CalendarService } from '../services/CalendarService';
import { ContextResult } from '../services/ContextResult';
import { ContinuationService } from '../services/ContinuationService';
import { DemoDataService } from '../services/DemoDataService';
import { HealAlertService } from '../services/HealAlertService';
import { LocalNeedsService, NEEDS_SOURCE_LLM } from '../services/LocalNeedsService';
import { MediaVisionService } from '../services/MediaVisionService';
import { ShareService } from '../services/ShareService';
import { STEP_DONE, TripPlanner, TripPlanResult } from '../services/TripPlanner';
import { TripWatchConfig, TripWatchService, WatchCheckReport } from '../services/TripWatchService';
import { VoiceCoPilotService } from '../services/VoiceCoPilotService';
import { LiveViewService } from '../widgets/LiveViewService';
import { TripSessionStore } from '../widgets/WidgetController';
import { KEY_WIDGET_SCREEN, KEY_WIDGET_SEQ, KEY_WIDGET_SESSION } from '../widgets/WidgetLaunch';
import { WidgetUpdater } from '../widgets/WidgetUpdater';

const STEP_LABELS: string[] = [
  'Reading calendar, location, shares and photo OCR on-device',
  'On-device AI extracts scrubbed trip needs',
  'Staging best SIXT vehicle & live route context'
];
const MAX_PHOTOS: number = 5;

function screenNameForTrip(trip: TripState): string {
  if (trip.status === 'confirmed') {
    return 'cockpit';
  }
  if (trip.status === 'staged') {
    return 'copilot';
  }
  return 'vault';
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
  // Seamless Widget / Live View / Distributed Continuation hydration trigger
  @StorageProp(KEY_WIDGET_SEQ) @Watch('onWidgetLaunch') widgetLaunchSeq: number = 0;

  // Planning & live trip state
  @State running: boolean = false;
  @State actionBusy: boolean = false;
  @State step: number = -1;
  @State planResult: TripPlanResult | null = null;
  @State activeTrip: TripState | null = null;
  @State carImageFailed: boolean = false;

  // On-device signals & voice settings
  @State photosRead: number = 0;
  @State photoStatus: string = '';
  @State memoryCount: number = 0;
  @State memorySimulated: boolean = false;
  @State llmAvailable: boolean = false;
  @State asrSupported: boolean = false;
  @State ttsSupported: boolean = false;
  @State autoSpeak: boolean = true;

  // Confirmed cockpit live state
  @State watchdogActive: boolean = false;
  @State watchdogNote: string = '';
  @State knockNativeActive: boolean = false;
  @State cancelArmed: boolean = false;
  @State cancelFee: string = '';

  // Collapsible header drawers & feedback banners
  @State showBrowse: boolean = false;
  @State showDemo: boolean = false;
  @State showSettings: boolean = false;
  @State statusBanner: string = '';
  @State statusAccent: string = COLOR_ORANGE;
  @State errorBanner: string = '';
  @State demoStatus: string = '';

  // Backend configuration
  @State backendUrl: string = '';
  @State fastMock: boolean = true;

  private lastCarImageUrl: string = '';
  private lastHydratedSeq: number = -1;

  aboutToAppear(): void {
    const config: BackendConfig = BackendConfig.load(this.ctx());
    this.backendUrl = config.baseUrl;
    this.fastMock = config.fastMock;
    this.llmAvailable = LocalNeedsService.llmSupported();
    this.asrSupported = VoiceCoPilotService.isAsrSupported();
    this.ttsSupported = VoiceCoPilotService.isTtsSupported();
    this.photosRead = MediaVisionService.picked().length;
    this.refreshMemoryState();
    this.watchdogActive = TripWatchService.isWatching();

    const initialSession: string = AppStorage.get<string>(KEY_WIDGET_SESSION) ?? '';
    if (initialSession.length > 0 || this.widgetLaunchSeq > 0) {
      this.lastHydratedSeq = this.widgetLaunchSeq;
      this.hydrateFromLaunch(initialSession);
    }
  }

  aboutToDisappear(): void {
    VoiceCoPilotService.stopListening();
    VoiceCoPilotService.stopSpeaking();
  }

  private ctx(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private createApi(): TripApi | null {
    const config: BackendConfig = BackendConfig.load(this.ctx());
    this.backendUrl = config.baseUrl;
    this.fastMock = config.fastMock;
    if (config.useMock || config.baseUrl.length === 0) {
      return null;
    }
    return new TripApi(config.baseUrl);
  }

  private refreshMemoryState(): void {
    this.memoryCount = AgentMemoryService.memories().length;
    this.memorySimulated = AgentMemoryService.hasSimulatedMemories();
  }

  private setStatus(message: string, accent: string = COLOR_ORANGE): void {
    this.statusBanner = message;
    this.statusAccent = accent;
  }

  private onWidgetLaunch(): void {
    if (this.widgetLaunchSeq <= 0 || this.widgetLaunchSeq === this.lastHydratedSeq) {
      return;
    }
    this.lastHydratedSeq = this.widgetLaunchSeq;
    const session: string = AppStorage.get<string>(KEY_WIDGET_SESSION) ?? '';
    this.hydrateFromLaunch(session);
  }

  private async hydrateFromLaunch(explicitSessionId: string): Promise<void> {
    const config: BackendConfig = BackendConfig.load(this.ctx());
    let sessionId: string = explicitSessionId.trim();
    if (sessionId.length === 0) {
      sessionId = TripSessionStore.getSessionId(this.ctx(), config);
    }
    if (sessionId.length === 0 || sessionId === 'mock-session') {
      return;
    }
    const api: TripApi | null = this.createApi();
    if (api === null) {
      return;
    }
    this.actionBusy = true;
    this.errorBanner = '';
    try {
      const trip: TripState = await api.getTrip(sessionId);
      await this.applyTrip(trip, false, false);
      const screen: string = AppStorage.get<string>(KEY_WIDGET_SCREEN) ?? '';
      const suffix: string = screen.length > 0 ? ` (${screen})` : '';
      this.setStatus(`Loaded from widget / handoff${suffix}`, COLOR_GREEN);
      if (trip.status === 'confirmed') {
        await this.activateConfirmedServices(trip);
      }
    } catch (err) {
      this.errorBanner = `Could not restore trip ${sessionId}: ${(err as Error).message}`;
    } finally {
      this.actionBusy = false;
    }
  }

  private async applyTrip(trip: TripState, pushWidgets: boolean, speakReply: boolean): Promise<void> {
    if (trip.vehicle.image_url !== this.lastCarImageUrl) {
      this.carImageFailed = false;
      this.lastCarImageUrl = trip.vehicle.image_url;
    }
    this.activeTrip = trip;
    this.errorBanner = '';
    if (trip.status === 'cancelled') {
      this.cancelArmed = false;
      this.cancelFee = '';
      ContinuationService.clearActiveTrip();
    } else {
      ContinuationService.setActiveTrip(trip.session_id, screenNameForTrip(trip), trip.reservation_id);
    }

    if (pushWidgets) {
      try {
        await WidgetUpdater.pushTripToWidget(this.ctx(), trip);
      } catch (_widgetErr) {
        // Keep main HUD resilient if widgets are not pinned yet.
      }
    }

    if (speakReply && this.autoSpeak && trip.spoken_reply.length > 0) {
      this.speakText(trip.spoken_reply);
    }
  }

  private async speakText(text: string): Promise<void> {
    const clean: string = text.trim();
    if (clean.length === 0) {
      return;
    }
    try {
      await VoiceCoPilotService.speak(clean);
    } catch (_err) {
      // Graceful fallback on emulators without TTS voices.
    }
  }

  private toggleAiMemory(): void {
    if (this.memoryCount > 0) {
      AgentMemoryService.clear();
      this.refreshMemoryState();
      this.setStatus('AI Memory cleared', COLOR_MUTED);
    } else {
      AgentMemoryService.injectDemoMemories();
      this.refreshMemoryState();
      this.setStatus(`Demo ChatGPT travel preferences loaded (${this.memoryCount} items)`, COLOR_ORANGE);
    }
  }

  private async addPhotos(): Promise<void> {
    this.photoStatus = 'Scanning OCR on-device…';
    try {
      const res: ContextResult<PhotoInput[]> = await MediaVisionService.pickAndScanPhotos(MAX_PHOTOS);
      this.photosRead = MediaVisionService.picked().length;
      this.photoStatus = res.value.length > 0
        ? `Read OCR from ${res.value.length} photo(s) · 0 uploaded`
        : 'No photo selected';
    } catch (err) {
      this.photoStatus = `Photo scan unavailable: ${(err as Error).message}`;
    }
  }

  private async planTrip(): Promise<void> {
    if (this.running || this.actionBusy) {
      return;
    }
    this.running = true;
    this.errorBanner = '';
    this.cancelArmed = false;
    this.cancelFee = '';
    this.step = 0;
    try {
      const res: TripPlanResult = await TripPlanner.plan(this.ctx(), (step: number): void => {
        this.step = step;
      });
      this.planResult = res;
      if (res.trip !== null) {
        await this.applyTrip(res.trip as TripState, true, true);
        this.setStatus('Trip staged · 0 photos sent · 0 PII leaked', COLOR_ORANGE);
      } else if (res.error.length > 0) {
        this.errorBanner = res.error;
      }
    } catch (err) {
      this.errorBanner = `Planning failed: ${(err as Error).message}`;
    } finally {
      this.step = STEP_DONE;
      this.running = false;
    }
  }

  private async runCopilot(req: CopilotRequest, label: string): Promise<void> {
    if (this.actionBusy || this.activeTrip === null) {
      return;
    }
    const api: TripApi | null = this.createApi();
    if (api === null) {
      this.errorBanner = 'Backend URL not set. Configure it in Settings.';
      return;
    }
    this.actionBusy = true;
    this.errorBanner = '';
    try {
      const updated: TripState = await api.copilot(req);
      await this.applyTrip(updated, true, true);
      this.setStatus(label, COLOR_ORANGE);
    } catch (err) {
      this.errorBanner = `${label} failed: ${(err as Error).message}`;
    } finally {
      this.actionBusy = false;
    }
  }

  private async swapToDream(): Promise<void> {
    if (this.actionBusy || this.activeTrip === null || this.activeTrip.dream_upgrade === null) {
      return;
    }
    const api: TripApi | null = this.createApi();
    if (api === null) {
      this.errorBanner = 'Backend URL not set. Configure it in Settings.';
      return;
    }
    const trip: TripState = this.activeTrip;
    const dream: VehicleOffer = trip.dream_upgrade as VehicleOffer;
    this.actionBusy = true;
    this.errorBanner = '';
    try {
      const updated: TripState = await api.swap(trip.session_id, dream.offer_id);
      await this.applyTrip(updated, true, true);
      this.setStatus(`Swapped to ${updated.vehicle.title}`, COLOR_ORANGE);
    } catch (err) {
      this.errorBanner = `Upgrade swap failed: ${(err as Error).message}`;
    } finally {
      this.actionBusy = false;
    }
  }

  private toggleAddon(opt: ConfigOption): void {
    if (this.activeTrip === null) {
      return;
    }
    const req: CopilotRequest = emptyCopilotRequest(this.activeTrip.session_id);
    if (opt.selected) {
      req.remove_addon_code = opt.id;
      this.runCopilot(req, `Removed ${opt.label}`);
    } else {
      req.add_addon_code = opt.id;
      this.runCopilot(req, `Added ${opt.label}`);
    }
  }

  private selectProtection(opt: ConfigOption): void {
    if (this.activeTrip === null || opt.selected) {
      return;
    }
    const req: CopilotRequest = emptyCopilotRequest(this.activeTrip.session_id);
    req.protection_id = opt.id;
    this.runCopilot(req, `Protection: ${opt.label}`);
  }

  private selectMileage(opt: ConfigOption): void {
    if (this.activeTrip === null || opt.selected) {
      return;
    }
    const req: CopilotRequest = emptyCopilotRequest(this.activeTrip.session_id);
    req.mileage_plan_number = opt.id;
    this.runCopilot(req, `Mileage: ${opt.label}`);
  }

  private handleCopilotPrompt(message: string): void {
    if (this.activeTrip === null) {
      return;
    }
    const req: CopilotRequest = emptyCopilotRequest(this.activeTrip.session_id);
    req.message = message;
    this.runCopilot(req, `Co-Pilot updated trip`);
  }

  private async confirmBooking(): Promise<void> {
    if (this.actionBusy || this.activeTrip === null) {
      return;
    }
    const api: TripApi | null = this.createApi();
    if (api === null) {
      this.errorBanner = 'Backend URL not set. Configure it in Settings.';
      return;
    }
    const sessionId: string = this.activeTrip.session_id;
    this.actionBusy = true;
    this.errorBanner = '';
    this.cancelArmed = false;
    this.cancelFee = '';
    try {
      const confirmed: TripState = await api.confirm(sessionId);
      const calOk: boolean = confirmed.calendar_writeback.title.length > 0
        ? await CalendarService.writeRentalEvent(confirmed.calendar_writeback, this.ctx())
        : false;
      await this.applyTrip(confirmed, true, true);
      await this.activateConfirmedServices(confirmed);
      const calNote: string = calOk ? 'Calendar event written' : 'Calendar skipped (check permission)';
      this.setStatus(`Confirmed ${confirmed.reservation_id} · ${calNote} · Watchdog active`, COLOR_GREEN);
    } catch (err) {
      this.errorBanner = `Confirm failed: ${(err as Error).message}`;
    } finally {
      this.actionBusy = false;
    }
  }

  private async activateConfirmedServices(trip: TripState): Promise<void> {
    this.knockNativeActive = ShareService.registerKnockShare(
      (copilotReq: CopilotRequest): void => {
        this.runCopilot(copilotReq, 'Knock-to-Share Co-Driver (AD) added');
      },
      (): KnockSharePayload | null => {
        return this.activeTrip !== null ? this.activeTrip.knock_share : null;
      }
    );

    const watchCfg: TripWatchConfig = TripWatchService.configFromTrip(trip);
    await TripWatchService.startWatching(
      watchCfg,
      (healReq: HealRequest, report: WatchCheckReport): void => {
        this.watchdogNote = report.note;
        this.handleWatchdogTrigger(healReq);
      },
      this.ctx()
    );
    this.watchdogActive = TripWatchService.isWatching();
  }

  private async handleWatchdogTrigger(healReq: HealRequest): Promise<void> {
    const healed: TripState | null = await TripWatchService.executeAutoHeal(healReq, this.ctx(), false);
    if (healed !== null) {
      await this.applyTrip(healed, true, false);
      this.setStatus(healed.live_view.alert_banner.length > 0
        ? healed.live_view.alert_banner
        : 'Watchdog auto-healed your booking', COLOR_HEAL_BLUE);
    }
  }

  private async runManualHeal(trigger: string, detail: string): Promise<void> {
    if (this.actionBusy || this.activeTrip === null) {
      return;
    }
    const api: TripApi | null = this.createApi();
    if (api === null) {
      this.errorBanner = 'Backend URL not set. Configure it in Settings.';
      return;
    }
    this.actionBusy = true;
    this.errorBanner = '';
    try {
      const healed: TripState = await api.heal(this.activeTrip.session_id, trigger, detail);
      await HealAlertService.onTripHealed(healed, this.ctx(), false);
      await this.applyTrip(healed, true, false);
      this.setStatus(healed.live_view.alert_banner.length > 0
        ? healed.live_view.alert_banner
        : `Self-healed (${trigger})`, COLOR_HEAL_BLUE);
    } catch (err) {
      this.errorBanner = `Self-heal failed: ${(err as Error).message}`;
    } finally {
      this.actionBusy = false;
    }
  }

  private async checkWatchdogNow(): Promise<void> {
    if (this.actionBusy) {
      return;
    }
    this.actionBusy = true;
    try {
      const report: WatchCheckReport = await TripWatchService.checkNow(this.ctx());
      this.watchdogNote = report.note.length > 0 ? report.note : 'Live weather & calendar check clean.';
      this.setStatus('Watchdog check completed', COLOR_HEAL_BLUE);
    } catch (err) {
      this.watchdogNote = `Watchdog check error: ${(err as Error).message}`;
    } finally {
      this.actionBusy = false;
    }
  }

  private async callStation(): Promise<void> {
    const ok: boolean = await HealAlertService.callSixtStation();
    this.setStatus(ok ? 'Opened HarmonyOS dialer for SIXT support' : 'Voice dialer unavailable on this target',
      COLOR_MUTED);
  }

  private async handleCancelTap(): Promise<void> {
    if (this.actionBusy || this.activeTrip === null) {
      return;
    }
    const api: TripApi | null = this.createApi();
    if (api === null) {
      this.errorBanner = 'Backend URL not set. Configure it in Settings.';
      return;
    }
    const sessionId: string = this.activeTrip.session_id;
    const isFinalConfirm: boolean = this.cancelArmed;
    this.actionBusy = true;
    this.errorBanner = '';
    try {
      const updated: TripState = await api.cancel(sessionId, isFinalConfirm);
      if (!isFinalConfirm) {
        this.cancelArmed = true;
        this.cancelFee = updated.cancel_fee.length > 0 ? updated.cancel_fee : '0.00 EUR';
        this.setStatus(`Cancel fee preview: ${this.cancelFee}. Confirm to release booking.`, COLOR_ORANGE);
      } else {
        this.cancelArmed = false;
        this.cancelFee = '';
        TripWatchService.stopWatching(true, this.ctx());
        this.watchdogActive = false;
        ShareService.unregisterKnockShare();
        this.knockNativeActive = false;
        await LiveViewService.stopLiveView(this.ctx());
        await this.applyTrip(updated, true, false);
        ContinuationService.clearActiveTrip();
        this.setStatus('Test booking cancelled · Watchdog & Live View stopped', COLOR_MUTED);
      }
    } catch (err) {
      this.errorBanner = `Cancel failed: ${(err as Error).message}`;
    } finally {
      this.actionBusy = false;
    }
  }

  private hasCoDriverAddon(trip: TripState): boolean {
    for (const opt of trip.addons) {
      if (opt.id === 'AD' && opt.selected) {
        return true;
      }
    }
    return false;
  }

  private async runDemo(label: string, action: () => Promise<string>): Promise<void> {
    this.demoStatus = `${label}…`;
    try {
      this.demoStatus = await action();
    } catch (err) {
      this.demoStatus = `${label} failed: ${(err as Error).message}`;
    }
  }

  private async saveAndVerifyBackend(): Promise<void> {
    BackendConfig.setBaseUrl(this.ctx(), this.backendUrl);
    const api: TripApi | null = this.createApi();
    if (api === null) {
      this.setStatus('Backend URL cleared (local mock mode)', COLOR_MUTED);
      return;
    }
    try {
      const h: HealthResponse = await api.health();
      this.setStatus(`Backend saved · v${h.version} · MCP ${h.mcp_live ? 'live' : 'off'}`, COLOR_GREEN);
    } catch (err) {
      this.setStatus(`Backend saved (health check failed: ${(err as Error).message})`, COLOR_ORANGE);
    }
  }

  private badgeText(trip: TripState): string {
    if (trip.last_heal_summary.length > 0 || trip.widget_card.badge === 'SELF-HEALED') {
      return 'SELF-HEALED';
    }
    if (trip.status === 'confirmed') {
      return 'CONFIRMED';
    }
    return 'STAGED';
  }

  private badgeColor(trip: TripState): string {
    if (trip.last_heal_summary.length > 0 || trip.widget_card.badge === 'SELF-HEALED') {
      return COLOR_HEAL_BLUE;
    }
    if (trip.status === 'confirmed') {
      return COLOR_GREEN;
    }
    return COLOR_ORANGE;
  }

  private badgeBg(trip: TripState): string {
    if (trip.last_heal_summary.length > 0 || trip.widget_card.badge === 'SELF-HEALED') {
      return COLOR_HEAL_BLUE_DIM;
    }
    if (trip.status === 'confirmed') {
      return COLOR_GREEN_DIM;
    }
    return COLOR_ORANGE_DIM;
  }

  private privacySummaryLine(res: TripPlanResult): string {
    const scanned: number = res.privacy !== null ? res.privacy.raw_items_scanned : 0;
    const leaked: number = res.privacy !== null ? res.privacy.pii_leaked : 0;
    const lines: number = res.sentRequest !== null ? res.sentRequest.ocr_texts.length : 0;
    return `0 photos sent · ${leaked} PII leaked · Scanned ${scanned} item(s) & ${res.photosRead} photo(s) → ${lines} scrubbed lines`;
  }

  build() {
    Scroll() {
      Column({ space: 14 }) {
        this.headerBar()

        if (this.statusBanner.length > 0) {
          this.statusPill()
        }
        if (this.errorBanner.length > 0) {
          this.errorCard()
        }

        // Direct Fleet Browser (toggled via Header "Browse")
        if (this.showBrowse) {
          CarBrowseSheet({
            backendUrl: this.backendUrl,
            fastMock: this.fastMock,
            onClose: (): void => {
              this.showBrowse = false;
            }
          })
        }

        // Collapsible Demo Data & Settings drawers
        if (this.showDemo) {
          this.demoSection()
        }
        if (this.showSettings) {
          this.settingsSection()
        }

        // Sense & On-Device Privacy Strip
        this.senseSection()

        if (this.running || (this.step >= 0 && this.step < STEP_DONE)) {
          this.progressCard()
        }

        if (this.planResult !== null) {
          this.needsPrivacyCard(this.planResult as TripPlanResult)
        }

        // Active Trip: Staged Car + Co-Pilot + Confirm CTA / Confirmed Cockpit
        if (this.activeTrip !== null && (this.activeTrip as TripState).status !== 'cancelled') {
          this.activeTripView(this.activeTrip as TripState)
        }
      }
      .padding({ left: 16, right: 16, top: 20, bottom: 44 })
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor(COLOR_OBSIDIAN)
    .align(Alignment.Top)
  }

  @Builder
  headerAction(label: string, active: boolean, onTap: () => void) {
    Text(label)
      .fontSize(12)
      .fontWeight(active ? FontWeight.Bold : FontWeight.Medium)
      .fontColor(active ? COLOR_ORANGE : COLOR_TEXT_SECONDARY)
      .padding({ left: 10, right: 10, top: 6, bottom: 6 })
      .backgroundColor(active ? COLOR_ORANGE_DIM : COLOR_CARD)
      .borderRadius(14)
      .border({ width: 1, color: active ? COLOR_ORANGE : COLOR_HAIRLINE })
      .onClick(onTap)
  }

  @Builder
  headerBar() {
    Row({ space: 6 }) {
      Text('SIXT')
        .fontSize(26)
        .fontWeight(FontWeight.Bolder)
        .fontColor(COLOR_ORANGE)
      Text('Sixth Sense')
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(COLOR_TEXT_PRIMARY)
        .margin({ left: 4 })
      Blank()
      this.headerAction('Browse', this.showBrowse, (): void => {
        this.showBrowse = !this.showBrowse;
      })
      this.headerAction('Demo', this.showDemo, (): void => {
        this.showDemo = !this.showDemo;
      })
      this.headerAction('Settings', this.showSettings, (): void => {
        this.showSettings = !this.showSettings;
      })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  statusPill() {
    Row({ space: 8 }) {
      Circle({ width: 7, height: 7 })
        .fill(this.statusAccent)
      Text(this.statusBanner)
        .fontSize(12)
        .fontColor(COLOR_TEXT_PRIMARY)
        .layoutWeight(1)
      Text('×')
        .fontSize(15)
        .fontColor(COLOR_MUTED)
        .padding({ left: 6, right: 2 })
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
    .backgroundColor(COLOR_CARD)
    .borderRadius(12)
    .border({ width: 1, color: this.statusAccent })
    .onClick((): void => {
      this.statusBanner = '';
    })
  }

  @Builder
  errorCard() {
    Row({ space: 8 }) {
      Text(this.errorBanner)
        .fontSize(12)
        .fontColor(COLOR_TEXT_PRIMARY)
        .layoutWeight(1)
      Text('×')
        .fontSize(16)
        .fontColor(COLOR_ORANGE)
        .padding({ left: 6 })
    }
    .width('100%')
    .padding(12)
    .backgroundColor(COLOR_ORANGE_DIM)
    .borderRadius(12)
    .border({ width: 1, color: COLOR_ORANGE })
    .onClick((): void => {
      this.errorBanner = '';
    })
  }

  @Builder
  senseSection() {
    Column({ space: 12 }) {
      if (this.activeTrip === null || (this.activeTrip as TripState).status === 'cancelled') {
        Column({ space: 6 }) {
          Text('Where to next?')
            .fontSize(28)
            .fontWeight(FontWeight.Bolder)
            .fontColor(COLOR_TEXT_PRIMARY)
          Text('One tap reads calendar, photo OCR, shared bookings & AI memory locally. Only scrubbed trip needs leave your phone.')
            .fontSize(13)
            .fontColor(COLOR_MUTED)
            .lineHeight(18)
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
      }

      // On-device signals strip: Add photos (OCR), AI Memory toggle, On-Device AI badge
      Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center }) {
        Button(`Add photos (${this.photosRead} OCR)`, { type: ButtonType.Capsule })
          .height(34)
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(COLOR_TEXT_PRIMARY)
          .backgroundColor(COLOR_ELEVATED)
          .border({ width: 1, color: this.photosRead > 0 ? COLOR_ORANGE : COLOR_HAIRLINE })
          .padding({ left: 12, right: 12 })
          .margin({ right: 8, bottom: 8 })
          .enabled(!this.running)
          .onClick((): void => {
            this.addPhotos();
          })

        Button(this.memoryCount > 0
          ? `AI Memory: ${this.memoryCount}${this.memorySimulated ? ' · DEMO' : ''}`
          : 'AI Memory: Off', { type: ButtonType.Capsule })
          .height(34)
          .fontSize(12)
          .fontWeight(this.memoryCount > 0 ? FontWeight.Bold : FontWeight.Medium)
          .fontColor(this.memoryCount > 0 ? COLOR_ORANGE : COLOR_TEXT_SECONDARY)
          .backgroundColor(this.memoryCount > 0 ? COLOR_ORANGE_DIM : COLOR_ELEVATED)
          .border({ width: 1, color: this.memoryCount > 0 ? COLOR_ORANGE : COLOR_HAIRLINE })
          .padding({ left: 12, right: 12 })
          .margin({ right: 8, bottom: 8 })
          .enabled(!this.running)
          .onClick((): void => {
            this.toggleAiMemory();
          })

        Row({ space: 5 }) {
          Circle({ width: 6, height: 6 })
            .fill(this.llmAvailable ? COLOR_GREEN : COLOR_MUTED)
          Text(this.llmAvailable ? 'On-Device AI' : 'Rules Fallback')
            .fontSize(11)
            .fontColor(this.llmAvailable ? COLOR_GREEN : COLOR_MUTED)
        }
        .height(34)
        .padding({ left: 10, right: 10 })
        .backgroundColor(COLOR_SURFACE)
        .borderRadius(17)
        .border({ width: 1, color: COLOR_HAIRLINE })
        .margin({ bottom: 8 })
      }
      .width('100%')

      if (this.photoStatus.length > 0) {
        Text(this.photoStatus)
          .fontSize(12)
          .fontColor(COLOR_MUTED)
          .width('100%')
      }

      // Primary Orange CTA
      Button(this.running
        ? 'Sensing your trip…'
        : (this.activeTrip !== null && (this.activeTrip as TripState).status !== 'cancelled'
          ? 'Re-scan & Plan my trip'
          : 'Plan my trip'),
        { type: ButtonType.Capsule })
        .width('100%')
        .height(this.activeTrip !== null && (this.activeTrip as TripState).status !== 'cancelled' ? 44 : 54)
        .fontSize(this.activeTrip !== null && (this.activeTrip as TripState).status !== 'cancelled' ? 14 : 17)
        .fontWeight(FontWeight.Bold)
        .fontColor(COLOR_TEXT_PRIMARY)
        .backgroundColor(this.activeTrip !== null && (this.activeTrip as TripState).status !== 'cancelled'
          ? COLOR_ELEVATED
          : COLOR_ORANGE)
        .border({
          width: 1,
          color: COLOR_ORANGE
        })
        .enabled(!this.running && !this.actionBusy)
        .onClick((): void => {
          this.planTrip();
        })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(16)
    .backgroundColor(COLOR_CARD)
    .borderRadius(16)
    .border({ width: 1, color: COLOR_HAIRLINE })
  }

  @Builder
  progressCard() {
    Column({ space: 10 }) {
      ForEach(STEP_LABELS, (label: string, index: number) => {
        Row({ space: 10 }) {
          Text(this.step > index ? '✓' : (this.step === index ? '●' : '○'))
            .fontSize(14)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.step >= index ? COLOR_ORANGE : COLOR_MUTED)
            .width(18)
          Text(label)
            .fontSize(13)
            .fontColor(this.step >= index ? COLOR_TEXT_PRIMARY : COLOR_MUTED)
            .layoutWeight(1)
        }
        .width('100%')
      }, (label: string): string => label)
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(14)
    .backgroundColor(COLOR_CARD)
    .borderRadius(14)
    .border({ width: 1, color: COLOR_HAIRLINE })
  }

  @Builder
  needsPrivacyCard(res: TripPlanResult) {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Text('ON-DEVICE PRIVACY FIREWALL')
          .fontSize(11)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_GREEN)
          .letterSpacing(1.1)
        Blank()
        Text(res.needs.source === NEEDS_SOURCE_LLM ? 'On-Device AI' : 'Rule-Based')
          .fontSize(11)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_ORANGE)
      }
      .width('100%')

      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(res.needs.toChips(), (chip: string) => {
          Text(chip)
            .fontSize(12)
            .fontColor(COLOR_TEXT_PRIMARY)
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .margin({ right: 6, bottom: 6 })
            .backgroundColor(COLOR_SURFACE)
            .border({ width: 1, color: COLOR_HAIRLINE })
            .borderRadius(14)
        }, (chip: string): string => chip)
      }
      .width('100%')

      Text(this.privacySummaryLine(res))
        .fontSize(11)
        .fontColor(COLOR_MUTED)

      if (res.simulatedSources.length > 0) {
        Text(`Simulated demo fallback used for: ${res.simulatedSources.join(', ')}`)
          .fontSize(11)
          .fontColor(COLOR_ORANGE)
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(14)
    .backgroundColor(COLOR_CARD)
    .borderRadius(14)
    .border({ width: 1, color: COLOR_HAIRLINE })
  }

  @Builder
  activeTripView(trip: TripState) {
    Column({ space: 14 }) {
      this.carHeroCard(trip)

      if (trip.status === 'staged' && trip.dream_upgrade !== null) {
        this.dreamUpgradeCard(trip, trip.dream_upgrade as VehicleOffer)
      }

      if (trip.status === 'staged') {
        this.configOptionsCard(trip)
      }

      // Multimodal Voice + Text + Quick Chips Co-Pilot
      VoiceCopilotBar({
        busy: this.actionBusy,
        autoSpeak: this.autoSpeak,
        spokenReply: trip.spoken_reply,
        isStaged: trip.status === 'staged',
        asrSupported: this.asrSupported,
        ttsSupported: this.ttsSupported,
        onSendPrompt: (text: string): void => {
          this.handleCopilotPrompt(text);
        },
        onConfirmIntent: (): void => {
          this.confirmBooking();
        },
        onToggleAutoSpeak: (enabled: boolean): void => {
          this.autoSpeak = enabled;
          if (!enabled) {
            VoiceCoPilotService.stopSpeaking();
          }
        },
        onSpeakReply: (): void => {
          this.speakText(trip.spoken_reply);
        }
      })

      // Step-10 Explicit Confirmation CTA when Staged
      if (trip.status === 'staged') {
        Column({ space: 6 }) {
          Button(this.actionBusy ? 'Confirming with SIXT…' : `Confirm & Lock In · ${trip.total_price}`,
            { type: ButtonType.Capsule })
            .width('100%')
            .height(56)
            .fontSize(17)
            .fontWeight(FontWeight.Bolder)
            .fontColor(COLOR_TEXT_PRIMARY)
            .backgroundColor(COLOR_ORANGE)
            .enabled(!this.actionBusy)
            .onClick((): void => {
              this.confirmBooking();
            })
          Text('Step 10 · Books vehicle, writes HarmonyOS Calendar event, updates Widgets & starts Watchdog')
            .fontSize(11)
            .fontColor(COLOR_MUTED)
            .textAlign(TextAlign.Center)
            .width('100%')
        }
        .width('100%')
      }

      // Confirmed In-Car Cockpit
      if (trip.status === 'confirmed') {
        CockpitSection({
          reservationId: trip.reservation_id,
          pickupStation: trip.pickup_station,
          pickupAt: trip.pickup_at,
          returnAt: trip.return_at,
          lastHealSummary: trip.last_heal_summary,
          alertBanner: trip.live_view.alert_banner,
          hasDigitalKey: trip.digital_key !== null,
          keyId: trip.digital_key !== null ? trip.digital_key.key_id : '',
          keyProtocol: trip.digital_key !== null ? trip.digital_key.protocol : '',
          bayHint: trip.digital_key !== null ? trip.digital_key.bay_hint : '',
          initialLocked: trip.digital_key !== null ? trip.digital_key.locked : true,
          initialClimateOn: trip.digital_key !== null ? trip.digital_key.climate_on : false,
          initialCabinTempC: trip.digital_key !== null ? trip.digital_key.cabin_temp_c : 18,
          knockTripTitle: trip.knock_share.trip_title,
          knockCarTitle: trip.knock_share.car_title,
          knockSplitEstimate: trip.knock_share.split_estimate,
          knockNativeActive: this.knockNativeActive,
          coDriverAdded: this.hasCoDriverAddon(trip),
          hasScenicPoi: trip.scenic_poi !== null,
          poiName: trip.scenic_poi !== null ? trip.scenic_poi.name : '',
          poiLocation: trip.scenic_poi !== null ? trip.scenic_poi.location : '',
          poiDetourMinutes: trip.scenic_poi !== null ? trip.scenic_poi.detour_minutes : 0,
          poiPitch: trip.scenic_poi !== null ? trip.scenic_poi.pitch : '',
          watchdogActive: this.watchdogActive,
          watchdogNote: this.watchdogNote,
          busy: this.actionBusy,
          cancelArmed: this.cancelArmed,
          cancelFee: this.cancelFee,
          onShareCoDriver: (): void => {
            const req: CopilotRequest = ShareService.buildCoDriverRequest(trip.session_id);
            this.runCopilot(req, 'Co-Driver (AD) added');
          },
          onSimFlightDelay: (): void => {
            this.runManualHeal('flight_delay', 'LH123 delayed +120m (simulated)');
          },
          onSimWeatherAlert: (): void => {
            const dest: string = trip.world.destination_name.length > 0 ? trip.world.destination_name : 'destination';
            this.runManualHeal('weather_alert', `Heavy snowfall (-7.5°C, 55 km/h) at ${dest} (simulated)`);
          },
          onCheckWatchdog: (): void => {
            this.checkWatchdogNow();
          },
          onCallStation: (): void => {
            this.callStation();
          },
          onCancelTap: (): void => {
            this.handleCancelTap();
          },
          onCancelDisarm: (): void => {
            this.cancelArmed = false;
            this.cancelFee = '';
          }
        })
      }
    }
    .width('100%')
  }

  @Builder
  worldBadge(text: string, accent: string) {
    Text(text)
      .fontSize(11)
      .fontWeight(FontWeight.Medium)
      .fontColor(accent)
      .padding({ left: 9, right: 9, top: 4, bottom: 4 })
      .backgroundColor(COLOR_SURFACE)
      .borderRadius(10)
      .border({ width: 1, color: COLOR_HAIRLINE })
      .margin({ right: 6, bottom: 6 })
  }

  @Builder
  carHeroCard(trip: TripState) {
    Column({ space: 12 }) {
      // Status badge + MOCK DATA disclosure
      Row({ space: 8 }) {
        Text(this.badgeText(trip))
          .fontSize(11)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.badgeColor(trip))
          .padding({ left: 9, right: 9, top: 4, bottom: 4 })
          .backgroundColor(this.badgeBg(trip))
          .borderRadius(6)

        if (trip.mode === 'fast_mock') {
          Text('MOCK DATA')
            .fontSize(10)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_OBSIDIAN)
            .backgroundColor(COLOR_ORANGE)
            .padding({ left: 7, right: 7, top: 3, bottom: 3 })
            .borderRadius(4)
        }

        Blank()

        if (trip.vehicle.is_electric) {
          Text('ELECTRIC')
            .fontSize(10)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_GREEN)
            .padding({ left: 7, right: 7, top: 3, bottom: 3 })
            .backgroundColor(COLOR_GREEN_DIM)
            .borderRadius(4)
        }
      }
      .width('100%')

      // Self-heal highlight banner when healed
      if (trip.last_heal_summary.length > 0) {
        Column({ space: 3 }) {
          Text(trip.live_view.alert_banner.length > 0 ? trip.live_view.alert_banner : 'SELF-HEALED BOOKING')
            .fontSize(12)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_TEXT_PRIMARY)
          Text(trip.last_heal_summary)
            .fontSize(12)
            .fontColor(COLOR_TEXT_SECONDARY)
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
        .padding(10)
        .backgroundColor(COLOR_HEAL_BLUE_DIM)
        .borderRadius(10)
        .border({ width: 1, color: COLOR_HEAL_BLUE })
      }

      // Vehicle Image with CRITICAL 404 fallback to $r('app.media.sixt_car')
      Stack({ alignContent: Alignment.Center }) {
        if (!this.carImageFailed && trip.vehicle.image_url.length > 0) {
          Image(trip.vehicle.image_url)
            .alt($r('app.media.sixt_car'))
            .width('100%')
            .height(160)
            .objectFit(ImageFit.Contain)
            .onError((): void => {
              this.carImageFailed = true;
            })
        } else {
          Image($r('app.media.sixt_car'))
            .width('100%')
            .height(136)
            .objectFit(ImageFit.Contain)
        }
      }
      .width('100%')
      .height(164)
      .backgroundColor(COLOR_SURFACE)
      .borderRadius(12)

      // Vehicle title + bold tabular price
      Row({ space: 12 }) {
        Column({ space: 3 }) {
          Text(trip.vehicle.title)
            .fontSize(22)
            .fontWeight(FontWeight.Bolder)
            .fontColor(COLOR_TEXT_PRIMARY)
          Text(`${trip.vehicle.subtitle} · ${trip.vehicle.passengers} seats · ${trip.vehicle.bags} bags`)
            .fontSize(12)
            .fontColor(COLOR_MUTED)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Column({ space: 2 }) {
          Text(trip.total_price)
            .fontSize(23)
            .fontWeight(FontWeight.Bolder)
            .fontColor(COLOR_ORANGE)
            .fontFeature('"tnum" 1')
          Text('Total est.')
            .fontSize(10)
            .fontColor(COLOR_MUTED)
        }
        .alignItems(HorizontalAlign.End)
      }
      .width('100%')

      // Pickup / return summary
      Column({ space: 3 }) {
        Text(trip.pickup_station.length > 0 ? trip.pickup_station : trip.world.origin_name)
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(COLOR_TEXT_PRIMARY)
        Text(`${trip.pickup_at}  →  ${trip.return_at}`)
          .fontSize(12)
          .fontColor(COLOR_TEXT_SECONDARY)
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')
      .padding({ left: 12, right: 12, top: 8, bottom: 8 })
      .backgroundColor(COLOR_SURFACE)
      .borderRadius(10)

      // Live World badges (weather, route km/time, cross-border)
      Flex({ wrap: FlexWrap.Wrap }) {
        if (trip.world.weather_label.length > 0) {
          this.worldBadge(trip.world.weather_label, trip.world.is_winter ? COLOR_HEAL_BLUE : COLOR_TEXT_SECONDARY)
        }
        if (trip.world.one_way_km > 0) {
          this.worldBadge(
            `${Math.round(trip.world.one_way_km)} km · ${formatDriveMinutes(trip.world.drive_minutes)}`,
            COLOR_TEXT_SECONDARY
          )
        }
        if (trip.world.destination_name.length > 0) {
          this.worldBadge(`→ ${trip.world.destination_name}`, COLOR_TEXT_SECONDARY)
        }
        if (trip.world.cross_border) {
          this.worldBadge(
            trip.world.cross_border_country.length > 0
              ? `Cross-border: ${trip.world.cross_border_country}`
              : 'Cross-border',
            COLOR_ORANGE
          )
        }
      }
      .width('100%')

      // Compact provenance (why_car, why_protection, why_mileage)
      if (trip.why_car.length > 0 || trip.why_protection.length > 0 || trip.why_mileage.length > 0) {
        Column({ space: 5 }) {
          if (trip.why_car.length > 0) {
            Text(`Vehicle: ${trip.why_car}`)
              .fontSize(12)
              .fontColor(COLOR_TEXT_SECONDARY)
              .lineHeight(17)
          }
          if (trip.why_protection.length > 0) {
            Text(`Protection: ${trip.why_protection}`)
              .fontSize(12)
              .fontColor(COLOR_MUTED)
              .lineHeight(17)
          }
          if (trip.why_mileage.length > 0) {
            Text(`Mileage: ${trip.why_mileage}`)
              .fontSize(12)
              .fontColor(COLOR_MUTED)
              .lineHeight(17)
          }
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
        .padding({ top: 8 })
        .border({ width: { top: 1 }, color: COLOR_HAIRLINE })
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(16)
    .backgroundColor(COLOR_CARD)
    .borderRadius(16)
    .border({ width: 1, color: trip.last_heal_summary.length > 0 ? COLOR_HEAL_BLUE : COLOR_HAIRLINE })
  }

  @Builder
  dreamUpgradeCard(trip: TripState, dream: VehicleOffer) {
    Row({ space: 12 }) {
      Column({ space: 4 }) {
        Text('DREAM UPGRADE · 1-TAP SWAP')
          .fontSize(10)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_ORANGE)
          .letterSpacing(1.1)
        Text(dream.title)
          .fontSize(16)
          .fontWeight(FontWeight.Bolder)
          .fontColor(COLOR_TEXT_PRIMARY)
        Text(`${dream.subtitle} · ${formatPriceDelta(dream.base_price, trip.vehicle.base_price, dream.currency)}`)
          .fontSize(12)
          .fontColor(COLOR_TEXT_SECONDARY)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Button(this.actionBusy ? '…' : 'Swap now', { type: ButtonType.Capsule })
        .height(38)
        .fontSize(13)
        .fontWeight(FontWeight.Bold)
        .fontColor(COLOR_OBSIDIAN)
        .backgroundColor(COLOR_ORANGE)
        .padding({ left: 14, right: 14 })
        .enabled(!this.actionBusy)
        .onClick((): void => {
          this.swapToDream();
        })
    }
    .width('100%')
    .padding(14)
    .backgroundColor(COLOR_ORANGE_DIM)
    .borderRadius(14)
    .border({ width: 1, color: COLOR_ORANGE })
  }

  @Builder
  optionPill(opt: ConfigOption, onTap: () => void) {
    Column({ space: 2 }) {
      Text(opt.label)
        .fontSize(12)
        .fontWeight(opt.selected ? FontWeight.Bold : FontWeight.Medium)
        .fontColor(opt.selected ? COLOR_OBSIDIAN : COLOR_TEXT_PRIMARY)
      if (opt.price_label.length > 0) {
        Text(opt.price_label)
          .fontSize(10)
          .fontColor(opt.selected ? COLOR_OBSIDIAN : COLOR_MUTED)
      }
    }
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 11, right: 11, top: 7, bottom: 7 })
    .margin({ right: 8, bottom: 8 })
    .backgroundColor(opt.selected ? COLOR_ORANGE : COLOR_SURFACE)
    .borderRadius(12)
    .border({ width: 1, color: opt.selected ? COLOR_ORANGE : COLOR_HAIRLINE })
    .opacity(this.actionBusy ? 0.6 : 1.0)
    .onClick((): void => {
      if (!this.actionBusy) {
        onTap();
      }
    })
  }

  @Builder
  configOptionsCard(trip: TripState) {
    Column({ space: 12 }) {
      Text('TAILOR YOUR BOOKING')
        .fontSize(11)
        .fontWeight(FontWeight.Bold)
        .fontColor(COLOR_ORANGE)
        .letterSpacing(1.2)

      if (trip.addons.length > 0) {
        Column({ space: 6 }) {
          Text('Add-ons (tap to toggle)')
            .fontSize(12)
            .fontColor(COLOR_MUTED)
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(trip.addons, (opt: ConfigOption) => {
              this.optionPill(opt, (): void => {
                this.toggleAddon(opt);
              })
            }, (opt: ConfigOption): string => `addon_${opt.id}_${opt.selected}`)
          }
          .width('100%')
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
      }

      if (trip.protections.length > 0) {
        Column({ space: 6 }) {
          Text('Protection package')
            .fontSize(12)
            .fontColor(COLOR_MUTED)
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(trip.protections, (opt: ConfigOption) => {
              this.optionPill(opt, (): void => {
                this.selectProtection(opt);
              })
            }, (opt: ConfigOption): string => `prot_${opt.id}_${opt.selected}`)
          }
          .width('100%')
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
      }

      if (trip.mileage_plans.length > 0) {
        Column({ space: 6 }) {
          Text('Mileage plan')
            .fontSize(12)
            .fontColor(COLOR_MUTED)
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(trip.mileage_plans, (opt: ConfigOption) => {
              this.optionPill(opt, (): void => {
                this.selectMileage(opt);
              })
            }, (opt: ConfigOption): string => `mile_${opt.id}_${opt.selected}`)
          }
          .width('100%')
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(16)
    .backgroundColor(COLOR_CARD)
    .borderRadius(16)
    .border({ width: 1, color: COLOR_HAIRLINE })
  }

  @Builder
  demoButton(label: string, action: () => Promise<string>) {
    Button(label, { type: ButtonType.Capsule })
      .width('100%')
      .height(38)
      .fontSize(13)
      .fontColor(COLOR_TEXT_PRIMARY)
      .backgroundColor(COLOR_SURFACE)
      .border({ width: 1, color: COLOR_HAIRLINE })
      .onClick((): void => {
        this.runDemo(label, action);
      })
  }

  @Builder
  demoSection() {
    Column({ space: 10 }) {
      Row() {
        Text('DEMO DATA FIXTURES')
          .fontSize(11)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_ORANGE)
          .letterSpacing(1.2)
        Blank()
        Text('Hide')
          .fontSize(12)
          .fontColor(COLOR_MUTED)
          .onClick((): void => {
            this.showDemo = false;
          })
      }
      .width('100%')

      Text('Fictional data marked DEMO, written to real HarmonyOS Calendar & Gallery so the real on-device pipeline reads it.')
        .fontSize(12)
        .fontColor(COLOR_MUTED)

      this.demoButton('Add demo trip to calendar', async (): Promise<string> => {
        const n: number = await DemoDataService.addCalendarEvents(this.ctx());
        return `Added ${n} demo event(s) to your calendar`;
      })
      this.demoButton('Save demo photos to gallery', async (): Promise<string> => {
        const n: number = await DemoDataService.savePhotosToGallery(this.ctx());
        return `Saved ${n} demo photo(s). Tap "Add photos" to scan OCR.`;
      })
      this.demoButton('Add demo shared booking', async (): Promise<string> => {
        DemoDataService.addSharedBooking();
        return 'Demo booking added as if shared from mail';
      })
      this.demoButton(this.memoryCount > 0 ? 'Clear demo AI memories' : 'Inject demo AI agent memories',
        async (): Promise<string> => {
          this.toggleAiMemory();
          return this.memoryCount > 0
            ? `Loaded ${this.memoryCount} demo AI travel preference(s)`
            : 'Cleared AI agent memories';
        })
      this.demoButton('Remove demo calendar events', async (): Promise<string> => {
        const n: number = await DemoDataService.removeCalendarEvents(this.ctx());
        return `Removed ${n} demo event(s)`;
      })

      if (this.demoStatus.length > 0) {
        Text(this.demoStatus)
          .fontSize(12)
          .fontColor(COLOR_ORANGE)
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(16)
    .backgroundColor(COLOR_CARD)
    .borderRadius(16)
    .border({ width: 1, color: COLOR_HAIRLINE })
  }

  @Builder
  settingsSection() {
    Column({ space: 10 }) {
      Row() {
        Text('SETTINGS & DEVELOPER PANELS')
          .fontSize(11)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_ORANGE)
          .letterSpacing(1.2)
        Blank()
        Text('Hide')
          .fontSize(12)
          .fontColor(COLOR_MUTED)
          .onClick((): void => {
            this.showSettings = false;
          })
      }
      .width('100%')

      Text('Backend URL')
        .fontSize(12)
        .fontColor(COLOR_MUTED)

      Row({ space: 8 }) {
        TextInput({ text: this.backendUrl, placeholder: 'https://<tunnel-host>' })
          .layoutWeight(1)
          .height(40)
          .fontSize(12)
          .fontColor(COLOR_TEXT_PRIMARY)
          .placeholderColor(COLOR_MUTED)
          .backgroundColor(COLOR_OBSIDIAN)
          .border({ width: 1, color: COLOR_HAIRLINE })
          .borderRadius(10)
          .onChange((value: string): void => {
            this.backendUrl = value;
          })
        Button('Save', { type: ButtonType.Capsule })
          .height(40)
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_TEXT_PRIMARY)
          .backgroundColor(COLOR_ORANGE)
          .padding({ left: 14, right: 14 })
          .onClick((): void => {
            this.saveAndVerifyBackend();
          })
      }
      .width('100%')

      Row() {
        Text('Backend fast mock (instant fake cars)')
          .fontSize(13)
          .fontColor(COLOR_TEXT_PRIMARY)
          .layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.fastMock })
          .selectedColor(COLOR_ORANGE)
          .onChange((isOn: boolean): void => {
            this.fastMock = isOn;
            BackendConfig.setFastMock(this.ctx(), isOn);
          })
      }
      .width('100%')

      Row({ space: 16 }) {
        Text('Developer tools')
          .fontSize(13)
          .fontColor(COLOR_TEXT_SECONDARY)
          .decoration({ type: TextDecorationType.Underline })
          .onClick((): void => {
            this.getUIContext().getRouter().pushUrl({ url: 'pages/DevServicesPage' });
          })
        Text('Widgets & Live View panel')
          .fontSize(13)
          .fontColor(COLOR_TEXT_SECONDARY)
          .decoration({ type: TextDecorationType.Underline })
          .onClick((): void => {
            this.getUIContext().getRouter().pushUrl({ url: 'pages/Index' });
          })
      }
      .width('100%')
      .padding({ top: 4 })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(16)
    .backgroundColor(COLOR_CARD)
    .borderRadius(16)
    .border({ width: 1, color: COLOR_HAIRLINE })
  }
}
