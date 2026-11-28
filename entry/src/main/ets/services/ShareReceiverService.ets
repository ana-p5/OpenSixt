import { Want } from '@kit.AbilityKit';
import { SharedItemInput } from '../common/Types';
import { ContextResult } from './ContextResult';
import { ShareService } from './ShareService';

// Compatibility facade delegating to ShareService (TEAM_HANDOFF.md canonical name).
export class ShareReceiverService {
  static async handleWant(want: Want): Promise<ContextResult<SharedItemInput[]>> {
    return ShareService.handleWant(want);
  }

  static pending(): SharedItemInput[] {
    return ShareService.pending();
  }

  static pendingIsSimulated(): boolean {
    return ShareService.pendingIsSimulated();
  }

  static injectDemoShare(): void {
    ShareService.injectDemoShare();
  }

  static clear(): void {
    ShareService.clear();
  }
}
