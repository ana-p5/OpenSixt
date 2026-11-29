import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { BusinessError } from '@kit.BasicServicesKit';
import { localChatModel } from '@kit.DataAugmentationKit';
import { CalendarEventInput, SenseRequest, SharedItemInput } from '../common/Types';
import { p2Error, p2Info, p2Warn } from './P2Log';

const TAG: string = 'Needs';
const LLM_SYSCAP: string = 'SystemCapability.DataAugmentation.LocalChatModel';
const LLM_TIMEOUT_MS: number = 45000;
const MAX_PROMPT_CHARS: number = 3000;
const NEEDS_CACHE_PREFS: string = 'sixt_needs_cache';
const KEY_CACHED_NEEDS: string = 'cached_needs_json';
const KEY_CACHED_MEMORIES: string = 'cached_memories_json';

export const NEEDS_SOURCE_LLM: string = 'local-llm';
export const NEEDS_SOURCE_RULES: string = 'rules';

// Trip needs extracted ON THE DEVICE. Only these (as plain text lines) are sent
// to the backend; raw calendar entries, photo text and shared items stay local.
export class TripNeeds {
  passengers: number = 0; // 0 = unknown
  childSeat: boolean = false;
  childSeatCount: number = 0;
  automatic: boolean = false;
  winter: boolean = false;
  vehicleStyle: string = '';
  luggage: string = '';
  destination: string = '';
  crossBorderCountry: string = '';
  pickupPlace: string = '';
  pickupTime: string = '';
  returnTime: string = '';
  source: string = NEEDS_SOURCE_RULES; // NEEDS_SOURCE_LLM | NEEDS_SOURCE_RULES
  llmNote: string = ''; // Why the local LLM was or was not used

  // Lines for SenseRequest.ocr_texts (team decision: needs travel as OCR text).
  toLines(): string[] {
    const lines: string[] = [`TRIP NEEDS (extracted on-device, ${this.source})`];
    if (this.passengers > 0) {
      lines.push(`${this.passengers} passengers`);
    }
    if (this.childSeat) {
      if (this.childSeatCount > 1) {
        lines.push(`${this.childSeatCount} child seats needed`);
      } else {
        lines.push('Child seat needed');
      }
    }
    if (this.automatic) {
      lines.push('Automatic transmission only');
    }
    if (this.winter) {
      lines.push('Winter conditions: snow, winter tyres');
    }
    const styleText: string = this.vehicleStyle.trim();
    if (styleText.length > 0) {
      lines.push(`Vehicle preference: ${styleText}`);
    }
    const luggageText: string = this.luggage.trim();
    if (luggageText.length > 0) {
      lines.push(`Luggage: ${luggageText}`);
    }
    const destText: string = this.destination.trim();
    const borderText: string = this.crossBorderCountry.trim();
    if (destText.length > 0) {
      if (borderText.length > 0 && !destText.toLowerCase().includes(borderText.toLowerCase())) {
        lines.push(`Destination: ${destText}, ${borderText}`);
      } else {
        lines.push(`Destination: ${destText}`);
      }
    }
    if (borderText.length > 0) {
      lines.push(`Cross-border: ${borderText}`);
    }
    const pickupPlaceText: string = this.pickupPlace.trim();
    const pickupTimeText: string = this.pickupTime.trim();
    if (pickupPlaceText.length > 0 && pickupTimeText.length > 0) {
      lines.push(`Pickup: ${pickupPlaceText} at ${pickupTimeText}`);
    } else if (pickupPlaceText.length > 0) {
      lines.push(`Pickup: ${pickupPlaceText}`);
    } else if (pickupTimeText.length > 0) {
      lines.push(`Pickup: ${pickupTimeText}`);
    }
    const returnTimeText: string = this.returnTime.trim();
    if (returnTimeText.length > 0) {
      lines.push(`Return: ${returnTimeText}`);
    }
    return lines;
  }

  // Privacy-safe time-window-only calendar event so the backend parses exact pickup/return
  // timestamps without ever receiving private calendar titles.
  toCalendarWindow(): CalendarEventInput | null {
    const startIso: string = this.pickupTime.trim();
    if (startIso.length === 0) {
      return null;
    }
    const dest: string = this.destination.trim();
    const event: CalendarEventInput = {
      title: dest.length > 0 ? 'Trip to ' + dest : 'Planned Trip',
      location: this.pickupPlace.trim(),
      start_iso: startIso,
      end_iso: this.returnTime.trim()
    };
    return event;
  }

