import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { audio } from '@kit.AudioKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { textToSpeech } from '@kit.CoreSpeechKit';
import { p2Error, p2Info, p2Warn } from './P2Log';
import { PermissionService } from './PermissionService';

const TAG: string = 'VoiceCoPilot';
const CAP_TEXT_TO_SPEECH: string = 'SystemCapability.AI.TextToSpeech';
const CAPTURE_SAMPLE_RATE: number = 16000;
const CAPTURE_CHANNELS: number = 1;
const CAPTURE_BITS_PER_SAMPLE: number = 16;
const CAPTURE_BYTES_PER_SAMPLE: number = CAPTURE_BITS_PER_SAMPLE / 8;
const CAPTURE_BYTES_PER_SEC: number = CAPTURE_SAMPLE_RATE * CAPTURE_CHANNELS * CAPTURE_BYTES_PER_SAMPLE;
const MAX_CAPTURE_SECONDS: number = 15;
const MAX_CAPTURE_BYTES: number = CAPTURE_BYTES_PER_SEC * MAX_CAPTURE_SECONDS; // 480000 bytes (15s @ 16kHz PCM16 mono)
const MIN_CAPTURE_BYTES: number = 6400; // 200ms @ 16kHz PCM16 mono
const LEVEL_THROTTLE_MS: number = 80;
const WAV_HEADER_BYTES: number = 44;

export class RecordedAudio {
  wavBase64: string;
  durationMs: number;
  byteLength: number;

  constructor(wavBase64: string, durationMs: number, byteLength: number) {
    this.wavBase64 = wavBase64;
    this.durationMs = durationMs;
    this.byteLength = byteLength;
  }
}

export type AudioLevelCallback = (rms: number, elapsedMs: number) => void;

function writeAscii(view: DataView, offset: number, text: string): void {
  for (let i: number = 0; i < text.length; i++) {
    view.setUint8(offset + i, text.charCodeAt(i) & 0xFF);
  }
}

// Pure-logic RIFF/WAVE encoder wrapping signed 16-bit little-endian PCM bytes with a 44-byte header.
export function encodePcm16ToWav(
  pcmBytes: Uint8Array,
  sampleRate: number = 16000,
  channels: number = 1
): Uint8Array {
  const bitsPerSample: number = 16;
  const blockAlign: number = channels * (bitsPerSample / 8);
  const byteRate: number = sampleRate * blockAlign;
  const dataSize: number = pcmBytes.byteLength;
  const buffer: ArrayBuffer = new ArrayBuffer(WAV_HEADER_BYTES + dataSize);
  const view: DataView = new DataView(buffer);

  // RIFF chunk descriptor
  writeAscii(view, 0, 'RIFF');
  view.setUint32(4, 36 + dataSize, true);
  writeAscii(view, 8, 'WAVE');

  // fmt sub-chunk (PCM format = 1)
  writeAscii(view, 12, 'fmt ');
  view.setUint32(16, 16, true);
  view.setUint16(20, 1, true);
  view.setUint16(22, channels, true);
  view.setUint32(24, sampleRate, true);
  view.setUint32(28, byteRate, true);
  view.setUint16(32, blockAlign, true);
  view.setUint16(34, bitsPerSample, true);

  // data sub-chunk
  writeAscii(view, 36, 'data');
  view.setUint32(40, dataSize, true);

  const wav: Uint8Array = new Uint8Array(buffer);
  if (dataSize > 0) {
    wav.set(pcmBytes, WAV_HEADER_BYTES);
  }
  return wav;
}

