// SIXT 4x4 trip dashboard: car, dates, live weather and route from TripState.world,
// selected protection/add-ons, and Confirm / Swap / Open Co-Pilot actions.

const DASH_ORANGE: string = '#FF5F00';
const DASH_TILE_BG: string = '#16181D';
const dashStorage: LocalStorage = new LocalStorage();

@Entry(dashStorage)
@Component
struct DashboardCard {
  @LocalStorageProp('hasTrip') hasTrip: boolean = false;
  @LocalStorageProp('sessionId') sessionId: string = '';
  @LocalStorageProp('badge') badge: string = '';
  @LocalStorageProp('carTitle') carTitle: string = '';
  @LocalStorageProp('carSubtitle') carSubtitle: string = '';
  @LocalStorageProp('totalPrice') totalPrice: string = '';
  @LocalStorageProp('pickupSummary') pickupSummary: string = '';
  @LocalStorageProp('dateRange') dateRange: string = '';
  @LocalStorageProp('primaryCta') primaryCta: string = '';
  @LocalStorageProp('upgradeHint') upgradeHint: string = '';
  @LocalStorageProp('swapOfferId') swapOfferId: string = '';
  @LocalStorageProp('tripTitle') tripTitle: string = '';
  @LocalStorageProp('weatherLabel') weatherLabel: string = '';
  @LocalStorageProp('routeLabel') routeLabel: string = '';
  @LocalStorageProp('addonsLabel') addonsLabel: string = '';
  @LocalStorageProp('aiReason') aiReason: string = '';
  @LocalStorageProp('aiSignals') aiSignals: string = '';
  @LocalStorageProp('bayHint') bayHint: string = '';
  @LocalStorageProp('isMock') isMock: boolean = false;
  @LocalStorageProp('message') message: string = 'Loading trip…';
  @LocalStorageProp('busy') busy: boolean = false;
  @LocalStorageProp('imgName') imgName: string = '';

  private send(cmd: string): void {
    postCardAction(this, { action: 'message', params: { cmd: cmd } });
  }

  private open(screen: string): void {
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
    return DASH_ORANGE;
  }

  @Builder
  tile(caption: string, value: string) {
    Column({ space: 2 }) {
      Text(caption)
        .fontSize(10)
        .fontColor('#8A8F98')
      Text(value.length > 0 ? value : '—')
        .fontSize(12)
        .fontColor(Color.White)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .alignItems(HorizontalAlign.Start)
    .layoutWeight(1)
    .height('100%')
    .padding(8)
    .borderRadius(12)
    .backgroundColor(DASH_TILE_BG)
  }

  build() {
    Column({ space: 8 }) {
      Row({ space: 6 }) {
        Text('SIXT')
          .fontSize(15)
          .fontWeight(FontWeight.Bolder)
          .fontColor(DASH_ORANGE)
        Text(this.tripTitle.length > 0 ? this.tripTitle : 'Sixth Sense')
          .fontSize(11)
          .fontColor('#99FFFFFF')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (this.isMock) {
          Text('MOCK')
            .fontSize(9)
            .fontColor('#FFD54F')
            .border({ width: 1, color: '#FFD54F', radius: 4 })
            .padding({ left: 4, right: 4 })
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

      if (this.hasTrip) {
        Row({ space: 8 }) {
          Column({ space: 2 }) {
            Text(this.carTitle)
              .fontSize(18)
              .fontWeight(FontWeight.Bold)
              .fontColor(Color.White)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(this.carSubtitle)
              .fontSize(11)
              .fontColor('#B3FFFFFF')
            Text(this.dateRange.length > 0 ? this.dateRange : this.pickupSummary)
              .fontSize(11)
              .fontColor('#B3FFFFFF')
              .maxLines(1)
            Text(this.totalPrice)
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor(Color.White)
              .margin({ top: 2 })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Image(this.imgName.length > 0 ? 'memory://' + this.imgName : $r('app.media.sixt_car'))
            .width(110)
            .height(60)
            .objectFit(ImageFit.Contain)
        }
        .width('100%')
        .onClick(() => this.open('copilot'))

        Row({ space: 8 }) {
          this.tile('Weather', this.weatherLabel)
          this.tile(this.bayHint.length > 0 ? 'Pickup bay' : 'Route', this.bayHint.length > 0 ? this.bayHint : this.routeLabel)
        }
        .width('100%')
        .layoutWeight(1)

        if (this.aiReason.length > 0) {
          Text(`✦ Why this car: ${this.aiReason}`)
            .fontSize(10)
            .fontColor('#FFB07A')
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        }
        Text(this.addonsLabel)
          .fontSize(10)
          .fontColor('#8A8F98')
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')

        if (this.message.length > 0) {
          Text(this.message)
            .fontSize(10)
            .fontColor('#FFB74D')
            .maxLines(1)
            .width('100%')
        }

        if (this.upgradeHint.length > 0 && this.swapOfferId.length > 0) {
          Button(this.upgradeHint, { type: ButtonType.Capsule })
            .fontSize(11)
            .height(28)
            .width('100%')
            .fontColor(Color.White)
            .backgroundColor('#2A2C33')
            .enabled(!this.busy)
            .onClick(() => this.send('swap'))
        }

        Row({ space: 8 }) {
          Button('Open Co-Pilot', { type: ButtonType.Capsule })
            .fontSize(12)
            .height(32)
            .layoutWeight(1)
            .fontColor(Color.White)
            .backgroundColor('#2A2C33')
            .onClick(() => this.open('copilot'))
          Button(this.busy ? '…' : this.primaryCta, { type: ButtonType.Capsule })
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .height(32)
            .layoutWeight(1)
            .fontColor(Color.White)
            .backgroundColor(DASH_ORANGE)
            .enabled(!this.busy)
            .onClick(() => {
              if (this.primaryCta === 'Confirm') {
                this.send('confirm');
              } else {
                this.open(this.primaryCta === 'Unlock Key' ? 'cockpit' : 'copilot');
              }
            })
        }
        .width('100%')
      } else {
        Column() {
          Text(this.message)
            .fontSize(13)
            .fontColor('#CCFFFFFF')
            .textAlign(TextAlign.Center)
          Button('Refresh', { type: ButtonType.Capsule })
            .fontSize(11)
            .height(28)
            .margin({ top: 8 })
            .backgroundColor('#2A2C33')
            .onClick(() => this.send('refresh'))
        }
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      }
    }
    .width('100%')
    .height('100%')
    .padding(14)
    .backgroundColor('#08090C')
  }
}