  hasAnySignal(): boolean {
    return this.passengers > 0 ||
      this.childSeat ||
      this.automatic ||
      this.winter ||
      this.vehicleStyle.trim().length > 0 ||
      this.luggage.trim().length > 0 ||
      this.destination.trim().length > 0 ||
      this.crossBorderCountry.trim().length > 0 ||
      this.pickupPlace.trim().length > 0 ||
      this.pickupTime.trim().length > 0 ||
      this.returnTime.trim().length > 0;
  }

  // Short labels for UI chips.
  toChips(): string[] {
    const chips: string[] = [];
    if (this.passengers > 0) {
      chips.push(`${this.passengers} people`);
    }
    if (this.childSeat) {
      chips.push(this.childSeatCount > 1 ? `${this.childSeatCount} child seats` : 'Child seat');
    }
    if (this.automatic) {
      chips.push('Automatic');
    }
    if (this.winter) {
      chips.push('Winter');
    }
    const styleText: string = this.vehicleStyle.trim();
    if (styleText.length > 0) {
      chips.push(styleText);
    }
    if (this.luggage.length > 0) {
      chips.push(this.luggage);
    }
    if (this.destination.length > 0) {
      chips.push(`To ${this.destination}`);
    }
    if (this.crossBorderCountry.length > 0) {
      chips.push(`Border: ${this.crossBorderCountry}`);
    }
    if (this.pickupPlace.length > 0) {
      chips.push(`From ${this.pickupPlace}`);
    }
    return chips;
  }
}

// Shape persisted across processes (main app <-> :form widget) in ArkData preferences.
interface CachedNeedsData {
  passengers?: number;
  childSeat?: boolean;
  childSeatCount?: number;
  automatic?: boolean;
  winter?: boolean;
  vehicleStyle?: string;
  luggage?: string;
  destination?: string;
  crossBorderCountry?: string;
  pickupPlace?: string;
  pickupTime?: string;
  returnTime?: string;
  source?: string;
  llmNote?: string;
}

// Shape the local LLM is asked to answer with.
interface RawNeeds {
  passengers?: number;
  child_seat?: boolean;
  automatic?: boolean;
  winter?: boolean;
  vehicle_style?: string;
  luggage?: string;
  destination?: string;
  cross_border_country?: string;
  pickup_place?: string;
  pickup_time?: string;
  return_time?: string;
}

class Corpus {
  lines: string[] = [];
  events: CalendarEventInput[] = [];
  placeHint: string = '';
}

const COUNTRY_WORDS: string[][] = [
  ['austria', 'Austria'], ['österreich', 'Austria'], ['tirol', 'Austria'], ['arlberg', 'Austria'],
  ['st\\. anton', 'Austria'],
  ['italy', 'Italy'], ['italia', 'Italy'], ['como', 'Italy'], ['bellagio', 'Italy'],
  ['riva del garda', 'Italy'], ['garda', 'Italy'],
  ['switzerland', 'Switzerland'], ['schweiz', 'Switzerland'],
  ['france', 'France'], ['czech', 'Czech Republic']
];

const KNOWN_DESTINATIONS: string[][] = [
  ['st\\.\\s*anton\\s+am\\s+arlberg', 'St. Anton am Arlberg'],
  ['st\\.\\s*anton', 'St. Anton'],
  ['riva\\s+del\\s+garda', 'Riva del Garda'],
  ['lake\\s+garda', 'Lake Garda'],
  ['lake\\s+como', 'Lake Como'],
  ['bellagio', 'Bellagio, Lake Como'],
  ['berlin\\s+mitte', 'Berlin Mitte']
];

const TRIP_EVENT_RE: RegExp = new RegExp(
  '\\b(flight|airport|muc|train|ice|hotel|chalet|villa|ski|como|garda|ikea|move|berlin|workshop|holiday|trip|travel)\\b',
  'i'
);

function isValidIsoTimestamp(value: string): boolean {
  if (!new RegExp('^\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}').test(value)) {
    return false;
  }
  return !Number.isNaN(Date.parse(value));
}

