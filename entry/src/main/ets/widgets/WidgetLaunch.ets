import { common, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BackendConfig } from '../common/BackendConfig';
import { TripApi } from '../common/TripApi';
import { LiveViewData } from '../common/Types';
import { LiveViewService } from './LiveViewService';
import { TripSessionStore, WidgetController } from './WidgetController';

const DOMAIN = 0x0002;
const TAG = 'WidgetLaunch';

// AppStorage keys the app UI (Person 4) can read with @StorageProp / AppStorage.get:
//   'widgetScreen'    -> 'booking' | 'copilot' | 'cockpit' | '' (screen the widget asked for)
//   'widgetSessionId' -> session_id of the trip the widget showed ('' if none)
//   'widgetLaunchSeq' -> increments on every widget/Live View launch, so pages can react
export const KEY_WIDGET_SCREEN = 'widgetScreen';
export const KEY_WIDGET_SESSION = 'widgetSessionId';
export const KEY_WIDGET_SEQ = 'widgetLaunchSeq';

// Call from EntryAbility.onCreate and onNewWant.
export class WidgetLaunch {
  static handle(ctx: common.Context, want: Want): void {
    const params = want.parameters;
    const from = (params?.['from'] ?? '') as string;
    if (from !== 'widget' && from !== 'liveview') {
      return;
    }
    const screen = (params?.['screen'] ?? '') as string;
    const sessionId = (params?.['session_id'] ?? '') as string;
    AppStorage.setOrCreate<string>(KEY_WIDGET_SCREEN, screen);
    AppStorage.setOrCreate<string>(KEY_WIDGET_SESSION, sessionId);
    const seq = AppStorage.get<number>(KEY_WIDGET_SEQ) ?? 0;
    AppStorage.setOrCreate<number>(KEY_WIDGET_SEQ, seq + 1);
    hilog.info(DOMAIN, TAG, 'Opened from %{public}s: screen=%{public}s session=%{public}s', from, screen, sessionId);

    if (from === 'widget' && screen === 'booking') {
      // Booking starts: the app is now in the foreground, so the Live View can be shown.
      WidgetLaunch.startLiveView(ctx, sessionId);
    }
  }

  private static async startLiveView(ctx: common.Context, sessionId: string): Promise<void> {
    try {
      const config = BackendConfig.load(ctx);
      let data: LiveViewData;
      if (config.useMock || sessionId.length === 0 || sessionId === 'mock-session') {
        data = WidgetController.mockLiveView();
      } else {
        TripSessionStore.setSessionId(ctx, sessionId);
        data = (await new TripApi(config.baseUrl).getTrip(sessionId)).live_view;
      }
      const result = await LiveViewService.startOrUpdateLiveView(ctx, data);
      hilog.info(DOMAIN, TAG, 'Live View on booking open: %{public}s', result.message);
    } catch (err) {
      hilog.error(DOMAIN, TAG, 'Live View on booking open failed: %{public}s', JSON.stringify(err));
    }
  }
}
