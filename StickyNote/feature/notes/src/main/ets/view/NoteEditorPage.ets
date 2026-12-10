import { NoteRepository } from 'core.data';
import { EmptyState, IconAction, UiTokens } from 'common.ui';
import { Logger } from 'common.util';
import { NoteEditorViewModel } from '../viewmodel/NoteEditorViewModel';

@ComponentV2
export struct NoteEditorPage {
  @Require @Param repository: NoteRepository;
  @Param noteId: string = '';
  @Event onClose: () => void = () => {};
  @Local private vm: NoteEditorViewModel = new NoteEditorViewModel();
  private confirming: boolean = false;

  aboutToAppear(): void { this.vm.load(this.repository, this.noteId); }

  private async requestClose(): Promise<void> {
    if (this.vm.saving || this.confirming) return;
    this.confirming = true;
    try {
      if (this.vm.dirty && !this.vm.readOnly) {
        const result = await this.getUIContext().getPromptAction().showDialog({
          title: '保存这次修改？', message: '返回前可以保存便签，或放弃这次修改。',
          buttons: [{ text: '保存并返回', color: $r('app.color.sn_accent') },
            { text: '放弃修改', color: $r('app.color.sn_danger') },
            { text: '继续编辑', color: $r('app.color.sn_secondary') }]
        });
        if (result.index === 0) { if (!await this.vm.save(this.repository)) return; }
        else if (result.index !== 1) return;
      }
      this.onClose();
    } catch (error) {
      Logger.error('CloseDialog', error as Error);
    } finally { this.confirming = false; }
  }

  private async deleteNote(): Promise<void> {
    if (this.confirming || this.vm.saving) return;
    this.confirming = true;
    try {
      const result = await this.getUIContext().getPromptAction().showDialog({
        title: '删除这张便签？', message: '删除后无法恢复，也可以选择归档来保留内容。',
        buttons: [{ text: '取消', color: $r('app.color.sn_accent') },
          { text: '删除', color: $r('app.color.sn_danger') }]
      });
      if (result.index === 1 && await this.vm.remove(this.repository)) this.onClose();
    } catch (error) {
      Logger.error('DeleteDialog', error as Error);
    } finally { this.confirming = false; }
  }

  private async archiveNote(): Promise<void> {
    // Archive changes stored content only. Never silently discard unsaved edits.
    if (this.vm.dirty && !this.vm.readOnly && !await this.vm.save(this.repository)) return;
    if (await this.vm.toggleArchive(this.repository)) this.onClose();
  }

  build() {
    NavDestination() {
      Column({ space: 16 }) {
        Row({ space: 12 }) {
          IconAction({ icon: $r('sys.symbol.chevron_left'), label: '返回', quiet: true,
            available: !this.vm.saving, onAction: () => this.requestClose() })
          Text(this.vm.archived ? '归档便签' : this.noteId ? '编辑便签' : '新建便签')
            .fontSize(14).layoutWeight(1).textAlign(TextAlign.Center).fontColor($r('app.color.sn_secondary'))
          if (!this.vm.isNew && !this.vm.archived && !this.vm.loading && !this.vm.loadFailed) {
            Button({ type: ButtonType.Normal }) {
              SymbolGlyph($r('sys.symbol.ellipsis_circle')).fontSize(20).fontColor([$r('app.color.sn_secondary')]).accessibilityLevel('no')
            }.width(44).height(44).backgroundColor(Color.Transparent).enabled(!this.vm.saving)
              .bindMenu(this.noteMenu).accessibilityText('便签更多操作')
          }
          if (!this.vm.readOnly && !this.vm.loadFailed) {
            Button(this.vm.saving ? '保存中' : '保存').height(48)
              .backgroundColor(Color.Transparent).fontColor($r('app.color.sn_accent'))
              .enabled(!this.vm.loading && !this.vm.saving)
              .onClick(async () => { if (await this.vm.save(this.repository)) this.onClose(); })
          }
        }.width('100%')

        if (this.vm.loading) {
          LoadingProgress().layoutWeight(1).width(40).color($r('app.color.sn_accent'))
        } else if (this.vm.loadFailed) {
          Column() {
            EmptyState({ title: '暂时无法读取', message: this.vm.error, actionLabel: '重试',
              onAction: () => { this.vm.load(this.repository, this.noteId); } })
          }.layoutWeight(1).justifyContent(FlexAlign.Center)
        } else {
          Scroll() {
            Column({ space: 16 }) {
              if (this.vm.error) {
                Text(this.vm.error).fontSize(14).fontColor($r('app.color.sn_danger')).width('100%')
              }
              if (this.vm.readOnly) {
                Text(this.vm.archived ? '归档内容为只读，恢复后可继续编辑。' : '此便签已锁定，当前为只读。')
                  .fontSize(14).fontColor($r('app.color.sn_secondary')).width('100%')
              }
              if (this.vm.readOnly) {
                Text(this.vm.title || '未命名便签').fontSize(26).fontWeight(FontWeight.Bold).fontColor($r('app.color.sn_text'))
                  .width('100%').copyOption(CopyOptions.LocalDevice)
              } else {
                TextInput({ text: this.vm.title, placeholder: '标题' })
                  .fontSize(26).fontWeight(FontWeight.Bold).fontColor($r('app.color.sn_text')).backgroundColor(Color.Transparent)
                  .height(64).padding(0).maxLength(1000).enabled(!this.vm.saving)
                  .onChange((value: string) => { this.vm.title = value; }).accessibilityText('便签标题')
              }
              if (this.vm.createdAt) {
                Text(new Date(this.vm.createdAt).toLocaleDateString()).fontSize(12).fontColor($r('app.color.sn_secondary')).width('100%')
              }
              if (this.vm.readOnly) {
                Text(this.vm.text || '这张便签没有正文。').fontSize(17).fontColor($r('app.color.sn_text'))
                  .width('100%').copyOption(CopyOptions.LocalDevice)
                  .padding({ top: 8, bottom: 8 })
              } else {
                TextArea({ text: this.vm.text, placeholder: '记点什么…' })
                  .fontSize(17).fontColor($r('app.color.sn_text')).backgroundColor(Color.Transparent)
                  .padding(0).borderRadius(0).height(360).width('100%').maxLength(500000)
                  .enabled(!this.vm.saving)
                  .onChange((value: string) => { this.vm.text = value; })
                  .accessibilityText('便签正文')
              }
            }.width('100%')
          }.layoutWeight(1).width('100%').align(Alignment.TopStart)
          if (this.vm.archived) {
            Row() {
              Blank()
              Button('恢复便签', { type: ButtonType.Normal }).constraintSize({ minHeight: 48 }).padding({ left: 18, right: 18 })
                .borderRadius(UiTokens.cardRadius).backgroundColor($r('app.color.sn_surface')).fontColor($r('app.color.sn_text'))
                .enabled(!this.vm.saving).onClick(() => this.archiveNote())
            }.width('100%')
          }
        }
      }.padding({ left: UiTokens.pageInset, right: UiTokens.pageInset, top: 16, bottom: 20 })
        .width('100%').height('100%').backgroundColor($r('app.color.sn_background'))
    }.hideTitleBar(true).onBackPressed(() => { this.requestClose(); return true; })
      .backgroundColor($r('app.color.sn_background'))
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
  }

  @Builder
  private noteMenu() {
    Menu() {
      MenuItem({ content: this.vm.archived ? '恢复便签' : '归档便签' }).onClick(() => this.archiveNote())
      if (!this.vm.readOnly) { MenuItem({ content: '删除便签' }).onClick(() => this.deleteNote()) }
    }
  }
}