// Native HarmonyOS NEXT Voice Co-Pilot service:
// - Raw microphone capture via @kit.AudioKit (AudioCapturer, PCM16 16kHz mono -> WAV Base64)
//   for cloud LLM Copilot voice understanding (POST /v1/copilot/voice).
// - System TTS via @kit.CoreSpeechKit (textToSpeech) for speaking TripState.spoken_reply aloud,
//   gracefully silent on emulators without voice packs.
export class VoiceCoPilotService {
  private static capturer: audio.AudioCapturer | null = null;
  private static recording: boolean = false;
  private static chunks: Uint8Array[] = [];
  private static capturedBytes: number = 0;
  private static recordStartMs: number = 0;
  private static lastLevelEmitMs: number = 0;
  private static statusMessage: string = '';
  private static onLevelCb: AudioLevelCallback | null = null;

  private static ttsEngine: textToSpeech.TextToSpeechEngine | null = null;
  private static ttsReady: boolean = false;
  private static speakSeq: number = 0;

  static isRecording(): boolean {
    return VoiceCoPilotService.recording;
  }

  static lastStatus(): string {
    return VoiceCoPilotService.statusMessage;
  }

  static ttsAvailable(): boolean {
    try {
      return canIUse(CAP_TEXT_TO_SPEECH);
    } catch (_err) {
      return false;
    }
  }

  static async startRecording(
    ctx: common.UIAbilityContext,
    onLevel?: AudioLevelCallback
  ): Promise<boolean> {
    // Pause any active TTS playback so the microphone does not capture our own prompt.
    VoiceCoPilotService.stopSpeaking();
    VoiceCoPilotService.statusMessage = '';

    if (VoiceCoPilotService.recording || VoiceCoPilotService.capturer !== null) {
      await VoiceCoPilotService.cancelRecording();
    }

    const granted: boolean = await PermissionService.ensurePermissions(['ohos.permission.MICROPHONE'], ctx);
    if (!granted) {
      VoiceCoPilotService.statusMessage = 'Microphone permission denied — enable microphone access or type your request below';
      p2Warn(TAG, VoiceCoPilotService.statusMessage);
      return false;
    }

    const capturer: audio.AudioCapturer | null = await VoiceCoPilotService.createCapturerWithFallback();
    if (capturer === null) {
      VoiceCoPilotService.statusMessage = 'Microphone unavailable on this device — type your request below';
      p2Warn(TAG, VoiceCoPilotService.statusMessage);
      return false;
    }

    VoiceCoPilotService.chunks = [];
    VoiceCoPilotService.capturedBytes = 0;
    VoiceCoPilotService.recordStartMs = Date.now();
    VoiceCoPilotService.lastLevelEmitMs = 0;
    VoiceCoPilotService.onLevelCb = onLevel !== undefined ? onLevel : null;
    VoiceCoPilotService.capturer = capturer;
    VoiceCoPilotService.recording = true;

    try {
      capturer.on('readData', (buf: ArrayBuffer): void => {
        VoiceCoPilotService.handleReadData(buf);
      });
      await capturer.start();
      VoiceCoPilotService.statusMessage = 'Listening...';
      p2Info(TAG, 'REAL AudioKit AudioCapturer recording started (16kHz PCM16 mono)');
      return true;
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Error(TAG, `AudioCapturer start failed: code=${bizErr.code} msg=${bizErr.message}`);
      VoiceCoPilotService.recording = false;
      VoiceCoPilotService.onLevelCb = null;
      VoiceCoPilotService.chunks = [];
      VoiceCoPilotService.capturedBytes = 0;
      VoiceCoPilotService.capturer = null;
      await VoiceCoPilotService.releaseCapturerQuietly(capturer, false);
      VoiceCoPilotService.statusMessage = 'Microphone unavailable on this device — type your request below';
      return false;
    }
  }

