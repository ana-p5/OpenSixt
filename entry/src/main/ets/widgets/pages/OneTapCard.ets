// SIXT One Tap 2x2 widget: tap -> the AI agent searches the best-fitting car (POST /v1/sense)
// -> "Car found" -> tap opens the booking screen in the app with the session_id.

const ONETAP_ORANGE: string = '#FF5F00';
const ONETAP_GREEN: string = '#2E9E4F';
const oneTapStorage: LocalStorage = new LocalStorage();

@Entry(oneTapStorage)
@Component
struct OneTapCard {
  @LocalStorageProp('searchState') searchState: string = 'idle';
  @LocalStorageProp('hasTrip') hasTrip: boolean = false;
  @LocalStorageProp('sessionId') sessionId: string = '';
  @LocalStorageProp('carTitle') carTitle: string = '';
  @LocalStorageProp('totalPrice') totalPrice: string = '';
  @LocalStorageProp('pickupSummary') pickupSummary: string = '';
  @LocalStorageProp('isMock') isMock: boolean = false;
  @LocalStorageProp('message') message: string = '';
  @LocalStorageProp('imgName') imgName: string = '';

  private search(): void {
    postCardAction(this, { action: 'message', params: { cmd: 'search' } });
  }

  private openBooking(): void {
    postCardAction(this, {
      action: 'router',
      abilityName: 'EntryAbility',
      params: { from: 'widget', screen: 'booking', session_id: this.sessionId }
    });
  }

  @Builder
  header() {
    Row() {
      Text('SIXT')
        .fontSize(15)
        .fontWeight(FontWeight.Bolder)
        .fontColor(ONETAP_ORANGE)
      Blank()
      if (this.searchState === 'found' && this.hasTrip) {
        Text('↻ New')
          .fontSize(10)
          .fontColor('#B3FFFFFF')
          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          .onClick(() => this.search())
      }
      if (this.isMock && this.searchState === 'found') {
        Text('MOCK')
          .fontSize(8)
          .fontColor('#FFD54F')
          .border({ width: 1, color: '#FFD54F', radius: 4 })
          .padding({ left: 3, right: 3 })
      }
    }
    .width('100%')
  }

  @Builder
  idle(title: string, subtitle: string) {
    Column({ space: 6 }) {
      Stack() {
        Circle({ width: 56, height: 56 }).fill(ONETAP_ORANGE)
        Image($r('app.media.sixt_car_white'))
          .width(38)
          .height(18)
          .objectFit(ImageFit.Contain)
      }
      Text(title)
        .fontSize(14)
        .fontWeight(FontWeight.Bold)
        .fontColor(Color.White)
      Text(subtitle)
        .fontSize(10)
        .fontColor('#B3FFFFFF')
        .textAlign(TextAlign.Center)
        .maxLines(2)
    }
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  searching() {
    Column({ space: 8 }) {
      LoadingProgress()
        .width(48)
        .height(48)
        .color(ONETAP_ORANGE)
      Text('Searching…')
        .fontSize(14)
        .fontWeight(FontWeight.Bold)
        .fontColor(Color.White)
      Text('Finding the best car for your trip')
        .fontSize(10)
        .fontColor('#B3FFFFFF')
        .textAlign(TextAlign.Center)
        .maxLines(2)
    }
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  found() {
    Column({ space: 3 }) {
      Row({ space: 4 }) {
        Text('✓')
          .fontSize(12)
          .fontWeight(FontWeight.Bold)
          .fontColor(Color.White)
          .backgroundColor(ONETAP_GREEN)
          .borderRadius(9)
          .width(18)
          .height(18)
          .textAlign(TextAlign.Center)
        Text('Car found')
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor(ONETAP_GREEN)
      }
      .width('100%')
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
      Row() {
        Text(this.totalPrice)
          .fontSize(11)
          .fontColor('#B3FFFFFF')
        Blank()
        Text('View ›')
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor(ONETAP_ORANGE)
      }
      .width('100%')
    }
    .layoutWeight(1)
    .width('100%')
  }

  build() {
    Column({ space: 4 }) {
      this.header()
      if (this.searchState === 'searching') {
        this.searching()
      } else if (this.searchState === 'found' && this.hasTrip) {
        this.found()
      } else if (this.searchState === 'error') {
        this.idle('Try again', this.message.length > 0 ? this.message : 'Search failed')
      } else {
        this.idle('Find my car', 'One tap. Best car for your trip.')
      }
    }
    .width('100%')
    .height('100%')
    .padding(12)
    .backgroundColor('#08090C')
    .onClick(() => {
      if (this.searchState === 'searching') {
        return;
      }
      if (this.searchState === 'found' && this.hasTrip) {
        this.openBooking();
      } else {
        this.search();
      }
    })
  }
}
