// Shared DTOs. Verbatim copy of api_contract.md section 1 ("Strict ArkTS Shared Types").
// Do not edit here without updating api_contract.md and telling the team.

// ============================================================
// INPUTS: Collected On-Device by HarmonyOS NEXT Native Kits
// ============================================================

export interface CalendarEventInput {
  title: string;        // e.g. "Flight LH123 -> MUC" or "St. Anton Airbnb"
  location: string;     // e.g. "Munich Airport T2" or ""
  start_iso: string;    // ISO-8601 e.g. "2026-12-04T18:30:00+01:00"
  end_iso: string;
}

export interface DeviceLocationInput {
  latitude: number;
  longitude: number;
  place_hint: string;     // Reverse-geocoded city/airport or ""
  geofence_event: string; // "" | "ENTER_MUC_AIRPORT" | "EXIT_HOME" | "ARRIVED_STATION"
}

export interface PhotoInput {
  filename: string;
  image_b64: string;      // Resized JPEG base64 (<= 800 KB, without or with data: prefix)
  ocr_text: string;       // Extracted locally via @kit.CoreVisionKit
  captured_iso: string;
}

export interface SharedItemInput {
  source: string;         // "mail" | "reel" | "browser" | "chat" | "knock_share"
  title: string;
  text: string;
  url: string;
}

export interface SenseRequest {
  device_id: string;                      // e.g. "huawei-mate-60" or "deveco-emu"
  calendar_events: CalendarEventInput[];  // @kit.CalendarKit
  ocr_texts: string[];                    // @kit.CoreVisionKit (boarding pass / notes)
  photos: PhotoInput[];                   // @kit.MediaLibraryKit (PhotoViewPicker)
  location: DeviceLocationInput | null;   // @kit.LocationKit
  shared_items: SharedItemInput[];        // @kit.ShareKit / Want receiver
  agent_memories: string[];               // Third-party AI agent memories/instructions relevant to booking (e.g. ChatGPT)
  voice_prompt: string;                   // @kit.CoreSpeechKit or Celia Intent prompt
  demo_preset: string;                    // "" | "alpine_ski" | "lake_como" | "ikea_move"
  fast_mock: boolean;                     // true = 50ms mock response for rapid UI dev
}

export interface CopilotRequest {
  session_id: string;
  message: string;              // Voice/text transcript ("" if structured tap action)
  swap_offer_id: string;        // Non-empty to swap car (e.g. dream upgrade)
  add_addon_code: string;       // e.g. "AD" (Knock-to-Share co-driver!), "SR", "CS"
  remove_addon_code: string;    // e.g. "AD", "SR"
  protection_id: string;        // Package ID from TripState.protections
  mileage_plan_number: string;  // Plan number from TripState.mileage_plans
}

export interface ConfirmRequest {
  session_id: string;
  sms_opt_in: boolean;          // Default true
}

export interface HealRequest {
  session_id: string;
  trigger: string;              // "flight_delay" | "traffic_jam" | "weather_alert" | "geofence_arrival"
  detail: string;               // Optional live context e.g. "LH123 delayed +120m"
}

export interface CancelRequest {
  session_id: string;
  confirm: boolean;             // false = preview cost (Step 1), true = finalize cancel (Step 2)
}

