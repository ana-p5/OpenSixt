// ============================================================
// TEST TRIP PROFILES: fictional DEMO data for testing "Get my car".
// Loading a profile writes its trip into the REAL calendar, saves its screenshots
// to the REAL gallery (one system save dialog) and sets a demo shared booking and
// demo AI memories. It replaces the previous profile's data. Nothing here is real
// user data; every screenshot is marked "DEMO DATA - NOT REAL · PROFILE <ID>".
// ============================================================
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { BusinessError } from '@kit.BasicServicesKit';
import { CalendarEventInput, SharedItemInput } from '../common/Types';
import { AgentMemoryService } from './AgentMemoryService';
import { CalendarService } from './CalendarService';
import { DemoDataService } from './DemoDataService';
import { MediaVisionService } from './MediaVisionService';
import { p2Info, p2Warn } from './P2Log';
import { ShareService } from './ShareService';

const TAG: string = 'TripProfiles';
const PREFS_NAME: string = 'sixt_test_profile';
const KEY_ACTIVE: string = 'active_profile';

function pad(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

// Trips are in Germany/Austria/Italy in winter, so times are written in CET (+01:00).
function isoAt(day: Date, time: string): string {
  return `${day.getFullYear()}-${pad(day.getMonth() + 1)}-${pad(day.getDate())}T${time}:00+01:00`;
}

export class TripProfile {
  id: string; // also the marker on its screenshots ("PROFILE SKI")
  name: string;
  description: string;
  eventTitle: string = '';
  eventLocation: string = '';
  startWeekday: number = 5; // 0 = Sunday ... 6 = Saturday; the next one, 1 to 7 days ahead
  startTime: string = '10:00';
  days: number = 0; // return this many days after the start (0 = same day)
  endTime: string = '18:00';
  photos: string[] = []; // resources/rawfile/demo/<name>.png
  shared: SharedItemInput = { source: 'mail', title: '', text: '', url: '' };
  memories: string[] = [];

  constructor(id: string, name: string, description: string) {
    this.id = id;
    this.name = name;
    this.description = description;
  }

  // The profile's calendar event, dated from today so it is always within the 14-day calendar window.
  eventFor(): CalendarEventInput {
    const today: Date = new Date();
    let ahead: number = (this.startWeekday - today.getDay() + 7) % 7;
    if (ahead === 0) {
      ahead = 7;
    }
    const start: Date = new Date(today.getFullYear(), today.getMonth(), today.getDate() + ahead);
    const end: Date = new Date(start.getFullYear(), start.getMonth(), start.getDate() + this.days);
    return {
      title: this.eventTitle,
      location: this.eventLocation,
      start_iso: isoAt(start, this.startTime),
      end_iso: isoAt(end, this.endTime)
    };
  }

  // Marker printed on this profile's screenshots.
  tag(): string {
    return this.id.toUpperCase();
  }
}

function buildProfiles(): TripProfile[] {
  const ski: TripProfile = new TripProfile('ski', 'Ski weekend',
    '4 friends fly into Munich for St. Anton · automatic · 2 snowboards · snow');
  ski.eventTitle = 'Flight LH123 -> MUC · St. Anton Ski Crew (4 friends)';
  ski.eventLocation = 'Munich Airport T2';
  ski.startWeekday = 5;
  ski.startTime = '18:30';
  ski.days = 3;
  ski.endTime = '18:00';
  ski.photos = ['ski_boarding_pass', 'ski_chalet_booking', 'ski_trip_note'];
  ski.shared = {
    source: 'mail',
    title: 'Your stay in St. Anton am Arlberg is confirmed',
    text: 'Check-in Friday, check-out Monday · 4 guests · Ski-in/ski-out chalet',
    url: ''
  };
  ski.memories = [
    'ChatGPT memory: User prefers an automatic AWD SUV with winter tires and ski rack when driving to the Alps',
    'ChatGPT memory: Avoid manual transmission; likes full protection with zero deductible on mountain trips'
  ];

  const como: TripProfile = new TripProfile('como', 'Lake Como getaway',
    'Couple drives from Munich Central Station to Bellagio, Italy · convertible wish · light luggage');
  como.eventTitle = 'Lake Como Anniversary Escape · Bellagio Villa (2 guests)';
  como.eventLocation = 'Munich Central Station';
  como.startWeekday = 6;
  como.startTime = '09:30';
  como.days = 2;
  como.endTime = '19:00';
  como.photos = ['como_villa_booking', 'como_trip_note'];
  como.shared = {
    source: 'mail',
    title: 'Villa Bellagio booking confirmed',
    text: '2 guests · Saturday to Monday · Lake Como, Italy · free parking',
    url: ''
  };
  como.memories = [
    'ChatGPT memory: User loves open-top driving on sunny trips and would pick a convertible for two',
    'ChatGPT memory: Wants full protection when driving abroad'
  ];

  const ikea: TripProfile = new TripProfile('ikea', 'IKEA move',
    'Studio move in Munich with 2 helpers · wardrobe, sofa, 14 boxes · cargo van for one day');
  ikea.eventTitle = 'IKEA Brunnthal Click & Collect · Studio Move (2 helpers)';
  ikea.eventLocation = 'SIXT Munich East';
  ikea.startWeekday = 6;
  ikea.startTime = '09:00';
  ikea.days = 0;
  ikea.endTime = '18:00';
  ikea.photos = ['ikea_order', 'ikea_moving_note'];
  ikea.shared = {
    source: 'browser',
    title: 'IKEA Muenchen-Brunnthal Click & Collect #88412',
    text: 'PAX wardrobe 236 cm + sofa + 14 moving boxes. Pick-up Saturday 10:00.',
    url: ''
  };
  ikea.memories = [
    'ChatGPT memory: User is moving flats in Munich this month and has no car',
    'ChatGPT memory: Prefers the cheapest option for one-day errands'
  ];

  const family: TripProfile = new TripProfile('family', 'Family holiday',
    '2 adults + 2 kids fly into Munich for Lake Garda, Italy · 2 child seats · 4 suitcases');
  family.eventTitle = 'Flight EW2034 -> MUC · Family holiday Lake Garda (2 adults, 2 kids)';
  family.eventLocation = 'Munich Airport T1';
  family.startWeekday = 0;
  family.startTime = '14:05';
  family.days = 7;
  family.endTime = '12:00';
  family.photos = ['family_boarding_pass', 'family_apartment_booking', 'family_packing_note'];
  family.shared = {
    source: 'mail',
    title: 'Your family apartment in Riva del Garda is confirmed',
    text: '7 nights · 2 adults, 2 children (3 and 6) · free parking',
    url: ''
  };
  family.memories = [
    'ChatGPT memory: User travels with two young children and always needs child seats',
    'ChatGPT memory: Prefers an automatic estate or minivan with lots of boot space for family trips'
  ];

  const berlin: TripProfile = new TripProfile('berlin', 'Business trip Berlin',
    '1 traveller arrives by train at Berlin Hbf · 2 days · carry-on only · electric preferred');
  berlin.eventTitle = 'ICE 1007 -> Berlin Hbf · Client workshop';
  berlin.eventLocation = 'Berlin Hauptbahnhof';
  berlin.startWeekday = 2;
  berlin.startTime = '10:30';
  berlin.days = 1;
  berlin.endTime = '19:00';
  berlin.photos = ['berlin_train_ticket', 'berlin_hotel_booking'];
  berlin.shared = {
    source: 'mail',
    title: 'Workshop agenda: Berlin',
    text: 'Client workshop at Potsdamer Platz, Tuesday to Wednesday. Arriving by train at Berlin Hbf 10:30.',
    url: ''
  };
  berlin.memories = [
    'ChatGPT memory: User prefers electric cars for city business trips',
    'ChatGPT memory: Travels light with one carry-on'
  ];

  return [ski, como, ikea, family, berlin];
}

const PROFILES: TripProfile[] = buildProfiles();

// What a profile load actually managed to set up.
export class ProfileLoadResult {
  calendar: boolean = false;
  photos: number = 0;
  photosWanted: number = 0;
}

export class TripProfileService {
  static all(): TripProfile[] {
    return PROFILES;
  }

  // Id of the loaded test profile ('' = none).
  static activeId(ctx: common.Context): string {
    try {
      preferences.removePreferencesFromCacheSync(ctx, { name: PREFS_NAME });
      return preferences.getPreferencesSync(ctx, { name: PREFS_NAME }).getSync(KEY_ACTIVE, '') as string;
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      p2Warn(TAG, `reading the active profile failed: code=${e.code}`);
      return '';
    }
  }

  // Screenshot marker of the loaded profile ('' = none), for the photo library search.
  static activeTag(ctx: common.Context): string {
    return TripProfileService.activeId(ctx).toUpperCase();
  }

  private static setActive(ctx: common.Context, id: string): void {
    try {
      const p: preferences.Preferences = preferences.getPreferencesSync(ctx, { name: PREFS_NAME });
      p.putSync(KEY_ACTIVE, id);
      p.flushSync();
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      p2Warn(TAG, `saving the active profile failed: code=${e.code}`);
    }
  }

  private static eventTitles(): string[] {
    const titles: string[] = [];
    for (const profile of PROFILES) {
      titles.push(profile.eventTitle);
    }
    return titles;
  }

  // Replaces the previous test data with this profile's: calendar event, gallery screenshots
  // (system save dialog), demo shared booking and demo AI memories.
  static async load(ctx: common.UIAbilityContext, profile: TripProfile): Promise<ProfileLoadResult> {
    const result: ProfileLoadResult = new ProfileLoadResult();
    result.photosWanted = profile.photos.length;
    TripProfileService.setActive(ctx, profile.id);
    MediaVisionService.clear();
    ShareService.clear();
    ShareService.injectDemoShare([profile.shared]);
    AgentMemoryService.injectDemoMemories(profile.memories);

    try {
      await DemoDataService.removeCalendarEvents(ctx, TripProfileService.eventTitles());
      result.calendar = await CalendarService.writeBack(ctx, profile.eventFor());
    } catch (err) {
      p2Warn(TAG, `calendar for "${profile.name}" failed: ${(err as Error).message}`);
    }
    try {
      result.photos = await DemoDataService.savePhotosToGallery(ctx, profile.photos);
    } catch (err) {
      p2Warn(TAG, `gallery for "${profile.name}" failed: ${(err as Error).message}`);
    }
    p2Info(TAG, `loaded "${profile.name}": calendar=${result.calendar} ` +
      `photos=${result.photos}/${result.photosWanted} shared=1 memories=${profile.memories.length}`);
    return result;
  }

  // Removes the test data again (calendar events, shared booking, AI memories, photo text).
  // Saved screenshots stay in the gallery; the photo search ignores them while no profile is loaded.
  static async clear(ctx: common.UIAbilityContext): Promise<number> {
    TripProfileService.setActive(ctx, '');
    MediaVisionService.clear();
    ShareService.clear();
    AgentMemoryService.clear();
    const removed: number = await DemoDataService.removeCalendarEvents(ctx, TripProfileService.eventTitles());
    p2Info(TAG, `test profile cleared, ${removed} calendar event(s) removed`);
    return removed;
  }
}