function selectTripEvent(events: CalendarEventInput[]): CalendarEventInput | null {
  if (events.length === 0) {
    return null;
  }
  for (const ev of events) {
    const combined: string = `${ev.title} ${ev.location}`;
    if (TRIP_EVENT_RE.test(combined)) {
      return ev;
    }
  }
  return events[0];
}

function matchesCountryWord(text: string, pattern: string): boolean {
  const re: RegExp = new RegExp(`(?:^|[^a-zäöüß])${pattern}(?:$|[^a-zäöüß])`, 'i');
  return re.test(text);
}

function extractDestination(text: string): string {
  for (const pair of KNOWN_DESTINATIONS) {
    const re: RegExp = new RegExp(`(?:^|[^a-zäöüß])${pair[0]}(?:$|[^a-zäöüß])`, 'i');
    if (re.test(text)) {
      return pair[1];
    }
  }
  const ikeaMatch: RegExpExecArray | null =
    new RegExp('\\b(IKEA[ \\t]+[A-ZÄÖÜ][A-Za-zÄÖÜäöüß\\-]+)', 'i').exec(text);
  if (ikeaMatch !== null) {
    return cleanText(ikeaMatch[1]);
  }
  const destMatch: RegExpExecArray | null =
    new RegExp('\\b(?:villa|chalet|hotel|apartment|airbnb)[ \\t]+(?:in[ \\t]+)?([A-ZÄÖÜ][A-Za-zÄÖÜäöüß.\\- ]{2,40})', 'i')
      .exec(text);
  if (destMatch !== null) {
    let raw: string = destMatch[1].split('|')[0].split(',')[0].split('\n')[0];
    raw = raw.replace(
      new RegExp('\\s+(?:check-?in|check-?out|booking|austria|italy|germany|switzerland|france|arrival|free|click).*$', 'i'),
      ''
    );
    return cleanText(raw);
  }
  return '';
}

function extractPickupPlace(text: string, tripEvent: CalendarEventInput | null, placeHint: string): string {
  let explicitPickup: string = '';
  const pickMatch: RegExpExecArray | null =
    new RegExp('pick[- ]?up[ \\t]+at[ \\t]+([^\\n|,;•]+)', 'i').exec(text);
  if (pickMatch !== null) {
    const trimmed: string = pickMatch[1].replace(
      new RegExp('\\s+(?:bring|rental|return|drive|snow|manual|check-?in|\\d+\\s+(?:people|seats|suitcases|guests)).*$', 'i'),
      ''
    );
    explicitPickup = cleanText(trimmed);
  }

  const eventLocation: string = tripEvent !== null ? cleanText(tripEvent.location) : '';

  if (explicitPickup.length > 0) {
    if (eventLocation.length > 0 && eventLocation.toLowerCase().includes(explicitPickup.toLowerCase())) {
      return eventLocation;
    }
    return explicitPickup;
  }
  if (eventLocation.length > 0) {
    return eventLocation;
  }
  if (new RegExp('munich airport|\\bmuc\\b|flughafen münchen', 'i').test(text)) {
    return 'Munich Airport (MUC)';
  }
  if (placeHint.length > 0) {
    return placeHint;
  }
  return '';
}

function extractVehicleStyle(text: string): string {
  if (new RegExp('cargo\\s+van|sprinter|moving\\s+van|transporter', 'i').test(text)) {
    return 'cargo van (Sprinter)';
  }
  if (new RegExp('\\bikea\\b', 'i').test(text) && new RegExp('\\bmov(?:e|ing)\\b', 'i').test(text)) {
    return 'cargo van (Sprinter)';
  }
  if (new RegExp('convertible|cabrio|open-top', 'i').test(text)) {
    return 'convertible';
  }
  if (new RegExp('\\belectric\\b|\\bev\\b', 'i').test(text)) {
    return 'electric';
  }
  if (new RegExp('\\bawd\\b|\\bsuv\\b', 'i').test(text)) {
    return 'AWD SUV';
  }
  if (new RegExp('\\bminivan\\b|\\bestate\\b', 'i').test(text)) {
    return 'estate or minivan';
  }
  return '';
}

function firstMatchNumber(text: string, pattern: string): number {
  const re: RegExp = new RegExp(pattern, 'gi');
  let best: number = 0;
  let m: RegExpExecArray | null = re.exec(text);
  while (m !== null) {
    const n: number = Number.parseInt(m[1], 10);
    if (!Number.isNaN(n) && n > best && n < 10) {
      best = n;
    }
    m = re.exec(text);
  }
  return best;
}

