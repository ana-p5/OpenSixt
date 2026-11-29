import { TripApi } from '../common/TripApi';
import { CarSearchRequest, CarSearchResponse, VehicleOffer } from '../common/Types';
import {
  COLOR_CARD,
  COLOR_ELEVATED,
  COLOR_GREEN,
  COLOR_GREEN_DIM,
  COLOR_HAIRLINE,
  COLOR_MUTED,
  COLOR_OBSIDIAN,
  COLOR_ORANGE,
  COLOR_SURFACE,
  COLOR_TEXT_PRIMARY,
  COLOR_TEXT_SECONDARY,
  formatMoney
} from './Theme';

// Direct SIXT Fleet Browser backed by POST /v1/cars/search.
// Uses strict ArkTS and falls back cleanly to $r('app.media.sixt_car') on 404 image errors.
@Component
export struct CarBrowseSheet {
  @Prop backendUrl: string = '';
  @Prop fastMock: boolean = false;

  onClose: () => void = (): void => {};

  @State pickupLocation: string = '';
  @State filterAutomatic: boolean = true;
  @State filterEvOnly: boolean = false;
  @State filterSuv: boolean = false;

  @State loading: boolean = false;
  @State errorMessage: string = '';
  @State offers: VehicleOffer[] = [];
  @State stationLabel: string = '';
  @State modeLabel: string = '';
  @State totalOffers: number = 0;
  @State currentPage: number = 1;
  @State hasMore: boolean = false;
  @State offerMatrixId: string = '';
  @State failedImageIds: string[] = [];

  aboutToAppear(): void {
    if (this.pickupLocation.trim().length > 0) {
      this.runSearch(1, false);
    }
  }

  private buildRequest(page: number, append: boolean): CarSearchRequest {
    const groups: string[] = this.filterSuv ? ['SUV', 'MIDSIZE_SUV', 'LUXURY_SUV'] : [];
    return {
      pickup_location: this.pickupLocation.trim(),
      return_location: '',
      pickup_date: '',
      return_date: '',
      pickup_time: '',
      return_time: '',
      vehicle_type: 1,
      transmission: this.filterAutomatic ? 'automatic' : '',
      electric_only: this.filterEvOnly,
      has_navigation: false,
      min_passengers: 0,
      min_bags: 0,
      car_group_types: groups,
      max_price: 0,
      sort: 'price_asc',
      driver_age: 0,
      language: '',
      page: page,
      offer_matrix_id: append ? this.offerMatrixId : '',
      fast_mock: this.fastMock
    };
  }

  private async runSearch(page: number, append: boolean): Promise<void> {
    if (this.loading) {
      return;
    }
    if (this.backendUrl.trim().length === 0) {
      this.errorMessage = 'Set a backend URL in Settings to browse the SIXT fleet.';
      return;
    }
    if (this.pickupLocation.trim().length === 0) {
      this.errorMessage = 'Enter a pickup station to search.';
      return;
    }
    this.loading = true;
    this.errorMessage = '';
    if (!append) {
      this.failedImageIds = [];
    }
    try {
      const api: TripApi = new TripApi(this.backendUrl);
      const resp: CarSearchResponse = await api.searchCars(this.buildRequest(page, append));
      this.stationLabel = resp.pickup_station;
      this.modeLabel = resp.mode;
      this.totalOffers = resp.total_offers;
      this.currentPage = resp.page;
      this.hasMore = resp.has_more;
      this.offerMatrixId = resp.offer_matrix_id;
      this.offers = append ? this.offers.concat(resp.offers) : resp.offers;
    } catch (err) {
      this.errorMessage = `Fleet search failed: ${(err as Error).message}`;
    } finally {
      this.loading = false;
    }
  }

  private markImageFailed(offerId: string): void {
    if (!this.failedImageIds.includes(offerId)) {
      this.failedImageIds = this.failedImageIds.concat([offerId]);
    }
  }

  @Builder
  filterPill(label: string, active: boolean, onTap: () => void) {
    Button(label, { type: ButtonType.Capsule })
      .height(32)
      .fontSize(12)
      .fontWeight(active ? FontWeight.Bold : FontWeight.Medium)
      .fontColor(active ? COLOR_OBSIDIAN : COLOR_TEXT_PRIMARY)
      .backgroundColor(active ? COLOR_ORANGE : COLOR_ELEVATED)
      .border({ width: 1, color: active ? COLOR_ORANGE : COLOR_HAIRLINE })
      .padding({ left: 12, right: 12 })
      .onClick(onTap)
  }

