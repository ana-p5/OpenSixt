import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { textToSpeech } from '@kit.CoreSpeechKit';
import { notificationManager } from '@kit.NotificationKit';
import { vibrator } from '@kit.SensorServiceKit';
import { call } from '@kit.TelephonyKit';
import { CalendarEventInput, TripState } from '../common/Types';
import { LiveViewResult, LiveViewService } from '../widgets/LiveViewService';
import { WidgetUpdater } from '../widgets/WidgetUpdater';
import { CalendarService } from './CalendarService';
import { p2Error, p2Info, p2Warn } from './P2Log';
import { PermissionService } from './PermissionService';

const TAG: string = 'HealAlert';
const HEAL_NOTIFICATION_ID: number = 6102;
const VIBRATION_DURATION_MS: number = 600;
const DEFAULT_SIXT_SUPPORT_PHONE: string = '+498966060060'; // Public SIXT Germany customer service line

export class HealAlertReport {
  calendarUpdated: boolean = false;
  widgetUpdated: boolean = false;
  liveViewUpdated: boolean = false;
  notificationSent: boolean = false;
  vibrated: boolean = false;
  spoken: boolean = false;
  dialerSupported: boolean = false;
  dialerLaunched: boolean = false;
  summary: string = '';
}

// Native HarmonyOS NEXT Self-Heal response suite:
// 1. Updates the user's real Calendar event in place (@kit.CalendarKit updateEvent)
// 2. Publishes a high-priority system banner notification (@kit.NotificationKit)
// 3. Fires a physical haptic pulse (@kit.SensorServiceKit vibrator)
// 4. Speaks the Self-Heal voice briefing aloud (@kit.CoreSpeechKit textToSpeech)
// 5. Offers 1-tap native dialer launch to SIXT station/support (@kit.TelephonyKit call.makeCall)
export class HealAlertService {
  private static ttsEngine: textToSpeech.TextToSpeechEngine | null = null;
  private static ttsReady: boolean = false;
  private static slotInitialized: boolean = false;
  private static speakSeq: number = 0;

