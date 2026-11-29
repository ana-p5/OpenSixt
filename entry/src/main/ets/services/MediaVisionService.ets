import { common } from '@kit.AbilityKit';
import { dataSharePredicates } from '@kit.ArkData';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { textRecognition } from '@kit.CoreVisionKit';
import { image } from '@kit.ImageKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { PhotoInput } from '../common/Types';
import { ContextResult } from './ContextResult';
import { p2Error, p2Info, p2Warn } from './P2Log';
import { TripProfile } from './TripProfiles';

const TAG: string = 'MediaVision';

const DAY_MS: number = 24 * 60 * 60 * 1000;
// "Plan my trip" photo search: photos added or taken in the last 14 days, newest first,
// at most 50 per tap. Only their text is read, on this phone.
export const LIBRARY_SCAN_DAYS: number = 14;
export const LIBRARY_SCAN_MAX_PHOTOS: number = 50;
// The on-device AI prompt holds 3000 characters, so only the strongest trip photos go in.
const LIBRARY_KEEP_PHOTOS: number = 3;
const LIBRARY_KEEP_CHARS: number = 600;
// Large camera photos are decoded at most this big for text reading (speed).
const OCR_MAX_SIDE_PX: number = 2048;
// Words that mark a photo's text as trip-related (English + German).
const TRIP_WORDS: RegExp = new RegExp(
  '\\b(boarding|flight|gate|seat|departure|arrival|terminal|booking|reservation|confirmation|itinerary|' +
    'check-?in|check-?out|hotel|chalet|villa|apartment|airbnb|guests?|ski|lift ?pass|rental|ticket|train|' +
    'cargo|moving|pick-?up|order|' +
    'flug|abflug|ankunft|buchung|reservierung|bestätigung|gäste|unterkunft)\\b', 'gi');
const FLIGHT_NUMBER: RegExp = new RegExp('\\b[A-Z]{2}\\s?\\d{2,4}\\b', 'g');
const NON_ALPHANUMERIC: RegExp = new RegExp('[^A-Z0-9]', 'g');

// Result of the full-library photo search, for logs and the UI.
export class LibraryScanReport {
  failed: boolean = false;
  scanned: number = 0; // photos whose text was read
  matched: number = 0; // of those, photos with trip text
  kept: number = 0; // passed on to the needs extraction
  skippedDemo: number = 0; // demo screenshots of another (or no) test profile
  durationMs: number = 0;
}

class TripPhotoText {
  text: string;
  hits: number;
  order: number; // 0 = newest

  constructor(text: string, hits: number, order: number) {
    this.text = text;
    this.hits = hits;
    this.order = order;
  }
}

// Test-profile screenshots (banner "DEMO DATA ... PROFILE <ID>") only count while that profile is
// loaded, so leftovers of other profiles in the gallery do not mix into the trip.
export function isOtherDemo(text: string, activeTag: string): boolean {
  const flat: string = text.toUpperCase().replace(NON_ALPHANUMERIC, '');
  if (!flat.includes('DEMODATA')) {
    return false;
  }
  return activeTag.length === 0 || !flat.includes(`PROFILE${activeTag}`);
}

// Number of trip words in a photo's text; 0 means not a trip photo. Flight numbers only add weight.
export function tripHits(text: string): number {
  const words: RegExpMatchArray | null = text.match(TRIP_WORDS);
  if (words === null) {
    return 0;
  }
  const flights: RegExpMatchArray | null = text.match(FLIGHT_NUMBER);
  return words.length + (flights !== null ? flights.length : 0);
}

function extractFilename(uri: string, index: number): string {
  const slashIdx: number = uri.lastIndexOf('/');
  if (slashIdx >= 0 && slashIdx + 1 < uri.length) {
    return uri.substring(slashIdx + 1);
  }
  return `photo_${index + 1}.jpg`;
}

// On-device photo picking (@kit.MediaLibraryKit PhotoViewPicker) and local OCR
// (@kit.CoreVisionKit textRecognition). Photos never leave the device (image_b64 is always '').
export class MediaVisionService {
  private static scannedPhotos: PhotoInput[] = [];
  // Text of the trip photos found by the last full-library or profile-bundle search.
  private static libraryTexts: string[] = [];
  // In-memory OCR cache keyed by photo URI or rawfile cache key so repeated taps/profile
  // switches avoid re-running CoreVisionKit OCR on unchanged images.
  private static ocrCache: Map<string, string> = new Map<string, string>();

