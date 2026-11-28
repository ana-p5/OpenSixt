import { AbilityConstant, common, Want } from '@kit.AbilityKit';
import { ContinuationPacket } from '../common/Types';
import { TripSessionStore } from '../widgets/WidgetController';
import { KEY_WIDGET_SCREEN, KEY_WIDGET_SEQ, KEY_WIDGET_SESSION } from '../widgets/WidgetLaunch';
import { p2Info, p2Warn } from './P2Log';

const TAG: string = 'Continuation';
const PARAM_SESSION_ID: string = 'sixt_session_id';
const PARAM_ACTIVE_SCREEN: string = 'sixt_active_screen';
const PARAM_RESERVATION_ID: string = 'sixt_reservation_id';
const DEFAULT_SCREEN: string = 'copilot';

export const KEY_CONTINUE_SESSION: string = 'continueSessionId';
export const KEY_CONTINUE_SCREEN: string = 'continueScreen';
export const KEY_CONTINUE_SEQ: string = 'continueSeq';

function readStringParam(want: Want, key: string): string {
  const value: Object | undefined = want.parameters?.[key];
  return typeof value === 'string' ? value.trim() : '';
}

// HarmonyOS NEXT Distributed App Continuation helper (UIAbility.onContinue -> Phone/Tablet/HiCar).
// Keeps the minimal ContinuationPacket in memory, serializes it into onContinue's wantParam,
// and hydrates both Continuation and WidgetLaunch AppStorage keys on the receiving device.
export class ContinuationService {
  private static activePacket: ContinuationPacket | null = null;

  static setActiveTrip(sessionId: string, activeScreen: string, reservationId: string): void {
    const cleanSession: string = sessionId.trim();
    if (cleanSession.length === 0) {
      ContinuationService.clearActiveTrip();
      return;
    }
    const cleanScreen: string = activeScreen.trim().length > 0 ? activeScreen.trim() : DEFAULT_SCREEN;
    const cleanReservation: string = reservationId.trim();
    ContinuationService.activePacket = {
      session_id: cleanSession,
      active_screen: cleanScreen,
      reservation_id: cleanReservation
    };
    p2Info(TAG, `Active continuation packet set: session=${cleanSession} screen=${cleanScreen} res=${cleanReservation}`);
  }

  static clearActiveTrip(): void {
    ContinuationService.activePacket = null;
    p2Info(TAG, 'Active continuation packet cleared');
  }

  static currentPacket(): ContinuationPacket | null {
    const current: ContinuationPacket | null = ContinuationService.activePacket;
    if (current === null) {
      return null;
    }
    return {
      session_id: current.session_id,
      active_screen: current.active_screen,
      reservation_id: current.reservation_id
    };
  }

  static writeToWantParam(wantParam: Record<string, Object>): boolean {
    const current: ContinuationPacket | null = ContinuationService.activePacket;
    if (current === null || current.session_id.length === 0) {
      p2Info(TAG, 'writeToWantParam: no active trip session, returning false (MISMATCH)');
      return false;
    }
    wantParam[PARAM_SESSION_ID] = current.session_id;
    wantParam[PARAM_ACTIVE_SCREEN] = current.active_screen;
    wantParam[PARAM_RESERVATION_ID] = current.reservation_id;
    p2Info(TAG, `writeToWantParam: serialized session=${current.session_id} screen=${current.active_screen}`);
    return true;
  }

  static handleIncomingWant(
    ctx: common.Context,
    want: Want,
    launchParam: AbilityConstant.LaunchParam
  ): boolean {
    const isContinuationLaunch: boolean =
      launchParam.launchReason === AbilityConstant.LaunchReason.CONTINUATION;
    const sessionId: string = readStringParam(want, PARAM_SESSION_ID);

    if (!isContinuationLaunch && sessionId.length === 0) {
      return false;
    }
    if (sessionId.length === 0) {
      p2Warn(TAG, 'Received CONTINUATION launch without sixt_session_id');
      return false;
    }

    const rawScreen: string = readStringParam(want, PARAM_ACTIVE_SCREEN);
    const activeScreen: string = rawScreen.length > 0 ? rawScreen : DEFAULT_SCREEN;
    const reservationId: string = readStringParam(want, PARAM_RESERVATION_ID);

    ContinuationService.setActiveTrip(sessionId, activeScreen, reservationId);

    AppStorage.setOrCreate<string>(KEY_CONTINUE_SESSION, sessionId);
    AppStorage.setOrCreate<string>(KEY_CONTINUE_SCREEN, activeScreen);
    const continueSeq: number = AppStorage.get<number>(KEY_CONTINUE_SEQ) ?? 0;
    AppStorage.setOrCreate<number>(KEY_CONTINUE_SEQ, continueSeq + 1);

    // Mirror into WidgetLaunch AppStorage keys + TripSessionStore so SixtHomePage hydrates seamlessly.
    AppStorage.setOrCreate<string>(KEY_WIDGET_SESSION, sessionId);
    AppStorage.setOrCreate<string>(KEY_WIDGET_SCREEN, activeScreen);
    const widgetSeq: number = AppStorage.get<number>(KEY_WIDGET_SEQ) ?? 0;
    AppStorage.setOrCreate<number>(KEY_WIDGET_SEQ, widgetSeq + 1);

    if (sessionId !== 'mock-session') {
      try {
        TripSessionStore.setSessionId(ctx, sessionId);
      } catch (_err) {
        p2Warn(TAG, `TripSessionStore.setSessionId warning for session=${sessionId}`);
      }
    }

    p2Info(TAG, `Hydrated incoming continuation: session=${sessionId} screen=${activeScreen} ` +
      `launchReason=${launchParam.launchReason}`);
    return true;
  }
}
