// SIXT Sixth Sense service widget (2x4). Data comes from SixthSenseFormAbility via
// formBindingData; field names match WidgetView in WidgetController.ets.

const CARD_ORANGE: string = '#FF5F00';
const cardStorage: LocalStorage = new LocalStorage();

@Entry(cardStorage)
@Component
struct WidgetCard {
  @LocalStorageProp('hasTrip') hasTrip: boolean = false;
  @LocalStorageProp('sessionId') sessionId: string = '';
  @LocalStorageProp('badge') badge: string = '';
  @LocalStorageProp('carTitle') carTitle: string = '';
  @LocalStorageProp('carSubtitle') carSubtitle: string = '';
  @LocalStorageProp('totalPrice') totalPrice: string = '';
  @LocalStorageProp('pickupSummary') pickupSummary: string = '';
  @LocalStorageProp('primaryCta') primaryCta: string = '';
  @LocalStorageProp('upgradeHint') upgradeHint: string = '';
  @LocalStorageProp('swapOfferId') swapOfferId: string = '';
  @LocalStorageProp('isMock') isMock: boolean = false;
  @LocalStorageProp('message') message: string = 'Loading trip…';
  @LocalStorageProp('busy') busy: boolean = false;
  @LocalStorageProp('imgName') imgName: string = '';

  private sendAction(action: string): void {
    postCardAction(this, {
      action: 'message',
      // 'cmd', not 'action': params are merged with postCardAction's own 'action' field.
      params: { cmd: action }
    });
  }

  private openApp(screen: string = 'copilot'): void {
    postCardAction(this, {
      action: 'router',
      abilityName: 'EntryAbility',
      params: { from: 'widget', screen: screen, session_id: this.sessionId }
    });
  }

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
    return CARD_ORANGE;
  }

  @Builder
  header() {
    Row({ space: 6 }) {
      Text('SIXT')
        .fontSize(13)
        .fontWeight(FontWeight.Bolder)
        .fontColor(CARD_ORANGE)
      Text('Sixth Sense')
        .fontSize(11)
        .fontColor('#99FFFFFF')
      Blank()
      if (this.isMock) {
        Text('MOCK DATA')
          .fontSize(9)
          .fontColor('#FFD54F')
          .border({ width: 1, color: '#FFD54F', radius: 4 })
          .padding({ left: 4, right: 4, top: 1, bottom: 1 })
      }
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
  }

  @Builder
  tripBody() {
    Row({ space: 8 }) {
      Column({ space: 2 }) {
        Text(this.carTitle)
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(Color.White)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.carSubtitle)
          .fontSize(11)
          .fontColor('#B3FFFFFF')
          .maxLines(1)
        Text(this.pickupSummary)
          .fontSize(11)
          .fontColor('#B3FFFFFF')
          .maxLines(1)
        Text(this.totalPrice)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(Color.White)
          .margin({ top: 2 })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      if (this.imgName.length > 0) {
        Image('memory://' + this.imgName)
          .width(96)
          .height(56)
          .objectFit(ImageFit.Contain)
      } else {
        Image($r('app.media.sixt_car'))
          .width(84)
          .height(36)
          .objectFit(ImageFit.Contain)
      }
    }
    .width('100%')
    .layoutWeight(1)
    .onClick(() => this.openApp())
  }

  @Builder
  actions() {
    Row({ space: 8 }) {
      if (this.upgradeHint.length > 0 && this.swapOfferId.length > 0) {
        Button(this.upgradeHint, { type: ButtonType.Capsule })
          .fontSize(11)
          .height(28)
          .layoutWeight(1)
          .fontColor(Color.White)
          .backgroundColor('#33FFFFFF')
          .enabled(!this.busy)
          .onClick(() => this.sendAction('swap'))
      }
      Button(this.busy ? '…' : this.primaryCta, { type: ButtonType.Capsule })
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .height(28)
        .layoutWeight(1)
        .fontColor(Color.White)
        .backgroundColor(CARD_ORANGE)
        .enabled(!this.busy)
        .onClick(() => {
          if (this.primaryCta === 'Confirm') {
            this.sendAction('confirm');
          } else {
            this.openApp(this.primaryCta === 'Unlock Key' ? 'cockpit' : 'copilot');
          }
        })
    }
    .width('100%')
  }

  build() {
    Column({ space: 6 }) {
      this.header()
      if (this.hasTrip) {
        this.tripBody()
        if (this.message.length > 0) {
          Text(this.message)
            .fontSize(10)
            .fontColor('#FFB74D')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        this.actions()
      } else {
        Column() {
          Text(this.message)
            .fontSize(13)
            .fontColor('#CCFFFFFF')
            .textAlign(TextAlign.Center)
          Button('Refresh', { type: ButtonType.Capsule })
            .fontSize(11)
            .height(26)
            .margin({ top: 8 })
            .backgroundColor('#33FFFFFF')
            .onClick(() => this.sendAction('refresh'))
        }
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .onClick(() => this.openApp())
      }
    }
    .width('100%')
    .height('100%')
    .padding(12)
    .backgroundColor('#08090C')
  }
}
