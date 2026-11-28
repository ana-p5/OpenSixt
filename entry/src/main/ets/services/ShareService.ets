import { Want } from '@kit.AbilityKit';
import { uniformTypeDescriptor as utd } from '@kit.ArkData';
import { BusinessError } from '@kit.BasicServicesKit';
import { harmonyShare, systemShare } from '@kit.ShareKit';
import { CopilotRequest, KnockSharePayload, SharedItemInput } from '../common/Types';
import { ContextResult } from './ContextResult';
import { demoSharedItems } from './DemoFixtures';
import { p2Error, p2Info, p2Warn } from './P2Log';

const TAG: string = 'Share';
const ADDON_CO_DRIVER: string = 'AD';
const CAP_SYSTEM_SHARE: string = 'SystemCapability.Collaboration.SystemShare';
const CAP_HARMONY_SHARE: string = 'SystemCapability.Collaboration.HarmonyShare';

export type KnockCoDriverListener = (copilotReq: CopilotRequest) => void;
export type KnockPayloadProvider = () => KnockSharePayload | null;
type NativeKnockHandler = (target: harmonyShare.SharableTarget) => void;

function extractFirstUrl(text: string): string {
  const match: RegExpMatchArray | null = text.match(new RegExp('https?://[^\\s<>"\']+', 'i'));
  return match !== null && match.length > 0 ? match[0] : '';
}

function inferShareSource(title: string, text: string, url: string, recordUtd: string): string {
  const lowerUrl: string = url.toLowerCase();
  const lowerCombined: string = `${title} ${text}`.toLowerCase();
  if (lowerUrl.includes('instagram.com/reel') || lowerUrl.includes('tiktok.com') ||
    lowerUrl.includes('youtube.com/shorts') || lowerCombined.includes('reel')) {
    return 'reel';
  }
  if (lowerCombined.includes('subject:') || lowerCombined.includes('confirmation') ||
    lowerCombined.includes('itinerary') || lowerCombined.includes('booking') ||
    lowerCombined.includes('check-in') || lowerCombined.includes('flight')) {
    return 'mail';
  }
  if (url.length > 0 || recordUtd.includes('hyperlink')) {
    return 'browser';
  }
  return 'chat';
}

function tryParseKnockPayload(raw: string): KnockSharePayload | null {
  const trimmed: string = raw.trim();
  if (!trimmed.startsWith('{') || !trimmed.endsWith('}')) {
    return null;
  }
  try {
    const parsed: KnockSharePayload = JSON.parse(trimmed) as KnockSharePayload;
    if (parsed !== null && parsed !== undefined &&
      typeof parsed.action === 'string' && parsed.action === 'ADD_CO_DRIVER' &&
      typeof parsed.session_id === 'string') {
      return {
        session_id: parsed.session_id,
        action: parsed.action,
        trip_title: typeof parsed.trip_title === 'string' ? parsed.trip_title : '',
        car_title: typeof parsed.car_title === 'string' ? parsed.car_title : '',
        split_estimate: typeof parsed.split_estimate === 'string' ? parsed.split_estimate : ''
      };
    }
  } catch (_e) {
    // Not a KnockSharePayload JSON string.
  }
  return null;
}

// Handles incoming HarmonyOS Share Wants (-> SenseRequest.shared_items) and
// Knock-to-Share co-driver taps (@kit.ShareKit -> POST /v1/copilot add_addon_code:"AD").
export class ShareService {
  private static items: SharedItemInput[] = [];
  private static simulated: boolean = false;
  private static knockListener: KnockCoDriverListener | null = null;
  private static payloadProvider: KnockPayloadProvider | null = null;
  private static nativeKnockHandler: NativeKnockHandler | null = null;

  // Builds the contract CopilotRequest for adding an Additional Driver ("AD").
  static buildCoDriverRequest(sessionId: string): CopilotRequest {
    return {
      session_id: sessionId,
      message: '',
      swap_offer_id: '',
      add_addon_code: ADDON_CO_DRIVER,
      remove_addon_code: '',
      protection_id: '',
      mileage_plan_number: ''
    };
  }

  // Handoff contract helper: parses incoming Want into SharedItemInput[].
  static async parseIncomingWant(want: Want): Promise<SharedItemInput[]> {
    const res: ContextResult<SharedItemInput[]> = await ShareService.handleWant(want);
    return res.value;
  }

