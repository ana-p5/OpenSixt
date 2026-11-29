import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { workScheduler } from '@kit.BackgroundTasksKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { http } from '@kit.NetworkKit';
import { BackendConfig } from '../common/BackendConfig';
import { TripApi } from '../common/TripApi';
import { CalendarEventInput, HealRequest, TripState } from '../common/Types';
import { WidgetUpdater } from '../widgets/WidgetUpdater';
import { CalendarService } from './CalendarService';
import { ContextResult } from './ContextResult';
import { HealAlertService } from './HealAlertService';
import { p2Error, p2Info, p2Warn } from './P2Log';
import { PermissionService } from './PermissionService';

const TAG: string = 'TripWatch';
const WATCH_PREFS_NAME: string = 'sixt_trip_watch';
const KEY_WATCH_STATE: string = 'watch_state_json';
const WORK_ID_TRIP_WATCH: number = 6101;
const WORK_ABILITY_NAME: string = 'TripWatchWorkAbility';
const DEFAULT_BUNDLE_NAME: string = 'com.example.opensixt';
const WORK_MIN_CYCLE_MS: number = 20 * 60 * 1000; // HarmonyOS WorkScheduler minimum deferred repeat cycle (20 min)
const DEFAULT_FOREGROUND_POLL_MS: number = 45 * 1000; // 45s foreground watchdog interval for responsive demos
const HTTP_TIMEOUT_MS: number = 10000;
const FLIGHT_SHIFT_THRESHOLD_MIN: number = 20;
const FLIGHT_DELAY_THRESHOLD_MIN: number = 25;
const SEVERE_WIND_KMH: number = 50;


export type HealTriggerListener = (healReq: HealRequest, report: WatchCheckReport) => void;

export class TripWatchConfig {
  sessionId: string = '';
  flightCode: string = '';            // e.g. "LH123" (auto-extracted from calendar if empty)
  destinationName: string = '';      // From the backend trip; '' if unknown
  destinationLat: number = NaN;       // NaN = unknown: no weather check (no made-up destination)
  destinationLon: number = NaN;
  baselineTempC: number = NaN;        // From the backend trip; NaN = no temperature-drop rule
  baselineIsWinter: boolean = false;
  pollIntervalMs: number = DEFAULT_FOREGROUND_POLL_MS;
}

export class WeatherSnapshot {
  temperatureC: number = 0;
  windSpeedKmh: number = 0;
  weatherCode: number = 0;
  label: string = '';
  severe: boolean = false;
  winter: boolean = false;
  observedAt: string = '';
  simulated: boolean = false;
}

export class FlightStatusSnapshot {
  flightCode: string = '';
  status: string = 'unknown';         // "scheduled" | "active" | "delayed" | "cancelled" | "unknown"
  delayMinutes: number = 0;
  source: string = 'unconfigured';    // "aviationstack" | "calendar_shift" | "simulated" | "unconfigured"
  simulated: boolean = true;
}

export class WatchCheckReport {
  checkedAtIso: string = '';
  weather: WeatherSnapshot | null = null;
  flight: FlightStatusSnapshot | null = null;
  calendarShiftMinutes: number = 0;
  triggeredHeal: HealRequest | null = null;
  note: string = '';
}

// Persisted across app restarts and WorkScheduler background wakeups in ArkData preferences.
interface PersistedWatchState {
  sessionId?: string;
  flightCode?: string;
  destinationName?: string;
  destinationLat?: number;
  destinationLon?: number;
  baselineTempC?: number;
  baselineIsWinter?: boolean;
  pollIntervalMs?: number;
  baselineFlightStartMs?: number;
  baselineFlightTitle?: string;
}

// Strict-ArkTS interfaces for Open-Meteo current forecast JSON response
interface OpenMeteoCurrent {
  time?: string;
  temperature_2m?: number;
  wind_speed_10m?: number;
  weather_code?: number;
}

interface OpenMeteoResponse {
  current?: OpenMeteoCurrent;
}

// Strict-ArkTS interfaces for optional free-tier Aviationstack JSON response
interface AviationstackLeg {
  delay?: number | null;
  estimated?: string | null;
}

interface AviationstackItem {
  flight_status?: string;
  departure?: AviationstackLeg;
  arrival?: AviationstackLeg;
}

interface AviationstackResponse {
  data?: AviationstackItem[];
}

