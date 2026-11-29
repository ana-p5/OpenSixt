import { http } from '@kit.NetworkKit';
import { ApiError, CancelRequest, CarSearchRequest, CarSearchResponse, HealthResponse, ConfirmRequest, CopilotRequest, HealRequest, SenseRequest, TripState } from './Types';

const TIMEOUT_MS = 45000;

export class TripApiError extends Error {
  status: number;

  constructor(status: number, message: string) {
    super(message);
    this.status = status;
  }
}

// Thin client for the v1 contract endpoints the widget needs.
export class TripApi {
  private baseUrl: string;

  constructor(baseUrl: string) {
    this.baseUrl = baseUrl;
  }

  // GET /v1/health
  async health(): Promise<HealthResponse> {
    const text = await this.raw(http.RequestMethod.GET, '/v1/health', '');
    return JSON.parse(text) as HealthResponse;
  }

  // GET /v1/trip/{session_id}
  getTrip(sessionId: string): Promise<TripState> {
    return this.call(http.RequestMethod.GET, `/v1/trip/${encodeURIComponent(sessionId)}`, '');
  }

  // POST /v1/confirm
  confirm(sessionId: string): Promise<TripState> {
    const body: ConfirmRequest = { session_id: sessionId, sms_opt_in: true };
    return this.call(http.RequestMethod.POST, '/v1/confirm', JSON.stringify(body));
  }

  // POST /v1/sense with a demo preset and no device context (used by the surfaces test screen).
  // POST /v1/sense
  sense(body: SenseRequest): Promise<TripState> {
    return this.call(http.RequestMethod.POST, '/v1/sense', JSON.stringify(body));
  }

  senseDemo(deviceId: string, preset: string, fastMock: boolean): Promise<TripState> {
    const body: SenseRequest = {
      device_id: deviceId,
      calendar_events: [],
      ocr_texts: [],
      photos: [],
      location: null,
      shared_items: [],
      agent_memories: [],
      voice_prompt: '',
      demo_preset: preset,
      fast_mock: fastMock
    };
    return this.call(http.RequestMethod.POST, '/v1/sense', JSON.stringify(body));
  }

  // POST /v1/heal (e.g. trigger "flight_delay")
  heal(sessionId: string, trigger: string, detail: string): Promise<TripState> {
    const body: HealRequest = { session_id: sessionId, trigger: trigger, detail: detail };
    return this.call(http.RequestMethod.POST, '/v1/heal', JSON.stringify(body));
  }

  // POST /v1/cancel: confirm=false previews the fee, confirm=true cancels the booking.
  cancel(sessionId: string, confirm: boolean): Promise<TripState> {
    const body: CancelRequest = { session_id: sessionId, confirm: confirm };
    return this.call(http.RequestMethod.POST, '/v1/cancel', JSON.stringify(body));
  }

  // POST /v1/copilot (voice/text command, swap, add/remove addon, protection, or mileage)
  copilot(body: CopilotRequest): Promise<TripState> {
    return this.call(http.RequestMethod.POST, '/v1/copilot', JSON.stringify(body));
  }

  // POST /v1/copilot with swap_offer_id (widget "Swap" action)
  swap(sessionId: string, offerId: string): Promise<TripState> {
    const body: CopilotRequest = {
      session_id: sessionId,
      message: '',
      swap_offer_id: offerId,
      add_addon_code: '',
      remove_addon_code: '',
      protection_id: '',
      mileage_plan_number: ''
    };
    return this.copilot(body);
  }

  // POST /v1/cars/search (direct REST car query by filters without MCP or staging)
  async searchCars(body: CarSearchRequest): Promise<CarSearchResponse> {
    const text = await this.raw(http.RequestMethod.POST, '/v1/cars/search', JSON.stringify(body));
    return JSON.parse(text) as CarSearchResponse;
  }

  private async call(method: http.RequestMethod, path: string, body: string): Promise<TripState> {
    const text = await this.raw(method, path, body);
    return JSON.parse(text) as TripState;
  }

  private async raw(method: http.RequestMethod, path: string, body: string): Promise<string> {
    const req = http.createHttp();
    try {
      const options: http.HttpRequestOptions = {
        method: method,
        header: { 'Content-Type': 'application/json' },
        connectTimeout: TIMEOUT_MS,
        readTimeout: TIMEOUT_MS,
        expectDataType: http.HttpDataType.STRING
      };
      if (body.length > 0) {
        options.extraData = body;
      }
      const resp = await req.request(this.baseUrl + path, options);
      const text = resp.result as string;
      if (resp.responseCode !== 200) {
        let message = `HTTP ${resp.responseCode}`;
        try {
          message = (JSON.parse(text) as ApiError).error ?? message;
        } catch (e) {
          // keep the HTTP status message
        }
        throw new TripApiError(resp.responseCode, message);
      }
      return text;
    } finally {
      req.destroy();
    }
  }
}
