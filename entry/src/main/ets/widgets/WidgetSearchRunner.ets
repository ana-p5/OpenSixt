import { common } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { rpc } from '@kit.IPCKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { WidgetController } from './WidgetController';

const DOMAIN = 0x0002;
const TAG = 'WidgetSearchRunner';

// Method name the One Tap widget sends with postCardAction({ action: 'call' }).
export const CALL_WIDGET_SEARCH = 'sixtWidgetSearch';

// Empty reply for the widget's call event (the result reaches the widget via updateForm).
export class CallAck implements rpc.Parcelable {
  marshalling(messageSequence: rpc.MessageSequence): boolean {
    messageSequence.writeInt(0);
    return true;
  }

  unmarshalling(messageSequence: rpc.MessageSequence): boolean {
    messageSequence.readInt();
    return true;
  }
}

// Runs the One Tap search in the app process instead of the widget's form extension.
// The form extension is stopped after a few seconds, which can cut a live SIXT Stage search
// (5-10 s) in half; the app process started in the background by the call event keeps running
// for the duration of a transient task.
export class WidgetSearchRunner {
  private static running: boolean = false;

  static start(ctx: common.Context): void {
    if (WidgetSearchRunner.running) {
      return;
    }
    WidgetSearchRunner.running = true;
    let requestId: number = -1;
    try {
      const info = backgroundTaskManager.requestSuspendDelay('SIXT One Tap car search', () => {
        hilog.warn(DOMAIN, TAG, 'Transient task about to expire');
      });
      requestId = info.requestId;
      hilog.info(DOMAIN, TAG, 'Transient task %{public}d granted for %{public}d ms', requestId, info.actualDelayTime);
    } catch (e) {
      const err = e as BusinessError;
      hilog.warn(DOMAIN, TAG, 'requestSuspendDelay failed %{public}d %{public}s', err.code, err.message);
    }
    WidgetController.startSearch(ctx).catch((err: Error) => {
      hilog.error(DOMAIN, TAG, 'Widget search failed: %{public}s', err.message);
    }).finally(() => {
      WidgetSearchRunner.running = false;
      if (requestId >= 0) {
        try {
          backgroundTaskManager.cancelSuspendDelay(requestId);
        } catch (e) {
          hilog.warn(DOMAIN, TAG, 'cancelSuspendDelay failed: %{public}s', JSON.stringify(e));
        }
      }
    });
  }
}
