import { describe, it, expect } from '@ohos/hypium';
import {
  CalendarEventInput,
  ConfigOption,
  ContinuationPacket,
  DeviceLocationInput,
  DigitalKeyData,
  HealRequest,
  KnockSharePayload,
  LiveViewData,
  PrivacySummary,
  ScenicPoi,
  SenseRequest,
  TripState,
  VehicleOffer,
  WidgetCardData,
  WorldContext
} from '../main/ets/common/Types';
import { detectImageExtension } from '../main/ets/services/DemoDataService';
import { LocalNeedsService, NEEDS_SOURCE_RULES, TripNeeds } from '../main/ets/services/LocalNeedsService';
import { isOtherDemo, tripHits } from '../main/ets/services/MediaVisionService';
import { isClutterEvent, PrivacyFirewall } from '../main/ets/services/PrivacyFirewall';
import { ProfilePhoto, TripProfile, TripProfileService } from '../main/ets/services/TripProfiles';
import { extractFlightCode, TripWatchConfig, TripWatchService } from '../main/ets/services/TripWatchService';
import { encodePcm16ToWav, RecordedAudio } from '../main/ets/services/VoiceCoPilotService';
import { WidgetController, WidgetView } from '../main/ets/widgets/WidgetController';

// Local Hypium unit tests (entry/src/test/LocalUnit.test.ets).
// Scope: pure-logic static helpers that execute on the host JSVM without device hardware
// or native @kit.* runtime calls:
//   - PrivacyFirewall.scrubPii & HealRequest builders
//   - TripNeeds formatting (toLines / toChips) & LocalNeedsService.llmSupported resilience
//   - TripWatchService IATA flight code extraction & configFromTrip mapping
//   - WidgetController.fromTrip TripState -> WidgetView mapping & null-safety
// Hardware- and kit-dependent flows (CalendarKit, CoreVisionKit OCR, CoreSpeechKit ASR/TTS,
// LocationKit, FormKit, LiveViewKit, WorkScheduler) belong in on-device ohosTest suites.

