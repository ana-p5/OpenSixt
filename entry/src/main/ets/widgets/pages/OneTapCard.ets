// SIXT One Tap 2x2 widget: the app's main screen in miniature, driven by the SAME shared trip
// (WidgetController stores it; the app mirrors it when it comes back to the foreground):
// Get my car -> SEARCHING (location, calendar, photo icons spin in turn) -> car photo + price [Confirm]
// -> Booked: countdown until pickup, then [Unlock] <-> [Lock] (simulated key shared with the app).
// "Get my car" runs the app's trip planner in the background (call event, WidgetPlanRunner).
// Tapping a found or booked card opens the app on that trip.

const ONETAP_ORANGE: string = '#FF5F00';
const ONETAP_GREEN: string = '#2E9E4F';
const ONETAP_MUTED: string = '#9AA0A6';
// Same page gradient as the app (Theme COLOR_BG_TOP / MID / BOTTOM).
const ONETAP_BG: Array<[ResourceColor, number]> = [['#191C24', 0], ['#0E1015', 0.55], ['#08090C', 1]];
// Searching: one icon's full turn (same as the app); the three icons take turns.
const SEARCH_SPIN_MS: number = 700;
const oneTapStorage: LocalStorage = new LocalStorage();

@Entry(oneTapStorage)
@Component
struct OneTapCard {
  @LocalStorageProp('searchState') searchState: string = 'idle';
  @LocalStorageProp('hasTrip') hasTrip: boolean = false;
  @LocalStorageProp('sessionId') sessionId: string = '';
  @LocalStorageProp('status') status: string = '';
  @LocalStorageProp('carTitle') carTitle: string = '';
  @LocalStorageProp('priceDay') priceDay: string = '';
  @LocalStorageProp('priceTotal') priceTotal: string = '';
  @LocalStorageProp('pickupSummary') pickupSummary: string = '';
  @LocalStorageProp('keyLocked') keyLocked: boolean = true;
  @LocalStorageProp('message') message: string = '';
  @LocalStorageProp('imgName') imgName: string = '';
  @LocalStorageProp('busy') busy: boolean = false;
  // Digital key timing (WidgetController.decorate): works from keyFromMs; keyWaitLabel while > 1 day.
  @LocalStorageProp('keyFromMs') @Watch('onKeyTimeChange') keyFromMs: number = 0;
  @LocalStorageProp('keyWaitLabel') keyWaitLabel: string = '';
  @State glow: number = 1;
  // Searching: rotation of the location, calendar and photo icons (each spin adds 360°).
  @State spinPin: number = 0;
  @State spinCalendar: number = 0;
  @State spinPhoto: number = 0;
  private spinRun: number = 0;
  @State countdownDone: boolean = false;
  private keyTimer: TextTimerController = new TextTimerController();

  onKeyTimeChange(): void {
    this.countdownDone = false;
  }

  private msUntilKey(): number {
    return this.keyFromMs - Date.now();
  }

  // SEARCHING blinks like the app. Widget animations run one iteration at a time,
  // so each fade starts the next one when it finishes.
  private blink(): void {
    if (this.searchState !== 'searching') {
      this.glow = 1;
      return;
    }
    animateTo({
      duration: 650,
      curve: Curve.EaseInOut,
      onFinish: () => this.blink()
    }, () => {
      this.glow = this.glow > 0.6 ? 0.2 : 1;
    });
  }

  // The icons spin one after another (left to right, then again) like the app, chained the same way.
  // A newer searching view (spinRun) ends an older chain.
  private spinNext(run: number, i: number): void {
    if (run !== this.spinRun || this.searchState !== 'searching') {
      return;
    }
    animateTo({
      duration: SEARCH_SPIN_MS,
      curve: Curve.EaseInOut,
      onFinish: () => this.spinNext(run, (i + 1) % 3)
    }, () => {
      if (i === 0) {
        this.spinPin += 360;
      } else if (i === 1) {
        this.spinCalendar += 360;
      } else {
        this.spinPhoto += 360;
      }
    });
  }

