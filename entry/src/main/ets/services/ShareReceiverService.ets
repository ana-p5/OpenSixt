import { Want } from '@kit.AbilityKit';
import { SharedItemInput } from '../common/Types';
import { ContextResult } from './ContextResult';
import { demoSharedItems } from './DemoFixtures';
import { p2Info, p2Warn } from './P2Log';

const TAG: string = 'Share';

// F6: content shared into the app from other apps (@kit.ShareKit).
// EntryAbility passes every incoming Want to handleWant(); received items are
// kept until clear(), and SenseService includes them as shared_items.
export class ShareReceiverService {
  private static items: SharedItemInput[] = [];
  private static simulated: boolean = false;

  // STUB (F0): logs the Want, extracts nothing.
  static async handleWant(want: Want): Promise<ContextResult<SharedItemInput[]>> {
    p2Info(TAG, `handleWant (stub) action=${want.action ?? ''}`);
    return new ContextResult<SharedItemInput[]>([], true, 'stub: share parsing not implemented');
  }

  static pending(): SharedItemInput[] {
    return ShareReceiverService.items;
  }

  static pendingIsSimulated(): boolean {
    return ShareReceiverService.simulated;
  }

  // SIMULATED: adds the demo shared item (for the emulator or a stage demo).
  static injectDemoShare(): void {
    p2Warn(TAG, 'SIMULATED shared item added');
    ShareReceiverService.items = ShareReceiverService.items.concat(demoSharedItems());
    ShareReceiverService.simulated = true;
  }

  static clear(): void {
    ShareReceiverService.items = [];
    ShareReceiverService.simulated = false;
  }
}
