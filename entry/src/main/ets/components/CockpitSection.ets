import {
  COLOR_CARD,
  COLOR_DANGER,
  COLOR_DANGER_DIM,
  COLOR_ELEVATED,
  COLOR_GREEN,
  COLOR_GREEN_DIM,
  COLOR_HAIRLINE,
  COLOR_HEAL_BLUE,
  COLOR_HEAL_BLUE_DIM,
  COLOR_MUTED,
  COLOR_OBSIDIAN,
  COLOR_ORANGE,
  COLOR_ORANGE_DIM,
  COLOR_SURFACE,
  COLOR_TEXT_PRIMARY,
  COLOR_TEXT_SECONDARY
} from './Theme';

// Confirmed In-Car Cockpit HUD:
// - Reservation ID + Bay Hint
// - Digital Key (Lock/Unlock + Cabin Pre-Heat, labeled SIMULATED TELEMETRY)
// - Knock-to-Share Co-Driver card (AD add-on)
// - Scenic Detour POI card
// - Proactive Self-Heal & Watchdog controls + Station Call
// - 2-Step Cancel Test Booking
@Component
export struct CockpitSection {
  @Prop reservationId: string = '';
  @Prop pickupStation: string = '';
  @Prop pickupAt: string = '';
  @Prop returnAt: string = '';
  @Prop lastHealSummary: string = '';
  @Prop alertBanner: string = '';

  // Digital Key fields
  @Prop hasDigitalKey: boolean = false;
  @Prop keyId: string = '';
  @Prop keyProtocol: string = '';
  @Prop bayHint: string = '';
  @Prop initialLocked: boolean = true;
  @Prop initialClimateOn: boolean = false;
  @Prop initialCabinTempC: number = 18;

  // Knock-to-Share Co-Driver fields
  @Prop knockTripTitle: string = '';
  @Prop knockCarTitle: string = '';
  @Prop knockSplitEstimate: string = '';
  @Prop knockNativeActive: boolean = false;
  @Prop coDriverAdded: boolean = false;

  // Scenic Detour POI fields
  @Prop hasScenicPoi: boolean = false;
  @Prop poiName: string = '';
  @Prop poiLocation: string = '';
  @Prop poiDetourMinutes: number = 0;
  @Prop poiPitch: string = '';

  // Watchdog & Cancel state
  @Prop watchdogActive: boolean = false;
  @Prop watchdogNote: string = '';
  @Prop busy: boolean = false;
  @Prop cancelArmed: boolean = false;
  @Prop cancelFee: string = '';

  onShareCoDriver: () => void = (): void => {};
  onSimFlightDelay: () => void = (): void => {};
  onSimWeatherAlert: () => void = (): void => {};
  onCheckWatchdog: () => void = (): void => {};
  onCallStation: () => void = (): void => {};
  onCancelTap: () => void = (): void => {};
  onCancelDisarm: () => void = (): void => {};

  @State simLocked: boolean = true;
  @State simClimateOn: boolean = false;
  @State simCabinTempC: number = 18;
  @State telemetryFeedback: string = '';

  aboutToAppear(): void {
    this.simLocked = this.initialLocked;
    this.simClimateOn = this.initialClimateOn;
    this.simCabinTempC = this.initialCabinTempC > 0 ? this.initialCabinTempC : 18;
  }

  private toggleLock(): void {
    this.simLocked = !this.simLocked;
    this.telemetryFeedback = this.simLocked
      ? 'Doors locked (simulated vehicle telemetry)'
      : 'Doors unlocked · welcome lights on (simulated vehicle telemetry)';
  }

  private toggleClimate(): void {
    this.simClimateOn = !this.simClimateOn;
    if (this.simClimateOn) {
      this.simCabinTempC = 21;
      this.telemetryFeedback = 'Cabin pre-heating to 21°C (simulated vehicle telemetry)';
    } else {
      this.simCabinTempC = this.initialCabinTempC > 0 ? this.initialCabinTempC : 18;
      this.telemetryFeedback = 'Cabin pre-heat paused (simulated vehicle telemetry)';
    }
  }

