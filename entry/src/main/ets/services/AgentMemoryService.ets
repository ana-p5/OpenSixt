import { demoAgentMemories } from './DemoFixtures';
import { p2Info, p2Warn } from './P2Log';

const TAG: string = 'AgentMemory';

// Holds booking-relevant third-party AI agent memories/instructions (e.g., from ChatGPT)
// to be scrubbed by PrivacyFirewall and sent in SenseRequest.agent_memories.
export class AgentMemoryService {
  private static items: string[] = [];
  private static simulated: boolean = false;

  static setMemories(memories: string[]): void {
    const cleaned: string[] = [];
    for (const entry of memories) {
      const trimmed: string = entry.trim();
      if (trimmed.length > 0) {
        cleaned.push(trimmed);
      }
    }
    AgentMemoryService.items = cleaned;
    AgentMemoryService.simulated = false;
    p2Info(TAG, `set ${cleaned.length} REAL agent memory item(s)`);
  }

  static addMemory(memory: string): void {
    const trimmed: string = memory.trim();
    if (trimmed.length === 0) {
      return;
    }
    AgentMemoryService.items.push(trimmed);
    AgentMemoryService.simulated = false;
    p2Info(TAG, `added REAL agent memory item (total=${AgentMemoryService.items.length})`);
  }

  static memories(): string[] {
    return AgentMemoryService.items.slice();
  }

  static hasSimulatedMemories(): boolean {
    return AgentMemoryService.simulated && AgentMemoryService.items.length > 0;
  }

  // SIMULATED: injects demo third-party AI agent memories (default: ski demo; test profiles pass their own).
  static injectDemoMemories(memories: string[] = demoAgentMemories()): void {
    p2Warn(TAG, 'SIMULATED agent memories injected');
    AgentMemoryService.items = memories.slice();
    AgentMemoryService.simulated = true;
  }

  static clear(): void {
    AgentMemoryService.items = [];
    AgentMemoryService.simulated = false;
  }
}