function buildSampleTrip(mode: string, includeOptionals: boolean): TripState {
  const vehicle: VehicleOffer = {
    offer_id: 'offer-bmw-x3',
    title: 'BMW X3 xDrive',
    subtitle: 'SUV · Automatic',
    image_url: 'https://example.invalid/bmw-x3.png',
    transmission: 'Automatic',
    passengers: 5,
    bags: 4,
    is_electric: false,
    base_price: 299.0,
    currency: 'EUR'
  };

  const dreamUpgrade: VehicleOffer | null = includeOptionals ? {
    offer_id: 'offer-porsche-cayenne',
    title: 'Porsche Cayenne',
    subtitle: 'Luxury SUV · Automatic',
    image_url: 'https://example.invalid/porsche-cayenne.png',
    transmission: 'Automatic',
    passengers: 5,
    bags: 4,
    is_electric: false,
    base_price: 549.0,
    currency: 'EUR'
  } : null;

  const digitalKey: DigitalKeyData | null = includeOptionals ? {
    key_id: 'SIXT-KEY-427988',
    protocol: 'NearLink + NFC',
    bay_hint: 'MUC T2 · Deck P20 · Bay 14',
    locked: true,
    climate_on: false,
    cabin_temp_c: 21
  } : null;

  const scenicPoi: ScenicPoi | null = includeOptionals ? {
    name: 'Flexenpass Gallery Sunset Overlook',
    location: 'Arlberg Pass, Austria',
    detour_minutes: 8,
    pitch: 'Alpine sunset viewpoint along the final ascent to St. Anton.'
  } : null;

  const protections: ConfigOption[] = [
    { id: 'prot-all', label: 'All Inclusive Protection', price_label: '21.36 EUR / day', selected: true },
    { id: 'prot-basic', label: 'Basic Protection', price_label: '0.00 EUR / day', selected: false }
  ];

  const addons: ConfigOption[] = [
    { id: 'SR', label: 'Ski rack', price_label: '12.00 EUR / day', selected: true },
    { id: 'CS', label: 'Child seat', price_label: '9.00 EUR / day', selected: false }
  ];

  const mileagePlans: ConfigOption[] = [
    { id: 'mp-unlim', label: 'Unlimited km', price_label: 'Included', selected: true }
  ];

  const world: WorldContext = {
    origin_name: 'Munich Airport',
    destination_name: 'St. Anton am Arlberg, Austria',
    one_way_km: 216,
    roundtrip_km: 432,
    drive_minutes: 162,
    cross_border: true,
    cross_border_country: 'Austria',
    weather_label: 'Moderate snowfall · -6.2°C',
    temp_min_c: -6.2,
    temp_max_c: -1.5,
    is_winter: true
  };

  const privacy: PrivacySummary = {
    raw_items_scanned: 9,
    clutter_discarded: 3,
    pii_leaked: 0,
    tokens_shared: ['MUC Airport', '4 pax', 'Automatic', 'Ski gear', 'Extra token']
  };

  const calendarWriteback: CalendarEventInput = {
    title: 'SIXT Pickup: BMW X3 xDrive (LH123)',
    location: 'Munich Airport T2',
    start_iso: '2026-12-04T19:00:00+01:00',
    end_iso: '2026-12-07T18:00:00+01:00'
  };

  const widgetCard: WidgetCardData = {
    session_id: 'sess-alpine-001',
    badge: 'SELF-HEALED',
    car_title: 'BMW X3 xDrive',
    car_image_url: 'https://example.invalid/bmw-x3.png',
    total_price: '724.29 EUR',
    pickup_summary: 'MUC T2 · Fri 19:00',
    primary_cta: 'Confirm',
    upgrade_hint: includeOptionals ? 'Swap to Porsche Cayenne?' : ''
  };

  const liveView: LiveViewData = {
    active: true,
    capsule_text: 'SIXT · Rebooked 21:00',
    title: 'BMW X3 xDrive Ready',
    subtitle: 'MUC T2 · P20 Bay 14 · 724.29 EUR',
    progress_percent: 85,
    alert_banner: 'LH123 Delayed +2h · Auto-Rebooked'
  };

  const knockShare: KnockSharePayload = {
    session_id: 'sess-alpine-001',
    action: 'ADD_CO_DRIVER',
    trip_title: 'St. Anton Ski Weekend',
    car_title: 'BMW X3 xDrive',
    split_estimate: '181 EUR / person'
  };

  const continuation: ContinuationPacket = {
    session_id: 'sess-alpine-001',
    active_screen: 'copilot',
    reservation_id: 'RES-90210'
  };

  const trip: TripState = {
    session_id: 'sess-alpine-001',
    mode: mode,
    status: 'confirmed',
    spoken_reply: 'Your BMW X3 xDrive is ready in Bay 14.',
    reservation_id: 'RES-90210',
    vehicle: vehicle,
    dream_upgrade: dreamUpgrade,
    alternatives: [],
    total_price: '724.29 EUR',
    currency: 'EUR',
    pickup_at: '2026-12-04 19:00',
    return_at: '2026-12-07 18:00',
    pickup_station: 'Munich Airport T2',
    mileage_plans: mileagePlans,
    protections: protections,
    addons: addons,
    why_car: '4 seats, AWD, room for ski gear, automatic only.',
    why_protection: 'Alpine winter conditions.',
    why_mileage: 'Roundtrip 432 km covered.',
    world: world,
    privacy: privacy,
    digital_key: digitalKey,
    scenic_poi: scenicPoi,
    calendar_writeback: calendarWriteback,
    widget_card: widgetCard,
    live_view: liveView,
    knock_share: knockShare,
    continuation: continuation,
    cancel_fee: '0.00 EUR',
    last_heal_summary: 'Pickup shifted +2h after LH123 delay.',
    mcp_steps_completed: 10
  };
  return trip;
}

