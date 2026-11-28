import { common } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import {
  CalendarEventInput,
  CopilotRequest,
  DeviceLocationInput,
  HealRequest,
  PhotoInput,
  SenseRequest
} from '../common/Types';
import { CalendarService } from './CalendarService';
import { ContextResult } from './ContextResult';
import { LocationService } from './LocationService';
import { p2Info } from './P2Log';
import { PhotoOcrService } from './PhotoOcrService';
import { ShareReceiverService } from './ShareReceiverService';

const TAG: string = 'Sense';
const CALENDAR_DAYS_AHEAD: number = 14;

export class SenseOptions {
  voicePrompt: string = ''; // From Person 4's speech input, or ''
  demoPreset: string = ''; // '' | 'alpine_ski' | 'lake_como' | 'ikea_move'
  fastMock: boolean = false; // true = backend answers with its 50 ms mock
}

export class SenseBuild {
  request: SenseRequest;
  simulatedSources: string[]; // e.g. ['calendar', 'location'], for labeling in the UI

  constructor(request: SenseRequest, simulatedSources: string[]) {
    this.request = request;
    this.simulatedSources = simulatedSources;
  }
}

// F8: gathers every on-device source into the contract's SenseRequest, and
// builds the follow-up requests Person 2 owns (geofence heal, knock co-driver).
// Sending them is ApiClient's job (common/ApiClient.ets, not written yet).
export class SenseService {
  static async buildSenseRequest(ctx: common.Context, opts: SenseOptions): Promise<SenseBuild> {
    // Start both device reads before awaiting, so they run in parallel.
    const calendarPromise: Promise<ContextResult<CalendarEventInput[]>> =
      CalendarService.readUpcoming(ctx, CALENDAR_DAYS_AHEAD);
    const locationPromise: Promise<ContextResult<DeviceLocationInput | null>> = LocationService.getCurrent();
    const calendar: ContextResult<CalendarEventInput[]> = await calendarPromise;
    const location: ContextResult<DeviceLocationInput | null> = await locationPromise;

    const photos: PhotoInput[] = PhotoOcrService.picked();
    const ocrTexts: string[] = [];
    for (const photo of photos) {
      if (photo.ocr_text.length > 0) {
        ocrTexts.push(photo.ocr_text);
      }
    }

    const simulatedSources: string[] = [];
    if (calendar.simulated) {
      simulatedSources.push('calendar');
    }
    if (location.simulated) {
      simulatedSources.push('location');
    }
    if (ShareReceiverService.pendingIsSimulated()) {
      simulatedSources.push('shared_items');
    }

    const request: SenseRequest = {
      device_id: SenseService.deviceId(),
      calendar_events: calendar.value,
      ocr_texts: ocrTexts,
      photos: photos,
      location: location.value,
      shared_items: ShareReceiverService.pending(),
      voice_prompt: opts.voicePrompt,
      demo_preset: opts.demoPreset,
      fast_mock: opts.fastMock
    };
    p2Info(TAG, `built SenseRequest: ${calendar.value.length} events, ${photos.length} photos, ` +
      `location=${location.value !== null}, ${request.shared_items.length} shared, ` +
      `simulated=[${simulatedSources.join(',')}]`);
    return new SenseBuild(request, simulatedSources);
  }

  // F5 follow-up: POST /v1/heal body for a geofence arrival.
  static buildGeofenceHeal(sessionId: string, geofenceEvent: string): HealRequest {
    return {
      session_id: sessionId,
      trigger: 'geofence_arrival',
      detail: geofenceEvent
    };
  }

  // F7 follow-up: POST /v1/copilot body that adds the co-driver ("AD").
  static buildCoDriverRequest(sessionId: string): CopilotRequest {
    return {
      session_id: sessionId,
      message: '',
      swap_offer_id: '',
      add_addon_code: 'AD',
      remove_addon_code: '',
      protection_id: '',
      mileage_plan_number: ''
    };
  }

  // e.g. "HUAWEI Mate 60" -> "huawei-mate-60"
  static deviceId(): string {
    const slug: string = deviceInfo.marketName.toLowerCase().replace(new RegExp('[^a-z0-9]+', 'g'), '-')
      .replace(new RegExp('^-+|-+$', 'g'), '');
    return slug.length > 0 ? slug : 'harmony-device';
  }
}
