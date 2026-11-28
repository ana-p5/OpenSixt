import { common } from '@kit.AbilityKit';
import { formBindingData, formInfo, formProvider } from '@kit.FormKit';
import { preferences } from '@kit.ArkData';
import { http } from '@kit.NetworkKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BackendConfig } from '../common/BackendConfig';
import { TripApi, TripApiError } from '../common/TripApi';
import { SearchRequestProvider } from './SearchRequestProvider';
import { ConfigOption, LiveViewData, TripState } from '../common/Types';
import { CalendarService } from '../services/CalendarService';
import { PermissionService } from '../services/PermissionService';
import { LiveViewService } from './LiveViewService';

const DOMAIN = 0x0002;
const TAG = 'SixthSenseWidget';
const PREFS_NAME = 'sixth_sense_widget';
const KEY_SESSION_ID = 'session_id';
const KEY_FORM_IDS = 'form_ids';
const KEY_LIVE_FORM_IDS = 'live_form_ids';
const KEY_LAST_VIEW = 'last_view';
const KEY_MOCK_STATUS = 'mock_status';
const KEY_MOCK_SWAPPED = 'mock_swapped';
const KEY_SEARCH_STATE = 'search_state';
const KEY_SEARCH_STARTED = 'search_started';
const KEY_SEARCH_ERROR = 'search_error';
// SIMULATED ride state: the backend has no unlock / start-ride / end-ride endpoint yet
// (digital_key.locked never changes), so these flags live on the device.
const KEY_DEMO_RIDE_ENDED = 'demo_ride_ended';
// Shared with the app's Unlock/Lock button (simulated key: the backend has no unlock endpoint).
const KEY_KEY_UNLOCKED = 'key_unlocked';

// One Tap search states shown on the widget.
export const SEARCH_IDLE = 'idle';
export const SEARCH_RUNNING = 'searching';
export const SEARCH_FOUND = 'found';
export const SEARCH_ERROR = 'error';
// The found trip is over (return time passed, booking cancelled, or demo "End ride").
export const SEARCH_ENDED = 'ended';
// A search still "running" after this long was interrupted (e.g. process killed).
const SEARCH_TIMEOUT_MS = 60000;

// Agent stages shown on the One Tap widget while POST /v1/sense runs.
// ANIMATION ONLY: the backend answers in one request and reports no live progress, so these
// rotate on a timer. The real AI evidence (sources used, reasoning) is shown after the result.
const AGENT_STAGES: string[] = [
  'Reading your AI memory…',
  'Checking your calendar…',
  'Weather and route…',
  'Comparing SIXT offers…',
  'Picking your car…'
];
const AGENT_STAGE_MS = 1600;

export const ACTION_CONFIRM = 'confirm';
export const ACTION_SWAP = 'swap';
export const ACTION_REFRESH = 'refresh';
export const ACTION_ANIMATE = 'animate';
export const ACTION_SEARCH = 'search';
export const ACTION_RESET = 'reset';
export const ACTION_START_RIDE = 'startride';
export const ACTION_END_RIDE = 'endride';
export const ACTION_UNLOCK = 'unlock';
export const ACTION_LOCK = 'lock';

// Form names from form_config.json
export const FORM_INTERACTIVE = 'SixthSenseKey';

// API 20 interactive widget ("break-out-of-frame") animation duration, max 3500 ms.
export const OVERFLOW_DURATION_MS = 3000;

// Flat view model bound to the widget pages through LocalStorageProp names.
export class WidgetView {
  hasTrip: boolean = false;
  sessionId: string = '';
  status: string = '';
  badge: string = '';
  carTitle: string = '';
  carSubtitle: string = '';
  totalPrice: string = '';
  pickupSummary: string = '';
  pickupAt: string = '';
  returnAt: string = '';
  dateRange: string = '';
  primaryCta: string = '';
  upgradeHint: string = '';
  swapOfferId: string = '';
  tripTitle: string = '';
  weatherLabel: string = '';
  routeLabel: string = '';
  addonsLabel: string = '';
  bayHint: string = '';
  isWinter: boolean = false;
  searchState: string = SEARCH_IDLE;
  // '' or 'unlocked' (simulated digital key, shared with the app's Unlock/Lock button)
  ridePhase: string = '';
  rideLeft: string = '';
  agentStage: string = '';
  // Backend TripState.live_view (staged / confirmed / self-healed texts)
  liveActive: boolean = false;
  liveCapsule: string = '';
  liveTitle: string = '';
  liveSubtitle: string = '';
  liveBanner: string = '';
  liveProgress: number = 0;
  aiSignals: string = '';
  aiReason: string = '';
  isMock: boolean = false;
  message: string = '';
  busy: boolean = false;
  // Remote car photo URL (kept in the cached view so every redraw can show the photo again).
  carImageUrl: string = '';
  // Quiet note under "Get my car" (same as the app's, e.g. "Booking cancelled").
  note: string = '';
  imgName: string = '';
  formImages: Record<string, number> = {};
}