function describeWmoCode(code: number): string {
  if (code === 0) {
    return 'Clear sky';
  }
  if (code >= 1 && code <= 3) {
    return 'Partly cloudy';
  }
  if (code === 45 || code === 48) {
    return 'Fog / rime';
  }
  if (code >= 51 && code <= 55) {
    return 'Drizzle';
  }
  if (code === 56 || code === 57 || code === 66 || code === 67) {
    return 'Freezing rain';
  }
  if (code >= 61 && code <= 65) {
    return code >= 63 ? 'Heavy rain' : 'Rain';
  }
  if ((code >= 71 && code <= 77) || code === 85 || code === 86) {
    return 'Snowfall';
  }
  if (code >= 80 && code <= 82) {
    return code === 82 ? 'Violent rain showers' : 'Rain showers';
  }
  if (code >= 95 && code <= 99) {
    return 'Thunderstorm';
  }
  return `Weather code ${code}`;
}

function isWinterWmoCode(code: number): boolean {
  return code === 56 || code === 57 || code === 66 || code === 67 ||
    (code >= 71 && code <= 77) || code === 85 || code === 86;
}

function isSevereWmoCode(code: number): boolean {
  return isWinterWmoCode(code) || code === 65 || code === 82 || (code >= 95 && code <= 99);
}

// Extracts an IATA flight code like "LH123" or "BA 952" from calendar/OCR text.
export function extractFlightCode(text: string): string {
  const match: RegExpMatchArray | null = text.match(new RegExp('\\b([A-Z]{2})\\s?(\\d{2,4})\\b'));
  if (match !== null && match.length >= 3) {
    return `${match[1]}${match[2]}`;
  }
  return '';
}

function findPrimaryFlightEvent(events: CalendarEventInput[], flightCode: string): CalendarEventInput | null {
  const targetCode: string = flightCode.toUpperCase();
  for (const ev of events) {
    const titleUpper: string = ev.title.toUpperCase();
    if (targetCode.length > 0 && titleUpper.replace(new RegExp('\\s+', 'g'), '').includes(targetCode)) {
      return ev;
    }
  }
  for (const ev of events) {
    const lower: string = `${ev.title} ${ev.location}`.toLowerCase();
    if (lower.includes('flight') || lower.includes('airport') ||
      extractFlightCode(ev.title).length > 0) {
      return ev;
    }
  }
  return null;
}

// Proactive Trip Watchdog ("cron") for HarmonyOS NEXT:
// - Schedules a real @kit.BackgroundTasksKit WorkScheduler deferred task (20m OS cycle)
// - Runs a foreground polling timer (45s default) for live demo responsiveness
// - Monitors 3 signals:
//   1. REAL live Open-Meteo weather at destination (free, zero API key)
//   2. REAL on-device @kit.CalendarKit flight time shift detection
//   3. Optional free-tier Aviationstack flight status API (runtime key, never committed)
//      with clearly labeled simulated fallback / manual demo triggers
export class TripWatchService {
  private static config: TripWatchConfig = new TripWatchConfig();
  private static listener: HealTriggerListener | null = null;
  private static timerId: number = -1;
  private static workSchedulerRegistered: boolean = false;
  private static flightApiKey: string = ''; // Runtime-only optional Aviationstack free key; never hardcode
  private static baselineFlightTitle: string = '';
  private static baselineFlightStartMs: number = -1;
  private static lastEmittedSignature: string = '';
  private static lastReport: WatchCheckReport | null = null;

  // Optionally configure a free Aviationstack API key at runtime (kept in memory only).
  static setFlightApiKey(apiKey: string): void {
    TripWatchService.flightApiKey = apiKey.trim();
    p2Info(TAG, TripWatchService.flightApiKey.length > 0
      ? 'Runtime flight status API key configured'
      : 'Runtime flight status API key cleared (using Calendar shift only)');
  }

  static hasFlightApiKey(): boolean {
    return TripWatchService.flightApiKey.length > 0;
  }

  // Convenience helper: builds TripWatchConfig directly from a staged/confirmed TripState.
  // TripState has no destination coordinates, so the weather check only runs when a caller passes them.
  static configFromTrip(
    trip: TripState,
    destLat: number = NaN,
    destLon: number = NaN
  ): TripWatchConfig {
    const cfg: TripWatchConfig = new TripWatchConfig();
    cfg.sessionId = trip.session_id;
    cfg.destinationName = trip.world.destination_name;
    cfg.destinationLat = destLat;
    cfg.destinationLon = destLon;
    cfg.baselineTempC = trip.world.temp_min_c;
    cfg.baselineIsWinter = trip.world.is_winter;
    cfg.flightCode = extractFlightCode(trip.calendar_writeback.title);
    return cfg;
  }