function cleanText(value: string | undefined): string {
  if (value === undefined) {
    return '';
  }
  return `${value}`.replace(new RegExp('\\s+', 'g'), ' ').trim();
}

function buildCorpus(req: SenseRequest): Corpus {
  const corpus: Corpus = new Corpus();
  corpus.events = req.calendar_events;
  for (const ev of req.calendar_events) {
    corpus.lines.push(`Calendar: ${ev.title} | ${ev.location} | ${ev.start_iso} to ${ev.end_iso}`);
  }
  for (const text of req.ocr_texts) {
    corpus.lines.push(`Photo text: ${text}`);
  }
  for (const item of req.shared_items) {
    const shared: SharedItemInput = item;
    corpus.lines.push(`Shared (${shared.source}): ${shared.title} ${shared.text}`);
  }
  for (const memory of req.agent_memories) {
    corpus.lines.push(`Agent memory: ${memory}`);
  }
  if (req.voice_prompt.length > 0) {
    corpus.lines.push(`Said: ${req.voice_prompt}`);
  }
  if (req.location !== null) {
    corpus.placeHint = req.location.place_hint;
    if (corpus.placeHint.length > 0) {
      corpus.lines.push(`Current place: ${corpus.placeHint}`);
    }
  }
  return corpus;
}

// Turns the on-device context into TripNeeds, using the on-device LLM
// (@kit.DataAugmentationKit localChatModel) when the phone supports it, and
// transparent keyword rules otherwise. Nothing here makes a network call.
export class LocalNeedsService {
  private static llmReady: boolean = false;
  private static nextQuestionId: number = 1;

  static llmSupported(): boolean {
    try {
      return canIUse(LLM_SYSCAP);
    } catch (e) {
      return false;
    }
  }

  // Persists extracted TripNeeds + scrubbed agent memories in cross-process preferences
  // so the :form widget process can reuse real on-device context without prompting dialogs.
  static saveCachedNeeds(ctx: common.Context, needs: TripNeeds, agentMemories: string[]): void {
    try {
      preferences.removePreferencesFromCacheSync(ctx, { name: NEEDS_CACHE_PREFS });
      const store: preferences.Preferences = preferences.getPreferencesSync(ctx, { name: NEEDS_CACHE_PREFS });
      const payload: CachedNeedsData = {
        passengers: needs.passengers,
        childSeat: needs.childSeat,
        childSeatCount: needs.childSeatCount,
        automatic: needs.automatic,
        winter: needs.winter,
        vehicleStyle: needs.vehicleStyle,
        luggage: needs.luggage,
        destination: needs.destination,
        crossBorderCountry: needs.crossBorderCountry,
        pickupPlace: needs.pickupPlace,
        pickupTime: needs.pickupTime,
        returnTime: needs.returnTime,
        source: needs.source,
        llmNote: needs.llmNote
      };
      const cleanMemories: string[] = [];
      for (const entry of agentMemories) {
        const trimmed: string = entry.trim();
        if (trimmed.length > 0) {
          cleanMemories.push(trimmed);
        }
      }
      store.putSync(KEY_CACHED_NEEDS, JSON.stringify(payload));
      store.putSync(KEY_CACHED_MEMORIES, JSON.stringify(cleanMemories));
      store.flushSync();
      p2Info(TAG, `cached needs saved (${needs.toChips().length} chips, ${cleanMemories.length} memories)`);
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Warn(TAG, `saveCachedNeeds failed: code=${bizErr.code} msg=${bizErr.message}`);
    }
  }

