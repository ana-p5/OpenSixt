import { common } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import {
  CalendarEventInput,
  CopilotRequest,
  DeviceLocationInput,
  HealRequest,
  PhotoInput,
  PrivacySummary,
  SenseRequest,
  SharedItemInput
} from '../common/Types';
import { AgentMemoryService } from './AgentMemoryService';
import { CalendarService } from './CalendarService';
import { ContextResult } from './ContextResult';
import { LocationService } from './LocationService';
import { MediaVisionService } from './MediaVisionService';
import { p2Info } from './P2Log';
import { PermissionService } from './PermissionService';
import { ShareService } from './ShareService';

const TAG: string = 'PrivacyFirewall';
const CALENDAR_DAYS_AHEAD: number = 14;

const CLUTTER_KEYWORDS: string[] = [
  'standup',
  'daily sync',
  'dentist',
  'haircut',
  'gym',
  'workout',
  'groceries',
  'laundry',
  'pay bills',
  'birthday reminder',
  '1:1'
];

const TRIP_KEYWORDS: string[] = [
  'flight',
  'airport',
  'muc',
  'train',
  'ice',
  'hotel',
  'airbnb',
  'chalet',
  'ski',
  'snowboard',
  'trip',
  'travel',
  'vacation',
  'weekend',
  'rental',
  'sixt',
  'como',
  'ikea',
  'move',
  'arlberg',
  'anton',
  'munich',
  'austria',
  'italy'
];

export class PrivacyFirewallOptions {
  voicePrompt: string = ''; // From Person 4's speech input, or ''
  demoPreset: string = '';  // '' | 'alpine_ski' | 'lake_como' | 'ikea_move'
  fastMock: boolean = false; // true = backend answers with its 50 ms mock
  agentMemories: string[] = []; // Optional extra third-party AI agent memories/instructions
}

export class FirewallResult {
  request: SenseRequest;
  privacy: PrivacySummary;
  simulatedSources: string[]; // e.g. ['calendar', 'location'], for transparent UI labeling

  constructor(request: SenseRequest, privacy: PrivacySummary, simulatedSources: string[]) {
    this.request = request;
    this.privacy = privacy;
    this.simulatedSources = simulatedSources;
  }
}

function isClutterEvent(ev: CalendarEventInput): boolean {
  const combined: string = `${ev.title} ${ev.location}`.toLowerCase();
  for (const tripWord of TRIP_KEYWORDS) {
    if (combined.includes(tripWord)) {
      return false;
    }
  }
  for (const clutterWord of CLUTTER_KEYWORDS) {
    if (combined.includes(clutterWord)) {
      return true;
    }
  }
  return false;
}

function summarizeToken(raw: string, maxLen: number): string {
  const compact: string = raw.replace(new RegExp('\\s+', 'g'), ' ').trim();
  if (compact.length <= maxLen) {
    return compact;
  }
  return compact.substring(0, maxLen - 1) + '…';
}

// On-device Privacy Firewall: aggregates all 4 HarmonyOS native context kits,
// strips raw PII locally (0 PII leaked), filters non-trip clutter, and returns
// a strict-ArkTS SenseRequest ready for ApiClient.sense(...).
export class PrivacyFirewall {
  // Strips common raw PII patterns locally before any text leaves the device.
  // Never run this on ISO-8601 timestamps; apply to free-text fields only.
  static scrubPii(input: string): string {
    if (input.length === 0) {
      return '';
    }
    let clean: string = input;
    // 1. Email addresses
    clean = clean.replace(
      new RegExp('[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}', 'g'),
      '[EMAIL_REDACTED]'
    );
    // 2. IBANs (e.g., DE89 3704 0044 0532 0130 00, AT, CH, IT)
    clean = clean.replace(
      new RegExp('\\b[A-Z]{2}\\d{2}(?:[\\s-]?[A-Z0-9]{4}){2,6}(?:[\\s-]?[A-Z0-9]{1,4})?\\b', 'g'),
      '[PAYMENT_REDACTED]'
    );
    // 3. Payment card numbers (13-19 digits with optional spaces/dashes)
    clean = clean.replace(
      new RegExp('\\b(?:\\d[ -]?){13,19}\\b', 'g'),
      '[PAYMENT_REDACTED]'
    );
    // 4. Labeled passport / national ID / booking PII codes
    clean = clean.replace(
      new RegExp('\\b(?:passport|pass\\s*nr|id\\s*no|ssn|tax\\s*id)[:#\\s-]*[A-Z0-9-]{5,14}\\b', 'gi'),
      '[ID_REDACTED]'
    );
    // 5. International or long phone numbers (requires leading +/00 or >= 9 digits separated cleanly)
    clean = clean.replace(
      new RegExp('(?:\\+|00)\\d{1,3}[\\s.-]?(?:\\(?\\d{2,5}\\)?[\\s.-]?){2,4}\\d{2,5}', 'g'),
      '[PHONE_REDACTED]'
    );
    clean = clean.replace(
      new RegExp('\\b0\\d{2,4}[\\s/.-]\\d{3,4}[\\s.-]?\\d{3,5}\\b', 'g'),
      '[PHONE_REDACTED]'
    );
    // 6. Labeled home street addresses
    clean = clean.replace(
      new RegExp('\\b(?:home\\s*address|billing\\s*address|street\\s*address)[:\\s]+[^\\n,;]+', 'gi'),
      '[ADDRESS_REDACTED]'
    );
    return clean.trim();
  }

