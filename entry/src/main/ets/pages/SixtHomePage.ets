// SIXT one-tap trip planner (mock UI). Visual identity per TEAM_HANDOFF.md:
// obsidian #08090C + SIXT orange #FF5F00. "SIXT" is used as text only.
import { common } from '@kit.AbilityKit';
import { BackendConfig } from '../common/BackendConfig';
import { PhotoInput, TripState } from '../common/Types';
import { ContextResult } from '../services/ContextResult';
import { DemoDataService } from '../services/DemoDataService';
import { LocalNeedsService, NEEDS_SOURCE_LLM } from '../services/LocalNeedsService';
import { MediaVisionService } from '../services/MediaVisionService';
import { p2Error, p2Info } from '../services/P2Log';
import { STEP_DONE, TripPlanner, TripPlanResult } from '../services/TripPlanner';
import { KEY_WIDGET_SCREEN, KEY_WIDGET_SEQ, SCREEN_PLAN } from '../widgets/WidgetLaunch';
import { WidgetUpdater } from '../widgets/WidgetUpdater';

const OBSIDIAN: string = '#08090C';
const CARD: string = '#14161B';
const HAIRLINE: string = '#262A31';
const ORANGE: string = '#FF5F00';
const MUTED: string = '#9AA0A6';
const STEP_LABELS: string[] = [
  'Reading calendar, location, shares and photo text',
  'On-device AI extracts your trip needs',
  'Asking SIXT for the best car'
];
const MAX_PHOTOS: number = 5;
const TAG: string = 'Home';
// Last widget launch (KEY_WIDGET_SEQ) this page acted on, kept in AppStorage so a recreated
// page does not plan again for the same tap.
const KEY_HANDLED_SEQ: string = 'sixtHomeHandledWidgetSeq';

@Entry
@Component
struct SixtHomePage {
  // Mirrors KEY_WIDGET_SEQ: bumped by WidgetLaunch on every widget launch, also when the app is already open.
  @StorageProp('widgetLaunchSeq') @Watch('onWidgetLaunch') widgetLaunchSeq: number = 0;
  @State running: boolean = false;
  @State step: number = -1;
  @State result: TripPlanResult | null = null;
  @State photosRead: number = 0;
  @State photoStatus: string = '';
  @State demoStatus: string = '';
  @State backendUrl: string = '';
  @State fastMock: boolean = true;
  @State showSettings: boolean = false;
  @State llmAvailable: boolean = false;

  aboutToAppear(): void {
    const config: BackendConfig = BackendConfig.load(this.ctx());
    this.backendUrl = config.baseUrl;
    this.fastMock = config.fastMock;
    this.llmAvailable = LocalNeedsService.llmSupported();
    this.photosRead = MediaVisionService.picked().length;
    // Cold start from the One Tap widget: WidgetLaunch already ran in EntryAbility.onCreate.
    this.onWidgetLaunch();
  }

  // One Tap widget "Find my car" opened the app: run the same plan as the button.
  onWidgetLaunch(): void {
    const seq: number = AppStorage.get<number>(KEY_WIDGET_SEQ) ?? 0;
    if (seq <= (AppStorage.get<number>(KEY_HANDLED_SEQ) ?? 0)) {
      return;
    }
    AppStorage.setOrCreate<number>(KEY_HANDLED_SEQ, seq);
    if (AppStorage.get<string>(KEY_WIDGET_SCREEN) !== SCREEN_PLAN) {
      return;
    }
    p2Info(TAG, `planning from widget launch #${seq}`);
    const router = this.getUIContext().getRouter();
    if (router.getState().name !== 'SixtHomePage') {
      // Developer tools or the widget panel is open on top: come back to the planner.
      router.back({ url: 'pages/SixtHomePage' });
    }
    this.plan();
  }

