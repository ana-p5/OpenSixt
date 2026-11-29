import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { speechRecognizer } from '@kit.CoreSpeechKit';
import { p2Error, p2Info, p2Warn } from './P2Log';
import { PermissionService } from './PermissionService';

const TAG: string = 'VoiceCoPilot';
const CAP_SPEECH_RECOGNIZER: string = 'SystemCapability.AI.SpeechRecognizer';
const ASR_SAMPLE_RATE: number = 16000;
const ASR_SOUND_CHANNEL: number = 1;
const ASR_SAMPLE_BIT: number = 16;
const ASR_VAD_BEGIN_MS: number = 2000;
const ASR_VAD_END_MS: number = 3000;
const ASR_MAX_DURATION_MS: number = 20000;

export type SpeechTextCallback = (text: string) => void;
export type SpeechErrorCallback = (message: string) => void;

// Native HarmonyOS NEXT Voice Co-Pilot service powered by @kit.CoreSpeechKit:
// - Real on-device / system ASR via speechRecognizer (with ohos.permission.MICROPHONE).
// Gracefully degrades on emulators that lack CoreSpeechKit voice models without crashing.
export class VoiceCoPilotService {
  private static asrEngine: speechRecognizer.SpeechRecognitionEngine | null = null;
  private static listening: boolean = false;
  private static activeSessionId: string = '';
  private static asrSessionSeq: number = 0;
  private static latestTranscript: string = '';
  private static finalDelivered: boolean = false;
  private static onPartialCb: SpeechTextCallback | null = null;
  private static onFinalCb: SpeechTextCallback | null = null;
  private static onErrorCb: SpeechErrorCallback | null = null;

  static isAsrSupported(): boolean {
    try {
      return canIUse(CAP_SPEECH_RECOGNIZER);
    } catch (_err) {
      return false;
    }
  }

  static isListening(): boolean {
    return VoiceCoPilotService.listening;
  }