  // Extracts shared records from an incoming UIAbility Want via @kit.ShareKit systemShare.
  static async handleWant(want: Want): Promise<ContextResult<SharedItemInput[]>> {
    const action: string = want.action ?? '';
    const extracted: SharedItemInput[] = [];

    if (canIUse(CAP_SYSTEM_SHARE)) {
      try {
        const sharedData: systemShare.SharedData = await systemShare.getSharedData(want);
        const records: systemShare.SharedRecord[] = sharedData.getRecords();
        for (const rec of records) {
          const content: string = rec.content !== undefined ? rec.content.trim() : '';
          const title: string = rec.title !== undefined ? rec.title.trim() : '';
          const desc: string = rec.description !== undefined ? rec.description.trim() : '';
          const recUri: string = rec.uri !== undefined ? rec.uri.trim() : '';
          const recUtd: string = rec.utd !== undefined ? rec.utd : '';

          // Check if the shared payload is an incoming Knock-to-Share co-driver invitation.
          const knockPayload: KnockSharePayload | null = tryParseKnockPayload(content);
          if (knockPayload !== null) {
            const knockItem: SharedItemInput = {
              source: 'knock_share',
              title: knockPayload.trip_title.length > 0 ? knockPayload.trip_title : 'SIXT Co-Driver Invite',
              text: `${knockPayload.car_title} · ${knockPayload.split_estimate}`.trim(),
              url: ''
            };
            extracted.push(knockItem);
            const listener: KnockCoDriverListener | null = ShareService.knockListener;
            if (listener !== null) {
              listener(ShareService.buildCoDriverRequest(knockPayload.session_id));
            }
            continue;
          }

          const combinedText: string = content.length > 0
            ? (desc.length > 0 && desc !== content ? `${content}\n${desc}` : content)
            : desc;
          let url: string = '';
          if (recUtd.includes('hyperlink') && content.startsWith('http')) {
            url = content;
          } else {
            url = extractFirstUrl(combinedText);
            if (url.length === 0 && recUri.startsWith('http')) {
              url = recUri;
            }
          }

          if (title.length === 0 && combinedText.length === 0 && url.length === 0) {
            continue;
          }

          const item: SharedItemInput = {
            source: inferShareSource(title, combinedText, url, recUtd),
            title: title.length > 0 ? title : (url.length > 0 ? 'Shared link' : 'Shared trip note'),
            text: combinedText,
            url: url
          };
          extracted.push(item);
        }
      } catch (err) {
        const bizErr: BusinessError = err as BusinessError;
        // Normal app launches without Share data throw here; treat as benign.
        if (action === 'ohos.want.action.sendData') {
          p2Warn(TAG, `getSharedData failed on sendData Want: code=${bizErr.code} msg=${bizErr.message}`);
        }
      }
    }

    // Fallback: direct HTTP/HTTPS Want URI (e.g., browser handoff or App Link).
    if (extracted.length === 0 && want.uri !== undefined && want.uri.startsWith('http')) {
      extracted.push({
        source: inferShareSource('', '', want.uri, 'general.hyperlink'),
        title: 'Shared link',
        text: want.uri,
        url: want.uri
      });
    }

    if (extracted.length > 0) {
      ShareService.items = ShareService.items.concat(extracted);
      ShareService.simulated = false;
      p2Info(TAG, `handleWant captured ${extracted.length} REAL shared item(s)`);
      return new ContextResult<SharedItemInput[]>(extracted, false, `${extracted.length} shared item(s)`);
    }

    return new ContextResult<SharedItemInput[]>([], false, 'no share payload in Want');
  }

