import { router } from '@kit.ArkUI';

export const FEATURE_BG: string = '#F5F8FC';
export const FEATURE_CARD: string = '#FFFFFF';
export const FEATURE_INK: string = '#111114';
export const FEATURE_SECONDARY: string = '#6B7280';
export const FEATURE_LINE: string = '#E5EAF0';
export const FEATURE_FILL: string = '#EEF3F8';
export const FEATURE_BLUE: string = '#0177FD';
export const FEATURE_BLUE_SOFT: string = '#E9F2FF';
export const FEATURE_GREEN: string = '#1F9D55';
export const FEATURE_GREEN_SOFT: string = '#EAF7EF';
export const FEATURE_AMBER: string = '#B76300';
export const FEATURE_AMBER_SOFT: string = '#FFF4E6';
export const FEATURE_RED: string = '#E84026';
export const FEATURE_RED_SOFT: string = '#FDE8E4';

@Component
export struct PageHeader {
  @Prop title: string = '';
  @Prop subtitle: string = '';

  build() {
    Row({ space: 12 }) {
      Button('‹')
        .width(40)
        .height(40)
        .fontSize(24)
        .fontColor(FEATURE_INK)
        .backgroundColor(FEATURE_CARD)
        .borderRadius(20)
        .onClick(() => {
          router.back();
        })
      Column({ space: 3 }) {
        Text(this.title)
          .fontSize(22)
          .fontWeight(FontWeight.Bold)
          .fontColor(FEATURE_INK)
          .width('100%')
        if (this.subtitle.length > 0) {
          Text(this.subtitle)
            .fontSize(12)
            .fontColor(FEATURE_SECONDARY)
            .width('100%')
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding({ left: 16, right: 20, top: 10, bottom: 8 })
  }
}

@Component
export struct StatusChip {
  @Prop text: string = '';
  @Prop tone: string = 'gray';

  private chipBackground(): string {
    if (this.tone === 'green') return FEATURE_GREEN_SOFT;
    if (this.tone === 'blue') return FEATURE_BLUE_SOFT;
    if (this.tone === 'amber') return FEATURE_AMBER_SOFT;
    if (this.tone === 'red') return FEATURE_RED_SOFT;
    return FEATURE_FILL;
  }

  private chipForeground(): string {
    if (this.tone === 'green') return FEATURE_GREEN;
    if (this.tone === 'blue') return FEATURE_BLUE;
    if (this.tone === 'amber') return FEATURE_AMBER;
    if (this.tone === 'red') return FEATURE_RED;
    return FEATURE_SECONDARY;
  }

  build() {
    Text(this.text)
      .fontSize(11)
      .fontWeight(FontWeight.Medium)
      .fontColor(this.chipForeground())
      .backgroundColor(this.chipBackground())
      .borderRadius(10)
      .padding({ left: 9, right: 9, top: 5, bottom: 5 })
  }
}

@Component
export struct FeatureIntro {
  @Prop title: string = '';
  @Prop status: string = '';
  @Prop tone: string = 'gray';
  @Prop connected: boolean = false;
  steps: string[] = [];
  note: string = '';
  onConnect: () => void = (): void => {};

  build() {
    Column({ space: 12 }) {
      Row() {
        Column({ space: 3 }) {
          Text(this.title)
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor(FEATURE_INK)
            .width('100%')
          Text('使用前必读')
            .fontSize(11)
            .fontColor(FEATURE_SECONDARY)
            .width('100%')
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        StatusChip({ text: this.status, tone: this.tone })
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)

      ForEach(this.steps, (step: string, index: number) => {
        Row({ space: 10 }) {
          Text(`${index + 1}`)
            .width(20)
            .height(20)
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor(FEATURE_BLUE)
            .textAlign(TextAlign.Center)
            .backgroundColor(FEATURE_BLUE_SOFT)
            .borderRadius(10)
          Text(step)
            .fontSize(13)
            .fontColor(FEATURE_INK)
            .lineHeight(20)
            .layoutWeight(1)
        }
        .width('100%')
        .alignItems(VerticalAlign.Top)
      }, (step: string, index: number) => `${index}-${step}`)

      if (!this.connected) {
        Button('去连接 iPhone')
          .width('100%')
          .height(42)
          .fontSize(14)
          .fontColor(Color.White)
          .backgroundColor(FEATURE_BLUE)
          .borderRadius(21)
          .onClick(() => this.onConnect())
      }
      if (this.note.length > 0) {
        Text(this.note)
          .fontSize(11)
          .fontColor(FEATURE_SECONDARY)
          .lineHeight(17)
          .width('100%')
      }
    }
    .width('100%')
    .padding(16)
    .backgroundColor(FEATURE_CARD)
    .borderRadius(16)
    .border({ width: 1, color: FEATURE_LINE })
  }
}

@Component
export struct InfoRow {
  @Prop label: string = '';
  @Prop value: string = '';
  @Prop tone: string = 'ink';

  private valueColor(): string {
    if (this.tone === 'green') return FEATURE_GREEN;
    if (this.tone === 'blue') return FEATURE_BLUE;
    if (this.tone === 'amber') return FEATURE_AMBER;
    if (this.tone === 'red') return FEATURE_RED;
    return FEATURE_INK;
  }

  build() {
    Row() {
      Text(this.label)
        .fontSize(12)
        .fontColor(FEATURE_SECONDARY)
        .layoutWeight(1)
      Text(this.value)
        .fontSize(12)
        .fontColor(this.valueColor())
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .textAlign(TextAlign.End)
    }
    .width('100%')
    .height(24)
  }
}