  // Full native HarmonyOS response when POST /v1/heal returns an updated TripState.
  static async onTripHealed(
    trip: TripState,
    ctx?: common.Context,
    autoLaunchDialer: boolean = false,
    stationPhone: string = DEFAULT_SIXT_SUPPORT_PHONE
  ): Promise<HealAlertReport> {
    const title: string = trip.live_view.alert_banner.length > 0
      ? trip.live_view.alert_banner
      : `SIXT Self-Healed · ${trip.vehicle.title}`;
    const body: string = trip.last_heal_summary.length > 0
      ? trip.last_heal_summary
      : `${trip.vehicle.title} updated for ${trip.pickup_at} at ${trip.pickup_station}`;
    const speechText: string = trip.spoken_reply.length > 0 ? trip.spoken_reply : `${title}. ${body}`;

    const report: HealAlertReport = await HealAlertService.dispatchHealAlert(
      title,
      body,
      speechText,
      trip.calendar_writeback,
      ctx,
      autoLaunchDialer,
      stationPhone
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
    speechText: string,
    calendarEvent: CalendarEventInput | null,
    ctx?: common.Context,
    autoLaunchDialer: boolean = false,
    stationPhone: string = DEFAULT_SIXT_SUPPORT_PHONE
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

    // 4. Native HarmonyOS TTS voice briefing via @kit.CoreSpeechKit.
    report.spoken = await HealAlertService.speakHealBriefing(speechText);

    // 5. Check native Telephony voice capability and optionally open SIXT dialer.
    report.dialerSupported = HealAlertService.isVoiceCallSupported();
    if (autoLaunchDialer && report.dialerSupported) {
      report.dialerLaunched = await HealAlertService.callSixtStation(stationPhone);
    }

    p2Info(TAG, `dispatchHealAlert done: cal=${report.calendarUpdated} notif=${report.notificationSent} ` +
      `vibe=${report.vibrated} tts=${report.spoken} dialer=${report.dialerLaunched}`);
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

  // Speaks the Self-Heal alert aloud using @kit.CoreSpeechKit textToSpeech.
  // Note: CoreSpeechKit TTS requires a real HarmonyOS device (gracefully returns false on emulator).
  static async speakHealBriefing(text: string): Promise<boolean> {
    const cleanText: string = text.trim();
    if (cleanText.length === 0) {
      return false;
    }

    try {
      const ready: boolean = await HealAlertService.ensureTtsEngine();
      if (!ready || HealAlertService.ttsEngine === null) {
        p2Warn(TAG, 'CoreSpeechKit TTS unavailable on this target (expected on emulator)');
        return false;
      }

      HealAlertService.speakSeq += 1;
      const speakParams: textToSpeech.SpeakParams = {
        requestId: `heal-${Date.now()}-${HealAlertService.speakSeq}`
      };
      HealAlertService.ttsEngine.speak(cleanText, speakParams);
      p2Info(TAG, `REAL CoreSpeechKit TTS speaking (${cleanText.length} chars)`);
      return true;
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Warn(TAG, `CoreSpeechKit speak failed: code=${bizErr.code} msg=${bizErr.message}`);
      return false;
    }
  }

  private static async ensureTtsEngine(): Promise<boolean> {
    if (HealAlertService.ttsReady && HealAlertService.ttsEngine !== null) {
      return true;
    }

    // Try English (en-US) first; fall back to system default Chinese (zh-CN) if en-US voice pack is absent.
    const createdEn: boolean = await HealAlertService.tryCreateTtsEngine('en-US', 0);
    if (createdEn) {
      return true;
    }
    return HealAlertService.tryCreateTtsEngine('zh-CN', 0);
  }

  private static async tryCreateTtsEngine(language: string, person: number): Promise<boolean> {
    try {
      const params: textToSpeech.CreateEngineParams = {
        language: language,
        person: person,
        online: 1
      };
      const engine: textToSpeech.TextToSpeechEngine = await textToSpeech.createEngine(params);
      const listener: textToSpeech.SpeakListener = {
        onStart(requestId: string, _response: textToSpeech.StartResponse): void {
          p2Info(TAG, `TTS onStart id=${requestId}`);
        },
        onComplete(requestId: string, _response: textToSpeech.CompleteResponse): void {
          p2Info(TAG, `TTS onComplete id=${requestId}`);
        },
        onStop(requestId: string, _response: textToSpeech.StopResponse): void {
          p2Info(TAG, `TTS onStop id=${requestId}`);
        },
        onError(requestId: string, errorCode: number, errorMessage: string): void {
          p2Warn(TAG, `TTS onError id=${requestId} code=${errorCode} msg=${errorMessage}`);
        }
      };
      engine.setListener(listener);
      HealAlertService.ttsEngine = engine;
      HealAlertService.ttsReady = true;
      p2Info(TAG, `CoreSpeechKit TTS engine initialized (${language})`);
      return true;
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Warn(TAG, `createEngine(${language}) failed: code=${bizErr.code} msg=${bizErr.message}`);
      return false;
    }
  }

  static stopSpeaking(): void {
    if (HealAlertService.ttsEngine === null) {
      return;
    }
    try {
      HealAlertService.ttsEngine.stop();
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Warn(TAG, `TTS stop warning: code=${bizErr.code} msg=${bizErr.message}`);
    }
  }

  static shutdown(): void {
    if (HealAlertService.ttsEngine !== null) {
      try {
        HealAlertService.ttsEngine.stop();
        HealAlertService.ttsEngine.shutdown();
      } catch (err) {
        const bizErr: BusinessError = err as BusinessError;
        p2Warn(TAG, `TTS shutdown warning: code=${bizErr.code} msg=${bizErr.message}`);
      }
    }
    HealAlertService.ttsEngine = null;
    HealAlertService.ttsReady = false;
  }

  // Checks if the HarmonyOS device has cellular voice capability (@kit.TelephonyKit).
  static isVoiceCallSupported(): boolean {
    try {
      return call.hasVoiceCapability();
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Warn(TAG, `hasVoiceCapability failed: code=${bizErr.code} msg=${bizErr.message}`);
      return false;
    }
  }

  // Launches the native HarmonyOS dialer pre-filled with the SIXT station / support number.
  // Uses @kit.TelephonyKit call.makeCall() (no special runtime permissions required).
  static async callSixtStation(phoneNumber: string = DEFAULT_SIXT_SUPPORT_PHONE): Promise<boolean> {
    const cleanPhone: string = phoneNumber.trim().length > 0
      ? phoneNumber.trim()
      : DEFAULT_SIXT_SUPPORT_PHONE;
    try {
      if (!call.hasVoiceCapability()) {
        p2Warn(TAG, `callSixtStation skipped: device has no voice capability (target=${cleanPhone})`);
        return false;
      }
      await call.makeCall(cleanPhone);
      p2Info(TAG, `REAL TelephonyKit dialer launched for ${cleanPhone}`);
      return true;
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Error(TAG, `call.makeCall failed: code=${bizErr.code} msg=${bizErr.message}`);
      return false;
    }
  }
}
