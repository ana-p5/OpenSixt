import { common } from '@kit.AbilityKit';
import { CalendarEventInput } from '../common/Types';
import { ContextResult } from './ContextResult';
import { demoCalendarEvents } from './DemoFixtures';
import { p2Info } from './P2Log';

const TAG: string = 'Calendar';

// F2 (read upcoming events -> SenseRequest.calendar_events) and
// F9 (write TripState.calendar_writeback back after confirm), via @kit.CalendarKit.
export class CalendarService {
  // STUB (F0): returns the simulated demo event.
  static async readUpcoming(ctx: common.Context, daysAhead: number): Promise<ContextResult<CalendarEventInput[]>> {
    p2Info(TAG, `readUpcoming (stub) daysAhead=${daysAhead} area=${ctx.area}`);
    return new ContextResult<CalendarEventInput[]>(demoCalendarEvents(), true, 'stub: demo calendar event');
  }

  // Writes the demo events into the device calendar through the real API, so
  // readUpcoming() has predictable data. Returns how many events were written.
  // STUB (F0): writes nothing.
  static async seedDemoEvents(ctx: common.Context): Promise<number> {
    p2Info(TAG, `seedDemoEvents (stub) area=${ctx.area}`);
    return 0;
  }

  // STUB (F0): does not write; reports failure.
  static async writeBack(ctx: common.Context, event: CalendarEventInput): Promise<boolean> {
    p2Info(TAG, `writeBack (stub) "${event.title}" area=${ctx.area}`);
    return false;
  }
}
