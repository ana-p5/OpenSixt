import { common } from '@kit.AbilityKit';
import { CopilotRequest, HealRequest, PrivacySummary, SenseRequest } from '../common/Types';
import { FirewallResult, PrivacyFirewall, PrivacyFirewallOptions } from './PrivacyFirewall';

export class SenseOptions {
  voicePrompt: string = ''; // From Person 4's speech input, or ''
  demoPreset: string = '';  // '' | 'alpine_ski' | 'lake_como' | 'ikea_move'
  fastMock: boolean = false; // true = backend answers with its 50 ms mock
  agentMemories: string[] = []; // Optional extra third-party AI agent memories/instructions
}

export class SenseBuild {
  request: SenseRequest;
  privacy: PrivacySummary;
  simulatedSources: string[]; // e.g. ['calendar', 'location'], for labeling in the UI

  constructor(request: SenseRequest, simulatedSources: string[], privacy: PrivacySummary) {
    this.request = request;
    this.simulatedSources = simulatedSources;
    this.privacy = privacy;
  }
}

// Compatibility facade delegating to PrivacyFirewall (TEAM_HANDOFF.md canonical name).
export class SenseService {
  static async buildSenseRequest(ctx: common.Context, opts: SenseOptions): Promise<SenseBuild> {
    const fwOpts: PrivacyFirewallOptions = new PrivacyFirewallOptions();
    fwOpts.voicePrompt = opts.voicePrompt;
    fwOpts.demoPreset = opts.demoPreset;
    fwOpts.fastMock = opts.fastMock;
    fwOpts.agentMemories = opts.agentMemories;
    const result: FirewallResult = await PrivacyFirewall.buildSenseWithReport(fwOpts, ctx);
    return new SenseBuild(result.request, result.simulatedSources, result.privacy);
  }

  static buildGeofenceHeal(sessionId: string, geofenceEvent: string): HealRequest {
    return PrivacyFirewall.buildGeofenceHeal(sessionId, geofenceEvent);
  }

  static buildCoDriverRequest(sessionId: string): CopilotRequest {
    return PrivacyFirewall.buildCoDriverRequest(sessionId);
  }

  static deviceId(): string {
    return PrivacyFirewall.deviceId();
  }
}