  build() {
    Column({ space: 14 }) {
      // 1. Confirmed Reservation & Bay Banner
      Column({ space: 10 }) {
        Row({ space: 8 }) {
          Text('IN-CAR COCKPIT')
            .fontSize(11)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_GREEN)
            .letterSpacing(1.2)
          Blank()
          Text('CONFIRMED')
            .fontSize(11)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_GREEN)
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .backgroundColor(COLOR_GREEN_DIM)
            .borderRadius(6)
        }
        .width('100%')

        Row({ space: 12 }) {
          Column({ space: 2 }) {
            Text('RESERVATION ID')
              .fontSize(10)
              .fontColor(COLOR_MUTED)
              .letterSpacing(0.8)
            Text(this.reservationId.length > 0 ? this.reservationId : 'PENDING')
              .fontSize(20)
              .fontWeight(FontWeight.Bolder)
              .fontColor(COLOR_TEXT_PRIMARY)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Column({ space: 2 }) {
            Text('PICKUP BAY')
              .fontSize(10)
              .fontColor(COLOR_MUTED)
              .letterSpacing(0.8)
            Text(this.bayHint.length > 0 ? this.bayHint : this.pickupStation)
              .fontSize(13)
              .fontWeight(FontWeight.Bold)
              .fontColor(COLOR_ORANGE)
              .textAlign(TextAlign.End)
          }
          .alignItems(HorizontalAlign.End)
        }
        .width('100%')

        Text(`${this.pickupAt}  →  ${this.returnAt}`)
          .fontSize(12)
          .fontColor(COLOR_TEXT_SECONDARY)
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')
      .padding(16)
      .backgroundColor(COLOR_CARD)
      .borderRadius(16)
      .border({ width: 1, color: COLOR_GREEN })

      // 2. Digital Key Card (clearly labeled SIMULATED TELEMETRY)
      if (this.hasDigitalKey) {
        Column({ space: 12 }) {
          Row({ space: 8 }) {
            Column({ space: 2 }) {
              Text('DIGITAL KEY')
                .fontSize(11)
                .fontWeight(FontWeight.Bold)
                .fontColor(COLOR_ORANGE)
                .letterSpacing(1.2)
              Text(`${this.keyId} · ${this.keyProtocol.length > 0 ? this.keyProtocol : 'NearLink + NFC'}`)
                .fontSize(12)
                .fontColor(COLOR_MUTED)
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Text('SIMULATED TELEMETRY')
              .fontSize(10)
              .fontWeight(FontWeight.Bold)
              .fontColor(COLOR_ORANGE)
              .padding({ left: 7, right: 7, top: 3, bottom: 3 })
              .backgroundColor(COLOR_ORANGE_DIM)
              .borderRadius(6)
          }
          .width('100%')

          Row({ space: 10 }) {
            Column({ space: 2 }) {
              Text('DOORS')
                .fontSize(10)
                .fontColor(COLOR_MUTED)
              Text(this.simLocked ? 'Locked' : 'Unlocked')
                .fontSize(15)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.simLocked ? COLOR_TEXT_PRIMARY : COLOR_GREEN)
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            .padding(10)
            .backgroundColor(COLOR_SURFACE)
            .borderRadius(10)

            Column({ space: 2 }) {
              Text('CABIN CLIMATE')
                .fontSize(10)
                .fontColor(COLOR_MUTED)
              Text(this.simClimateOn ? `Pre-Heat · ${this.simCabinTempC}°C` : `Off · ${this.simCabinTempC}°C`)
                .fontSize(15)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.simClimateOn ? COLOR_ORANGE : COLOR_TEXT_PRIMARY)
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            .padding(10)
            .backgroundColor(COLOR_SURFACE)
            .borderRadius(10)
          }
          .width('100%')

          Row({ space: 10 }) {
            Button(this.simLocked ? 'Unlock Car' : 'Lock Car', { type: ButtonType.Capsule })
              .layoutWeight(1)
              .height(42)
              .fontSize(14)
              .fontWeight(FontWeight.Bold)
              .fontColor(COLOR_TEXT_PRIMARY)
              .backgroundColor(this.simLocked ? COLOR_ORANGE : COLOR_ELEVATED)
              .border({ width: 1, color: this.simLocked ? COLOR_ORANGE : COLOR_HAIRLINE })
              .onClick((): void => {
                this.toggleLock();
              })

            Button(this.simClimateOn ? 'Stop Pre-Heat' : 'Pre-Heat Cabin', { type: ButtonType.Capsule })
              .layoutWeight(1)
              .height(42)
              .fontSize(14)
              .fontWeight(FontWeight.Bold)
              .fontColor(COLOR_TEXT_PRIMARY)
              .backgroundColor(this.simClimateOn ? COLOR_HEAL_BLUE : COLOR_ELEVATED)
              .border({ width: 1, color: this.simClimateOn ? COLOR_HEAL_BLUE : COLOR_HAIRLINE })
              .onClick((): void => {
                this.toggleClimate();
              })
          }
          .width('100%')

          if (this.telemetryFeedback.length > 0) {
            Text(this.telemetryFeedback)
              .fontSize(12)
              .fontColor(COLOR_MUTED)
          }
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
        .padding(16)
        .backgroundColor(COLOR_CARD)
        .borderRadius(16)
        .border({ width: 1, color: COLOR_HAIRLINE })
      }

      // 3. Knock-to-Share Co-Driver Card
      Column({ space: 10 }) {
        Row({ space: 8 }) {
          Column({ space: 2 }) {
            Text('KNOCK-TO-SHARE CO-DRIVER')
              .fontSize(11)
              .fontWeight(FontWeight.Bold)
              .fontColor(COLOR_ORANGE)
              .letterSpacing(1.2)
            Text(this.knockTripTitle.length > 0 ? this.knockTripTitle : 'Share your SIXT trip')
              .fontSize(15)
              .fontWeight(FontWeight.Bold)
              .fontColor(COLOR_TEXT_PRIMARY)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          if (this.coDriverAdded) {
            Text('CO-DRIVER ADDED')
              .fontSize(10)
              .fontWeight(FontWeight.Bold)
              .fontColor(COLOR_GREEN)
              .padding({ left: 8, right: 8, top: 3, bottom: 3 })
              .backgroundColor(COLOR_GREEN_DIM)
              .borderRadius(6)
          }
        }
        .width('100%')

        Text(this.knockSplitEstimate.length > 0
          ? `${this.knockCarTitle} · Est. split ${this.knockSplitEstimate}`
          : 'Tap phones together via HarmonyOS ShareKit or add an Additional Driver (AD) directly.')
          .fontSize(13)
          .fontColor(COLOR_TEXT_SECONDARY)

        Text(this.knockNativeActive
          ? 'HarmonyShare knockShare listener active — bump phones to invite co-driver.'
          : 'Knock hardware unavailable on emulator — use button below to add Co-Driver (AD).')
          .fontSize(11)
          .fontColor(COLOR_MUTED)

        Button(this.coDriverAdded ? 'Co-Driver (AD) Active — Re-Sync' : 'Share / Add Co-Driver (AD)',
          { type: ButtonType.Capsule })
          .width('100%')
          .height(40)
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_TEXT_PRIMARY)
          .backgroundColor(COLOR_ELEVATED)
          .border({ width: 1, color: this.coDriverAdded ? COLOR_GREEN : COLOR_ORANGE })
          .enabled(!this.busy)
          .onClick((): void => {
            this.onShareCoDriver();
          })
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')
      .padding(16)
      .backgroundColor(COLOR_CARD)
      .borderRadius(16)
      .border({ width: 1, color: COLOR_HAIRLINE })

      // 4. Scenic Detour POI Card
      if (this.hasScenicPoi && this.poiName.length > 0) {
        Column({ space: 6 }) {
          Row({ space: 8 }) {
            Text('SCENIC DETOUR')
              .fontSize(11)
              .fontWeight(FontWeight.Bold)
              .fontColor(COLOR_ORANGE)
              .letterSpacing(1.2)
            Blank()
            if (this.poiDetourMinutes > 0) {
              Text(`+${this.poiDetourMinutes} min`)
                .fontSize(11)
                .fontWeight(FontWeight.Bold)
                .fontColor(COLOR_TEXT_PRIMARY)
                .padding({ left: 8, right: 8, top: 2, bottom: 2 })
                .backgroundColor(COLOR_ELEVATED)
                .borderRadius(6)
            }
          }
          .width('100%')

          Text(this.poiName)
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_TEXT_PRIMARY)
          if (this.poiLocation.length > 0) {
            Text(this.poiLocation)
              .fontSize(12)
              .fontColor(COLOR_MUTED)
          }
          if (this.poiPitch.length > 0) {
            Text(this.poiPitch)
              .fontSize(13)
              .fontColor(COLOR_TEXT_SECONDARY)
              .lineHeight(18)
          }
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
        .padding(16)
        .backgroundColor(COLOR_CARD)
        .borderRadius(16)
        .border({ width: 1, color: COLOR_HAIRLINE })
      }

      // 5. Proactive Self-Heal & Watchdog Controls
      Column({ space: 10 }) {
        Row({ space: 8 }) {
          Column({ space: 2 }) {
            Text('PROACTIVE SELF-HEAL WATCHDOG')
              .fontSize(11)
              .fontWeight(FontWeight.Bold)
              .fontColor(COLOR_HEAL_BLUE)
              .letterSpacing(1.2)
            Text(this.watchdogActive
              ? 'Active · WorkScheduler + Live Weather & Calendar'
              : 'Standby · Ready to monitor disruptions')
              .fontSize(12)
              .fontColor(this.watchdogActive ? COLOR_GREEN : COLOR_MUTED)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Button('Check', { type: ButtonType.Capsule })
            .height(30)
            .fontSize(11)
            .fontColor(COLOR_TEXT_PRIMARY)
            .backgroundColor(COLOR_ELEVATED)
            .border({ width: 1, color: COLOR_HAIRLINE })
            .padding({ left: 12, right: 12 })
            .enabled(!this.busy)
            .onClick((): void => {
              this.onCheckWatchdog();
            })
        }
        .width('100%')

        if (this.watchdogNote.length > 0) {
          Text(this.watchdogNote)
            .fontSize(11)
            .fontColor(COLOR_MUTED)
            .width('100%')
        }

        if (this.lastHealSummary.length > 0) {
          Column({ space: 4 }) {
            Text(this.alertBanner.length > 0 ? this.alertBanner : 'TRIP SELF-HEALED')
              .fontSize(12)
              .fontWeight(FontWeight.Bold)
              .fontColor(COLOR_TEXT_PRIMARY)
            Text(this.lastHealSummary)
              .fontSize(12)
              .fontColor(COLOR_TEXT_SECONDARY)
              .lineHeight(17)
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')
          .padding(12)
          .backgroundColor(COLOR_HEAL_BLUE_DIM)
          .borderRadius(10)
          .border({ width: 1, color: COLOR_HEAL_BLUE })
        }

        Row({ space: 8 }) {
          Button('Simulate Flight Delay (+2h)', { type: ButtonType.Capsule })
            .layoutWeight(1)
            .height(40)
            .fontSize(12)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_TEXT_PRIMARY)
            .backgroundColor(COLOR_HEAL_BLUE)
            .enabled(!this.busy)
            .onClick((): void => {
              this.onSimFlightDelay();
            })

          Button('Simulate Weather Alert', { type: ButtonType.Capsule })
            .layoutWeight(1)
            .height(40)
            .fontSize(12)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_TEXT_PRIMARY)
            .backgroundColor(COLOR_ELEVATED)
            .border({ width: 1, color: COLOR_HEAL_BLUE })
            .enabled(!this.busy)
            .onClick((): void => {
              this.onSimWeatherAlert();
            })
        }
        .width('100%')

        Button('Call SIXT Station Support', { type: ButtonType.Capsule })
          .width('100%')
          .height(36)
          .fontSize(12)
          .fontColor(COLOR_TEXT_SECONDARY)
          .backgroundColor(COLOR_SURFACE)
          .border({ width: 1, color: COLOR_HAIRLINE })
          .onClick((): void => {
            this.onCallStation();
          })
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')
      .padding(16)
      .backgroundColor(COLOR_CARD)
      .borderRadius(16)
      .border({ width: 1, color: COLOR_HAIRLINE })

      // 6. 2-Step Cancel Test Booking
      Column({ space: 10 }) {
        if (this.cancelArmed) {
          Text(`Cancellation fee preview: ${this.cancelFee.length > 0 ? this.cancelFee : '0.00 EUR'}. ` +
            'Confirm to release this test reservation and stop Watchdog & Live View.')
            .fontSize(12)
            .fontColor(COLOR_TEXT_PRIMARY)
            .width('100%')
            .padding(10)
            .backgroundColor(COLOR_DANGER_DIM)
            .borderRadius(10)
            .border({ width: 1, color: COLOR_DANGER })

          Row({ space: 10 }) {
            Button('Keep Booking', { type: ButtonType.Capsule })
              .layoutWeight(1)
              .height(40)
              .fontSize(13)
              .fontColor(COLOR_TEXT_PRIMARY)
              .backgroundColor(COLOR_ELEVATED)
              .border({ width: 1, color: COLOR_HAIRLINE })
              .enabled(!this.busy)
              .onClick((): void => {
                this.onCancelDisarm();
              })

            Button('Confirm Cancel', { type: ButtonType.Capsule })
              .layoutWeight(1)
              .height(40)
              .fontSize(13)
              .fontWeight(FontWeight.Bold)
              .fontColor(COLOR_TEXT_PRIMARY)
              .backgroundColor(COLOR_DANGER)
              .enabled(!this.busy)
              .onClick((): void => {
                this.onCancelTap();
              })
          }
          .width('100%')
        } else {
          Button('Cancel Test Booking (Step 1: Fee Preview)', { type: ButtonType.Capsule })
            .width('100%')
            .height(40)
            .fontSize(13)
            .fontColor(COLOR_DANGER)
            .backgroundColor(COLOR_OBSIDIAN)
            .border({ width: 1, color: COLOR_DANGER })
            .enabled(!this.busy)
            .onClick((): void => {
              this.onCancelTap();
            })
        }
      }
      .width('100%')
    }
    .width('100%')
  }
}
