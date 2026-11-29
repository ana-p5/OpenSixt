// ============================================================
// DEMO DATA through REAL platform APIs.
// Writes clearly labeled, fictional demo data into the phone's real calendar
// and gallery (after the system's save confirmation), so the real collection
// pipeline (CalendarKit read, PhotoViewPicker + on-device OCR) runs on it.
// ============================================================
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { calendarManager } from '@kit.CalendarKit';
import { fileIo, fileUri } from '@kit.CoreFileKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { p2Error, p2Info } from './P2Log';
import { CALENDAR_PERMISSIONS, PermissionService } from './PermissionService';

const TAG: string = 'DemoData';

class SandboxPhotoCopy {
  name: string;
  uri: string;
  extension: string;

  constructor(name: string, uri: string, extension: string) {
    this.name = name;
    this.uri = uri;
    this.extension = extension;
  }
}

// Inspects magic bytes so JPEG-encoded rawfiles stored with a .png filename
// still receive the accurate fileNameExtension for HarmonyOS MediaLibraryKit.
export function detectImageExtension(bytes: Uint8Array): string {
  if (bytes.length >= 2 && bytes[0] === 0xFF && bytes[1] === 0xD8) {
    return 'jpg';
  }
  return 'png';
}

// Fictional screenshots & camera-roll decoys live in resources/rawfile/demo/;
// test profiles (TripProfiles.ets) say which ones to save.
export class DemoDataService {
  // Deletes every calendar event with one of these exact titles. Returns how many were deleted.
  static async removeCalendarEvents(ctx: common.UIAbilityContext, titles: string[]): Promise<number> {
    if (titles.length === 0) {
      return 0;
    }
    const granted: boolean = await PermissionService.ensurePermissions(CALENDAR_PERMISSIONS, ctx);
    if (!granted) {
      throw new Error('calendar permission denied');
    }
    let deleted: number = 0;
    try {
      const calendar: calendarManager.Calendar = await calendarManager.getCalendarManager(ctx).getCalendar();
      for (const title of titles) {
        const found: calendarManager.Event[] =
          await calendar.getEvents(calendarManager.EventFilter.filterByTitle(title), ['id', 'title']);
        const ids: number[] = [];
        for (const e of found) {
          if (e.id !== undefined && e.title === title) {
            ids.push(e.id);
          }
        }
        if (ids.length > 0) {
          await calendar.deleteEvents(ids);
          deleted += ids.length;
        }
      }
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      p2Error(TAG, `removing demo events failed: code=${e.code} msg=${e.message}`);
      throw new Error(`calendar error ${e.code}`);
    }
    p2Info(TAG, `removed ${deleted} demo calendar event(s)`);
    return deleted;
  }

  // Copies the bundled demo photos into the app sandbox asynchronously (the save dialog
  // needs file URIs) using the extension matching their actual magic bytes.
  private static async writeSandboxCopies(
    ctx: common.UIAbilityContext,
    names: string[]
  ): Promise<SandboxPhotoCopy[]> {
    const dir: string = `${ctx.filesDir}/demo`;
    const copies: SandboxPhotoCopy[] = [];
    try {
      if (!fileIo.accessSync(dir)) {
        fileIo.mkdirSync(dir);
      }
      for (const name of names) {
        const bytes: Uint8Array = await ctx.resourceManager.getRawFileContent(`demo/${name}.png`);
        const ext: string = detectImageExtension(bytes);
        const path: string = `${dir}/${name}.${ext}`;
        let file: fileIo.File | null = null;
        try {
          file = await fileIo.open(
            path,
            fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC
          );
          await fileIo.write(file.fd, bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength));
        } finally {
          DemoDataService.closeQuietly(file);
        }
        copies.push(new SandboxPhotoCopy(name, fileUri.getUriFromPath(path), ext));
      }
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      p2Error(TAG, `preparing demo photos failed: code=${e.code} msg=${e.message}`);
      throw new Error(`could not prepare demo photos (${e.code})`);
    }
    return copies;
  }

  // Shows the system "save to gallery" dialog for the demo photos and
  // writes the confirmed ones. Returns the exact list of photo names that were saved.
  static async savePhotosToGalleryDetailed(
    ctx: common.UIAbilityContext,
    names: string[]
  ): Promise<string[]> {
    if (names.length === 0) {
      return [];
    }
    const copies: SandboxPhotoCopy[] = await DemoDataService.writeSandboxCopies(ctx, names);
    const srcUris: string[] = [];
    const configs: photoAccessHelper.PhotoCreationConfig[] = [];
    for (const copy of copies) {
      srcUris.push(copy.uri);
      configs.push({
        title: copy.name,
        fileNameExtension: copy.extension,
        photoType: photoAccessHelper.PhotoType.IMAGE,
        subtype: photoAccessHelper.PhotoSubtype.DEFAULT
      });
    }

    let destUris: string[] = [];
    try {
      const helper: photoAccessHelper.PhotoAccessHelper = photoAccessHelper.getPhotoAccessHelper(ctx);
      destUris = await helper.showAssetsCreationDialog(srcUris, configs);
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      p2Error(TAG, `save dialog failed: code=${e.code} msg=${e.message}`);
      throw new Error(`save dialog failed (${e.code})`);
    }
    const savedNames: string[] = [];
    for (let i: number = 0; i < destUris.length && i < copies.length; i++) {
      if (destUris[i].length === 0) {
        continue;
      }
      let src: fileIo.File | null = null;
      let dest: fileIo.File | null = null;
      try {
        src = fileIo.openSync(copies[i].uri, fileIo.OpenMode.READ_ONLY);
        dest = fileIo.openSync(destUris[i], fileIo.OpenMode.WRITE_ONLY);
        await fileIo.copyFile(src.fd, dest.fd);
        savedNames.push(copies[i].name);
      } catch (err) {
        const e: BusinessError = err as BusinessError;
        p2Error(TAG, `saving demo photo ${i} (${copies[i].name}) failed: code=${e.code} msg=${e.message}`);
      } finally {
        DemoDataService.closeQuietly(src);
        DemoDataService.closeQuietly(dest);
      }
    }
    p2Info(TAG, `saved ${savedNames.length}/${names.length} demo photo(s) to the gallery`);
    return savedNames;
  }

  // Shows the system "save to gallery" dialog for the demo photos and
  // writes the confirmed ones. Returns how many photos were saved.
  static async savePhotosToGallery(ctx: common.UIAbilityContext, names: string[]): Promise<number> {
    const savedNames: string[] = await DemoDataService.savePhotosToGalleryDetailed(ctx, names);
    return savedNames.length;
  }

  private static closeQuietly(file: fileIo.File | null): void {
    if (file === null) {
      return;
    }
    try {
      fileIo.closeSync(file);
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      p2Error(TAG, `closing file failed: code=${e.code}`);
    }
  }
}
