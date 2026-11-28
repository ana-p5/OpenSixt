import { DeviceLocationInput } from '../common/Types';
import { ContextResult } from './ContextResult';
import { DEMO_GEOFENCE_EVENT, demoLocation } from './DemoFixtures';
import { p2Info, p2Warn } from './P2Log';

const TAG: string = 'Location';

export type GeofenceListener = (geofenceEvent: string) => void;

// F4 (current position -> SenseRequest.location) and
// F5 (geofence arrival -> POST /v1/heal), via @kit.LocationKit.
export class LocationService {
  private static listener: GeofenceListener | null = null;
  private static lastEvent: string = '';

  // STUB (F0): returns the simulated Munich Airport position.
  static async getCurrent(): Promise<ContextResult<DeviceLocationInput | null>> {
    p2Info(TAG, 'getCurrent (stub)');
    const location: DeviceLocationInput = demoLocation();
    location.geofence_event = LocationService.lastEvent;
    return new ContextResult<DeviceLocationInput | null>(location, true, 'stub: demo location');
  }

  // Registers the geofence; onEvent gets e.g. "ENTER_MUC_AIRPORT".
  // Returns true if a real geofence is active.
  // STUB (F0): only stores the listener (use simulateArrival()).
  static async startGeofence(onEvent: GeofenceListener): Promise<boolean> {
    p2Info(TAG, 'startGeofence (stub)');
    LocationService.listener = onEvent;
    return false;
  }

  static stopGeofence(): void {
    LocationService.listener = null;
  }

  // SIMULATED: fires the same handler a real geofence entry would.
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
