import { SyncSession } from 'core.sync';
import { NoteRepository } from 'core.data';

@ComponentV2
export struct ServerSyncPanel {
  @Require @Param session: SyncSession;
  @Require @Param repository: NoteRepository;
  @Event onChanged: () => void = () => {};

  private async choose(message: string): Promise<string> {
    try {
    const answer = await this.getUIContext().getPromptAction().showDialog({ title: '选择完整同步数据', message: message,
      buttons: [{ text: '取消', color: $r('app.color.sn_secondary') }, { text: '保留本机', color: $r('app.color.sn_accent') },
        { text: '保留服务器', color: $r('app.color.sn_danger') }] });
    return answer.index === 1 ? 'upload' : answer.index === 2 ? 'download' : 'cancel';
    } catch (error) { return 'cancel'; }
  }

  build() {
    Column({ space: 12 }) {

      Text('服务器地址').fontColor($r('app.color.sn_secondary')).width('100%')
      TextInput({ text: this.session.address, placeholder: 'https://sync.example.com' }).height(48).borderRadius(8).backgroundColor($r('app.color.sn_surface')).fontColor($r('app.color.sn_text'))
        .enabled(!this.session.busy).onChange((value: string) => { this.session.address = value; }).accessibilityText('服务器地址')
      Text('服务器连接密钥').fontColor($r('app.color.sn_secondary')).width('100%')
      TextInput({ text: this.session.key }).type(InputType.Password).height(48).borderRadius(8).backgroundColor($r('app.color.sn_surface')).fontColor($r('app.color.sn_text'))
        .enabled(!this.session.busy).onChange((value: string) => { this.session.key = value; }).accessibilityText('服务器连接密钥')
      Text('用户名').fontColor($r('app.color.sn_secondary')).width('100%')
      TextInput({ text: this.session.username }).height(48).borderRadius(8).backgroundColor($r('app.color.sn_surface')).fontColor($r('app.color.sn_text')).enabled(!this.session.busy)
        .onChange((value: string) => { this.session.username = value; }).accessibilityText('同步用户名')
      Text('账号密码').fontColor($r('app.color.sn_secondary')).width('100%')
      TextInput({ text: this.session.password }).type(InputType.Password).height(48).borderRadius(8).backgroundColor($r('app.color.sn_surface')).fontColor($r('app.color.sn_text')).enabled(!this.session.busy)
        .onChange((value: string) => { this.session.password = value; }).accessibilityText('同步账号密码')
      Row({ space: 12 }) {
        Button('登录').height(48).borderRadius(8).backgroundColor($r('app.color.sn_surface')).fontColor($r('app.color.sn_text')).layoutWeight(1).enabled(!this.session.busy).onClick(() => { this.session.login(false); })
        Button('注册').height(48).borderRadius(8).backgroundColor($r('app.color.sn_surface')).fontColor($r('app.color.sn_text')).layoutWeight(1).enabled(!this.session.busy).onClick(() => { this.session.login(true); })
      }.width('100%')
      Button(this.session.busy ? '正在连接…' : '立即同步').height(48).borderRadius(8).backgroundColor($r('app.color.sn_surface')).fontColor($r('app.color.sn_text')).width('100%')
        .enabled(!this.session.busy && this.session.loggedIn)
        .backgroundColor($r('app.color.sn_accent')).fontColor($r('app.color.sn_on_accent'))
        .onClick(async () => { if (await this.session.sync(this.repository, (message: string) => this.choose(message))) this.onChanged(); })
      if (this.session.loggedIn) {
        Button('退出账号').height(48).borderRadius(8).backgroundColor($r('app.color.sn_surface')).fontColor($r('app.color.sn_text')).width('100%').enabled(!this.session.busy).onClick(() => { this.session.logout(); })
      }
      Text(this.session.status).fontSize(14).fontColor($r('app.color.sn_text')).width('100%')
      Text('登录仅在本次运行有效，密码不落盘。同步包含归档和任务树；采用整份替换，不合并。')
        .fontSize(14).fontColor($r('app.color.sn_secondary')).width('100%')
    }.width('100%')
  }
}