export interface CarSearchRequest {
  pickup_location: string;      // e.g. "Munich Airport" ("" defaults to "Munich Airport")
  return_location: string;      // "" = same as pickup_location
  pickup_date: string;          // "YYYY-MM-DD" ("" = default +5 days)
  return_date: string;          // "YYYY-MM-DD" ("" = pickup_date + 3 days)
  pickup_time: string;          // "HH:MM" ("" = "10:00")
  return_time: string;          // "HH:MM" ("" = "18:00")
  vehicle_type: number;         // 1 = car (0 defaults to 1), 2 = truck/van
  transmission: string;         // "" | "automatic" | "manual"
  electric_only: boolean;       // true = EVs only
  has_navigation: boolean;      // true = built-in GPS only
  min_passengers: number;       // 0 = no minimum
  min_bags: number;             // 0 = no minimum
  car_group_types: string[];    // [] = all, e.g. ["SUV", "MIDSIZE_SUV", "LUXURY_SUV", "CONVERTIBLE", "VAN"]
  max_price: number;            // 0 = no cap (filters base_price <= max_price)
  sort: string;                 // "" | "price_asc" | "price_desc"
  driver_age: number;           // 0 = default 29 (otherwise 18..100)
  language: string;             // "" = "en", or BCP-47 tag e.g. "de", "en"
  page: number;                 // 1-indexed page (0 or 1 = page 1)
  offer_matrix_id: string;      // "" on first search; pass previous offer_matrix_id to paginate (page > 1)
  fast_mock: boolean;           // true = <50ms mock catalog for rapid UI dev
}

// ============================================================
// OUTPUTS: Flat, Strict-ArkTS TripState + Native OS Payloads
// ============================================================

export interface VehicleOffer {
  offer_id: string;
  title: string;                // e.g. "BMW X3 M50"
  subtitle: string;             // e.g. "SUV · Automatic"
  image_url: string;            // Real SIXT CDN PNG
  transmission: string;         // "Automatic" | "Manual"
  passengers: number;
  bags: number;
  is_electric: boolean;
  base_price: number;
  currency: string;             // "EUR"
}

export interface ConfigOption {
  id: string;                   // plan_number, package id, or charge_code ("SR", "AD", "UF", "CS")
  label: string;                // e.g. "All Inclusive Protection", "Ski rack"
  price_label: string;          // e.g. "21.36 EUR / day"
  selected: boolean;
}

export interface WorldContext {
  origin_name: string;          // e.g. "Munich Airport"
  destination_name: string;     // e.g. "St. Anton am Arlberg, Austria"
  one_way_km: number;           // Live OSRM road distance
  roundtrip_km: number;
  drive_minutes: number;
  cross_border: boolean;
  cross_border_country: string; // "" if domestic
  weather_label: string;        // Live Open-Meteo e.g. "Snowfall · -6.2°C"
  temp_min_c: number;
  temp_max_c: number;
  is_winter: boolean;
}

export interface PrivacySummary {
  raw_items_scanned: number;
  clutter_discarded: number;
  pii_leaked: number;           // Always 0
  tokens_shared: string[];      // e.g. ["MUC Airport", "4 pax", "Automatic", "Cross-border AT"]
}

export interface DigitalKeyData {
  key_id: string;               // e.g. "SIXT-KEY-427988"
  protocol: string;             // "NearLink + NFC"
  bay_hint: string;             // e.g. "MUC T2 · Deck P20 · Bay 14"
  locked: boolean;
  climate_on: boolean;
  cabin_temp_c: number;
}

export interface ScenicPoi {
  name: string;                 // e.g. "Flexenpass Gallery Sunset Overlook"
  location: string;
  detour_minutes: number;
  pitch: string;
}

// Ready-to-render block for @kit.FormKit (Home/Minus-One Service Widget)
export interface WidgetCardData {
  session_id: string;
  badge: string;                // "STAGED" | "CONFIRMED" | "SELF-HEALED" | "CANCELLED"
  car_title: string;
  car_image_url: string;
  total_price: string;          // e.g. "724.29 EUR"
  pickup_summary: string;       // e.g. "MUC T2 · Fri 19:00"
  primary_cta: string;          // "Confirm" | "Unlock Key" | "Re-Stage"
  upgrade_hint: string;         // e.g. "Swap to Porsche Cayenne?" or ""
}

