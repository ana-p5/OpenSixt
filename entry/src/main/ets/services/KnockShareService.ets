import { CopilotRequest, KnockSharePayload } from '../common/Types';
import { KnockPayloadProvider, ShareService } from './ShareService';

export type KnockListener = () => void;

// Compatibility facade delegating to ShareService (TEAM_HANDOFF.md canonical name).
export class KnockShareService {
  static register(onKnock: KnockListener, payloadProvider?: KnockPayloadProvider): boolean {
    return ShareService.registerKnockShare((_req: CopilotRequest) => {
      onKnock();
    }, payloadProvider);
  }

  static unregister(): void {
    ShareService.unregisterKnockShare();
  }

  static simulateKnock(sessionId: string = ''): CopilotRequest {
    return ShareService.simulateKnockShare(sessionId);
  }

  static defaultPayload(sessionId: string): KnockSharePayload {
    return {
      session_id: sessionId,
      action: 'ADD_CO_DRIVER',
      trip_title: 'SIXT Sixth Sense Trip',
      car_title: 'BMW X3 M50',
      split_estimate: '181 EUR / person'
    };
  }
}
