import { NoteRepository } from 'core.data';
import { PeerSession } from 'core.sync';
import { PageHeading, IconAction } from 'common.ui';

@ComponentV2
export struct PeerSyncPage {
  @Require @Param session: PeerSession;
  @Require @Param repository: NoteRepository;
  @Event onClose: () => void = () => {};
  @Event onChanged: () => void = () => {};

  aboutToDisappear(): void { this.session.disconnect(); }

  private async transfer(direction: string): Promise<void> {
    const changed = await this.session.transfer(this.repository, direction, async (): Promise<boolean> => {
      try {
        const result = await this.getUIContext().getPromptAction().showDialog({
          title: direction === 'upload' ? '发送本机数据到电脑？' : '接收电脑数据？',
          message: this.session.summary + '\n\n' + (direction === 'upload'
            ? '将替换电脑上的完整便签和清单，电脑端还需要确认接收。' : '将备份并替换本机完整数据。本机独有的记录也会被替换。') + '不逐条合并。',
          buttons: [{ text: '取消', color: $r('app.color.sn_secondary') },
            { text: '确认同步', color: $r('app.color.sn_accent') }] });
        return result.index === 1;
      } catch (error) { return false; }
    });
    if (changed) this.onChanged();
  }

  build() {
    NavDestination() {
      Column({ space: 16 }) {
        Row() {
          IconAction({ icon: $r('sys.symbol.chevron_left'), label: '返回', quiet: true, available: !this.session.busy,
            onAction: () => { this.session.disconnect(); this.onClose(); } })
          Text('设备直连').fontSize(14).fontColor($r('app.color.sn_secondary')).textAlign(TextAlign.Center).layoutWeight(1)
          Blank().width(44)
        }.width('100%')
        Scroll() {
          Column({ space: 20 }) {
            PageHeading({ title: '连接电脑', subtitle: '同一 Wi-Fi 或热点，无需账号和服务器。' })
            Text('1. 在 Windows 端打开“设置 → 设备直连”，选择本机网络地址并开启接收。\n2. 将电脑显示的完整配对码粘贴到下方。')
              .fontSize(15).fontColor($r('app.color.sn_secondary')).width('100%')
            TextArea({ text: this.session.pairingCode, placeholder: '粘贴 sn1: 开头的配对码' }).height(132).maxLength(4096)
              .fontSize(14).borderRadius(8).backgroundColor($r('app.color.sn_surface')).fontColor($r('app.color.sn_text'))
              .enabled(!this.session.busy && !this.session.connected).onChange((value: string) => { this.session.pairingCode = value; })
              .accessibilityText('设备配对码')
            if (!this.session.connected) {
              Button(this.session.busy ? '正在连接…' : '连接并读取数据', { type: ButtonType.Normal }).height(48).width('100%').borderRadius(8)
                .backgroundColor($r('app.color.sn_accent')).fontColor($r('app.color.sn_on_accent'))
                .enabled(!this.session.busy && this.session.pairingCode.trim().length > 0)
                .onClick(() => this.session.connect(this.repository))
            } else {
              Text(this.session.summary).fontSize(15).fontColor($r('app.color.sn_text')).width('100%')
              Button('发送本机数据到电脑', { type: ButtonType.Normal }).constraintSize({ minHeight: 48 }).width('100%').borderRadius(8)
                .backgroundColor($r('app.color.sn_accent')).fontColor($r('app.color.sn_on_accent'))
                .enabled(!this.session.busy).onClick(() => this.transfer('upload'))
              Button('接收电脑数据', { type: ButtonType.Normal }).constraintSize({ minHeight: 48 }).width('100%').borderRadius(8)
                .backgroundColor($r('app.color.sn_surface')).fontColor($r('app.color.sn_text'))
                .enabled(!this.session.busy).onClick(() => this.transfer('download'))
              Button('断开连接', { type: ButtonType.Normal }).height(48).width('100%').borderRadius(8)
                .backgroundColor(Color.Transparent).fontColor($r('app.color.sn_secondary'))
                .enabled(!this.session.busy).onClick(() => this.session.disconnect())
            }
            Text(this.session.status).fontSize(14).fontColor($r('app.color.sn_text')).width('100%')
            if (this.session.busy) { LoadingProgress().width(32).height(32).color($r('app.color.sn_accent')) }
            Text('配对码最长约 10 分钟有效，不保存到本机，请勿公开分享。电脑接收窗口需要保持打开；首次使用时允许 Windows 防火墙的专用网络访问。')
              .fontSize(13).fontColor($r('app.color.sn_secondary')).width('100%')
          }.width('100%').padding({ bottom: 24 })
        }.layoutWeight(1).width('100%').align(Alignment.TopStart)
      }.padding({ left: 20, right: 20, top: 8 }).width('100%').height('100%').backgroundColor($r('app.color.sn_background'))
    }.hideTitleBar(true).onBackPressed(() => {
      if (!this.session.busy) { this.session.disconnect(); this.onClose(); }
      return true;
    }).backgroundColor($r('app.color.sn_background')).expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
  }
}