  // Handoff contract method: opens permissionless PhotoViewPicker for 1 image,
  // runs on-device OCR at full clarity, and keeps raw image bytes on-device.
  static async pickAndScanPhoto(): Promise<PhotoInput | null> {
    const res: ContextResult<PhotoInput[]> = await MediaVisionService.pickAndScanPhotos(1);
    if (res.value.length === 0) {
      return null;
    }
    return res.value[0];
  }

  // Picks up to `maxCount` images via PhotoViewPicker and runs on-device OCR locally.
  static async pickAndScanPhotos(maxCount: number = 3): Promise<ContextResult<PhotoInput[]>> {
    return MediaVisionService.selectAndScan(MediaVisionService.pickerOptions(maxCount));
  }

  private static pickerOptions(maxCount: number): photoAccessHelper.PhotoSelectOptions {
    const options: photoAccessHelper.PhotoSelectOptions = new photoAccessHelper.PhotoSelectOptions();
    options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
    options.maxSelectNumber = Math.max(1, maxCount);
    return options;
  }

  private static async selectAndScan(
    options: photoAccessHelper.PhotoSelectOptions
  ): Promise<ContextResult<PhotoInput[]>> {
    try {
      const picker: photoAccessHelper.PhotoViewPicker = new photoAccessHelper.PhotoViewPicker();
      const selectResult: photoAccessHelper.PhotoSelectResult = await picker.select(options);
      const uris: string[] = selectResult.photoUris;
      if (uris.length === 0) {
        p2Info(TAG, 'PhotoViewPicker cancelled or returned 0 URIs');
        return new ContextResult<PhotoInput[]>([], false, 'no photo selected');
      }

      const newlyScanned: PhotoInput[] = [];
      for (let i: number = 0; i < uris.length; i++) {
        const scanned: PhotoInput | null = await MediaVisionService.processPhotoUri(uris[i], i);
        if (scanned !== null) {
          newlyScanned.push(scanned);
          MediaVisionService.scannedPhotos.push(scanned);
        }
      }

      p2Info(TAG, `pickAndScanPhotos processed ${newlyScanned.length}/${uris.length} photo(s)`);
      return new ContextResult<PhotoInput[]>(
        newlyScanned,
        false,
        `${newlyScanned.length} photo(s) scanned on-device`
      );
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Error(TAG, `pickAndScanPhotos failed: code=${bizErr.code} msg=${bizErr.message}`);
      return new ContextResult<PhotoInput[]>(
        [],
        true,
        `fallback: picker/OCR unavailable (${bizErr.code ?? -1})`
      );
    }
  }

  private static async processPhotoUri(uri: string, index: number): Promise<PhotoInput | null> {
    let file: fileIo.File | null = null;
    let imageSource: image.ImageSource | null = null;
    let pixelMap: image.PixelMap | null = null;

    try {
      file = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
      imageSource = image.createImageSource(file.fd);
      pixelMap = await imageSource.createPixelMap();

      // Run full-clarity on-device OCR. Photos never leave the device (PrivacyFirewall
      // always sends photos: []), so skip JPEG re-packing and Base64 encoding.
      const ocrText: string = await MediaVisionService.runLocalOcr(pixelMap);

      const filename: string = extractFilename(uri, index);
      p2Info(TAG, `scanned "${filename}" locally: ocrChars=${ocrText.length} (image kept on-device)`);
      return {
        filename: filename,
        image_b64: '',
        ocr_text: ocrText,
        captured_iso: new Date().toISOString()
      };
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Error(TAG, `processPhotoUri failed for ${uri}: code=${bizErr.code} msg=${bizErr.message}`);
      return null;
    } finally {
      if (pixelMap !== null) {
        try {
          await pixelMap.release();
        } catch (_e) {
          // Ignore cleanup errors.
        }
      }
      if (imageSource !== null) {
        try {
          await imageSource.release();
        } catch (_e) {
          // Ignore cleanup errors.
        }
      }
      if (file !== null) {
        try {
          fileIo.closeSync(file);
        } catch (_e) {
          // Ignore cleanup errors.
        }
      }
    }
  }

