import { common } from '@kit.AbilityKit';
import { SenseRequest } from '../common/Types';

// Builds the SenseRequest sent when the user taps "Find my car" on the One Tap widget.
//
// Integration point for Person 2 (PrivacyFirewall / on-device context): replace the body
// of build() with the privacy-filtered request (calendar, OCR, location, shared items).
// Note: a widget tap runs in the background, so it can only use data/permissions the user
// already granted inside the app; it cannot show permission dialogs.
export class SearchRequestProvider {
  static async build(ctx: common.Context, fastMock: boolean): Promise<SenseRequest> {
    const request: SenseRequest = {
      device_id: 'opensixt-widget',
      calendar_events: [],
      ocr_texts: [],
      photos: [],
      location: null,
      shared_items: [],
      agent_memories: [],
      voice_prompt: '',
      // DEMO: no device context yet, so the backend uses its alpine ski preset.
      demo_preset: 'alpine_ski',
      fast_mock: fastMock
    };
    return request;
  }
}
