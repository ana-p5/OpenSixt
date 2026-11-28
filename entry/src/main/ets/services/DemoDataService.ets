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
import { CalendarEventInput } from '../common/Types';
import { CalendarService } from './CalendarService';
import { demoCalendarEvents } from './DemoFixtures';
import { p2Error, p2Info } from './P2Log';
import { CALENDAR_PERMISSIONS, PermissionService } from './PermissionService';
import { ShareService } from './ShareService';

const TAG: string = 'DemoData';

// Fictional screenshots bundled in resources/rawfile/demo/ (each marked "DEMO DATA - NOT REAL").
const DEMO_PHOTOS: string[] = ['demo_boarding_pass', 'demo_chalet_booking', 'demo_trip_note'];

export class DemoDataService {
  // Writes the demo trip event(s) into the real calendar. Returns how many were written.
  static async addCalendarEvents(ctx: common.UIAbilityContext): Promise<number> {
    PermissionService.setContext(ctx);
    return CalendarService.seedDemoEvents(ctx);
  }

  // Deletes every calendar event whose title matches a demo event. Returns how many were deleted.
  static async removeCalendarEvents(ctx: common.UIAbilityContext): Promise<number> {
    const granted: boolean = await PermissionService.ensurePermissions(CALENDAR_PERMISSIONS, ctx);
    if (!granted) {
      throw new Error('calendar permission denied');
    }
    let deleted: number = 0;
    try {
      const calendar: calendarManager.Calendar = await calendarManager.getCalendarManager(ctx).getCalendar();
      for (const demo of demoCalendarEvents()) {
        const ev: CalendarEventInput = demo;
        const found: calendarManager.Event[] =
          await calendar.getEvents(calendarManager.EventFilter.filterByTitle(ev.title), ['id', 'title']);
        const ids: number[] = [];
        for (const e of found) {
          if (e.id !== undefined && e.title === ev.title) {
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

  // Copies the bundled demo screenshots into the app sandbox (the save dialog
  // needs file URIs). Returns their URIs.
  private static writeSandboxCopies(ctx: common.UIAbilityContext): string[] {
    const dir: string = `${ctx.filesDir}/demo`;
    const uris: string[] = [];
    try {
      if (!fileIo.accessSync(dir)) {
        fileIo.mkdirSync(dir);
      }
      for (const name of DEMO_PHOTOS) {
        const bytes: Uint8Array = ctx.resourceManager.getRawFileContentSync(`demo/${name}.png`);
        const path: string = `${dir}/${name}.png`;
        const file: fileIo.File =
          fileIo.openSync(path, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
        fileIo.writeSync(file.fd, bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength));
        fileIo.closeSync(file);
        uris.push(fileUri.getUriFromPath(path));
      }
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      p2Error(TAG, `preparing demo photos failed: code=${e.code} msg=${e.message}`);
      throw new Error(`could not prepare demo photos (${e.code})`);
    }
    return uris;
  }

  // Shows the system "save to gallery" dialog for the demo screenshots and
  // writes the confirmed ones. Returns how many photos were saved.
  static async savePhotosToGallery(ctx: common.UIAbilityContext): Promise<number> {
    const srcUris: string[] = DemoDataService.writeSandboxCopies(ctx);
    const configs: photoAccessHelper.PhotoCreationConfig[] = [];
    for (const name of DEMO_PHOTOS) {
      configs.push({
        title: name,
        fileNameExtension: 'png',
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
    let saved: number = 0;
    for (let i: number = 0; i < destUris.length && i < srcUris.length; i++) {
      let src: fileIo.File | null = null;
      let dest: fileIo.File | null = null;
      try {
        src = fileIo.openSync(srcUris[i], fileIo.OpenMode.READ_ONLY);
        dest = fileIo.openSync(destUris[i], fileIo.OpenMode.WRITE_ONLY);
        await fileIo.copyFile(src.fd, dest.fd);
        saved += 1;
      } catch (err) {
        const e: BusinessError = err as BusinessError;
        p2Error(TAG, `saving demo photo ${i} failed: code=${e.code} msg=${e.message}`);
      } finally {
        DemoDataService.closeQuietly(src);
        DemoDataService.closeQuietly(dest);
      }
    }
    p2Info(TAG, `saved ${saved}/${DEMO_PHOTOS.length} demo photo(s) to the gallery`);
    return saved;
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

  // Adds the demo shared booking (as if shared into the app from mail).
  static addSharedBooking(): void {
    ShareService.injectDemoShare();
  }
}