  // Full-library photo search (needs ohos.permission.READ_IMAGEVIDEO): reads the text of the newest
  // photos from the last 14 days on this phone and keeps the strongest trip photos' text.
  // Nothing leaves the phone here; photos that are not trip-related are dropped right away.
  // activeDemoTag: marker of the loaded test profile ('' = none, so all demo screenshots are skipped).
  static async scanRecentLibrary(ctx: common.Context, activeDemoTag: string = ''): Promise<LibraryScanReport> {
    const report: LibraryScanReport = new LibraryScanReport();
    const started: number = Date.now();
    MediaVisionService.libraryTexts = [];
    let helper: photoAccessHelper.PhotoAccessHelper | null = null;
    let fetchResult: photoAccessHelper.FetchResult<photoAccessHelper.PhotoAsset> | null = null;
    let ocrReady: boolean = false;
    try {
      helper = photoAccessHelper.getPhotoAccessHelper(ctx);
      const since: number = Date.now() - LIBRARY_SCAN_DAYS * DAY_MS;
      const predicates: dataSharePredicates.DataSharePredicates = new dataSharePredicates.DataSharePredicates();
      predicates.equalTo(photoAccessHelper.PhotoKeys.PHOTO_TYPE, photoAccessHelper.PhotoType.IMAGE)
        .and()
        .beginWrap()
        .greaterThanOrEqualTo(photoAccessHelper.PhotoKeys.DATE_ADDED_MS, since)
        .or()
        .greaterThanOrEqualTo(photoAccessHelper.PhotoKeys.DATE_TAKEN_MS, since)
        .endWrap()
        .orderByDesc(photoAccessHelper.PhotoKeys.DATE_ADDED_MS);
      const fetchOptions: photoAccessHelper.FetchOptions = { fetchColumns: [], predicates: predicates };
      fetchResult = await helper.getAssets(fetchOptions);
      const total: number = Math.min(fetchResult.getCount(), LIBRARY_SCAN_MAX_PHOTOS);

      const found: TripPhotoText[] = [];
      for (let i: number = 0; i < total; i++) {
        const asset: photoAccessHelper.PhotoAsset = await fetchResult.getObjectByPosition(i);
        let text: string;
        const cached: string | undefined = MediaVisionService.ocrCache.get(asset.uri);
        if (cached !== undefined) {
          text = cached;
        } else {
          if (!ocrReady) {
            ocrReady = await textRecognition.init();
            if (!ocrReady) {
              throw new Error('on-device text recognition did not start');
            }
          }
          text = await MediaVisionService.readText(asset.uri);
        }
        report.scanned += 1;
        if (isOtherDemo(text, activeDemoTag)) {
          report.skippedDemo += 1;
          continue;
        }
        const hits: number = tripHits(text);
        if (hits > 0) {
          found.push(new TripPhotoText(text, hits, i));
        }
      }
      report.matched = found.length;
      found.sort((a: TripPhotoText, b: TripPhotoText): number => b.hits !== a.hits ? b.hits - a.hits : a.order - b.order);
      for (let i: number = 0; i < found.length && i < LIBRARY_KEEP_PHOTOS; i++) {
        MediaVisionService.libraryTexts.push(found[i].text.substring(0, LIBRARY_KEEP_CHARS));
      }
      report.kept = MediaVisionService.libraryTexts.length;
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      report.failed = true;
      p2Error(TAG, `library scan failed: code=${bizErr.code ?? -1} msg=${bizErr.message}`);
    } finally {
      if (ocrReady) {
        try {
          await textRecognition.release();
        } catch (_e) {
          // Ignore release errors.
        }
      }
      if (fetchResult !== null) {
        try {
          fetchResult.close();
        } catch (_e) {
          // Ignore cleanup errors.
        }
      }
      if (helper !== null) {
        try {
          await helper.release();
        } catch (_e) {
          // Ignore release errors.
        }
      }
    }
    report.durationMs = Date.now() - started;
    p2Info(TAG, `library scan (${LIBRARY_SCAN_DAYS} d): read ${report.scanned}, trip ${report.matched}, ` +
      `kept ${report.kept}, other demo ${report.skippedDemo}, ${report.durationMs} ms${report.failed ? ' (failed)' : ''}`);
    return report;
  }

