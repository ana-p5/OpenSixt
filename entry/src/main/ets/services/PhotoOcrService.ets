import { PhotoInput } from '../common/Types';
import { ContextResult } from './ContextResult';
import { p2Info } from './P2Log';

const TAG: string = 'Ocr';

// F3: pick photos (@kit.MediaLibraryKit PhotoViewPicker), shrink them to a
// <= 800 KB JPEG, base64-encode, and OCR them on-device (@kit.CoreVisionKit).
// Picked photos are kept until clear(), and SenseService includes them.
export class PhotoOcrService {
  private static pickedPhotos: PhotoInput[] = [];

  // Opens the system photo picker (needs a page / user tap).
  // STUB (F0): picks nothing.
  static async pickPhotos(maxCount: number): Promise<ContextResult<PhotoInput[]>> {
    p2Info(TAG, `pickPhotos (stub) maxCount=${maxCount}`);
    return new ContextResult<PhotoInput[]>(PhotoOcrService.pickedPhotos, true, 'stub: no picker yet');
  }

  static picked(): PhotoInput[] {
    return PhotoOcrService.pickedPhotos;
  }

  static clear(): void {
    PhotoOcrService.pickedPhotos = [];
  }
}
