// P2-DEV-ONLY: Person 2's test page for the services in ets/services/.
// Lives on the person2-services branch only. Before merging to main, remove:
//   - this file
//   - "pages/DevServicesPage" in resources/base/profile/main_pages.json
//   - the P2-DEV-ONLY start-page line in entryability/EntryAbility.ets
import { common } from '@kit.AbilityKit';
import { DeviceLocationInput, CalendarEventInput, PhotoInput } from '../common/Types';
import { CalendarService } from '../services/CalendarService';
import { ContextResult } from '../services/ContextResult';
import { KnockShareService } from '../services/KnockShareService';
import { LocationService } from '../services/LocationService';
import { PermissionReport, PermissionService } from '../services/PermissionService';
import { PhotoOcrService } from '../services/PhotoOcrService';
import { SenseBuild, SenseOptions, SenseService } from '../services/SenseService';
import { ShareReceiverService } from '../services/ShareReceiverService';

const DEBUG_SESSION_ID: string = 'debug-session';
const MAX_LOG_CHARS: number = 6000;

function origin(simulated: boolean): string {
  return simulated ? 'SIMULATED' : 'REAL';
}

@Entry
@Component
struct DevServicesPage {
  @State log: string = 'Person 2 debug page. Tap a button; newest result is on top.';

  private ctx(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private append(line: string): void {
    const next: string = line + '\n\n' + this.log;
    this.log = next.length > MAX_LOG_CHARS ? next.substring(0, MAX_LOG_CHARS) : next;
  }

  @Builder
  actionButton(label: string, run: () => Promise<string>) {
    Button(label)
      .fontSize(13)
      .margin(4)
      .onClick(() => {
        run()
          .then((result: string) => this.append(`[${label}] ${result}`))
          .catch((err: Error) => this.append(`[${label}] ERROR ${err.message}`));
      })
  }

  build() {
    Column() {
      Text('P2 services (debug only)')
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .margin({ bottom: 8 })

      Flex({ wrap: FlexWrap.Wrap }) {
        this.actionButton('Permissions', async (): Promise<string> => {
          const report: PermissionReport = await PermissionService.requestAll(this.ctx());
          return JSON.stringify(report);
        })
        this.actionButton('Seed calendar', async (): Promise<string> => {
          const count: number = await CalendarService.seedDemoEvents(this.ctx());
          return `SIMULATED demo events written: ${count}`;
        })
        this.actionButton('Read calendar', async (): Promise<string> => {
          const res: ContextResult<CalendarEventInput[]> = await CalendarService.readUpcoming(this.ctx(), 14);
          return `${origin(res.simulated)} (${res.note}) ${JSON.stringify(res.value)}`;
        })
        this.actionButton('Pick photos', async (): Promise<string> => {
          const res: ContextResult<PhotoInput[]> = await PhotoOcrService.pickPhotos(3);
          const ocr: string[] = res.value.map((p: PhotoInput): string => p.ocr_text);
          return `${origin(res.simulated)} (${res.note}) ${res.value.length} photos, OCR: ${JSON.stringify(ocr)}`;
        })
        this.actionButton('Location', async (): Promise<string> => {
          const res: ContextResult<DeviceLocationInput | null> = await LocationService.getCurrent();
          return `${origin(res.simulated)} (${res.note}) ${JSON.stringify(res.value)}`;
        })
        this.actionButton('Start geofence', async (): Promise<string> => {
          const real: boolean = await LocationService.startGeofence((event: string) => {
            this.append(`[Geofence] ${event} -> heal body ` +
            JSON.stringify(SenseService.buildGeofenceHeal(DEBUG_SESSION_ID, event)));
          });
          return real ? 'REAL geofence active' : 'no real geofence (use Simulate arrival)';
        })
        this.actionButton('Simulate arrival', async (): Promise<string> => {
          LocationService.simulateArrival();
          return 'SIMULATED arrival fired';
        })
        this.actionButton('Demo share', async (): Promise<string> => {
          ShareReceiverService.injectDemoShare();
          return `SIMULATED pending shares: ${JSON.stringify(ShareReceiverService.pending())}`;
        })
        this.actionButton('Register knock', async (): Promise<string> => {
          const real: boolean = KnockShareService.register(() => {
            this.append('[Knock] -> copilot body ' +
            JSON.stringify(SenseService.buildCoDriverRequest(DEBUG_SESSION_ID)));
          });
          return real ? 'REAL knock listener active' : 'no real knock listener (use Simulate knock)';
        })
        this.actionButton('Simulate knock', async (): Promise<string> => {
          KnockShareService.simulateKnock();
          return 'SIMULATED knock fired';
        })
        this.actionButton('Build SenseRequest', async (): Promise<string> => {
          const opts: SenseOptions = new SenseOptions();
          opts.fastMock = true;
          const build: SenseBuild = await SenseService.buildSenseRequest(this.ctx(), opts);
          return `simulated=[${build.simulatedSources.join(',')}] ${JSON.stringify(build.request)}`;
        })
        this.actionButton('Clear log', async (): Promise<string> => {
          this.log = '';
          return 'log cleared';
        })
      }

      Scroll() {
        Text(this.log)
          .fontSize(12)
          .width('100%')
      }
      .layoutWeight(1)
      .width('100%')
      .align(Alignment.TopStart)
      .margin({ top: 8 })
    }
    .padding(16)
    .width('100%')
    .height('100%')
  }
}
