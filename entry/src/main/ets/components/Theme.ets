// Shared visual tokens and pure formatting helpers for the SIXT Sixth Sense automotive HUD.
// Palette: Obsidian #08090C, Card #14161B, Hairline #262A31, SIXT Orange #FF5F00,
// Confirmed Green #2E9E4F, Self-Heal Blue #1E6FD9.

export const COLOR_OBSIDIAN: string = '#08090C';
export const COLOR_SURFACE: string = '#0E1015';
export const COLOR_CARD: string = '#14161B';
export const COLOR_ELEVATED: string = '#1C1F26';
export const COLOR_HAIRLINE: string = '#262A31';
export const COLOR_ORANGE: string = '#FF5F00';
export const COLOR_ORANGE_DIM: string = '#29FF5F00';
export const COLOR_GREEN: string = '#2E9E4F';
export const COLOR_GREEN_DIM: string = '#242E9E4F';
export const COLOR_HEAL_BLUE: string = '#1E6FD9';
export const COLOR_HEAL_BLUE_DIM: string = '#281E6FD9';
export const COLOR_DANGER: string = '#D93B3B';
export const COLOR_DANGER_DIM: string = '#26D93B3B';
export const COLOR_TEXT_PRIMARY: string = '#FFFFFF';
export const COLOR_TEXT_SECONDARY: string = '#C5CAD3';
export const COLOR_MUTED: string = '#9AA0A6';

// Prices like the SIXT app: currency symbol first, two decimals ("€228.21").
const CURRENCY_SYMBOLS: Map<string, string> = new Map<string, string>([
  ['EUR', '€'], ['USD', '$'], ['GBP', '£'], ['CHF', 'CHF '], ['JPY', '¥'], ['CNY', '¥']
]);

// '' (no currency from the backend) -> no symbol; the app does not assume EUR.
export function currencySymbol(code: string): string {
  const upper: string = code.trim().toUpperCase();
  if (upper.length === 0) {
    return '';
  }
  return CURRENCY_SYMBOLS.get(upper) ?? `${upper} `;
}

// SIXT style: amount first, symbol after for € / CHF ("57.05 €"), before for $ / £ / ¥.
export function formatMoney(amount: number, currency: string): string {
  const sym: string = currencySymbol(currency).trim();
  const before: boolean = sym === '$' || sym === '£' || sym === '¥';
  if (sym.length === 0) {
    return amount.toFixed(2);
  }
  return before ? `${sym}${amount.toFixed(2)}` : `${amount.toFixed(2)} ${sym}`;
}

export class PriceValue {
  amount: number = 0;
  code: string = '';
}

// "228.21 EUR" -> { amount: 228.21, code: 'EUR' }; null if it isn't a price.
export function parsePrice(raw: string): PriceValue | null {
  const m: RegExpExecArray | null = new RegExp('^\\s*([0-9]+(?:[.,][0-9]+)?)\\s*([A-Za-z]{3})\\s*$').exec(raw ?? '');
  if (m === null) {
    return null;
  }
  const v: PriceValue = new PriceValue();
  v.amount = Number.parseFloat(m[1].replace(',', '.'));
  v.code = m[2].toUpperCase();
  return v;
}

// Rental days between "2026-12-03 19:00" style timestamps (rounded up, at least 1).
export function rentalDays(pickupAt: string, returnAt: string): number {
  const re: RegExp = new RegExp('^(\\d{4})-(\\d{2})-(\\d{2})[ T](\\d{2}):(\\d{2})');
  const a: RegExpExecArray | null = re.exec(pickupAt ?? '');
  const b: RegExpExecArray | null = re.exec(returnAt ?? '');
  if (a === null || b === null) {
    return 1;
  }
  const t1: number = new Date(Number.parseInt(a[1]), Number.parseInt(a[2]) - 1, Number.parseInt(a[3]),
    Number.parseInt(a[4]), Number.parseInt(a[5])).getTime();
  const t2: number = new Date(Number.parseInt(b[1]), Number.parseInt(b[2]) - 1, Number.parseInt(b[3]),
    Number.parseInt(b[4]), Number.parseInt(b[5])).getTime();
  return Math.max(1, Math.ceil((t2 - t1) / 86400000 - 0.01));
}

// Backend price strings ("228.21 EUR") -> "€228.21"; anything unparseable is returned as is.
export function formatPriceLabel(raw: string): string {
  const m: RegExpExecArray | null = new RegExp('^\\s*([0-9]+(?:[.,][0-9]+)?)\\s*([A-Za-z]{3})\\s*$').exec(raw ?? '');
  if (m === null) {
    return raw ?? '';
  }
  return formatMoney(Number.parseFloat(m[1].replace(',', '.')), m[2]);
}