function copyView(src: WidgetView, dst: WidgetView): void {
  dst.hasTrip = src.hasTrip ?? false;
  dst.sessionId = src.sessionId ?? '';
  dst.status = src.status ?? '';
  dst.badge = src.badge ?? '';
  dst.carTitle = src.carTitle ?? '';
  dst.carSubtitle = src.carSubtitle ?? '';
  dst.totalPrice = src.totalPrice ?? '';
  dst.pickupSummary = src.pickupSummary ?? '';
  dst.pickupAt = src.pickupAt ?? '';
  dst.returnAt = src.returnAt ?? '';
  dst.dateRange = src.dateRange ?? '';
  dst.primaryCta = src.primaryCta ?? '';
  dst.upgradeHint = src.upgradeHint ?? '';
  dst.swapOfferId = src.swapOfferId ?? '';
  dst.tripTitle = src.tripTitle ?? '';
  dst.weatherLabel = src.weatherLabel ?? '';
  dst.routeLabel = src.routeLabel ?? '';
  dst.addonsLabel = src.addonsLabel ?? '';
  dst.bayHint = src.bayHint ?? '';
  dst.isWinter = src.isWinter ?? false;
  dst.searchState = src.searchState ?? SEARCH_IDLE;
  dst.aiSignals = src.aiSignals ?? '';
  dst.liveActive = src.liveActive ?? false;
  dst.liveCapsule = src.liveCapsule ?? '';
  dst.liveTitle = src.liveTitle ?? '';
  dst.liveSubtitle = src.liveSubtitle ?? '';
  dst.liveBanner = src.liveBanner ?? '';
  dst.liveProgress = src.liveProgress ?? 0;
  dst.aiReason = src.aiReason ?? '';
  dst.isMock = src.isMock ?? false;
  dst.message = src.message ?? '';
  dst.carImageUrl = src.carImageUrl ?? '';
  dst.note = src.note ?? '';
}

// ---------------------------------------------------------------
// Session store (shared with the main app: see WidgetUpdater.pushTripToWidget)
// ---------------------------------------------------------------
export class TripSessionStore {
  static read(ctx: common.Context, key: string, fallback: preferences.ValueType): preferences.ValueType {
    try {
      // The app and widget processes each cache preferences; reload to see the other's writes.
      preferences.removePreferencesFromCacheSync(ctx, { name: PREFS_NAME });
      return preferences.getPreferencesSync(ctx, { name: PREFS_NAME }).getSync(key, fallback);
    } catch (err) {
      hilog.error(DOMAIN, TAG, 'prefs read %{public}s failed: %{public}s', key, JSON.stringify(err));
      return fallback;
    }
  }

  static write(ctx: common.Context, key: string, value: preferences.ValueType): void {
    try {
      // Reload before flushing so this process never overwrites keys written by the other process.
      preferences.removePreferencesFromCacheSync(ctx, { name: PREFS_NAME });
      const p = preferences.getPreferencesSync(ctx, { name: PREFS_NAME });
      p.putSync(key, value);
      p.flushSync();
    } catch (err) {
      hilog.error(DOMAIN, TAG, 'prefs write %{public}s failed: %{public}s', key, JSON.stringify(err));
    }
  }

  static getString(ctx: common.Context, key: string, fallback: string): string {
    return TripSessionStore.read(ctx, key, fallback) as string;
  }

  static getBool(ctx: common.Context, key: string, fallback: boolean): boolean {
    return TripSessionStore.read(ctx, key, fallback) as boolean;
  }

  static getSessionId(ctx: common.Context, config: BackendConfig): string {
    // Only the session the app or widget actually created; a stale demo_session_id from
    // backend.json would resurrect a trip the user already cleared.
    return TripSessionStore.getString(ctx, KEY_SESSION_ID, '');
  }

  static setSessionId(ctx: common.Context, sessionId: string): void {
    TripSessionStore.write(ctx, KEY_SESSION_ID, sessionId);
  }

  private static getIds(ctx: common.Context, key: string): string[] {
    const empty: string[] = [];
    return TripSessionStore.read(ctx, key, empty) as string[];
  }

  static getFormIds(ctx: common.Context): string[] {
    return TripSessionStore.getIds(ctx, KEY_FORM_IDS);
  }

  static getLiveFormIds(ctx: common.Context): string[] {
    return TripSessionStore.getIds(ctx, KEY_LIVE_FORM_IDS);
  }

  static addFormId(ctx: common.Context, formId: string, formName: string = ''): void {
    if (formId.length === 0) {
      return;
    }
    const ids = TripSessionStore.getFormIds(ctx);
    if (!ids.includes(formId)) {
      ids.push(formId);
      TripSessionStore.write(ctx, KEY_FORM_IDS, ids);
    }
    if (formName === FORM_INTERACTIVE) {
      const live = TripSessionStore.getLiveFormIds(ctx);
      if (!live.includes(formId)) {
        live.push(formId);
        TripSessionStore.write(ctx, KEY_LIVE_FORM_IDS, live);
      }
    }
  }

  static removeFormId(ctx: common.Context, formId: string): void {
    TripSessionStore.write(ctx, KEY_FORM_IDS,
      TripSessionStore.getFormIds(ctx).filter((id: string) => id !== formId));
    TripSessionStore.write(ctx, KEY_LIVE_FORM_IDS,
      TripSessionStore.getLiveFormIds(ctx).filter((id: string) => id !== formId));
  }
}

// Image URLs that already failed in this process (e.g. HTTP 404), so we don't retry per widget.
const failedImageUrls: Set<string> = new Set<string>();
// FormKit error: the form id no longer exists (widget removed from the home screen).
const ERR_FORM_NOT_EXIST = 16501001;