  // Demo-bundle fallback: runs REAL on-device @kit.CoreVisionKit textRecognition over the active
  // mock profile's bundled rawfile photos (travel screenshots + decoys) through the exact same
  // isOtherDemo + tripHits + top-3 filter and OCR cache when READ_IMAGEVIDEO is unavailable or empty.
  static async scanProfileBundle(ctx: common.Context, profile: TripProfile): Promise<LibraryScanReport> {
    const report: LibraryScanReport = new LibraryScanReport();
    const started: number = Date.now();
    MediaVisionService.libraryTexts = [];
    const activeDemoTag: string = profile.tag();
    let ocrReady: boolean = false;
    try {
      const found: TripPhotoText[] = [];
      for (let i: number = 0; i < profile.gallery.length; i++) {
        const rawPath: string = profile.gallery[i].rawfilePath();
        const cacheKey: string = `rawfile:${rawPath}`;
        let text: string;
        const cached: string | undefined = MediaVisionService.ocrCache.get(cacheKey);
        if (cached !== undefined) {
          text = cached;
        } else {
          if (!ocrReady) {
            ocrReady = await textRecognition.init();
            if (!ocrReady) {
              throw new Error('on-device text recognition did not start');
            }
          }
          text = await MediaVisionService.readRawfileText(ctx, rawPath, cacheKey);
        }
        report.scanned += 1;
        if (isOtherDemo(text, activeDemoTag)) {
          report.skippedDemo += 1;
          continue;
        }
        const hits: number = tripHits(text);
        if (hits > 0) {
          found.push(new TripPhotoText(text, hits, i));
        }
      }
      report.matched = found.length;
      found.sort((a: TripPhotoText, b: TripPhotoText): number => b.hits !== a.hits ? b.hits - a.hits : a.order - b.order);
      for (let i: number = 0; i < found.length && i < LIBRARY_KEEP_PHOTOS; i++) {
        MediaVisionService.libraryTexts.push(found[i].text.substring(0, LIBRARY_KEEP_CHARS));
      }
      report.kept = MediaVisionService.libraryTexts.length;
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      report.failed = true;
      p2Error(TAG, `demo-bundle OCR (${profile.id}) failed: code=${bizErr.code ?? -1} msg=${bizErr.message}`);
    } finally {
      if (ocrReady) {
        try {
          await textRecognition.release();
        } catch (_e) {
          // Ignore release errors.
        }
      }
    }
    report.durationMs = Date.now() - started;
    p2Info(TAG, `demo-bundle OCR (${profile.id}): read ${report.scanned}, trip ${report.matched}, ` +
      `kept ${report.kept}, other demo ${report.skippedDemo}, ${report.durationMs} ms${report.failed ? ' (failed)' : ''}`);
    return report;
  }

  // Text of one bundled rawfile photo; text recognition must already be initialised. '' if unreadable.
  private static async readRawfileText(ctx: common.Context, rawPath: string, cacheKey: string): Promise<string> {
    let imageSource: image.ImageSource | null = null;
    let pixelMap: image.PixelMap | null = null;
    try {
      const bytes: Uint8Array = await ctx.resourceManager.getRawFileContent(rawPath);
      const buffer: ArrayBuffer = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
      imageSource = image.createImageSource(buffer);
      const info: image.ImageInfo = await imageSource.getImageInfo();
      const maxSide: number = Math.max(info.size.width, info.size.height);
      const decode: image.DecodingOptions = {};
      if (maxSide > OCR_MAX_SIDE_PX) {
        const ratio: number = OCR_MAX_SIDE_PX / maxSide;
        decode.desiredSize = {
          width: Math.round(info.size.width * ratio),
          height: Math.round(info.size.height * ratio)
        };
      }
      pixelMap = await imageSource.createPixelMap(decode);
      const visionInfo: textRecognition.VisionInfo = { pixelMap: pixelMap };
      const config: textRecognition.TextRecognitionConfiguration = { isDirectionDetectionSupported: true };
      const result: textRecognition.TextRecognitionResult = await textRecognition.recognizeText(visionInfo, config);
      const trimmed: string = result.value !== undefined ? result.value.trim() : '';
      MediaVisionService.ocrCache.set(cacheKey, trimmed);
      return trimmed;
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Warn(TAG, `could not read bundled photo "${rawPath}": code=${bizErr.code ?? -1} msg=${bizErr.message}`);
      return '';
    } finally {
      if (pixelMap !== null) {
        try {
          await pixelMap.release();
        } catch (_e) {
          // Ignore cleanup errors.
        }
      }
      if (imageSource !== null) {
        try {
          await imageSource.release();
        } catch (_e) {
          // Ignore cleanup errors.
        }
      }
    }
  }

