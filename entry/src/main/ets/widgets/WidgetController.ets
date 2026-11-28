import { common } from '@kit.AbilityKit';
import { formBindingData, formInfo, formProvider } from '@kit.FormKit';
import { preferences } from '@kit.ArkData';
import { http } from '@kit.NetworkKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BackendConfig } from '../common/BackendConfig';
import { TripApi } from '../common/TripApi';
import { SearchRequestProvider } from './SearchRequestProvider';
import { ConfigOption, LiveViewData, TripState } from '../common/Types';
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

// One Tap search states shown on the widget.
export const SEARCH_IDLE = 'idle';
export const SEARCH_RUNNING = 'searching';
export const SEARCH_FOUND = 'found';
export const SEARCH_ERROR = 'error';
// A search still "running" after this long was interrupted (e.g. process killed).
const SEARCH_TIMEOUT_MS = 90000;

export const ACTION_CONFIRM = 'confirm';
export const ACTION_SWAP = 'swap';
export const ACTION_REFRESH = 'refresh';
export const ACTION_ANIMATE = 'animate';
export const ACTION_SEARCH = 'search';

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
  isMock: boolean = false;
  message: string = '';
  busy: boolean = false;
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
  dst.isMock = src.isMock ?? false;
  dst.message = src.message ?? '';
}

// ---------------------------------------------------------------
// Session store (shared with the main app: see WidgetUpdater.pushTripToWidget)
// ---------------------------------------------------------------
export class TripSessionStore {
  static read(ctx: common.Context, key: string, fallback: preferences.ValueType): preferences.ValueType {
    try {
      return preferences.getPreferencesSync(ctx, { name: PREFS_NAME }).getSync(key, fallback);
    } catch (err) {
      hilog.error(DOMAIN, TAG, 'prefs read %{public}s failed: %{public}s', key, JSON.stringify(err));
      return fallback;
    }
  }

  static write(ctx: common.Context, key: string, value: preferences.ValueType): void {
    try {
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
    const stored = TripSessionStore.getString(ctx, KEY_SESSION_ID, '');
    return stored.length > 0 ? stored : config.demoSessionId;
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

  static addFormId(ctx: common.Context, formId: string, formName: string): void {
    const ids = TripSessionStore.getFormIds(ctx).filter((id: string) => id !== formId);
    ids.push(formId);
    TripSessionStore.write(ctx, KEY_FORM_IDS, ids);
    if (formName === FORM_INTERACTIVE) {
      const live = TripSessionStore.getLiveFormIds(ctx).filter((id: string) => id !== formId);
      live.push(formId);
      TripSessionStore.write(ctx, KEY_LIVE_FORM_IDS, live);
    }
  }

  static removeFormId(ctx: common.Context, formId: string): void {
    TripSessionStore.write(ctx, KEY_FORM_IDS,
      TripSessionStore.getFormIds(ctx).filter((id: string) => id !== formId));
    TripSessionStore.write(ctx, KEY_LIVE_FORM_IDS,
      TripSessionStore.getLiveFormIds(ctx).filter((id: string) => id !== formId));
  }
}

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
    TripSessionStore.setSessionId(ctx, trip.session_id);
    await WidgetController.pushAll(ctx, WidgetController.fromTrip(trip));
  }

