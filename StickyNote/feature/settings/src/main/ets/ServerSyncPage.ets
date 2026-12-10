import { NoteRepository } from 'core.data';
import { SyncSession } from 'core.sync';
import { PageHeading, IconAction } from 'common.ui';
import { ServerSyncPanel } from './ServerSyncPanel';

@ComponentV2
export struct ServerSyncPage {
  @Require @Param session: SyncSession;
  @Require @Param repository: NoteRepository;
  @Event onClose: () => void = () => {};
  @Event onChanged: () => void = () => {};
  build() {
    NavDestination() {
      Column({ space: 16 }) {
        Row() {
          IconAction({ icon: $r('sys.symbol.chevron_left'), label: '返回', quiet: true,
            available: !this.session.busy, onAction: () => this.onClose() })
          Text('服务器同步').fontSize(14).fontColor($r('app.color.sn_secondary')).layoutWeight(1).textAlign(TextAlign.Center)
          Blank().width(44)
        }.width('100%')
        Scroll() {
          Column({ space: 24 }) {
            PageHeading({ title: '连接服务器', subtitle: '同步便签、清单和归档内容。' })
            ServerSyncPanel({ session: this.session, repository: this.repository, onChanged: () => this.onChanged() })
          }.width('100%').padding({ bottom: 24 })
        }.layoutWeight(1).width('100%').align(Alignment.TopStart)
      }.padding({ left: 20, right: 20, top: 8 }).width('100%').height('100%').backgroundColor($r('app.color.sn_background'))
    }.hideTitleBar(true).onBackPressed(() => this.session.busy)
      .backgroundColor($r('app.color.sn_background'))
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
  }
}