  static async stopRecording(): Promise<RecordedAudio | null> {
    const activeCapturer: audio.AudioCapturer | null = VoiceCoPilotService.capturer;
    VoiceCoPilotService.recording = false;
    VoiceCoPilotService.capturer = null;
    VoiceCoPilotService.onLevelCb = null;

    if (activeCapturer !== null) {
      await VoiceCoPilotService.releaseCapturerQuietly(activeCapturer, true);
    }

    const collectedChunks: Uint8Array[] = VoiceCoPilotService.chunks;
    const rawTotalBytes: number = VoiceCoPilotService.capturedBytes;
    VoiceCoPilotService.chunks = [];
    VoiceCoPilotService.capturedBytes = 0;

    // Ensure 16-bit PCM frame alignment.
    const totalBytes: number = rawTotalBytes - (rawTotalBytes % CAPTURE_BYTES_PER_SAMPLE);
    if (totalBytes < MIN_CAPTURE_BYTES) {
      VoiceCoPilotService.statusMessage = 'Recording too short — hold or speak a bit longer';
      p2Warn(TAG, `Audio capture too short: ${totalBytes} bytes (< ${MIN_CAPTURE_BYTES})`);
      return null;
    }

    const pcm: Uint8Array = new Uint8Array(totalBytes);
    let offset: number = 0;
    for (let i: number = 0; i < collectedChunks.length; i++) {
      const chunk: Uint8Array = collectedChunks[i];
      const remaining: number = totalBytes - offset;
      if (remaining <= 0) {
        break;
      }
      if (chunk.byteLength <= remaining) {
        pcm.set(chunk, offset);
        offset += chunk.byteLength;
      } else {
        pcm.set(chunk.subarray(0, remaining), offset);
        offset += remaining;
      }
    }

    const durationMs: number = Math.round((totalBytes / CAPTURE_BYTES_PER_SEC) * 1000);
    const wav: Uint8Array = encodePcm16ToWav(pcm, CAPTURE_SAMPLE_RATE, CAPTURE_CHANNELS);

    try {
      const helper: util.Base64Helper = new util.Base64Helper();
      const wavBase64: string = helper.encodeToStringSync(wav);
      VoiceCoPilotService.statusMessage = '';
      p2Info(TAG, `Audio capture stopped: ${durationMs}ms, ${wav.byteLength} bytes WAV`);
      return new RecordedAudio(wavBase64, durationMs, wav.byteLength);
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Error(TAG, `WAV Base64 encoding failed: code=${bizErr.code} msg=${bizErr.message}`);
      VoiceCoPilotService.statusMessage = 'Failed to encode voice recording — please try again';
      return null;
    }
  }

  static async cancelRecording(): Promise<void> {
    const activeCapturer: audio.AudioCapturer | null = VoiceCoPilotService.capturer;
    VoiceCoPilotService.recording = false;
    VoiceCoPilotService.capturer = null;
    VoiceCoPilotService.onLevelCb = null;
    VoiceCoPilotService.chunks = [];
    VoiceCoPilotService.capturedBytes = 0;
    VoiceCoPilotService.statusMessage = '';

    if (activeCapturer !== null) {
      await VoiceCoPilotService.releaseCapturerQuietly(activeCapturer, true);
    }
  }

  static async speak(text: string): Promise<void> {
    const cleanText: string = text.trim();
    if (cleanText.length === 0) {
      return;
    }

    if (!VoiceCoPilotService.ttsAvailable()) {
      p2Warn(TAG, 'CoreSpeechKit TTS SystemCapability unavailable on this device');
      return;
    }

    try {
      const ready: boolean = await VoiceCoPilotService.ensureTtsEngine();
      if (!ready || VoiceCoPilotService.ttsEngine === null) {
        p2Warn(TAG, 'CoreSpeechKit TTS engine unavailable (expected on emulator without voice packs)');
        return;
      }

      try {
        if (VoiceCoPilotService.ttsEngine.isBusy()) {
          VoiceCoPilotService.ttsEngine.stop();
        }
      } catch (_stopErr) {
        // Proceed with speaking even if stop/isBusy reports idle state.
      }

      VoiceCoPilotService.speakSeq += 1;
      const speakParams: textToSpeech.SpeakParams = {
        requestId: `copilot-${Date.now()}-${VoiceCoPilotService.speakSeq}`
      };
      VoiceCoPilotService.ttsEngine.speak(cleanText, speakParams);
      p2Info(TAG, `REAL CoreSpeechKit TTS speaking (${cleanText.length} chars)`);
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Warn(TAG, `CoreSpeechKit TTS speak failed: code=${bizErr.code} msg=${bizErr.message}`);
    }
  }

