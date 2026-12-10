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
      Text(this.title).fontSize(32).fontWeight(FontWeight.Medium).fontColor($r('app.color.sn_text'))
      if (this.subtitle) { Text(this.subtitle).fontSize(13).fontColor($r('app.color.sn_secondary')) }
    }.alignItems(HorizontalAlign.Start).width('100%')
  }
}

@ComponentV2
export struct IconAction {
  @Require @Param icon: Resource;
  @Require @Param label: string;
  @Param active: boolean = false;
  @Param quiet: boolean = false;
  @Param available: boolean = true;
  @Event onAction: () => void = () => {};
  build() {
    Button({ type: ButtonType.Normal }) {
      SymbolGlyph(this.icon).fontSize(20)
        .fontColor([this.active ? $r('app.color.sn_accent') : $r('app.color.sn_text')]).accessibilityLevel('no')
    }.width(44).height(44).borderRadius(UiTokens.cardRadius)
      .backgroundColor(this.active ? $r('app.color.sn_soft') : this.quiet ? Color.Transparent : $r('app.color.sn_surface'))
      .enabled(this.available).onClick(() => this.onAction()).accessibilityText(this.label)
  }
}

@ComponentV2
export struct CreateAction {
  @Param label: string = '';
  @Param available: boolean = true;
  @Event onAction: () => void = () => {};
  build() {
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph($r('sys.symbol.plus')).fontSize(26).fontWeight(FontWeight.Medium)
        .fontColor([$r('app.color.sn_on_accent')]).accessibilityLevel('no')
    }.width(56).height(56).padding(0).backgroundColor($r('app.color.sn_accent'))
      .enabled(this.available).onClick(() => this.onAction()).accessibilityText(this.label)
  }
}
