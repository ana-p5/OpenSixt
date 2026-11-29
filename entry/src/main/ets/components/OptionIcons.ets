// HarmonyOS system symbols for the trip options in TripState (protections, mileage_plans, addons).
// Add-ons are matched by SIXT charge code first, then by words in the label, so add-ons the
// live SIXT API returns under other codes still get a fitting icon; anything else gets a generic one.
import { ConfigOption } from '../common/Types';

export function protectionSymbol(): Resource {
  return $r('sys.symbol.checkmark_shield');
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