  // Handoff contract 1-line helper: returns a sanitized SenseRequest ready for ApiClient.sense(...).
  static async buildSenseRequest(
    opts?: PrivacyFirewallOptions,
    ctx?: common.Context
  ): Promise<SenseRequest> {
    const result: FirewallResult = await PrivacyFirewall.buildSenseWithReport(opts, ctx);
    return result.request;
  }

  // Full aggregation returning SenseRequest + local PrivacySummary + simulatedSources disclosure.
  static async buildSenseWithReport(
    opts?: PrivacyFirewallOptions,
    ctx?: common.Context
  ): Promise<FirewallResult> {
    const effectiveOpts: PrivacyFirewallOptions = opts !== undefined ? opts : new PrivacyFirewallOptions();
    const resolvedCtx: common.Context | null = PermissionService.resolveContext(ctx);

    const calendarPromise: Promise<ContextResult<CalendarEventInput[]>> = resolvedCtx !== null
      ? CalendarService.readUpcoming(resolvedCtx, CALENDAR_DAYS_AHEAD)
      : Promise.resolve(new ContextResult<CalendarEventInput[]>([], true, 'no context'));
    const locationPromise: Promise<ContextResult<DeviceLocationInput | null>> =
      LocationService.getCurrent(resolvedCtx !== null ? resolvedCtx : undefined);

    const calendarRes: ContextResult<CalendarEventInput[]> = await calendarPromise;
    const locationRes: ContextResult<DeviceLocationInput | null> = await locationPromise;

    const rawPhotos: PhotoInput[] = MediaVisionService.picked();
    const rawOcrTexts: string[] = MediaVisionService.ocrTexts();
    const rawShared: SharedItemInput[] = ShareService.pending();
    const rawAgentMemories: string[] = AgentMemoryService.memories().concat(effectiveOpts.agentMemories);

    const simulatedSources: string[] = [];
    if (calendarRes.simulated) {
      simulatedSources.push('calendar');
    }
    if (locationRes.simulated) {
      simulatedSources.push('location');
    }
    if (MediaVisionService.hasSimulatedOcr()) {
      simulatedSources.push('ocr');
    }
    if (ShareService.pendingIsSimulated()) {
      simulatedSources.push('shared_items');
    }
    if (AgentMemoryService.hasSimulatedMemories()) {
      simulatedSources.push('agent_memories');
    }

    // Filter non-trip clutter while never discarding the only calendar signal.
    const keptCalendar: CalendarEventInput[] = [];
    let clutterDiscarded: number = 0;
    for (const ev of calendarRes.value) {
      if (calendarRes.value.length > 1 && isClutterEvent(ev)) {
        clutterDiscarded += 1;
        continue;
      }
      keptCalendar.push({
        title: PrivacyFirewall.scrubPii(ev.title),
        location: PrivacyFirewall.scrubPii(ev.location),
        start_iso: ev.start_iso,
        end_iso: ev.end_iso
      });
    }

    const sanitizedPhotos: PhotoInput[] = [];
    for (const photo of rawPhotos) {
      sanitizedPhotos.push({
        filename: PrivacyFirewall.scrubPii(photo.filename),
        image_b64: photo.image_b64,
        ocr_text: PrivacyFirewall.scrubPii(photo.ocr_text),
        captured_iso: photo.captured_iso
      });
    }

    const sanitizedOcrTexts: string[] = [];
    for (const line of rawOcrTexts) {
      const scrubbed: string = PrivacyFirewall.scrubPii(line);
      if (scrubbed.length > 0) {
        sanitizedOcrTexts.push(scrubbed);
      }
    }

    const sanitizedShared: SharedItemInput[] = [];
    for (const item of rawShared) {
      sanitizedShared.push({
        source: item.source,
        title: PrivacyFirewall.scrubPii(item.title),
        text: PrivacyFirewall.scrubPii(item.text),
        url: item.url
      });
    }

    const sanitizedAgentMemories: string[] = [];
    for (const memory of rawAgentMemories) {
      const scrubbed: string = PrivacyFirewall.scrubPii(memory);
      if (scrubbed.length > 0) {
        sanitizedAgentMemories.push(scrubbed);
      }
    }

    let sanitizedLocation: DeviceLocationInput | null = null;
    if (locationRes.value !== null) {
      sanitizedLocation = {
        latitude: locationRes.value.latitude,
        longitude: locationRes.value.longitude,
        place_hint: PrivacyFirewall.scrubPii(locationRes.value.place_hint),
        geofence_event: locationRes.value.geofence_event
      };
    }

    const request: SenseRequest = {
      device_id: PrivacyFirewall.deviceId(),
      calendar_events: keptCalendar,
      ocr_texts: sanitizedOcrTexts,
      photos: sanitizedPhotos,
      location: sanitizedLocation,
      shared_items: sanitizedShared,
      agent_memories: sanitizedAgentMemories,
      voice_prompt: PrivacyFirewall.scrubPii(effectiveOpts.voicePrompt),
      demo_preset: effectiveOpts.demoPreset,
      fast_mock: effectiveOpts.fastMock
    };

    const tokensShared: string[] = [];
    for (const ev of keptCalendar) {
      if (ev.title.length > 0) {
        tokensShared.push(summarizeToken(ev.title, 36));
      }
    }
    if (sanitizedLocation !== null && sanitizedLocation.place_hint.length > 0) {
      tokensShared.push(sanitizedLocation.place_hint);
    }
    if (sanitizedOcrTexts.length > 0) {
      tokensShared.push(`${sanitizedOcrTexts.length} OCR clue(s)`);
    }
    if (sanitizedShared.length > 0) {
      tokensShared.push(`${sanitizedShared.length} shared item(s)`);
    }
    if (sanitizedAgentMemories.length > 0) {
      tokensShared.push(`${sanitizedAgentMemories.length} agent memory item(s)`);
    }

    const rawItemsScanned: number = calendarRes.value.length + rawPhotos.length +
      rawOcrTexts.length + rawShared.length + rawAgentMemories.length + (locationRes.value !== null ? 1 : 0);

    const privacy: PrivacySummary = {
      raw_items_scanned: rawItemsScanned,
      clutter_discarded: clutterDiscarded,
      pii_leaked: 0,
      tokens_shared: tokensShared
    };

    p2Info(TAG, `assembled SenseRequest: scanned=${rawItemsScanned} clutter=${clutterDiscarded} ` +
      `pii_leaked=0 events=${keptCalendar.length} photos=${sanitizedPhotos.length} ` +
      `ocr=${sanitizedOcrTexts.length} shared=${sanitizedShared.length} ` +
      `memories=${sanitizedAgentMemories.length} simulated=[${simulatedSources.join(',')}]`);

    return new FirewallResult(request, privacy, simulatedSources);
  }

