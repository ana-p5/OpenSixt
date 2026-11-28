import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { geoLocationManager } from '@kit.LocationKit';
import { DeviceLocationInput } from '../common/Types';
import { ContextResult } from './ContextResult';
import { DEMO_GEOFENCE_EVENT, demoLocation } from './DemoFixtures';
import { p2Error, p2Info, p2Warn } from './P2Log';
import { LOCATION_PERMISSIONS, PermissionService } from './PermissionService';

const TAG: string = 'Location';

export const MUC_AIRPORT_LAT: number = 48.3537;
export const MUC_AIRPORT_LON: number = 11.7750;
export const MUC_AIRPORT_RADIUS_M: number = 1500;
const GEOFENCE_EXPIRATION_MS: number = 24 * 60 * 60 * 1000;
const LOCATING_TIMEOUT_MS: number = 10000;

export type GeofenceListener = (geofenceEvent: string) => void;
export type SimpleGeofenceEnterCallback = () => void;

function haversineMeters(lat1: number, lon1: number, lat2: number, lon2: number): number {
  const earthRadiusM: number = 6371000;
  const toRad: number = Math.PI / 180;
  const dLat: number = (lat2 - lat1) * toRad;
  const dLon: number = (lon2 - lon1) * toRad;
  const a: number = Math.sin(dLat / 2) * Math.sin(dLat / 2) +
    Math.cos(lat1 * toRad) * Math.cos(lat2 * toRad) *
    Math.sin(dLon / 2) * Math.sin(dLon / 2);
  const c: number = 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a));
  return earthRadiusM * c;
}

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
// MUC Airport GNSS geofence (-> POST /v1/heal), via @kit.LocationKit.
export class LocationService {
  private static listener: GeofenceListener | null = null;
  private static lastEvent: string = '';
  private static activeFenceId: number = -1;

  // Real fix -> SenseRequest.location: reverse-geocoded place hint + MUC Airport geofence check.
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

    const distToMucM: number = haversineMeters(loc.latitude, loc.longitude, MUC_AIRPORT_LAT, MUC_AIRPORT_LON);
    let geofenceEvent: string = LocationService.lastEvent;
    if (distToMucM <= MUC_AIRPORT_RADIUS_M) {
      geofenceEvent = DEMO_GEOFENCE_EVENT;
      LocationService.lastEvent = DEMO_GEOFENCE_EVENT;
      if (placeHint.length === 0) {
        placeHint = 'Munich Airport';
      }
    }

    const result: DeviceLocationInput = {
      latitude: loc.latitude,
      longitude: loc.longitude,
      place_hint: placeHint,
      geofence_event: geofenceEvent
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

  // Handoff contract method: 1-line call returning real GPS + reverse geocoding
  // (gracefully falls back to simulated Munich Airport location if unavailable).
  static async getCurrentLocation(ctx?: common.Context): Promise<DeviceLocationInput | null> {
    const res: ContextResult<DeviceLocationInput | null> = await LocationService.getCurrent(ctx);
    return res.value;
  }

  // Returns real device location with reverse geocoding, or clearly labeled fallback.
  static async getCurrent(_ctx?: common.Context): Promise<ContextResult<DeviceLocationInput | null>> {
    try {
      const uiCtx: common.UIAbilityContext | undefined = PermissionService.getContext() ?? undefined;
      const granted: boolean = PermissionService.hasLocationPermissions() ||
        await PermissionService.ensurePermissions(LOCATION_PERMISSIONS, uiCtx);
      if (!granted) {
        p2Warn(TAG, 'location permission denied; returning simulated demo location');
        const fallback: DeviceLocationInput = demoLocation();
        fallback.geofence_event = LocationService.lastEvent;
        return new ContextResult<DeviceLocationInput | null>(fallback, true, 'fallback: location permission denied');
      }

      if (!geoLocationManager.isLocationEnabled()) {
        p2Warn(TAG, 'system location switch is off; returning simulated demo location');
        const fallback: DeviceLocationInput = demoLocation();
        fallback.geofence_event = LocationService.lastEvent;
        return new ContextResult<DeviceLocationInput | null>(fallback, true, 'fallback: location disabled');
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
      const fallback: DeviceLocationInput = demoLocation();
      fallback.geofence_event = LocationService.lastEvent;
      return new ContextResult<DeviceLocationInput | null>(
        fallback,
        true,
        `fallback: GPS error (${bizErr.code ?? -1})`
      );
    }
  }

  // Handoff contract method: registers MUC Airport geofence (48.3537, 11.7750, radius 1500m).
  static async registerAirportGeofence(onEnter: SimpleGeofenceEnterCallback): Promise<boolean> {
    return LocationService.startGeofence((_event: string) => {
      onEnter();
    });
  }

  // Registers GNSS geofence at Munich Airport; invokes onEvent with "ENTER_MUC_AIRPORT".
  // Returns true if a real hardware GNSS geofence is active; false if only simulated trigger is available.
  static async startGeofence(onEvent: GeofenceListener): Promise<boolean> {
    LocationService.listener = onEvent;
    try {
      const granted: boolean = PermissionService.hasLocationPermissions() ||
        await PermissionService.ensurePermissions(LOCATION_PERMISSIONS);
      if (!granted || !geoLocationManager.isLocationEnabled()) {
        p2Warn(TAG, 'startGeofence: location unavailable; listener ready for simulateGeofenceEnter()');
        return false;
      }

      if (LocationService.activeFenceId >= 0) {
        await LocationService.removeActiveFence();
      }

      const fence: geoLocationManager.Geofence = {
        latitude: MUC_AIRPORT_LAT,
        longitude: MUC_AIRPORT_LON,
        radius: MUC_AIRPORT_RADIUS_M,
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
            LocationService.lastEvent = DEMO_GEOFENCE_EVENT;
            const currentListener: GeofenceListener | null = LocationService.listener;
            if (currentListener !== null) {
              currentListener(DEMO_GEOFENCE_EVENT);
            }
          }
        }
      };

      const fenceId: number = await geoLocationManager.addGnssGeofence(fenceRequest);
      LocationService.activeFenceId = fenceId;
      p2Info(TAG, `REAL MUC Airport geofence active (fenceId=${fenceId}, radius=${MUC_AIRPORT_RADIUS_M}m)`);
      return true;
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Warn(TAG, `addGnssGeofence unsupported/failed (code=${bizErr.code}): use simulateGeofenceEnter()`);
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

  // Handoff contract method: fires the airport geofence arrival handler for stage demos.
  static simulateGeofenceEnter(): void {
    LocationService.simulateArrival();
  }

  // SIMULATED: fires the same handler a real MUC airport geofence entry would.
  static simulateArrival(): void {
    p2Warn(TAG, `SIMULATED geofence event ${DEMO_GEOFENCE_EVENT}`);
    LocationService.lastEvent = DEMO_GEOFENCE_EVENT;
    const listener: GeofenceListener | null = LocationService.listener;
    if (listener !== null) {
      listener(DEMO_GEOFENCE_EVENT);
    }
  }

  static lastGeofenceEvent(): string {
    return LocationService.lastEvent;
  }
}
