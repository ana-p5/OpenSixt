import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { calendarManager } from '@kit.CalendarKit';
import { CalendarEventInput } from '../common/Types';
import { ContextResult } from './ContextResult';
import { demoCalendarEvents } from './DemoFixtures';
import { p2Error, p2Info, p2Warn } from './P2Log';
import { CALENDAR_PERMISSIONS, PermissionService } from './PermissionService';

const TAG: string = 'Calendar';
const DEFAULT_DAYS_AHEAD: number = 14;
const MS_PER_DAY: number = 24 * 60 * 60 * 1000;
const DEFAULT_EVENT_DURATION_MS: number = 2 * 60 * 60 * 1000;

function pad2(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

function toIso8601(ms: number): string {
  const d: Date = new Date(ms);
  const year: number = d.getFullYear();
  const month: string = pad2(d.getMonth() + 1);
  const day: string = pad2(d.getDate());
  const hour: string = pad2(d.getHours());
  const minute: string = pad2(d.getMinutes());
  const second: string = pad2(d.getSeconds());
  const offsetMin: number = -d.getTimezoneOffset();
  const sign: string = offsetMin >= 0 ? '+' : '-';
  const absOffset: number = Math.abs(offsetMin);
  const offHours: string = pad2(Math.floor(absOffset / 60));
  const offMins: string = pad2(absOffset % 60);
  return `${year}-${month}-${day}T${hour}:${minute}:${second}${sign}${offHours}:${offMins}`;
}

function parseIsoMs(iso: string, fallbackMs: number): number {
  const parsed: number = Date.parse(iso);
  return Number.isNaN(parsed) ? fallbackMs : parsed;
}

// Reads upcoming trip events (-> SenseRequest.calendar_events), writes back
// confirmed SIXT rentals (TripState.calendar_writeback), and updates existing
// SIXT calendar events in place when /v1/heal shifts pickup times, via @kit.CalendarKit.
export class CalendarService {
  private static lastRentalEventId: number = -1;

  // Handoff contract method: 1-line call returning upcoming 14-day events
  // with graceful demo fallback if permission is denied or calendar is empty.
  static async readUpcomingTripEvents(
    ctx?: common.Context,
    daysAhead: number = DEFAULT_DAYS_AHEAD
  ): Promise<CalendarEventInput[]> {
    const resolved: common.Context | null = PermissionService.resolveContext(ctx);
    if (resolved === null) {
      p2Warn(TAG, 'readUpcomingTripEvents: no context available; using simulated demo events');
      return demoCalendarEvents();
    }
    const result: ContextResult<CalendarEventInput[]> = await CalendarService.readUpcoming(resolved, daysAhead);
    return result.value;
  }

  // Handoff contract method: writes confirmed TripState.calendar_writeback to system Calendar.
  static async writeRentalEvent(ev: CalendarEventInput, ctx?: common.Context): Promise<boolean> {
    const resolved: common.Context | null = PermissionService.resolveContext(ctx);
    if (resolved === null) {
      p2Warn(TAG, 'writeRentalEvent: no context available');
      return false;
    }
    return CalendarService.writeBack(resolved, ev);
  }

  // Reads upcoming events over the next `daysAhead` days and labels real vs. simulated data.
  static async readUpcoming(
    ctx: common.Context,
    daysAhead: number = DEFAULT_DAYS_AHEAD
  ): Promise<ContextResult<CalendarEventInput[]>> {
    try {
      const hasRead: boolean = PermissionService.isGranted('ohos.permission.READ_CALENDAR') ||
        await PermissionService.ensurePermissions(CALENDAR_PERMISSIONS);
      if (!hasRead) {
        p2Warn(TAG, 'READ_CALENDAR denied; falling back to simulated demo events');
        return new ContextResult<CalendarEventInput[]>(
          demoCalendarEvents(),
          true,
          'fallback: READ_CALENDAR denied'
        );
      }

      const mgr: calendarManager.CalendarManager = calendarManager.getCalendarManager(ctx);
      let calendars: calendarManager.Calendar[] = [];
      try {
        calendars = await mgr.getAllCalendars();
      } catch (_allErr) {
        const defaultCal: calendarManager.Calendar = await mgr.getCalendar();
        calendars = [defaultCal];
      }

      const nowMs: number = Date.now();
      const endMs: number = nowMs + Math.max(1, daysAhead) * MS_PER_DAY;
      const filter: calendarManager.EventFilter = calendarManager.EventFilter.filterByTime(nowMs, endMs);

      const collected: CalendarEventInput[] = [];
      for (const cal of calendars) {
        try {
          const events: calendarManager.Event[] = await cal.getEvents(filter);
          for (const ev of events) {
            const title: string = ev.title !== undefined ? ev.title.trim() : '';
            if (title.length === 0) {
              continue;
            }
            const locStr: string = (ev.location !== undefined && ev.location.location !== undefined)
              ? ev.location.location.trim()
              : '';
            const startMs: number = ev.startTime > 0 ? ev.startTime : nowMs;
            const endTimeMs: number = ev.endTime > startMs ? ev.endTime : startMs + DEFAULT_EVENT_DURATION_MS;
            const mapped: CalendarEventInput = {
              title: title,
              location: locStr,
              start_iso: toIso8601(startMs),
              end_iso: toIso8601(endTimeMs)
            };
            collected.push(mapped);
          }
        } catch (calErr) {
          const bizErr: BusinessError = calErr as BusinessError;
          p2Warn(TAG, `getEvents skipped one calendar: code=${bizErr.code} msg=${bizErr.message}`);
        }
      }

      if (collected.length === 0) {
        p2Warn(TAG, `no real calendar events in next ${daysAhead}d; falling back to demo events`);
        return new ContextResult<CalendarEventInput[]>(
          demoCalendarEvents(),
          true,
          `fallback: 0 device events in next ${daysAhead}d`
        );
      }

      collected.sort((a: CalendarEventInput, b: CalendarEventInput): number => {
        return a.start_iso.localeCompare(b.start_iso);
      });
      p2Info(TAG, `readUpcoming loaded ${collected.length} REAL calendar event(s)`);
      return new ContextResult<CalendarEventInput[]>(
        collected,
        false,
        `${collected.length} device calendar event(s)`
      );
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Error(TAG, `readUpcoming failed: code=${bizErr.code} msg=${bizErr.message}`);
      return new ContextResult<CalendarEventInput[]>(
        demoCalendarEvents(),
        true,
        `fallback: calendar error (${bizErr.code ?? -1})`
      );
    }
  }

  // Writes the demo events into the device calendar through @kit.CalendarKit,
  // so readUpcoming() returns predictable real device data during a stage demo.
  static async seedDemoEvents(ctx: common.Context): Promise<number> {
    const events: CalendarEventInput[] = demoCalendarEvents();
    let written: number = 0;
    for (const ev of events) {
      const ok: boolean = await CalendarService.writeBack(ctx, ev);
      if (ok) {
        written += 1;
      }
    }
    p2Info(TAG, `seedDemoEvents wrote ${written}/${events.length} event(s)`);
    return written;
  }

  // Writes a CalendarEventInput into the default HarmonyOS Calendar.
  static async writeBack(ctx: common.Context, event: CalendarEventInput): Promise<boolean> {
    try {
      const hasWrite: boolean = PermissionService.isGranted('ohos.permission.WRITE_CALENDAR') ||
        await PermissionService.ensurePermissions(CALENDAR_PERMISSIONS);
      if (!hasWrite) {
        p2Warn(TAG, `writeBack denied (WRITE_CALENDAR) for "${event.title}"`);
        return false;
      }

      const nowMs: number = Date.now();
      const startMs: number = parseIsoMs(event.start_iso, nowMs + 60 * 60 * 1000);
      const endMs: number = parseIsoMs(event.end_iso, startMs + DEFAULT_EVENT_DURATION_MS);
      const safeEndMs: number = endMs > startMs ? endMs : startMs + DEFAULT_EVENT_DURATION_MS;

      const mgr: calendarManager.CalendarManager = calendarManager.getCalendarManager(ctx);
      const calendar: calendarManager.Calendar = await mgr.getCalendar();
      const nativeLocation: calendarManager.Location = {
        location: event.location
      };
      const nativeEvent: calendarManager.Event = {
        title: event.title,
        type: calendarManager.EventType.NORMAL,
        startTime: startMs,
        endTime: safeEndMs,
        location: nativeLocation,
        reminderTime: [30]
      };
      const eventId: number = await calendar.addEvent(nativeEvent);
      if (eventId >= 0) {
        CalendarService.lastRentalEventId = eventId;
      }
      p2Info(TAG, `writeBack succeeded: eventId=${eventId} title="${event.title}"`);
      return eventId >= 0;
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Error(TAG, `writeBack failed: code=${bizErr.code} msg=${bizErr.message}`);
      return false;
    }
  }

  // Updates the previously written SIXT rental event in place when /v1/heal rebooks
  // pickup/return times; falls back to creating a new event if none exists yet.
  static async syncHealedRental(event: CalendarEventInput, ctx?: common.Context): Promise<boolean> {
    const resolved: common.Context | null = PermissionService.resolveContext(ctx);
    if (resolved === null) {
      p2Warn(TAG, 'syncHealedRental: no context available');
      return false;
    }
    return CalendarService.updateOrWriteBack(resolved, event);
  }

  // Updates an existing SIXT calendar event via calendar.updateEvent(), or inserts one.
  static async updateOrWriteBack(ctx: common.Context, event: CalendarEventInput): Promise<boolean> {
    try {
      const hasWrite: boolean = PermissionService.isGranted('ohos.permission.WRITE_CALENDAR') ||
        await PermissionService.ensurePermissions(CALENDAR_PERMISSIONS);
      if (!hasWrite) {
        p2Warn(TAG, `updateOrWriteBack denied (WRITE_CALENDAR) for "${event.title}"`);
        return false;
      }

      const nowMs: number = Date.now();
      const startMs: number = parseIsoMs(event.start_iso, nowMs + 60 * 60 * 1000);
      const endMs: number = parseIsoMs(event.end_iso, startMs + DEFAULT_EVENT_DURATION_MS);
      const safeEndMs: number = endMs > startMs ? endMs : startMs + DEFAULT_EVENT_DURATION_MS;

      const mgr: calendarManager.CalendarManager = calendarManager.getCalendarManager(ctx);
      const calendar: calendarManager.Calendar = await mgr.getCalendar();

      let targetId: number = CalendarService.lastRentalEventId;
      if (targetId < 0) {
        targetId = await CalendarService.findExistingSixtEventId(calendar);
      }

      if (targetId >= 0) {
        const nativeLocation: calendarManager.Location = {
          location: event.location
        };
        const updatedEvent: calendarManager.Event = {
          id: targetId,
          title: event.title,
          description: 'Auto-updated by SIXT Sixth Sense Self-Healing',
          type: calendarManager.EventType.NORMAL,
          startTime: startMs,
          endTime: safeEndMs,
          location: nativeLocation,
          reminderTime: [30]
        };
        try {
          await calendar.updateEvent(updatedEvent);
          CalendarService.lastRentalEventId = targetId;
          p2Info(TAG, `REAL calendar.updateEvent succeeded: eventId=${targetId} title="${event.title}"`);
          return true;
        } catch (updateErr) {
          const bizErr: BusinessError = updateErr as BusinessError;
          p2Warn(TAG, `updateEvent failed (id=${targetId}, code=${bizErr.code}); falling back to addEvent`);
          CalendarService.lastRentalEventId = -1;
        }
      }

      return CalendarService.writeBack(ctx, event);
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Error(TAG, `updateOrWriteBack failed: code=${bizErr.code} msg=${bizErr.message}`);
      return false;
    }
  }

  private static async findExistingSixtEventId(calendar: calendarManager.Calendar): Promise<number> {
    try {
      const nowMs: number = Date.now();
      const windowStart: number = nowMs - MS_PER_DAY;
      const windowEnd: number = nowMs + 30 * MS_PER_DAY;
      const filter: calendarManager.EventFilter = calendarManager.EventFilter.filterByTime(windowStart, windowEnd);
      const events: calendarManager.Event[] = await calendar.getEvents(filter);
      for (const ev of events) {
        const title: string = ev.title !== undefined ? ev.title.toLowerCase() : '';
        if (title.includes('sixt') && ev.id !== undefined && ev.id >= 0) {
          return ev.id;
        }
      }
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Warn(TAG, `findExistingSixtEventId failed: code=${bizErr.code} msg=${bizErr.message}`);
    }
    return -1;
  }

  static trackedRentalEventId(): number {
    return CalendarService.lastRentalEventId;
  }
}
