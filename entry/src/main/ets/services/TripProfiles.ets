// ============================================================
// TEST TRIP PROFILES: fictional DEMO data for testing "Get my car".
// Loading a profile writes its trip + everyday clutter events into the REAL
// calendar, saves its interleaved gallery photos (travel screenshots + everyday
// camera-roll decoys) to the REAL gallery (cached after first save), and sets
// demo AI memories. Nothing here is real user data; every travel screenshot is
// marked "DEMO DATA · PROFILE <ID>".
// ============================================================
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { BusinessError } from '@kit.BasicServicesKit';
import { CalendarEventInput } from '../common/Types';
import { AgentMemoryService } from './AgentMemoryService';
import { CalendarService } from './CalendarService';
import { DemoDataService } from './DemoDataService';
import { MediaVisionService } from './MediaVisionService';
import { p2Info, p2Warn } from './P2Log';
import { ShareService } from './ShareService';

const TAG: string = 'TripProfiles';
const PREFS_NAME: string = 'sixt_test_profile';
const KEY_ACTIVE: string = 'active_profile';
const KEY_SAVED_GALLERIES: string = 'saved_gallery_profiles';

function pad(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

// Trips are in Germany/Austria/Italy in winter, so times are written in CET (+01:00).
function isoAt(day: Date, time: string): string {
  return `${day.getFullYear()}-${pad(day.getMonth() + 1)}-${pad(day.getDate())}T${time}:00+01:00`;
}

export class ProfilePhoto {
  name: string;
  label: string;
  isTripClue: boolean;
  capturedLabel: string;

  constructor(name: string, label: string, isTripClue: boolean, capturedLabel: string) {
    this.name = name;
    this.label = label;
    this.isTripClue = isTripClue;
    this.capturedLabel = capturedLabel;
  }

  rawfilePath(): string {
    return `demo/${this.name}.png`;
  }
}

export class ClutterEventSpec {
  title: string;
  location: string;
  dayOffset: number;
  startTime: string;
  endTime: string;

  constructor(title: string, location: string, dayOffset: number, startTime: string, endTime: string) {
    this.title = title;
    this.location = location;
    this.dayOffset = dayOffset;
    this.startTime = startTime;
    this.endTime = endTime;
  }
}

export class TripProfile {
  id: string; // also the marker on its screenshots ("PROFILE SKI")
  shortName: string;
  name: string;
  tagline: string;
  description: string;
  eventTitle: string = '';
  eventLocation: string = '';
  startWeekday: number = 5; // 0 = Sunday ... 6 = Saturday; the next one, 1 to 7 days ahead
  startTime: string = '10:00';
  days: number = 0; // return this many days after the start (0 = same day)
  endTime: string = '18:00';
  photos: string[] = []; // interleaved basenames matching gallery (resources/rawfile/demo/<name>.png)
  gallery: ProfilePhoto[] = []; // interleaved real camera-roll order (decoys + travel screenshots)
  clutterEvents: ClutterEventSpec[] = [];
  memories: string[] = [];

  constructor(id: string, shortName: string, name: string, tagline: string, description: string) {
    this.id = id;
    this.shortName = shortName;
    this.name = name;
    this.tagline = tagline;
    this.description = description;
  }

  // The profile's main trip calendar event, dated from today so it is always within the 14-day calendar window.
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

  // Main trip event followed by dated everyday clutter events (discarded by PrivacyFirewall).
  allEventsFor(): CalendarEventInput[] {
    const events: CalendarEventInput[] = [this.eventFor()];
    const today: Date = new Date();
    for (const spec of this.clutterEvents) {
      const day: Date = new Date(today.getFullYear(), today.getMonth(), today.getDate() + spec.dayOffset);
      events.push({
        title: spec.title,
        location: spec.location,
        start_iso: isoAt(day, spec.startTime),
        end_iso: isoAt(day, spec.endTime)
      });
    }
    return events;
  }

  tripPhotoCount(): number {
    let count: number = 0;
    for (const photo of this.gallery) {
      if (photo.isTripClue) {
        count += 1;
      }
    }
    return count;
  }

  decoyPhotoCount(): number {
    let count: number = 0;
    for (const photo of this.gallery) {
      if (!photo.isTripClue) {
        count += 1;
      }
    }
    return count;
  }

  // Marker printed on this profile's screenshots.
  tag(): string {
    return this.id.toUpperCase();
  }
}

function galleryNames(gallery: ProfilePhoto[]): string[] {
  const names: string[] = [];
  for (const photo of gallery) {
    names.push(photo.name);
  }
  return names;
}

function buildProfiles(): TripProfile[] {
  const ski: TripProfile = new TripProfile(
    'ski',
    'Ski',
    'Ski weekend',
    'Alps · 4 pax · Snow',
    '4 friends fly into Munich for St. Anton · automatic · 2 snowboards · snow'
  );
  ski.eventTitle = 'Flight LH123 -> MUC · St. Anton Ski Crew (4 friends)';
  ski.eventLocation = 'Munich Airport T2';
  ski.startWeekday = 5;
  ski.startTime = '18:30';
  ski.days = 3;
  ski.endTime = '18:00';
  ski.gallery = [
    new ProfilePhoto('ski_decoy_coffee', 'Morning Cappuccino', false, 'Today · 08:15'),
    new ProfilePhoto('ski_boarding_pass', 'LH123 Boarding Pass', true, 'Today · 09:14'),
    new ProfilePhoto('ski_decoy_gear', 'Snowboards Packed', false, 'Yesterday · 20:30'),
    new ProfilePhoto('ski_chalet_booking', 'St. Anton Chalet', true, 'Yesterday · 18:40'),
    new ProfilePhoto('ski_trip_note', 'Ski Crew Note', true, '2 days ago · 21:05')
  ];
  ski.photos = galleryNames(ski.gallery);
  ski.clutterEvents = [
    new ClutterEventSpec('Daily Sync · Team Standup', 'Room 3B / Video Call', 1, '09:30', '09:45'),
    new ClutterEventSpec('Dentist Appointment', 'Dr. Weber Clinic', 2, '14:00', '14:45')
  ];
  ski.memories = [
    'ChatGPT memory: User prefers an automatic AWD SUV with winter tires and ski rack when driving to the Alps',
    'ChatGPT memory: Avoid manual transmission; likes full protection with zero deductible on mountain trips'
  ];

  const como: TripProfile = new TripProfile(
    'como',
    'Como',
    'Lake Como getaway',
    'Italy · 2 pax · Convertible',
    'Couple drives from Munich Central Station to Bellagio, Italy · convertible wish · light luggage'
  );
  como.eventTitle = 'Lake Como Anniversary Escape · Bellagio Villa (2 guests)';
  como.eventLocation = 'Munich Central Station';
  como.startWeekday = 6;
  como.startTime = '09:30';
  como.days = 2;
  como.endTime = '19:00';
  como.gallery = [
    new ProfilePhoto('como_decoy_espresso', 'Balcony Espresso', false, 'Today · 09:05'),
    new ProfilePhoto('como_villa_booking', 'Villa Bellagio', true, 'Today · 10:22'),
    new ProfilePhoto('como_decoy_dog', 'Park Walk', false, 'Yesterday · 16:45'),
    new ProfilePhoto('como_trip_note', 'Anniversary Note', true, 'Yesterday · 19:10')
  ];
  como.photos = galleryNames(como.gallery);
  como.clutterEvents = [
    new ClutterEventSpec('Gym Workout · Upper Body', 'FitBox Studio', 1, '18:00', '19:15'),
    new ClutterEventSpec('1:1 with Manager', 'Zoom Call', 2, '11:00', '11:30')
  ];
  como.memories = [
    'ChatGPT memory: User loves open-top driving on sunny trips and would pick a convertible for two',
    'ChatGPT memory: Wants full protection when driving abroad'
  ];

  const ikea: TripProfile = new TripProfile(
    'ikea',
    'IKEA',
    'IKEA move',
    'Munich · Cargo van · 1 day',
    'Studio move in Munich with 2 helpers · wardrobe, sofa, 14 boxes · cargo van for one day'
  );
  ikea.eventTitle = 'IKEA Brunnthal Click & Collect · Studio Move (2 helpers)';
  ikea.eventLocation = 'SIXT Munich East';
  ikea.startWeekday = 6;
  ikea.startTime = '09:00';
  ikea.days = 0;
  ikea.endTime = '18:00';
  ikea.gallery = [
    new ProfilePhoto('ikea_decoy_boxes', 'Stacked Boxes', false, 'Today · 08:40'),
    new ProfilePhoto('ikea_order', 'IKEA Click & Collect', true, 'Today · 11:05'),
    new ProfilePhoto('ikea_decoy_pizza', 'Kitchen Margherita', false, 'Yesterday · 19:50'),
    new ProfilePhoto('ikea_moving_note', 'Moving Day Note', true, 'Yesterday · 17:20')
  ];
  ikea.photos = galleryNames(ikea.gallery);
  ikea.clutterEvents = [
    new ClutterEventSpec('Groceries Pickup', 'REWE Market', 1, '17:30', '18:00'),
    new ClutterEventSpec('Pay Bills & Utility Review', 'Home Desk', 2, '20:00', '20:30')
  ];
  ikea.memories = [
    'ChatGPT memory: User is moving flats in Munich this month and has no car',
    'ChatGPT memory: Prefers the cheapest option for one-day errands'
  ];

  const family: TripProfile = new TripProfile(
    'family',
    'Family',
    'Family holiday',
    'Lake Garda · 2+2 · Child seats',
    '2 adults + 2 kids fly into Munich for Lake Garda, Italy · 2 child seats · 4 suitcases'
  );
  family.eventTitle = 'Flight EW2034 -> MUC · Family holiday Lake Garda (2 adults, 2 kids)';
  family.eventLocation = 'Munich Airport T1';
  family.startWeekday = 0;
  family.startTime = '14:05';
  family.days = 7;
  family.endTime = '12:00';
  family.gallery = [
    new ProfilePhoto('family_decoy_suitcases', 'Packed Suitcases', false, 'Today · 07:55'),
    new ProfilePhoto('family_boarding_pass', 'EW2034 Boarding Pass', true, 'Today · 09:30'),
    new ProfilePhoto('family_decoy_gelato', 'Gelato Cones', false, 'Yesterday · 15:15'),
    new ProfilePhoto('family_apartment_booking', 'Riva del Garda Stay', true, 'Yesterday · 14:00'),
    new ProfilePhoto('family_packing_note', 'Family Packing List', true, '2 days ago · 20:10')
  ];
  family.photos = galleryNames(family.gallery);
  family.clutterEvents = [
    new ClutterEventSpec('Haircut Appointment', 'Salon Nord', 1, '16:00', '16:45'),
    new ClutterEventSpec('Laundry & Dry Cleaning', 'Corner Wash', 2, '10:30', '11:00')
  ];
  family.memories = [
    'ChatGPT memory: User travels with two young children and always needs child seats',
    'ChatGPT memory: Prefers an automatic estate or minivan with lots of boot space for family trips'
  ];

  const berlin: TripProfile = new TripProfile(
    'berlin',
    'Berlin',
    'Business trip Berlin',
    'Berlin · 1 pax · Electric',
    '1 traveller arrives by train at Berlin Hbf · 2 days · carry-on only · electric preferred'
  );
  berlin.eventTitle = 'ICE 1007 -> Berlin Hbf · Client workshop';
  berlin.eventLocation = 'Berlin Hauptbahnhof';
  berlin.startWeekday = 2;
  berlin.startTime = '10:30';
  berlin.days = 1;
  berlin.endTime = '19:00';
  berlin.gallery = [
    new ProfilePhoto('berlin_decoy_desk', 'Morning Workspace', false, 'Today · 08:30'),
    new ProfilePhoto('berlin_train_ticket', 'ICE 1007 Ticket', true, 'Today · 10:15'),
    new ProfilePhoto('berlin_decoy_street', 'Evening Street Walk', false, 'Yesterday · 18:25'),
    new ProfilePhoto('berlin_hotel_booking', 'Hotel Berlin Mitte', true, 'Yesterday · 13:40')
  ];
  berlin.photos = galleryNames(berlin.gallery);
  berlin.clutterEvents = [
    new ClutterEventSpec('Daily Sync · Sprint Standup', 'Teams Call', 1, '09:00', '09:15'),
    new ClutterEventSpec('Birthday Reminder · Alex', 'Call at Noon', 3, '12:00', '12:15')
  ];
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
  clutterWritten: number = 0;
  photos: number = 0;
  photosWanted: number = 0;
  galleryCached: boolean = false;
}

export class SeedAllResult {
  savedPhotos: number = 0;
  totalPhotos: number = 0;
  savedProfileIds: string[] = [];
}

export class TripProfileService {
  static all(): TripProfile[] {
    return PROFILES;
  }

  static byId(id: string): TripProfile | null {
    for (const profile of PROFILES) {
      if (profile.id === id) {
        return profile;
      }
    }
    return null;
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

  static savedGalleryIds(ctx: common.Context): string[] {
    try {
      preferences.removePreferencesFromCacheSync(ctx, { name: PREFS_NAME });
      const raw: string =
        preferences.getPreferencesSync(ctx, { name: PREFS_NAME }).getSync(KEY_SAVED_GALLERIES, '[]') as string;
      if (raw.length === 0) {
        return [];
      }
      const parsed: string[] = JSON.parse(raw) as string[];
      if (!Array.isArray(parsed)) {
        return [];
      }
      const cleaned: string[] = [];
      for (const entry of parsed) {
        if (typeof entry === 'string' && entry.length > 0 && !cleaned.includes(entry)) {
          cleaned.push(entry);
        }
      }
      return cleaned;
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      p2Warn(TAG, `reading saved gallery ids failed: code=${e.code}`);
      return [];
    }
  }

  static isGallerySaved(ctx: common.Context, id: string): boolean {
    if (id.length === 0) {
      return false;
    }
    return TripProfileService.savedGalleryIds(ctx).includes(id);
  }

  static allGalleriesSaved(ctx: common.Context): boolean {
    const saved: string[] = TripProfileService.savedGalleryIds(ctx);
    for (const profile of PROFILES) {
      if (!saved.includes(profile.id)) {
        return false;
      }
    }
    return PROFILES.length > 0;
  }

  private static setActive(ctx: common.Context, id: string): void {
    try {
      preferences.removePreferencesFromCacheSync(ctx, { name: PREFS_NAME });
      const p: preferences.Preferences = preferences.getPreferencesSync(ctx, { name: PREFS_NAME });
      p.putSync(KEY_ACTIVE, id);
      p.flushSync();
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      p2Warn(TAG, `saving the active profile failed: code=${e.code}`);
    }
  }

  private static markGalleriesSaved(ctx: common.Context, ids: string[]): string[] {
    const merged: string[] = TripProfileService.savedGalleryIds(ctx);
    for (const id of ids) {
      if (id.length > 0 && !merged.includes(id)) {
        merged.push(id);
      }
    }
    try {
      preferences.removePreferencesFromCacheSync(ctx, { name: PREFS_NAME });
      const p: preferences.Preferences = preferences.getPreferencesSync(ctx, { name: PREFS_NAME });
      p.putSync(KEY_SAVED_GALLERIES, JSON.stringify(merged));
      p.flushSync();
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      p2Warn(TAG, `saving gallery cache state failed: code=${e.code}`);
    }
    return merged;
  }

  private static eventTitles(): string[] {
    const titles: string[] = [];
    for (const profile of PROFILES) {
      if (!titles.includes(profile.eventTitle)) {
        titles.push(profile.eventTitle);
      }
      for (const clutter of profile.clutterEvents) {
        if (!titles.includes(clutter.title)) {
          titles.push(clutter.title);
        }
      }
    }
    return titles;
  }

  // Replaces the previous test data with this profile's: main trip + clutter calendar events,
  // gallery photos (skipped if already cached unless forceSaveGallery is true), and demo AI memories.
  static async load(
    ctx: common.UIAbilityContext,
    profile: TripProfile,
    forceSaveGallery: boolean = false
  ): Promise<ProfileLoadResult> {
    const result: ProfileLoadResult = new ProfileLoadResult();
    result.photosWanted = profile.photos.length;
    TripProfileService.setActive(ctx, profile.id);
    MediaVisionService.clear();
    ShareService.clear();
    AgentMemoryService.injectDemoMemories(profile.memories);

    try {
      await DemoDataService.removeCalendarEvents(ctx, TripProfileService.eventTitles());
      const events: CalendarEventInput[] = profile.allEventsFor();
      if (events.length > 0) {
        result.calendar = await CalendarService.writeBack(ctx, events[0]);
      }
      for (let i: number = 1; i < events.length; i++) {
        const wroteClutter: boolean = await CalendarService.writeBack(ctx, events[i]);
        if (wroteClutter) {
          result.clutterWritten += 1;
        }
      }
    } catch (err) {
      p2Warn(TAG, `calendar for "${profile.name}" failed: ${(err as Error).message}`);
    }

    if (!forceSaveGallery && TripProfileService.isGallerySaved(ctx, profile.id)) {
      result.galleryCached = true;
      result.photos = profile.photos.length;
    } else {
      try {
        result.photos = await DemoDataService.savePhotosToGallery(ctx, profile.photos);
        if (result.photos > 0) {
          TripProfileService.markGalleriesSaved(ctx, [profile.id]);
        }
      } catch (err) {
        p2Warn(TAG, `gallery for "${profile.name}" failed: ${(err as Error).message}`);
      }
    }

    p2Info(TAG, `loaded "${profile.name}": calendar=${result.calendar} clutter=${result.clutterWritten} ` +
      `photos=${result.photos}/${result.photosWanted} cached=${result.galleryCached} ` +
      `memories=${profile.memories.length}`);
    return result;
  }

  // Saves all unique demo photos across all 5 profiles in ONE HarmonyOS save dialog,
  // marking covered profiles as cached so subsequent switches are 1-tap instant.
  static async seedAllGalleries(ctx: common.UIAbilityContext): Promise<SeedAllResult> {
    const result: SeedAllResult = new SeedAllResult();
    const allNames: string[] = [];
    for (const profile of PROFILES) {
      for (const name of profile.photos) {
        if (!allNames.includes(name)) {
          allNames.push(name);
        }
      }
    }
    result.totalPhotos = allNames.length;
    if (allNames.length === 0) {
      return result;
    }

    try {
      const saved: number = await DemoDataService.savePhotosToGallery(ctx, allNames);
      result.savedPhotos = saved;
      if (saved >= result.totalPhotos) {
        const allIds: string[] = [];
        for (const profile of PROFILES) {
          allIds.push(profile.id);
        }
        TripProfileService.markGalleriesSaved(ctx, allIds);
        result.savedProfileIds = allIds;
      } else if (saved > 0) {
        const coveredIds: string[] = [];
        let remaining: number = saved;
        for (const profile of PROFILES) {
          if (remaining >= profile.photos.length) {
            coveredIds.push(profile.id);
            remaining -= profile.photos.length;
          } else {
            break;
          }
        }
        if (coveredIds.length > 0) {
          TripProfileService.markGalleriesSaved(ctx, coveredIds);
          result.savedProfileIds = coveredIds;
        }
      }
    } catch (err) {
      p2Warn(TAG, `seedAllGalleries failed: ${(err as Error).message}`);
    }

    p2Info(TAG, `seedAllGalleries: saved=${result.savedPhotos}/${result.totalPhotos} ` +
      `profiles=[${result.savedProfileIds.join(',')}]`);
    return result;
  }

  // Removes the test data again (trip + clutter calendar events, AI memories, photo text) and pending shares.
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
