// SIXT Key 2x2 interactive widget (API 20 scene-animation widget), inactive state.
// Tap -> SixthSenseFormAbility.requestOverflow -> SixthSenseLiveFormAbility renders
// CarDriveOutPage, where the car drives out beyond the card frame.

const KEY_ORANGE: string = '#FF5F00';
const keyStorage: LocalStorage = new LocalStorage();

@Entry(keyStorage)
@Component
struct KeyCard {
  @LocalStorageProp('hasTrip') hasTrip: boolean = false;
  @LocalStorageProp('badge') badge: string = '';
  @LocalStorageProp('carTitle') carTitle: string = '';
  @LocalStorageProp('bayHint') bayHint: string = '';
  @LocalStorageProp('pickupSummary') pickupSummary: string = '';
  @LocalStorageProp('isMock') isMock: boolean = false;
  @State carX: number = 0;
  @State glow: number = 0;
  @State driving: boolean = false;

  // In-card fallback animation (widgets allow up to 2000 ms). On devices that support
  // API 20 interactive widgets, the break-out-of-frame LiveForm animation plays on top.
  private drive(): void {
    if (this.driving) {
      return;
    }
    this.driving = true;
    animateTo({ duration: 250, iterations: 4, playMode: PlayMode.Alternate }, () => {
      this.glow = 1;
    });
    animateTo({
      duration: 900, delay: 700, curve: Curve.EaseIn, onFinish: () => {
        this.glow = 0;
        this.carX = -320;
        animateTo({
          duration: 900, curve: Curve.EaseOut, onFinish: () => {
            this.driving = false;
          }
        }, () => {
          this.carX = 0;
        });
      }
    }, () => {
      this.carX = 320;
    });
  }

  build() {
    Column({ space: 4 }) {
      Row() {
        Text('SIXT')
          .fontSize(14)
          .fontWeight(FontWeight.Bolder)
          .fontColor(KEY_ORANGE)
        Blank()
        Text('KEY')
          .fontSize(9)
          .fontWeight(FontWeight.Bold)
          .fontColor(KEY_ORANGE)
          .border({ width: 1, color: KEY_ORANGE, radius: 6 })
          .padding({ left: 5, right: 5, top: 1, bottom: 1 })
      }
      .width('100%')

      Stack({ alignContent: Alignment.End }) {
        Image($r('app.media.sixt_car'))
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Contain)
        // headlight flash
        Circle({ width: 22, height: 22 })
          .fill('#FFE2CC')
          .opacity(this.glow * 0.9)
          .margin({ right: 2 })
      }
      .width('90%')
      .layoutWeight(1)
      .translate({ x: this.carX })

      Text(this.hasTrip ? this.carTitle : 'No trip yet')
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(Color.White)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
      Text(this.driving ? 'Your SIXT is ready' :
        (this.bayHint.length > 0 ? this.bayHint : (this.badge === 'CONFIRMED' ? 'Ready' : 'Tap to unlock')))
        .fontSize(10)
        .fontColor('#B3FFFFFF')
        .maxLines(1)
        .width('100%')
      if (this.isMock) {
        Text('MOCK DATA')
          .fontSize(8)
          .fontColor('#FFD54F')
          .width('100%')
      }
    }
    .width('100%')
    .height('100%')
    .padding(12)
    .backgroundColor('#08090C')
    .clip(true)
    .onClick(() => {
      this.drive();
      postCardAction(this, { action: 'message', params: { cmd: 'animate' } });
    })
  }
}
