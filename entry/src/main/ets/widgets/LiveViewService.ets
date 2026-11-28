import { liveViewManager } from '@kit.LiveViewKit';
import { common, Want, wantAgent, WantAgent } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { LiveViewData } from '../common/Types';

const DOMAIN = 0x0003;
const TAG = 'SixthSenseLiveView';
const LIVE_VIEW_ID = 4271;
const SIXT_ORANGE = '#FFFF5F00';
const HEAL_BLUE = '#FF1E6FD9';

export class LiveViewResult {
  ok: boolean = false;
  message: string = '';

  constructor(ok: boolean, message: string) {
    this.ok = ok;
    this.message = message;
  }
}

// Lock-screen / status-bar Live View for the staged SIXT trip (@kit.LiveViewKit).
// Local Live Views can only be started while the app is in the foreground.
export class LiveViewService {
  private static current: liveViewManager.LiveView | undefined = undefined;

  static async isEnabled(): Promise<boolean> {
    try {
      return await liveViewManager.isLiveViewEnabled();
    } catch (e) {
      const err = e as BusinessError;
      hilog.warn(DOMAIN, TAG, 'isLiveViewEnabled failed %{public}d %{public}s', err.code, err.message);
      return false;
    }
  }

  // Start the Live View, or update it if one is already showing.
  static async startOrUpdateLiveView(ctx: common.Context, data: LiveViewData): Promise<LiveViewResult> {
    if (!data.active) {
      await LiveViewService.stopLiveView();
      return new LiveViewResult(true, 'Live View not active for this trip; stopped.');
    }
    if (!await LiveViewService.isEnabled()) {
      return new LiveViewResult(false,
        'Live View is off. Enable it in Settings > Apps > SIXT > Live View, then try again.');
    }
    try {
      const view = await LiveViewService.build(ctx, data);
      if (LiveViewService.current) {
        view.sequence = (LiveViewService.current.sequence ?? 1) + 1;
        await liveViewManager.updateLiveView(view);
        LiveViewService.current = view;
        hilog.info(DOMAIN, TAG, 'updateLiveView ok');
        return new LiveViewResult(true, 'Live View updated');
      }
      await liveViewManager.startLiveView(view);
      LiveViewService.current = view;
      hilog.info(DOMAIN, TAG, 'startLiveView ok');
      return new LiveViewResult(true, 'Live View started');
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(DOMAIN, TAG, 'Live View failed %{public}d %{public}s', err.code, err.message);
      return new LiveViewResult(false, `Live View failed (${err.code}): ${err.message}`);
    }
  }

  static async stopLiveView(): Promise<void> {
    const view = LiveViewService.current;
    if (!view) {
      return;
    }
    try {
      view.sequence = (view.sequence ?? 1) + 1;
      await liveViewManager.stopLiveView(view);
      hilog.info(DOMAIN, TAG, 'stopLiveView ok');
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(DOMAIN, TAG, 'stopLiveView failed %{public}d %{public}s', err.code, err.message);
    }
    LiveViewService.current = undefined;
  }

  private static async build(ctx: common.Context, data: LiveViewData): Promise<liveViewManager.LiveView> {
    const healed = data.alert_banner.length > 0;
    const accent = healed ? HEAL_BLUE : SIXT_ORANGE;
    const content: liveViewManager.RichText[] = [{ text: data.subtitle }];
    if (healed) {
      content.push({ text: ` | ${data.alert_banner}`, textColor: HEAL_BLUE });
    }
    return {
      id: LIVE_VIEW_ID,
      // No car-rental scenario exists in Live View Kit; PICK_UP (collect an order) is the closest fit.
      event: 'PICK_UP',
      sequence: 1,
      isMute: !healed,
      liveViewData: {
        primary: {
          title: data.title,
          content: content,
          keepTime: 0,
          clickAction: await LiveViewService.openAppAgent(ctx),
          layoutData: {
            layoutType: liveViewManager.LayoutType.LAYOUT_TYPE_PROGRESS,
            progress: Math.max(0, Math.min(100, Math.round(data.progress_percent))),
            color: accent,
            backgroundColor: '#FF2A2C33',
            indicatorType: liveViewManager.IndicatorType.INDICATOR_TYPE_UP,
            // Rawfile images; nodeIcons is mandatory for the progress template.
            indicatorIcon: 'sixt_capsule.png',
            lineType: liveViewManager.LineType.LINE_TYPE_NORMAL_SOLID_LINE,
            nodeIcons: ['lv_node_staged.png', 'lv_node_confirmed.png', 'lv_node_pickup.png']
          }
        },
        capsule: {
          type: liveViewManager.CapsuleType.CAPSULE_TYPE_TEXT,
          status: 1,
          icon: 'sixt_capsule.png',
          backgroundColor: accent,
          title: data.capsule_text
        }
      }
    };
  }

  private static async openAppAgent(ctx: common.Context): Promise<WantAgent> {
    const want: Want = {
      bundleName: ctx.applicationInfo.name,
      abilityName: 'EntryAbility',
      parameters: { from: 'liveview', screen: 'cockpit' }
    };
    const info: wantAgent.WantAgentInfo = {
      wants: [want],
      actionType: wantAgent.OperationType.START_ABILITIES,
      requestCode: 0,
      actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    };
    return wantAgent.getWantAgent(info);
  }
}