  @Builder
  offerRow(offer: VehicleOffer) {
    Row({ space: 12 }) {
      if (!this.failedImageIds.includes(offer.offer_id) && offer.image_url.length > 0) {
        Image(offer.image_url)
          .alt($r('app.media.sixt_car'))
          .width(96)
          .height(64)
          .objectFit(ImageFit.Contain)
          .onError((): void => {
            this.markImageFailed(offer.offer_id);
          })
      } else {
        Image($r('app.media.sixt_car'))
          .width(96)
          .height(64)
          .objectFit(ImageFit.Contain)
      }

      Column({ space: 3 }) {
        Row({ space: 6 }) {
          Text(offer.title)
            .fontSize(14)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_TEXT_PRIMARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          if (offer.is_electric) {
            Text('EV')
              .fontSize(10)
              .fontWeight(FontWeight.Bold)
              .fontColor(COLOR_GREEN)
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .backgroundColor(COLOR_GREEN_DIM)
              .borderRadius(4)
          }
        }
        .width('100%')

        Text(`${offer.subtitle} · ${offer.passengers} seats · ${offer.bags} bags`)
          .fontSize(11)
          .fontColor(COLOR_MUTED)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })

        Text(formatMoney(offer.base_price, offer.currency))
          .fontSize(15)
          .fontWeight(FontWeight.Bolder)
          .fontColor(COLOR_ORANGE)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
    .padding(12)
    .backgroundColor(COLOR_SURFACE)
    .borderRadius(12)
    .border({ width: 1, color: COLOR_HAIRLINE })
  }

  build() {
    Column({ space: 12 }) {
      Row({ space: 8 }) {
        Column({ space: 2 }) {
          Text('DIRECT FLEET BROWSE')
            .fontSize(11)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_ORANGE)
            .letterSpacing(1.2)
          Text(this.stationLabel.length > 0
            ? `${this.stationLabel} · ${this.totalOffers} offer(s)`
            : 'POST /v1/cars/search')
            .fontSize(12)
            .fontColor(COLOR_MUTED)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        if (this.modeLabel === 'fast_mock') {
          Text('MOCK DATA')
            .fontSize(10)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_OBSIDIAN)
            .backgroundColor(COLOR_ORANGE)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .borderRadius(4)
        }

        Text('Hide')
          .fontSize(12)
          .fontColor(COLOR_MUTED)
          .padding({ left: 6, right: 4, top: 4, bottom: 4 })
          .onClick((): void => {
            this.onClose();
          })
      }
      .width('100%')

      // Location + Search trigger
      Row({ space: 8 }) {
        TextInput({ text: this.pickupLocation, placeholder: 'Pickup station or airport' })
          .layoutWeight(1)
          .height(38)
          .fontSize(13)
          .fontColor(COLOR_TEXT_PRIMARY)
          .placeholderColor(COLOR_MUTED)
          .backgroundColor(COLOR_OBSIDIAN)
          .border({ width: 1, color: COLOR_HAIRLINE })
          .borderRadius(19)
          .padding({ left: 12, right: 12 })
          .onChange((val: string): void => {
            this.pickupLocation = val;
          })
          .onSubmit((): void => {
            this.runSearch(1, false);
          })

        Button(this.loading ? '…' : 'Search', { type: ButtonType.Capsule })
          .height(38)
          .fontSize(12)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_TEXT_PRIMARY)
          .backgroundColor(COLOR_ORANGE)
          .padding({ left: 14, right: 14 })
          .enabled(!this.loading)
          .onClick((): void => {
            this.runSearch(1, false);
          })
      }
      .width('100%')

      // Quick filter pills
      Row({ space: 8 }) {
        this.filterPill('Automatic', this.filterAutomatic, (): void => {
          this.filterAutomatic = !this.filterAutomatic;
          this.runSearch(1, false);
        })
        this.filterPill('EV only', this.filterEvOnly, (): void => {
          this.filterEvOnly = !this.filterEvOnly;
          this.runSearch(1, false);
        })
        this.filterPill('SUV', this.filterSuv, (): void => {
          this.filterSuv = !this.filterSuv;
          this.runSearch(1, false);
        })
      }
      .width('100%')

      if (this.errorMessage.length > 0) {
        Text(this.errorMessage)
          .fontSize(12)
          .fontColor(COLOR_ORANGE)
          .width('100%')
      } else if (this.loading && this.offers.length === 0) {
        Text('Querying SIXT fleet…')
          .fontSize(12)
          .fontColor(COLOR_MUTED)
          .width('100%')
      } else if (this.offers.length === 0) {
        Text(this.pickupLocation.trim().length === 0
          ? 'Enter a pickup station and tap Search.'
          : 'No matching cars found for those filters.')
          .fontSize(12)
          .fontColor(COLOR_MUTED)
          .width('100%')
      } else {
        Column({ space: 8 }) {
          ForEach(this.offers, (offer: VehicleOffer) => {
            this.offerRow(offer)
          }, (offer: VehicleOffer, index: number): string => `${offer.offer_id}_${index}`)
        }
        .width('100%')

        if (this.hasMore) {
          Button(this.loading ? 'Loading…' : 'Load more offers', { type: ButtonType.Capsule })
            .width('100%')
            .height(36)
            .fontSize(12)
            .fontColor(COLOR_TEXT_SECONDARY)
            .backgroundColor(COLOR_ELEVATED)
            .border({ width: 1, color: COLOR_HAIRLINE })
            .enabled(!this.loading)
            .onClick((): void => {
              this.runSearch(this.currentPage + 1, true);
            })
        }
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(16)
    .backgroundColor(COLOR_CARD)
    .borderRadius(16)
    .border({ width: 1, color: COLOR_HAIRLINE })
  }
}
