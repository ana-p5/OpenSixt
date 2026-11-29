// HarmonyOS system symbols for the trip options in TripState (protections, mileage_plans, addons).
// Add-ons are matched by SIXT charge code first, then by words in the label, so add-ons the
// live SIXT API returns under other codes still get a fitting icon; anything else gets a generic one.
import { ConfigOption } from '../common/Types';

// First number in a price label ("21.36 EUR / day" -> 21.36); -1 if there is none.
function priceOf(opt: ConfigOption): number {
  const m: RegExpExecArray | null = new RegExp('(\\d+(?:[.,]\\d+)?)').exec(opt.price_label);
  return m === null ? -1 : Number.parseFloat(m[1].replace(',', '.'));
}

// Protection level 0 (no extra cover) .. 3 (all inclusive). Known SIXT package names decide first;
// other names are ranked by price among the offered packages (most expensive = 3).
export function protectionLevel(opt: ConfigOption, all: ConfigOption[]): number {
  const label: string = opt.label.toLowerCase();
  if (label.includes('no extra') || label.includes('none') || label.includes('liability only')) {
    return 0;
  }
  if (label.includes('all inclusive') || label.includes('all-inclusive') || label.includes('premium') ||
    label.includes('maximum')) {
    return 3;
  }
  if (label.includes('smart') || label.includes('medium') || label.includes('comfort')) {
    return 2;
  }
  if (label.includes('basic')) {
    return 1;
  }
  const price: number = priceOf(opt);
  if (price < 0) {
    return 1;
  }
  if (price === 0) {
    return 0;
  }
  const paid: number[] = [];
  for (const o of all) {
    const p: number = priceOf(o);
    if (p > 0 && !paid.includes(p)) {
      paid.push(p);
    }
  }
  paid.sort((a: number, b: number): number => a - b);
  const stepsBelowTop: number = paid.length - 1 - paid.indexOf(price);
  return Math.max(1, 3 - stepsBelowTop);
}

// Shield per level: warning (no extra cover), outline tick, filled tick, star (all inclusive).
export function protectionSymbol(opt: ConfigOption, all: ConfigOption[]): Resource {
  const level: number = protectionLevel(opt, all);
  if (level <= 0) {
    return $r('sys.symbol.exclamationmark_shield_fill');
  }
  if (level === 1) {
    return $r('sys.symbol.checkmark_shield');
  }
  if (level === 2) {
    return $r('sys.symbol.checkmark_shield_fill');
  }
  return $r('sys.symbol.star_shield_fill');
}

export function mileageSymbol(): Resource {
  return $r('sys.symbol.road');
}

export function addonSymbol(opt: ConfigOption): Resource {
  const code: string = opt.id.toUpperCase();
  const label: string = opt.label.toLowerCase();
  if (code === 'SR' || label.includes('ski') || label.includes('snowboard')) {
    return $r('sys.symbol.figure_skiing');
  }
  if (code === 'CS' || label.includes('child') || label.includes('baby') || label.includes('infant') ||
    label.includes('booster')) {
    return $r('sys.symbol.child_seat_carseat_right_circle');
  }
  if (code === 'AD' || label.includes('driver')) {
    return $r('sys.symbol.person_badge_plus');
  }
  if (code === 'UF' || label.includes('border') || label.includes('countr')) {
    return $r('sys.symbol.map');
  }
  if (label.includes('tire') || label.includes('tyre')) {
    return $r('sys.symbol.tire');
  }
  if (code === 'SC' || label.includes('snow') || label.includes('chain') || label.includes('winter')) {
    return $r('sys.symbol.snowflake');
  }
  if (label.includes('navi') || label.includes('gps')) {
    return $r('sys.symbol.navigation');
  }
  if (label.includes('fuel') || label.includes('charging')) {
    return $r('sys.symbol.fuelpump');
  }
  if (label.includes('wifi') || label.includes('wi-fi') || label.includes('hotspot')) {
    return $r('sys.symbol.wifi');
  }
  return $r('sys.symbol.plus_circle');
}