  // Starts both the real HarmonyOS WorkScheduler deferred task and the foreground watchdog timer.
  // Returns true if the native @kit.BackgroundTasksKit WorkScheduler task registered cleanly.
  static async startWatching(
    config: TripWatchConfig,
    onHealTriggered: HealTriggerListener,
    ctx?: common.Context
  ): Promise<boolean> {
    TripWatchService.stopForegroundTimer();
    TripWatchService.config = config;
    TripWatchService.listener = onHealTriggered;
    TripWatchService.lastEmittedSignature = '';
    TripWatchService.persistState(ctx);

    await TripWatchService.captureCalendarBaseline(ctx);

    const intervalMs: number = config.pollIntervalMs >= 5000
      ? config.pollIntervalMs
      : DEFAULT_FOREGROUND_POLL_MS;
    TripWatchService.timerId = setInterval(() => {
      TripWatchService.checkNow(ctx).catch((err: Error) => {
        p2Warn(TAG, `periodic checkNow error: ${err.message}`);
      });
    }, intervalMs);

    const scheduled: boolean = TripWatchService.registerWorkScheduler(ctx);
    p2Info(TAG, `watchdog started: session=${config.sessionId} flight=${config.flightCode || 'auto'} ` +
      `dest="${config.destinationName}" fgPollMs=${intervalMs} workScheduler=${scheduled}`);
    return scheduled;
  }

  static stopForegroundTimer(): void {
    if (TripWatchService.timerId >= 0) {
      clearInterval(TripWatchService.timerId);
      TripWatchService.timerId = -1;
    }
  }

  static stopWatching(cancelBackgroundWork: boolean = true, ctx?: common.Context): void {
    TripWatchService.stopForegroundTimer();
    TripWatchService.listener = null;
    if (cancelBackgroundWork) {
      TripWatchService.cancelWorkScheduler(ctx);
      TripWatchService.clearPersistedState(ctx);
      TripWatchService.config = new TripWatchConfig();
      TripWatchService.baselineFlightStartMs = -1;
      TripWatchService.baselineFlightTitle = '';
    }
    p2Info(TAG, `watchdog stopped (cancelBackgroundWork=${cancelBackgroundWork})`);
  }

  static isWatching(): boolean {
    return TripWatchService.timerId >= 0 || TripWatchService.workSchedulerRegistered;
  }

  static isWorkSchedulerActive(): boolean {
    return TripWatchService.workSchedulerRegistered;
  }

  static latestReport(): WatchCheckReport | null {
    return TripWatchService.lastReport;
  }

  // Registers a real @kit.BackgroundTasksKit deferred repeating task (20m OS minimum cycle).
  static registerWorkScheduler(ctx?: common.Context): boolean {
    try {
      const bundleName: string = TripWatchService.resolveBundleName(ctx);
      const workInfo: workScheduler.WorkInfo = {
        workId: WORK_ID_TRIP_WATCH,
        bundleName: bundleName,
        abilityName: WORK_ABILITY_NAME,
        networkType: workScheduler.NetworkType.NETWORK_TYPE_ANY,
        isRepeat: true,
        repeatCycleTime: WORK_MIN_CYCLE_MS,
        isPersisted: true
      };
      workScheduler.startWork(workInfo);
      TripWatchService.workSchedulerRegistered = true;
      p2Info(TAG, `REAL WorkScheduler registered: workId=${WORK_ID_TRIP_WATCH} bundle=${bundleName} cycleMs=${WORK_MIN_CYCLE_MS}`);
      return true;
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      TripWatchService.workSchedulerRegistered = false;
      p2Warn(TAG, `workScheduler.startWork unavailable/failed: code=${bizErr.code} msg=${bizErr.message}`);
      return false;
    }
  }

  static cancelWorkScheduler(ctx?: common.Context): void {
    try {
      const bundleName: string = TripWatchService.resolveBundleName(ctx);
      const workInfo: workScheduler.WorkInfo = {
        workId: WORK_ID_TRIP_WATCH,
        bundleName: bundleName,
        abilityName: WORK_ABILITY_NAME
      };
      workScheduler.stopWork(workInfo, false);
      TripWatchService.workSchedulerRegistered = false;
      p2Info(TAG, `WorkScheduler cancelled: workId=${WORK_ID_TRIP_WATCH}`);
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Warn(TAG, `workScheduler.stopWork warning: code=${bizErr.code} msg=${bizErr.message}`);
    }
  }

