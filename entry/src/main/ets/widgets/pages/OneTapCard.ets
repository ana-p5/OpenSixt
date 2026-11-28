// SIXT One Tap 2x2 widget, whole trip from the home screen:
// Find my car -> Searching (the app runs the same trip planner as its own button, in the
// background without opening: WidgetPlanRunner) -> Success! [Confirm] (POST /v1/confirm)
// -> Booked [Start ride] -> On the road [End ride] -> Ride is over -> Find my car.
// Start/End ride are SIMULATED on the device (no backend endpoint yet). Tapping the card
// body opens the booking screen in the app with the session_id.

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
  @State carX: number = -36;
  @State pulse: number = 0;

  // Searching animation: the car drives back and forth over a pulsing "radar" ring.
  // Widget animations are capped at 2000 ms per cycle, so this loops short cycles.
  private startSearchAnimation(): void {
    this.carX = -36;
    this.pulse = 0;
    animateTo({ duration: 1400, curve: Curve.EaseInOut, iterations: -1, playMode: PlayMode.Alternate }, () => {
      this.carX = 36;
    });
    animateTo({ duration: 1000, curve: Curve.EaseOut, iterations: -1 }, () => {
      this.pulse = 1;
    });
  }

  // 'call' starts the app's EntryAbility in the background (no window) and runs its 'planTrip'
  // handler: the same TripPlanner as the in-app button. The planner can take longer than the
  // ~10 s the widget process is kept alive, so it cannot run here.
  private search(): void {
    postCardAction(this, {
      action: 'call',
      abilityName: 'EntryAbility',
      params: { method: 'planTrip' }
    });
  }

  private send(cmd: string): void {
    postCardAction(this, { action: 'message', params: { cmd: cmd } });
  }

  private phaseTitle(): string {
    if (this.ridePhase === 'riding') {
      return 'On the road';
    }
    return this.status === 'confirmed' ? 'Booked' : 'Success!';
  }

  private phaseInfo(): string {
    if (this.ridePhase === 'riding') {
      return `${this.rideLeft} · ${this.totalPrice}`;
    }
    if (this.status === 'confirmed') {
      return this.bayHint.length > 0 ? this.bayHint : this.pickupSummary;
    }
    return this.aiSignals.length > 0 ? `✦ AI · ${this.aiSignals}` : this.totalPrice;
  }

  private actionLabel(): string {
    if (this.busy) {
      return '…';
    }
    if (this.ridePhase === 'riding') {
      return 'End ride';
    }
    return this.status === 'confirmed' ? 'Start ride' : `Confirm · ${this.totalPrice}`;
  }

  private actionCmd(): string {
    if (this.ridePhase === 'riding') {
      return 'endride';
    }
    return this.status === 'confirmed' ? 'startride' : 'confirm';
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
        Text('↻ Search again')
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
      Text('Searching…')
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
          .backgroundColor(this.ridePhase === 'riding' ? ONETAP_ORANGE : ONETAP_GREEN)
          .borderRadius(9)
          .width(18)
          .height(18)
          .textAlign(TextAlign.Center)
        Text(this.phaseTitle())
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.ridePhase === 'riding' ? ONETAP_ORANGE : ONETAP_GREEN)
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
        .fontColor(this.status === 'confirmed' ? '#B3FFFFFF' : '#FFB07A')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
      Button(this.actionLabel(), { type: ButtonType.Capsule })
        .width('100%')
        .height(26)
        .fontSize(11)
        .fontWeight(FontWeight.Medium)
        .fontColor(Color.White)
        .backgroundColor(this.ridePhase === 'riding' ? '#2A2C33' : ONETAP_ORANGE)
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
      Text('Tap to find your next car ›')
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
