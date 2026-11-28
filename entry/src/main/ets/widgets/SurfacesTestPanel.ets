import { common } from '@kit.AbilityKit';
import { BackendConfig } from '../common/BackendConfig';
import { TripApi } from '../common/TripApi';
import { TripState } from '../common/Types';
import { LiveViewService } from './LiveViewService';
import { TripSessionStore } from './WidgetController';
import { WidgetUpdater } from './WidgetUpdater';

const SIXT_ORANGE: string = '#FF5F00';

// Person 3 test panel for the OS surfaces (widgets + Live View).
// Temporary: lets us exercise the surfaces until Person 4's real screens exist.
@Component
export struct SurfacesTestPanel {
  @State status: string = 'Ready';
  @State busy: boolean = false;
  @State trip: TripState | undefined = undefined;
  private ctx: common.UIAbilityContext | undefined = undefined;

  aboutToAppear(): void {
    this.ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private config(): BackendConfig {
    return BackendConfig.load(this.ctx as common.Context);
  }

  private async run(label: string, task: () => Promise<string>): Promise<void> {
    if (this.busy || !this.ctx) {
      return;
    }
    this.busy = true;
    this.status = `${label}…`;
    try {
      this.status = await task();
    } catch (e) {
      this.status = `${label} failed: ${(e as Error).message ?? JSON.stringify(e)}`;
    }
    this.busy = false;
  }

  private async apply(trip: TripState): Promise<string> {
    this.trip = trip;
    const ctx = this.ctx as common.Context;
    await WidgetUpdater.pushTripToWidget(ctx, trip);
    const lv = await LiveViewService.startOrUpdateLiveView(ctx, trip.live_view);
    return `${trip.widget_card.badge}: ${trip.widget_card.car_title} · ${trip.widget_card.total_price}\n` +
      `Widgets updated. ${lv.message}`;
  }

  private stageTrip(): void {
    this.run('Staging demo trip', async () => {
      const cfg = this.config();
      if (cfg.useMock || cfg.baseUrl.length === 0) {
        await WidgetUpdater.refreshWidgets(this.ctx as common.Context);
        return 'Mock mode (backend.json use_mock: true): widgets show MOCK DATA.';
      }
      const trip = await new TripApi(cfg.baseUrl).senseDemo('deveco-emu', 'alpine_ski', true);
      return this.apply(trip);
    });
  }

  private reload(): void {
    this.run('GET /v1/trip', async () => {
      const cfg = this.config();
      const id = TripSessionStore.getSessionId(this.ctx as common.Context, cfg);
      if (cfg.useMock || id.length === 0) {
        await WidgetUpdater.refreshWidgets(this.ctx as common.Context);
        return 'Widgets refreshed (no live session).';
      }
      return this.apply(await new TripApi(cfg.baseUrl).getTrip(id));
    });
  }

  private flightDelay(): void {
    this.run('POST /v1/heal', async () => {
      const cfg = this.config();
      const id = TripSessionStore.getSessionId(this.ctx as common.Context, cfg);
      if (cfg.useMock || id.length === 0) {
        return 'Stage a live trip first.';
      }
      return this.apply(await new TripApi(cfg.baseUrl).heal(id, 'flight_delay', 'LH123 delayed +120m'));
    });
  }

  private confirm(): void {
    this.run('POST /v1/confirm', async () => {
      const cfg = this.config();
      const id = TripSessionStore.getSessionId(this.ctx as common.Context, cfg);
      if (cfg.useMock || id.length === 0) {
        return 'Stage a live trip first.';
      }
      return this.apply(await new TripApi(cfg.baseUrl).confirm(id));
    });
  }

  private stopLive(): void {
    this.run('Stopping Live View', async () => {
      await LiveViewService.stopLiveView();
      return 'Live View stopped.';
    });
  }

  @Builder
  action(label: string, primary: boolean, onTap: () => void) {
    Button(label, { type: ButtonType.Capsule })
      .width('100%')
      .height(44)
      .fontSize(15)
      .fontColor(Color.White)
      .backgroundColor(primary ? SIXT_ORANGE : '#2A2C33')
      .enabled(!this.busy)
      .onClick(onTap)
  }

  build() {
    Column({ space: 12 }) {
      Text('SIXT')
        .fontSize(34)
        .fontWeight(FontWeight.Bolder)
        .fontColor(SIXT_ORANGE)
      Text('Surfaces test panel (widgets + Live View)')
        .fontSize(14)
        .fontColor('#99FFFFFF')

      this.action('1. Stage demo trip (POST /v1/sense)', true, () => this.stageTrip())
      this.action('2. Reload trip (GET /v1/trip)', false, () => this.reload())
      this.action('3. Confirm (POST /v1/confirm)', false, () => this.confirm())
      this.action('4. Simulate flight delay (POST /v1/heal)', false, () => this.flightDelay())
      this.action('5. Stop Live View', false, () => this.stopLive())

      Text(this.status)
        .fontSize(13)
        .fontColor(Color.White)
        .width('100%')
        .padding(12)
        .borderRadius(12)
        .backgroundColor('#16181D')

      Text('Add widgets: long-press the SIXT icon on the home screen > Service widgets.')
        .fontSize(12)
        .fontColor('#8A8F98')
    }
    .width('100%')
    .height('100%')
    .padding({ left: 20, right: 20, top: 48 })
    .backgroundColor('#08090C')
  }
}
