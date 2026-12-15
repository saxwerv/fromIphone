@Entry
@Component
struct SharePage {
  @StorageLink('xhbrShareStatus') status: string = '正在发送到 iPhone…';
  @StorageLink('xhbrShareDetail') detail: string =
    '正在交给 BLELive 后台发送';

  build() {
    Column({ space: 14 }) {
      if (this.status.startsWith('已')) {
        Text('✓')
          .fontSize(38)
          .fontWeight(FontWeight.Bold)
          .fontColor('#1F9D55')
      } else if (this.status.includes('失败') ||
        this.status.includes('未识别')) {
        Text('!')
          .fontSize(36)
          .fontWeight(FontWeight.Bold)
          .fontColor('#E5484D')
      } else {
        LoadingProgress()
          .width(44)
          .height(44)
          .color('#2C6BFF')
      }

      Text(this.status)
        .fontSize(20)
        .fontWeight(FontWeight.Medium)
        .fontColor('#111114')

      Text(this.detail)
        .fontSize(13)
        .fontColor('#667085')
        .textAlign(TextAlign.Center)
        .maxLines(3)

      Text('星河桥 · BLELive')
        .fontSize(11)
        .fontColor('#98A2B3')
        .margin({ top: 6 })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .padding(32)
    .backgroundColor('#F3F7FF')
  }
}
