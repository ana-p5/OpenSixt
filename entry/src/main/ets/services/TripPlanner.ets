import { common, Permissions } from '@kit.AbilityKit';
import { BackendConfig } from '../common/BackendConfig';
import { TripApi } from '../common/TripApi';
import { CalendarEventInput, PrivacySummary, SenseRequest, TripState } from '../common/Types';
import { WidgetUpdater } from '../widgets/WidgetUpdater';
import { AgentMemoryService } from './AgentMemoryService';
import { TripNeeds, LocalNeedsService } from './LocalNeedsService';
import { LibraryScanReport, MediaVisionService } from './MediaVisionService';
import { p2Error, p2Info, p2Warn } from './P2Log';
import { PermissionService } from './PermissionService';
import { FirewallResult, PrivacyFirewall, PrivacyFirewallOptions } from './PrivacyFirewall';
import { TripProfile, TripProfileService } from './TripProfiles';

const TAG: string = 'Planner';
const PHOTO_LIBRARY_PERMISSION: Permissions[] = ['ohos.permission.READ_IMAGEVIDEO'];

export const STEP_COLLECT: number = 0; // calendar, location, shared items, photo text
export const STEP_ANALYZE: number = 1; // on-device needs extraction
export const STEP_SEND: number = 2; // needs-only request to the backend
export const STEP_DONE: number = 3;

export type PlanProgress = (step: number) => void;

export class TripPlanResult {
  needs: TripNeeds = new TripNeeds();
  sentRequest: SenseRequest | null = null; // Exactly what left the device
  privacy: PrivacySummary | null = null; // On-device scan stats
  photosRead: number = 0;
  simulatedSources: string[] = []; // Inputs that came from demo fallbacks
  trip: TripState | null = null;
  error: string = '';
}

// One-tap flow: collect on-device context -> extract needs locally ->
// send ONLY the needs (as ocr_texts lines) to POST /v1/sense -> suggested car.
export class TripPlanner {
  // Photo text for this plan: with full library access, search the last 14 days of photos on this
  // phone. If access is unavailable or finds 0 trip photos while a mock profile is loaded, fall
  // back to real on-device CoreVisionKit OCR over that profile's bundled screenshots + decoys.
  private static async collectPhotos(ctx: common.UIAbilityContext): Promise<void> {
    const activeId: string = TripProfileService.activeId(ctx);
    const activeTag: string = activeId.toUpperCase();
    const activeProfile: TripProfile | null = activeId.length > 0 ? TripProfileService.byId(activeId) : null;

    const granted: boolean = await PermissionService.ensurePermissions(PHOTO_LIBRARY_PERMISSION, ctx);
    if (granted) {
      const report: LibraryScanReport = await MediaVisionService.scanRecentLibrary(ctx, activeTag);
      if (!report.failed && report.kept > 0) {
        return;
      }
      if (activeProfile !== null) {
        p2Info(TAG, `library scan kept ${report.kept} photo(s) (failed=${report.failed}); ` +
          `running on-device CoreVisionKit OCR on "${activeProfile.id}" profile bundle`);
        await MediaVisionService.scanProfileBundle(ctx, activeProfile);
      }
      return;
    }

    if (activeProfile !== null) {
      p2Info(TAG, `no full photo access; running on-device CoreVisionKit OCR on "${activeProfile.id}" profile bundle`);
      await MediaVisionService.scanProfileBundle(ctx, activeProfile);
      return;
    }
    p2Info(TAG, `no full photo access; using ${MediaVisionService.picked().length} photo(s) added by the user`);
    MediaVisionService.clearLibraryTexts();
  }

  private static running: boolean = false;

  static isRunning(): boolean {
    return TripPlanner.running;
  }

