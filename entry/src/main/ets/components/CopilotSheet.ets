// Conversational Voice + Text Copilot overlay for SIXT Sixth Sense.
// Sleek dark obsidian automotive HUD matching tripOptionsOverlay and ProfileSwitcherSection.
import {
  COLOR_CARD,
  COLOR_ELEVATED,
  COLOR_GREEN,
  COLOR_HAIRLINE,
  COLOR_MUTED,
  COLOR_OBSIDIAN,
  COLOR_ORANGE,
  COLOR_ORANGE_DIM,
  COLOR_SURFACE,
  COLOR_TEXT_PRIMARY,
  COLOR_TEXT_SECONDARY,
  SPACE_GUTTER,
  TOP_BAR_HEIGHT,
  TYPE_CAPTION,
  TYPE_SUB
} from './Theme';

export class CopilotChatTurn {
  id: string;
  role: string;
  text: string;
  actions: string[];
  viaVoice: boolean;

  constructor(
    id: string,
    role: string,
    text: string,
    actions: string[] = [],
    viaVoice: boolean = false
  ) {
    this.id = id;
    this.role = role;
    this.text = text;
    this.actions = actions;
    this.viaVoice = viaVoice;
  }
}

const STAGED_STARTERS: string[] = [
  'Switch to an electric car',
  'Add a ski rack & full protection',
  'Pick up 2 hours later'
];

const CONFIRMED_STARTERS: string[] = [
  'Add a co-driver',
  "What's the weather at my destination?",
  'Flight delayed by 2 hours'
];

function formatRecordingTimer(ms: number): string {
  const totalSec: number = Math.max(0, Math.floor(ms / 1000));
  const mins: number = Math.floor(totalSec / 60);
  const secs: number = totalSec % 60;
  const secStr: string = secs < 10 ? `0${secs}` : `${secs}`;
  return `${mins}:${secStr}`;
}

function barHeight(level: number, weight: number): number {
  const clamped: number = Math.max(0, Math.min(1, level));
  const minH: number = 6;
  const maxH: number = 22;
  return Math.round(minH + clamped * weight * (maxH - minH));
}

@Component
export struct CopilotSheet {
  @Prop tripTitle: string = '';
  @Prop tripSubtitle: string = '';
  @Prop tripStatus: string = 'staged';
  @Prop @Watch('onThreadUpdated') turns: CopilotChatTurn[] = [];
  @Prop recording: boolean = false;
  @Prop @Watch('onThreadUpdated') thinking: boolean = false;
  @Prop micLevel: number = 0;
  @Prop recordingMs: number = 0;
  @Prop statusNote: string = '';
  @Prop voiceMuted: boolean = false;

  onToggleRecord: () => void = (): void => {};
  onCancelRecord: () => void = (): void => {};
  onSendText: (text: string) => void = (_text: string): void => {};
  onToggleMute: () => void = (): void => {};
  onClose: () => void = (): void => {};

  @State draftText: string = '';

  private scroller: Scroller = new Scroller();
  private scrollTimer: number = -1;

  aboutToDisappear(): void {
    if (this.scrollTimer !== -1) {
      clearTimeout(this.scrollTimer);
      this.scrollTimer = -1;
    }
  }

  onThreadUpdated(): void {
    if (this.scrollTimer !== -1) {
      clearTimeout(this.scrollTimer);
    }
    this.scrollTimer = setTimeout((): void => {
      this.scrollTimer = -1;
      this.scroller.scrollEdge(Edge.Bottom);
    }, 60);
  }

  private micButtonShadow(): ShadowOptions {
    const level: number = Math.max(0, Math.min(1, this.micLevel));
    const opts: ShadowOptions = {
      radius: this.recording ? Math.round(10 + level * 16) : 0,
      color: this.recording ? COLOR_ORANGE : '#00000000',
      offsetX: 0,
      offsetY: 0
    };
    return opts;
  }

  private headerSubtitle(): string {
    const title: string = this.tripTitle.trim();
    const sub: string = this.tripSubtitle.trim();
    if (title.length > 0 && sub.length > 0) {
      return `${title} · ${sub}`;
    }
    return title.length > 0 ? title : sub;
  }

