import { common } from '@kit.AbilityKit';
import { BackendConfig } from '../common/BackendConfig';
import { TripApi } from '../common/TripApi';
import { TripState } from '../common/Types';
import { LiveViewService } from './LiveViewService';
import { TripSessionStore, WidgetController } from './WidgetController';
import { WidgetUpdater } from './WidgetUpdater';

const SIXT_ORANGE: string = '#FF5F00';

// Person 3 test panel for the OS surfaces (widgets + Live View) against the team backend.
// Temporary: lets us exercise the full backend flow until Person 4's real screens exist.
@Component
export struct SurfacesTestPanel {
  @State status: string = 'Ready';
  @State busy: boolean = false;
  @State baseUrl: string = '';
  @State fastMock: boolean = true;
  @State sessionId: string = '';
  @State cancelArmed: boolean = false;
  private ctx: common.UIAbilityContext | undefined = undefined;

  aboutToAppear(): void {
    this.ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const cfg = this.config();
    this.baseUrl = cfg.baseUrl;
    this.fastMock = cfg.fastMock;
    this.sessionId = TripSessionStore.getSessionId(this.context(), cfg);
  }

  private context(): common.Context {
    return this.ctx as common.Context;
  }

  private config(): BackendConfig {
    return BackendConfig.load(this.context());
  }

  private api(): TripApi | undefined {
    const cfg = this.config();
    return cfg.useMock ? undefined : new TripApi(cfg.baseUrl);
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
    this.sessionId = trip.session_id;
    await WidgetUpdater.pushTripToWidget(this.context(), trip);

    const res = trip.reservation_id.length > 0 ? `\nReservation ${trip.reservation_id}` : '';
    return `${trip.widget_card.badge} (${trip.mode}): ${trip.widget_card.car_title} · ${trip.widget_card.total_price}` +
      `${res}\n${trip.spoken_reply}\nWidgets updated. Live View ${LiveViewService.isActive(this.context()) ? 'on' : 'off'}.`;
  }

  private needSession(): string {
    return this.sessionId.length > 0 ? '' : 'Stage a trip first (button 1).';
  }

  private saveUrl(): void {
    BackendConfig.setBaseUrl(this.context(), this.baseUrl);
    this.run('GET /v1/health', async () => {
      const cfg = this.config();
      if (cfg.useMock) {
        return 'No backend URL: widgets use local MOCK data.';
      }
      const h = await new TripApi(cfg.baseUrl).health();
      return `Backend saved. health ok=${h.ok} v${h.version} mcp_live=${h.mcp_live} llm_live=${h.llm_live}`;
    });
  }

  private toggleFastMock(on: boolean): void {
    this.fastMock = on;
    BackendConfig.setFastMock(this.context(), on);
    this.status = on ? 'fast_mock ON: instant mock trips from the backend.'
      : 'fast_mock OFF: next trip uses live SIXT Stage (slower). Cancel test bookings after confirming.';
  }

  private stageTrip(): void {
    this.cancelArmed = false;
    this.run('POST /v1/sense', async () => {
      const api = this.api();
      if (!api) {
        await WidgetUpdater.refreshWidgets(this.context());
        return 'No backend URL: widgets show MOCK DATA.';
      }
      return this.apply(await api.senseDemo('opensixt-emu', 'alpine_ski', this.fastMock));
    });
  }

  private reload(): void {
    this.run('GET /v1/trip', async () => {
      const api = this.api();
      if (!api || this.needSession().length > 0) {
        await WidgetUpdater.refreshWidgets(this.context());
        return 'Widgets refreshed (no live session).';
      }
      return this.apply(await api.getTrip(this.sessionId));
    });
  }

  private swap(): void {
    this.run('POST /v1/copilot (swap)', async () => {
      const api = this.api();
      if (!api || this.needSession().length > 0) {
        return this.needSession() || 'Set a backend URL first.';
      }
      const trip = await api.getTrip(this.sessionId);
      if (!trip.dream_upgrade) {
        return 'No dream upgrade offered for this trip.';
      }
      return this.apply(await api.swap(this.sessionId, trip.dream_upgrade.offer_id));
    });
  }

  private confirm(): void {
    this.run('POST /v1/confirm', async () => {
      const api = this.api();
      if (!api || this.needSession().length > 0) {
        return this.needSession() || 'Set a backend URL first.';
      }
      return this.apply(await api.confirm(this.sessionId));
    });
  }

  private flightDelay(): void {
    this.run('POST /v1/heal', async () => {
      const api = this.api();
      if (!api || this.needSession().length > 0) {
        return this.needSession() || 'Set a backend URL first.';
      }
      return this.apply(await api.heal(this.sessionId, 'flight_delay', 'LH123 delayed +120m'));
    });
  }