  private spinAngle(i: number): number {
    return i === 0 ? this.spinPin : (i === 1 ? this.spinCalendar : this.spinPhoto);
  }

  // 'call' starts the app's EntryAbility in the background (no window) and runs its 'planTrip'
  // handler: the same TripPlanner as the in-app button.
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

  private openApp(): void {
    postCardAction(this, {
      action: 'router',
      abilityName: 'EntryAbility',
      params: { from: 'widget', screen: 'booking', session_id: this.sessionId }
    });
  }

  private hasCar(): boolean {
    return this.searchState === 'found' && this.hasTrip;
  }

  private booked(): boolean {
    return this.status === 'confirmed';
  }

  @Builder
  header() {
    Row() {
      Text('SIXT')
        .fontSize(15)
        .fontWeight(FontWeight.Bolder)
        .fontColor(ONETAP_ORANGE)
      Blank()
      if (this.hasCar() && this.booked()) {
        Text('Booked')
          .fontSize(10)
          .fontWeight(FontWeight.Medium)
          .fontColor(Color.White)
          .backgroundColor(ONETAP_GREEN)
          .borderRadius(9)
          .padding({ left: 7, right: 7, top: 2, bottom: 2 })
      } else if (this.hasCar()) {
        Text('Open ›')
          .fontSize(10)
          .fontColor(ONETAP_MUTED)
      }
    }
    .width('100%')
  }

  @Builder
  carPhoto() {
    Image(this.imgName.length > 0 ? 'memory://' + this.imgName : $r('app.media.sixt_car'))
      .width('100%')
      .layoutWeight(1)
      .objectFit(ImageFit.Contain)
  }

  // White outline capsule, as the app's "Get my car" button.
  @Builder
  outlineButton(label: string, dim: boolean) {
    Text(label)
      .fontSize(12)
      .fontWeight(FontWeight.Bold)
      .fontColor(dim ? ONETAP_MUTED : Color.White)
      .textAlign(TextAlign.Center)
      .width('100%')
      .height(28)
      .borderRadius(14)
      .border({ width: 1.5, color: dim ? '#4D9AA0A6' : Color.White })
  }

  @Builder
  searchIcon(i: number) {
    SymbolGlyph(i === 0 ? $r('sys.symbol.local_fill')
      : (i === 1 ? $r('sys.symbol.calendar_fill') : $r('sys.symbol.picture_fill')))
      .fontSize(22)
      .fontColor([Color.White])
      .rotate({ z: 1, angle: this.spinAngle(i) })
  }

  @Builder
  idle(note: string, label: string) {
    this.carPhoto()
    if (note.length > 0) {
      Text(note)
        .fontSize(9)
        .fontColor(ONETAP_MUTED)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .textAlign(TextAlign.Center)
    }
    this.outlineButton(label, false)
  }

  @Builder
  searching() {
    Column({ space: 10 }) {
      Row({ space: 16 }) {
        this.searchIcon(0)
        this.searchIcon(1)
        this.searchIcon(2)
      }
      .onAppear(() => {
        this.spinRun += 1;
        this.spinNext(this.spinRun, 0);
      })
      Text('SEARCHING')
        .fontSize(13)
        .fontWeight(FontWeight.Bolder)
        .letterSpacing(3)
        .fontColor(Color.White)
        .textShadow({ radius: 8, color: '#CCFFFFFF', offsetX: 0, offsetY: 0 })
        .opacity(this.glow)
    }
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
    .onAppear(() => this.blink())
    this.outlineButton('Searching…', true)
  }