  // Text of one library photo; text recognition must already be initialised. '' if unreadable.
  private static async readText(uri: string): Promise<string> {
    let file: fileIo.File | null = null;
    let imageSource: image.ImageSource | null = null;
    let pixelMap: image.PixelMap | null = null;
    try {
      file = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
      imageSource = image.createImageSource(file.fd);
      const info: image.ImageInfo = await imageSource.getImageInfo();
      const maxSide: number = Math.max(info.size.width, info.size.height);
      const decode: image.DecodingOptions = {};
      if (maxSide > OCR_MAX_SIDE_PX) {
        const ratio: number = OCR_MAX_SIDE_PX / maxSide;
        decode.desiredSize = {
          width: Math.round(info.size.width * ratio),
          height: Math.round(info.size.height * ratio)
        };
      }
      pixelMap = await imageSource.createPixelMap(decode);
      const visionInfo: textRecognition.VisionInfo = { pixelMap: pixelMap };
      const config: textRecognition.TextRecognitionConfiguration = { isDirectionDetectionSupported: true };
      const result: textRecognition.TextRecognitionResult = await textRecognition.recognizeText(visionInfo, config);
      const trimmed: string = result.value !== undefined ? result.value.trim() : '';
      MediaVisionService.ocrCache.set(uri, trimmed);
      return trimmed;
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Warn(TAG, `could not read a library photo: code=${bizErr.code ?? -1} msg=${bizErr.message}`);
      return '';
    } finally {
      if (pixelMap !== null) {
        try {
          await pixelMap.release();
        } catch (_e) {
          // Ignore cleanup errors.
        }
      }
      if (imageSource !== null) {
        try {
          await imageSource.release();
        } catch (_e) {
          // Ignore cleanup errors.
        }
      }
      if (file !== null) {
        try {
          fileIo.closeSync(file);
        } catch (_e) {
          // Ignore cleanup errors.
        }
      }
    }
  }

  private static async runLocalOcr(pixelMap: image.PixelMap): Promise<string> {
    let initialized: boolean = false;
    try {
      initialized = await textRecognition.init();
      const visionInfo: textRecognition.VisionInfo = {
        pixelMap: pixelMap
      };
      const config: textRecognition.TextRecognitionConfiguration = {
        isDirectionDetectionSupported: true
      };
      const result: textRecognition.TextRecognitionResult =
        await textRecognition.recognizeText(visionInfo, config);
      return result.value !== undefined ? result.value.trim() : '';
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Warn(TAG, `CoreVisionKit OCR unavailable or failed: code=${bizErr.code} msg=${bizErr.message}`);
      return '';
    } finally {
      if (initialized) {
        try {
          await textRecognition.release();
        } catch (_e) {
          // Ignore release errors.
        }
      }
    }
  }

  static picked(): PhotoInput[] {
    return MediaVisionService.scannedPhotos.slice();
  }

  static libraryTextCount(): number {
    return MediaVisionService.libraryTexts.length;
  }

  static ocrTexts(): string[] {
    const texts: string[] = [];
    for (const photo of MediaVisionService.scannedPhotos) {
      if (photo.ocr_text.length > 0) {
        texts.push(photo.ocr_text);
      }
    }
    for (const libraryText of MediaVisionService.libraryTexts) {
      texts.push(libraryText);
    }
    return texts;
  }

  // Drops the text from the last full-library search.
  static clearLibraryTexts(): void {
    MediaVisionService.libraryTexts = [];
  }

  static clear(): void {
    MediaVisionService.scannedPhotos = [];
    MediaVisionService.libraryTexts = [];
  }
}
