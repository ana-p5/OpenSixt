import { common } from '@kit.AbilityKit';
import { VoiceCoPilotService } from '../services/VoiceCoPilotService';
import {
  COLOR_CARD,
  COLOR_ELEVATED,
  COLOR_HAIRLINE,
  COLOR_MUTED,
  COLOR_OBSIDIAN,
  COLOR_ORANGE,
  COLOR_ORANGE_DIM,
  COLOR_SURFACE,
  COLOR_TEXT_PRIMARY,
  COLOR_TEXT_SECONDARY
} from './Theme';

const QUICK_CHIPS_STAGED: string[] = [
  'Upgrade car',
  'Add ski rack',
  'Unlimited km',
  'Lock it in'
];

const QUICK_CHIPS_CONFIRMED: string[] = [
  'Add ski rack',
  'Add co-driver',
  'Unlimited km'
];

function isConfirmCommand(text: string): boolean {
  const lower: string = text.trim().toLowerCase();
  return lower === 'lock it in' ||
    lower.includes('lock it in') ||
    lower === 'confirm' ||
    lower === 'confirm booking' ||
    lower === 'confirm trip' ||
    lower === 'book it';
}

// Multimodal Voice & Text Co-Pilot bar powered by @kit.CoreSpeechKit ASR + TTS
// with 1-tap quick-action chips and text input for noisy demo environments.
@Component
export struct VoiceCopilotBar {
  @Prop busy: boolean = false;
  @Prop autoSpeak: boolean = true;
  @Prop spokenReply: string = '';
  @Prop isStaged: boolean = true;
  @Prop asrSupported: boolean = false;
  @Prop ttsSupported: boolean = false;

  onSendPrompt: (text: string) => void = (_text: string): void => {};
  onConfirmIntent: () => void = (): void => {};
  onToggleAutoSpeak: (enabled: boolean) => void = (_enabled: boolean): void => {};
  onSpeakReply: () => void = (): void => {};

  @State inputText: string = '';
  @State listening: boolean = false;
  @State partialTranscript: string = '';
  @State voiceNote: string = '';
  @State pulseOn: boolean = false;

  private pulseTimer: number = -1;

  aboutToDisappear(): void {
    this.stopPulse();
    if (this.listening) {
      VoiceCoPilotService.stopListening();
      this.listening = false;
    }
  }