  // Two taps: first previews the cancellation fee, second cancels the booking.
  private cancel(): void {
    const confirm = this.cancelArmed;
    this.run(confirm ? 'POST /v1/cancel (confirm)' : 'POST /v1/cancel (preview)', async () => {
      const api = this.api();
      if (!api || this.needSession().length > 0) {
        return this.needSession() || 'Set a backend URL first.';
      }
      const trip = await api.cancel(this.sessionId, confirm);
      if (!confirm) {
        this.cancelArmed = true;
        return `Cancellation fee: ${trip.cancel_fee}. Tap "Cancel booking" again to confirm.`;
      }
      this.cancelArmed = false;
      await LiveViewService.stopLiveView(this.context());
      await WidgetUpdater.pushTripToWidget(this.context(), trip);
      return `Cancelled (${trip.status}). Widgets updated, Live View stopped.`;
    });
  }

  // DEMO: car picked up now -> Live View switches to "on the road" with time left.
  private startRide(): void {
    this.run('Starting ride (demo)', async () => {
      await WidgetController.startRideDemo(this.context());
      return `Ride started (demo). Live View ${LiveViewService.isActive(this.context()) ? 'shows "on the road"' : 'is off'}.`;
    });
  }

  // DEMO: finish the ride now (no backend call; the contract has no "completed" status).
  private endRide(): void {
    this.cancelArmed = false;
    this.run('Ending ride (demo)', async () => {
      await LiveViewService.stopLiveView(this.context());
      await WidgetController.endRideDemo(this.context());
      return 'Ride ended (demo). One Tap shows "Ride is over"; tap it to get "Find my car" again.';
    });
  }

  // Demo reset: One Tap widget back to "Find my car" and Live View off, ready for the next run.
  private resetOneTap(): void {
    this.cancelArmed = false;
    this.run('Resetting One Tap', async () => {
      await LiveViewService.stopLiveView(this.context());
      await WidgetController.resetSearch(this.context());
      return 'One Tap widget reset to "Find my car". Live View stopped. Tap the widget to search again.';
    });
  }

  private stopLive(): void {
    this.run('Stopping Live View', async () => {
      await LiveViewService.stopLiveView(this.context());
      return 'Live View stopped.';
    });
  }

  @Builder
  action(label: string, primary: boolean, onTap: () => void) {
    Button(label, { type: ButtonType.Capsule })
      .width('100%')
      .height(40)
      .fontSize(14)
      .fontColor(Color.White)
      .backgroundColor(primary ? SIXT_ORANGE : '#2A2C33')
      .enabled(!this.busy)
      .onClick(onTap)
  }

  build() {
    Scroll() {
      Column({ space: 10 }) {
        Text('SIXT')
          .fontSize(30)
          .fontWeight(FontWeight.Bolder)
          .fontColor(SIXT_ORANGE)
        Text('Surfaces test panel · team backend v1')
          .fontSize(13)
          .fontColor('#99FFFFFF')

        Row({ space: 8 }) {
          TextInput({ text: this.baseUrl, placeholder: 'https://<tunnel>.trycloudflare.com' })
            .layoutWeight(1)
            .height(38)
            .fontSize(12)
            .fontColor(Color.White)
            .placeholderColor('#66FFFFFF')
            .backgroundColor('#16181D')
            .onChange((v: string) => {
              this.baseUrl = v;
            })
          Button('Save', { type: ButtonType.Capsule })
            .height(38)
            .fontSize(13)
            .backgroundColor('#2A2C33')
            .enabled(!this.busy)
            .onClick(() => this.saveUrl())
        }
        .width('100%')

        Row() {
          Text(this.fastMock ? 'fast_mock (instant mock trips)' : 'Live SIXT Stage (real bookings)')
            .fontSize(13)
            .fontColor(Color.White)
            .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.fastMock })
            .selectedColor(SIXT_ORANGE)
            .onChange((on: boolean) => this.toggleFastMock(on))
        }
        .width('100%')

        Text(this.sessionId.length > 0 ? `Session: ${this.sessionId}` : 'No session yet')
          .fontSize(11)
          .fontColor('#8A8F98')
          .width('100%')

        this.action('1. Stage trip (POST /v1/sense)', true, () => this.stageTrip())
        this.action('2. Reload (GET /v1/trip)', false, () => this.reload())
        this.action('3. Swap to dream upgrade (POST /v1/copilot)', false, () => this.swap())
        this.action('4. Confirm (POST /v1/confirm)', false, () => this.confirm())
        this.action('5. Flight delay (POST /v1/heal)', false, () => this.flightDelay())
        this.action(this.cancelArmed ? '6. Cancel booking (tap to confirm)' : '6. Cancel booking (POST /v1/cancel)',
          false, () => this.cancel())
        this.action('7. Stop Live View', false, () => this.stopLive())
        this.action('Start ride (simulated, after Confirm)', false, () => this.startRide())
        this.action('End ride (simulated)', false, () => this.endRide())
        this.action('Reset One Tap widget (for the next demo)', true, () => this.resetOneTap())

        Text(this.status)
          .fontSize(12)
          .fontColor(Color.White)
          .width('100%')
          .padding(12)
          .borderRadius(12)
          .backgroundColor('#16181D')
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 40, bottom: 40 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#08090C')
  }
}
