// Visual Mock Profile Switcher & Realistic Camera Roll Preview for the SIXT overflow sheet (⋯).
// Strictly follows the SIXT dark automotive HUD palette and ArkTS strict typing rules.
import { ProfilePhoto, TripProfile, TripProfileService } from '../services/TripProfiles';
import {
  COLOR_CARD,
  COLOR_ELEVATED,
  COLOR_GREEN,
  COLOR_GREEN_DIM,
  COLOR_HAIRLINE,
  COLOR_MUTED,
  COLOR_OBSIDIAN,
  COLOR_ORANGE,
  COLOR_ORANGE_DIM,
  COLOR_TEXT_PRIMARY,
  COLOR_TEXT_SECONDARY
} from './Theme';

// ArkTS $rawfile() requires compile-time string literals, so map each demo photo basename
// explicitly to its rawfile Resource (mirrors OptionIcons.ets for $r()).
export function demoPhotoResource(name: string): Resource {
  switch (name) {
    case 'ski_decoy_coffee':
      return $rawfile('demo/ski_decoy_coffee.png');
    case 'ski_boarding_pass':
      return $rawfile('demo/ski_boarding_pass.png');
    case 'ski_decoy_gear':
      return $rawfile('demo/ski_decoy_gear.png');
    case 'ski_chalet_booking':
      return $rawfile('demo/ski_chalet_booking.png');
    case 'ski_trip_note':
      return $rawfile('demo/ski_trip_note.png');
    case 'como_decoy_espresso':
      return $rawfile('demo/como_decoy_espresso.png');
    case 'como_villa_booking':
      return $rawfile('demo/como_villa_booking.png');
    case 'como_decoy_dog':
      return $rawfile('demo/como_decoy_dog.png');
    case 'como_trip_note':
      return $rawfile('demo/como_trip_note.png');
    case 'ikea_decoy_boxes':
      return $rawfile('demo/ikea_decoy_boxes.png');
    case 'ikea_order':
      return $rawfile('demo/ikea_order.png');
    case 'ikea_decoy_pizza':
      return $rawfile('demo/ikea_decoy_pizza.png');
    case 'ikea_moving_note':
      return $rawfile('demo/ikea_moving_note.png');
    case 'family_decoy_suitcases':
      return $rawfile('demo/family_decoy_suitcases.png');
    case 'family_boarding_pass':
      return $rawfile('demo/family_boarding_pass.png');
    case 'family_decoy_gelato':
      return $rawfile('demo/family_decoy_gelato.png');
    case 'family_apartment_booking':
      return $rawfile('demo/family_apartment_booking.png');
    case 'family_packing_note':
      return $rawfile('demo/family_packing_note.png');
    case 'berlin_decoy_desk':
      return $rawfile('demo/berlin_decoy_desk.png');
    case 'berlin_train_ticket':
      return $rawfile('demo/berlin_train_ticket.png');
    case 'berlin_decoy_street':
      return $rawfile('demo/berlin_decoy_street.png');
    case 'berlin_hotel_booking':
      return $rawfile('demo/berlin_hotel_booking.png');
    default:
      return $r('app.media.sixt_car');
  }
}

@Component
export struct ProfileSwitcherSection {
  @Prop @Watch('onActiveProfileChanged') activeProfileId: string = '';
  @Prop savedGalleryIds: string[] = [];
  @Prop busy: boolean = false;

  onSelectProfile: (profile: TripProfile) => void = (_profile: TripProfile): void => {};
  onResaveActive: (profile: TripProfile) => void = (_profile: TripProfile): void => {};
  onSeedAll: () => void = (): void => {};
  onClear: () => void = (): void => {};
  onInspectPhoto: (photo: ProfilePhoto, profile: TripProfile) => void =
    (_photo: ProfilePhoto, _profile: TripProfile): void => {};

  @State inspectedProfileId: string = '';

  aboutToAppear(): void {
    if (this.activeProfileId.length > 0) {
      this.inspectedProfileId = this.activeProfileId;
      return;
    }
    const all: TripProfile[] = TripProfileService.all();
    if (all.length > 0) {
      this.inspectedProfileId = all[0].id;
    }
  }

