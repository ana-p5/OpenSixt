import { BusinessError } from '@kit.BasicServicesKit';
import { localChatModel } from '@kit.DataAugmentationKit';
import { CalendarEventInput, SenseRequest, SharedItemInput } from '../common/Types';
import { p2Error, p2Info, p2Warn } from './P2Log';

const TAG: string = 'Needs';
const LLM_SYSCAP: string = 'SystemCapability.DataAugmentation.LocalChatModel';
const LLM_TIMEOUT_MS: number = 45000;
const MAX_PROMPT_CHARS: number = 3000;

export const NEEDS_SOURCE_LLM: string = 'local-llm';
export const NEEDS_SOURCE_RULES: string = 'rules';

// Trip needs extracted ON THE DEVICE. Only these (as plain text lines) are sent
// to the backend; raw calendar entries, photo text and shared items stay local.
export class TripNeeds {
  passengers: number = 0; // 0 = unknown
  childSeat: boolean = false;
  automatic: boolean = false;
  winter: boolean = false;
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
      lines.push(`Passengers: ${this.passengers}`);
    }
    if (this.childSeat) {
      lines.push('Child seat needed');
    }
    if (this.automatic) {
      lines.push('Transmission: automatic only');
    }
    if (this.winter) {
      lines.push('Winter conditions: snow, winter tyres');
    }
    if (this.luggage.length > 0) {
      lines.push(`Luggage: ${this.luggage}`);
    }
    if (this.destination.length > 0) {
      lines.push(`Destination: ${this.destination}`);
    }
    if (this.crossBorderCountry.length > 0) {
      lines.push(`Cross-border: ${this.crossBorderCountry}`);
    }
    if (this.pickupPlace.length > 0 || this.pickupTime.length > 0) {
      lines.push(`Pickup: ${this.pickupPlace} ${this.pickupTime}`.trim());
    }
    if (this.returnTime.length > 0) {
      lines.push(`Return: ${this.returnTime}`);
    }
    return lines;
  }

  // Short labels for UI chips.
  toChips(): string[] {
    const chips: string[] = [];
    if (this.passengers > 0) {
      chips.push(`${this.passengers} people`);
    }
    if (this.childSeat) {
      chips.push('Child seat');
    }
    if (this.automatic) {
      chips.push('Automatic');
    }
    if (this.winter) {
      chips.push('Winter');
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

// Shape the local LLM is asked to answer with.
interface RawNeeds {
  passengers?: number;
  child_seat?: boolean;
  automatic?: boolean;
  winter?: boolean;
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
  ['italy', 'Italy'], ['italia', 'Italy'], ['como', 'Italy'],
  ['switzerland', 'Switzerland'], ['schweiz', 'Switzerland'],
  ['france', 'France'], ['czech', 'Czech Republic']
];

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
      '"winter": true or false, "luggage": "short text", "destination": "place", ' +
      '"cross_border_country": "country name or empty", "pickup_place": "place", ' +
      '"pickup_time": "date and time", "return_time": "date and time"}\n' +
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

  // LLM values win where it gave one; rule values remain as the fallback.
  private static overlay(needs: TripNeeds, raw: RawNeeds): void {
    if (typeof raw.passengers === 'number' && raw.passengers > 0 && raw.passengers < 10) {
      needs.passengers = Math.round(raw.passengers);
    }
    if (typeof raw.child_seat === 'boolean') {
      needs.childSeat = raw.child_seat;
    }
    if (typeof raw.automatic === 'boolean') {
      needs.automatic = raw.automatic;
    }
    if (typeof raw.winter === 'boolean') {
      needs.winter = raw.winter;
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
    if (pickupTime.length > 0) {
      needs.pickupTime = pickupTime;
    }
    const returnTime: string = cleanText(raw.return_time);
    if (returnTime.length > 0) {
      needs.returnTime = returnTime;
    }
  }

  // Transparent keyword rules (German + English). Also the fallback when the
  // local LLM is unavailable.
  private static extractWithRules(corpus: Corpus): TripNeeds {
    const needs: TripNeeds = new TripNeeds();
    const text: string = corpus.lines.join('\n');
    const lower: string = text.toLowerCase();

    needs.passengers = firstMatchNumber(text,
      '(\\d+)\\s*(?:travellers|travelers|guests|people|persons|friends|pax|adults|personen|gäste|freunde)');
    needs.childSeat = new RegExp('\\b(child|children|kid|kids|baby|toddler|kinder|kind|kindersitz)\\b', 'i')
      .test(text);
    needs.automatic = new RegExp('automatic|automatik|no manual', 'i').test(text);
    needs.winter = new RegExp('\\b(ski|snow|snowboards?|winter|chains|schnee)\\b', 'i').test(text);

    const luggage: string[] = [];
    const luggageRe: RegExp = new RegExp('(\\d+)\\s*(snowboards?|skis|suitcases?|bags|bikes?|koffer)', 'gi');
    let m: RegExpExecArray | null = luggageRe.exec(text);
    while (m !== null) {
      const item: string = `${m[1]} ${m[2].toLowerCase()}`;
      if (!luggage.includes(item)) {
        luggage.push(item);
      }
      m = luggageRe.exec(text);
    }
    needs.luggage = luggage.join(', ');

    for (const pair of COUNTRY_WORDS) {
      if (lower.includes(pair[0])) {
        needs.crossBorderCountry = pair[1];
        break;
      }
    }

    const destMatch: RegExpExecArray | null =
      new RegExp('(?:chalet|hotel|apartment|airbnb)\\s+(?:in\\s+)?([A-ZÄÖÜ][\\w.\\- ]{2,40})', 'i').exec(text);
    if (destMatch !== null) {
      needs.destination = cleanText(destMatch[1].split('|')[0]);
    }

    if (new RegExp('munich airport|\\bmuc\\b|flughafen münchen', 'i').test(text)) {
      needs.pickupPlace = 'Munich Airport (MUC)';
    } else if (corpus.placeHint.length > 0) {
      needs.pickupPlace = corpus.placeHint;
    }
    if (corpus.events.length > 0) {
      needs.pickupTime = corpus.events[0].start_iso;
      needs.returnTime = corpus.events[0].end_iso;
    }
    needs.source = NEEDS_SOURCE_RULES;
    p2Info(TAG, `rules extracted: ${needs.toChips().join(' | ')}`);
    return needs;
  }
}