  private ctx(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private startPulse(): void {
    this.stopPulse();
    this.pulseOn = true;
    this.pulseTimer = setInterval((): void => {
      this.pulseOn = !this.pulseOn;
    }, 550);
  }

  private stopPulse(): void {
    if (this.pulseTimer >= 0) {
      clearInterval(this.pulseTimer);
      this.pulseTimer = -1;
    }
    this.pulseOn = false;
  }

  private dispatchPrompt(rawText: string): void {
    const clean: string = rawText.trim();
    if (clean.length === 0 || this.busy) {
      return;
    }
    this.inputText = '';
    this.partialTranscript = '';
    if (this.isStaged && isConfirmCommand(clean)) {
      this.voiceNote = 'Routing "Lock it in" to booking confirmation…';
      this.onConfirmIntent();
      return;
    }
    this.voiceNote = '';
    this.onSendPrompt(clean);
  }

  private async toggleMic(): Promise<void> {
    if (this.busy) {
      return;
    }
    if (this.listening) {
      VoiceCoPilotService.stopListening();
      this.listening = false;
      this.stopPulse();
      const pending: string = this.partialTranscript.trim();
      if (pending.length > 0) {
        this.dispatchPrompt(pending);
      } else {
        this.voiceNote = 'Stopped listening.';
      }
      return;
    }

    this.voiceNote = '';
    this.partialTranscript = '';
    VoiceCoPilotService.stopSpeaking();

    const started: boolean = await VoiceCoPilotService.startListening(
      this.ctx(),
      (partial: string): void => {
        this.partialTranscript = partial;
      },
      (finalText: string): void => {
        this.listening = false;
        this.stopPulse();
        const trimmed: string = finalText.trim();
        if (trimmed.length > 0) {
          this.partialTranscript = trimmed;
          this.dispatchPrompt(trimmed);
        } else {
          this.voiceNote = 'No speech detected. Try a quick chip or type below.';
        }
      },
      (message: string): void => {
        this.listening = false;
        this.stopPulse();
        this.voiceNote = message.length > 0
          ? `${message} — use quick chips or text input below.`
          : 'On-device ASR unavailable here — use quick chips or text input below.';
      }
    );

    if (started) {
      this.listening = true;
      this.startPulse();
    } else if (this.voiceNote.length === 0) {
      this.voiceNote = 'Speech recognition unavailable on this device — use quick chips or text input below.';
    }
  }

  private activeChips(): string[] {
    return this.isStaged ? QUICK_CHIPS_STAGED : QUICK_CHIPS_CONFIRMED;
  }

  build() {
    Column({ space: 12 }) {
      // Header row: Co-Pilot label + TTS auto-speak toggle & Speak button
      Row({ space: 8 }) {
        Column({ space: 2 }) {
          Text('VOICE CO-PILOT')
            .fontSize(11)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_ORANGE)
            .letterSpacing(1.2)
          Text(this.asrSupported && this.ttsSupported
            ? 'CoreSpeechKit ASR · TTS'
            : (this.ttsSupported ? 'CoreSpeechKit TTS · Text & Chips' : 'Text & Chips · Emulator fallback'))
            .fontSize(11)
            .fontColor(COLOR_MUTED)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Row({ space: 6 }) {
          Text('Auto-TTS')
            .fontSize(11)
            .fontColor(COLOR_TEXT_SECONDARY)
          Toggle({ type: ToggleType.Switch, isOn: this.autoSpeak })
            .selectedColor(COLOR_ORANGE)
            .width(38)
            .height(22)
            .onChange((isOn: boolean): void => {
              this.onToggleAutoSpeak(isOn);
            })
        }

        if (this.spokenReply.length > 0) {
          Button('Speak', { type: ButtonType.Capsule })
            .height(28)
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor(COLOR_TEXT_PRIMARY)
            .backgroundColor(COLOR_ELEVATED)
            .border({ width: 1, color: COLOR_HAIRLINE })
            .padding({ left: 10, right: 10 })
            .onClick((): void => {
              this.onSpeakReply();
            })
        }
      }
      .width('100%')

      // Spoken reply bubble from backend Co-Pilot
      if (this.spokenReply.length > 0) {
        Text(`"${this.spokenReply}"`)
          .fontSize(13)
          .fontColor(COLOR_TEXT_PRIMARY)
          .lineHeight(19)
          .width('100%')
          .padding({ left: 12, right: 12, top: 10, bottom: 10 })
          .backgroundColor(COLOR_SURFACE)
          .borderRadius(10)
          .border({ width: 1, color: COLOR_HAIRLINE })
      }

      // Live listening status + partial transcript preview
      if (this.listening || this.partialTranscript.length > 0) {
        Row({ space: 10 }) {
          Circle({ width: 10, height: 10 })
            .fill(COLOR_ORANGE)
            .opacity(this.pulseOn ? 1.0 : 0.3)
          Text(this.partialTranscript.length > 0
            ? this.partialTranscript
            : 'Listening… say "Upgrade car", "Add ski rack", or "Lock it in"')
            .fontSize(13)
            .fontColor(COLOR_TEXT_PRIMARY)
            .layoutWeight(1)
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 8, bottom: 8 })
        .backgroundColor(COLOR_ORANGE_DIM)
        .borderRadius(10)
        .border({ width: 1, color: COLOR_ORANGE })
      }

      // Graceful ASR note / fallback hint
      if (this.voiceNote.length > 0) {
        Text(this.voiceNote)
          .fontSize(12)
          .fontColor(COLOR_MUTED)
          .width('100%')
      }

      // 1-tap quick-action chips for noisy demo halls
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(this.activeChips(), (chip: string) => {
          Button(chip, { type: ButtonType.Capsule })
            .height(32)
            .fontSize(12)
            .fontWeight(chip === 'Lock it in' ? FontWeight.Bold : FontWeight.Medium)
            .fontColor(chip === 'Lock it in' ? COLOR_OBSIDIAN : COLOR_TEXT_PRIMARY)
            .backgroundColor(chip === 'Lock it in' ? COLOR_ORANGE : COLOR_ELEVATED)
            .border({ width: 1, color: chip === 'Lock it in' ? COLOR_ORANGE : COLOR_HAIRLINE })
            .padding({ left: 12, right: 12 })
            .margin({ right: 8, bottom: 8 })
            .enabled(!this.busy)
            .onClick((): void => {
              this.dispatchPrompt(chip);
            })
        }, (chip: string): string => chip)
      }
      .width('100%')

      // Mic button + compact text input + Send CTA
      Row({ space: 8 }) {
        Button(this.listening ? 'Stop' : 'Mic', { type: ButtonType.Capsule })
          .height(42)
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_TEXT_PRIMARY)
          .backgroundColor(this.listening ? COLOR_ORANGE : COLOR_ELEVATED)
          .border({ width: this.listening ? 2 : 1, color: this.listening ? COLOR_TEXT_PRIMARY : COLOR_ORANGE })
          .padding({ left: 14, right: 14 })
          .opacity(this.listening && this.pulseOn ? 0.85 : 1.0)
          .enabled(!this.busy)
          .onClick((): void => {
            this.toggleMic();
          })

        TextInput({ text: this.inputText, placeholder: 'Ask Co-Pilot (e.g. "Add ski rack")' })
          .layoutWeight(1)
          .height(42)
          .fontSize(13)
          .fontColor(COLOR_TEXT_PRIMARY)
          .placeholderColor(COLOR_MUTED)
          .backgroundColor(COLOR_OBSIDIAN)
          .border({ width: 1, color: COLOR_HAIRLINE })
          .borderRadius(21)
          .padding({ left: 14, right: 14 })
          .onChange((val: string): void => {
            this.inputText = val;
          })
          .onSubmit((): void => {
            this.dispatchPrompt(this.inputText);
          })

        Button(this.busy ? '…' : 'Send', { type: ButtonType.Capsule })
          .height(42)
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_TEXT_PRIMARY)
          .backgroundColor(COLOR_ORANGE)
          .padding({ left: 16, right: 16 })
          .enabled(!this.busy && this.inputText.trim().length > 0)
          .onClick((): void => {
            this.dispatchPrompt(this.inputText);
          })
      }
      .width('100%')
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(16)
    .backgroundColor(COLOR_CARD)
    .borderRadius(16)
    .border({ width: 1, color: COLOR_HAIRLINE })
  }
}