export default function localUnitTest(): void {
  describe('PrivacyFirewall.scrubPii', () => {
    it('redacts emails, IBANs, credit cards, phone numbers, passport IDs, and street addresses', 0, () => {
      const emailOut: string = PrivacyFirewall.scrubPii('Booking sent to alice.smith@example.com for MUC');
      expect(emailOut).assertContain('[EMAIL_REDACTED]');
      expect(emailOut.includes('alice.smith@example.com')).assertFalse();

      const ibanOut: string = PrivacyFirewall.scrubPii('Refund IBAN DE89 3704 0044 0532 0130 00 confirmed');
      expect(ibanOut).assertContain('[PAYMENT_REDACTED]');
      expect(ibanOut.includes('DE89')).assertFalse();

      const cardOut: string = PrivacyFirewall.scrubPii('Card 4532-1122-3344-5566 on file');
      expect(cardOut).assertContain('[PAYMENT_REDACTED]');
      expect(cardOut.includes('4532-1122-3344-5566')).assertFalse();

      const intlPhoneOut: string = PrivacyFirewall.scrubPii('Driver mobile +49 89 1234 5678 at terminal');
      expect(intlPhoneOut).assertContain('[PHONE_REDACTED]');
      expect(intlPhoneOut.includes('1234 5678')).assertFalse();

      const dePhoneOut: string = PrivacyFirewall.scrubPii('Desk phone 089/1234-5678 open late');
      expect(dePhoneOut).assertContain('[PHONE_REDACTED]');
      expect(dePhoneOut.includes('089/1234-5678')).assertFalse();

      const idOut: string = PrivacyFirewall.scrubPii('Holder Passport: C01X00T47 verified');
      expect(idOut).assertContain('[ID_REDACTED]');
      expect(idOut.includes('C01X00T47')).assertFalse();

      const addrOut: string = PrivacyFirewall.scrubPii('Home address: Leopoldstr 42, Munich');
      expect(addrOut).assertContain('[ADDRESS_REDACTED]');
      expect(addrOut.includes('Leopoldstr 42')).assertFalse();
    });

    it('preserves benign travel tokens and handles empty strings', 0, () => {
      const benign: string = 'Flight LH123 to MUC Airport with 4 friends on 2026-12-04';
      const cleaned: string = PrivacyFirewall.scrubPii(benign);
      expect(cleaned).assertContain('MUC Airport');
      expect(cleaned).assertContain('4 friends');
      expect(cleaned).assertContain('2026-12-04');
      expect(cleaned).assertEqual(benign);

      expect(PrivacyFirewall.scrubPii('')).assertEqual('');
    });

    it('builds strictly typed HealRequest payloads for watchdog and geofence triggers', 0, () => {
      const req: HealRequest = PrivacyFirewall.buildHealRequest('sess-1', 'weather_alert', 'Heavy snowfall');
      expect(req.session_id).assertEqual('sess-1');
      expect(req.trigger).assertEqual('weather_alert');
      expect(req.detail).assertEqual('Heavy snowfall');

      const geoReq: HealRequest = PrivacyFirewall.buildGeofenceHeal('sess-1', 'ENTER_MUC_AIRPORT');
      expect(geoReq.trigger).assertEqual('geofence_arrival');
      expect(geoReq.detail).assertEqual('ENTER_MUC_AIRPORT');
    });
  });

  describe('LocalNeedsService & TripWatchService pure helpers', () => {
    it('formats TripNeeds.toLines with backend-parseable passenger wording and full trip details', 0, () => {
      const needs: TripNeeds = new TripNeeds();
      needs.passengers = 4;
      needs.childSeat = true;
      needs.automatic = true;
      needs.winter = true;
      needs.luggage = '2 snowboards';
      needs.destination = 'St. Anton am Arlberg';
      needs.crossBorderCountry = 'Austria';
      needs.pickupPlace = 'Munich Airport (MUC)';
      needs.pickupTime = '2026-12-04T18:30:00+01:00';
      needs.returnTime = '2026-12-07T18:00:00+01:00';
      needs.source = NEEDS_SOURCE_RULES;

      const lines: string[] = needs.toLines();
      const joined: string = lines.join('\n');

      // Backend parser requires "<N> passengers" (not "Passengers: <N>") to seat 4 pax & pick ski rack.
      expect(joined).assertContain('4 passengers');
      expect(joined.includes('Passengers: 4')).assertFalse();
      expect(joined.toLowerCase()).assertContain('automatic');
      expect(joined.toLowerCase()).assertContain('winter');
      expect(joined).assertContain('2 snowboards');
      expect(joined).assertContain('St. Anton am Arlberg');
      expect(joined).assertContain('Austria');
      expect(joined).assertContain('Munich Airport (MUC)');
      expect(joined).assertContain('2026-12-04T18:30:00+01:00');
      expect(joined).assertContain('2026-12-07T18:00:00+01:00');
    });

    it('builds concise UI chips from TripNeeds and handles empty defaults cleanly', 0, () => {
      const needs: TripNeeds = new TripNeeds();
      needs.passengers = 4;
      needs.childSeat = true;
      needs.automatic = true;
      needs.winter = true;
      needs.luggage = '2 snowboards';
      needs.destination = 'St. Anton';
      needs.crossBorderCountry = 'Austria';
      needs.pickupPlace = 'Munich Airport (MUC)';

      const chips: string[] = needs.toChips();
      expect(chips.includes('4 people')).assertTrue();
      expect(chips.includes('Child seat')).assertTrue();
      expect(chips.includes('Automatic')).assertTrue();
      expect(chips.includes('Winter')).assertTrue();
      expect(chips.includes('2 snowboards')).assertTrue();
      expect(chips.includes('To St. Anton')).assertTrue();
      expect(chips.includes('Border: Austria')).assertTrue();
      expect(chips.includes('From Munich Airport (MUC)')).assertTrue();

      const emptyNeeds: TripNeeds = new TripNeeds();
      expect(emptyNeeds.toChips().length).assertEqual(0);
      expect(emptyNeeds.toLines().length).assertEqual(1);
    });

    it('reports local LLM support without throwing in non-device JSVM environments', 0, () => {
      const supported: boolean = LocalNeedsService.llmSupported();
      expect(typeof supported === 'boolean').assertTrue();
    });

    it('extracts IATA flight codes from calendar and OCR text cleanly', 0, () => {
      expect(extractFlightCode('Flight LH123 -> MUC · St. Anton Ski Crew')).assertEqual('LH123');
      expect(extractFlightCode('British Airways BA 952 arrival Terminal 1')).assertEqual('BA952');
      expect(extractFlightCode('')).assertEqual('');
      expect(extractFlightCode('Weekend ski chalet check-in at St. Anton')).assertEqual('');
      expect(extractFlightCode('Confirmation 987654 without airline prefix')).assertEqual('');

      const trip: TripState = buildSampleTrip('live_sixt_stage', true);
      const cfg: TripWatchConfig = TripWatchService.configFromTrip(trip);
      expect(cfg.sessionId).assertEqual('sess-alpine-001');
      expect(cfg.flightCode).assertEqual('LH123');
      expect(cfg.destinationName).assertEqual('St. Anton am Arlberg, Austria');
      expect(cfg.baselineIsWinter).assertTrue();
    });
  });

  describe('WidgetController.fromTrip', () => {
    it('maps a complete TripState into WidgetView with AI signals, route, and live banner', 0, () => {
      const trip: TripState = buildSampleTrip('fast_mock', true);
      const view: WidgetView = WidgetController.fromTrip(trip);

      expect(view.hasTrip).assertTrue();
      expect(view.sessionId).assertEqual('sess-alpine-001');
      expect(view.badge).assertEqual('SELF-HEALED');
      expect(view.carTitle).assertEqual('BMW X3 xDrive');
      expect(view.totalPrice).assertEqual('724.29 EUR');
      expect(view.swapOfferId).assertEqual('');
      expect(view.bayHint).assertEqual('MUC T2 · Deck P20 · Bay 14');
      expect(view.addonsLabel).assertEqual('All Inclusive Protection · Ski rack');
      expect(view.routeLabel).assertEqual('216 km · 2h 42m · Austria');
      expect(view.dateRange).assertEqual('Dec 4 19:00 → Dec 7 18:00');
      expect(view.aiSignals).assertEqual('9 signals · 0 PII · MUC Airport · 4 pax · Automatic · Ski gear');
      expect(view.liveBanner).assertEqual('LH123 Delayed +2h · Auto-Rebooked');
      expect(view.liveCapsule).assertEqual('SIXT · Rebooked 21:00');
      expect(view.isMock).assertTrue();
    });

    it('handles null dream_upgrade and null digital_key safely without crashing', 0, () => {
      const trip: TripState = buildSampleTrip('live_sixt_stage', false);
      const view: WidgetView = WidgetController.fromTrip(trip);

      expect(view.hasTrip).assertTrue();
      expect(view.carTitle).assertEqual('BMW X3 xDrive');
      expect(view.swapOfferId).assertEqual('');
      expect(view.bayHint).assertEqual('');
      expect(view.upgradeHint).assertEqual('');
      expect(view.isMock).assertFalse();
    });
  });

  describe('TripProfileService & gallery / clutter helpers', () => {
    it('exposes all 5 profiles with byId lookup, metadata, and 22 interleaved gallery photos', 0, () => {
      const profiles: TripProfile[] = TripProfileService.all();
      expect(profiles.length).assertEqual(5);

      const expectedIds: string[] = ['ski', 'como', 'ikea', 'family', 'berlin'];
      const expectedShortNames: string[] = ['Ski', 'Como', 'IKEA', 'Family', 'Berlin'];
      const expectedTripCounts: number[] = [3, 2, 2, 3, 2];

      let totalPhotos: number = 0;
      let totalTripPhotos: number = 0;
      let totalDecoyPhotos: number = 0;

      for (let idx: number = 0; idx < expectedIds.length; idx++) {
        const found: TripProfile | null = TripProfileService.byId(expectedIds[idx]);
        expect(found !== null).assertTrue();
        if (found === null) {
          continue;
        }
        expect(found.shortName).assertEqual(expectedShortNames[idx]);
        expect(found.tagline.length > 0).assertTrue();
        expect(found.tag()).assertEqual(expectedIds[idx].toUpperCase());
        expect(found.tripPhotoCount()).assertEqual(expectedTripCounts[idx]);
        expect(found.decoyPhotoCount()).assertEqual(2);
        expect(found.photos.length).assertEqual(found.gallery.length);
        expect(found.gallery.length).assertEqual(found.tripPhotoCount() + found.decoyPhotoCount());
        expect(found.gallery[0].isTripClue).assertFalse();

        for (let p: number = 0; p < found.gallery.length; p++) {
          const item: ProfilePhoto = found.gallery[p];
          expect(found.photos[p]).assertEqual(item.name);
          expect(item.rawfilePath()).assertEqual(`demo/${item.name}.png`);
          expect(item.label.length > 0).assertTrue();
          expect(item.capturedLabel.length > 0).assertTrue();
        }

        totalPhotos += found.gallery.length;
        totalTripPhotos += found.tripPhotoCount();
        totalDecoyPhotos += found.decoyPhotoCount();
      }

      expect(totalPhotos).assertEqual(22);
      expect(totalTripPhotos).assertEqual(12);
      expect(totalDecoyPhotos).assertEqual(10);
      expect(TripProfileService.byId('nonexistent') === null).assertTrue();
    });

    it('generates main trip + clutter events aligned with PrivacyFirewall clutter rules', 0, () => {
      const profiles: TripProfile[] = TripProfileService.all();
      for (const profile of profiles) {
        expect(profile.clutterEvents.length).assertEqual(2);
        const allEvents: CalendarEventInput[] = profile.allEventsFor();
        expect(allEvents.length).assertEqual(3);

        const mainEvent: CalendarEventInput = allEvents[0];
        expect(mainEvent.title).assertEqual(profile.eventTitle);
        expect(mainEvent.location).assertEqual(profile.eventLocation);
        expect(isClutterEvent(mainEvent)).assertFalse();

        for (let i: number = 1; i < allEvents.length; i++) {
          const clutterEv: CalendarEventInput = allEvents[i];
          expect(isClutterEvent(clutterEv)).assertTrue();
          expect(Date.parse(clutterEv.end_iso) > Date.parse(clutterEv.start_iso)).assertTrue();
          expect(PrivacyFirewall.scrubPii(clutterEv.title)).assertEqual(clutterEv.title);
        }
      }

      // Word-boundary check: "office" / "service" must NOT match the "ICE" train keyword.
      const officeSync: CalendarEventInput = {
        title: 'Office Daily Sync',
        location: 'Service Desk',
        start_iso: '2026-12-01T09:00:00+01:00',
        end_iso: '2026-12-01T09:30:00+01:00'
      };
      expect(isClutterEvent(officeSync)).assertTrue();

      const iceTrain: CalendarEventInput = {
        title: 'ICE 1007 -> Berlin Hbf',
        location: 'Berlin Hauptbahnhof',
        start_iso: '2026-12-01T10:30:00+01:00',
        end_iso: '2026-12-02T19:00:00+01:00'
      };
      expect(isClutterEvent(iceTrain)).assertFalse();
    });

    it('extracts accurate TripNeeds, lines, and calendar windows for all 5 mock profiles', 0, () => {
      const munichGps: DeviceLocationInput = {
        latitude: 48.1351,
        longitude: 11.5820,
        place_hint: 'Munich, Bavaria',
        geofence_event: ''
      };
      const earlierLunch: CalendarEventInput = {
        title: 'Team Lunch',
        location: 'Bistro Schwabing',
        start_iso: '2026-12-01T12:00:00+01:00',
        end_iso: '2026-12-01T13:00:00+01:00'
      };

      const buildProfileReq = (profileId: string, ocrTexts: string[], includeEarlierNonTrip: boolean): SenseRequest => {
        const profile: TripProfile | null = TripProfileService.byId(profileId);
        expect(profile !== null).assertTrue();
        const tripEvent: CalendarEventInput = (profile as TripProfile).eventFor();
        const events: CalendarEventInput[] = includeEarlierNonTrip ? [earlierLunch, tripEvent] : [tripEvent];
        return {
          device_id: 'unit-test-device',
          calendar_events: events,
          ocr_texts: ocrTexts,
          photos: [],
          location: munichGps,
          shared_items: [],
          agent_memories: (profile as TripProfile).memories.slice(),
          voice_prompt: '',
          demo_preset: '',
          fast_mock: false
        };
      };

      // 1. Ski profile
      const skiProfile: TripProfile = TripProfileService.byId('ski') as TripProfile;
      const skiEvent: CalendarEventInput = skiProfile.eventFor();
      const skiNeeds: TripNeeds = LocalNeedsService.extractFromRules(buildProfileReq('ski', [
        'BOARDING PASS Flight LH123 HAM MUC Arrival Terminal 2 Friday, 18:30 Group booking: 4 travellers',
        'BOOKING CONFIRMED Chalet St. Anton am Arlberg Austria Check-in Friday Check-out Monday 4 guests Ski room for 2 snowboards',
        'Ski weekend Rental car: automatic only Pick up at Munich Airport Bring 2 snowboards + helmets Snow chains? winter tyres! Return Monday, 18:00'
      ], true));
      expect(skiNeeds.passengers).assertEqual(4);
      expect(skiNeeds.automatic).assertTrue();
      expect(skiNeeds.winter).assertTrue();
      expect(skiNeeds.childSeat).assertFalse();
      expect(skiNeeds.vehicleStyle).assertEqual('AWD SUV');
      expect(skiNeeds.pickupPlace).assertEqual('Munich Airport T2');
      expect(skiNeeds.destination).assertEqual('St. Anton am Arlberg');
      expect(skiNeeds.crossBorderCountry).assertEqual('Austria');
      expect(skiNeeds.luggage).assertContain('2 snowboards');
      const skiLines: string = skiNeeds.toLines().join('\n');
      expect(skiLines).assertContain('4 passengers');
      expect(skiLines).assertContain('Vehicle preference: AWD SUV');
      expect(skiLines).assertContain('Destination: St. Anton am Arlberg, Austria');
      expect(skiLines).assertContain('Cross-border: Austria');
      expect(skiLines).assertContain('Pickup: Munich Airport T2 at ');
      const skiWindow: CalendarEventInput | null = skiNeeds.toCalendarWindow();
      expect(skiWindow !== null).assertTrue();
      if (skiWindow !== null) {
        expect(skiWindow.location).assertEqual('Munich Airport T2');
        expect(skiWindow.start_iso).assertEqual(skiEvent.start_iso);
        expect(skiWindow.end_iso).assertEqual(skiEvent.end_iso);
      }

      // 2. Como profile
      const comoNeeds: TripNeeds = LocalNeedsService.extractFromRules(buildProfileReq('como', [
        'BOOKING CONFIRMED Villa Bellagio, Lake Como Italy Check-in Saturday Check-out Monday 2 guests Anniversary package',
        'Anniversary trip Pick up at Munich Central Station Rental car: convertible if possible! 2 people, 2 weekend bags Drive over the Alps to Italy Return Monday, 19:00'
      ], true));
      expect(comoNeeds.passengers).assertEqual(2);
      expect(comoNeeds.automatic).assertFalse();
      expect(comoNeeds.winter).assertFalse();
      expect(comoNeeds.childSeat).assertFalse();
      expect(comoNeeds.vehicleStyle).assertEqual('convertible');
      expect(comoNeeds.pickupPlace).assertEqual('Munich Central Station');
      expect(comoNeeds.destination).assertEqual('Lake Como');
      expect(comoNeeds.crossBorderCountry).assertEqual('Italy');
      expect(comoNeeds.luggage).assertContain('2 weekend bags');
      const comoLines: string = comoNeeds.toLines().join('\n');
      expect(comoLines).assertContain('2 passengers');
      expect(comoLines).assertContain('Vehicle preference: convertible');
      expect(comoLines).assertContain('Destination: Lake Como, Italy');
      expect(comoLines).assertContain('Cross-border: Italy');
      expect(comoLines).assertContain('Pickup: Munich Central Station at ');

      // 3. IKEA profile
      const ikeaProfile: TripProfile = TripProfileService.byId('ikea') as TripProfile;
      const ikeaEvent: CalendarEventInput = ikeaProfile.eventFor();
      const ikeaNeeds: TripNeeds = LocalNeedsService.extractFromRules(buildProfileReq('ikea', [
        'Click & Collect READY FOR PICK-UP IKEA Muenchen-Brunnthal Pick-up Saturday, 10:00 Order items PAX wardrobe 236 cm Sofa, 3 seats 14 moving boxes',
        'Moving day Rental: cargo van (Sprinter size) 3 seats: me + 2 helpers Pick up at SIXT Munich East Return the van Saturday, 18:00 Manual gearbox is fine'
      ], true));
      expect(ikeaNeeds.passengers).assertEqual(3);
      expect(ikeaNeeds.automatic).assertFalse();
      expect(ikeaNeeds.winter).assertFalse();
      expect(ikeaNeeds.childSeat).assertFalse();
      expect(ikeaNeeds.vehicleStyle).assertEqual('cargo van (Sprinter)');
      expect(ikeaNeeds.pickupPlace).assertEqual('SIXT Munich East');
      expect(ikeaNeeds.destination).assertEqual('IKEA Brunnthal');
      expect(ikeaNeeds.crossBorderCountry).assertEqual('');
      expect(ikeaNeeds.luggage).assertContain('14 moving boxes');
      expect(ikeaNeeds.luggage).assertContain('PAX wardrobe');
      expect(ikeaNeeds.luggage).assertContain('sofa');
      const ikeaLines: string = ikeaNeeds.toLines().join('\n');
      expect(ikeaLines).assertContain('3 passengers');
      expect(ikeaLines).assertContain('Vehicle preference: cargo van (Sprinter)');
      expect(ikeaLines).assertContain('Pickup: SIXT Munich East at ');
      const ikeaWindow: CalendarEventInput | null = ikeaNeeds.toCalendarWindow();
      expect(ikeaWindow !== null).assertTrue();
      if (ikeaWindow !== null) {
        expect(ikeaWindow.location).assertEqual('SIXT Munich East');
        expect(ikeaWindow.start_iso).assertEqual(ikeaEvent.start_iso);
        expect(ikeaWindow.end_iso).assertEqual(ikeaEvent.end_iso);
      }

      // 4. Family profile (with OCR and without OCR)
      const familyNeeds: TripNeeds = LocalNeedsService.extractFromRules(buildProfileReq('family', [
        'BOARDING PASS Flight EW2034 HAM -> MUC Arrival Terminal 1 Sunday, 14:05 Family booking: 4 travellers 2 adults, 2 children (3 and 6)',
        'BOOKING CONFIRMED Family apartment\nRiva del Garda\nLake Garda, Italy\n7 nights, check-in Sunday 2 adults + 2 children',
        'Family holiday Rental car: automatic please 2 child seats (age 3 and 6)! 4 suitcases + stroller Pick up at Munich Airport Return next Sunday, 12:00'
      ], true));
      expect(familyNeeds.passengers).assertEqual(4);
      expect(familyNeeds.automatic).assertTrue();
      expect(familyNeeds.winter).assertFalse();
      expect(familyNeeds.childSeat).assertTrue();
      expect(familyNeeds.childSeatCount).assertEqual(2);
      expect(familyNeeds.vehicleStyle).assertEqual('estate or minivan');
      expect(familyNeeds.pickupPlace).assertEqual('Munich Airport T1');
      expect(familyNeeds.destination).assertEqual('Riva del Garda');
      expect(familyNeeds.crossBorderCountry).assertEqual('Italy');
      expect(familyNeeds.luggage).assertContain('4 suitcases');
      expect(familyNeeds.luggage).assertContain('stroller');
      const familyLines: string = familyNeeds.toLines().join('\n');
      expect(familyLines).assertContain('4 passengers');
      expect(familyLines).assertContain('2 child seats needed');
      expect(familyLines).assertContain('Vehicle preference: estate or minivan');
      expect(familyLines).assertContain('Destination: Riva del Garda, Italy');
      expect(familyLines).assertContain('Cross-border: Italy');
      expect(familyLines).assertContain('Pickup: Munich Airport T1 at ');

      const familyCalOnly: TripNeeds = LocalNeedsService.extractFromRules(buildProfileReq('family', [], false));
      expect(familyCalOnly.passengers).assertEqual(4);
      expect(familyCalOnly.destination).assertEqual('Lake Garda');
      expect(familyCalOnly.crossBorderCountry).assertEqual('Italy');

      // 5. Berlin profile
      const berlinProfile: TripProfile = TripProfileService.byId('berlin') as TripProfile;
      const berlinEvent: CalendarEventInput = berlinProfile.eventFor();
      const berlinNeeds: TripNeeds = LocalNeedsService.extractFromRules(buildProfileReq('berlin', [
        'TRAIN TICKET ICE 1007 Muenchen Hbf -> Berlin Hbf Tuesday, arrival 10:30 1 adult, 2nd class Car 7, seat 54',
        'BOOKING CONFIRMED Hotel Berlin Mitte 1 guest, 1 night Check-in Tuesday Check-out Wednesday Client workshop at Potsdamer Platz Carry-on only'
      ], true));
      expect(berlinNeeds.passengers).assertEqual(1);
      expect(berlinNeeds.automatic).assertFalse();
      expect(berlinNeeds.winter).assertFalse();
      expect(berlinNeeds.childSeat).assertFalse();
      expect(berlinNeeds.vehicleStyle).assertEqual('electric');
      expect(berlinNeeds.pickupPlace).assertEqual('Berlin Hauptbahnhof');
      expect(berlinNeeds.destination).assertEqual('Berlin Mitte');
      expect(berlinNeeds.crossBorderCountry).assertEqual('');
      expect(berlinNeeds.luggage).assertContain('carry-on');
      const berlinLines: string = berlinNeeds.toLines().join('\n');
      expect(berlinLines).assertContain('1 passengers');
      expect(berlinLines).assertContain('Vehicle preference: electric');
      expect(berlinLines).assertContain('Pickup: Berlin Hauptbahnhof at ');
      expect(berlinLines).assertContain('Destination: Berlin Mitte');
      expect(berlinLines).assertContain('Luggage: carry-on');
      const berlinWindow: CalendarEventInput | null = berlinNeeds.toCalendarWindow();
      expect(berlinWindow !== null).assertTrue();
      if (berlinWindow !== null) {
        expect(berlinWindow.location).assertEqual('Berlin Hauptbahnhof');
        expect(berlinWindow.start_iso).assertEqual(berlinEvent.start_iso);
        expect(berlinWindow.end_iso).assertEqual(berlinEvent.end_iso);
      }
    });

    it('scores travel OCR text with enhanced TRIP_WORDS and detects image magic bytes', 0, () => {
      expect(tripHits('Villa Bellagio Lake Como Italy') > 0).assertTrue();
      expect(tripHits('IKEA Click & Collect order ready for pick-up') > 0).assertTrue();
      expect(tripHits('Moving day cargo van Sprinter size') > 0).assertTrue();
      expect(tripHits('')).assertEqual(0);
      expect(tripHits('Morning cappuccino and croissant on wooden table')).assertEqual(0);

      expect(isOtherDemo('DEMO DATA · PROFILE SKI', 'SKI')).assertFalse();
      expect(isOtherDemo('DEMO DATA · PROFILE SKI', 'COMO')).assertTrue();
      expect(isOtherDemo('DEMO DATA · PROFILE SKI', '')).assertTrue();
      expect(isOtherDemo('Plain boarding pass text', 'SKI')).assertFalse();

      const jpegBytes: Uint8Array = new Uint8Array([0xFF, 0xD8, 0xFF, 0xE0]);
      const pngBytes: Uint8Array = new Uint8Array([0x89, 0x50, 0x4E, 0x47]);
      const emptyBytes: Uint8Array = new Uint8Array([]);
      expect(detectImageExtension(jpegBytes)).assertEqual('jpg');
      expect(detectImageExtension(pngBytes)).assertEqual('png');
      expect(detectImageExtension(emptyBytes)).assertEqual('png');
    });
  });

  describe('VoiceCoPilotService.encodePcm16ToWav', () => {
    it('writes a valid 44-byte RIFF/WAVE header for 16kHz mono PCM16 with exact payload bytes', 0, () => {
      const pcm: Uint8Array = new Uint8Array([0x00, 0x00, 0xFF, 0x7F, 0x00, 0x80, 0x34, 0x12]);
      const wav: Uint8Array = encodePcm16ToWav(pcm, 16000, 1);

      expect(wav.byteLength).assertEqual(44 + pcm.byteLength);

      const view: DataView = new DataView(wav.buffer, wav.byteOffset, wav.byteLength);
      const readAscii = (offset: number, length: number): string => {
        let out: string = '';
        for (let i: number = 0; i < length; i++) {
          out += String.fromCharCode(view.getUint8(offset + i));
        }
        return out;
      };

      // RIFF header
      expect(readAscii(0, 4)).assertEqual('RIFF');
      expect(view.getUint32(4, true)).assertEqual(36 + pcm.byteLength);
      expect(readAscii(8, 4)).assertEqual('WAVE');

      // fmt sub-chunk
      expect(readAscii(12, 4)).assertEqual('fmt ');
      expect(view.getUint32(16, true)).assertEqual(16);
      expect(view.getUint16(20, true)).assertEqual(1); // PCM format
      expect(view.getUint16(22, true)).assertEqual(1); // channels
      expect(view.getUint32(24, true)).assertEqual(16000); // sample rate
      expect(view.getUint32(28, true)).assertEqual(32000); // byte rate = 16000 * 1 * 2
      expect(view.getUint16(32, true)).assertEqual(2); // block align = 1 * 2
      expect(view.getUint16(34, true)).assertEqual(16); // bits per sample

      // data sub-chunk
      expect(readAscii(36, 4)).assertEqual('data');
      expect(view.getUint32(40, true)).assertEqual(pcm.byteLength);

      // Payload bytes preserved verbatim
      for (let i: number = 0; i < pcm.byteLength; i++) {
        expect(wav[44 + i]).assertEqual(pcm[i]);
      }

      const recorded: RecordedAudio = new RecordedAudio('UklGRg==', 500, wav.byteLength);
      expect(recorded.wavBase64).assertEqual('UklGRg==');
      expect(recorded.durationMs).assertEqual(500);
      expect(recorded.byteLength).assertEqual(52);
    });

    it('handles empty PCM input cleanly with a valid 44-byte empty WAV header', 0, () => {
      const emptyPcm: Uint8Array = new Uint8Array(0);
      const wav: Uint8Array = encodePcm16ToWav(emptyPcm);

      expect(wav.byteLength).assertEqual(44);
      const view: DataView = new DataView(wav.buffer, wav.byteOffset, wav.byteLength);
      expect(view.getUint32(4, true)).assertEqual(36);
      expect(view.getUint16(20, true)).assertEqual(1);
      expect(view.getUint16(22, true)).assertEqual(1);
      expect(view.getUint32(24, true)).assertEqual(16000);
      expect(view.getUint32(28, true)).assertEqual(32000);
      expect(view.getUint16(32, true)).assertEqual(2);
      expect(view.getUint16(34, true)).assertEqual(16);
      expect(view.getUint32(40, true)).assertEqual(0);
    });
  });
}