  // Registers Knock-to-Share listener via @kit.ShareKit harmonyShare('knockShare').
  // When two phones knock, shares KnockSharePayload and fires onKnock with CopilotRequest(add_addon_code:"AD").
  // Returns true if the native hardware listener is active; false if only simulateKnockShare() is available.
  static registerKnockShare(
    onKnock: KnockCoDriverListener,
    payloadProvider?: KnockPayloadProvider
  ): boolean {
    ShareService.knockListener = onKnock;
    ShareService.payloadProvider = payloadProvider !== undefined ? payloadProvider : null;

    if (!canIUse(CAP_HARMONY_SHARE)) {
      p2Warn(TAG, 'HarmonyShare capability unavailable on this target; use simulateKnockShare()');
      return false;
    }

    try {
      if (ShareService.nativeKnockHandler !== null) {
        harmonyShare.off('knockShare', ShareService.nativeKnockHandler);
        ShareService.nativeKnockHandler = null;
      }

      const handler: NativeKnockHandler = (target: harmonyShare.SharableTarget): void => {
        const provider: KnockPayloadProvider | null = ShareService.payloadProvider;
        const payload: KnockSharePayload | null = provider !== null ? provider() : null;
        const sessionId: string = payload !== null ? payload.session_id : '';
        const outgoing: KnockSharePayload = payload !== null ? payload : {
          session_id: sessionId,
          action: 'ADD_CO_DRIVER',
          trip_title: 'SIXT Sixth Sense Trip',
          car_title: 'Staged SIXT Vehicle',
          split_estimate: ''
        };

        try {
          const shareData: systemShare.SharedData = new systemShare.SharedData({
            utd: utd.UniformDataType.PLAIN_TEXT,
            content: JSON.stringify(outgoing),
            title: outgoing.trip_title.length > 0 ? outgoing.trip_title : 'Join as SIXT Co-Driver',
            description: `${outgoing.car_title} · ${outgoing.split_estimate}`.trim()
          });
          target.share(shareData)
            .then(() => {
              p2Info(TAG, `REAL knockShare payload sent for session=${outgoing.session_id}`);
            })
            .catch((shareErr: BusinessError) => {
              p2Warn(TAG, `knockShare target.share failed: code=${shareErr.code} msg=${shareErr.message}`);
            });
        } catch (buildErr) {
          const bizErr: BusinessError = buildErr as BusinessError;
          p2Error(TAG, `knockShare SharedData failed: code=${bizErr.code} msg=${bizErr.message}`);
        }

        const listener: KnockCoDriverListener | null = ShareService.knockListener;
        if (listener !== null) {
          listener(ShareService.buildCoDriverRequest(outgoing.session_id));
        }
      };

      harmonyShare.on('knockShare', handler);
      ShareService.nativeKnockHandler = handler;
      p2Info(TAG, 'REAL harmonyShare knockShare listener registered');
      return true;
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Warn(TAG, `harmonyShare.on('knockShare') failed (code=${bizErr.code}); use simulateKnockShare()`);
      return false;
    }
  }

  static unregisterKnockShare(): void {
    if (ShareService.nativeKnockHandler !== null && canIUse(CAP_HARMONY_SHARE)) {
      try {
        harmonyShare.off('knockShare', ShareService.nativeKnockHandler);
      } catch (err) {
        const bizErr: BusinessError = err as BusinessError;
        p2Warn(TAG, `harmonyShare.off failed: code=${bizErr.code} msg=${bizErr.message}`);
      }
    }
    ShareService.nativeKnockHandler = null;
    ShareService.knockListener = null;
    ShareService.payloadProvider = null;
  }

  // SIMULATED: triggers the same co-driver flow as a real two-phone Knock-to-Share tap.
  static simulateKnockShare(sessionId: string = ''): CopilotRequest {
    const provider: KnockPayloadProvider | null = ShareService.payloadProvider;
    const provided: KnockSharePayload | null = provider !== null ? provider() : null;
    const effectiveSessionId: string = sessionId.length > 0
      ? sessionId
      : (provided !== null ? provided.session_id : '');
    const req: CopilotRequest = ShareService.buildCoDriverRequest(effectiveSessionId);
    p2Warn(TAG, `SIMULATED knockShare fired (session=${effectiveSessionId}, add_addon_code=${req.add_addon_code})`);
    const listener: KnockCoDriverListener | null = ShareService.knockListener;
    if (listener !== null) {
      listener(req);
    }
    return req;
  }

  static pending(): SharedItemInput[] {
    return ShareService.items.slice();
  }

  static pendingIsSimulated(): boolean {
    return ShareService.simulated;
  }

  // SIMULATED: adds demo shared items (default: the ski demo booking; test profiles pass their own).
  static injectDemoShare(items: SharedItemInput[] = demoSharedItems()): void {
    p2Warn(TAG, 'SIMULATED shared item added');
    ShareService.items = ShareService.items.concat(items);
    ShareService.simulated = true;
  }

  static clear(): void {
    ShareService.items = [];
    ShareService.simulated = false;
  }
}
