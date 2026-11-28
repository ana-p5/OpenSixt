// Shared types for the SIXT Sixth Sense v1 API contract.
// Source of truth: the team's `api_contract.md` (v1). Keep this file in sync with it.

// ============================================================
// INPUTS: Collected On-Device by HarmonyOS NEXT Native Kits
// ============================================================

export interface CalendarEventInput {
  title: string;
  location: string;
  start_iso: string;
  end_iso: string;
}

export interface DeviceLocationInput {
  latitude: number;
  longitude: number;
  place_hint: string;
  geofence_event: string;
}

export interface PhotoInput {
  filename: string;
  image_b64: string;
  ocr_text: string;
  captured_iso: string;
}

export interface SharedItemInput {
  source: string;
  title: string;
  text: string;
  url: string;
}

export interface SenseRequest {
  device_id: string;
  calendar_events: CalendarEventInput[];
  ocr_texts: string[];
  photos: PhotoInput[];
  location: DeviceLocationInput | null;
  shared_items: SharedItemInput[];
  voice_prompt: string;
  demo_preset: string;
  fast_mock: boolean;
}

export interface CopilotRequest {
  session_id: string;
  message: string;
  swap_offer_id: string;
  add_addon_code: string;
  remove_addon_code: string;
  protection_id: string;
  mileage_plan_number: string;
}

export interface ConfirmRequest {
  session_id: string;
  sms_opt_in: boolean;
}

export interface HealRequest {
  session_id: string;
  trigger: string;
  detail: string;
}

export interface CancelRequest {
  session_id: string;
  confirm: boolean;
}

// ============================================================
// OUTPUTS: Flat, Strict-ArkTS TripState + Native OS Payloads
// ============================================================

export interface VehicleOffer {
  offer_id: string;
  title: string;
  subtitle: string;
  image_url: string;
  transmission: string;
  passengers: number;
  bags: number;
  is_electric: boolean;
  base_price: number;
  currency: string;
}

export interface ConfigOption {
  id: string;
  label: string;
  price_label: string;
  selected: boolean;
}

export interface WorldContext {
  origin_name: string;
  destination_name: string;
  one_way_km: number;
  roundtrip_km: number;
  drive_minutes: number;
  cross_border: boolean;
  cross_border_country: string;
  weather_label: string;
  temp_min_c: number;
  temp_max_c: number;
  is_winter: boolean;
}

export interface PrivacySummary {
  raw_items_scanned: number;
  clutter_discarded: number;
  pii_leaked: number;
  tokens_shared: string[];
}

export interface DigitalKeyData {
  key_id: string;
  protocol: string;
  bay_hint: string;
  locked: boolean;
  climate_on: boolean;
  cabin_temp_c: number;
}

export interface ScenicPoi {
  name: string;
  location: string;
  detour_minutes: number;
  pitch: string;
}

// Ready-to-render block for @kit.FormKit (Home/Minus-One Service Widget)
export interface WidgetCardData {
  session_id: string;
  badge: string;          // "STAGED" | "CONFIRMED" | "SELF-HEALED" | "CANCELLED"
  car_title: string;
  car_image_url: string;
  total_price: string;
  pickup_summary: string;
  primary_cta: string;    // "Confirm" | "Unlock Key" | "Re-Stage"
  upgrade_hint: string;
}

// Ready-to-render block for @kit.LiveViewKit (Lock-Screen & Status-Bar Capsule)
export interface LiveViewData {
  active: boolean;
  capsule_text: string;
  title: string;
  subtitle: string;
  progress_percent: number;
  alert_banner: string;
}

// Ready-to-pass block for @kit.ShareKit (Knock-to-Share Co-Driver Tap)
export interface KnockSharePayload {
  session_id: string;
  action: string;
  trip_title: string;
  car_title: string;
  split_estimate: string;
}

// Minimal packet for UIAbility.onContinue(wantParam) (Phone -> Tablet/HiCar)
export interface ContinuationPacket {
  session_id: string;
  active_screen: string;
  reservation_id: string;
}

export interface TripState {
  session_id: string;
  mode: string;             // "live_sixt_stage" | "fast_mock"
  status: string;           // "staged" | "confirmed" | "cancelled"
  spoken_reply: string;
  reservation_id: string;

  vehicle: VehicleOffer;
  dream_upgrade: VehicleOffer | null;
  alternatives: VehicleOffer[];
  total_price: string;
  currency: string;
  pickup_at: string;
  return_at: string;
  pickup_station: string;

  mileage_plans: ConfigOption[];
  protections: ConfigOption[];
  addons: ConfigOption[];
  why_car: string;
  why_protection: string;
  why_mileage: string;

  world: WorldContext;
  privacy: PrivacySummary;

  digital_key: DigitalKeyData | null;
  scenic_poi: ScenicPoi | null;
  calendar_writeback: CalendarEventInput;
  widget_card: WidgetCardData;
  live_view: LiveViewData;
  knock_share: KnockSharePayload;
  continuation: ContinuationPacket;

  cancel_fee: string;
  last_heal_summary: string;
  mcp_steps_completed: number;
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