  private ctx(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private async plan(): Promise<void> {
    if (this.running) {
      return;
    }
    this.running = true;
    this.result = null;
    try {
      this.result = await TripPlanner.plan(this.ctx(), (step: number) => {
        this.step = step;
      });
    } catch (err) {
      const failed: TripPlanResult = new TripPlanResult();
      failed.error = `Something went wrong: ${(err as Error).message}`;
      this.result = failed;
    } finally {
      this.step = STEP_DONE;
      this.running = false;
    }
    if (this.result !== null && this.result.trip !== null) {
      await this.showOnWidgets(this.result.trip as TripState);
    }
  }

  // The suggested car becomes the trip on the SIXT widgets (One Tap shows "Success!" + Confirm).
  private async showOnWidgets(trip: TripState): Promise<void> {
    try {
      await WidgetUpdater.pushTripToWidget(this.ctx(), trip);
      p2Info(TAG, `widgets updated with session ${trip.session_id}`);
    } catch (err) {
      p2Error(TAG, `widget update failed: ${(err as Error).message}`);
    }
  }

  private async addPhotos(): Promise<void> {
    this.photoStatus = 'Reading text on this phone…';
    const res: ContextResult<PhotoInput[]> = await MediaVisionService.pickAndScanPhotos(MAX_PHOTOS);
    this.photosRead = MediaVisionService.picked().length;
    this.photoStatus = res.value.length > 0 ? `Read text from ${res.value.length} photo(s)` : 'No photo selected';
  }

  private async runDemo(label: string, action: () => Promise<string>): Promise<void> {
    this.demoStatus = `${label}…`;
    try {
      this.demoStatus = await action();
    } catch (err) {
      this.demoStatus = `${label} failed: ${(err as Error).message}`;
    }
  }

  build() {
    Scroll() {
      Column({ space: 16 }) {
        this.header()
        this.hero()
        this.photoRow()
        Button(this.running ? 'Working…' : 'Plan my trip')
          .width('100%')
          .height(56)
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(Color.White)
          .backgroundColor(ORANGE)
          .enabled(!this.running)
          .onClick(() => {
            this.plan();
          })
        if (this.step >= 0) {
          this.progress()
        }
        if (this.result !== null) {
          this.resultView(this.result as TripPlanResult)
        }
        this.demoSection()
        if (this.showSettings) {
          this.settingsSection()
        }
      }
      .padding({ left: 20, right: 20, top: 24, bottom: 40 })
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor(OBSIDIAN)
    .align(Alignment.Top)
  }

  @Builder
  header() {
    Row() {
      Text('SIXT')
        .fontSize(28)
        .fontWeight(FontWeight.Bolder)
        .fontColor(ORANGE)
      Text('Sixth Sense')
        .fontSize(16)
        .fontColor(Color.White)
        .margin({ left: 10 })
      Blank()
      Text(this.showSettings ? 'Close' : 'Settings')
        .fontSize(14)
        .fontColor(MUTED)
        .onClick(() => {
          this.showSettings = !this.showSettings;
        })
    }
    .width('100%')
  }

  @Builder
  hero() {
    Column({ space: 8 }) {
      Text('Where to next?')
        .fontSize(30)
        .fontWeight(FontWeight.Bold)
        .fontColor(Color.White)
      Text('One tap reads your calendar, the text in your photos and shared bookings on this phone. ' +
        'Only your trip needs leave the device, never photos.')
        .fontSize(14)
        .fontColor(MUTED)
      Text(this.llmAvailable ? 'On-device AI: available' : 'On-device AI not available here: rule-based fallback')
        .fontSize(12)
        .fontColor(this.llmAvailable ? ORANGE : MUTED)
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  @Builder
  photoRow() {
    Row({ space: 12 }) {
      Button('Add photos')
        .height(40)
        .fontColor(Color.White)
        .backgroundColor(CARD)
        .border({ width: 1, color: HAIRLINE })
        .enabled(!this.running)
        .onClick(() => {
          this.addPhotos();
        })
      Text(this.photoStatus.length > 0 ? this.photoStatus : `${this.photosRead} photo(s) read on this phone`)
        .fontSize(13)
        .fontColor(MUTED)
        .layoutWeight(1)
    }
    .width('100%')
  }

  @Builder
  progress() {
    Column({ space: 10 }) {
      ForEach(STEP_LABELS, (label: string, index: number) => {
        Row({ space: 10 }) {
          Text(this.step > index ? '✓' : (this.step === index ? '●' : '○'))
            .fontSize(16)
            .fontColor(this.step >= index ? ORANGE : MUTED)
            .width(20)
          Text(label)
            .fontSize(14)
            .fontColor(this.step >= index ? Color.White : MUTED)
        }
      }, (label: string) => label)
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(16)
    .backgroundColor(CARD)
    .borderRadius(12)
  }

  @Builder
  resultView(res: TripPlanResult) {
    Column({ space: 12 }) {
      this.needsCard(res)
      if (res.trip !== null) {
        this.carCard(res.trip as TripState)
      } else if (res.error.length > 0) {
        Text(res.error)
          .fontSize(14)
          .fontColor(Color.White)
          .width('100%')
          .padding(16)
          .border({ width: 1, color: ORANGE })
          .borderRadius(12)
      }
    }
    .width('100%')
  }

  @Builder
  needsCard(res: TripPlanResult) {
    Column({ space: 10 }) {
      Row() {
        Text('Your trip needs')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(Color.White)
        Blank()
        Text(res.needs.source === NEEDS_SOURCE_LLM ? 'On-device AI' : 'Rule-based')
          .fontSize(12)
          .fontColor(ORANGE)
      }
      .width('100%')
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(res.needs.toChips(), (chip: string) => {
          Text(chip)
            .fontSize(13)
            .fontColor(Color.White)
            .padding({ left: 10, right: 10, top: 6, bottom: 6 })
            .margin({ right: 8, bottom: 8 })
            .border({ width: 1, color: HAIRLINE })
            .borderRadius(16)
        }, (chip: string) => chip)
      }
      Text(this.privacyLine(res))
        .fontSize(12)
        .fontColor(MUTED)
      if (res.simulatedSources.length > 0) {
        Text(`Demo fallback used for: ${res.simulatedSources.join(', ')}`)
          .fontSize(12)
          .fontColor(ORANGE)
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(16)
    .backgroundColor(CARD)
    .borderRadius(12)
  }

  private privacyLine(res: TripPlanResult): string {
    const scanned: number = res.privacy !== null ? res.privacy.raw_items_scanned : 0;
    const lines: number = res.sentRequest !== null ? res.sentRequest.ocr_texts.length : 0;
    return `Read ${scanned} item(s) and ${res.photosRead} photo(s) on this phone. ` +
      `Sent: ${lines} lines of trip needs, 0 photos.`;
  }

  @Builder
  carCard(trip: TripState) {
    Column({ space: 8 }) {
      Row() {
        Text('Suggested for you')
          .fontSize(13)
          .fontColor(MUTED)
        Blank()
        if (trip.mode === 'fast_mock') {
          Text('MOCK DATA')
            .fontSize(11)
            .fontWeight(FontWeight.Bold)
            .fontColor(OBSIDIAN)
            .backgroundColor(ORANGE)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .borderRadius(4)
        }
      }
      .width('100%')
      if (trip.vehicle.image_url.length > 0) {
        Image(trip.vehicle.image_url)
          .width('100%')
          .height(150)
          .objectFit(ImageFit.Contain)
      }
      Text(trip.vehicle.title)
        .fontSize(22)
        .fontWeight(FontWeight.Bold)
        .fontColor(Color.White)
      Text(`${trip.vehicle.subtitle} · ${trip.vehicle.passengers} seats · ${trip.vehicle.bags} bags`)
        .fontSize(13)
        .fontColor(MUTED)
      Text(trip.total_price)
        .fontSize(24)
        .fontWeight(FontWeight.Bold)
        .fontColor(ORANGE)
      if (trip.why_car.length > 0) {
        Text(trip.why_car)
          .fontSize(13)
          .fontColor(Color.White)
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(16)
    .backgroundColor(CARD)
    .borderRadius(12)
  }

  @Builder
  demoButton(label: string, action: () => Promise<string>) {
    Button(label)
      .width('100%')
      .height(40)
      .fontSize(14)
      .fontColor(Color.White)
      .backgroundColor(OBSIDIAN)
      .border({ width: 1, color: HAIRLINE })
      .onClick(() => {
        this.runDemo(label, action);
      })
  }

  @Builder
  demoSection() {
    Column({ space: 10 }) {
      Text('Demo data')
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor(Color.White)
      Text('Fictional data marked DEMO, written to your real calendar and gallery so the real pipeline reads it.')
        .fontSize(12)
        .fontColor(MUTED)
      this.demoButton('Add demo trip to calendar', async (): Promise<string> => {
        const n: number = await DemoDataService.addCalendarEvents(this.ctx());
        return `Added ${n} demo event(s) to your calendar`;
      })
      this.demoButton('Save demo photos to gallery', async (): Promise<string> => {
        const n: number = await DemoDataService.savePhotosToGallery(this.ctx());
        return `Saved ${n} demo photo(s). Tap "Add photos" to read them.`;
      })
      this.demoButton('Add demo shared booking', async (): Promise<string> => {
        DemoDataService.addSharedBooking();
        return 'Demo booking added as if shared from mail';
      })
      this.demoButton('Remove demo calendar events', async (): Promise<string> => {
        const n: number = await DemoDataService.removeCalendarEvents(this.ctx());
        return `Removed ${n} demo event(s)`;
      })
      if (this.demoStatus.length > 0) {
        Text(this.demoStatus)
          .fontSize(13)
          .fontColor(ORANGE)
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(16)
    .backgroundColor(CARD)
    .borderRadius(12)
  }

  @Builder
  settingsSection() {
    Column({ space: 10 }) {
      Text('Settings')
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor(Color.White)
      Text('Backend URL')
        .fontSize(12)
        .fontColor(MUTED)
      TextInput({ text: this.backendUrl, placeholder: 'https://<tunnel-host>' })
        .fontColor(Color.White)
        .placeholderColor(MUTED)
        .backgroundColor(OBSIDIAN)
        .onChange((value: string) => {
          this.backendUrl = value;
        })
      Button('Save backend URL')
        .height(40)
        .fontColor(Color.White)
        .backgroundColor(ORANGE)
        .onClick(() => {
          BackendConfig.setBaseUrl(this.ctx(), this.backendUrl);
          this.demoStatus = 'Backend URL saved';
        })
      Row() {
        Text('Backend fast mock (fake cars, instant)')
          .fontSize(13)
          .fontColor(Color.White)
          .layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.fastMock })
          .selectedColor(ORANGE)
          .onChange((isOn: boolean) => {
            this.fastMock = isOn;
            BackendConfig.setFastMock(this.ctx(), isOn);
          })
      }
      .width('100%')
      Row({ space: 16 }) {
        Text('Developer tools')
          .fontSize(13)
          .fontColor(MUTED)
          .decoration({ type: TextDecorationType.Underline })
          .onClick(() => {
            this.getUIContext().getRouter().pushUrl({ url: 'pages/DevServicesPage' });
          })
        Text('Widgets & Live View panel')
          .fontSize(13)
          .fontColor(MUTED)
          .decoration({ type: TextDecorationType.Underline })
          .onClick(() => {
            this.getUIContext().getRouter().pushUrl({ url: 'pages/Index' });
          })
      }
      .width('100%')
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(16)
    .backgroundColor(CARD)
    .borderRadius(12)
  }
}
