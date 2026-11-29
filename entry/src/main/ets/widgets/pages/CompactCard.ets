// SIXT 2x2 compact widget: status badge, car and pickup countdown. Tap opens the app.

const COMPACT_ORANGE: string = '#FF5F00';
const compactStorage: LocalStorage = new LocalStorage();

@Entry(compactStorage)
@Component
struct CompactCard {
  @LocalStorageProp('hasTrip') hasTrip: boolean = false;
  @LocalStorageProp('sessionId') sessionId: string = '';
  @LocalStorageProp('badge') badge: string = '';
  @LocalStorageProp('carTitle') carTitle: string = '';
  @LocalStorageProp('pickupAt') pickupAt: string = '';
  @LocalStorageProp('pickupSummary') pickupSummary: string = '';
  @LocalStorageProp('bayHint') bayHint: string = '';
  @LocalStorageProp('isMock') isMock: boolean = false;
  @LocalStorageProp('message') message: string = 'Loading trip…';
  @LocalStorageProp('imgName') imgName: string = '';

  private badgeColor(): string {
    if (this.badge === 'CONFIRMED') {
      return '#2E9E4F';
    }
    if (this.badge === 'SELF-HEALED') {
      return '#1E6FD9';
    }
    if (this.badge === 'CANCELLED') {
      return '#8A8A8A';
    }
    return COMPACT_ORANGE;
  }

  // "2026-12-03 19:00" -> "in 2d 5h" (recomputed on every widget refresh)
  private countdown(): string {
    const m = new RegExp('^(\\d{4})-(\\d{2})-(\\d{2})[ T](\\d{2}):(\\d{2})').exec(this.pickupAt);
    if (!m) {
      return this.pickupSummary;
    }
    const pickup = new Date(Number.parseInt(m[1]), Number.parseInt(m[2]) - 1, Number.parseInt(m[3]),
      Number.parseInt(m[4]), Number.parseInt(m[5])).getTime();
    const mins = Math.floor((pickup - Date.now()) / 60000);
    if (mins <= 0) {
      return 'Pickup now';
    }
    const days = Math.floor(mins / 1440);
    const hours = Math.floor((mins % 1440) / 60);
    return days > 0 ? `Pickup in ${days}d ${hours}h` : `Pickup in ${hours}h ${mins % 60}m`;
  }

  build() {
    Column({ space: 4 }) {
      Row() {
        Text('SIXT')
          .fontSize(14)
          .fontWeight(FontWeight.Bolder)
          .fontColor(COMPACT_ORANGE)
        Blank()
        if (this.hasTrip && this.badge.length > 0) {
          Text(this.badge)
            .fontSize(9)
            .fontWeight(FontWeight.Bold)
            .fontColor(Color.White)
            .backgroundColor(this.badgeColor())
            .borderRadius(8)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
        }
      }
      .width('100%')

      if (this.hasTrip) {
        Image(this.imgName.length > 0 ? 'memory://' + this.imgName : $r('app.media.sixt_car'))
          .width('100%')
          .layoutWeight(1)
          .objectFit(ImageFit.Contain)
        Text(this.carTitle)
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(Color.White)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Text(this.bayHint.length > 0 ? this.bayHint : this.countdown())
          .fontSize(11)
          .fontColor('#B3FFFFFF')
          .maxLines(1)
          .width('100%')
        if (this.isMock) {
          Text('MOCK DATA')
            .fontSize(8)
            .fontColor('#FFD54F')
            .width('100%')
        }
      } else {
        Text(this.message)
          .fontSize(12)
          .fontColor('#CCFFFFFF')
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
      }
    }
    .width('100%')
    .height('100%')
    .padding(12)
    .backgroundColor('#08090C')
    .onClick(() => {
      postCardAction(this, {
        action: 'router',
        abilityName: 'EntryAbility',
        params: { from: 'widget', screen: 'copilot', session_id: this.sessionId }
      });
    })
  }
}