  static loadCachedNeeds(ctx: common.Context): TripNeeds | null {
    try {
      preferences.removePreferencesFromCacheSync(ctx, { name: NEEDS_CACHE_PREFS });
      const store: preferences.Preferences = preferences.getPreferencesSync(ctx, { name: NEEDS_CACHE_PREFS });
      const raw: string = store.getSync(KEY_CACHED_NEEDS, '') as string;
      if (raw.length === 0) {
        return null;
      }
      const parsed: CachedNeedsData = JSON.parse(raw) as CachedNeedsData;
      const needs: TripNeeds = new TripNeeds();
      if (typeof parsed.passengers === 'number' && parsed.passengers > 0 && parsed.passengers < 10) {
        needs.passengers = Math.round(parsed.passengers);
      }
      needs.childSeat = parsed.childSeat === true;
      if (typeof parsed.childSeatCount === 'number' && parsed.childSeatCount > 0 && parsed.childSeatCount < 10) {
        needs.childSeatCount = Math.round(parsed.childSeatCount);
        needs.childSeat = true;
      }
      needs.automatic = parsed.automatic === true;
      needs.winter = parsed.winter === true;
      needs.vehicleStyle = cleanText(parsed.vehicleStyle);
      needs.luggage = cleanText(parsed.luggage);
      needs.destination = cleanText(parsed.destination);
      needs.crossBorderCountry = cleanText(parsed.crossBorderCountry);
      needs.pickupPlace = cleanText(parsed.pickupPlace);
      needs.pickupTime = cleanText(parsed.pickupTime);
      needs.returnTime = cleanText(parsed.returnTime);
      const src: string = cleanText(parsed.source);
      needs.source = src.length > 0 ? src : NEEDS_SOURCE_RULES;
      needs.llmNote = cleanText(parsed.llmNote);
      return needs;
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Warn(TAG, `loadCachedNeeds failed: code=${bizErr.code} msg=${bizErr.message}`);
      return null;
    }
  }

  static loadCachedMemories(ctx: common.Context): string[] {
    try {
      preferences.removePreferencesFromCacheSync(ctx, { name: NEEDS_CACHE_PREFS });
      const store: preferences.Preferences = preferences.getPreferencesSync(ctx, { name: NEEDS_CACHE_PREFS });
      const raw: string = store.getSync(KEY_CACHED_MEMORIES, '') as string;
      if (raw.length === 0) {
        return [];
      }
      const parsed: string[] = JSON.parse(raw) as string[];
      if (!Array.isArray(parsed)) {
        return [];
      }
      const memories: string[] = [];
      for (const entry of parsed) {
        if (typeof entry === 'string') {
          const trimmed: string = entry.trim();
          if (trimmed.length > 0) {
            memories.push(trimmed);
          }
        }
      }
      return memories;
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Warn(TAG, `loadCachedMemories failed: code=${bizErr.code} msg=${bizErr.message}`);
      return [];
    }
  }

  static extractFromRules(req: SenseRequest): TripNeeds {
    return LocalNeedsService.extractWithRules(buildCorpus(req));
  }

  static async extract(req: SenseRequest): Promise<TripNeeds> {
    const corpus: Corpus = buildCorpus(req);
    const needs: TripNeeds = LocalNeedsService.extractWithRules(corpus);

    if (!LocalNeedsService.llmSupported()) {
      needs.llmNote = 'local LLM not supported on this device';
      p2Warn(TAG, `${needs.llmNote}; using rules`);
      return needs;
    }
    try {
      if (!LocalNeedsService.llmReady) {
        if (canIUse('SystemCapability.DataAugmentation.LocalChatModel')) {
          LocalNeedsService.llmReady = await localChatModel.init();
        }
      }
      if (!LocalNeedsService.llmReady) {
        needs.llmNote = 'local LLM failed to initialise';
        p2Warn(TAG, `${needs.llmNote}; using rules`);
        return needs;
      }
      const answer: string = await LocalNeedsService.askLlm(LocalNeedsService.buildPrompt(corpus));
      p2Info(TAG, `local LLM answered (${answer.length} chars)`);
      const parsed: RawNeeds | null = LocalNeedsService.parseAnswer(answer);
      if (parsed === null) {
        needs.llmNote = 'local LLM answer was not valid JSON';
        p2Warn(TAG, `${needs.llmNote}; using rules. Answer: ${answer.substring(0, 200)}`);
        return needs;
      }
      LocalNeedsService.overlay(needs, parsed);
      needs.source = NEEDS_SOURCE_LLM;
      needs.llmNote = 'extracted by the on-device LLM';
      return needs;
    } catch (err) {
      const e: Error = err as Error;
      needs.llmNote = `local LLM error: ${e.message}`;
      p2Error(TAG, `${needs.llmNote}; using rules`);
      return needs;
    }
  }

