// SIXT One Tap 2x2 widget: the app's main screen on the home screen.
// Get my car -> Finding your car (POST /v1/sense, car drives) -> Car found [Book now]
// (POST /v1/confirm) -> Active booking [Unlock] <-> Unlocked [Lock] -> Booking cancelled /
// Ride is over -> Get my car. Unlock/Lock is the same SIMULATED key as the app's button.
// Tapping the card body opens the app on the booking with the session_id.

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
  @LocalStorageProp('agentStage') agentStage: string = '';
  @LocalStorageProp('aiSignals') aiSignals: string = '';
  @LocalStorageProp('status') status: string = '';
  @LocalStorageProp('ridePhase') ridePhase: string = '';
  @LocalStorageProp('rideLeft') rideLeft: string = '';
  @LocalStorageProp('bayHint') bayHint: string = '';
  @LocalStorageProp('busy') busy: boolean = false;
  @LocalStorageProp('note') note: string = '';
  @State carX: number = -36;
  @State pulse: number = 0;

  private driving: boolean = false;

  // Searching animation: the car drives back and forth over a pulsing "radar" ring.
  // Widgets ignore `iterations` (always 1) and cap one animation at 1-2 s, so instead of a
  // repeating animation we chain single 1 s legs via onFinish for as long as the search runs.
  private startSearchAnimation(): void {
    if (this.driving) {
      return;
    }
    this.driving = true;
    this.carX = -36;
    this.pulse = 0;
    this.driveLeg(true);
  }

  private driveLeg(toRight: boolean): void {
    if (this.searchState !== 'searching') {
      this.driving = false;
      return;
    }
    animateTo({
      duration: 1000,
      curve: Curve.EaseInOut,
      onFinish: () => this.driveLeg(!toRight)
    }, () => {
      this.carX = toRight ? 36 : -36;
      this.pulse = toRight ? 1 : 0;
    });
  }

  // "call" starts the app in the background to run the search (the widget extension is too
  // short-lived for a 5-10 s live SIXT search); no app window opens.
  private search(): void {
    postCardAction(this, {
      action: 'call',
      abilityName: 'EntryAbility',
      params: { method: 'sixtWidgetSearch' }
    });
  }

  private send(cmd: string): void {
    postCardAction(this, { action: 'message', params: { cmd: cmd } });
  }

  private unlocked(): boolean {
    return this.ridePhase === 'unlocked';
  }

  private phaseTitle(): string {
    if (this.unlocked()) {
      return 'Unlocked';
    }
    return this.status === 'confirmed' ? 'Active booking' : 'Car found';
  }

  private phaseInfo(): string {
    if (this.unlocked()) {
      return this.rideLeft.length > 0 ? `${this.rideLeft} · Simulated key` : 'Simulated key';
    }
    if (this.status === 'confirmed') {
      return this.bayHint.length > 0 ? this.bayHint : this.pickupSummary;
    }
    return `${this.pickupSummary} · ${this.totalPrice}`;
  }

  private actionLabel(): string {
    if (this.busy) {
      return this.status === 'confirmed' ? '…' : 'Booking…';
    }
    if (this.unlocked()) {
      return 'Lock';
    }
    return this.status === 'confirmed' ? 'Unlock' : 'Book now';
  }

  private actionCmd(): string {
    if (this.unlocked()) {
      return 'lock';
    }
    return this.status === 'confirmed' ? 'unlock' : 'confirm';
  }

  private reset(): void {
    postCardAction(this, { action: 'message', params: { cmd: 'reset' } });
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
      if (this.searchState === 'found' && this.hasTrip && this.status !== 'confirmed') {
        Text('↻ New search')
          .fontSize(10)
          .fontColor(Color.White)
          .border({ width: 1, color: '#66FFFFFF', radius: 10 })
          .padding({ left: 7, right: 7, top: 3, bottom: 3 })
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
      Stack() {
        Circle({ width: 64, height: 64 })
          .fill(ONETAP_ORANGE)
          .opacity(0.35 * (1 - this.pulse))
          .scale({ x: 0.6 + 0.6 * this.pulse, y: 0.6 + 0.6 * this.pulse })
        Image($r('app.media.sixt_car'))
          .width(50)
          .height(22)
          .objectFit(ImageFit.Contain)
          .translate({ x: this.carX })
      }
      .width('100%')
      .height(64)
      .clip(true)
      .onAppear(() => this.startSearchAnimation())
      Text('Finding your car…')
        .fontSize(14)
        .fontWeight(FontWeight.Bold)
        .fontColor(Color.White)
      Text(this.agentStage.length > 0 ? this.agentStage : 'Finding the best car for your trip')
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
          .backgroundColor(this.unlocked() ? ONETAP_ORANGE : ONETAP_GREEN)
          .borderRadius(9)
          .width(18)
          .height(18)
          .textAlign(TextAlign.Center)
        Text(this.phaseTitle())
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.unlocked() ? ONETAP_ORANGE : ONETAP_GREEN)
      }
      .width('100%')
      Image(this.imgName.length > 0 ? 'memory://' + this.imgName : $r('app.media.sixt_car'))
        .width('100%')
        .layoutWeight(1)
        .objectFit(ImageFit.Contain)
      Text(this.carTitle)
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(Color.White)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
      Text(this.phaseInfo())
        .fontSize(9)
        .fontColor('#B3FFFFFF')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
      Button(this.actionLabel(), { type: ButtonType.Capsule })
        .width('100%')
        .height(26)
        .fontSize(11)
        .fontWeight(FontWeight.Medium)
        .fontColor(Color.White)
        .backgroundColor(this.unlocked() ? '#2A2C33' : ONETAP_ORANGE)
        .enabled(!this.busy)
        .onClick(() => this.send(this.actionCmd()))
    }
    .layoutWeight(1)
    .width('100%')
  }

  @Builder
  ended() {
    Column({ space: 6 }) {
      Stack() {
        Circle({ width: 52, height: 52 }).fill('#2A2C33')
        Text('✓')
          .fontSize(24)
          .fontWeight(FontWeight.Bold)
          .fontColor(ONETAP_GREEN)
      }
      Text(this.status === 'cancelled' ? 'Booking cancelled' : 'Ride is over')
        .fontSize(14)
        .fontWeight(FontWeight.Bold)
        .fontColor(Color.White)
      Text(this.status === 'cancelled' ? this.carTitle : `Thanks for driving the ${this.carTitle}`)
        .fontSize(10)
        .fontColor('#B3FFFFFF')
        .textAlign(TextAlign.Center)
        .maxLines(2)
      Text('Tap to get your next car ›')
        .fontSize(10)
        .fontWeight(FontWeight.Medium)
        .fontColor(ONETAP_ORANGE)
    }
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
  }

  build() {
    Column({ space: 4 }) {
      this.header()
      if (this.searchState === 'searching') {
        this.searching()
      } else if (this.searchState === 'ended') {
        this.ended()
      } else if (this.searchState === 'found' && this.hasTrip) {
        this.found()
      } else if (this.searchState === 'error') {
        this.idle('Try again', this.message.length > 0 ? this.message : 'Search failed')
      } else {
        this.idle('Get my car', this.note.length > 0 ? this.note : 'Private · on-device context')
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
      if (this.searchState === 'ended') {
        this.reset();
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
