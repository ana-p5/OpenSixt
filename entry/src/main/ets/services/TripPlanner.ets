import { common } from '@kit.AbilityKit';
import { BackendConfig } from '../common/BackendConfig';
import { TripApi } from '../common/TripApi';
import { CalendarEventInput, PrivacySummary, SenseRequest, TripState } from '../common/Types';
import { WidgetUpdater } from '../widgets/WidgetUpdater';
import { TripNeeds, LocalNeedsService } from './LocalNeedsService';
import { MediaVisionService } from './MediaVisionService';
import { p2Error, p2Info, p2Warn } from './P2Log';
import { PermissionService } from './PermissionService';
import { FirewallResult, PrivacyFirewall, PrivacyFirewallOptions } from './PrivacyFirewall';

const TAG: string = 'Planner';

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
  static async plan(ctx: common.UIAbilityContext, onProgress: PlanProgress): Promise<TripPlanResult> {
    const result: TripPlanResult = new TripPlanResult();
    PermissionService.setContext(ctx);

    onProgress(STEP_COLLECT);
    const fwOpts: PrivacyFirewallOptions = new PrivacyFirewallOptions();
    const collected: FirewallResult = await PrivacyFirewall.buildSenseWithReport(fwOpts, ctx);
    result.privacy = collected.privacy;
    result.simulatedSources = collected.simulatedSources;
    result.photosRead = MediaVisionService.picked().length;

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
