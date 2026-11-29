import { SettingsStore } from 'core.data';
import { SyncSession } from 'core.sync';
import { PageHeading, UiTokens } from 'common.ui';
import { errorMessage } from 'common.util';

@ComponentV2
export struct SettingsPage {
  @Require @Param store: SettingsStore;
  @Require @Param session: SyncSession;
  @Event onOpenSync: () => void = () => {};
  @Event onTheme: (theme: string) => void = () => {};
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
        PageHeading({ title: '按你的习惯。', subtitle: '简单一点，专注记录。' })
        Button({ type: ButtonType.Normal }) {
          Row({ space: 14 }) {
            SymbolGlyph($r('sys.symbol.cloud')).fontSize(28).fontColor([$r('app.color.sn_accent')]).accessibilityLevel('no')
            Column({ space: 6 }) {
              Text('让灵感，在设备间流动').fontSize(17).fontWeight(FontWeight.Medium).fontColor($r('app.color.sn_text'))
              Text(this.session.loggedIn ? '已登录 · ' + this.session.username : '连接服务器，同步便签与清单')
                .fontSize(13).fontColor($r('app.color.sn_secondary'))
            }.alignItems(HorizontalAlign.Start).layoutWeight(1)
            SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([$r('app.color.sn_secondary')]).accessibilityLevel('no')
          }.padding(20).width('100%')
        }.width('100%').borderRadius(UiTokens.cardRadius).backgroundColor($r('app.color.sn_soft')).onClick(() => this.onOpenSync())
        Column({ space: 10 }) {
          this.sectionTitle('外观与使用')
          Button({ type: ButtonType.Normal }) {
            this.settingRow($r('sys.symbol.sun_max'), '外观主题', this.theme === 'dark' ? '深色模式' : this.theme === 'light' ? '浅色模式' : '跟随系统')
          }.width('100%').borderRadius(UiTokens.cardRadius).backgroundColor($r('app.color.sn_surface'))
            .enabled(this.ready && !this.busy).onClick(() => this.chooseTheme())
        }.width('100%')
        Column({ space: 10 }) {
          this.sectionTitle('账号与数据')
          Button({ type: ButtonType.Normal }) {
            this.settingRow($r('sys.symbol.arrow_clockwise'), '服务器同步', this.session.loggedIn ? '已登录' : '未连接')
          }.width('100%').borderRadius(UiTokens.cardRadius).backgroundColor($r('app.color.sn_surface')).onClick(() => this.onOpenSync())
          Text('编辑后点击保存；归档内容可从底部归档页恢复。').fontSize(13).fontColor($r('app.color.sn_secondary')).width('100%')
        }.width('100%')
        if (this.error) {
          Text(this.error).fontColor($r('app.color.sn_danger')).width('100%')
          Button('重新读取设置').height(48).enabled(!this.busy).onClick(() => { this.load(); })
        }
        Column({ space: 10 }) {
          this.sectionTitle('关于')
          Row() {
            Text('StickyNote').fontSize(16).fontColor($r('app.color.sn_text')).layoutWeight(1)
            Text('1.0.0').fontSize(13).fontColor($r('app.color.sn_secondary'))
          }.padding(20).width('100%').borderRadius(UiTokens.cardRadius).backgroundColor($r('app.color.sn_surface'))
        }.width('100%')
        Text('小小的记录，让每一天更清楚。').fontSize(12).fontColor($r('app.color.sn_secondary')).width('100%').textAlign(TextAlign.Center)
      }.padding(20).width('100%')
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
