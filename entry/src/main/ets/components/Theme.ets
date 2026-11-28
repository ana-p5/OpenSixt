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

export function formatMoney(amount: number, currency: string): string {
  const code: string = currency.length > 0 ? currency : 'EUR';
  return `${amount.toFixed(2)} ${code}`;
}

export function formatPriceDelta(dreamPrice: number, currentPrice: number, currency: string): string {
  const code: string = currency.length > 0 ? currency : 'EUR';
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
  return `${sign}${Math.abs(diff).toFixed(2)} ${code}`;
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
