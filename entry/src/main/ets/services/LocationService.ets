import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { geoLocationManager } from '@kit.LocationKit';
import { DeviceLocationInput } from '../common/Types';
import { ContextResult } from './ContextResult';
import { p2Error, p2Info, p2Warn } from './P2Log';
import { LOCATION_PERMISSIONS, PermissionService } from './PermissionService';

const TAG: string = 'Location';

const LOCATING_TIMEOUT_MS: number = 10000;

function buildPlaceHint(addresses: geoLocationManager.GeoAddress[]): string {
  if (addresses.length === 0) {
    return '';
  }
  const addr: geoLocationManager.GeoAddress = addresses[0];
  if (addr.placeName !== undefined && addr.placeName.trim().length > 0) {
    return addr.placeName.trim();
  }
  const parts: string[] = [];
  if (addr.locality !== undefined && addr.locality.trim().length > 0) {
    parts.push(addr.locality.trim());
  }
  if (addr.administrativeArea !== undefined && addr.administrativeArea.trim().length > 0 &&
    addr.administrativeArea.trim() !== addr.locality?.trim()) {
    parts.push(addr.administrativeArea.trim());
  }
  return parts.join(', ');
}

// Current GPS + reverse geocoding (-> SenseRequest.location), via @kit.LocationKit.
export class LocationService {
  // Real fix -> SenseRequest.location with a reverse-geocoded place hint (no geofence event).
  private static async describe(loc: geoLocationManager.Location): Promise<DeviceLocationInput> {
    let placeHint: string = '';
    try {
      if (geoLocationManager.isGeocoderAvailable()) {
        const reverseReq: geoLocationManager.ReverseGeoCodeRequest = {
          latitude: loc.latitude,
          longitude: loc.longitude,
          maxItems: 1
        };
        const addresses: geoLocationManager.GeoAddress[] =
          await geoLocationManager.getAddressesFromLocation(reverseReq);
        placeHint = buildPlaceHint(addresses);
      }
    } catch (geoErr) {
      const bizErr: BusinessError = geoErr as BusinessError;
      p2Warn(TAG, `reverse geocoding failed: code=${bizErr.code} msg=${bizErr.message}`);
    }

    const result: DeviceLocationInput = {
      latitude: loc.latitude,
      longitude: loc.longitude,
      place_hint: placeHint,
      geofence_event: ''
    };
    return result;
  }

  // Last location the system knows (no new fix needed), or null if there is none.
  private static async lastKnown(): Promise<ContextResult<DeviceLocationInput | null>> {
    try {
      const loc: geoLocationManager.Location = geoLocationManager.getLastLocation();
      const result: DeviceLocationInput = await LocationService.describe(loc);
      p2Info(TAG, `background: using last known location, hint="${result.place_hint}"`);
      return new ContextResult<DeviceLocationInput | null>(result, false, 'last known location (app in background)');
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Warn(TAG, `background: no last known location: code=${bizErr.code} msg=${bizErr.message}`);
      return new ContextResult<DeviceLocationInput | null>(null, false, 'no location (app in background)');
    }
  }

  // Handoff contract method: 1-line call returning real GPS + reverse geocoding,
  // or null if there is no real location (the request then carries no location).
  static async getCurrentLocation(ctx?: common.Context): Promise<DeviceLocationInput | null> {
    const res: ContextResult<DeviceLocationInput | null> = await LocationService.getCurrent(ctx);
    return res.value;
  }

  // Returns the real device location with reverse geocoding, or null. Never a made-up location.
  static async getCurrent(_ctx?: common.Context): Promise<ContextResult<DeviceLocationInput | null>> {
    try {
      const uiCtx: common.UIAbilityContext | undefined = PermissionService.getContext() ?? undefined;
      const granted: boolean = PermissionService.hasLocationPermissions() ||
        await PermissionService.ensurePermissions(LOCATION_PERMISSIONS, uiCtx);
      if (!granted) {
        p2Warn(TAG, 'location permission denied; sending no location');
        return new ContextResult<DeviceLocationInput | null>(null, false, 'no location: permission denied');
      }

      if (!geoLocationManager.isLocationEnabled()) {
        p2Warn(TAG, 'system location switch is off; sending no location');
        return new ContextResult<DeviceLocationInput | null>(null, false, 'no location: location switched off');
      }

      const request: geoLocationManager.SingleLocationRequest = {
        locatingPriority: geoLocationManager.LocatingPriority.PRIORITY_LOCATING_SPEED,
        locatingTimeoutMs: LOCATING_TIMEOUT_MS
      };
      const loc: geoLocationManager.Location = await geoLocationManager.getCurrentLocation(request);
      const result: DeviceLocationInput = await LocationService.describe(loc);
      p2Info(TAG, `getCurrent REAL (${result.latitude.toFixed(4)}, ${result.longitude.toFixed(4)}) hint="${result.place_hint}"`);
      return new ContextResult<DeviceLocationInput | null>(result, false, 'device GPS location');
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Error(TAG, `getCurrent failed: code=${bizErr.code} msg=${bizErr.message}`);
      if (!PermissionService.canPrompt()) {
        // App working in the background (One Tap widget plan): a fresh fix is usually refused
        // without background location access, so use the last real location instead of demo data.
        return LocationService.lastKnown();
      }
      return new ContextResult<DeviceLocationInput | null>(null, false, `no location: GPS error (${bizErr.code ?? -1})`);
    }
  }
}
