import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { geoLocationManager } from '@kit.LocationKit';
import { DeviceLocationInput } from '../common/Types';
import { ContextResult } from './ContextResult';
import { p2Error, p2Info, p2Warn } from './P2Log';
import { LOCATION_PERMISSIONS, PermissionService } from './PermissionService';

const TAG: string = 'Location';

const GEOFENCE_EXPIRATION_MS: number = 24 * 60 * 60 * 1000;
const LOCATING_TIMEOUT_MS: number = 10000;

export type GeofenceListener = (geofenceEvent: string) => void;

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

// Current GPS + reverse geocoding (-> SenseRequest.location) and
// GNSS geofencing (-> POST /v1/heal), via @kit.LocationKit.
export class LocationService {
  private static listener: GeofenceListener | null = null;
  private static lastEvent: string = '';
  private static activeFenceId: number = -1;

  // Real fix -> SenseRequest.location: reverse-geocoded place hint + active geofence event if any.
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
      geofence_event: LocationService.lastEvent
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

  // Registers a hardware GNSS geofence for the given coordinates and invokes onEvent with eventName.
  static async startGeofence(
    lat: number,
    lon: number,
    radiusM: number,
    eventName: string,
    onEvent: GeofenceListener
  ): Promise<boolean> {
    const cleanEvent: string = eventName.trim();
    if (!Number.isFinite(lat) || !Number.isFinite(lon) || !Number.isFinite(radiusM) || radiusM <= 0 ||
      cleanEvent.length === 0) {
      p2Warn(TAG, 'startGeofence skipped: invalid coordinates, radius, or eventName');
      return false;
    }
    LocationService.listener = onEvent;
    try {
      const granted: boolean = PermissionService.hasLocationPermissions() ||
        await PermissionService.ensurePermissions(LOCATION_PERMISSIONS);
      if (!granted || !geoLocationManager.isLocationEnabled()) {
        p2Warn(TAG, 'startGeofence skipped: location permission or switch unavailable');
        return false;
      }

      if (LocationService.activeFenceId >= 0) {
        await LocationService.removeActiveFence();
      }

      const fence: geoLocationManager.Geofence = {
        latitude: lat,
        longitude: lon,
        radius: radiusM,
        expiration: GEOFENCE_EXPIRATION_MS
      };
      const transitions: geoLocationManager.GeofenceTransitionEvent[] = [
        geoLocationManager.GeofenceTransitionEvent.GEOFENCE_TRANSITION_EVENT_ENTER
      ];
      const fenceRequest: geoLocationManager.GnssGeofenceRequest = {
        geofence: fence,
        monitorTransitionEvents: transitions,
        geofenceTransitionCallback: (err: BusinessError, transition: geoLocationManager.GeofenceTransition) => {
          if (err) {
            p2Warn(TAG, `geofence callback error: code=${err.code} msg=${err.message}`);
            return;
          }
          if (transition.transitionEvent ===
            geoLocationManager.GeofenceTransitionEvent.GEOFENCE_TRANSITION_EVENT_ENTER) {
            p2Info(TAG, `REAL geofence ENTER triggered (fenceId=${transition.geofenceId})`);
            LocationService.lastEvent = cleanEvent;
            const currentListener: GeofenceListener | null = LocationService.listener;
            if (currentListener !== null) {
              currentListener(cleanEvent);
            }
          }
        }
      };

      const fenceId: number = await geoLocationManager.addGnssGeofence(fenceRequest);
      LocationService.activeFenceId = fenceId;
      p2Info(TAG, `REAL geofence active (fenceId=${fenceId}, radius=${radiusM}m)`);
      return true;
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Warn(TAG, `addGnssGeofence unsupported/failed (code=${bizErr.code})`);
      return false;
    }
  }

  private static async removeActiveFence(): Promise<void> {
    if (LocationService.activeFenceId < 0) {
      return;
    }
    const idToRemove: number = LocationService.activeFenceId;
    LocationService.activeFenceId = -1;
    try {
      await geoLocationManager.removeGnssGeofence(idToRemove);
      p2Info(TAG, `removed GNSS geofence id=${idToRemove}`);
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Warn(TAG, `removeGnssGeofence failed: code=${bizErr.code} msg=${bizErr.message}`);
    }
  }

  static stopGeofence(): void {
    LocationService.listener = null;
    LocationService.removeActiveFence();
  }

  static lastGeofenceEvent(): string {
    return LocationService.lastEvent;
  }
}