  private static buildPrompt(corpus: Corpus): string {
    let notes: string = corpus.lines.join('\n');
    if (notes.length > MAX_PROMPT_CHARS) {
      notes = notes.substring(0, MAX_PROMPT_CHARS);
    }
    return 'You help plan a rental car. Read the notes and reply with ONLY one JSON object, ' +
      'no other text, with exactly these keys: ' +
      '{"passengers": number (0 if unknown), "child_seat": true or false, "automatic": true or false, ' +
      '"winter": true or false, "vehicle_style": "cargo van (Sprinter), convertible, electric, AWD SUV, estate or minivan, or empty", ' +
      '"luggage": "short text", "destination": "place", ' +
      '"cross_border_country": "country name or empty", "pickup_place": "place", ' +
      '"pickup_time": "ISO-8601 date-time or empty", "return_time": "ISO-8601 date-time or empty"}\n' +
      'Notes:\n' + notes;
  }

  private static askLlm(prompt: string): Promise<string> {
    return new Promise<string>((resolve: (value: string) => void, reject: (reason: Error) => void) => {
      let answer: string = '';
      let done: boolean = false;
      const timer: number = setTimeout(() => {
        if (!done) {
          done = true;
          reject(new Error('timeout'));
        }
      }, LLM_TIMEOUT_MS);
      if (canIUse('SystemCapability.DataAugmentation.LocalChatModel')) {
        const info: localChatModel.QuestionInfo = {
          questionId: LocalNeedsService.nextQuestionId++,
          content: prompt
        };
        const config: localChatModel.Config = { isStream: false };
        localChatModel.chat(info, config, (err: BusinessError, data: localChatModel.Answer) => {
          if (done) {
            return;
          }
          if (err !== undefined && err !== null && err.code !== undefined && err.code !== 0) {
            done = true;
            clearTimeout(timer);
            reject(new Error(`code ${err.code}: ${err.message}`));
            return;
          }
          answer += data.content;
          if (data.isFinished) {
            done = true;
            clearTimeout(timer);
            resolve(answer);
          }
        }).catch((err: BusinessError) => {
          if (!done) {
            done = true;
            clearTimeout(timer);
            reject(new Error(`code ${err.code}: ${err.message}`));
          }
        });
      } else {
        done = true;
        clearTimeout(timer);
        reject(new Error('local LLM not supported on this device'));
      }
    });
  }

  private static parseAnswer(answer: string): RawNeeds | null {
    const start: number = answer.indexOf('{');
    const end: number = answer.lastIndexOf('}');
    if (start < 0 || end <= start) {
      return null;
    }
    try {
      return JSON.parse(answer.substring(start, end + 1)) as RawNeeds;
    } catch (e) {
      return null;
    }
  }

  // LLM values win where it gave one; rule-verified flags and exact ISO timestamps are preserved.
  private static overlay(needs: TripNeeds, raw: RawNeeds): void {
    if (typeof raw.passengers === 'number' && raw.passengers > 0 && raw.passengers < 10) {
      needs.passengers = Math.round(raw.passengers);
    }
    if (raw.child_seat === true) {
      needs.childSeat = true;
    }
    if (raw.automatic === true) {
      needs.automatic = true;
    }
    if (raw.winter === true) {
      needs.winter = true;
    }
    const vehicleStyle: string = cleanText(raw.vehicle_style);
    if (vehicleStyle.length > 0) {
      needs.vehicleStyle = vehicleStyle;
    }
    const luggage: string = cleanText(raw.luggage);
    if (luggage.length > 0) {
      needs.luggage = luggage;
    }
    const destination: string = cleanText(raw.destination);
    if (destination.length > 0) {
      needs.destination = destination;
    }
    const country: string = cleanText(raw.cross_border_country);
    if (country.length > 0 && country.toLowerCase() !== 'germany') {
      needs.crossBorderCountry = country;
    }
    const pickupPlace: string = cleanText(raw.pickup_place);
    if (pickupPlace.length > 0) {
      needs.pickupPlace = pickupPlace;
    }
    const pickupTime: string = cleanText(raw.pickup_time);
    if (pickupTime.length > 0 && isValidIsoTimestamp(pickupTime)) {
      needs.pickupTime = pickupTime;
    }
    const returnTime: string = cleanText(raw.return_time);
    if (returnTime.length > 0 && isValidIsoTimestamp(returnTime)) {
      needs.returnTime = returnTime;
    }
  }