  // Handle a postCardAction 'message' event from a widget page.
  static async handleAction(ctx: common.Context, formId: string, action: string): Promise<void> {
    if (action === ACTION_REFRESH) {
      await WidgetController.refresh(ctx, formId);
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
    try {
      let trip: TripState;
      if (action === ACTION_SWAP) {
        trip = await api.swap(sessionId, busyView.swapOfferId);
      } else {
        trip = await api.confirm(sessionId);
        confirmed = true;
      }
      view = WidgetController.fromTrip(trip);
    } catch (err) {
      hilog.error(DOMAIN, TAG, 'Action %{public}s failed: %{public}s', action, JSON.stringify(err));
      view = WidgetController.cachedView(ctx);
      view.message = `${action === ACTION_SWAP ? 'Swap' : 'Confirm'} failed: ${WidgetController.errorText(err as Error)}`;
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
    TripSessionStore.write(ctx, KEY_SEARCH_STARTED, Date.now());
    TripSessionStore.write(ctx, KEY_SEARCH_ERROR, '');
    const searching = WidgetController.cachedView(ctx);
    searching.message = '';
    await WidgetController.pushAll(ctx, searching, false);

    const config = BackendConfig.load(ctx);
    const started = Date.now();
    try {
      let view: WidgetView;
      let liveData: LiveViewData;
      if (config.useMock) {
        // MOCK: no backend configured; pretend the agent searched for a moment.
        await new Promise<void>((resolve: () => void) => setTimeout(resolve, 2500));
        TripSessionStore.write(ctx, KEY_MOCK_STATUS, 'staged');
        TripSessionStore.write(ctx, KEY_MOCK_SWAPPED, false);
        view = WidgetController.mockView(ctx);
        liveData = WidgetController.mockLiveView();
      } else {
        const request = await SearchRequestProvider.build(ctx, config.fastMock);
        const trip = await new TripApi(config.baseUrl).sense(request);
        TripSessionStore.setSessionId(ctx, trip.session_id);
        view = WidgetController.fromTrip(trip);
        liveData = trip.live_view;
      }
      TripSessionStore.write(ctx, KEY_SEARCH_STATE, SEARCH_FOUND);
      hilog.info(DOMAIN, TAG, 'One Tap search found %{public}s in %{public}d ms', view.carTitle, Date.now() - started);
      await WidgetController.pushAll(ctx, view);
      // Best effort: the system usually only allows starting a Live View while the app is in
      // the foreground, so WidgetLaunch starts it again when the user opens the booking.
      const lv = await LiveViewService.startOrUpdateLiveView(ctx, liveData);
      hilog.info(DOMAIN, TAG, 'Live View from widget: %{public}s', lv.message);
    } catch (err) {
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
    TripSessionStore.write(ctx, KEY_SEARCH_ERROR, '');
    await WidgetController.pushAll(ctx, WidgetController.cachedView(ctx), false);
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
    for (const formId of TripSessionStore.getLiveFormIds(ctx)) {
      await WidgetController.requestOverflow(formId);
    }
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
    view.isMock = trip.mode === 'fast_mock';
    view.imgName = card.car_image_url; // replaced by a local image key in push()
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
    return view;
  }

  private static async pushAll(ctx: common.Context, view: WidgetView, remember: boolean = true): Promise<void> {
    const imageUrl = view.imgName;
    for (const formId of TripSessionStore.getFormIds(ctx)) {
      view.imgName = imageUrl;
      await WidgetController.push(ctx, formId, view, remember);
    }
    if (TripSessionStore.getFormIds(ctx).length === 0) {
      view.imgName = '';
      TripSessionStore.write(ctx, KEY_LAST_VIEW, JSON.stringify(view));
    }
  }

  private static async push(ctx: common.Context, formId: string, view: WidgetView,
    remember: boolean = true): Promise<void> {
    const imageUrl = view.imgName;
    view.imgName = '';
    view.formImages = {};
    view.searchState = WidgetController.searchState(ctx);
    if (view.searchState === SEARCH_ERROR) {
      view.message = TripSessionStore.getString(ctx, KEY_SEARCH_ERROR, '');
    }
    if (imageUrl.startsWith('http')) {
      const fd = await WidgetController.downloadImage(ctx, imageUrl);
      if (fd >= 0) {
        const key = `car_${Date.now()}`;
        view.imgName = key;
        view.formImages[key] = fd;
      }
    }
    if (remember) {
      TripSessionStore.write(ctx, KEY_LAST_VIEW, JSON.stringify(view));
    }
    try {
      await formProvider.updateForm(formId, WidgetController.toBindingData(view));
    } catch (err) {
      hilog.error(DOMAIN, TAG, 'updateForm %{public}s failed: %{public}s', formId, JSON.stringify(err));
    }
  }

  // Widgets cannot load network images directly; download to a temp file and pass its fd.
  private static async downloadImage(ctx: common.Context, url: string): Promise<number> {
    const req = http.createHttp();
    try {
      const resp = await req.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 8000,
        readTimeout: 8000
      });
      if (resp.responseCode !== 200) {
        hilog.warn(DOMAIN, TAG, 'Car image HTTP %{public}d', resp.responseCode);
        return -1;
      }
      const path = `${ctx.tempDir}/widget_car_${Date.now()}.img`;
      const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(file.fd, resp.result as ArrayBuffer);
      fs.closeSync(file);
      return fs.openSync(path, fs.OpenMode.READ_ONLY).fd;
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'Car image download failed: %{public}s', JSON.stringify(err));
      return -1;
    } finally {
      req.destroy();
    }
  }

  private static errorText(err: Error): string {
    return err.message ? err.message : 'unknown error';
  }
}
