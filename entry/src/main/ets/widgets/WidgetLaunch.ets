import { common, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { LiveViewService } from './LiveViewService';
import { TripSessionStore, WidgetController } from './WidgetController';

const DOMAIN = 0x0002;
const TAG = 'WidgetLaunch';

// AppStorage keys the app UI (Person 4) can read with @StorageProp / AppStorage.get:
//   'widgetScreen'    -> 'plan' | 'booking' | 'copilot' | 'cockpit' | '' (screen the widget asked for)
//   'widgetSessionId' -> session_id of the trip the widget showed ('' if none)
//   'widgetLaunchSeq' -> increments on every widget/Live View launch, so pages can react
export const KEY_WIDGET_SCREEN = 'widgetScreen';
export const KEY_WIDGET_SESSION = 'widgetSessionId';
export const KEY_WIDGET_SEQ = 'widgetLaunchSeq';
// One Tap "Find my car": run the trip planner in the app (SixtHomePage).
export const SCREEN_PLAN = 'plan';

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

  // Re-fetch the trip and redraw widgets; the shared sync also starts/updates the Live View,
  // which works now because the app is in the foreground.
  private static async startLiveView(ctx: common.Context, sessionId: string): Promise<void> {
    try {
      if (sessionId.length > 0 && sessionId !== 'mock-session') {
        TripSessionStore.setSessionId(ctx, sessionId);
      }
      await WidgetController.refreshAll(ctx);
      hilog.info(DOMAIN, TAG, 'Live View on booking open: %{public}s', LiveViewService.isActive(ctx) ? 'on' : 'off');
    } catch (err) {
      hilog.error(DOMAIN, TAG, 'Live View on booking open failed: %{public}s', JSON.stringify(err));
    }
  }
}
