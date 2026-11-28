import { common } from '@kit.AbilityKit';
import { p2Info } from './P2Log';

const TAG: string = 'Permission';

export class PermissionReport {
  calendar: boolean = false; // READ_CALENDAR + WRITE_CALENDAR granted
  location: boolean = false; // APPROXIMATELY_LOCATION + LOCATION granted
}

// F1: runtime permissions for the Person 2 kits.
// Must be called from a page (the system dialog needs a visible window).
export class PermissionService {
  // STUB (F0): does not ask the system yet; reports nothing granted.
  static async requestAll(ctx: common.UIAbilityContext): Promise<PermissionReport> {
    p2Info(TAG, `requestAll (stub) for ${ctx.abilityInfo.bundleName}`);
    return new PermissionReport();
  }
}
