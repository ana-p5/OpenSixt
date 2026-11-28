import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { CalendarEventInput, DeviceLocationInput, SenseRequest } from '../common/Types';
import { CalendarService } from '../services/CalendarService';
import { ContextResult } from '../services/ContextResult';
import { LocalNeedsService, TripNeeds } from '../services/LocalNeedsService';
import { LocationService } from '../services/LocationService';
import { PermissionService } from '../services/PermissionService';
import { PrivacyFirewall } from '../services/PrivacyFirewall';

const DOMAIN: number = 0x0002;
const TAG: string = 'SearchRequestProvider';
const CALENDAR_DAYS_AHEAD: number = 14;

// Builds the SenseRequest sent when the user taps "Find my car" on the One Tap widget.
//
// Runs inside the :form background process, so it NEVER shows permission dialogs:
// 1. Prefers cached on-device TripNeeds + agent_memories written by TripPlanner.
// 2. Otherwise silently inspects already-granted CalendarKit / LocationKit signals
//    and extracts privacy-safe needs locally via LocalNeedsService.
// 3. Falls back to demo_preset='alpine_ski' ONLY when zero real or cached signals exist.
export class SearchRequestProvider {
  static async build(ctx: common.Context, fastMock: boolean): Promise<SenseRequest> {
    const deviceId: string = PrivacyFirewall.deviceId();
    const cachedNeeds: TripNeeds | null = LocalNeedsService.loadCachedNeeds(ctx);
    const cachedMemories: string[] = LocalNeedsService.loadCachedMemories(ctx);

    // 1. Fast path: reuse privacy-safe TripNeeds cached by the main app.
    if (cachedNeeds !== null && cachedNeeds.hasAnySignal()) {
      const calWindow: CalendarEventInput | null = cachedNeeds.toCalendarWindow();
      const calendarEvents: CalendarEventInput[] = calWindow !== null ? [calWindow] : [];
      const lines: string[] = cachedNeeds.toLines();
      hilog.info(
        DOMAIN,
        TAG,
        'One Tap request from cached needs: lines=%{public}d calWindow=%{public}d memories=%{public}d',
        lines.length,
        calendarEvents.length,
        cachedMemories.length
      );
      const cachedRequest: SenseRequest = {
        device_id: deviceId,
        calendar_events: calendarEvents,
        ocr_texts: lines,
        photos: [],
        location: null,
        shared_items: [],
        agent_memories: cachedMemories,
        voice_prompt: '',
        demo_preset: '',
        fast_mock: fastMock
      };
      return cachedRequest;
    }

    // 2. Silent on-device inspection of already-granted permissions (never prompt dialogs).
    const realCalendarEvents: CalendarEventInput[] = [];
    if (PermissionService.isGranted('ohos.permission.READ_CALENDAR')) {
      try {
        const calRes: ContextResult<CalendarEventInput[]> =
          await CalendarService.readUpcoming(ctx, CALENDAR_DAYS_AHEAD);
        if (!calRes.simulated) {
          for (const ev of calRes.value) {
            const scrubbedEvent: CalendarEventInput = {
              title: PrivacyFirewall.scrubPii(ev.title),
              location: PrivacyFirewall.scrubPii(ev.location),
              start_iso: ev.start_iso,
              end_iso: ev.end_iso
            };
            realCalendarEvents.push(scrubbedEvent);
          }
        }
      } catch (err) {
        hilog.warn(DOMAIN, TAG, 'Silent calendar read failed: %{public}s', JSON.stringify(err));
      }
    }

    let realLocation: DeviceLocationInput | null = null;
    if (PermissionService.hasLocationPermissions()) {
      try {
        const locRes: ContextResult<DeviceLocationInput | null> = await LocationService.getCurrent(ctx);
        if (!locRes.simulated && locRes.value !== null) {
          realLocation = {
            latitude: locRes.value.latitude,
            longitude: locRes.value.longitude,
            place_hint: PrivacyFirewall.scrubPii(locRes.value.place_hint),
            geofence_event: locRes.value.geofence_event
          };
        }
      } catch (err) {
        hilog.warn(DOMAIN, TAG, 'Silent location read failed: %{public}s', JSON.stringify(err));
      }
    }

    if (realCalendarEvents.length > 0 || realLocation !== null || cachedMemories.length > 0) {
      const localContext: SenseRequest = {
        device_id: deviceId,
        calendar_events: realCalendarEvents,
        ocr_texts: [],
        photos: [],
        location: realLocation,
        shared_items: [],
        agent_memories: cachedMemories,
        voice_prompt: '',
        demo_preset: '',
        fast_mock: fastMock
      };
      const extracted: TripNeeds = await LocalNeedsService.extract(localContext);
      if (extracted.hasAnySignal()) {
        LocalNeedsService.saveCachedNeeds(ctx, extracted, cachedMemories);
      }
      const calWindow: CalendarEventInput | null = extracted.toCalendarWindow();
      const calendarEvents: CalendarEventInput[] = calWindow !== null ? [calWindow] : [];
      const lines: string[] = extracted.hasAnySignal() ? extracted.toLines() : [];
      const fallbackLoc: DeviceLocationInput | null =
        extracted.pickupPlace.length === 0 ? realLocation : null;
      hilog.info(
        DOMAIN,
        TAG,
        'One Tap request from silent device context: cal=%{public}d loc=%{public}s lines=%{public}d memories=%{public}d',
        realCalendarEvents.length,
        realLocation !== null ? 'yes' : 'no',
        lines.length,
        cachedMemories.length
      );
      const deviceRequest: SenseRequest = {
        device_id: deviceId,
        calendar_events: calendarEvents,
        ocr_texts: lines,
        photos: [],
        location: fallbackLoc,
        shared_items: [],
        agent_memories: cachedMemories,
        voice_prompt: '',
        demo_preset: '',
        fast_mock: fastMock
      };
      return deviceRequest;
    }

    // 3. DEMO fallback: only when zero cached or granted on-device context signals exist.
    hilog.warn(
      DOMAIN,
      TAG,
      'DEMO fallback: zero cached or on-device context signals available; using demo_preset="alpine_ski"'
    );
    const request: SenseRequest = {
      device_id: deviceId,
      calendar_events: [],
      ocr_texts: [],
      photos: [],
      location: null,
      shared_items: [],
      agent_memories: [],
      voice_prompt: '',
      demo_preset: 'alpine_ski',
      fast_mock: fastMock
    };
    return request;
  }
}
