// ============================================================
// DEMO DATA
// The only demo values left in the Person 2 services. None of them is used as a
// silent fallback: the calendar trip is written into the real calendar (debug
// "Seed calendar") and the AI memories are injected on purpose (test profiles).
// Values mirror the examples in api_contract.md (alpine_ski scenario).
// ============================================================

import { CalendarEventInput } from '../common/Types';

export const DEMO_GEOFENCE_EVENT: string = 'ENTER_MUC_AIRPORT';

export function demoCalendarEvents(): CalendarEventInput[] {
  return [
    {
      title: 'Flight LH123 -> MUC · St. Anton Ski Crew (4 friends)',
      location: 'Munich Airport T2',
      start_iso: '2026-12-04T18:30:00+01:00',
      end_iso: '2026-12-07T18:00:00+01:00'
    }
  ];
}

export function demoAgentMemories(): string[] {
  return [
    'ChatGPT memory: User prefers an automatic AWD SUV with winter tires and ski rack when driving to the Alps',
    'ChatGPT memory: Avoid manual transmission; likes full protection with zero deductible on mountain trips'
  ];
}
