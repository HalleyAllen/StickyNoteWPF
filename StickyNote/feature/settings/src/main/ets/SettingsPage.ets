import { SettingsStore } from 'core.data';
import { SyncSession } from 'core.sync';
import { PageHeading, UiTokens } from 'common.ui';
import { errorMessage, Logger } from 'common.util';

@ComponentV2
export struct SettingsPage {
  @Require @Param store: SettingsStore;
  @Require @Param session: SyncSession;
  @Param peerStatus: string = '无需服务器';
  @Event onOpenSync: () => void = () => {};
  @Event onOpenPeer: () => void = () => {};
  @Event onTheme: (theme: string) => void = () => {};
  @Event onExportLogs: () => Promise<boolean> = async () => false;
  @Local private exporting: boolean = false;
  @Local private exportStatus: string = '';
  @Local private theme: string = 'dark';
  @Local private busy: boolean = true;
  @Local private ready: boolean = false;
  @Local private error: string = '';

  aboutToAppear(): void { this.load(); }
  private async load(): Promise<void> {
    this.busy = true; this.error = '';
    try { this.theme = await this.store.theme(); this.ready = true; }
    catch (error) { this.error = errorMessage(error as Error); }
    finally { this.busy = false; }
  }

  private async chooseTheme(): Promise<void> {
    try {
      const answer = await this.getUIContext().getPromptAction().showDialog({ title: '外观主题',
        buttons: [{ text: '跟随系统', color: $r('app.color.sn_accent') }, { text: '浅色模式', color: $r('app.color.sn_accent') },
          { text: '深色模式', color: $r('app.color.sn_accent') }] });
      const value = ['system', 'light', 'dark'][answer.index];
      if (!value) return;
      this.busy = true; this.error = '';
      await this.store.setTheme(value); this.onTheme(value); this.theme = value;
    } catch (error) { this.error = errorMessage(error as Error); }
    finally { this.busy = false; }
  }

  build() {
    Scroll() {
      Column({ space: 24 }) {
        PageHeading({ title: '设置', subtitle: '外观、账号与数据' })
        Button({ type: ButtonType.Normal }) {
          Row({ space: 14 }) {
            Row() {
              SymbolGlyph($r('sys.symbol.cloud')).fontSize(24).fontColor([$r('app.color.sn_accent')]).accessibilityLevel('no')
            }.width(46).height(46).borderRadius(8).justifyContent(FlexAlign.Center).backgroundColor($r('app.color.sn_soft'))
            Column({ space: 6 }) {
              Text('服务器同步').fontSize(17).fontWeight(FontWeight.Medium).fontColor($r('app.color.sn_text'))
              Text(this.session.loggedIn ? '已登录：' + this.session.username : '未连接服务器')
                .fontSize(13).fontColor($r('app.color.sn_secondary'))
            }.alignItems(HorizontalAlign.Start).layoutWeight(1)
            SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([$r('app.color.sn_secondary')]).accessibilityLevel('no')
          }.padding({ top: 20, bottom: 20, left: 16, right: 16 }).width('100%')
        }.width('100%').borderRadius(UiTokens.cardRadius).backgroundColor($r('app.color.sn_surface')).onClick(() => this.onOpenSync())
        Text('连接自己的服务器，在电脑和手机间同步便签与清单。').fontSize(13).fontColor($r('app.color.sn_secondary')).width('100%')
        Button({ type: ButtonType.Normal }) {
          this.settingRow($r('sys.symbol.wifi'), '设备直连', this.peerStatus)
        }.width('100%').borderRadius(UiTokens.cardRadius).backgroundColor($r('app.color.sn_surface')).onClick(() => this.onOpenPeer())
        Column({ space: 10 }) {
          this.sectionTitle('外观')
          Button({ type: ButtonType.Normal }) {
            this.settingRow($r('sys.symbol.sun_max'), '外观主题', this.theme === 'dark' ? '深色模式' : this.theme === 'light' ? '浅色模式' : '跟随系统')
          }.width('100%').borderRadius(UiTokens.cardRadius).backgroundColor($r('app.color.sn_surface'))
            .enabled(this.ready && !this.busy).onClick(() => this.chooseTheme())
        }.width('100%')
        if (this.error) {
          Text(this.error).fontColor($r('app.color.sn_danger')).width('100%')
          Button('重新读取设置').height(48).enabled(!this.busy).onClick(() => { this.load(); })
        }
        Column({ space: 10 }) {
          this.sectionTitle('问题排查')
          Button({ type: ButtonType.Normal }) {
            this.settingRow($r('sys.symbol.doc_text'), '导出诊断日志', this.exporting ? '导出中…' : '')
          }.width('100%').borderRadius(UiTokens.cardRadius).backgroundColor($r('app.color.sn_surface'))
            .enabled(!this.exporting).onClick(async () => {
              this.exporting = true; this.exportStatus = '';
              try { if (await this.onExportLogs()) this.exportStatus = '日志已导出。'; }
              catch (error) { Logger.error('ExportLogs', error as Error); this.exportStatus = '日志导出失败，请重试。'; }
              finally { this.exporting = false; }
            })
          Text(this.exportStatus || '日志保存在本机，记录运行事件与错误代码，不包含便签正文和登录信息。')
            .fontSize(13).fontColor($r('app.color.sn_secondary')).width('100%')
        }.width('100%')
        Column({ space: 10 }) {
          this.sectionTitle('关于')
          Row() {
            Text('StickyNote').fontSize(16).fontColor($r('app.color.sn_text')).layoutWeight(1)
            Text('1.0.0').fontSize(13).fontColor($r('app.color.sn_secondary'))
          }.padding(20).width('100%').borderRadius(UiTokens.cardRadius).backgroundColor($r('app.color.sn_surface'))
        }.width('100%')
      }.padding({ left: UiTokens.pageInset, right: UiTokens.pageInset, top: 24, bottom: 24 }).width('100%')
    }.width('100%').height('100%').align(Alignment.TopStart).backgroundColor($r('app.color.sn_background'))
  }

  @Builder
  private sectionTitle(title: string) {
    Text(title).fontSize(13).fontColor($r('app.color.sn_secondary')).width('100%')
  }
  @Builder
  private settingRow(icon: Resource, title: string, value: string) {
    Row({ space: 12 }) {
      SymbolGlyph(icon).fontSize(20).fontColor([$r('app.color.sn_secondary')]).accessibilityLevel('no')
      Text(title).fontSize(16).fontColor($r('app.color.sn_text')).layoutWeight(1)
      Text(value).fontSize(13).fontColor($r('app.color.sn_secondary'))
      SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([$r('app.color.sn_secondary')]).accessibilityLevel('no')
    }.padding(18).constraintSize({ minHeight: 64 }).width('100%')
  }
}
