import { WorkSchedulerExtensionAbility, workScheduler } from '@kit.BackgroundTasksKit';
import { p2Info, p2Warn } from '../services/P2Log';
import { TripWatchService } from '../services/TripWatchService';

const TAG: string = 'TripWatchWork';

// Real HarmonyOS NEXT WorkSchedulerExtensionAbility (@kit.BackgroundTasksKit).
// Woken by the OS on its deferred repeating schedule when network is available
// to run live Open-Meteo weather and Calendar flight-shift checks.
export default class TripWatchWorkAbility extends WorkSchedulerExtensionAbility {
  onWorkStart(workInfo: workScheduler.WorkInfo): void {
    p2Info(TAG, `onWorkStart fired: workId=${workInfo.workId}`);
    TripWatchService.runBackgroundWorkCheck(this.context)
      .then(() => {
        p2Info(TAG, `background check finished for workId=${workInfo.workId}`);
      })
      .catch((err: Error) => {
        p2Warn(TAG, `background check failed for workId=${workInfo.workId}: ${err.message}`);
      });
  }

  onWorkStop(workInfo: workScheduler.WorkInfo): void {
    p2Info(TAG, `onWorkStop called: workId=${workInfo.workId}`);
  }
}
