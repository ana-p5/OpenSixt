// ============================================================
// SIMULATED DEMO DATA
// Every simulated value used by the Person 2 services lives here, so it is
// easy to see (and to disclose in the demo) what is not real device data.
// Values mirror the examples in api_contract.md (alpine_ski scenario).
// ============================================================

import { CalendarEventInput, DeviceLocationInput, SharedItemInput } from '../common/Types';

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

export function demoOcrTexts(): string[] {
  return ['LUFTHANSA LH123 ARRIVAL MUC T2 18:30', 'AUTOMATIC ONLY · 2 SNOWBOARDS'];
}

export function demoLocation(): DeviceLocationInput {
  return {
    latitude: 48.3537,
    longitude: 11.7750,
    place_hint: 'Munich Airport',
    geofence_event: ''
  };
}

export function demoSharedItems(): SharedItemInput[] {
  return [
    {
      source: 'mail',
      title: 'Your stay in St. Anton am Arlberg is confirmed',
      text: 'Check-in Fri 4 Dec, check-out Mon 7 Dec · 4 guests · Ski-in/ski-out chalet',
      url: ''
    }
  ];
}

export function demoAgentMemories(): string[] {
  return [
    'ChatGPT memory: User prefers an automatic AWD SUV with winter tires and ski rack when driving to the Alps',
    'ChatGPT memory: Avoid manual transmission; likes full protection with zero deductible on mountain trips'
  ];
}
