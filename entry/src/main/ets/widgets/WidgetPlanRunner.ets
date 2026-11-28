import { common } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { STEP_ANALYZE, STEP_COLLECT, STEP_SEND, TripPlanner, TripPlanResult } from '../services/TripPlanner';
import { WidgetController } from './WidgetController';

const DOMAIN = 0x0002;
const TAG = 'WidgetPlanRunner';

// Method the One Tap widget names in its 'call' event (OneTapCard.search); EntryAbility listens for it.
export const METHOD_PLAN_TRIP = 'planTrip';

// What One Tap shows under "Searching…" for each real TripPlanner step.
function stageText(step: number): string {
  if (step === STEP_COLLECT) {
    return 'Reading your calendar and photos…';
  }
  if (step === STEP_ANALYZE) {
    return 'Working out what your trip needs…';
  }
  if (step === STEP_SEND) {
    return 'Asking SIXT for the best car…';
  }
  return '';
}

// One Tap "Find my car" without opening the app: the widget's 'call' event starts EntryAbility in
// the background, which runs the SAME TripPlanner.plan() as the in-app button (only without
// permission dialogs) and reports searching -> found / error on every widget.
export class WidgetPlanRunner {
  private static delayId: number = -1;

  static async run(ctx: common.UIAbilityContext): Promise<void> {
    if (TripPlanner.isRunning()) {
      // The in-app button is already planning; it pushes its car to the widgets when done.
      hilog.info(DOMAIN, TAG, 'a plan is already running in the app; widget tap ignored');
      return;
    }
    if (!await WidgetController.beginSearch(ctx, stageText(STEP_COLLECT))) {
      hilog.info(DOMAIN, TAG, 'One Tap search already running; tap ignored');
      return;
    }
    WidgetPlanRunner.keepAwake();
    const started = Date.now();
    let lastStep = STEP_COLLECT;
    let stagePushes: Promise<void> = Promise.resolve();
    try {
      const result: TripPlanResult = await TripPlanner.plan(ctx, (step: number) => {
        const text = stageText(step);
        if (step === lastStep || text.length === 0) {
          return;
        }
        lastStep = step;
        stagePushes = stagePushes.then(() => WidgetController.showSearchStage(ctx, text));
      }, false);
      await stagePushes;
      if (result.trip !== null) {
        await WidgetController.finishSearch(ctx, result.trip);
        hilog.info(DOMAIN, TAG, 'One Tap plan found "%{public}s" in %{public}d ms (needs: %{public}s)',
          result.trip.vehicle.title, Date.now() - started, result.needs.source);
      } else {
        const text = result.error.length > 0 ? result.error : 'No car found';
        hilog.warn(DOMAIN, TAG, 'One Tap plan failed after %{public}d ms: %{public}s', Date.now() - started, text);
        await WidgetController.failSearch(ctx, text);
      }
    } catch (err) {
      const text = (err as Error).message;
      hilog.error(DOMAIN, TAG, 'One Tap plan crashed after %{public}d ms: %{public}s', Date.now() - started, text);
      await stagePushes;
      await WidgetController.failSearch(ctx, text);
    } finally {
      WidgetPlanRunner.release();
    }
  }

  // Ask the system not to suspend the app while it plans in the background (transient task).
  // If it refuses, the plan still runs; the logs show whether the app was suspended.
  private static keepAwake(): void {
    try {
      const info: backgroundTaskManager.DelaySuspendInfo = backgroundTaskManager.requestSuspendDelay(
        'Finding a car for the One Tap widget', () => {
          hilog.warn(DOMAIN, TAG, 'background time for the widget plan ran out');
          WidgetPlanRunner.release();
        });
      WidgetPlanRunner.delayId = info.requestId;
      hilog.info(DOMAIN, TAG, 'transient task %{public}d granted for %{public}d ms',
        info.requestId, info.actualDelayTime);
    } catch (err) {
      const e = err as BusinessError;
      hilog.warn(DOMAIN, TAG, 'no transient task (code %{public}d): %{public}s', e.code ?? -1, e.message);
    }
  }

  private static release(): void {
    const id = WidgetPlanRunner.delayId;
    if (id < 0) {
      return;
    }
    WidgetPlanRunner.delayId = -1;
    try {
      backgroundTaskManager.cancelSuspendDelay(id);
    } catch (err) {
      const e = err as BusinessError;
      hilog.warn(DOMAIN, TAG, 'cancelSuspendDelay failed (code %{public}d)', e.code ?? -1);
    }
  }
}
