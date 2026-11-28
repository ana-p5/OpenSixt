import { common } from '@kit.AbilityKit';
import { TripState } from '../common/Types';
import { WidgetController } from './WidgetController';

// Public entry point for the app (Person 4's AppState): call on every TripState change.
export class WidgetUpdater {
  // Remembers trip.session_id for future GET /v1/trip refreshes and redraws all SIXT widgets.
  static pushTripToWidget(ctx: common.Context, trip: TripState): Promise<void> {
    return WidgetController.pushTrip(ctx, trip);
  }

  // Re-fetch GET /v1/trip/{session_id} and redraw all SIXT widgets.
  static refreshWidgets(ctx: common.Context): Promise<void> {
    return WidgetController.refreshAll(ctx);
  }
}