  // Executes POST /v1/heal against the configured backend and triggers the full native HarmonyOS
  // heal suite (Calendar update, FormKit widget refresh, Live View update, Notification, Haptics, TTS).
  static async executeAutoHeal(
    req: HealRequest,
    ctx?: common.Context
  ): Promise<TripState | null> {
    const resolvedCtx: common.Context | null = PermissionService.resolveContext(ctx);
    if (resolvedCtx === null || req.session_id.length === 0) {
      p2Warn(TAG, 'executeAutoHeal skipped: missing context or session_id');
      return null;
    }
    try {
      const backendCfg: BackendConfig = BackendConfig.load(resolvedCtx);
      if (backendCfg.useMock || backendCfg.baseUrl.length === 0) {
        p2Warn(TAG, 'executeAutoHeal: backend useMock=true; firing local native alert without HTTP call');
        await HealAlertService.dispatchHealAlert(
          `SIXT Trip Alert · ${req.trigger}`,
          req.detail,
          `Heads up. ${req.detail}.`,
          null,
          resolvedCtx
        );
        return null;
      }
      const api: TripApi = new TripApi(backendCfg.baseUrl);
      const healedTrip: TripState = await api.heal(req.session_id, req.trigger, req.detail);
      await HealAlertService.onTripHealed(healedTrip, resolvedCtx);
      try {
        await WidgetUpdater.pushTripToWidget(resolvedCtx, healedTrip);
      } catch (widgetErr) {
        const we: BusinessError = widgetErr as BusinessError;
        p2Warn(TAG, `WidgetUpdater.pushTripToWidget after heal failed: code=${we.code} msg=${we.message}`);
      }
      p2Info(TAG, `REAL auto-heal succeeded: reservation=${healedTrip.reservation_id} status=${healedTrip.status}`);
      return healedTrip;
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Error(TAG, `executeAutoHeal failed: code=${bizErr.code} msg=${bizErr.message}`);
      await HealAlertService.publishNotification(
        `SIXT Trip Alert · ${req.trigger}`,
        req.detail,
        resolvedCtx
      );
      return null;
    }
  }

  // Called by TripWatchWorkAbility.onWorkStart() when HarmonyOS wakes the deferred task.
  static async runBackgroundWorkCheck(ctx: common.Context): Promise<WatchCheckReport> {
    TripWatchService.restoreStateIfNeeded(ctx);
    p2Info(TAG, `WorkScheduler background check executing (session=${TripWatchService.config.sessionId || 'none'})`);
    const report: WatchCheckReport = await TripWatchService.checkNow(ctx);
    if (report.triggeredHeal !== null && TripWatchService.listener === null) {
      if (report.triggeredHeal.session_id.length > 0) {
        await TripWatchService.executeAutoHeal(report.triggeredHeal, ctx);
      } else {
        await HealAlertService.publishNotification(
          `SIXT Trip Alert · ${report.triggeredHeal.trigger}`,
          report.triggeredHeal.detail,
          ctx
        );
      }
    }
    return report;
  }