  // Transparent keyword rules (German + English). Also the fallback when the
  // local LLM is unavailable.
  private static extractWithRules(corpus: Corpus): TripNeeds {
    const needs: TripNeeds = new TripNeeds();
    const text: string = corpus.lines.join('\n');

    const explicitPax: number = firstMatchNumber(text,
      '(\\d+)\\s*(?:passengers?|passagiere?|travellers?|travelers?|guests?|people|persons?|friends?|pax|personen|gäste|freunde)\\b');
    const adultsCount: number = firstMatchNumber(text, '(\\d+)\\s*adults?\\b');
    const kidsCount: number = firstMatchNumber(text, '(\\d+)\\s*(?:kids?|children|kinder)\\b');
    const familySum: number = (adultsCount + kidsCount) < 10 ? (adultsCount + kidsCount) : 0;
    const helpersCount: number = firstMatchNumber(text, '(?:me\\s*\\+\\s*)?(\\d+)\\s*helpers?\\b');
    const helpersTotal: number = helpersCount > 0 && (helpersCount + 1) < 10 ? helpersCount + 1 : 0;
    const seatsCount: number = firstMatchNumber(text, '(\\d+)\\s*seats?\\b');
    needs.passengers = Math.max(explicitPax, familySum, helpersTotal, seatsCount);

    needs.childSeat = new RegExp('\\b(child|children|kid|kids|baby|toddler|kinder|kind|kindersitz)\\b', 'i')
      .test(text);
    const childSeatCount: number = firstMatchNumber(text, '(\\d+)\\s*(?:child\\s*seats?|kindersitze?)\\b');
    if (childSeatCount > 0) {
      needs.childSeat = true;
      needs.childSeatCount = childSeatCount;
    }
    needs.automatic = new RegExp('automatic|automatik|no manual', 'i').test(text);
    needs.winter = new RegExp('\\b(ski|snow|snowboards?|winter|chains|schnee)\\b', 'i').test(text);
    needs.vehicleStyle = extractVehicleStyle(text);

    const luggage: string[] = [];
    const luggageRe: RegExp = new RegExp(
      '(\\d+)\\s+((?:(?!(?:and|or|for|with|in|at|to|of|the|a|an|my|our|days?|nights?|adults?|kids?|guests?|people|friends?|seats?|child)\\b)[a-z]+\\s+)?(?:snowboards?|skis|suitcases?|bags?|moving\\s+boxes|boxes|bikes?|koffer))\\b',
      'gi'
    );
    let m: RegExpExecArray | null = luggageRe.exec(text);
    while (m !== null) {
      const item: string = `${m[1]} ${cleanText(m[2]).toLowerCase()}`;
      if (!luggage.includes(item)) {
        luggage.push(item);
      }
      m = luggageRe.exec(text);
    }
    if (new RegExp('\\bpax\\s+wardrobe\\b', 'i').test(text)) {
      luggage.push('PAX wardrobe');
    } else if (new RegExp('\\bwardrobe\\b', 'i').test(text)) {
      luggage.push('wardrobe');
    }
    if (new RegExp('\\bsofa\\b', 'i').test(text)) {
      luggage.push('sofa');
    }
    if (new RegExp('\\bstroller\\b|\\bbuggy\\b', 'i').test(text)) {
      luggage.push('stroller');
    }
    if (new RegExp('\\bcarry-?on\\b', 'i').test(text)) {
      luggage.push('carry-on');
    }
    needs.luggage = luggage.join(', ');

    for (const pair of COUNTRY_WORDS) {
      if (matchesCountryWord(text, pair[0])) {
        needs.crossBorderCountry = pair[1];
        break;
      }
    }

    needs.destination = extractDestination(text);

    const tripEvent: CalendarEventInput | null = selectTripEvent(corpus.events);
    needs.pickupPlace = extractPickupPlace(text, tripEvent, corpus.placeHint);
    if (tripEvent !== null) {
      needs.pickupTime = tripEvent.start_iso;
      needs.returnTime = tripEvent.end_iso;
    }
    needs.source = NEEDS_SOURCE_RULES;
    p2Info(TAG, `rules extracted: ${needs.toChips().join(' | ')}`);
    return needs;
  }
}
