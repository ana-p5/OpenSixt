import { AbilityConstant, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { rpc } from '@kit.IPCKit';
import { ContinuationService } from '../services/ContinuationService';
import { HealAlertService } from '../services/HealAlertService';
import { PermissionService } from '../services/PermissionService';
import { ShareService } from '../services/ShareService';
import { TripWatchService } from '../services/TripWatchService';
import { VoiceCoPilotService } from '../services/VoiceCoPilotService';
import { WidgetLaunch } from '../widgets/WidgetLaunch';
import { METHOD_PLAN_TRIP, WidgetPlanRunner } from '../widgets/WidgetPlanRunner';

const DOMAIN = 0x0000;
// App background (matches SixtHomePage OBSIDIAN) so the system bar areas aren't white.
const APP_BACKGROUND = '#08090C';
// Matches the page gradient (Theme COLOR_BG_TOP / COLOR_BG_BOTTOM) so the bars blend in.
const STATUS_BAR_COLOR = '#191C24';

// Reply to the One Tap widget's 'call' event (the widget does not read it).
class CallAck implements rpc.Parcelable {
  marshalling(_dataOut: rpc.MessageSequence): boolean {
    return true;
  }

  unmarshalling(_dataIn: rpc.MessageSequence): boolean {
    return true;
  }
}

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    PermissionService.setContext(this.context);
    try {
      this.context.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to set colorMode. Cause: %{public}s', JSON.stringify(err));
    }
    hilog.info(DOMAIN, 'testTag', 'Ability onCreate launchReason=%{public}d', launchParam.launchReason);
    ShareService.handleWant(want);
    // Opened from a SIXT widget or Live View: expose screen + session_id via AppStorage.
    WidgetLaunch.handle(this.context, want);
    // Distributed App Continuation handoff (Phone -> Tablet / HiCar).
    ContinuationService.handleIncomingWant(this.context, want, launchParam);
    this.listenForWidgetPlan();
  }

  // One Tap widget "Find my car" sends a 'call' event: the system starts this ability in the
  // background (no window) or reuses the running one, and the same trip planner as the in-app
  // button runs here (WidgetPlanRunner).
  private listenForWidgetPlan(): void {
    try {
      this.callee.on(METHOD_PLAN_TRIP, (_data: rpc.MessageSequence): rpc.Parcelable => {
        hilog.info(DOMAIN, 'testTag', 'One Tap widget asked for a trip plan');
        WidgetPlanRunner.run(this.context).catch((err: Error) => {
          hilog.error(DOMAIN, 'testTag', 'Widget trip plan failed: %{public}s', err.message);
        });
        return new CallAck();
      });
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to listen for widget calls: %{public}s', JSON.stringify(err));
    }
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    PermissionService.setContext(this.context);
    hilog.info(DOMAIN, 'testTag', 'Ability onNewWant launchReason=%{public}d', launchParam.launchReason);
    ShareService.handleWant(want);
    WidgetLaunch.handle(this.context, want);
    ContinuationService.handleIncomingWant(this.context, want, launchParam);
  }

  onContinue(wantParam: Record<string, Object>): AbilityConstant.OnContinueResult {
    const active: boolean = ContinuationService.writeToWantParam(wantParam);
    hilog.info(DOMAIN, 'testTag', 'Ability onContinue active=%{public}s', active ? 'true' : 'false');
    return active ? AbilityConstant.OnContinueResult.AGREE : AbilityConstant.OnContinueResult.MISMATCH;
  }

  onDestroy(): void {
    try {
      this.callee.off(METHOD_PLAN_TRIP);
    } catch (err) {
      hilog.warn(DOMAIN, 'testTag', 'Failed to stop listening for widget calls: %{public}s', JSON.stringify(err));
    }
    ShareService.unregisterKnockShare();
    TripWatchService.stopForegroundTimer();
    HealAlertService.shutdown();
    VoiceCoPilotService.shutdown();
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onDestroy');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    // Main window is created, set main page for this ability
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageCreate');

    // Start on the SIXT one-tap screen (Settings links to Developer tools and the Widgets & Live View panel).
    windowStage.loadContent('pages/SixtHomePage', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, 'testTag', 'Failed to load the content. Cause: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, 'testTag', 'Succeeded in loading the content.');
      this.applyDarkSystemBars(windowStage);
    });
  }

  // Paint the status bar and navigation bar areas in the app's dark background with light icons.
  private applyDarkSystemBars(windowStage: window.WindowStage): void {
    try {
      const mainWindow = windowStage.getMainWindowSync();
      mainWindow.setWindowBackgroundColor(APP_BACKGROUND);
      mainWindow.setWindowSystemBarProperties({
        statusBarColor: STATUS_BAR_COLOR,
        statusBarContentColor: '#FFFFFF',
        navigationBarColor: APP_BACKGROUND,
        navigationBarContentColor: '#FFFFFF'
      }).catch((err: Error) => {
        hilog.error(DOMAIN, 'testTag', 'Failed to set system bar colors. Cause: %{public}s', JSON.stringify(err));
      });
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to style the main window. Cause: %{public}s', JSON.stringify(err));
    }
  }

  onWindowStageDestroy(): void {
    // Main window is destroyed, release UI related resources
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageDestroy');
  }

  onForeground(): void {
    // Ability has brought to foreground
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onForeground');
  }

  onBackground(): void {
    // Ability has back to background
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onBackground');
  }
}
