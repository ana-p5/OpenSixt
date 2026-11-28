import { PhotoInput } from '../common/Types';
import { ContextResult } from './ContextResult';
import { MediaVisionService } from './MediaVisionService';

// Compatibility facade delegating to MediaVisionService (TEAM_HANDOFF.md canonical name).
export class PhotoOcrService {
  static async pickPhotos(maxCount: number): Promise<ContextResult<PhotoInput[]>> {
    return MediaVisionService.pickAndScanPhotos(maxCount);
  }

  static async pickAndScanPhoto(): Promise<PhotoInput | null> {
    return MediaVisionService.pickAndScanPhoto();
  }

  static picked(): PhotoInput[] {
    return MediaVisionService.picked();
  }

  static clear(): void {
    MediaVisionService.clear();
  }
}
