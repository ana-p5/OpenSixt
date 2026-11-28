import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN = 0x0001;
const TAG = 'BackendConfig';

// Local, git-ignored file: entry/src/main/resources/rawfile/backend.json
// Copy backend.example.json to backend.json and fill in your own values.
const CONFIG_FILE = 'backend.json';

interface RawBackendConfig {
  base_url?: string;
  demo_session_id?: string;
  use_mock?: boolean;
}

export class BackendConfig {
  baseUrl: string = '';
  demoSessionId: string = '';
  // When true, the widget renders a clearly labelled local mock TripState instead of calling the backend.
  useMock: boolean = true;

  static load(ctx: common.Context): BackendConfig {
    const config = new BackendConfig();
    try {
      const bytes: Uint8Array = ctx.resourceManager.getRawFileContentSync(CONFIG_FILE);
      const text: string = util.TextDecoder.create('utf-8').decodeToString(bytes);
      const raw = JSON.parse(text) as RawBackendConfig;
      config.baseUrl = (raw.base_url ?? '').replace(new RegExp('/+$'), '');
      config.demoSessionId = raw.demo_session_id ?? '';
      config.useMock = raw.use_mock ?? (config.baseUrl.length === 0);
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'No %{public}s found, using mock data. %{public}s', CONFIG_FILE, JSON.stringify(err));
    }
    return config;
  }
}