  static stopSpeaking(): void {
    if (VoiceCoPilotService.ttsEngine === null) {
      return;
    }
    try {
      VoiceCoPilotService.ttsEngine.stop();
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Warn(TAG, `TTS stop warning: code=${bizErr.code} msg=${bizErr.message}`);
    }
  }

  static async shutdown(): Promise<void> {
    await VoiceCoPilotService.cancelRecording();

    if (VoiceCoPilotService.ttsEngine !== null) {
      try {
        VoiceCoPilotService.ttsEngine.stop();
        VoiceCoPilotService.ttsEngine.shutdown();
      } catch (err) {
        const bizErr: BusinessError = err as BusinessError;
        p2Warn(TAG, `TTS shutdown warning: code=${bizErr.code} msg=${bizErr.message}`);
      }
      VoiceCoPilotService.ttsEngine = null;
    }

    VoiceCoPilotService.ttsReady = false;
  }

  private static handleReadData(buf: ArrayBuffer): void {
    if (!VoiceCoPilotService.recording || buf.byteLength === 0) {
      return;
    }
    const remaining: number = MAX_CAPTURE_BYTES - VoiceCoPilotService.capturedBytes;
    if (remaining <= 0) {
      return;
    }

    const copyLen: number = buf.byteLength <= remaining ? buf.byteLength : remaining;
    const chunk: Uint8Array = new Uint8Array(copyLen);
    chunk.set(new Uint8Array(buf, 0, copyLen));
    VoiceCoPilotService.chunks.push(chunk);
    VoiceCoPilotService.capturedBytes += copyLen;

    const cb: AudioLevelCallback | null = VoiceCoPilotService.onLevelCb;
    if (cb === null) {
      return;
    }

    const now: number = Date.now();
    if (
      VoiceCoPilotService.lastLevelEmitMs === 0 ||
      now - VoiceCoPilotService.lastLevelEmitMs >= LEVEL_THROTTLE_MS
    ) {
      VoiceCoPilotService.lastLevelEmitMs = now;
      const rms: number = VoiceCoPilotService.computePcm16Rms(chunk);
      const elapsedMs: number = Math.max(0, now - VoiceCoPilotService.recordStartMs);
      try {
        cb(rms, elapsedMs);
      } catch (_cbErr) {
        // Ignore callback exceptions so audio capture remains stable.
      }
    }
  }

  private static computePcm16Rms(pcmChunk: Uint8Array): number {
    const sampleCount: number = Math.floor(pcmChunk.byteLength / CAPTURE_BYTES_PER_SAMPLE);
    if (sampleCount === 0) {
      return 0;
    }
    const view: DataView = new DataView(pcmChunk.buffer, pcmChunk.byteOffset, pcmChunk.byteLength);
    let sumSq: number = 0;
    for (let i: number = 0; i < sampleCount; i++) {
      const sample: number = view.getInt16(i * CAPTURE_BYTES_PER_SAMPLE, true) / 32768.0;
      sumSq += sample * sample;
    }
    const rms: number = Math.sqrt(sumSq / sampleCount);
    return rms > 1 ? 1 : rms;
  }

  private static async createCapturerWithFallback(): Promise<audio.AudioCapturer | null> {
    const micCapturer: audio.AudioCapturer | null =
      await VoiceCoPilotService.tryCreateCapturer(audio.SourceType.SOURCE_TYPE_MIC);
    if (micCapturer !== null) {
      return micCapturer;
    }
    return VoiceCoPilotService.tryCreateCapturer(audio.SourceType.SOURCE_TYPE_VOICE_RECOGNITION);
  }