  // Runs one full check cycle across:
  // 1) Live Open-Meteo weather (free, keyless)
  // 2) On-device Calendar flight-time shift detection
  // 3) Optional Aviationstack live flight delay check (if runtime key set)
  static async checkNow(ctx?: common.Context): Promise<WatchCheckReport> {
    TripWatchService.restoreStateIfNeeded(ctx);
    const report: WatchCheckReport = new WatchCheckReport();
    report.checkedAtIso = new Date().toISOString();

    const cfg: TripWatchConfig = TripWatchService.config;
    const notes: string[] = [];

    // 1. Live Open-Meteo weather check (real HTTP via @kit.NetworkKit, zero API key),
    //    only when the destination coordinates are known.
    const hasDestination: boolean = !Number.isNaN(cfg.destinationLat) && !Number.isNaN(cfg.destinationLon);
    const weather: WeatherSnapshot | null = hasDestination
      ? await TripWatchService.fetchLiveWeather(cfg.destinationLat, cfg.destinationLon)
      : null;
    report.weather = weather;
    if (!hasDestination) {
      notes.push('weather=skipped(no destination coordinates)');
    } else if (weather !== null) {
      notes.push(`weather=${weather.label} ${weather.temperatureC.toFixed(1)}C wind=${weather.windSpeedKmh.toFixed(0)}km/h`);
    } else {
      notes.push('weather=unavailable');
    }

    // 2. On-device Calendar flight-shift check via @kit.CalendarKit
    const shiftMin: number = await TripWatchService.detectCalendarFlightShift(ctx);
    report.calendarShiftMinutes = shiftMin;
    if (shiftMin !== 0) {
      notes.push(`calendarShift=${shiftMin > 0 ? '+' : ''}${shiftMin}m`);
    }

    // 3. Optional live Aviationstack flight delay check (only if runtime key configured)
    let flightSnap: FlightStatusSnapshot = new FlightStatusSnapshot();
    flightSnap.flightCode = cfg.flightCode;
    if (TripWatchService.flightApiKey.length > 0 && cfg.flightCode.length > 0) {
      flightSnap = await TripWatchService.fetchLiveFlightStatus(cfg.flightCode, TripWatchService.flightApiKey);
      notes.push(`flightApi=${flightSnap.status} delay=${flightSnap.delayMinutes}m`);
    } else if (shiftMin >= FLIGHT_SHIFT_THRESHOLD_MIN) {
      flightSnap.status = 'delayed';
      flightSnap.delayMinutes = shiftMin;
      flightSnap.source = 'calendar_shift';
      flightSnap.simulated = false;
    } else {
      flightSnap.status = 'monitoring';
      flightSnap.source = 'calendar_shift';
      flightSnap.simulated = false;
      notes.push('flightApi=no-key(calendar-watch)');
    }
    report.flight = flightSnap;

    // Decide whether a HealRequest should fire (prioritize flight delay over weather alert).
    let healReq: HealRequest | null = null;
    if (flightSnap.status === 'cancelled') {
      const codeLabel: string = flightSnap.flightCode.length > 0 ? flightSnap.flightCode : 'Flight';
      healReq = {
        session_id: cfg.sessionId,
        trigger: 'flight_delay',
        detail: `${codeLabel} cancelled — re-staging pickup window`
      };
    } else if (flightSnap.delayMinutes >= FLIGHT_DELAY_THRESHOLD_MIN) {
      const codeLabel: string = flightSnap.flightCode.length > 0 ? flightSnap.flightCode : 'Flight';
      healReq = {
        session_id: cfg.sessionId,
        trigger: 'flight_delay',
        detail: `${codeLabel} delayed +${flightSnap.delayMinutes}m (${flightSnap.source})`
      };
    } else if (shiftMin >= FLIGHT_SHIFT_THRESHOLD_MIN) {
      const codeLabel: string = cfg.flightCode.length > 0 ? cfg.flightCode : 'Calendar flight';
      healReq = {
        session_id: cfg.sessionId,
        trigger: 'flight_delay',
        detail: `${codeLabel} shifted +${shiftMin}m in HarmonyOS Calendar`
      };
    } else if (weather !== null && TripWatchService.shouldTriggerWeatherHeal(weather, cfg)) {
      healReq = {
        session_id: cfg.sessionId,
        trigger: 'weather_alert',
        detail: `${weather.label} (${weather.temperatureC.toFixed(1)}°C, ${weather.windSpeedKmh.toFixed(0)} km/h)` +
          (cfg.destinationName.length > 0 ? ` at ${cfg.destinationName}` : '')
      };
    }

    report.triggeredHeal = healReq;
    report.note = notes.join(' | ');
    TripWatchService.lastReport = report;

    if (healReq !== null) {
      TripWatchService.emitHealIfNew(healReq, report);
    }

    p2Info(TAG, `checkNow complete: ${report.note} trigger=${healReq !== null ? healReq.trigger : 'none'}`);
    return report;
  }

