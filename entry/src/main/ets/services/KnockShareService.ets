import { p2Info, p2Warn } from './P2Log';

const TAG: string = 'Knock';

export type KnockListener = () => void;

// F7: Knock-to-Share co-driver (@kit.ShareKit harmonyShare 'knockShare').
// On a knock the caller should send SenseService.buildCoDriverRequest() to
// POST /v1/copilot. A real knock needs NFC on two phones, so simulateKnock()
// exists for single-device testing and demos.
// NOTE: Person 3 owns the knock_share payload; agree with them who registers
// the single 'knockShare' listener before implementing the real path.
export class KnockShareService {
  private static listener: KnockListener | null = null;

  // Returns true if a real knock listener is active.
  // STUB (F0): only stores the listener (use simulateKnock()).
  static register(onKnock: KnockListener): boolean {
    p2Info(TAG, 'register (stub)');
    KnockShareService.listener = onKnock;
    return false;
  }

  static unregister(): void {
    KnockShareService.listener = null;
  }

  // SIMULATED: fires the same handler a real knock would.
  static simulateKnock(): void {
    p2Warn(TAG, 'SIMULATED knock');
    const listener: KnockListener | null = KnockShareService.listener;
    if (listener !== null) {
      listener();
    }
  }
}
