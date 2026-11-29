@ComponentV2
export struct EmptyState {
  @Param title: string = '';
  @Param message: string = '';
  @Param actionLabel: string = '';
  @Event onAction: () => void = () => {};

  build() {
    Column({ space: 16 }) {
      Text(this.title).fontSize(22).fontWeight(FontWeight.Medium).fontColor($r('app.color.sn_text'))
      Text(this.message).fontSize(16).fontColor($r('app.color.sn_secondary')).textAlign(TextAlign.Center)
      if (this.actionLabel) {
        Button(this.actionLabel).height(48).padding({ left: 24, right: 24 })
          .backgroundColor($r('app.color.sn_accent')).fontColor($r('app.color.sn_on_accent'))
          .onClick(() => this.onAction())
      }
    }.padding(32).width('100%')
  }
}
