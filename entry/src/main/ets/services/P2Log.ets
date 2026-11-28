import { hilog } from '@kit.PerformanceAnalysisKit';

// All Person 2 services log under tags starting with "P2" (e.g. "P2Calendar"),
// so DevEco's HiLog panel can be filtered by that prefix.
const P2_DOMAIN: number = 0x0002;

export function p2Info(tag: string, message: string): void {
  hilog.info(P2_DOMAIN, 'P2' + tag, '%{public}s', message);
}

export function p2Warn(tag: string, message: string): void {
  hilog.warn(P2_DOMAIN, 'P2' + tag, '%{public}s', message);
}

export function p2Error(tag: string, message: string): void {
  hilog.error(P2_DOMAIN, 'P2' + tag, '%{public}s', message);
}
