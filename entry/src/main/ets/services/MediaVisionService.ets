import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { textRecognition } from '@kit.CoreVisionKit';
import { image } from '@kit.ImageKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { PhotoInput } from '../common/Types';
import { ContextResult } from './ContextResult';
import { demoOcrTexts } from './DemoFixtures';
import { p2Error, p2Info, p2Warn } from './P2Log';

const TAG: string = 'MediaVision';

// Keep raw JPEG <= 580 KB so base64 encoding stays safely <= 800 KB per api_contract.md.
const MAX_RAW_JPEG_BYTES: number = 580 * 1024;
const MAX_DIMENSION_PX: number = 1280;
const QUALITY_STEPS: number[] = [82, 68, 52, 38];

function extractFilename(uri: string, index: number): string {
  const slashIdx: number = uri.lastIndexOf('/');
  if (slashIdx >= 0 && slashIdx + 1 < uri.length) {
    return uri.substring(slashIdx + 1);
  }
  return `photo_${index + 1}.jpg`;
}

// On-device photo picking (@kit.MediaLibraryKit PhotoViewPicker), local OCR
// (@kit.CoreVisionKit textRecognition), and <= 800 KB JPEG base64 compression (@kit.ImageKit).
export class MediaVisionService {
  private static scannedPhotos: PhotoInput[] = [];
  private static simulatedOcr: string[] = [];

  // Handoff contract method: opens permissionless PhotoViewPicker for 1 image,
  // runs on-device OCR before any network call, and returns a <= 800 KB PhotoInput.
  static async pickAndScanPhoto(): Promise<PhotoInput | null> {
    const res: ContextResult<PhotoInput[]> = await MediaVisionService.pickAndScanPhotos(1);
    if (res.value.length === 0) {
      return null;
    }
    return res.value[0];
  }

  // Picks up to `maxCount` images via PhotoViewPicker, OCRs and compresses each locally.
  static async pickAndScanPhotos(maxCount: number = 3): Promise<ContextResult<PhotoInput[]>> {
    try {
      const options: photoAccessHelper.PhotoSelectOptions = new photoAccessHelper.PhotoSelectOptions();
      options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
      options.maxSelectNumber = Math.max(1, maxCount);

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
    let imagePacker: image.ImagePacker | null = null;

    try {
      file = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
      imageSource = image.createImageSource(file.fd);
      pixelMap = await imageSource.createPixelMap();

      // Step 1: Run on-device OCR at full decoded clarity before shrinking for transport.
      const ocrText: string = await MediaVisionService.runLocalOcr(pixelMap);

      // Step 2: Downscale if image exceeds MAX_DIMENSION_PX on either side.
      const imgInfo: image.ImageInfo = await pixelMap.getImageInfo();
      const maxSide: number = Math.max(imgInfo.size.width, imgInfo.size.height);
      if (maxSide > MAX_DIMENSION_PX) {
        const ratio: number = MAX_DIMENSION_PX / maxSide;
        await pixelMap.scale(ratio, ratio);
      }

      // Step 3: JPEG-pack iteratively until raw bytes <= 580 KB (base64 <= 800 KB).
      imagePacker = image.createImagePacker();
      let jpegBuffer: ArrayBuffer = await MediaVisionService.packWithinLimit(imagePacker, pixelMap);
      const base64Helper: util.Base64Helper = new util.Base64Helper();
      const b64: string = base64Helper.encodeToStringSync(new Uint8Array(jpegBuffer));

      const filename: string = extractFilename(uri, index);
      p2Info(TAG, `scanned "${filename}": b64=${Math.round(b64.length / 1024)}KB ocrChars=${ocrText.length}`);
      return {
        filename: filename,
        image_b64: b64,
        ocr_text: ocrText,
        captured_iso: new Date().toISOString()
      };
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Error(TAG, `processPhotoUri failed for ${uri}: code=${bizErr.code} msg=${bizErr.message}`);
      return null;
    } finally {
      if (imagePacker !== null) {
        try {
          await imagePacker.release();
        } catch (_e) {
          // Ignore cleanup errors.
        }
      }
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

  private static async packWithinLimit(
    imagePacker: image.ImagePacker,
    pixelMap: image.PixelMap
  ): Promise<ArrayBuffer> {
    let buffer: ArrayBuffer = new ArrayBuffer(0);
    for (let scaleAttempt: number = 0; scaleAttempt < 3; scaleAttempt++) {
      for (const quality of QUALITY_STEPS) {
        const packOpts: image.PackingOption = {
          format: 'image/jpeg',
          quality: quality
        };
        buffer = await imagePacker.packToData(pixelMap, packOpts);
        if (buffer.byteLength <= MAX_RAW_JPEG_BYTES) {
          return buffer;
        }
      }
      await pixelMap.scale(0.7, 0.7);
    }
    return buffer;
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

  static ocrTexts(): string[] {
    const texts: string[] = [];
    for (const photo of MediaVisionService.scannedPhotos) {
      if (photo.ocr_text.length > 0) {
        texts.push(photo.ocr_text);
      }
    }
    for (const sim of MediaVisionService.simulatedOcr) {
      texts.push(sim);
    }
    return texts;
  }

  static hasSimulatedOcr(): boolean {
    return MediaVisionService.simulatedOcr.length > 0;
  }

  // SIMULATED: adds demo boarding-pass OCR lines for emulator/stage demos.
  static injectDemoOcr(): void {
    p2Warn(TAG, 'SIMULATED OCR texts injected');
    MediaVisionService.simulatedOcr = demoOcrTexts();
  }

  static clear(): void {
    MediaVisionService.scannedPhotos = [];
    MediaVisionService.simulatedOcr = [];
  }
}