  // Disabled-looking pill while the key does not work yet (more than a day before pickup).
  @Builder
  keyWaitPill(label: string) {
    Text(label)
      .fontSize(12)
      .fontWeight(FontWeight.Bold)
      .fontColor(ONETAP_MUTED)
      .textAlign(TextAlign.Center)
      .width('100%')
      .height(28)
      .borderRadius(14)
      .border({ width: 1.5, color: ONETAP_MUTED })
  }

  @Builder
  found() {
    this.carPhoto()
    Text(this.carTitle)
      .fontSize(13)
      .fontWeight(FontWeight.Bold)
      .fontColor(Color.White)
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .width('100%')
    if (this.booked()) {
      Text(this.pickupSummary)
        .fontSize(10)
        .fontColor(ONETAP_MUTED)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
      // Same as the app: until pickup a countdown (live under a day), then
      // locked = filled "Unlock", unlocked = outline "Lock".
      if (!this.countdownDone && this.keyWaitLabel.length > 0) {
        this.keyWaitPill(this.keyWaitLabel)
      } else if (!this.countdownDone && this.msUntilKey() > 0) {
        Row({ space: 4 }) {
          Text('Unlocks in')
            .fontSize(12)
            .fontWeight(FontWeight.Bold)
            .fontColor(ONETAP_MUTED)
          TextTimer({ isCountDown: true, count: this.msUntilKey(), controller: this.keyTimer })
            .format('HH:mm:ss')
            .fontSize(12)
            .fontWeight(FontWeight.Bold)
            .fontColor(ONETAP_MUTED)
            .onTimer(() => {
              if (this.msUntilKey() <= 0) {
                this.countdownDone = true;
              }
            })
            .onAppear(() => this.keyTimer.start())
        }
        .width('100%')
        .height(28)
        .justifyContent(FlexAlign.Center)
        .borderRadius(14)
        .border({ width: 1.5, color: ONETAP_MUTED })
      } else {
        Button(this.busy ? '…' : (this.keyLocked ? 'Unlock' : 'Lock'), { type: ButtonType.Capsule })
          .width('100%')
          .height(28)
          .fontSize(12)
          .fontWeight(FontWeight.Bold)
          .fontColor(Color.White)
          .backgroundColor(this.keyLocked ? ONETAP_ORANGE : Color.Transparent)
          .border({ width: this.keyLocked ? 0 : 1.5, color: Color.White })
          .enabled(!this.busy)
          .onClick(() => this.send('lock'))
      }
    } else {
      Row() {
        Text(this.priceDay)
          .fontSize(10)
          .fontWeight(FontWeight.Bold)
          .fontColor(ONETAP_ORANGE)
          .maxLines(1)
          .layoutWeight(1)
        Text(this.priceTotal)
          .fontSize(10)
          .fontWeight(FontWeight.Bold)
          .fontColor(Color.White)
          .textAlign(TextAlign.End)
          .maxLines(1)
          .layoutWeight(1)
      }
      .width('100%')
      Button(this.busy ? '…' : 'Confirm', { type: ButtonType.Capsule })
        .width('100%')
        .height(28)
        .fontSize(12)
        .fontWeight(FontWeight.Bold)
        .fontColor(Color.White)
        .backgroundColor(ONETAP_ORANGE)
        .enabled(!this.busy)
        .onClick(() => this.send('confirm'))
    }
  }

  build() {
    Column({ space: 4 }) {
      this.header()
      if (this.searchState === 'searching') {
        this.searching()
      } else if (this.hasCar()) {
        this.found()
      } else if (this.searchState === 'error') {
        this.idle(this.message.length > 0 ? this.message : 'Search failed', 'Try again')
      } else {
        this.idle('', 'Get my car')
      }
    }
    .width('100%')
    .height('100%')
    .padding(12)
    .linearGradient({ angle: 180, colors: ONETAP_BG })
    .onClick(() => {
      if (this.searchState === 'searching') {
        return;
      }
      if (this.hasCar()) {
        this.openApp();
      } else {
        this.search();
      }
    })
  }
}