  onActiveProfileChanged(): void {
    if (this.activeProfileId.length > 0) {
      this.inspectedProfileId = this.activeProfileId;
    }
  }

  private isSaved(profileId: string): boolean {
    return this.savedGalleryIds.includes(profileId);
  }

  private allSaved(): boolean {
    const all: TripProfile[] = TripProfileService.all();
    if (all.length === 0) {
      return false;
    }
    for (let i: number = 0; i < all.length; i++) {
      if (!this.savedGalleryIds.includes(all[i].id)) {
        return false;
      }
    }
    return true;
  }

  private totalGalleryPhotos(): number {
    const all: TripProfile[] = TripProfileService.all();
    let total: number = 0;
    for (let i: number = 0; i < all.length; i++) {
      total += all[i].gallery.length;
    }
    return total;
  }

  private currentPreviewProfile(): TripProfile | null {
    if (this.inspectedProfileId.length > 0) {
      const inspected: TripProfile | null = TripProfileService.byId(this.inspectedProfileId);
      if (inspected !== null) {
        return inspected;
      }
    }
    if (this.activeProfileId.length > 0) {
      const active: TripProfile | null = TripProfileService.byId(this.activeProfileId);
      if (active !== null) {
        return active;
      }
    }
    const all: TripProfile[] = TripProfileService.all();
    return all.length > 0 ? all[0] : null;
  }

  private previewProfileList(): TripProfile[] {
    const selected: TripProfile | null = this.currentPreviewProfile();
    return selected !== null ? [selected] : [];
  }

  private activeProfile(): TripProfile | null {
    if (this.activeProfileId.length === 0) {
      return null;
    }
    return TripProfileService.byId(this.activeProfileId);
  }

  private primaryThumbnail(profile: TripProfile): ProfilePhoto | null {
    for (let i: number = 0; i < profile.gallery.length; i++) {
      if (profile.gallery[i].isTripClue) {
        return profile.gallery[i];
      }
    }
    return profile.gallery.length > 0 ? profile.gallery[0] : null;
  }

  private summaryLine(profile: TripProfile): string {
    const clutterCount: number = profile.clutterEvents.length;
    const tripPhotos: number = profile.tripPhotoCount();
    const decoyPhotos: number = profile.decoyPhotoCount();
    const memCount: number = profile.memories.length;
    return `1 trip + ${clutterCount} clutter events · ${tripPhotos} OCR clues + ${decoyPhotos} gallery photos · ${memCount} AI memories`;
  }

  private galleryRows(photos: ProfilePhoto[]): ProfilePhoto[][] {
    const rows: ProfilePhoto[][] = [];
    for (let i: number = 0; i < photos.length; i += 3) {
      const row: ProfilePhoto[] = [];
      for (let j: number = i; j < i + 3 && j < photos.length; j++) {
        row.push(photos[j]);
      }
      rows.push(row);
    }
    return rows;
  }

  private emptySlots(rowLength: number): number[] {
    const slots: number[] = [];
    for (let i: number = rowLength; i < 3; i++) {
      slots.push(i);
    }
    return slots;
  }