  // Queries Open-Meteo (free, no API key) via @kit.NetworkKit http.createHttp().
  static async fetchLiveWeather(latitude: number, longitude: number): Promise<WeatherSnapshot | null> {
    const httpReq: http.HttpRequest = http.createHttp();
    const url: string = `https://api.open-meteo.com/v1/forecast?latitude=${latitude.toFixed(4)}` +
      `&longitude=${longitude.toFixed(4)}&current=temperature_2m,wind_speed_10m,weather_code`;
    try {
      const opts: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        connectTimeout: HTTP_TIMEOUT_MS,
        readTimeout: HTTP_TIMEOUT_MS,
        expectDataType: http.HttpDataType.STRING
      };
      const resp: http.HttpResponse = await httpReq.request(url, opts);
      if (resp.responseCode !== 200) {
        p2Warn(TAG, `Open-Meteo HTTP status ${resp.responseCode}`);
        return null;
      }
      const raw: string = typeof resp.result === 'string' ? resp.result : `${resp.result}`;
      const parsed: OpenMeteoResponse = JSON.parse(raw) as OpenMeteoResponse;
      if (parsed.current === undefined) {
        return null;
      }
      const temp: number = parsed.current.temperature_2m ?? 0;
      const wind: number = parsed.current.wind_speed_10m ?? 0;
      const code: number = parsed.current.weather_code ?? 0;
      const snap: WeatherSnapshot = new WeatherSnapshot();
      snap.temperatureC = temp;
      snap.windSpeedKmh = wind;
      snap.weatherCode = code;
      snap.label = describeWmoCode(code);
      snap.winter = isWinterWmoCode(code) || temp <= 1.0;
      snap.severe = isSevereWmoCode(code) || wind >= SEVERE_WIND_KMH;
      snap.observedAt = parsed.current.time ?? new Date().toISOString();
      snap.simulated = false;
      p2Info(TAG, `REAL Open-Meteo: ${snap.label} ${snap.temperatureC}°C wind=${snap.windSpeedKmh}km/h`);
      return snap;
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Warn(TAG, `Open-Meteo fetch failed: code=${bizErr.code} msg=${bizErr.message}`);
      return null;
    } finally {
      httpReq.destroy();
    }
  }

  private static async fetchLiveFlightStatus(flightCode: string, apiKey: string): Promise<FlightStatusSnapshot> {
    const snap: FlightStatusSnapshot = new FlightStatusSnapshot();
    snap.flightCode = flightCode;
    snap.source = 'aviationstack';
    snap.simulated = false;

    const httpReq: http.HttpRequest = http.createHttp();
    const url: string = `http://api.aviationstack.com/v1/flights?access_key=${encodeURIComponent(apiKey)}` +
      `&flight_iata=${encodeURIComponent(flightCode)}`;
    try {
      const opts: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        connectTimeout: HTTP_TIMEOUT_MS,
        readTimeout: HTTP_TIMEOUT_MS,
        expectDataType: http.HttpDataType.STRING
      };
      const resp: http.HttpResponse = await httpReq.request(url, opts);
      if (resp.responseCode !== 200) {
        p2Warn(TAG, `Aviationstack HTTP status ${resp.responseCode}`);
        snap.status = 'unavailable';
        return snap;
      }
      const raw: string = typeof resp.result === 'string' ? resp.result : `${resp.result}`;
      const parsed: AviationstackResponse = JSON.parse(raw) as AviationstackResponse;
      if (parsed.data === undefined || parsed.data.length === 0) {
        snap.status = 'not_found';
        return snap;
      }
      const first: AviationstackItem = parsed.data[0];
      snap.status = first.flight_status ?? 'unknown';
      const arrDelay: number = (first.arrival !== undefined && first.arrival.delay !== undefined &&
        first.arrival.delay !== null) ? first.arrival.delay : 0;
      const depDelay: number = (first.departure !== undefined && first.departure.delay !== undefined &&
        first.departure.delay !== null) ? first.departure.delay : 0;
      snap.delayMinutes = Math.max(arrDelay, depDelay);
      p2Info(TAG, `REAL Aviationstack ${flightCode}: status=${snap.status} delay=${snap.delayMinutes}m`);
      return snap;
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Warn(TAG, `Aviationstack fetch failed: code=${bizErr.code} msg=${bizErr.message}`);
      snap.status = 'error';
      return snap;
    } finally {
      httpReq.destroy();
    }
  }

  private static shouldTriggerWeatherHeal(weather: WeatherSnapshot, cfg: TripWatchConfig): boolean {
    if (weather.severe) {
      return true;
    }
    if (!cfg.baselineIsWinter && weather.winter) {
      return true;
    }
    if (cfg.baselineTempC - weather.temperatureC >= 8.0 && weather.temperatureC <= 2.0) {
      return true;
    }
    return false;
  }

  private static async captureCalendarBaseline(ctx?: common.Context): Promise<void> {
    const resolved: common.Context | null = PermissionService.resolveContext(ctx);
    if (resolved === null) {
      return;
    }
    const calRes: ContextResult<CalendarEventInput[]> = await CalendarService.readUpcoming(resolved, 14);
    if (calRes.simulated) {
      // Do not lock a real calendar baseline against fixture fallback events.
      TripWatchService.baselineFlightStartMs = -1;
      TripWatchService.baselineFlightTitle = '';
      if (TripWatchService.config.flightCode.length === 0 && calRes.value.length > 0) {
        TripWatchService.config.flightCode = extractFlightCode(calRes.value[0].title);
      }
      TripWatchService.persistState(resolved);
      return;
    }

    const flightEv: CalendarEventInput | null = findPrimaryFlightEvent(
      calRes.value,
      TripWatchService.config.flightCode
    );
    if (flightEv !== null) {
      const parsedMs: number = Date.parse(flightEv.start_iso);
      if (!Number.isNaN(parsedMs)) {
        TripWatchService.baselineFlightStartMs = parsedMs;
        TripWatchService.baselineFlightTitle = flightEv.title;
        if (TripWatchService.config.flightCode.length === 0) {
          TripWatchService.config.flightCode = extractFlightCode(flightEv.title);
        }
        p2Info(TAG, `calendar flight baseline locked: "${flightEv.title}" start=${flightEv.start_iso}`);
      }
    }
    TripWatchService.persistState(resolved);
  }

  private static async detectCalendarFlightShift(ctx?: common.Context): Promise<number> {
    if (TripWatchService.baselineFlightStartMs < 0) {
      await TripWatchService.captureCalendarBaseline(ctx);
      return 0;
    }
    const resolved: common.Context | null = PermissionService.resolveContext(ctx);
    if (resolved === null) {
      return 0;
    }
    const calRes: ContextResult<CalendarEventInput[]> = await CalendarService.readUpcoming(resolved, 14);
    if (calRes.simulated) {
      return 0;
    }
    const flightEv: CalendarEventInput | null = findPrimaryFlightEvent(
      calRes.value,
      TripWatchService.config.flightCode
    );
    if (flightEv === null) {
      return 0;
    }
    const currentStartMs: number = Date.parse(flightEv.start_iso);
    if (Number.isNaN(currentStartMs)) {
      return 0;
    }
    const deltaMin: number = Math.round((currentStartMs - TripWatchService.baselineFlightStartMs) / 60000);
    if (Math.abs(deltaMin) >= FLIGHT_SHIFT_THRESHOLD_MIN) {
      p2Info(TAG, `REAL calendar flight shift detected for "${TripWatchService.baselineFlightTitle}": ${deltaMin}m`);
      return deltaMin;
    }
    return 0;
  }

  private static emitHealIfNew(healReq: HealRequest, report: WatchCheckReport): void {
    const signature: string = `${healReq.session_id}|${healReq.trigger}|${healReq.detail}`;
    if (signature === TripWatchService.lastEmittedSignature) {
      return;
    }
    TripWatchService.lastEmittedSignature = signature;
    const cb: HealTriggerListener | null = TripWatchService.listener;
    if (cb !== null) {
      cb(healReq, report);
    }
  }

  // SIMULATED: triggers the exact same flight_delay Self-Heal pipeline for stage demos or when no flight API key is set.
  static simulateFlightDelay(
    sessionId: string = '',
    flightCode: string = '',
    delayMinutes: number = 120
  ): HealRequest {
    const effectiveSession: string = sessionId.length > 0 ? sessionId : TripWatchService.config.sessionId;
    const knownFlight: string = flightCode.length > 0 ? flightCode : TripWatchService.config.flightCode;
    const effectiveFlight: string = knownFlight.length > 0 ? knownFlight : 'Flight';
    const req: HealRequest = {
      session_id: effectiveSession,
      trigger: 'flight_delay',
      detail: `${effectiveFlight} delayed +${delayMinutes}m (simulated)`
    };
    const snap: FlightStatusSnapshot = new FlightStatusSnapshot();
    snap.flightCode = effectiveFlight;
    snap.status = 'delayed';
    snap.delayMinutes = delayMinutes;
    snap.source = 'simulated';
    snap.simulated = true;

    const report: WatchCheckReport = new WatchCheckReport();
    report.checkedAtIso = new Date().toISOString();
    report.flight = snap;
    report.triggeredHeal = req;
    report.note = `SIMULATED flight delay +${delayMinutes}m`;
    TripWatchService.lastReport = report;

    p2Warn(TAG, `SIMULATED flight_delay fired: ${req.detail}`);
    const cb: HealTriggerListener | null = TripWatchService.listener;
    if (cb !== null) {
      cb(req, report);
    }
    return req;
  }

  // SIMULATED: triggers the exact same weather_alert Self-Heal pipeline for stage demos.
  static simulateWeatherAlert(
    sessionId: string = '',
    detail: string = ''
  ): HealRequest {
    const effectiveSession: string = sessionId.length > 0 ? sessionId : TripWatchService.config.sessionId;
    const dest: string = TripWatchService.config.destinationName;
    const effectiveDetail: string = detail.length > 0
      ? detail
      : `Heavy snowfall (-7.5°C, 55 km/h)${dest.length > 0 ? ' at ' + dest : ''} (simulated)`;
    const req: HealRequest = {
      session_id: effectiveSession,
      trigger: 'weather_alert',
      detail: effectiveDetail
    };
    const weather: WeatherSnapshot = new WeatherSnapshot();
    weather.temperatureC = -7.5;
    weather.windSpeedKmh = 55;
    weather.weatherCode = 75;
    weather.label = 'Snowfall';
    weather.winter = true;
    weather.severe = true;
    weather.observedAt = new Date().toISOString();
    weather.simulated = true;

    const report: WatchCheckReport = new WatchCheckReport();
    report.checkedAtIso = new Date().toISOString();
    report.weather = weather;
    report.triggeredHeal = req;
    report.note = `SIMULATED weather alert: ${effectiveDetail}`;
    TripWatchService.lastReport = report;

    p2Warn(TAG, `SIMULATED weather_alert fired: ${req.detail}`);
    const cb: HealTriggerListener | null = TripWatchService.listener;
    if (cb !== null) {
      cb(req, report);
    }
    return req;
  }

  private static persistState(ctx?: common.Context): void {
    const resolved: common.Context | null = PermissionService.resolveContext(ctx);
    if (resolved === null) {
      return;
    }
    try {
      preferences.removePreferencesFromCacheSync(resolved, { name: WATCH_PREFS_NAME });
      const store: preferences.Preferences = preferences.getPreferencesSync(resolved, { name: WATCH_PREFS_NAME });
      const cfg: TripWatchConfig = TripWatchService.config;
      const state: PersistedWatchState = {
        sessionId: cfg.sessionId,
        flightCode: cfg.flightCode,
        destinationName: cfg.destinationName,
        destinationLat: cfg.destinationLat,
        destinationLon: cfg.destinationLon,
        baselineTempC: cfg.baselineTempC,
        baselineIsWinter: cfg.baselineIsWinter,
        pollIntervalMs: cfg.pollIntervalMs,
        baselineFlightStartMs: TripWatchService.baselineFlightStartMs,
        baselineFlightTitle: TripWatchService.baselineFlightTitle
      };
      store.putSync(KEY_WATCH_STATE, JSON.stringify(state));
      store.flushSync();
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Warn(TAG, `persistState failed: code=${bizErr.code} msg=${bizErr.message}`);
    }
  }

  private static restoreStateIfNeeded(ctx?: common.Context): boolean {
    if (TripWatchService.config.sessionId.length > 0) {
      return false;
    }
    const resolved: common.Context | null = PermissionService.resolveContext(ctx);
    if (resolved === null) {
      return false;
    }
    try {
      preferences.removePreferencesFromCacheSync(resolved, { name: WATCH_PREFS_NAME });
      const store: preferences.Preferences = preferences.getPreferencesSync(resolved, { name: WATCH_PREFS_NAME });
      const raw: string = store.getSync(KEY_WATCH_STATE, '') as string;
      if (raw.length === 0) {
        return false;
      }
      const parsed: PersistedWatchState = JSON.parse(raw) as PersistedWatchState;
      const sessionId: string = typeof parsed.sessionId === 'string' ? parsed.sessionId.trim() : '';
      if (sessionId.length === 0) {
        return false;
      }
      const cfg: TripWatchConfig = new TripWatchConfig();
      cfg.sessionId = sessionId;
      cfg.flightCode = typeof parsed.flightCode === 'string' ? parsed.flightCode : '';
      cfg.destinationName = typeof parsed.destinationName === 'string' ? parsed.destinationName : '';
      // NaN is persisted as null and restored as NaN (unknown).
      cfg.destinationLat = typeof parsed.destinationLat === 'number' ? parsed.destinationLat : NaN;
      cfg.destinationLon = typeof parsed.destinationLon === 'number' ? parsed.destinationLon : NaN;
      cfg.baselineTempC = typeof parsed.baselineTempC === 'number' ? parsed.baselineTempC : NaN;
      cfg.baselineIsWinter = parsed.baselineIsWinter === true;
      cfg.pollIntervalMs = (typeof parsed.pollIntervalMs === 'number' && parsed.pollIntervalMs >= 5000)
        ? parsed.pollIntervalMs
        : DEFAULT_FOREGROUND_POLL_MS;
      TripWatchService.config = cfg;
      TripWatchService.baselineFlightStartMs = typeof parsed.baselineFlightStartMs === 'number'
        ? parsed.baselineFlightStartMs
        : -1;
      TripWatchService.baselineFlightTitle = typeof parsed.baselineFlightTitle === 'string'
        ? parsed.baselineFlightTitle
        : '';
      p2Info(TAG, `restored persisted TripWatch state: session=${cfg.sessionId} flight=${cfg.flightCode || 'auto'} ` +
        `baselineMs=${TripWatchService.baselineFlightStartMs}`);
      return true;
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Warn(TAG, `restoreStateIfNeeded failed: code=${bizErr.code} msg=${bizErr.message}`);
      return false;
    }
  }

  private static clearPersistedState(ctx?: common.Context): void {
    const resolved: common.Context | null = PermissionService.resolveContext(ctx);
    if (resolved === null) {
      return;
    }
    try {
      preferences.removePreferencesFromCacheSync(resolved, { name: WATCH_PREFS_NAME });
      const store: preferences.Preferences = preferences.getPreferencesSync(resolved, { name: WATCH_PREFS_NAME });
      store.putSync(KEY_WATCH_STATE, '');
      store.flushSync();
      p2Info(TAG, 'cleared persisted TripWatch state');
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Warn(TAG, `clearPersistedState failed: code=${bizErr.code} msg=${bizErr.message}`);
    }
  }

  private static resolveBundleName(ctx?: common.Context): string {
    const uiCtx: common.UIAbilityContext | null = PermissionService.getContext();
    if (uiCtx !== null && uiCtx.abilityInfo.bundleName.length > 0) {
      return uiCtx.abilityInfo.bundleName;
    }
    if (ctx !== undefined && ctx.applicationInfo !== undefined && ctx.applicationInfo.name.length > 0) {
      return ctx.applicationInfo.name;
    }
    return DEFAULT_BUNDLE_NAME;
  }
}
