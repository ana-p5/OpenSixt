import { abilityAccessCtrl, bundleManager, common, PermissionRequestResult, Permissions } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { p2Error, p2Info, p2Warn } from './P2Log';

const TAG: string = 'Permission';

export const CALENDAR_PERMISSIONS: Permissions[] = [
  'ohos.permission.READ_CALENDAR',
  'ohos.permission.WRITE_CALENDAR'
];

export const LOCATION_PERMISSIONS: Permissions[] = [
  'ohos.permission.APPROXIMATELY_LOCATION',
  'ohos.permission.LOCATION'
];

export class PermissionReport {
  calendar: boolean = false; // READ_CALENDAR + WRITE_CALENDAR granted
  location: boolean = false; // APPROXIMATELY_LOCATION + LOCATION granted
}

// Runtime permission helper + shared UIAbilityContext registry for Person 2 kits.
export class PermissionService {
  private static abilityContext: common.UIAbilityContext | null = null;
  // false while the app works in the background (One Tap widget plan): no dialog can be shown,
  // so missing permissions count as declined.
  private static promptsAllowed: boolean = true;

  static setPromptsAllowed(allowed: boolean): void {
    PermissionService.promptsAllowed = allowed;
  }

  static canPrompt(): boolean {
    return PermissionService.promptsAllowed;
  }

  static setContext(ctx: common.UIAbilityContext): void {
    PermissionService.abilityContext = ctx;
    p2Info(TAG, `context registered for ${ctx.abilityInfo.bundleName}`);
  }

  static getContext(): common.UIAbilityContext | null {
    return PermissionService.abilityContext;
  }

  static resolveContext(ctx?: common.Context): common.Context | null {
    if (ctx !== undefined) {
      return ctx;
    }
    return PermissionService.abilityContext;
  }

  static isGranted(permission: Permissions): boolean {
    try {
      const atManager: abilityAccessCtrl.AtManager = abilityAccessCtrl.createAtManager();
      const bundleInfo: bundleManager.BundleInfo = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION
      );
      const tokenId: number = bundleInfo.appInfo.accessTokenId;
      const status: abilityAccessCtrl.GrantStatus = atManager.checkAccessTokenSync(tokenId, permission);
      return status === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Warn(TAG, `checkAccessTokenSync failed for ${permission}: code=${bizErr.code} msg=${bizErr.message}`);
      return false;
    }
  }

  static hasCalendarPermissions(): boolean {
    return PermissionService.isGranted('ohos.permission.READ_CALENDAR') &&
      PermissionService.isGranted('ohos.permission.WRITE_CALENDAR');
  }

  static hasLocationPermissions(): boolean {
    return PermissionService.isGranted('ohos.permission.APPROXIMATELY_LOCATION') ||
      PermissionService.isGranted('ohos.permission.LOCATION');
  }

  static async ensurePermissions(
    permissions: Permissions[],
    ctx?: common.UIAbilityContext
  ): Promise<boolean> {
    const missing: Permissions[] = [];
    for (const perm of permissions) {
      if (!PermissionService.isGranted(perm)) {
        missing.push(perm);
      }
    }
    if (missing.length === 0) {
      return true;
    }
    if (!PermissionService.promptsAllowed) {
      p2Info(TAG, `running in the background; not asking for [${missing.join(',')}]`);
      return false;
    }

    const uiCtx: common.UIAbilityContext | null = ctx !== undefined ? ctx : PermissionService.abilityContext;
    if (uiCtx === null) {
      p2Warn(TAG, `cannot request [${missing.join(',')}] without UIAbilityContext`);
      return false;
    }

    try {
      const atManager: abilityAccessCtrl.AtManager = abilityAccessCtrl.createAtManager();
      const result: PermissionRequestResult =
        await atManager.requestPermissionsFromUser(uiCtx, missing);
      let allGranted: boolean = result.authResults.length === missing.length;
      for (let i: number = 0; i < result.authResults.length; i++) {
        if (result.authResults[i] !== 0) {
          allGranted = false;
          p2Warn(TAG, `permission denied: ${missing[i]} (status=${result.authResults[i]})`);
        }
      }
      return allGranted;
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Error(TAG, `requestPermissionsFromUser failed: code=${bizErr.code} msg=${bizErr.message}`);
      return false;
    }
  }

  // Requests calendar and location permissions in one user prompt.
  static async requestAll(ctx?: common.UIAbilityContext): Promise<PermissionReport> {
    const uiCtx: common.UIAbilityContext | null = ctx !== undefined ? ctx : PermissionService.abilityContext;
    const report: PermissionReport = new PermissionReport();
    if (uiCtx === null) {
      p2Warn(TAG, 'requestAll called without UIAbilityContext');
      return report;
    }
    PermissionService.setContext(uiCtx);

    const allPerms: Permissions[] = [
      'ohos.permission.READ_CALENDAR',
      'ohos.permission.WRITE_CALENDAR',
      'ohos.permission.APPROXIMATELY_LOCATION',
      'ohos.permission.LOCATION'
    ];
    await PermissionService.ensurePermissions(allPerms, uiCtx);

    report.calendar = PermissionService.hasCalendarPermissions();
    report.location = PermissionService.hasLocationPermissions();
    p2Info(TAG, `requestAll result: calendar=${report.calendar} location=${report.location}`);
    return report;
  }
}
