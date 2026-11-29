import { common, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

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
  static handle(_ctx: common.Context, want: Want): void {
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
  }
}
