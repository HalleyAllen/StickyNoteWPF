export class UiTokens {
  static readonly cardRadius: number = 8;
  static readonly pageInset: number = 20;
}

@ComponentV2
export struct PageHeading {
  @Param title: string = '';
  @Param subtitle: string = '';
  build() {
    Column({ space: 8 }) {
      Text('STICKYNOTE').fontSize(11).letterSpacing(2).fontColor($r('app.color.sn_secondary'))
      Text(this.title).fontSize(28).fontWeight(FontWeight.Bold).fontColor($r('app.color.sn_text'))
      if (this.subtitle) { Text(this.subtitle).fontSize(14).fontColor($r('app.color.sn_secondary')) }
    }.alignItems(HorizontalAlign.Start).width('100%')
  }
}

@ComponentV2
export struct CreateAction {
  @Param label: string = '';
  @Param available: boolean = true;
  @Event onAction: () => void = () => {};
  build() {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.plus')).fontSize(20).fontColor([$r('app.color.sn_on_accent')]).accessibilityLevel('no')
        Text(this.label).fontSize(15).fontWeight(FontWeight.Medium).fontColor($r('app.color.sn_on_accent'))
      }.padding({ left: 20, right: 20 }).constraintSize({ minHeight: 52 })
    }.borderRadius(UiTokens.cardRadius).backgroundColor($r('app.color.sn_accent'))
      .enabled(this.available).onClick(() => this.onAction()).accessibilityText(this.label)
  }
}