  private static async tryCreateCapturer(source: audio.SourceType): Promise<audio.AudioCapturer | null> {
    const streamInfo: audio.AudioStreamInfo = {
      samplingRate: audio.AudioSamplingRate.SAMPLE_RATE_16000,
      channels: audio.AudioChannel.CHANNEL_1,
      sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
      encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW
    };
    const capturerInfo: audio.AudioCapturerInfo = {
      source: source,
      capturerFlags: 0
    };
    const options: audio.AudioCapturerOptions = {
      streamInfo: streamInfo,
      capturerInfo: capturerInfo
    };
    try {
      const capturer: audio.AudioCapturer = await audio.createAudioCapturer(options);
      p2Info(TAG, `AudioKit AudioCapturer created (source=${source})`);
      return capturer;
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Warn(TAG, `audio.createAudioCapturer(source=${source}) failed: code=${bizErr.code} msg=${bizErr.message}`);
      return null;
    }
  }

  private static async releaseCapturerQuietly(
    capturer: audio.AudioCapturer,
    shouldStop: boolean
  ): Promise<void> {
    try {
      try {
        capturer.off('readData');
      } catch (_offErr) {
        // Ignore if listener was not registered.
      }
      if (shouldStop) {
        try {
          await capturer.stop();
        } catch (stopErr) {
          const bizErr: BusinessError = stopErr as BusinessError;
          p2Warn(TAG, `AudioCapturer stop warning: code=${bizErr.code} msg=${bizErr.message}`);
        }
      }
    } finally {
      try {
        await capturer.release();
      } catch (relErr) {
        const bizErr: BusinessError = relErr as BusinessError;
        p2Warn(TAG, `AudioCapturer release warning: code=${bizErr.code} msg=${bizErr.message}`);
      }
    }
  }

  private static async ensureTtsEngine(): Promise<boolean> {
    if (VoiceCoPilotService.ttsReady && VoiceCoPilotService.ttsEngine !== null) {
      return true;
    }

    // Prefer English (en-US) first; fall back to zh-CN if en-US voice pack is unavailable.
    const createdEn: boolean = await VoiceCoPilotService.tryCreateTtsEngine('en-US', 0);
    if (createdEn) {
      return true;
    }
    return VoiceCoPilotService.tryCreateTtsEngine('zh-CN', 0);
  }

  private static async tryCreateTtsEngine(language: string, person: number): Promise<boolean> {
    try {
      const params: textToSpeech.CreateEngineParams = {
        language: language,
        person: person,
        online: 1
      };
      const engine: textToSpeech.TextToSpeechEngine = await textToSpeech.createEngine(params);
      const listener: textToSpeech.SpeakListener = {
        onStart(requestId: string, _response: textToSpeech.StartResponse): void {
          p2Info(TAG, `TTS onStart id=${requestId}`);
        },
        onComplete(requestId: string, _response: textToSpeech.CompleteResponse): void {
          p2Info(TAG, `TTS onComplete id=${requestId}`);
        },
        onStop(requestId: string, _response: textToSpeech.StopResponse): void {
          p2Info(TAG, `TTS onStop id=${requestId}`);
        },
        onError(requestId: string, errorCode: number, errorMessage: string): void {
          p2Warn(TAG, `TTS onError id=${requestId} code=${errorCode} msg=${errorMessage}`);
        }
      };
      engine.setListener(listener);
      VoiceCoPilotService.ttsEngine = engine;
      VoiceCoPilotService.ttsReady = true;
      p2Info(TAG, `CoreSpeechKit TTS engine initialized (${language})`);
      return true;
    } catch (err) {
      const bizErr: BusinessError = err as BusinessError;
      p2Warn(TAG, `textToSpeech.createEngine(${language}) failed: code=${bizErr.code} msg=${bizErr.message}`);
      return false;
    }
  }
}
