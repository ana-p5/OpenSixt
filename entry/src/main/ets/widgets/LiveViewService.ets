import { liveViewManager } from '@kit.LiveViewKit';
import { common, Want, wantAgent, WantAgent } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { LiveViewData } from '../common/Types';

const DOMAIN = 0x0003;
const TAG = 'SixthSenseLiveView';
const LIVE_VIEW_ID = 4271;
const SIXT_ORANGE = '#FFFF5F00';
const HEAL_BLUE = '#FF1E6FD9';
const DONE_GREEN = '#FF2E9E4F';
const ERR_ALREADY_EXISTS = 1003500006;
export const ERR_LIVE_VIEW_NOT_EXIST = 1003500009;

// Shared across the app and widget processes (each has its own memory).
const PREFS_NAME = 'sixt_liveview';
const KEY_ACTIVE = 'active';
const KEY_LAST_DATA = 'last_data';
const KEY_SEQUENCE = 'sequence';
const ERR_BAD_SEQUENCE = 1003500011;

// Live View is switched off for now (team decision, 2026-11-29): the One Tap widget and the app
// are the only trip surfaces until they stay in sync. Every start/update request stops a Live
// View that is still showing instead. Set to true to bring it back.
export const LIVE_VIEW_ENABLED: boolean = false;

export class LiveViewResult {
  ok: boolean = false;
  message: string = '';

  constructor(ok: boolean, message: string) {
    this.ok = ok;
    this.message = message;
  }
}

// Status-bar capsule + lock-screen card that follows the SIXT trip (@kit.LiveViewKit).
// Starting a Live View normally requires the app in the foreground; updates can come later.
export class LiveViewService {
  // Serialize Live View calls within a process so updates land in order.
  private static queue: Promise<void> = Promise.resolve();

  private static enqueue<T>(task: () => Promise<T>): Promise<T> {
    const run = LiveViewService.queue.then(task, task);
    LiveViewService.queue = run.then(() => {}, () => {});
    return run;
  }
  static async isEnabled(): Promise<boolean> {
    try {
      return await liveViewManager.isLiveViewEnabled();
    } catch (e) {
      const err = e as BusinessError;
      hilog.warn(DOMAIN, TAG, 'isLiveViewEnabled failed %{public}d %{public}s', err.code, err.message);
      return false;
    }
  }

  static isNotExistError(code: number): boolean {
    return code === ERR_LIVE_VIEW_NOT_EXIST;
  }

  static isActive(ctx: common.Context): boolean {
    return LiveViewService.read(ctx, KEY_ACTIVE, false) as boolean;
  }

  // Start the Live View, or update it if one is already showing (from any process).
  static startOrUpdateLiveView(ctx: common.Context, data: LiveViewData): Promise<LiveViewResult> {
    return LiveViewService.enqueue(() => LiveViewService.startOrUpdateNow(ctx, data));
  }

  private static async startOrUpdateNow(ctx: common.Context, data: LiveViewData): Promise<LiveViewResult> {
    if (!LIVE_VIEW_ENABLED) {
      await LiveViewService.stopNow(ctx);
      return new LiveViewResult(false, 'Live View is turned off in this build.');
    }
    if (!data.active) {
      await LiveViewService.stopNow(ctx);
      return new LiveViewResult(true, 'Live View not active for this trip; stopped.');
    }
    if (!await LiveViewService.isEnabled()) {
      return new LiveViewResult(false,
        'Live View is off. Enable it in Settings > Apps > SIXT > Live View, then try again.');
    }
    const lastJson = JSON.stringify(data);
    if (LiveViewService.isActive(ctx) && lastJson === (LiveViewService.read(ctx, KEY_LAST_DATA, '') as string)) {
      return new LiveViewResult(true, 'Live View unchanged');
    }
    try {
      if (LiveViewService.isActive(ctx)) {
        try {
          await LiveViewService.update(ctx, data);
          return new LiveViewResult(true, 'Live View updated');
        } catch (e) {
          if (!LiveViewService.isNotExistError((e as BusinessError).code)) {
            throw e as Error;
          }
          // User dismissed the Live View: reset local active state and recreate once below.
          hilog.info(DOMAIN, TAG, 'Live View missing (%{public}d); restarting', ERR_LIVE_VIEW_NOT_EXIST);
          LiveViewService.remember(ctx, false, '');
        }
      }
      try {
        await liveViewManager.startLiveView(await LiveViewService.build(ctx, data, LiveViewService.nextSequence(ctx)));
        LiveViewService.remember(ctx, true, lastJson);
        hilog.info(DOMAIN, TAG, 'startLiveView ok: %{public}s', data.capsule_text);
        return new LiveViewResult(true, 'Live View started');
      } catch (e) {
        if ((e as BusinessError).code !== ERR_ALREADY_EXISTS) {
          throw e as Error;
        }
        // Started earlier by the other process: take it over with an update (once, no recursion).
        await LiveViewService.update(ctx, data);
        return new LiveViewResult(true, 'Live View updated');
      }
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(DOMAIN, TAG, 'Live View failed %{public}d %{public}s', err.code, err.message);
      return new LiveViewResult(false, `Live View failed (${err.code}): ${err.message}`);
    }
  }