export function formatPriceDelta(dreamPrice: number, currentPrice: number, currency: string): string {
  const code: string = currency;
  if (dreamPrice <= 0) {
    return 'Upgrade offer';
  }
  if (currentPrice <= 0) {
    return formatMoney(dreamPrice, code);
  }
  const diff: number = dreamPrice - currentPrice;
  if (Math.abs(diff) < 0.01) {
    return 'Same base rate';
  }
  const sign: string = diff > 0 ? '+' : '-';
  return `${sign}${currencySymbol(code)}${Math.abs(diff).toFixed(2)}`;
}

export function formatDriveMinutes(minutes: number): string {
  if (minutes <= 0) {
    return '';
  }
  const hrs: number = Math.floor(minutes / 60);
  const mins: number = Math.round(minutes % 60);
  if (hrs > 0 && mins > 0) {
    return `${hrs}h ${mins}m`;
  }
  if (hrs > 0) {
    return `${hrs}h`;
  }
  return `${mins}m`;
}

// Layout tokens: one gutter, one control height, one CTA height, one sheet radius.
export const SPACE_GUTTER: number = 24;
export const CONTROL_HEIGHT: number = 48;
export const CTA_HEIGHT: number = 58;
export const RADIUS_SHEET: number = 20;
export const TOP_BAR_HEIGHT: number = 48;

// "Studio" card gradient (SIXT offer cards): graphite top, copper top-right, blue-grey floor.
export const STUDIO_STOPS_TOP: string = '#1C2127';
export const STUDIO_STOPS_MID: string = '#3F474F';
export const STUDIO_STOPS_FLOOR: string = '#8E9BA5';
export const STUDIO_STOPS_BOTTOM: string = '#161A1F';
export const STUDIO_COPPER: string = '#B3A77B70';
export const STUDIO_COPPER_CLEAR: string = '#00A77B70';
export const COLOR_CHIP: string = '#66000000';

// Background: graphite-to-obsidian gradient instead of flat black (top color also paints the
// status bar, bottom color the navigation bar, see EntryAbility).
export const COLOR_BG_TOP: string = '#191C24';
export const COLOR_BG_MID: string = '#0E1015';
export const COLOR_BG_BOTTOM: string = '#08090C';
// Soft SIXT-orange glow behind the car stage.
// Start-screen hero car (SIXT CDN fleet photo, loaded at runtime): app line-up centre and the
// One Tap widget's "Get my car" state.
export const SHOWCASE_PHOTO: string =
  'https://www.sixt.com/fileadmin2/files/global/user_upload/fleet/png/1050x600/bmw-m440i-grancoupe-4d-grey-2023.png';
export const COLOR_STAGE_GLOW: string = '#33FF5F00';

// Type scale (fp), aligned to the HarmonyOS headline / body / caption steps.
export const TYPE_DISPLAY: number = 30;   // car name
export const TYPE_TITLE: number = 20;     // sheet titles
export const TYPE_PRICE: number = 26;     // total price
export const TYPE_BODY: number = 16;      // buttons, body
export const TYPE_SUB: number = 14;       // secondary lines
export const TYPE_CAPTION: number = 12;   // labels, notes

// ---- Trip times and the digital-key countdown (shared by the app and the widgets) ----

const TRIP_TIME_RE: RegExp = new RegExp('^(\\d{4})-(\\d{2})-(\\d{2})[ T](\\d{2}):(\\d{2})');
const WEEKDAY_NAMES: string[] = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
const MONTH_NAMES: string[] = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

function two(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

// Trip time "YYYY-MM-DD HH:MM" (station time, read as the phone's local time) -> Date, or null.
export function tripTime(value: string): Date | null {
  const m: RegExpExecArray | null = TRIP_TIME_RE.exec(value ?? '');
  if (m === null) {
    return null;
  }
  return new Date(Number.parseInt(m[1]), Number.parseInt(m[2]) - 1, Number.parseInt(m[3]),
    Number.parseInt(m[4]), Number.parseInt(m[5]));
}

// "2026-12-04 19:00" -> "Fri 4 Dec · 19:00" (unparseable values are returned as they are).
export function prettyTripTime(value: string): string {
  const d: Date | null = tripTime(value);
  if (d === null) {
    return value;
  }
  return `${WEEKDAY_NAMES[d.getDay()]} ${d.getDate()} ${MONTH_NAMES[d.getMonth()]} · ` +
    `${two(d.getHours())}:${two(d.getMinutes())}`;
}

// Time left until the key works: "2d 4h 12m" when a day or more, else "03:12:05".
export function countdownLabel(ms: number): string {
  const total: number = Math.max(0, Math.floor(ms / 1000));
  const days: number = Math.floor(total / 86400);
  const hours: number = Math.floor((total % 86400) / 3600);
  const minutes: number = Math.floor((total % 3600) / 60);
  const seconds: number = total % 60;
  if (days > 0) {
    return `${days}d ${hours}h ${minutes}m`;
  }
  return `${two(hours)}:${two(minutes)}:${two(seconds)}`;
}