  // The in-app button and the One Tap widget (WidgetPlanRunner) both call this, so they run the
  // exact same steps. interactive=false is the widget case: the app is in the background and
  // cannot show permission dialogs, so only access the user already granted is used (as if
  // they had declined the dialog in the app). One plan at a time: they share photo-text state.
  static async plan(ctx: common.UIAbilityContext, onProgress: PlanProgress,
    interactive: boolean = true): Promise<TripPlanResult> {
    if (TripPlanner.running) {
      const busy: TripPlanResult = new TripPlanResult();
      busy.error = 'Already finding your car. Try again in a moment.';
      p2Warn(TAG, 'plan requested while another plan is running; ignored');
      return busy;
    }
    TripPlanner.running = true;
    PermissionService.setPromptsAllowed(interactive);
    try {
      return await TripPlanner.run(ctx, onProgress);
    } finally {
      PermissionService.setPromptsAllowed(true);
      TripPlanner.running = false;
    }
  }

  private static async run(ctx: common.UIAbilityContext, onProgress: PlanProgress): Promise<TripPlanResult> {
    const result: TripPlanResult = new TripPlanResult();
    PermissionService.setContext(ctx);

    onProgress(STEP_COLLECT);
    await TripPlanner.collectPhotos(ctx);
    if (AgentMemoryService.memories().length === 0) {
      const activeId: string = TripProfileService.activeId(ctx);
      const activeProfile: TripProfile | null = activeId.length > 0 ? TripProfileService.byId(activeId) : null;
      if (activeProfile !== null && activeProfile.memories.length > 0) {
        AgentMemoryService.injectDemoMemories(activeProfile.memories);
        p2Info(TAG, `restored ${activeProfile.memories.length} demo memory item(s) for profile "${activeProfile.id}"`);
      }
    }
    const fwOpts: PrivacyFirewallOptions = new PrivacyFirewallOptions();
    const collected: FirewallResult = await PrivacyFirewall.buildSenseWithReport(fwOpts, ctx);
    result.privacy = collected.privacy;
    result.simulatedSources = collected.simulatedSources;
    result.photosRead = MediaVisionService.picked().length + MediaVisionService.libraryTextCount();

    onProgress(STEP_ANALYZE);
    result.needs = await LocalNeedsService.extract(collected.request);
    LocalNeedsService.saveCachedNeeds(ctx, result.needs, collected.request.agent_memories);

    onProgress(STEP_SEND);
    const config: BackendConfig = BackendConfig.load(ctx);
    const calWindow: CalendarEventInput | null = result.needs.toCalendarWindow();
    const calendarEvents: CalendarEventInput[] = calWindow !== null ? [calWindow] : [];
    const request: SenseRequest = {
      device_id: collected.request.device_id,
      calendar_events: calendarEvents,
      ocr_texts: result.needs.toLines(),
      photos: [],
      location: null,
      shared_items: [],
      agent_memories: collected.request.agent_memories.slice(),
      voice_prompt: '',
      demo_preset: '',
      fast_mock: config.fastMock
    };
    result.sentRequest = request;
    p2Info(TAG, `needs-only request: ${request.ocr_texts.length} lines, ` +
      `calWindow=${calendarEvents.length}, memories=${request.agent_memories.length}, fast_mock=${request.fast_mock}`);

    if (config.useMock || config.baseUrl.length === 0) {
      result.error = 'Backend URL not set. Add it under Settings.';
      onProgress(STEP_DONE);
      return result;
    }
    try {
      result.trip = await new TripApi(config.baseUrl).sense(request);
      p2Info(TAG, `backend suggested "${result.trip.vehicle.title}" (${result.trip.mode})`);
      try {
        await WidgetUpdater.pushTripToWidget(ctx, result.trip);
      } catch (widgetErr) {
        const we: Error = widgetErr as Error;
        p2Warn(TAG, `WidgetUpdater.pushTripToWidget failed (non-fatal): ${we.message}`);
      }
    } catch (err) {
      const e: Error = err as Error;
      result.error = `Backend error: ${e.message}`;
      p2Error(TAG, result.error);
    }
    onProgress(STEP_DONE);
    return result;
  }
}
