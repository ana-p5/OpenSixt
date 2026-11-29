import { formInfo, formProvider } from '@kit.FormKit';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN = 0x0002;
const TAG = 'CarDriveOutPage';
const SIXT_ORANGE: string = '#FF5F00';
// Keep in sync with OVERFLOW_DURATION_MS in WidgetController.ets (system max 3500 ms).
const DRIVE_MS: number = 2600;

// Animation shown while the interactive widget is active: headlights flash, then the
// car drives out past the right edge of the card frame.
@Entry
@Component
struct CarDriveOutPage {
  @State carX: number = 0;
  @State carScale: number = 1.0;
  @State glow: number = 0;
  @State labelOpacity: number = 0;
  private uiContext: UIContext | undefined = undefined;
  private formId: string = '';
  private formRect: formInfo.Rect | undefined = undefined;
  private radius: number = 0;
  private liveFormContext: common.LiveFormExtensionContext | undefined = undefined;
  private sessionId: string = '';

  aboutToAppear(): void {
    this.uiContext = this.getUIContext();
    const storage = this.uiContext?.getSharedLocalStorage();
    this.formId = storage?.get<string>('formId') ?? '';
    this.formRect = storage?.get<formInfo.Rect>('formRect');
    this.radius = storage?.get<number>('borderRadius') ?? 0;
    this.liveFormContext = storage?.get<common.LiveFormExtensionContext>('context');
    this.sessionId = storage?.get<string>('sessionId') ?? '';
  }

  private cardWidth(): number {
    return this.formRect ? this.formRect.width : 0;
  }

  private cardHeight(): number {
    return this.formRect ? this.formRect.height : 0;
  }

  private run(): void {
    // 1) headlights flash + "Unlocked" label
    this.uiContext?.animateTo({ duration: 500, curve: Curve.EaseOut, iterations: 2, playMode: PlayMode.Alternate }, () => {
      this.glow = 1;
    });
    this.uiContext?.animateTo({ duration: 400, delay: 200 }, () => {
      this.labelOpacity = 1;
    });
    // 2) car grows slightly and drives out beyond the card's right edge
    this.uiContext?.animateTo({ duration: DRIVE_MS - 1000, delay: 1000, curve: Curve.EaseIn }, () => {
      this.carX = this.cardWidth() * 0.9;
      this.carScale = 1.25;
    });
  }

  private openApp(): void {
    try {
      const bundleName: string = this.liveFormContext?.applicationInfo?.name ?? '';
      if (bundleName.length === 0) {
        hilog.error(DOMAIN, TAG, 'startAbilityByLiveForm aborted: missing bundleName');
        return;
      }
      this.liveFormContext?.startAbilityByLiveForm({
        bundleName: bundleName,
        abilityName: 'EntryAbility',
        parameters: { from: 'widget', screen: 'cockpit', session_id: this.sessionId }
      }).catch((err: BusinessError) => {
        hilog.error(DOMAIN, TAG, 'startAbilityByLiveForm failed %{public}d', err.code);
      });
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'startAbilityByLiveForm threw %{public}s', JSON.stringify(e));
    }
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      // Card background, same size and position as the inactive widget.
      Column()
        .width(this.cardWidth())
        .height(this.cardHeight())
        .offset({ x: this.formRect ? this.formRect.left : 0, y: this.formRect ? this.formRect.top : 0 })
        .borderRadius(this.radius)
        .backgroundColor('#08090C')

      Column({ space: 6 }) {
        Text('Your SIXT is ready')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(SIXT_ORANGE)
          .opacity(this.labelOpacity)
        Stack() {
          // headlight glow
          Circle({ width: 26, height: 26 })
            .fill('#FFE2CC')
            .opacity(this.glow * 0.8)
            .offset({ x: 46, y: -4 })
          Image($r('app.media.sixt_car'))
            .width(this.cardWidth() * 0.8)
            .height(this.cardWidth() * 0.35)
            .objectFit(ImageFit.Contain)
        }
        .translate({ x: this.carX })
        .scale({ x: this.carScale, y: this.carScale })
      }
      .width(this.cardWidth())
      .offset({
        x: this.formRect ? this.formRect.left : 0,
        y: this.formRect ? this.formRect.top + this.cardHeight() * 0.25 : 0
      })
      .onAppear(() => this.run())
    }
    .width('100%')
    .height('100%')
    .onClick(() => {
      if (this.formId.length > 0) {
        formProvider.cancelOverflow(this.formId);
      }
      this.openApp();
    })
  }
}
