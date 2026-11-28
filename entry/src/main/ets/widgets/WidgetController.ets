import { common } from '@kit.AbilityKit';
import { formBindingData, formProvider } from '@kit.FormKit';
import { preferences } from '@kit.ArkData';
import { http } from '@kit.NetworkKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BackendConfig } from '../common/BackendConfig';
import { TripApi } from '../common/TripApi';
import { TripState } from '../common/Types';

const DOMAIN = 0x0002;
const TAG = 'SixthSenseWidget';
const PREFS_NAME = 'sixth_sense_widget';
const KEY_SESSION_ID = 'session_id';
const KEY_FORM_IDS = 'form_ids';
const KEY_LAST_VIEW = 'last_view';
const KEY_MOCK_STATUS = 'mock_status';
const KEY_MOCK_SWAPPED = 'mock_swapped';

export const ACTION_CONFIRM = 'confirm';
export const ACTION_SWAP = 'swap';
export const ACTION_REFRESH = 'refresh';

// Flat view model bound to the widget page through LocalStorageProp names.
export class WidgetView {
  hasTrip: boolean = false;
  sessionId: string = '';
  badge: string = '';
  carTitle: string = '';
  carSubtitle: string = '';
  totalPrice: string = '';
  pickupSummary: string = '';
  primaryCta: string = '';
  upgradeHint: string = '';
  swapOfferId: string = '';
  isMock: boolean = false;
  message: string = '';
  busy: boolean = false;
  imgName: string = '';
  formImages: Record<string, number> = {};
}

// ---------------------------------------------------------------
// Session store (shared with the main app: call setSessionId after POST /v1/sense)
// ---------------------------------------------------------------
export class TripSessionStore {
  private static read(ctx: common.Context, key: string, fallback: preferences.ValueType): preferences.ValueType {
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

  // Call from the app once a trip is staged, then WidgetController.refreshAll(ctx).
  static setSessionId(ctx: common.Context, sessionId: string): void {
    TripSessionStore.write(ctx, KEY_SESSION_ID, sessionId);
  }

  static getFormIds(ctx: common.Context): string[] {
    const empty: string[] = [];
    return TripSessionStore.read(ctx, KEY_FORM_IDS, empty) as string[];
  }

  static addFormId(ctx: common.Context, formId: string): void {
    const ids = TripSessionStore.getFormIds(ctx).filter((id: string) => id !== formId);
    ids.push(formId);
    TripSessionStore.write(ctx, KEY_FORM_IDS, ids);
  }

  static removeFormId(ctx: common.Context, formId: string): void {
    const ids = TripSessionStore.getFormIds(ctx).filter((id: string) => id !== formId);
    TripSessionStore.write(ctx, KEY_FORM_IDS, ids);
  }
}

export class WidgetController {
  // Last rendered view (without images) so a newly added widget shows something instantly.
  static cachedView(ctx: common.Context): WidgetView {
    const view = new WidgetView();
    try {
      const json = TripSessionStore.getString(ctx, KEY_LAST_VIEW, '');
      if (json.length > 0) {
        const cached = JSON.parse(json) as WidgetView;
        view.hasTrip = cached.hasTrip;
        view.sessionId = cached.sessionId;
        view.badge = cached.badge;
        view.carTitle = cached.carTitle;
        view.carSubtitle = cached.carSubtitle;
        view.totalPrice = cached.totalPrice;
        view.pickupSummary = cached.pickupSummary;
        view.primaryCta = cached.primaryCta;
        view.upgradeHint = cached.upgradeHint;
        view.swapOfferId = cached.swapOfferId;
        view.isMock = cached.isMock;
        view.message = cached.message;
      }
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'Cached view unreadable: %{public}s', JSON.stringify(err));
    }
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

  // Refresh every widget instance (e.g. from the app after a new session is staged).
  static async refreshAll(ctx: common.Context): Promise<void> {
    const view = await WidgetController.loadView(ctx);
    for (const formId of TripSessionStore.getFormIds(ctx)) {
      await WidgetController.push(ctx, formId, view);
    }
  }

  // Handle a postCardAction 'message' event from the widget page.
  static async handleAction(ctx: common.Context, formId: string, action: string): Promise<void> {
    if (action === ACTION_REFRESH) {
      await WidgetController.refresh(ctx, formId);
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
      } else if (action === ACTION_SWAP) {
        TripSessionStore.write(ctx, KEY_MOCK_SWAPPED, true);
      }
      await WidgetController.refreshAll(ctx);
      return;
    }

    const sessionId = TripSessionStore.getSessionId(ctx, config);
    const api = new TripApi(config.baseUrl);
    let view: WidgetView;
    try {
      let trip: TripState;
      if (action === ACTION_SWAP) {
        trip = await api.swap(sessionId, busyView.swapOfferId);
      } else {
        trip = await api.confirm(sessionId);
      }
      view = WidgetController.fromTrip(trip);
    } catch (err) {
      hilog.error(DOMAIN, TAG, 'Action %{public}s failed: %{public}s', action, JSON.stringify(err));
      view = WidgetController.cachedView(ctx);
      view.message = `${action === ACTION_SWAP ? 'Swap' : 'Confirm'} failed: ${WidgetController.errorText(err as Error)}`;
    }
    for (const id of TripSessionStore.getFormIds(ctx)) {
      await WidgetController.push(ctx, id, view);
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
      empty.message = 'No trip staged yet. Open Sixth Sense to plan one.';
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
    const view = new WidgetView();
    view.hasTrip = true;
    view.sessionId = trip.session_id;
    view.badge = card.badge;
    view.carTitle = card.car_title;
    view.carSubtitle = trip.vehicle ? trip.vehicle.subtitle : '';
    view.totalPrice = card.total_price;
    view.pickupSummary = card.pickup_summary;
    view.primaryCta = card.primary_cta;
    view.upgradeHint = card.upgrade_hint;
    view.swapOfferId = trip.dream_upgrade ? trip.dream_upgrade.offer_id : '';
    view.isMock = trip.mode === 'fast_mock';
    view.imgName = card.car_image_url; // replaced by a local image key in push()
    return view;
  }

  // MOCK DATA: local stand-in for GET /v1/trip until the backend serves /v1/* routes.
  private static mockView(ctx: common.Context): WidgetView {
    const confirmed = TripSessionStore.getString(ctx, KEY_MOCK_STATUS, 'staged') === 'confirmed';
    const swapped = TripSessionStore.getBool(ctx, KEY_MOCK_SWAPPED, false);
    const view = new WidgetView();
    view.hasTrip = true;
    view.isMock = true;
    view.sessionId = 'mock-session';
    view.badge = confirmed ? 'CONFIRMED' : 'STAGED';
    view.carTitle = swapped ? 'Porsche Cayenne' : 'BMW X3 M50';
    view.carSubtitle = 'SUV · Automatic';
    view.totalPrice = swapped ? '911.40 EUR' : '724.29 EUR';
    view.pickupSummary = 'MUC T2 · Fri 19:00';
    view.primaryCta = confirmed ? 'Unlock Key' : 'Confirm';
    view.upgradeHint = (swapped || confirmed) ? '' : 'Swap to Porsche Cayenne?';
    view.swapOfferId = (swapped || confirmed) ? '' : 'mock-upgrade';
    return view;
  }

  private static async push(ctx: common.Context, formId: string, view: WidgetView,
    remember: boolean = true): Promise<void> {
    const imageUrl = view.imgName;
    view.imgName = '';
    view.formImages = {};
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
        return -1;
      }
      const path = `${ctx.tempDir}/widget_car.img`;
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