  // End the Live View, optionally showing a final state (e.g. "Ride is over").
  static stopLiveView(ctx: common.Context, finalData?: LiveViewData): Promise<void> {
    return LiveViewService.enqueue(() => LiveViewService.stopNow(ctx, finalData));
  }

  private static async stopNow(ctx: common.Context, finalData?: LiveViewData): Promise<void> {
    if (!LiveViewService.isActive(ctx)) {
      return;
    }
    try {
      let data = finalData;
      if (!data) {
        const json = LiveViewService.read(ctx, KEY_LAST_DATA, '') as string;
        data = json.length > 0 ? JSON.parse(json) as LiveViewData : undefined;
      }
      if (data) {
        await liveViewManager.stopLiveView(await LiveViewService.build(ctx, data, LiveViewService.nextSequence(ctx)));
        hilog.info(DOMAIN, TAG, 'stopLiveView ok');
      }
    } catch (e) {
      const err = e as BusinessError;
      if (LiveViewService.isNotExistError(err.code)) {
        hilog.info(DOMAIN, TAG, 'stopLiveView skipped: Live View already dismissed');
      } else {
        hilog.error(DOMAIN, TAG, 'stopLiveView failed %{public}d %{public}s', err.code, err.message);
      }
    }
    LiveViewService.remember(ctx, false, '');
  }

  // Strictly increasing across processes: one more than the last stored value, and never below
  // the current time in seconds (covers updates made by the other process).
  private static nextSequence(ctx: common.Context): number {
    const last = LiveViewService.read(ctx, KEY_SEQUENCE, 0) as number;
    const seq = Math.max(last + 1, Math.floor(Date.now() / 1000));
    LiveViewService.write(ctx, KEY_SEQUENCE, seq);
    return seq;
  }

  private static async update(ctx: common.Context, data: LiveViewData): Promise<void> {
    let seq = LiveViewService.nextSequence(ctx);
    try {
      await liveViewManager.updateLiveView(await LiveViewService.build(ctx, data, seq));
    } catch (e) {
      if ((e as BusinessError).code !== ERR_BAD_SEQUENCE) {
        throw e as Error;
      }
      // The other process updated in the meantime; jump ahead and retry once.
      LiveViewService.write(ctx, KEY_SEQUENCE, seq + 100);
      seq = LiveViewService.nextSequence(ctx);
      await liveViewManager.updateLiveView(await LiveViewService.build(ctx, data, seq));
    }
    LiveViewService.remember(ctx, true, JSON.stringify(data));
    hilog.info(DOMAIN, TAG, 'updateLiveView ok (#%{public}d): %{public}s', seq, data.capsule_text);
  }

  private static async build(ctx: common.Context, data: LiveViewData, sequence: number): Promise<liveViewManager.LiveView> {
    const healed = data.alert_banner.length > 0;
    const done = data.progress_percent >= 100;
    const accent = healed ? HEAL_BLUE : (done ? DONE_GREEN : SIXT_ORANGE);
    const content: liveViewManager.RichText[] = [{ text: data.subtitle }];
    if (healed) {
      content.push({ text: ` | ${data.alert_banner}`, textColor: HEAL_BLUE });
    }
    return {
      id: LIVE_VIEW_ID,
      // No car-rental scenario exists in Live View Kit; PICK_UP (collect an order) is the closest fit.
      event: 'PICK_UP',
      sequence: sequence,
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
      parameters: { from: 'liveview', screen: 'booking' }
    };
    const info: wantAgent.WantAgentInfo = {
      wants: [want],
      actionType: wantAgent.OperationType.START_ABILITIES,
      requestCode: 0,
      actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    };
    return wantAgent.getWantAgent(info);
  }

  private static read(ctx: common.Context, key: string, fallback: preferences.ValueType): preferences.ValueType {
    try {
      // The app and widget processes each cache preferences; reload to see the other's writes.
      preferences.removePreferencesFromCacheSync(ctx, { name: PREFS_NAME });
      return preferences.getPreferencesSync(ctx, { name: PREFS_NAME }).getSync(key, fallback);
    } catch (e) {
      return fallback;
    }
  }

  private static write(ctx: common.Context, key: string, value: preferences.ValueType): void {
    try {
      preferences.removePreferencesFromCacheSync(ctx, { name: PREFS_NAME });
      const p = preferences.getPreferencesSync(ctx, { name: PREFS_NAME });
      p.putSync(key, value);
      p.flushSync();
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'Saving %{public}s failed: %{public}s', key, JSON.stringify(e));
    }
  }

  private static remember(ctx: common.Context, active: boolean, lastJson: string): void {
    try {
      preferences.removePreferencesFromCacheSync(ctx, { name: PREFS_NAME });
      const p = preferences.getPreferencesSync(ctx, { name: PREFS_NAME });
      p.putSync(KEY_ACTIVE, active);
      p.putSync(KEY_LAST_DATA, lastJson);
      p.flushSync();
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'Saving Live View state failed: %{public}s', JSON.stringify(e));
    }
  }
}