export class WidgetController {
  // Last rendered view (without images) so a newly added widget shows something instantly.
  static cachedView(ctx: common.Context): WidgetView {
    const view = new WidgetView();
    try {
      const json = TripSessionStore.getString(ctx, KEY_LAST_VIEW, '');
      if (json.length > 0) {
        copyView(JSON.parse(json) as WidgetView, view);
      }
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'Cached view unreadable: %{public}s', JSON.stringify(err));
    }
    view.searchState = WidgetController.searchState(ctx);
    if (!view.hasTrip && view.message.length === 0) {
      view.message = 'Loading trip…';
    }
    return view;
  }

  static toBindingData(view: WidgetView): formBindingData.FormBindingData {
    return formBindingData.createFormBindingData(view);
  }

  // Fetch the trip (GET /v1/trip/{session_id}) and push it to one widget.
  static async refresh(ctx: common.Context, formId: string): Promise<void> {
    const view = await WidgetController.loadView(ctx);
    await WidgetController.push(ctx, formId, view);
  }

  // Fetch the trip and refresh every widget instance.
  static async refreshAll(ctx: common.Context): Promise<void> {
    const view = await WidgetController.loadView(ctx);
    await WidgetController.pushAll(ctx, view);
  }

  // Render an already-known TripState on every widget (no network call except the car image).
  static async pushTrip(ctx: common.Context, trip: TripState): Promise<void> {
    const state = WidgetController.searchState(ctx);
    const newSession = trip.session_id !== TripSessionStore.getString(ctx, KEY_SESSION_ID, '');
    if (newSession || (trip.status !== 'cancelled' && state !== SEARCH_FOUND && state !== SEARCH_ENDED)) {
      // A trip from the app: One Tap shows it as found (not as a finished ride).
      TripSessionStore.write(ctx, KEY_SEARCH_STATE, SEARCH_FOUND);
      TripSessionStore.write(ctx, KEY_DEMO_RIDE_ENDED, false);
      TripSessionStore.write(ctx, KEY_KEY_UNLOCKED, false);
    }
    TripSessionStore.setSessionId(ctx, trip.session_id);
    await WidgetController.pushAll(ctx, WidgetController.fromTrip(trip));
  }

  // Handle a postCardAction 'message' event from a widget page.
  static async handleAction(ctx: common.Context, formId: string, action: string): Promise<void> {
    if (action === ACTION_REFRESH) {
      await WidgetController.refresh(ctx, formId);
      return;
    }
    if (action === ACTION_START_RIDE || action === ACTION_UNLOCK) {
      await WidgetController.setKeyUnlocked(ctx, true);
      return;
    }
    if (action === ACTION_LOCK) {
      await WidgetController.setKeyUnlocked(ctx, false);
      return;
    }
    if (action === ACTION_END_RIDE) {
      await WidgetController.endRideDemo(ctx);
      return;
    }
    if (action === ACTION_RESET) {
      await WidgetController.resetSearch(ctx);
      return;
    }
    if (action === ACTION_SEARCH) {
      await WidgetController.startSearch(ctx);
      return;
    }
    if (action === ACTION_ANIMATE) {
      await WidgetController.requestOverflow(formId);
      return;
    }
    if (action !== ACTION_CONFIRM && action !== ACTION_SWAP) {
      hilog.warn(DOMAIN, TAG, 'Ignoring unknown widget action "%{public}s"', action);
      return;
    }
    const busyView = WidgetController.cachedView(ctx);
    busyView.busy = true;
    await WidgetController.push(ctx, formId, busyView, false);

    const config = BackendConfig.load(ctx);
    if (config.useMock) {
      if (action === ACTION_CONFIRM) {
        TripSessionStore.write(ctx, KEY_MOCK_STATUS, 'confirmed');
      } else {
        TripSessionStore.write(ctx, KEY_MOCK_SWAPPED, true);
      }
      await WidgetController.refreshAll(ctx);
      if (action === ACTION_CONFIRM) {
        await WidgetController.animateLiveForms(ctx);
      }
      return;
    }

    const sessionId = TripSessionStore.getSessionId(ctx, config);
    const api = new TripApi(config.baseUrl);
    let view: WidgetView;
    let confirmed = false;
    let confirmedTrip: TripState | null = null;
    try {
      let trip: TripState;
      if (action === ACTION_SWAP) {
        trip = await api.swap(sessionId, busyView.swapOfferId);
      } else {
        trip = await api.confirm(sessionId);
        confirmed = true;
        confirmedTrip = trip;
      }
      view = WidgetController.fromTrip(trip);
    } catch (err) {
      hilog.error(DOMAIN, TAG, 'Action %{public}s failed: %{public}s', action, JSON.stringify(err));
      view = WidgetController.cachedView(ctx);
      view.message = `${action === ACTION_SWAP ? 'Swap' : 'Confirm'} failed: ${WidgetController.errorText(err as Error)}`;
    }
    if (confirmed && confirmedTrip !== null &&
      confirmedTrip.calendar_writeback !== undefined &&
      confirmedTrip.calendar_writeback !== null &&
      confirmedTrip.calendar_writeback.title.trim().length > 0 &&
      PermissionService.isGranted('ohos.permission.WRITE_CALENDAR')) {
      try {
        await CalendarService.writeBack(ctx, confirmedTrip.calendar_writeback);
      } catch (calErr) {
        hilog.warn(DOMAIN, TAG, 'Widget calendar writeback failed: %{public}s', JSON.stringify(calErr));
      }
    }
    await WidgetController.pushAll(ctx, view);
    if (confirmed) {
      await WidgetController.animateLiveForms(ctx);
    }
  }

  // One Tap: POST /v1/sense from the widget, showing searching -> found / error on every widget.
  static async startSearch(ctx: common.Context): Promise<void> {
    if (WidgetController.searchState(ctx) === SEARCH_RUNNING) {
      return;
    }
    TripSessionStore.write(ctx, KEY_SEARCH_STATE, SEARCH_RUNNING);
    TripSessionStore.write(ctx, KEY_DEMO_RIDE_ENDED, false);
    TripSessionStore.write(ctx, KEY_KEY_UNLOCKED, false);
    TripSessionStore.write(ctx, KEY_SEARCH_STARTED, Date.now());
    TripSessionStore.write(ctx, KEY_SEARCH_ERROR, '');
    const searching = WidgetController.cachedView(ctx);
    searching.message = '';
    searching.agentStage = AGENT_STAGES[0];
    await WidgetController.pushAll(ctx, searching, false);
    let stage = 0;
    const ticker = setInterval(() => {
      stage = Math.min(stage + 1, AGENT_STAGES.length - 1);
      searching.agentStage = AGENT_STAGES[stage];
      WidgetController.pushAll(ctx, searching, false);
    }, AGENT_STAGE_MS);

    const config = BackendConfig.load(ctx);
    const started = Date.now();
    try {
      let view: WidgetView;
      if (config.useMock) {
        // MOCK: no backend configured; pretend the agent searched for a moment.
        await new Promise<void>((resolve: () => void) => setTimeout(resolve, 2500));
        TripSessionStore.write(ctx, KEY_MOCK_STATUS, 'staged');
        TripSessionStore.write(ctx, KEY_MOCK_SWAPPED, false);
        view = WidgetController.mockView(ctx);
      } else {
        const request = await SearchRequestProvider.build(ctx, config.fastMock);
        const trip = await new TripApi(config.baseUrl).sense(request);
        TripSessionStore.setSessionId(ctx, trip.session_id);
        view = WidgetController.fromTrip(trip);
      }
      clearInterval(ticker);
      TripSessionStore.write(ctx, KEY_SEARCH_STATE, SEARCH_FOUND);
      hilog.info(DOMAIN, TAG, 'One Tap search found %{public}s in %{public}d ms', view.carTitle, Date.now() - started);
      await WidgetController.pushAll(ctx, view);
    } catch (err) {
      clearInterval(ticker);
      const text = WidgetController.errorText(err as Error);
      hilog.error(DOMAIN, TAG, 'One Tap search failed after %{public}d ms: %{public}s', Date.now() - started, text);
      TripSessionStore.write(ctx, KEY_SEARCH_STATE, SEARCH_ERROR);
      TripSessionStore.write(ctx, KEY_SEARCH_ERROR, text);
      const failed = WidgetController.cachedView(ctx);
      await WidgetController.pushAll(ctx, failed, false);
    }
  }

  // Demo helper: put One Tap back to "Find my car" (does not touch the backend trip).
  static async resetSearch(ctx: common.Context): Promise<void> {
    TripSessionStore.write(ctx, KEY_SEARCH_STATE, SEARCH_IDLE);
    TripSessionStore.write(ctx, KEY_DEMO_RIDE_ENDED, false);
    TripSessionStore.write(ctx, KEY_KEY_UNLOCKED, false);
    TripSessionStore.write(ctx, KEY_SEARCH_ERROR, '');
    await WidgetController.pushAll(ctx, WidgetController.cachedView(ctx), false);
  }

  // The app started "Get my car": show "Finding your car…" on the widgets and Live View.
  static async markSearching(ctx: common.Context): Promise<void> {
    TripSessionStore.write(ctx, KEY_SEARCH_STATE, SEARCH_RUNNING);
    TripSessionStore.write(ctx, KEY_SEARCH_STARTED, Date.now());
    TripSessionStore.write(ctx, KEY_SEARCH_ERROR, '');
    TripSessionStore.write(ctx, KEY_KEY_UNLOCKED, false);
    TripSessionStore.write(ctx, KEY_DEMO_RIDE_ENDED, false);
    const searching = new WidgetView();
    searching.agentStage = AGENT_STAGES[0];
    await WidgetController.pushAll(ctx, searching, false);
  }

  // The app's search failed: widgets show "Try again" with the same message.
  static async markSearchFailed(ctx: common.Context, message: string): Promise<void> {
    TripSessionStore.write(ctx, KEY_SEARCH_STATE, SEARCH_ERROR);
    TripSessionStore.write(ctx, KEY_SEARCH_ERROR, message);
    await WidgetController.pushAll(ctx, WidgetController.cachedView(ctx), false);
  }

  // App "Start over" / cancelled booking: forget the trip everywhere and show "Get my car".
  // The optional note is shown under "Get my car" (like the app's quiet note).
  static async clearTrip(ctx: common.Context, note: string = ''): Promise<void> {
    TripSessionStore.setSessionId(ctx, '');
    TripSessionStore.write(ctx, KEY_SEARCH_STATE, SEARCH_IDLE);
    TripSessionStore.write(ctx, KEY_SEARCH_ERROR, '');
    TripSessionStore.write(ctx, KEY_KEY_UNLOCKED, false);
    TripSessionStore.write(ctx, KEY_DEMO_RIDE_ENDED, false);
    TripSessionStore.write(ctx, KEY_LAST_VIEW, '');
    const idle = new WidgetView();
    idle.note = note;
    TripSessionStore.write(ctx, KEY_LAST_VIEW, JSON.stringify(idle));
    await WidgetController.pushAll(ctx, idle, false);
    await LiveViewService.stopLiveView(ctx);
  }

  // SIMULATED digital key, shared by the app's Unlock/Lock button and the widget.
  static isKeyUnlocked(ctx: common.Context): boolean {
    return TripSessionStore.getBool(ctx, KEY_KEY_UNLOCKED, false);
  }

  static async setKeyUnlocked(ctx: common.Context, unlocked: boolean): Promise<void> {
    TripSessionStore.write(ctx, KEY_KEY_UNLOCKED, unlocked);
    TripSessionStore.write(ctx, KEY_DEMO_RIDE_ENDED, false);
    await WidgetController.pushAll(ctx, WidgetController.cachedView(ctx), false);
  }

  // Kept for the surfaces test panel: "start ride" == unlock the car.
  static async startRideDemo(ctx: common.Context): Promise<void> {
    await WidgetController.setKeyUnlocked(ctx, true);
  }

  // Keep the Live View in step with the trip: searching -> found -> booked -> on the road ->
  // (self-healed) -> ride over. Called after every widget update, from the app or the widget.
  static async syncLiveView(ctx: common.Context, view: WidgetView): Promise<void> {
    const state = view.searchState;
    const car = view.carTitle;
    if (state === SEARCH_RUNNING) {
      await LiveViewService.startOrUpdateLiveView(ctx, WidgetController.live('SIXT · Searching',
        'Finding your car', view.agentStage.length > 0 ? view.agentStage : 'Your AI agent is at work', 10, ''));
      return;
    }
    if (state === SEARCH_ENDED) {
      const cancelled = view.status === 'cancelled';
      await LiveViewService.stopLiveView(ctx, WidgetController.live(
        cancelled ? 'SIXT · Cancelled' : 'SIXT · Ride over', cancelled ? 'Booking cancelled' : 'Ride is over',
        cancelled ? car : `Thanks for driving the ${car}`, 100, ''));
      return;
    }
    if (!view.hasTrip || state === SEARCH_IDLE || state === SEARCH_ERROR) {
      if (!view.hasTrip || state === SEARCH_IDLE) {
        await LiveViewService.stopLiveView(ctx);
      }
      return;
    }
    // Self-healed trips keep the backend's capsule ("Rebooked 21:00") and alert banner.
    const healed = view.liveBanner.length > 0;
    const where = view.bayHint.length > 0 ? view.bayHint : view.pickupSummary;
    if (view.ridePhase === 'unlocked') {
      const ret = WidgetController.parseTime(view.returnAt);
      const left = ret > Date.now() ? ` · ${WidgetController.duration(ret - Date.now())} left` : '';
      await LiveViewService.startOrUpdateLiveView(ctx, WidgetController.live(
        'SIXT · Unlocked', `${car} · unlocked`, `Return ${WidgetController.shortDate(view.returnAt)}${left}`,
        100, view.liveBanner));
      return;
    }
    if (view.status === 'confirmed') {
      await LiveViewService.startOrUpdateLiveView(ctx, WidgetController.live(
        healed ? view.liveCapsule : 'SIXT · Active booking', `${car} · booked`,
        `${where} · ${view.totalPrice}`, 85, view.liveBanner));
      return;
    }
    await LiveViewService.startOrUpdateLiveView(ctx, WidgetController.live(
      healed ? view.liveCapsule : 'SIXT · Car found', `${car} found`,
      `${view.pickupSummary} · ${view.totalPrice}`, 50, view.liveBanner));
  }

  private static live(capsule: string, title: string, subtitle: string, progress: number, banner: string): LiveViewData {
    const data: LiveViewData = {
      active: true,
      capsule_text: capsule,
      title: title,
      subtitle: subtitle,
      progress_percent: progress,
      alert_banner: banner
    };
    return data;
  }

  private static parseTime(value: string): number {
    const m = new RegExp('^(\\d{4})-(\\d{2})-(\\d{2})[ T](\\d{2}):(\\d{2})').exec(value ?? '');
    if (!m) {
      return 0;
    }
    return new Date(Number.parseInt(m[1]), Number.parseInt(m[2]) - 1, Number.parseInt(m[3]),
      Number.parseInt(m[4]), Number.parseInt(m[5])).getTime();
  }

  private static duration(ms: number): string {
    const mins = Math.max(0, Math.floor(ms / 60000));
    const days = Math.floor(mins / 1440);
    const hours = Math.floor((mins % 1440) / 60);
    return days > 0 ? `${days}d ${hours}h` : `${hours}h ${mins % 60}m`;
  }

  // DEMO: mark the current ride as finished without waiting for its return time.
  static async endRideDemo(ctx: common.Context): Promise<void> {
    TripSessionStore.write(ctx, KEY_DEMO_RIDE_ENDED, true);
    await WidgetController.pushAll(ctx, WidgetController.cachedView(ctx), false);
  }

  // A found trip is over when its return time has passed, it was cancelled, or the demo ended it.
  private static rideOver(ctx: common.Context, view: WidgetView): boolean {
    if (!view.hasTrip) {
      return false;
    }
    if (view.status === 'cancelled' || TripSessionStore.getBool(ctx, KEY_DEMO_RIDE_ENDED, false)) {
      return true;
    }
    const m = new RegExp('^(\\d{4})-(\\d{2})-(\\d{2})[ T](\\d{2}):(\\d{2})').exec(view.returnAt ?? '');
    if (!m) {
      return false;
    }
    const end = new Date(Number.parseInt(m[1]), Number.parseInt(m[2]) - 1, Number.parseInt(m[3]),
      Number.parseInt(m[4]), Number.parseInt(m[5])).getTime();
    return Date.now() > end;
  }

  // Current One Tap state; a search left "running" too long is reported as an error.
  static searchState(ctx: common.Context): string {
    const state = TripSessionStore.getString(ctx, KEY_SEARCH_STATE, SEARCH_IDLE);
    if (state === SEARCH_RUNNING) {
      const started = TripSessionStore.read(ctx, KEY_SEARCH_STARTED, 0) as number;
      if (Date.now() - started > SEARCH_TIMEOUT_MS) {
        TripSessionStore.write(ctx, KEY_SEARCH_STATE, SEARCH_ERROR);
        TripSessionStore.write(ctx, KEY_SEARCH_ERROR, 'Search was interrupted');
        return SEARCH_ERROR;
      }
    }
    return state;
  }

  // Play the API 20 interactive-widget animation on every "SIXT Key" widget.
  static async animateLiveForms(ctx: common.Context): Promise<void> {
    const liveIds = await WidgetController.resolveLiveFormIds(ctx);
    for (const formId of liveIds) {
      await WidgetController.requestOverflow(formId);
    }
  }

  // Merge FormKit's authoritative list of pinned widgets with stored IDs so widgets still update
  // even if preferences were cleared or an app upgrade skipped onAddForm.
  private static async resolveFormIds(ctx: common.Context): Promise<string[]> {
    const merged: string[] = [];
    const seen: Set<string> = new Set<string>();
    const addUnique = (id: string): void => {
      if (id.length > 0 && !seen.has(id)) {
        seen.add(id);
        merged.push(id);
      }
    };
    try {
      const infos: formInfo.RunningFormInfo[] = await formProvider.getPublishedRunningFormInfos();
      for (const info of infos) {
        addUnique(info.formId);
        TripSessionStore.addFormId(ctx, info.formId, info.formName);
      }
    } catch (e) {
      const err = e as BusinessError;
      hilog.warn(DOMAIN, TAG, 'getPublishedRunningFormInfos fallback: %{public}d %{public}s', err.code, err.message);
    }
    for (const id of TripSessionStore.getFormIds(ctx)) {
      addUnique(id);
    }
    return merged;
  }

  private static async resolveLiveFormIds(ctx: common.Context): Promise<string[]> {
    const merged: string[] = [];
    const seen: Set<string> = new Set<string>();
    const addUnique = (id: string): void => {
      if (id.length > 0 && !seen.has(id)) {
        seen.add(id);
        merged.push(id);
      }
    };
    try {
      const infos: formInfo.RunningFormInfo[] = await formProvider.getPublishedRunningFormInfos();
      for (const info of infos) {
        if (info.formName === FORM_INTERACTIVE) {
          addUnique(info.formId);
          TripSessionStore.addFormId(ctx, info.formId, info.formName);
        }
      }
    } catch (e) {
      const err = e as BusinessError;
      hilog.warn(DOMAIN, TAG, 'getPublishedRunningFormInfos (live) fallback: %{public}d %{public}s', err.code, err.message);
    }
    for (const id of TripSessionStore.getLiveFormIds(ctx)) {
      addUnique(id);
    }
    return merged;
  }

  // Ask the system to render the widget's LiveFormExtensionAbility page beyond the card frame.
  static async requestOverflow(formId: string): Promise<void> {
    try {
      const rect: formInfo.Rect = await formProvider.getFormRect(formId);
      if (rect.width <= 0 || rect.height <= 0) {
        hilog.warn(DOMAIN, TAG, 'requestOverflow skipped, bad form size');
        return;
      }
      // 2*2 widgets may overflow up to 150% in each direction; stay inside that.
      const area: formInfo.Rect = {
        left: -0.2 * rect.width,
        top: -0.25 * rect.height,
        width: 1.4 * rect.width,
        height: 1.45 * rect.height
      };
      await formProvider.requestOverflow(formId, {
        area: area,
        duration: OVERFLOW_DURATION_MS,
        useDefaultAnimation: true
      });
      hilog.info(DOMAIN, TAG, 'requestOverflow ok for %{public}s', formId);
    } catch (e) {
      const err = e as BusinessError;
      // 801 = device does not support interactive widgets (e.g. some emulators).
      hilog.warn(DOMAIN, TAG, 'requestOverflow failed: %{public}d %{public}s', err.code, err.message);
    }
  }

  private static async loadView(ctx: common.Context): Promise<WidgetView> {
    const config = BackendConfig.load(ctx);
    if (config.useMock) {
      return WidgetController.mockView(ctx);
    }
    const sessionId = TripSessionStore.getSessionId(ctx, config);
    if (sessionId.length === 0) {
      const empty = new WidgetView();
      empty.message = 'No trip staged yet. Open SIXT to plan one.';
      return empty;
    }
    try {
      const trip = await new TripApi(config.baseUrl).getTrip(sessionId);
      return WidgetController.fromTrip(trip);
    } catch (err) {
      hilog.error(DOMAIN, TAG, 'GET /v1/trip failed: %{public}s', JSON.stringify(err));
      if (err instanceof TripApiError && (err as TripApiError).status === 404) {
        // The backend no longer knows this session (e.g. it restarted): start fresh.
        TripSessionStore.setSessionId(ctx, '');
        TripSessionStore.write(ctx, KEY_SEARCH_STATE, SEARCH_IDLE);
        TripSessionStore.write(ctx, KEY_LAST_VIEW, '');
        return new WidgetView();
      }
      const stale = WidgetController.cachedView(ctx);
      stale.message = `Offline: ${WidgetController.errorText(err as Error)}`;
      return stale;
    }
  }

  static fromTrip(trip: TripState): WidgetView {
    const card = trip.widget_card;
    const world = trip.world;
    const view = new WidgetView();
    view.hasTrip = true;
    view.sessionId = trip.session_id;
    view.status = trip.status;
    view.badge = card.badge;
    view.carTitle = card.car_title;
    view.carSubtitle = trip.vehicle ? trip.vehicle.subtitle : '';
    view.totalPrice = card.total_price;
    view.pickupSummary = card.pickup_summary;
    view.pickupAt = trip.pickup_at;
    view.returnAt = trip.return_at;
    view.dateRange = `${WidgetController.shortDate(trip.pickup_at)} → ${WidgetController.shortDate(trip.return_at)}`;
    view.primaryCta = card.primary_cta;
    view.upgradeHint = card.upgrade_hint;
    view.swapOfferId = trip.dream_upgrade ? trip.dream_upgrade.offer_id : '';
    if (world) {
      view.tripTitle = world.destination_name;
      view.weatherLabel = world.weather_label;
      const hours = Math.floor(world.drive_minutes / 60);
      const mins = Math.round(world.drive_minutes % 60);
      const border = world.cross_border ? ` · ${world.cross_border_country}` : '';
      view.routeLabel = `${Math.round(world.one_way_km)} km · ${hours}h ${mins}m${border}`;
      view.isWinter = world.is_winter;
    }
    const chosen: string[] = [];
    WidgetController.selectedLabels(trip.protections, chosen);
    WidgetController.selectedLabels(trip.addons, chosen);
    view.addonsLabel = chosen.join(' · ');
    view.bayHint = trip.digital_key ? trip.digital_key.bay_hint : '';
    // AI evidence from the backend: privacy-filtered signals the agent used, and its reasoning.
    if (trip.privacy) {
      const tokens = (trip.privacy.tokens_shared ?? []).slice(0, 4).join(' · ');
      view.aiSignals = `${trip.privacy.raw_items_scanned} signals · ${trip.privacy.pii_leaked} PII` +
        (tokens.length > 0 ? ` · ${tokens}` : '');
    }
    view.aiReason = trip.why_car ?? '';
    if (trip.live_view) {
      view.liveActive = trip.live_view.active;
      view.liveCapsule = trip.live_view.capsule_text;
      view.liveTitle = trip.live_view.title;
      view.liveSubtitle = trip.live_view.subtitle;
      view.liveBanner = trip.live_view.alert_banner;
      view.liveProgress = trip.live_view.progress_percent;
    }
    view.isMock = trip.mode === 'fast_mock';
    view.carImageUrl = card.car_image_url.length > 0 ? card.car_image_url : (trip.vehicle ? trip.vehicle.image_url : '');
    view.imgName = view.carImageUrl; // replaced by a local image key in push()
    return view;
  }

  private static selectedLabels(options: ConfigOption[] | undefined, out: string[]): void {
    if (!options) {
      return;
    }
    for (const o of options) {
      if (o.selected) {
        out.push(o.label);
      }
    }
  }

  // "2026-12-03 19:00" -> "Dec 3 19:00"
  private static shortDate(value: string): string {
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    const m = new RegExp('^\\d{4}-(\\d{2})-(\\d{2})[ T](\\d{2}:\\d{2})').exec(value ?? '');
    if (!m) {
      return value ?? '';
    }
    return `${months[Number.parseInt(m[1]) - 1]} ${Number.parseInt(m[2])} ${m[3]}`;
  }

  // MOCK DATA: Live View payload matching mockView().
  static mockLiveView(): LiveViewData {
    const data: LiveViewData = {
      active: true,
      capsule_text: 'SIXT · Staged 19:00',
      title: 'BMW X3 xDrive Staged',
      subtitle: 'MUC Airport · 19:00 · 358.08 EUR',
      progress_percent: 50,
      alert_banner: ''
    };
    return data;
  }

  // MOCK DATA: local stand-in for GET /v1/trip when backend.json sets use_mock: true.
  private static mockView(ctx: common.Context): WidgetView {
    const confirmed = TripSessionStore.getString(ctx, KEY_MOCK_STATUS, 'staged') === 'confirmed';
    const swapped = TripSessionStore.getBool(ctx, KEY_MOCK_SWAPPED, false);
    const view = new WidgetView();
    view.hasTrip = true;
    view.isMock = true;
    view.sessionId = 'mock-session';
    view.status = confirmed ? 'confirmed' : 'staged';
    view.badge = confirmed ? 'CONFIRMED' : 'STAGED';
    view.carTitle = swapped ? 'Porsche Cayenne' : 'BMW X3 xDrive';
    view.carSubtitle = 'SUV · Automatic';
    view.totalPrice = swapped ? '707.08 EUR' : '358.08 EUR';
    view.pickupSummary = 'MUC Airport · Thu 19:00';
    view.pickupAt = '2026-12-03 19:00';
    view.returnAt = '2026-12-06 18:00';
    view.dateRange = 'Dec 3 19:00 → Dec 6 18:00';
    view.primaryCta = confirmed ? 'Unlock Key' : 'Confirm';
    view.upgradeHint = (swapped || confirmed) ? '' : 'Swap to Porsche Cayenne?';
    view.swapOfferId = (swapped || confirmed) ? '' : 'mock-upgrade';
    view.tripTitle = 'St. Anton am Arlberg, Austria';
    view.weatherLabel = 'Moderate snowfall · -6.2°C';
    view.routeLabel = '216 km · 2h 42m · Austria';
    view.addonsLabel = 'All Inclusive Protection · Ski rack · Snow chains';
    view.bayHint = confirmed ? 'MUC T2 · Deck P20 · Bay 14' : '';
    view.isWinter = true;
    view.aiSignals = '9 signals · 0 PII · MUC Airport · 4 pax · Ski gear';
    view.aiReason = '4 seats, room for ski gear, automatic only.';
    view.liveActive = true;
    view.liveCapsule = confirmed ? 'SIXT · Bay 14' : 'SIXT · Staged 19:00';
    view.liveTitle = `${view.carTitle} ${confirmed ? 'Ready' : 'Staged'}`;
    view.liveSubtitle = `MUC Airport · 19:00 · ${view.totalPrice}`;
    view.liveProgress = confirmed ? 85 : 50;
    return view;
  }

  private static async pushAll(ctx: common.Context, view: WidgetView, remember: boolean = true): Promise<void> {
    // A "searching" animation frame that arrives after the search finished must not overwrite
    // the result on the widgets or the Live View.
    if (view.agentStage.length > 0 && WidgetController.searchState(ctx) !== SEARCH_RUNNING) {
      return;
    }
    const formIds = await WidgetController.resolveFormIds(ctx);
    const imageUrl = view.imgName;
    for (const formId of formIds) {
      view.imgName = imageUrl;
      await WidgetController.push(ctx, formId, view, remember);
    }
    hilog.info(DOMAIN, TAG, 'pushAll updated %{public}d widget(s)', formIds.length);
    if (formIds.length === 0) {
      WidgetController.decorate(ctx, view);
    }
    await WidgetController.syncLiveView(ctx, view);
    if (remember && formIds.length === 0) {
      view.imgName = '';
      TripSessionStore.write(ctx, KEY_LAST_VIEW, JSON.stringify(view));
    }
  }

  // Derive the One Tap / ride state shown on widgets and the Live View from stored flags.
  private static decorate(ctx: common.Context, view: WidgetView): void {
    view.searchState = WidgetController.searchState(ctx);
    if ((view.searchState === SEARCH_FOUND || view.searchState === SEARCH_ENDED) &&
      WidgetController.rideOver(ctx, view)) {
      if (view.searchState !== SEARCH_ENDED) {
        TripSessionStore.write(ctx, KEY_SEARCH_STATE, SEARCH_ENDED);
      }
      view.searchState = SEARCH_ENDED;
    }
    view.ridePhase = '';
    view.rideLeft = '';
    if (view.searchState === SEARCH_FOUND && view.status === 'confirmed' &&
      TripSessionStore.getBool(ctx, KEY_KEY_UNLOCKED, false)) {
      view.ridePhase = 'unlocked';
      const ret = WidgetController.parseTime(view.returnAt);
      view.rideLeft = ret > Date.now() ? `${WidgetController.duration(ret - Date.now())} left` : '';
    }
    if (view.searchState === SEARCH_ERROR) {
      view.message = TripSessionStore.getString(ctx, KEY_SEARCH_ERROR, '');
    }
  }

  private static async push(ctx: common.Context, formId: string, view: WidgetView,
    remember: boolean = true): Promise<void> {
    const imageUrl = view.imgName.startsWith('http') ? view.imgName : view.carImageUrl;
    view.imgName = '';
    view.formImages = {};
    WidgetController.decorate(ctx, view);
    let imageFile: fs.File | null = null;
    try {
      if (imageUrl.startsWith('http') && !failedImageUrls.has(imageUrl)) {
        imageFile = await WidgetController.downloadImage(ctx, imageUrl);
        if (imageFile !== null) {
          const key = `car_${Date.now()}`;
          view.imgName = key;
          view.formImages[key] = imageFile.fd;
        }
      }
      if (remember) {
        TripSessionStore.write(ctx, KEY_LAST_VIEW, JSON.stringify(view));
      }
      try {
        await formProvider.updateForm(formId, WidgetController.toBindingData(view));
      } catch (err) {
        if ((err as BusinessError).code === ERR_FORM_NOT_EXIST) {
          TripSessionStore.removeFormId(ctx, formId);
          hilog.info(DOMAIN, TAG, 'Removed stale widget %{public}s', formId);
          return;
        }
        hilog.error(DOMAIN, TAG, 'updateForm %{public}s failed: %{public}s', formId, JSON.stringify(err));
      }
    } finally {
      if (imageFile !== null) {
        try {
          fs.closeSync(imageFile);
        } catch (_e) {
          // Ignore fd cleanup errors.
        }
      }
    }
  }

  // Widgets cannot load network images directly; download to a single reusable temp file and pass its fd.
  // One file per photo URL in the temp dir: redraws reuse it instead of downloading again.
  private static imagePath(ctx: common.Context, url: string): string {
    let hash = 0;
    for (let i = 0; i < url.length; i++) {
      hash = (hash * 31 + url.charCodeAt(i)) | 0;
    }
    return `${ctx.tempDir}/widget_car_${(hash >>> 0).toString(16)}.img`;
  }

  private static async downloadImage(ctx: common.Context, url: string): Promise<fs.File | null> {
    const cached = WidgetController.imagePath(ctx, url);
    try {
      if (fs.accessSync(cached) && fs.statSync(cached).size > 0) {
        return fs.openSync(cached, fs.OpenMode.READ_ONLY);
      }
    } catch (_e) {
      // Not cached yet: download below.
    }
    const req = http.createHttp();
    let writeFile: fs.File | null = null;
    try {
      const resp = await req.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 8000,
        readTimeout: 8000
      });
      if (resp.responseCode !== 200) {
        hilog.warn(DOMAIN, TAG, 'Car image HTTP %{public}d', resp.responseCode);
        failedImageUrls.add(url);
        return null;
      }
      const path = cached;
      writeFile = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(writeFile.fd, resp.result as ArrayBuffer);
      fs.closeSync(writeFile);
      writeFile = null;
      return fs.openSync(path, fs.OpenMode.READ_ONLY);
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'Car image download failed: %{public}s', JSON.stringify(err));
      return null;
    } finally {
      if (writeFile !== null) {
        try {
          fs.closeSync(writeFile);
        } catch (_e) {
          // Ignore fd cleanup errors.
        }
      }
      req.destroy();
    }
  }

  private static errorText(err: Error): string {
    return err.message ? err.message : 'unknown error';
  }
}
