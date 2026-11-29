import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { notificationManager } from '@kit.NotificationKit';
import { vibrator } from '@kit.SensorServiceKit';
import { CalendarEventInput, TripState } from '../common/Types';
import { LiveViewResult, LiveViewService } from '../widgets/LiveViewService';
import { WidgetUpdater } from '../widgets/WidgetUpdater';
import { CalendarService } from './CalendarService';
import { p2Error, p2Info, p2Warn } from './P2Log';
import { PermissionService } from './PermissionService';

const TAG: string = 'HealAlert';
const HEAL_NOTIFICATION_ID: number = 6102;
const VIBRATION_DURATION_MS: number = 600;

export class HealAlertReport {
  calendarUpdated: boolean = false;
  widgetUpdated: boolean = false;
  liveViewUpdated: boolean = false;
  notificationSent: boolean = false;
  vibrated: boolean = false;
  summary: string = '';
}

// Native HarmonyOS NEXT Self-Heal response suite:
// 1. Updates the user's real Calendar event in place (@kit.CalendarKit updateEvent)
// 2. Publishes a high-priority system banner notification (@kit.NotificationKit)
// 3. Fires a physical haptic pulse (@kit.SensorServiceKit vibrator)
export class HealAlertService {
  private static slotInitialized: boolean = false;

  // Full native HarmonyOS response when POST /v1/heal returns an updated TripState.
  static async onTripHealed(
    trip: TripState,
    ctx?: common.Context
  ): Promise<HealAlertReport> {
    const title: string = trip.live_view.alert_banner.length > 0
      ? trip.live_view.alert_banner
      : `SIXT Self-Healed · ${trip.vehicle.title}`;
    const body: string = trip.last_heal_summary.length > 0
      ? trip.last_heal_summary
      : `${trip.vehicle.title} updated for ${trip.pickup_at} at ${trip.pickup_station}`;

    const report: HealAlertReport = await HealAlertService.dispatchHealAlert(
      title,
      body,
      trip.calendar_writeback,
      ctx
    );

    const resolvedCtx: common.Context | null = PermissionService.resolveContext(ctx);
    if (resolvedCtx !== null) {
      try {
        await WidgetUpdater.pushTripToWidget(resolvedCtx, trip);
        report.widgetUpdated = true;
      } catch (widgetErr) {
        const bizErr: BusinessError = widgetErr as BusinessError;
        p2Warn(TAG, `WidgetUpdater.pushTripToWidget failed: code=${bizErr.code} msg=${bizErr.message}`);
      }
      try {
        const lvRes: LiveViewResult = await LiveViewService.startOrUpdateLiveView(resolvedCtx, trip.live_view);
        report.liveViewUpdated = lvRes.ok;
      } catch (lvErr) {
        const bizErr: BusinessError = lvErr as BusinessError;
        p2Warn(TAG, `LiveViewService update failed: code=${bizErr.code} msg=${bizErr.message}`);
      }
    }
    return report;
  }

  // Triggerable directly from TripWatchService or DevServicesPage with explicit strings + calendar writeback.
  static async dispatchHealAlert(
    title: string,
    body: string,
    calendarEvent: CalendarEventInput | null,
    ctx?: common.Context
  ): Promise<HealAlertReport> {
    const report: HealAlertReport = new HealAlertReport();
    report.summary = `${title} — ${body}`;

    // 1. Update real HarmonyOS Calendar event in place (if calendar_writeback provided).
    if (calendarEvent !== null && calendarEvent.title.length > 0) {
      report.calendarUpdated = await CalendarService.syncHealedRental(calendarEvent, ctx);
    }

    // 2. Haptic alert via @kit.SensorServiceKit.
    report.vibrated = await HealAlertService.vibrateHealAlert();

    // 3. System banner notification via @kit.NotificationKit.
    report.notificationSent = await HealAlertService.publishNotification(title, body, ctx);

    p2Info(TAG, `dispatchHealAlert done: cal=${report.calendarUpdated} notif=${report.notificationSent} ` +
      `vibe=${report.vibrated}`);
    return report;
  }

  // Publishes a high-priority SERVICE_INFORMATION banner notification via @kit.NotificationKit.
  static async publishNotification(
    title: string,
    text: string,
    ctx?: common.Context,
    notificationId: number = HEAL_NOTIFICATION_ID
  ): Promise<boolean> {
    try {
      let enabled: boolean = await notificationManager.isNotificationEnabled();
      if (!enabled) {
        const uiCtx: common.UIAbilityContext | null = PermissionService.getContext();
        if (uiCtx !== null) {
          try {
            await notificationManager.requestEnableNotification(uiCtx);
            enabled = await notificationManager.isNotificationEnabled();
          } catch (reqErr) {
            const bizErr: BusinessError = reqErr as BusinessError;
            p2Warn(TAG, `requestEnableNotification declined/failed: code=${bizErr.code} msg=${bizErr.message}`);
          }
        } else if (ctx !== undefined) {
          p2Warn(TAG, 'notifications disabled and no UIAbilityContext to prompt user');
        }
      }

      if (!enabled) {
        p2Warn(TAG, 'publishNotification skipped: notifications disabled by user');
        return false;
      }

      if (!HealAlertService.slotInitialized) {
        try {
          await notificationManager.addSlot(notificationManager.SlotType.SERVICE_INFORMATION);
          HealAlertService.slotInitialized = true;
        } catch (slotErr) {
          const bizErr: BusinessError = slotErr as BusinessError;
          p2Warn(TAG, `addSlot warning (continuing): code=${bizErr.code} msg=${bizErr.message}`);
        }
      }

      const request: notificationManager.NotificationRequest = {
        id: notificationId,
        notificationSlotType: notificationManager.SlotType.SERVICE_INFORMATION,
        content: {
          notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
          normal: {
            title: title,
            text: text,
            additionalText: 'SIXT Sixth Sense'
          }
        }
      };

      await notificationManager.publish(request);
      p2Info(TAG, `REAL notification published: id=${notificationId} title="${title}"`);
      return true;
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Error(TAG, `publishNotification failed: code=${bizErr.code} msg=${bizErr.message}`);
      return false;
    }
  }

  // Triggers a physical haptic pulse via @kit.SensorServiceKit vibrator.
  static async vibrateHealAlert(durationMs: number = VIBRATION_DURATION_MS): Promise<boolean> {
    try {
      const effect: vibrator.VibrateTime = {
        type: 'time',
        duration: durationMs
      };
      const attr: vibrator.VibrateAttribute = {
        id: 0,
        usage: 'alarm'
      };
      await vibrator.startVibration(effect, attr);
      p2Info(TAG, `REAL haptic vibration fired (${durationMs}ms)`);
      return true;
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Warn(TAG, `vibrator unavailable/failed: code=${bizErr.code} msg=${bizErr.message}`);
      return false;
    }
  }
}