  private starterPrompts(): string[] {
    return this.tripStatus === 'confirmed' ? CONFIRMED_STARTERS : STAGED_STARTERS;
  }

  private submitDraft(): void {
    const clean: string = this.draftText.trim();
    if (clean.length === 0 || this.thinking || this.recording) {
      return;
    }
    this.draftText = '';
    this.onSendText(clean);
  }

  @Builder
  headerBar() {
    Row({ space: 10 }) {
      Column({ space: 2 }) {
        Text('Ask SIXT')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_TEXT_PRIMARY)
          .maxLines(1)
        if (this.headerSubtitle().length > 0) {
          Text(this.headerSubtitle())
            .fontSize(TYPE_CAPTION)
            .fontColor(COLOR_TEXT_SECONDARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Row({ space: 6 }) {
        Column()
          .width(6)
          .height(6)
          .borderRadius(3)
          .backgroundColor(this.voiceMuted ? COLOR_MUTED : COLOR_GREEN)
        Text(this.voiceMuted ? 'Muted' : 'Voice')
          .fontSize(TYPE_CAPTION)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.voiceMuted ? COLOR_MUTED : COLOR_TEXT_SECONDARY)
      }
      .height(30)
      .padding({ left: 10, right: 10 })
      .borderRadius(15)
      .backgroundColor(COLOR_ELEVATED)
      .border({ width: 1, color: COLOR_HAIRLINE })
      .alignItems(VerticalAlign.Center)
      .onClick((): void => {
        this.onToggleMute();
      })

      Text('Done')
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(COLOR_ORANGE)
        .padding({ left: 6, top: 8, bottom: 8 })
        .onClick((): void => {
          this.onClose();
        })
    }
    .width('100%')
    .height(TOP_BAR_HEIGHT + 16)
    .padding({ left: SPACE_GUTTER, right: SPACE_GUTTER, top: 8, bottom: 6 })
    .alignItems(VerticalAlign.Center)
    .border({ width: { bottom: 1 }, color: COLOR_HAIRLINE })
  }

  @Builder
  welcomeCard() {
    Column({ space: 14 }) {
      Column({ space: 6 }) {
        Text('SIXT COPILOT')
          .fontSize(11)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_ORANGE)
          .letterSpacing(1.2)
        Text('Tell me what to adjust — car, dates, pickup time, add-ons, or ask anything in English or German.')
          .fontSize(TYPE_SUB)
          .fontColor(COLOR_TEXT_PRIMARY)
          .lineHeight(21)
          .width('100%')
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)

      Column({ space: 8 }) {
        ForEach(this.starterPrompts(), (prompt: string) => {
          Row({ space: 8 }) {
            Text(prompt)
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(COLOR_TEXT_PRIMARY)
              .maxLines(2)
              .layoutWeight(1)
            Text('→')
              .fontSize(13)
              .fontWeight(FontWeight.Bold)
              .fontColor(COLOR_ORANGE)
          }
          .width('100%')
          .padding({ left: 14, right: 14, top: 11, bottom: 11 })
          .backgroundColor(COLOR_ELEVATED)
          .borderRadius(12)
          .border({ width: 1, color: COLOR_HAIRLINE })
          .opacity(this.thinking || this.recording ? 0.5 : 1)
          .onClick((): void => {
            if (!this.thinking && !this.recording) {
              this.onSendText(prompt);
            }
          })
        }, (prompt: string, idx: number): string => `starter-${this.tripStatus}-${idx}-${prompt}`)
      }
      .width('100%')
    }
    .width('100%')
    .padding(16)
    .backgroundColor(COLOR_CARD)
    .borderRadius(16)
    .border({ width: 1, color: COLOR_HAIRLINE })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  userBubble(turn: CopilotChatTurn) {
    Row() {
      Column({ space: 4 }) {
        if (turn.viaVoice) {
          Row({ space: 4 }) {
            SymbolGlyph($r('sys.symbol.mic'))
              .fontSize(11)
              .fontColor([COLOR_ORANGE])
            Text('Voice')
              .fontSize(10)
              .fontWeight(FontWeight.Medium)
              .fontColor(COLOR_MUTED)
          }
          .alignItems(VerticalAlign.Center)
        }
        Text(turn.text)
          .fontSize(TYPE_SUB)
          .fontColor(COLOR_TEXT_PRIMARY)
          .lineHeight(20)
      }
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 14, right: 14, top: 10, bottom: 10 })
      .backgroundColor(COLOR_ELEVATED)
      .borderRadius({ topLeft: 16, topRight: 16, bottomLeft: 16, bottomRight: 4 })
      .border({ width: 1, color: '#3A322D' })
      .constraintSize({ maxWidth: '84%' })
    }
    .width('100%')
    .justifyContent(FlexAlign.End)
  }

  @Builder
  assistantBubble(turn: CopilotChatTurn) {
    Row() {
      Column({ space: 8 }) {
        Text('SIXT')
          .fontSize(10)
          .fontWeight(FontWeight.Bold)
          .fontColor(COLOR_ORANGE)
          .letterSpacing(0.9)

        if (turn.text.length > 0) {
          Text(turn.text)
            .fontSize(TYPE_SUB)
            .fontColor(COLOR_TEXT_PRIMARY)
            .lineHeight(20)
        }

        if (turn.actions.length > 0) {
          Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center }) {
            ForEach(turn.actions, (action: string) => {
              Row({ space: 5 }) {
                SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
                  .fontSize(12)
                  .fontColor([COLOR_ORANGE])
                Text(action)
                  .fontSize(11)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(COLOR_ORANGE)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .padding({ left: 8, right: 9, top: 4, bottom: 4 })
              .backgroundColor(COLOR_ORANGE_DIM)
              .borderRadius(10)
              .border({ width: 1, color: '#66FF5F00' })
              .margin({ right: 6, bottom: 6 })
              .alignItems(VerticalAlign.Center)
            }, (action: string, idx: number): string => `${turn.id}-act-${idx}-${action}`)
          }
          .width('100%')
        }
      }
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 14, right: 14, top: 11, bottom: 11 })
      .backgroundColor(COLOR_CARD)
      .borderRadius({ topLeft: 16, topRight: 16, bottomRight: 16, bottomLeft: 4 })
      .border({ width: 1, color: COLOR_HAIRLINE })
      .constraintSize({ maxWidth: '88%' })
    }
    .width('100%')
    .justifyContent(FlexAlign.Start)
  }

  @Builder
  thinkingBubble() {
    Row() {
      Row({ space: 10 }) {
        LoadingProgress()
          .width(18)
          .height(18)
          .color(COLOR_ORANGE)
        Text('SIXT Copilot is updating your trip…')
          .fontSize(13)
          .fontColor(COLOR_TEXT_SECONDARY)
      }
      .padding({ left: 14, right: 16, top: 11, bottom: 11 })
      .backgroundColor(COLOR_CARD)
      .borderRadius({ topLeft: 16, topRight: 16, bottomRight: 16, bottomLeft: 4 })
      .border({ width: 1, color: COLOR_HAIRLINE })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .justifyContent(FlexAlign.Start)
  }

  @Builder
  recordingStrip() {
    Row({ space: 10 }) {
      // Live 5-bar RMS audio level meter
      Row({ space: 3 }) {
        Column()
          .width(3)
          .height(barHeight(this.micLevel, 0.55))
          .borderRadius(2)
          .backgroundColor(COLOR_ORANGE)
        Column()
          .width(3)
          .height(barHeight(this.micLevel, 0.85))
          .borderRadius(2)
          .backgroundColor(COLOR_ORANGE)
        Column()
          .width(3)
          .height(barHeight(this.micLevel, 1.0))
          .borderRadius(2)
          .backgroundColor(COLOR_ORANGE)
        Column()
          .width(3)
          .height(barHeight(this.micLevel, 0.8))
          .borderRadius(2)
          .backgroundColor(COLOR_ORANGE)
        Column()
          .width(3)
          .height(barHeight(this.micLevel, 0.5))
          .borderRadius(2)
          .backgroundColor(COLOR_ORANGE)
      }
      .height(24)
      .alignItems(VerticalAlign.Center)

      Text(formatRecordingTimer(this.recordingMs))
        .fontSize(13)
        .fontWeight(FontWeight.Bold)
        .fontColor(COLOR_ORANGE)

      Text('Listening… tap mic to send')
        .fontSize(13)
        .fontColor(COLOR_TEXT_PRIMARY)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)

      Text('Cancel')
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor(COLOR_MUTED)
        .padding({ left: 8, right: 2, top: 4, bottom: 4 })
        .onClick((): void => {
          this.onCancelRecord();
        })
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 10, bottom: 10 })
    .backgroundColor(COLOR_ORANGE_DIM)
    .borderRadius(14)
    .border({ width: 1, color: COLOR_ORANGE })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  composerBar() {
    Column({ space: 8 }) {
      if (this.recording) {
        this.recordingStrip()
      }

      if (this.statusNote.length > 0) {
        Text(this.statusNote)
          .fontSize(TYPE_CAPTION)
          .fontColor(COLOR_ORANGE)
          .textAlign(TextAlign.Center)
          .maxLines(2)
          .width('100%')
      }

      Row({ space: 8 }) {
        TextInput({ text: this.draftText, placeholder: 'Ask in English or German…' })
          .layoutWeight(1)
          .height(46)
          .fontSize(14)
          .fontColor(COLOR_TEXT_PRIMARY)
          .placeholderColor(COLOR_MUTED)
          .backgroundColor(COLOR_ELEVATED)
          .border({ width: 1, color: COLOR_HAIRLINE })
          .borderRadius(23)
          .padding({ left: 14, right: 14 })
          .enterKeyType(EnterKeyType.Send)
          .enabled(!this.thinking && !this.recording)
          .onChange((val: string): void => {
            this.draftText = val;
          })
          .onSubmit((): void => {
            this.submitDraft();
          })

        if (this.draftText.trim().length > 0 && !this.recording) {
          Button('Send', { type: ButtonType.Capsule })
            .height(46)
            .fontSize(13)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_TEXT_PRIMARY)
            .backgroundColor(COLOR_ORANGE)
            .padding({ left: 16, right: 16 })
            .enabled(!this.thinking)
            .opacity(this.thinking ? 0.5 : 1)
            .onClick((): void => {
              this.submitDraft();
            })
        }

        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.mic'))
            .fontSize(20)
            .fontColor([this.recording ? COLOR_TEXT_PRIMARY : COLOR_ORANGE])
        }
        .width(46)
        .height(46)
        .backgroundColor(this.recording ? COLOR_ORANGE : COLOR_ELEVATED)
        .border({ width: 1.5, color: COLOR_ORANGE })
        .shadow(this.micButtonShadow())
        .enabled(!this.thinking)
        .opacity(this.thinking ? 0.45 : 1)
        .onClick((): void => {
          this.onToggleRecord();
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding({ left: SPACE_GUTTER, right: SPACE_GUTTER, top: 10, bottom: 20 })
    .backgroundColor(COLOR_OBSIDIAN)
    .border({ width: { top: 1 }, color: COLOR_HAIRLINE })
  }

  build() {
    Column() {
      this.headerBar()

      Scroll(this.scroller) {
        Column({ space: 12 }) {
          if (this.turns.length === 0) {
            this.welcomeCard()
          } else {
            ForEach(this.turns, (turn: CopilotChatTurn) => {
              if (turn.role === 'user') {
                this.userBubble(turn)
              } else {
                this.assistantBubble(turn)
              }
            }, (turn: CopilotChatTurn): string => turn.id)
          }

          if (this.thinking) {
            this.thinkingBubble()
          }
        }
        .width('100%')
        .padding({ left: SPACE_GUTTER, right: SPACE_GUTTER, top: 16, bottom: 16 })
        .alignItems(HorizontalAlign.Start)
      }
      .layoutWeight(1)
      .width('100%')
      .align(Alignment.TopStart)
      .scrollBar(BarState.Off)

      this.composerBar()
    }
    .width('100%')
    .height('100%')
    .backgroundColor(COLOR_SURFACE)
  }
}
