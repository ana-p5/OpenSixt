import { p2Info } from './P2Log';

const TAG: string = 'AgentMemory';

// Holds booking-relevant third-party AI agent memories/instructions (e.g., from ChatGPT)
// to be scrubbed by PrivacyFirewall and sent in SenseRequest.agent_memories.
export class AgentMemoryService {
  private static items: string[] = [];

  static setMemories(memories: string[]): void {
    const cleaned: string[] = [];
    for (const entry of memories) {
      const trimmed: string = entry.trim();
      if (trimmed.length > 0) {
        cleaned.push(trimmed);
      }
    }
    AgentMemoryService.items = cleaned;
    p2Info(TAG, `set ${cleaned.length} REAL agent memory item(s)`);
  }

  static addMemory(memory: string): void {
    const trimmed: string = memory.trim();
    if (trimmed.length === 0) {
      return;
    }
    AgentMemoryService.items.push(trimmed);
    p2Info(TAG, `added REAL agent memory item (total=${AgentMemoryService.items.length})`);
  }

  static memories(): string[] {
    return AgentMemoryService.items.slice();
  }

  static clear(): void {
    AgentMemoryService.items = [];
  }
}
