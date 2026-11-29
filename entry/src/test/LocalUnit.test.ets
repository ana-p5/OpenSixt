import { describe, it, expect } from '@ohos/hypium';
import {
  CalendarEventInput,
  ConfigOption,
  ContinuationPacket,
  DigitalKeyData,
  HealRequest,
  KnockSharePayload,
  LiveViewData,
  PrivacySummary,
  ScenicPoi,
  TripState,
  VehicleOffer,
  WidgetCardData,
  WorldContext
} from '../main/ets/common/Types';
import { LocalNeedsService, NEEDS_SOURCE_RULES, TripNeeds } from '../main/ets/services/LocalNeedsService';
import { PrivacyFirewall } from '../main/ets/services/PrivacyFirewall';
import { extractFlightCode, TripWatchConfig, TripWatchService, WatchCheckReport } from '../main/ets/services/TripWatchService';
import { ERR_LIVE_VIEW_NOT_EXIST, LiveViewService } from '../main/ets/widgets/LiveViewService';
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

      const geoReq: HealRequest = PrivacyFirewall.buildGeofenceHeal('sess-1', 'ARRIVED_STATION');
      expect(geoReq.trigger).assertEqual('geofence_arrival');
      expect(geoReq.detail).assertEqual('ARRIVED_STATION');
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
      expect(Number.isNaN(cfg.destinationLat)).assertTrue();
      expect(Number.isNaN(cfg.destinationLon)).assertTrue();
      expect(Number.isFinite(cfg.destinationLat)).assertFalse();
      expect(Number.isFinite(cfg.destinationLon)).assertFalse();
      expect(cfg.baselineIsWinter).assertTrue();

      const emptyDestTrip: TripState = buildSampleTrip('live_sixt_stage', false);
      emptyDestTrip.world.destination_name = '';
      const emptyCfg: TripWatchConfig = TripWatchService.configFromTrip(emptyDestTrip);
      expect(emptyCfg.destinationName).assertEqual('');
      expect(Number.isNaN(emptyCfg.destinationLat)).assertTrue();
      expect(Number.isNaN(emptyCfg.destinationLon)).assertTrue();
    });

    it('preserves lastEmittedSignature across same-session startWatching re-apply with NaN coords', 0, async () => {
      let count1: number = 0;
      let count2: number = 0;
      const listener1 = (_req: HealRequest, _rep: WatchCheckReport): void => {
        count1 += 1;
      };
      const listener2 = (_req: HealRequest, _rep: WatchCheckReport): void => {
        count2 += 1;
      };
      const cfg1: TripWatchConfig = TripWatchService.configFromTrip(buildSampleTrip('live_sixt_stage', true));
      const cfg1Clone: TripWatchConfig = TripWatchService.configFromTrip(buildSampleTrip('live_sixt_stage', true));
      const cfg1Updated: TripWatchConfig = TripWatchService.configFromTrip(buildSampleTrip('live_sixt_stage', true));
      cfg1Updated.baselineIsWinter = false;
      const cfg2Trip: TripState = buildSampleTrip('live_sixt_stage', true);
      cfg2Trip.session_id = 'sess-alpine-002';
      const cfg2: TripWatchConfig = TripWatchService.configFromTrip(cfg2Trip);

      const req1: HealRequest = PrivacyFirewall.buildHealRequest('sess-alpine-001', 'weather_alert', 'Snowfall');
      const req1Updated: HealRequest = PrivacyFirewall.buildHealRequest('sess-alpine-001', 'flight_delay', 'LH123 +40m');
      const req2: HealRequest = PrivacyFirewall.buildHealRequest('sess-alpine-002', 'weather_alert', 'Snowfall');
      const report: WatchCheckReport = new WatchCheckReport();

      try {
        await TripWatchService.startWatching(cfg1, listener1);
        expect(TripWatchService.emitHealIfNew(req1, report)).assertTrue();
        expect(count1).assertEqual(1);
        expect(TripWatchService.emitHealIfNew(req1, report)).assertFalse();
        expect(count1).assertEqual(1);

        // Same session + NaN coords fast-path preserves signature and updates listener.
        await TripWatchService.startWatching(cfg1Clone, listener2);
        expect(TripWatchService.emitHealIfNew(req1, report)).assertFalse();
        expect(count2).assertEqual(0);
        expect(TripWatchService.emitHealIfNew(req1Updated, report)).assertTrue();
        expect(count2).assertEqual(1);

        // Same session + changed config preserves signature too.
        await TripWatchService.startWatching(cfg1Updated, listener2);
        expect(TripWatchService.emitHealIfNew(req1Updated, report)).assertFalse();
        expect(count2).assertEqual(1);

        // New session clears lastEmittedSignature so alerts can fire for the new trip.
        await TripWatchService.startWatching(cfg2, listener2);
        expect(TripWatchService.emitHealIfNew(req2, report)).assertTrue();
        expect(count2).assertEqual(2);
      } finally {
        TripWatchService.stopWatching(false);
      }
    });
  });

  describe('WidgetController.fromTrip', () => {
    it('maps a complete TripState into WidgetView with AI signals, route, and live banner', 0, () => {
      const trip: TripState = buildSampleTrip('live_sixt_stage', true);
      const view: WidgetView = WidgetController.fromTrip(trip);

      expect(view.hasTrip).assertTrue();
      expect(view.sessionId).assertEqual('sess-alpine-001');
      expect(view.badge).assertEqual('SELF-HEALED');
      expect(view.carTitle).assertEqual('BMW X3 xDrive');
      expect(view.totalPrice).assertEqual('724.29 EUR');
      expect(view.swapOfferId).assertEqual('');
      expect(view.upgradeHint).assertEqual('');
      expect(view.bayHint).assertEqual('MUC T2 · Deck P20 · Bay 14');
      expect(view.addonsLabel).assertEqual('All Inclusive Protection · Ski rack');
      expect(view.routeLabel).assertEqual('216 km · 2h 42m · Austria');
      expect(view.dateRange).assertEqual('Dec 4 19:00 → Dec 7 18:00');
      expect(view.aiSignals).assertEqual('9 signals · 0 PII · MUC Airport · 4 pax · Automatic · Ski gear');
      expect(view.liveBanner).assertEqual('LH123 Delayed +2h · Auto-Rebooked');
      expect(view.liveCapsule).assertEqual('SIXT · Rebooked 21:00');
      expect(view.isMock).assertFalse();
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

    it('cleanViewCopy clones without mutating source and clears transient image fields', 0, () => {
      const src: WidgetView = WidgetController.fromTrip(buildSampleTrip('live_sixt_stage', true));
      src.busy = true;
      src.agentStage = 'Asking SIXT...';
      const srcImages: Record<string, number> = {};
      srcImages['car_123'] = 42;
      src.formImages = srcImages;

      const clean: WidgetView = WidgetController.cleanViewCopy(src);
      expect(clean.sessionId).assertEqual('sess-alpine-001');
      expect(clean.carTitle).assertEqual('BMW X3 xDrive');
      expect(clean.busy).assertTrue();
      expect(clean.agentStage).assertEqual('Asking SIXT...');
      expect(clean.isMock).assertFalse();
      expect(clean.imgName).assertEqual('');
      expect(Object.keys(clean.formImages).length).assertEqual(0);

      clean.imgName = 'car_999';
      clean.formImages['car_999'] = 7;
      clean.message = 'Offline';
      expect(src.imgName).assertEqual('https://example.invalid/bmw-x3.png');
      expect(src.formImages['car_123']).assertEqual(42);
      expect(src.message).assertEqual('');

      const parsed: WidgetView = JSON.parse(JSON.stringify(clean)) as WidgetView;
      const roundTripped: WidgetView = WidgetController.cleanViewCopy(parsed);
      expect(roundTripped.sessionId).assertEqual('sess-alpine-001');
      expect(roundTripped.carTitle).assertEqual('BMW X3 xDrive');
      expect(roundTripped.imgName).assertEqual('');
      expect(Object.keys(roundTripped.formImages).length).assertEqual(0);
    });
  });

  describe('LiveViewService error classification', () => {
    it('identifies ERR_LIVE_VIEW_NOT_EXIST (1003500009) accurately', 0, () => {
      expect(ERR_LIVE_VIEW_NOT_EXIST).assertEqual(1003500009);
      expect(LiveViewService.isNotExistError(1003500009)).assertTrue();
      expect(LiveViewService.isNotExistError(1003500006)).assertFalse();
      expect(LiveViewService.isNotExistError(1003500011)).assertFalse();
      expect(LiveViewService.isNotExistError(0)).assertFalse();
    });
  });
}