  @Builder
  cameraRollTile(photo: ProfilePhoto, profile: TripProfile) {
    Stack({ alignContent: Alignment.TopEnd }) {
      Image(demoPhotoResource(photo.name))
        .width('100%')
        .height('100%')
        .objectFit(ImageFit.Cover)

      if (photo.isTripClue) {
        Row({ space: 4 }) {
          Column()
            .width(5)
            .height(5)
            .borderRadius(2.5)
            .backgroundColor(COLOR_ORANGE)
          Text('OCR')
            .fontSize(9)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_TEXT_PRIMARY)
            .letterSpacing(0.4)
        }
        .padding({ left: 5, right: 6, top: 2, bottom: 2 })
        .backgroundColor('#CC08090C')
        .borderRadius(8)
        .border({ width: 0.5, color: '#66FF5F00' })
        .margin({ top: 5, right: 5 })
      }
    }
    .layoutWeight(1)
    .aspectRatio(1)
    .backgroundColor(COLOR_OBSIDIAN)
    .borderRadius(10)
    .clip(true)
    .border({ width: 1, color: photo.isTripClue ? '#66FF5F00' : COLOR_HAIRLINE })
    .onClick((): void => {
      this.onInspectPhoto(photo, profile);
    })
  }

  @Builder
  selectedProfileCard(profile: TripProfile) {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Column({ space: 2 }) {
          Row({ space: 6 }) {
            Text(profile.name)
              .fontSize(15)
              .fontWeight(FontWeight.Bold)
              .fontColor(COLOR_TEXT_PRIMARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            if (this.activeProfileId === profile.id) {
              Text('ACTIVE')
                .fontSize(9)
                .fontWeight(FontWeight.Bold)
                .fontColor(COLOR_OBSIDIAN)
                .backgroundColor(COLOR_ORANGE)
                .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                .borderRadius(4)
            }
          }
          .alignItems(VerticalAlign.Center)

          Text(profile.tagline)
            .fontSize(12)
            .fontColor(COLOR_TEXT_SECONDARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        if (this.isSaved(profile.id)) {
          Row({ space: 4 }) {
            SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
              .fontSize(12)
              .fontColor([COLOR_GREEN])
            Text('Instant · Synced')
              .fontSize(10)
              .fontWeight(FontWeight.Medium)
              .fontColor(COLOR_GREEN)
          }
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .backgroundColor(COLOR_GREEN_DIM)
          .borderRadius(10)
        } else {
          Text('1st tap saves')
            .fontSize(10)
            .fontWeight(FontWeight.Medium)
            .fontColor(COLOR_MUTED)
            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
            .backgroundColor(COLOR_ELEVATED)
            .borderRadius(10)
            .border({ width: 1, color: COLOR_HAIRLINE })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)

      Text(this.summaryLine(profile))
        .fontSize(11)
        .fontColor(COLOR_MUTED)
        .lineHeight(15)
        .width('100%')

      Row() {
        Text('CAMERA ROLL PREVIEW')
          .fontSize(10)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_MUTED)
          .letterSpacing(0.8)
        Blank()
        Text('Tap photo to inspect')
          .fontSize(10)
          .fontColor(COLOR_MUTED)
      }
      .width('100%')
      .margin({ top: 2 })

      Column({ space: 8 }) {
        ForEach(this.galleryRows(profile.gallery), (row: ProfilePhoto[], rowIdx: number) => {
          Row({ space: 8 }) {
            ForEach(row, (photo: ProfilePhoto) => {
              this.cameraRollTile(photo, profile)
            }, (photo: ProfilePhoto): string => `${profile.id}-${photo.name}`)
            ForEach(this.emptySlots(row.length), (_slot: number) => {
              Column()
                .layoutWeight(1)
                .aspectRatio(1)
            }, (slot: number): string => `${profile.id}-empty-${rowIdx}-${slot}`)
          }
          .width('100%')
        }, (row: ProfilePhoto[], rowIdx: number): string => `${profile.id}-row-${rowIdx}-${row.length}`)
      }
      .width('100%')

      if (this.activeProfileId !== profile.id) {
        Button(this.isSaved(profile.id) ? `Switch to ${profile.shortName} (instant)` : `Load ${profile.shortName} profile`,
          { type: ButtonType.Capsule })
          .width('100%')
          .height(38)
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_TEXT_PRIMARY)
          .backgroundColor(COLOR_ORANGE)
          .enabled(!this.busy)
          .opacity(this.busy ? 0.5 : 1)
          .margin({ top: 2 })
          .onClick((): void => {
            this.onSelectProfile(profile);
          })
      }
    }
    .width('100%')
    .padding(14)
    .backgroundColor(COLOR_CARD)
    .borderRadius(16)
    .border({ width: 1, color: this.activeProfileId === profile.id ? COLOR_ORANGE : COLOR_HAIRLINE })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  scenarioRow(profile: TripProfile) {
    Row({ space: 10 }) {
      if (this.primaryThumbnail(profile) !== null) {
        Image(demoPhotoResource((this.primaryThumbnail(profile) as ProfilePhoto).name))
          .width(48)
          .height(48)
          .borderRadius(10)
          .objectFit(ImageFit.Cover)
          .backgroundColor(COLOR_OBSIDIAN)
          .border({ width: 1, color: COLOR_HAIRLINE })
          .onClick((): void => {
            this.inspectedProfileId = profile.id;
          })
      } else {
        Column()
          .width(48)
          .height(48)
          .borderRadius(10)
          .backgroundColor(COLOR_OBSIDIAN)
          .border({ width: 1, color: COLOR_HAIRLINE })
      }

      Column({ space: 3 }) {
        Row({ space: 6 }) {
          Text(profile.name)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(COLOR_TEXT_PRIMARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)

          if (this.isSaved(profile.id)) {
            Text('Instant')
              .fontSize(10)
              .fontWeight(FontWeight.Bold)
              .fontColor(COLOR_GREEN)
              .backgroundColor(COLOR_GREEN_DIM)
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .borderRadius(6)
          } else {
            Text('Save')
              .fontSize(10)
              .fontWeight(FontWeight.Medium)
              .fontColor(COLOR_MUTED)
              .backgroundColor(COLOR_CARD)
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .borderRadius(6)
              .border({ width: 1, color: COLOR_HAIRLINE })
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Text(profile.tagline)
          .fontSize(11)
          .fontColor(COLOR_MUTED)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Row({ space: 6 }) {
        Text(this.inspectedProfileId === profile.id ? 'Viewing' : 'Inspect')
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.inspectedProfileId === profile.id ? COLOR_TEXT_PRIMARY : COLOR_MUTED)
          .padding({ left: 8, right: 8, top: 6, bottom: 6 })
          .backgroundColor(COLOR_CARD)
          .borderRadius(12)
          .border({ width: 1, color: this.inspectedProfileId === profile.id ? COLOR_TEXT_SECONDARY : COLOR_HAIRLINE })
          .onClick((): void => {
            this.inspectedProfileId = profile.id;
          })

        if (this.activeProfileId === profile.id) {
          SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
            .fontSize(22)
            .fontColor([COLOR_ORANGE])
        } else {
          Text('Switch')
            .fontSize(11)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_ORANGE)
            .padding({ left: 10, right: 10, top: 6, bottom: 6 })
            .backgroundColor(COLOR_ORANGE_DIM)
            .borderRadius(12)
            .opacity(this.busy ? 0.5 : 1)
            .onClick((): void => {
              if (!this.busy) {
                this.inspectedProfileId = profile.id;
                this.onSelectProfile(profile);
              }
            })
        }
      }
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding(10)
    .backgroundColor(COLOR_ELEVATED)
    .borderRadius(14)
    .border({
      width: 1,
      color: this.activeProfileId === profile.id
        ? COLOR_ORANGE
        : (this.inspectedProfileId === profile.id ? COLOR_TEXT_SECONDARY : COLOR_HAIRLINE)
    })
    .alignItems(VerticalAlign.Center)
    .onClick((): void => {
      this.inspectedProfileId = profile.id;
    })
  }

  build() {
    Column({ space: 12 }) {
      // 1. 1-Tap Quick-Switch Pill Strip
      Scroll() {
        Row({ space: 8 }) {
          ForEach(TripProfileService.all(), (profile: TripProfile) => {
            Row({ space: 6 }) {
              if (this.isSaved(profile.id)) {
                Column()
                  .width(6)
                  .height(6)
                  .borderRadius(3)
                  .backgroundColor(this.activeProfileId === profile.id ? COLOR_TEXT_PRIMARY : COLOR_GREEN)
              }
              Text(profile.shortName)
                .fontSize(13)
                .fontWeight(this.activeProfileId === profile.id ? FontWeight.Bold : FontWeight.Medium)
                .fontColor(COLOR_TEXT_PRIMARY)
            }
            .height(34)
            .padding({ left: 13, right: 13 })
            .borderRadius(17)
            .backgroundColor(this.activeProfileId === profile.id ? COLOR_ORANGE : COLOR_ELEVATED)
            .border({
              width: 1,
              color: this.activeProfileId === profile.id ? COLOR_ORANGE : COLOR_HAIRLINE
            })
            .opacity(this.busy ? 0.55 : 1)
            .alignItems(VerticalAlign.Center)
            .onClick((): void => {
              if (!this.busy) {
                this.inspectedProfileId = profile.id;
                this.onSelectProfile(profile);
              }
            })
          }, (profile: TripProfile): string =>
            `pill-${profile.id}-${this.activeProfileId === profile.id ? '1' : '0'}-` +
            `${this.isSaved(profile.id) ? 's' : 'u'}-${this.busy ? 'b' : 'r'}`)

          if (this.activeProfileId.length > 0) {
            Row() {
              Text('Off')
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor(COLOR_TEXT_SECONDARY)
            }
            .height(34)
            .padding({ left: 13, right: 13 })
            .borderRadius(17)
            .backgroundColor(COLOR_CARD)
            .border({ width: 1, color: COLOR_HAIRLINE })
            .opacity(this.busy ? 0.55 : 1)
            .alignItems(VerticalAlign.Center)
            .onClick((): void => {
              if (!this.busy) {
                this.onClear();
              }
            })
          }
        }
        .padding({ right: 4 })
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .width('100%')

      // 2. Active / Selected Profile Visual Card + 3-Column Camera Roll Preview
      ForEach(this.previewProfileList(), (profile: TripProfile) => {
        this.selectedProfileCard(profile)
      }, (profile: TripProfile): string =>
        `preview-${profile.id}-${this.activeProfileId === profile.id ? 'a' : 'i'}-` +
        `${this.isSaved(profile.id) ? 's' : 'u'}-${this.busy ? 'b' : 'r'}`)

      // 3. Compact Profile List (browse all 5 scenarios)
      Column({ space: 8 }) {
        ForEach(TripProfileService.all(), (profile: TripProfile) => {
          this.scenarioRow(profile)
        }, (profile: TripProfile): string =>
          `row-${profile.id}-${this.activeProfileId === profile.id ? 'a' : 'i'}-` +
          `${this.inspectedProfileId === profile.id ? 'v' : 'n'}-` +
          `${this.isSaved(profile.id) ? 's' : 'u'}-${this.busy ? 'b' : 'r'}`)
      }
      .width('100%')

      // 4. One-Tap Demo Prep Controls
      Button({ type: ButtonType.Capsule }) {
        Row({ space: 8 }) {
          SymbolGlyph(this.allSaved() ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.plus_circle'))
            .fontSize(16)
            .fontColor([this.allSaved() ? COLOR_GREEN : COLOR_ORANGE])
          Text(this.allSaved()
            ? 'Re-seed all 5 galleries'
            : `Seed all 5 galleries (1 dialog · ${this.totalGalleryPhotos()} photos)`)
            .fontSize(13)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.allSaved() ? COLOR_TEXT_SECONDARY : COLOR_ORANGE)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(VerticalAlign.Center)
      }
      .width('100%')
      .height(42)
      .backgroundColor(this.allSaved() ? COLOR_ELEVATED : COLOR_ORANGE_DIM)
      .border({ width: 1, color: this.allSaved() ? COLOR_HAIRLINE : COLOR_ORANGE })
      .enabled(!this.busy)
      .opacity(this.busy ? 0.5 : 1)
      .onClick((): void => {
        this.onSeedAll();
      })

      if (this.activeProfile() !== null) {
        Row({ space: 8 }) {
          Button('Re-save to Gallery', { type: ButtonType.Capsule })
            .layoutWeight(1)
            .height(40)
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(COLOR_TEXT_PRIMARY)
            .backgroundColor(COLOR_ELEVATED)
            .border({ width: 1, color: COLOR_HAIRLINE })
            .enabled(!this.busy)
            .opacity(this.busy ? 0.5 : 1)
            .onClick((): void => {
              const current: TripProfile | null = this.activeProfile();
              if (current !== null) {
                this.onResaveActive(current);
              }
            })

          Button('Clear profile', { type: ButtonType.Capsule })
            .layoutWeight(1)
            .height(40)
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(COLOR_TEXT_SECONDARY)
            .backgroundColor(COLOR_CARD)
            .border({ width: 1, color: COLOR_HAIRLINE })
            .enabled(!this.busy)
            .opacity(this.busy ? 0.5 : 1)
            .onClick((): void => {
              this.onClear();
            })
        }
        .width('100%')
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
