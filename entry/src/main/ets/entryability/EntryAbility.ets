import { AbilityConstant, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { ContinuationService } from '../services/ContinuationService';
import { HealAlertService } from '../services/HealAlertService';
import { PermissionService } from '../services/PermissionService';
import { ShareService } from '../services/ShareService';
import { TripWatchService } from '../services/TripWatchService';
import { VoiceCoPilotService } from '../services/VoiceCoPilotService';
import { WidgetLaunch } from '../widgets/WidgetLaunch';
import { CALL_WIDGET_SEARCH, CallAck, WidgetSearchRunner } from '../widgets/WidgetSearchRunner';
import { rpc } from '@kit.IPCKit';

const DOMAIN = 0x0000;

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
    // One Tap widget "Get my car": the widget starts this ability in the background (call
    // event) so the search runs here, not in the short-lived widget extension.
    try {
      this.callee.on(CALL_WIDGET_SEARCH, (_data: rpc.MessageSequence): rpc.Parcelable => {
        WidgetSearchRunner.start(this.context);
        return new CallAck();
      });
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to register widget search callee: %{public}s', JSON.stringify(err));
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
      this.callee.off(CALL_WIDGET_SEARCH);
    } catch (err) {
      hilog.warn(DOMAIN, 'testTag', 'Failed to unregister widget search callee: %{public}s', JSON.stringify(err));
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
    });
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