  static async startListening(
    ctx: common.UIAbilityContext,
    onPartial: SpeechTextCallback,
    onFinal: SpeechTextCallback,
    onError: SpeechErrorCallback
  ): Promise<boolean> {
    if (!VoiceCoPilotService.isAsrSupported()) {
      const msg: string = 'Voice recognition is not supported on this device';
      p2Warn(TAG, msg);
      onError(msg);
      return false;
    }

    const granted: boolean = await PermissionService.ensurePermissions(['ohos.permission.MICROPHONE'], ctx);
    if (!granted) {
      const msg: string = 'Microphone permission denied';
      p2Warn(TAG, msg);
      onError(msg);
      return false;
    }

    if (VoiceCoPilotService.listening) {
      VoiceCoPilotService.cancelActiveSession();
    }

    const engine: speechRecognizer.SpeechRecognitionEngine | null = await VoiceCoPilotService.ensureAsrEngine();
    if (engine === null) {
      const msg: string = 'Voice recognition engine unavailable on this device (emulator lacks CoreSpeechKit ASR)';
      p2Warn(TAG, msg);
      onError(msg);
      return false;
    }

    try {
      if (engine.isBusy()) {
        VoiceCoPilotService.cancelActiveSession();
      }
    } catch (_busyErr) {
      // Continue starting listening if isBusy check is not supported.
    }

    VoiceCoPilotService.asrSessionSeq += 1;
    const sessionId: string = `sixt-asr-${Date.now()}-${VoiceCoPilotService.asrSessionSeq}`;
    VoiceCoPilotService.activeSessionId = sessionId;
    VoiceCoPilotService.latestTranscript = '';
    VoiceCoPilotService.finalDelivered = false;
    VoiceCoPilotService.onPartialCb = onPartial;
    VoiceCoPilotService.onFinalCb = onFinal;
    VoiceCoPilotService.onErrorCb = onError;

    const listener: speechRecognizer.RecognitionListener = {
      onStart(sid: string, eventMessage: string): void {
        VoiceCoPilotService.listening = true;
        p2Info(TAG, `ASR onStart session=${sid} msg=${eventMessage}`);
      },
      onEvent(sid: string, eventCode: number, eventMessage: string): void {
        p2Info(TAG, `ASR onEvent session=${sid} code=${eventCode} msg=${eventMessage}`);
      },
      onResult(sid: string, result: speechRecognizer.SpeechRecognitionResult): void {
        const text: string = (result.result ?? '').trim();
        p2Info(TAG, `ASR onResult session=${sid} isFinal=${result.isFinal} isLast=${result.isLast} len=${text.length}`);
        if (text.length > 0) {
          VoiceCoPilotService.latestTranscript = text;
          if (VoiceCoPilotService.onPartialCb !== null) {
            VoiceCoPilotService.onPartialCb(text);
          }
        }
        if ((result.isFinal || result.isLast) && !VoiceCoPilotService.finalDelivered) {
          VoiceCoPilotService.listening = false;
          if (VoiceCoPilotService.latestTranscript.length > 0) {
            VoiceCoPilotService.finalDelivered = true;
            const cb: SpeechTextCallback | null = VoiceCoPilotService.onFinalCb;
            if (cb !== null) {
              cb(VoiceCoPilotService.latestTranscript);
            }
          }
        }
      },
      onComplete(sid: string, eventMessage: string): void {
        VoiceCoPilotService.listening = false;
        p2Info(TAG, `ASR onComplete session=${sid} msg=${eventMessage}`);
        if (!VoiceCoPilotService.finalDelivered && VoiceCoPilotService.latestTranscript.length > 0) {
          VoiceCoPilotService.finalDelivered = true;
          const cb: SpeechTextCallback | null = VoiceCoPilotService.onFinalCb;
          if (cb !== null) {
            cb(VoiceCoPilotService.latestTranscript);
          }
        }
      },
      onError(sid: string, errorCode: number, errorMessage: string): void {
        VoiceCoPilotService.listening = false;
        p2Warn(TAG, `ASR onError session=${sid} code=${errorCode} msg=${errorMessage}`);
        const cb: SpeechErrorCallback | null = VoiceCoPilotService.onErrorCb;
        if (cb !== null) {
          const friendly: string = errorMessage.trim().length > 0
            ? errorMessage.trim()
            : `Speech recognition error (${errorCode})`;
          cb(friendly);
        }
      }
    };

    try {
      engine.setListener(listener);

      const audioInfo: speechRecognizer.AudioInfo = {
        audioType: 'pcm',
        sampleRate: ASR_SAMPLE_RATE,
        soundChannel: ASR_SOUND_CHANNEL,
        sampleBit: ASR_SAMPLE_BIT
      };
      // recognitionMode: 0 enables real-time built-in microphone capture via CoreSpeechKit.
      const startExtraParams: Record<string, Object> = {
        'recognitionMode': 0,
        'vadBegin': ASR_VAD_BEGIN_MS,
        'vadEnd': ASR_VAD_END_MS,
        'maxAudioDuration': ASR_MAX_DURATION_MS
      };
      const startParams: speechRecognizer.StartParams = {
        sessionId: sessionId,
        audioInfo: audioInfo,
        extraParams: startExtraParams
      };

      engine.startListening(startParams);
      VoiceCoPilotService.listening = true;
      p2Info(TAG, `REAL CoreSpeechKit ASR listening started (session=${sessionId})`);
      return true;
    } catch (err) {
      VoiceCoPilotService.listening = false;
      const bizErr: BusinessError = err as BusinessError;
      const msg: string = `Failed to start voice recognition (code ${bizErr.code})`;
      p2Error(TAG, `startListening failed: code=${bizErr.code} msg=${bizErr.message}`);
      onError(msg);
      return false;
    }
  }

