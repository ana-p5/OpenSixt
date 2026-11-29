import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN = 0x0001;
const TAG = 'BackendConfig';

// Default public demo backend URL (overridable via local backend.json or runtime preferences).
const DEFAULT_BASE_URL = 'https://syracuse-jill-procedure-reaching.trycloudflare.com';

// Local, git-ignored file: entry/src/main/resources/rawfile/backend.json
// Copy backend.example.json to backend.json and fill in your own values.
const CONFIG_FILE = 'backend.json';

// Runtime overrides (set from the app, survive restarts, no rebuild needed).
const PREFS_NAME = 'sixt_backend';
const KEY_BASE_URL = 'base_url';
const KEY_FAST_MOCK = 'fast_mock';

interface RawBackendConfig {
  base_url?: string;
  demo_session_id?: string;
  use_mock?: boolean;
  fast_mock?: boolean;
}

export class BackendConfig {
  baseUrl: string = DEFAULT_BASE_URL;
  demoSessionId: string = '';
  // When true, widgets render a clearly labelled local mock TripState instead of calling the backend.
  useMock: boolean = false;
  // Sent as SenseRequest.fast_mock: true = backend's fast mock, false = live SIXT Stage MCP.
  fastMock: boolean = false;

  static load(ctx: common.Context): BackendConfig {
    const config = new BackendConfig();
    try {
      const bytes: Uint8Array = ctx.resourceManager.getRawFileContentSync(CONFIG_FILE);
      const text: string = util.TextDecoder.create('utf-8').decodeToString(bytes);
      const raw = JSON.parse(text) as RawBackendConfig;
      const rawUrl: string = BackendConfig.clean(raw.base_url ?? '');
      if (rawUrl.length > 0) {
        config.baseUrl = rawUrl;
      }
      config.demoSessionId = raw.demo_session_id ?? '';
      config.useMock = raw.use_mock ?? (config.baseUrl.length === 0);
      config.fastMock = raw.fast_mock ?? false;
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'No %{public}s found. %{public}s', CONFIG_FILE, JSON.stringify(err));
    }
    try {
      // Reload from disk so the widget extension process sees runtime overrides written by the app.
      preferences.removePreferencesFromCacheSync(ctx, { name: PREFS_NAME });
      const p = preferences.getPreferencesSync(ctx, { name: PREFS_NAME });
      const url = BackendConfig.clean(p.getSync(KEY_BASE_URL, '') as string);
      if (url.length > 0) {
        config.baseUrl = url;
        config.useMock = false;
      }
      config.fastMock = p.getSync(KEY_FAST_MOCK, config.fastMock) as boolean;
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'Backend overrides unreadable: %{public}s', JSON.stringify(err));
    }
    if (config.baseUrl.length === 0) {
      config.useMock = true;
    }
    return config;
  }

  // Override the backend URL at runtime (e.g. a new cloudflared tunnel URL). '' clears the override.
  static setBaseUrl(ctx: common.Context, url: string): void {
    BackendConfig.write(ctx, KEY_BASE_URL, BackendConfig.clean(url));
  }

  static setFastMock(ctx: common.Context, fastMock: boolean): void {
    BackendConfig.write(ctx, KEY_FAST_MOCK, fastMock);
  }

  private static write(ctx: common.Context, key: string, value: preferences.ValueType): void {
    try {
      preferences.removePreferencesFromCacheSync(ctx, { name: PREFS_NAME });
      const p = preferences.getPreferencesSync(ctx, { name: PREFS_NAME });
      p.putSync(key, value);
      p.flushSync();
    } catch (err) {
      hilog.error(DOMAIN, TAG, 'Saving %{public}s failed: %{public}s', key, JSON.stringify(err));
    }
  }

  private static clean(url: string): string {
    return url.trim().replace(new RegExp('/+$'), '');
  }
}
