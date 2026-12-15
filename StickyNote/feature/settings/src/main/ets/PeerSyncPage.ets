import { NoteRepository } from 'core.data';
import { PeerSession } from 'core.sync';
import { PageHeading, IconAction } from 'common.ui';

@ComponentV2
export struct PeerSyncPage {
  @Require @Param session: PeerSession;
  @Require @Param repository: NoteRepository;
  @Event onClose: () => void = () => {};
  @Event onChanged: () => void = () => {};

  private closePage(): void {
    if (this.session.busy && !this.session.automatic) this.session.disconnect();
    this.onClose();
  }

  private async resolve(preference: string): Promise<void> {
      try {
        const result = await this.getUIContext().getPromptAction().showDialog({
          title: preference === 'local' ? '冲突处保留手机内容？' : '冲突处保留电脑内容？',
          message: '仅选择发生冲突的位置，其他修改继续自动合并。两端数据若已变化，会要求重新选择。',
          buttons: [{ text: '取消', color: $r('app.color.sn_secondary') },
            { text: '确认并继续', color: $r('app.color.sn_accent') }] });
        if (result.index === 1) await this.session.resolveConflicts(preference);
      } catch (error) { /* Dismissal keeps synchronization paused. */ }
  }

  build() {
    NavDestination() {
      Column({ space: 16 }) {
        Row() {
          IconAction({ icon: $r('sys.symbol.chevron_left'), label: '返回', quiet: true, onAction: () => this.closePage() })
          Text('设备直连').fontSize(14).fontColor($r('app.color.sn_secondary')).textAlign(TextAlign.Center).layoutWeight(1)
          Blank().width(44)
        }.width('100%')
        Scroll() {
          Column({ space: 20 }) {
            PageHeading({ title: this.session.automatic ? '自动同步' : '连接电脑', subtitle: '同一 Wi-Fi 或热点，无需账号和服务器。' })
            Text('在新版 Windows 端开启接收，粘贴配对码，连接后在电脑确认一次。两端已保存的修改将持续自动合并。')
              .fontSize(15).fontColor($r('app.color.sn_secondary')).width('100%')
            TextArea({ text: this.session.pairingCode, placeholder: '粘贴 sn1: 开头的配对码' }).height(132).maxLength(4096)
              .fontSize(14).borderRadius(8).backgroundColor($r('app.color.sn_surface')).fontColor($r('app.color.sn_text'))
              .enabled(!this.session.busy && !this.session.connected).onChange((value: string) => { this.session.pairingCode = value; })
              .accessibilityText('设备配对码')
            if (!this.session.connected) {
              Button(this.session.busy ? '等待电脑确认…' : '配对并开启自动同步', { type: ButtonType.Normal }).height(48).width('100%').borderRadius(8)
                .backgroundColor($r('app.color.sn_accent')).fontColor($r('app.color.sn_on_accent'))
                .enabled(!this.session.busy && this.session.pairingCode.trim().length > 0)
                .onClick(() => this.session.connect(this.repository, true))
              if (this.session.busy) { Button('取消连接').height(48).onClick(() => this.session.disconnect()) }
            } else {
              Text(this.session.summary).fontSize(15).fontColor($r('app.color.sn_text')).width('100%')
              if (this.session.conflicts > 0) {
                Text('需要处理冲突').fontSize(18).fontColor($r('app.color.sn_danger')).width('100%')
                Text(this.session.conflictSummary).fontSize(14).fontColor($r('app.color.sn_text')).width('100%')
                Button('冲突处保留手机内容').height(48).width('100%').enabled(!this.session.busy).onClick(() => this.resolve('local'))
                Button('冲突处保留电脑内容').height(48).width('100%').enabled(!this.session.busy).onClick(() => this.resolve('remote'))
              } else {
              Button(this.session.busy ? '正在同步…' : '立即检查更新', { type: ButtonType.Normal }).constraintSize({ minHeight: 48 }).width('100%').borderRadius(8)
                .backgroundColor($r('app.color.sn_surface')).fontColor($r('app.color.sn_text'))
                .enabled(!this.session.busy).onClick(() => this.session.syncNow())
              }
              Button('停止自动同步并断开', { type: ButtonType.Normal }).height(48).width('100%').borderRadius(8)
                .backgroundColor(Color.Transparent).fontColor($r('app.color.sn_secondary'))
                .onClick(() => this.session.disconnect())
            }
            Text(this.session.status).fontSize(14).fontColor($r('app.color.sn_text')).width('100%')
            if (this.session.lastSynced) {
              Text('最近同步：' + new Date(this.session.lastSynced).toLocaleTimeString()).fontSize(13).fontColor($r('app.color.sn_secondary')).width('100%')
            }
            if (this.session.busy) { LoadingProgress().width(32).height(32).color($r('app.color.sn_accent')) }
            Text('离开此页后继续同步；编辑草稿期间暂停，保存返回后继续。手机退到后台暂停，回到前台恢复；网络故障自动重试。\n\n配对码 10 分钟内有效，成功配对的会话可持续使用。停止接收、断开或退出应用后需重新配对。电脑关闭设置后仍保持已配对接收，退出应用才停止。')
              .fontSize(13).fontColor($r('app.color.sn_secondary')).width('100%')
          }.width('100%').padding({ bottom: 24 })
        }.layoutWeight(1).width('100%').align(Alignment.TopStart)
      }.padding({ left: 20, right: 20, top: 8 }).width('100%').height('100%').backgroundColor($r('app.color.sn_background'))
    }.hideTitleBar(true).onBackPressed(() => {
      this.closePage();
      return true;
    }).backgroundColor($r('app.color.sn_background')).expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
  }
}