// Ready-to-render block for @kit.LiveViewKit (Lock-Screen & Status-Bar Capsule)
export interface LiveViewData {
  active: boolean;
  capsule_text: string;         // Short pill e.g. "SIXT · Bay 14" or "Rebooked 21:00"
  title: string;                // e.g. "BMW X3 M50 Ready"
  subtitle: string;             // e.g. "MUC T2 · P20 Bay 14 · 724.29 EUR"
  progress_percent: number;     // 0..100 (stages: 50 staged, 85 confirmed, 100 unlocked)
  alert_banner: string;         // "" or "LH123 Delayed +2h · Auto-Rebooked"
}

// Ready-to-pass block for @kit.ShareKit (Knock-to-Share Co-Driver Tap)
export interface KnockSharePayload {
  session_id: string;
  action: string;               // "ADD_CO_DRIVER"
  trip_title: string;
  car_title: string;
  split_estimate: string;       // e.g. "181 EUR / person"
}

// Minimal packet for UIAbility.onContinue(wantParam) (Phone -> Tablet/HiCar)
export interface ContinuationPacket {
  session_id: string;
  active_screen: string;        // "vault" | "copilot" | "cockpit"
  reservation_id: string;
}

export interface TripState {
  session_id: string;
  mode: string;                 // "live_sixt_stage" | "fast_mock"
  status: string;               // "staged" | "confirmed" | "cancelled"
  spoken_reply: string;         // Feed straight into @kit.CoreSpeechKit TTS!
  reservation_id: string;       // "" until confirmed

  // Vehicle & Pricing
  vehicle: VehicleOffer;
  dream_upgrade: VehicleOffer | null;
  alternatives: VehicleOffer[];
  total_price: string;          // e.g. "724.29 EUR"
  currency: string;
  pickup_at: string;            // "2026-12-04 19:00"
  return_at: string;            // "2026-12-07 18:00"
  pickup_station: string;

  // Tailored Configuration & Provenance
  mileage_plans: ConfigOption[];
  protections: ConfigOption[];
  addons: ConfigOption[];
  why_car: string;
  why_protection: string;
  why_mileage: string;

  // Live World & Privacy
  world: WorldContext;
  privacy: PrivacySummary;

  // Post-Booking & HarmonyOS Native Surface Payloads
  digital_key: DigitalKeyData | null;
  scenic_poi: ScenicPoi | null;
  calendar_writeback: CalendarEventInput;
  widget_card: WidgetCardData;
  live_view: LiveViewData;
  knock_share: KnockSharePayload;
  continuation: ContinuationPacket;

  // Cancellation state
  cancel_fee: string;           // Populated on confirm=false preview e.g. "0.00 EUR"
  last_heal_summary: string;    // "" or description of latest self-heal
  mcp_steps_completed: number;  // 9 when staged, 10 when confirmed
}

export interface CarSearchResponse {
  mode: string;                 // "live_sixt_stage" | "fast_mock"
  offer_matrix_id: string;      // Pass back with page > 1 to fetch additional pages
  pickup_station: string;       // Resolved SIXT branch name e.g. "Munich Airport"
  return_station: string;       // Resolved return branch name
  pickup_at: string;            // "YYYY-MM-DD HH:MM"
  return_at: string;            // "YYYY-MM-DD HH:MM"
  total_offers: number;         // Total matching offers
  page: number;                 // Current 1-indexed page
  total_pages: number;          // Total available pages (0 if no offers)
  has_more: boolean;            // true if another page is available
  offers: VehicleOffer[];       // Strictly typed VehicleOffer list
}

export interface HealthResponse {
  ok: boolean;
  version: string;
  mcp_live: boolean;
  llm_live: boolean;
}

export interface ApiError {
  error: string;
}

export interface CopilotVoiceRequest {
  session_id: string;
  audio_b64: string;
  audio_format: string;
  message: string;
}

export interface CopilotVoiceResponse {
  transcript: string;
  reply: string;
  actions: string[];
  trip: TripState;
}

export interface TranscribeRequest {
  audio_b64: string;
  audio_format: string;
}

export interface TranscribeResponse {
  transcript: string;
}