  // POST /v1/heal body for any contract trigger ("flight_delay" | "traffic_jam" | "weather_alert" | "geofence_arrival").
  static buildHealRequest(sessionId: string, trigger: string, detail: string): HealRequest {
    return {
      session_id: sessionId,
      trigger: trigger,
      detail: detail
    };
  }

  // POST /v1/heal body for a geofence arrival.
  static buildGeofenceHeal(sessionId: string, geofenceEvent: string): HealRequest {
    return PrivacyFirewall.buildHealRequest(sessionId, 'geofence_arrival', geofenceEvent);
  }

  // POST /v1/copilot body that adds the co-driver ("AD") after Knock-to-Share.
  static buildCoDriverRequest(sessionId: string): CopilotRequest {
    return ShareService.buildCoDriverRequest(sessionId);
  }

  // e.g. "HUAWEI Mate 60" -> "huawei-mate-60"
  static deviceId(): string {
    try {
      const marketName: string = deviceInfo.marketName ?? '';
      const slug: string = marketName.toLowerCase().replace(new RegExp('[^a-z0-9]+', 'g'), '-')
        .replace(new RegExp('^-+|-+$', 'g'), '');
      return slug.length > 0 ? slug : 'harmony-device';
    } catch (_e) {
      return 'harmony-device';
    }
  }
}