  static stopListening(): void {
    const engine: speechRecognizer.SpeechRecognitionEngine | null = VoiceCoPilotService.asrEngine;
    const sid: string = VoiceCoPilotService.activeSessionId;
    VoiceCoPilotService.listening = false;

    if (engine === null || sid.length === 0) {
      return;
    }

    try {
      engine.finish(sid);
      p2Info(TAG, `ASR finish requested (session=${sid})`);
    } catch (finishErr) {
      const bizErr: BusinessError = finishErr as BusinessError;
      p2Warn(TAG, `ASR finish warning: code=${bizErr.code} msg=${bizErr.message}`);
      try {
        engine.cancel(sid);
      } catch (_cancelErr) {
        // Ignore secondary cancel errors on teardown.
      }
    }
  }

  static shutdown(): void {
    VoiceCoPilotService.cancelActiveSession();

    if (VoiceCoPilotService.asrEngine !== null) {
      try {
        VoiceCoPilotService.asrEngine.shutdown();
      } catch (err) {
        const bizErr: BusinessError = err as BusinessError;
        p2Warn(TAG, `ASR shutdown warning: code=${bizErr.code} msg=${bizErr.message}`);
      }
      VoiceCoPilotService.asrEngine = null;
    }

    VoiceCoPilotService.listening = false;
    VoiceCoPilotService.activeSessionId = '';
    VoiceCoPilotService.latestTranscript = '';
    VoiceCoPilotService.finalDelivered = false;
    VoiceCoPilotService.onPartialCb = null;
    VoiceCoPilotService.onFinalCb = null;
    VoiceCoPilotService.onErrorCb = null;
  }

  private static cancelActiveSession(): void {
    const engine: speechRecognizer.SpeechRecognitionEngine | null = VoiceCoPilotService.asrEngine;
    const sid: string = VoiceCoPilotService.activeSessionId;
    VoiceCoPilotService.listening = false;
    if (engine === null || sid.length === 0) {
      return;
    }
    try {
      engine.cancel(sid);
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Warn(TAG, `ASR cancel warning: code=${bizErr.code} msg=${bizErr.message}`);
    }
  }

  private static async ensureAsrEngine(): Promise<speechRecognizer.SpeechRecognitionEngine | null> {
    if (VoiceCoPilotService.asrEngine !== null) {
      return VoiceCoPilotService.asrEngine;
    }

    // Prefer English (en-US) for SIXT voice commands; fall back to zh-CN if en-US model is absent.
    const enEngine: speechRecognizer.SpeechRecognitionEngine | null =
      await VoiceCoPilotService.tryCreateAsrEngine('en-US', '');
    if (enEngine !== null) {
      VoiceCoPilotService.asrEngine = enEngine;
      return enEngine;
    }

    const zhEngine: speechRecognizer.SpeechRecognitionEngine | null =
      await VoiceCoPilotService.tryCreateAsrEngine('zh-CN', 'CN');
    if (zhEngine !== null) {
      VoiceCoPilotService.asrEngine = zhEngine;
      return zhEngine;
    }

    return null;
  }

  private static async tryCreateAsrEngine(
    language: string,
    locate: string
  ): Promise<speechRecognizer.SpeechRecognitionEngine | null> {
    try {
      const extraParams: Record<string, Object> = {
        'recognizerMode': 'short'
      };
      if (locate.length > 0) {
        extraParams['locate'] = locate;
      }
      const initParams: speechRecognizer.CreateEngineParams = {
        language: language,
        online: 1,
        extraParams: extraParams
      };
      const engine: speechRecognizer.SpeechRecognitionEngine =
        await speechRecognizer.createEngine(initParams);
      p2Info(TAG, `CoreSpeechKit ASR engine initialized (${language})`);
      return engine;
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Warn(TAG, `speechRecognizer.createEngine(${language}) failed: code=${bizErr.code} msg=${bizErr.message}`);
      return null;
    }
  }
}
