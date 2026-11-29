import { NoteRepository } from 'core.data';
import { SyncSession } from 'core.sync';
import { PageHeading } from 'common.ui';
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
          Button('返回').height(48).backgroundColor(Color.Transparent).fontColor($r('app.color.sn_accent'))
            .enabled(!this.session.busy).onClick(() => this.onClose())
          Blank()
          Text('服务器同步').fontSize(14).fontColor($r('app.color.sn_secondary'))
        }.width('100%')
        Scroll() {
          Column({ space: 24 }) {
            PageHeading({ title: '连接你的记录。', subtitle: '先连接服务器，再选择同步。' })
            ServerSyncPanel({ session: this.session, repository: this.repository, onChanged: () => this.onChanged() })
          }.width('100%').padding({ bottom: 24 })
        }.layoutWeight(1).width('100%').align(Alignment.TopStart)
      }.padding({ left: 20, right: 20, top: 8 }).width('100%').height('100%').backgroundColor($r('app.color.sn_background'))
    }.hideTitleBar(true).onBackPressed(() => this.session.busy)
      .backgroundColor($r('app.color.sn_background'))
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
  }
}
