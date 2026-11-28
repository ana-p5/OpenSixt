// P2-DEV-ONLY: Person 2's test page for the services in ets/services/.
// Lives on the person2-services branch only. Before merging to main, remove:
//   - this file
//   - "pages/DevServicesPage" in resources/base/profile/main_pages.json
//   - the P2-DEV-ONLY start-page line in entryability/EntryAbility.ets
import { common } from '@kit.AbilityKit';
import {
  CalendarEventInput,
  CopilotRequest,
  DeviceLocationInput,
  HealRequest,
  KnockSharePayload,
  PhotoInput
} from '../common/Types';
import { AgentMemoryService } from '../services/AgentMemoryService';
import { CalendarService } from '../services/CalendarService';
import { ContextResult } from '../services/ContextResult';
import { DEMO_GEOFENCE_EVENT } from '../services/DemoFixtures';
import { HealAlertReport, HealAlertService } from '../services/HealAlertService';
import { LocationService } from '../services/LocationService';
import { MediaVisionService } from '../services/MediaVisionService';
import { PermissionReport, PermissionService } from '../services/PermissionService';
import { FirewallResult, PrivacyFirewall, PrivacyFirewallOptions } from '../services/PrivacyFirewall';
import { ShareService } from '../services/ShareService';
import { TripWatchConfig, TripWatchService, WatchCheckReport } from '../services/TripWatchService';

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
          return `Device calendar events written: ${count}`;
        })
        this.actionButton('Read calendar', async (): Promise<string> => {
          const res: ContextResult<CalendarEventInput[]> = await CalendarService.readUpcoming(this.ctx(), 14);
          return `${origin(res.simulated)} (${res.note}) ${JSON.stringify(res.value)}`;
        })
        this.actionButton('Write rental', async (): Promise<string> => {
          const ev: CalendarEventInput = {
            title: 'SIXT Pickup · BMW X3 M50 (Debug)',
            location: 'Munich Airport T2 · Deck P20',
            start_iso: '2026-12-04T19:00:00+01:00',
            end_iso: '2026-12-07T18:00:00+01:00'
          };
          const ok: boolean = await CalendarService.writeRentalEvent(ev, this.ctx());
          return ok ? 'REAL calendar_writeback written' : 'writeRentalEvent failed (check WRITE_CALENDAR)';
        })
        this.actionButton('Pick & OCR photo', async (): Promise<string> => {
          const photo: PhotoInput | null = await MediaVisionService.pickAndScanPhoto();
          if (photo === null) {
            return 'No photo selected or picker unavailable';
          }
          return `REAL ${photo.filename} b64=${Math.round(photo.image_b64.length / 1024)}KB OCR="${photo.ocr_text}"`;
        })
        this.actionButton('Demo OCR', async (): Promise<string> => {
          MediaVisionService.injectDemoOcr();
          return `SIMULATED OCR: ${JSON.stringify(MediaVisionService.ocrTexts())}`;
        })
        this.actionButton('Location', async (): Promise<string> => {
          const res: ContextResult<DeviceLocationInput | null> = await LocationService.getCurrent(this.ctx());
          return `${origin(res.simulated)} (${res.note}) ${JSON.stringify(res.value)}`;
        })
        this.actionButton('Airport geofence', async (): Promise<string> => {
          const real: boolean = await LocationService.registerAirportGeofence(() => {
            this.append('[Geofence] ENTER -> heal body ' +
              JSON.stringify(PrivacyFirewall.buildGeofenceHeal(DEBUG_SESSION_ID, DEMO_GEOFENCE_EVENT)));
          });
          return real ? 'REAL MUC geofence active' : 'no real geofence (use Simulate geofence)';
        })
        this.actionButton('Simulate geofence', async (): Promise<string> => {
          LocationService.simulateGeofenceEnter();
          return 'SIMULATED MUC geofence enter fired';
        })
        this.actionButton('Demo share', async (): Promise<string> => {
          ShareService.injectDemoShare();
          return `SIMULATED pending shares: ${JSON.stringify(ShareService.pending())}`;
        })
        this.actionButton('Demo memory', async (): Promise<string> => {
          AgentMemoryService.injectDemoMemories();
          return `SIMULATED agent memories: ${JSON.stringify(AgentMemoryService.memories())}`;
        })
        this.actionButton('Register knock', async (): Promise<string> => {
          const real: boolean = ShareService.registerKnockShare(
            (req: CopilotRequest) => {
              this.append('[Knock] -> copilot body ' + JSON.stringify(req));
            },
            (): KnockSharePayload => {
              return {
                session_id: DEBUG_SESSION_ID,
                action: 'ADD_CO_DRIVER',
                trip_title: 'St. Anton Ski Crew',
                car_title: 'BMW X3 M50',
                split_estimate: '181 EUR / person'
              };
            }
          );
          return real ? 'REAL knockShare listener active' : 'no real knock listener (use Simulate knock)';
        })
        this.actionButton('Simulate knock', async (): Promise<string> => {
          const req: CopilotRequest = ShareService.simulateKnockShare(DEBUG_SESSION_ID);
          return `SIMULATED knock fired -> ${JSON.stringify(req)}`;
        })
        this.actionButton('Build SenseRequest', async (): Promise<string> => {
          const opts: PrivacyFirewallOptions = new PrivacyFirewallOptions();
          opts.fastMock = true;
          const result: FirewallResult = await PrivacyFirewall.buildSenseWithReport(opts, this.ctx());
          return `simulated=[${result.simulatedSources.join(',')}] privacy=${JSON.stringify(result.privacy)} ` +
            `req=${JSON.stringify(result.request)}`;
        })
        this.actionButton('Start Watchdog', async (): Promise<string> => {
          const cfg: TripWatchConfig = new TripWatchConfig();
          cfg.sessionId = DEBUG_SESSION_ID;
          cfg.flightCode = 'LH123';
          cfg.pollIntervalMs = 30000;
          const scheduled: boolean = await TripWatchService.startWatching(
            cfg,
            (req: HealRequest, report: WatchCheckReport) => {
              this.append(`[Watchdog HEAL] req=${JSON.stringify(req)} note=${report.note}`);
              const healedCal: CalendarEventInput = {
                title: 'SIXT Pickup · BMW X3 M50 (Self-Healed)',
                location: 'Munich Airport T2 · Deck P20',
                start_iso: '2026-12-04T21:00:00+01:00',
                end_iso: '2026-12-07T18:00:00+01:00'
              };
              HealAlertService.dispatchHealAlert(
                `SIXT Self-Healed · ${req.trigger}`,
                req.detail,
                `Heads up. ${req.detail}. Your BMW X3 M50 pickup has been shifted to 21:00 and your calendar is updated.`,
                healedCal,
                this.ctx(),
                false
              ).then((alertReport: HealAlertReport) => {
                this.append(`[HealAlert] ${JSON.stringify(alertReport)}`);
              }).catch((err: Error) => {
                this.append(`[HealAlert ERROR] ${err.message}`);
              });
            },
            this.ctx()
          );
          return `Watchdog active (WorkScheduler=${scheduled}, fgPoll=30s)`;
        })
        this.actionButton('Check Now (Live)', async (): Promise<string> => {
          const report: WatchCheckReport = await TripWatchService.checkNow(this.ctx());
          return JSON.stringify(report);
        })
        this.actionButton('Stop Watchdog', async (): Promise<string> => {
          TripWatchService.stopWatching(true, this.ctx());
          return 'Watchdog + WorkScheduler stopped';
        })
        this.actionButton('Sim Delay + Heal', async (): Promise<string> => {
          const req: HealRequest = TripWatchService.simulateFlightDelay(DEBUG_SESSION_ID, 'LH123', 120);
          const healedCal: CalendarEventInput = {
            title: 'SIXT Pickup · BMW X3 M50 (Healed +2h)',
            location: 'Munich Airport T2 · Deck P20',
            start_iso: '2026-12-04T21:00:00+01:00',
            end_iso: '2026-12-07T18:00:00+01:00'
          };
          const alertReport: HealAlertReport = await HealAlertService.dispatchHealAlert(
            'LH123 Delayed +2h · Auto-Rebooked',
            'Pickup shifted to 21:00 · BMW X3 M50 + Ski Rack preserved',
            'Your Lufthansa flight L H 1 2 3 is delayed two hours. I shifted your BMW X3 M50 pickup to nine P M and updated your HarmonyOS calendar.',
            healedCal,
            this.ctx(),
            false
          );
          return `SIMULATED heal=${JSON.stringify(req)} alert=${JSON.stringify(alertReport)}`;
        })
        this.actionButton('Sim Snow + Heal', async (): Promise<string> => {
          const req: HealRequest = TripWatchService.simulateWeatherAlert(DEBUG_SESSION_ID);
          const alertReport: HealAlertReport = await HealAlertService.dispatchHealAlert(
            'Snowfall Alert · St. Anton (-7.5°C)',
            'Winter tires + AWD verified on your SIXT booking',
            'Snowfall just hit St. Anton at minus seven degrees. I verified all wheel drive and winter tires on your BMW X3 M50.',
            null,
            this.ctx(),
            false
          );
          return `SIMULATED heal=${JSON.stringify(req)} alert=${JSON.stringify(alertReport)}`;
        })
        this.actionButton('Update Cal (Heal)', async (): Promise<string> => {
          const updatedEv: CalendarEventInput = {
            title: 'SIXT Pickup · BMW X3 M50 (Rebooked 21:00)',
            location: 'Munich Airport T2 · Deck P20 · Bay 14',
            start_iso: '2026-12-04T21:00:00+01:00',
            end_iso: '2026-12-07T18:00:00+01:00'
          };
          const ok: boolean = await CalendarService.syncHealedRental(updatedEv, this.ctx());
          return ok
            ? `REAL calendar synced (trackedEventId=${CalendarService.trackedRentalEventId()})`
            : 'syncHealedRental failed (check WRITE_CALENDAR)';
        })
        this.actionButton('Call SIXT', async (): Promise<string> => {
          const supported: boolean = HealAlertService.isVoiceCallSupported();
          const launched: boolean = await HealAlertService.callSixtStation();
          return `voiceSupported=${supported} dialerLaunched=${launched}`;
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
