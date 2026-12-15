import { NoteRepository } from 'core.data';
import { IconAction, UiTokens } from 'common.ui';
import { TaskEditorViewModel, TaskRow } from '../viewmodel/TaskEditorViewModel';
import { FrameCallback, KeyboardAvoidMode } from '@kit.ArkUI';
import { Logger } from 'common.util';

class EditorFrameCallback extends FrameCallback {
  private action: () => void;
  constructor(action: () => void) { super(); this.action = action; }
  onIdle(): void { this.action(); }
}

@ComponentV2
export struct TaskEditorPage {
  @Require @Param repository: NoteRepository;
  @Param listId: string = '';
  @Event onClose: () => void = () => {};
  @Local private vm: TaskEditorViewModel = new TaskEditorViewModel();
  private confirming: boolean = false;
  private scroller: Scroller = new Scroller();
  private focusGeneration: number = 0;
  private pendingFocus: string = '';
  private leaving: boolean = false;
  private closing: boolean = false;
  private previousKeyboardMode: KeyboardAvoidMode = KeyboardAvoidMode.OFFSET;

  aboutToAppear(): void {
    this.leaving = false;
    this.previousKeyboardMode = this.getUIContext().getKeyboardAvoidMode();
    this.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.RESIZE_WITH_CARET);
    this.vm.load(this.repository, this.listId);
  }
  aboutToDisappear(): void {
    this.leaving = true; this.focusGeneration++; this.pendingFocus = '';
    this.getUIContext().setKeyboardAvoidMode(this.previousKeyboardMode);
  }

  private afterFrame(action: () => void): void {
    this.getUIContext().postFrameCallback(new EditorFrameCallback(action));
  }

  private childArrowPath(): string {
    // Path coordinates use physical pixels; keep the icon consistent at every display density.
    const scale = this.getUIContext().vp2px(1);
    return `M ${4 * scale} ${5 * scale} H ${10 * scale} Q ${15 * scale} ${5 * scale} ${15 * scale} ${10 * scale} V ${18 * scale} M ${11 * scale} ${14 * scale} L ${15 * scale} ${18 * scale} L ${19 * scale} ${14 * scale}`;
  }

  private focusTask(id: string): void {
    if (!id || this.leaving) return;
    const generation = ++this.focusGeneration;
    this.pendingFocus = id;
    this.afterFrame(() => {
      if (this.leaving || generation !== this.focusGeneration) return;
      const index = this.vm.rows.findIndex((row: TaskRow) => row.item.id === id);
      if (index < 0) return;
      this.scroller.scrollToIndex(index, false, ScrollAlign.CENTER);
      this.focusWhenReady(id, generation);
    });
  }

  private focusWhenReady(id: string, generation: number, attempt: number = 0): void {
    this.afterFrame(() => {
      if (this.leaving || generation !== this.focusGeneration || this.pendingFocus !== id) return;
      try {
        this.getUIContext().getFocusController().requestFocus('task-input-' + id);
      } catch (error) {
        // Virtual rows can be materialized a frame later than the scroll request.
        if (attempt < 3) this.focusWhenReady(id, generation, attempt + 1);
        else { this.pendingFocus = ''; Logger.error('TaskEditorFocus', error as Error); }
      }
    });
  }

  private async removeTask(row: TaskRow): Promise<void> {
    if (this.vm.busy || this.vm.readOnly || this.confirming) return;
    if (row.item.subItems.length && !await this.confirm('删除任务及子任务？', '此任务及其全部子任务都会删除，返回时自动保存。')) return;
    this.focusGeneration++; this.pendingFocus = '';
    this.vm.remove(row.item.id);
  }

  private async confirm(title: string, message: string): Promise<boolean> {
    if (this.confirming) return false;
    this.confirming = true;
    try {
      const result = await this.getUIContext().getPromptAction().showDialog({ title: title, message: message,
        buttons: [{ text: '取消', color: $r('app.color.sn_accent') }, { text: '确认', color: $r('app.color.sn_danger') }] });
      return result.index === 1;
    } catch (error) { return false; }
    finally { this.confirming = false; }
  }

  private async back(): Promise<void> {
    if (this.vm.busy || this.confirming || this.closing || this.leaving) return;
    this.closing = true;
    try {
      if (await this.vm.saveOnExit(this.repository)) { this.leaving = true; this.onClose(); }
    } finally { this.closing = false; }
  }

  build() {
    NavDestination() {
      Column({ space: 12 }) {
        Row({ space: 8 }) {
          IconAction({ icon: $r('sys.symbol.chevron_left'), label: '返回', quiet: true,
            available: !this.vm.busy, onAction: () => this.back() })
          Text(this.vm.draft.isArchived ? '归档清单' : this.vm.isNew ? '新建清单' : '编辑清单')
            .fontSize(14).textAlign(TextAlign.Center).layoutWeight(1).fontColor($r('app.color.sn_secondary'))
          if (!this.vm.draft.isArchived) {
          Button({ type: ButtonType.Normal }) {
            SymbolGlyph($r('sys.symbol.ellipsis_circle')).fontSize(20).fontColor([$r('app.color.sn_secondary')]).accessibilityLevel('no')
          }.width(44).height(44).backgroundColor(Color.Transparent)
            .enabled(!this.vm.loading && !this.vm.failed && !this.vm.busy).bindMenu(this.listMenu).accessibilityText('清单更多操作')
          }
          if (!this.vm.readOnly) {
            Button(this.vm.busy ? '保存中' : '保存').height(48)
              .backgroundColor(Color.Transparent).fontColor($r('app.color.sn_accent'))
              .enabled(!this.vm.busy && !this.vm.loading && !this.vm.failed)
              .onClick(async () => { if (await this.vm.save(this.repository)) this.onClose(); })
          }
        }.width('100%')
        if (this.vm.error) { Text(this.vm.error).fontColor($r('app.color.sn_danger')).width('100%') }
        if (this.vm.loading) {
          LoadingProgress().layoutWeight(1).width(40)
        } else if (this.vm.failed) {
          Button('重试').height(48).onClick(() => { this.vm.load(this.repository, this.listId); })
        } else {
          if (this.vm.readOnly) {
            Text(this.vm.draft.title || '未命名清单').fontSize(26).fontWeight(FontWeight.Bold).fontColor($r('app.color.sn_text'))
              .width('100%').copyOption(CopyOptions.LocalDevice)
            Text(this.vm.draft.isArchived ? '已归档，只读。恢复后可修改任务。' : '此清单已锁定，当前为只读。')
              .fontSize(13).fontColor($r('app.color.sn_secondary')).width('100%')
          } else {
          TextInput({ text: this.vm.draft.title, placeholder: '清单标题' }).height(64).fontSize(26).fontWeight(FontWeight.Bold).padding(0).maxLength(1000)
            .fontColor($r('app.color.sn_text')).backgroundColor(Color.Transparent)
            .enabled(!this.vm.readOnly && !this.vm.busy).onChange((value: string) => this.vm.updateTitle(value))
            .enterKeyType(EnterKeyType.Next)
            .onSubmit((key: EnterKeyType, event: SubmitEvent) => {
              event.keepEditableState(); this.focusTask(this.vm.next());
            })
            .accessibilityText('清单标题')
          }
          Row() {
            Text(this.vm.progress).fontColor($r('app.color.sn_secondary')).layoutWeight(1)
            if (!this.vm.readOnly) {
            Text('显示完成项').fontSize(14).fontColor($r('app.color.sn_secondary'))
            Toggle({ type: ToggleType.Switch, isOn: this.vm.draft.isArchived || this.vm.draft.showCompleted })
              .enabled(!this.vm.readOnly && !this.vm.busy).onChange((value: boolean) => this.vm.showCompleted(value))
              .accessibilityText('显示已完成任务')
            }
          }.width('100%')
          List({ space: 4, scroller: this.scroller }) {
            Repeat<TaskRow>(this.vm.rows).each((entry: RepeatItem<TaskRow>) => {
              ListItem() { this.taskRow(entry) }
                .swipeAction(this.vm.readOnly ? undefined : {
                  end: (): void => { this.deleteAction(entry); }, edgeEffect: SwipeEdgeEffect.None
                })
            }).key((row: TaskRow) => row.item.id).virtualScroll()
          }.layoutWeight(1).width('100%')
          if (!this.vm.readOnly) {
            Button('＋ 添加任务', { type: ButtonType.Normal }).height(48).width('100%')
              .backgroundColor(Color.Transparent).fontColor($r('app.color.sn_accent'))
              .enabled(!this.vm.busy).onClick(() => this.focusTask(this.vm.add()))
          } else if (this.vm.draft.isArchived) {
            Row() {
              Blank()
              Button('恢复清单', { type: ButtonType.Normal }).constraintSize({ minHeight: 48 }).padding({ left: 18, right: 18 })
                .borderRadius(UiTokens.cardRadius).backgroundColor($r('app.color.sn_surface')).fontColor($r('app.color.sn_text'))
                .enabled(!this.vm.busy).onClick(async () => { if (await this.vm.archive(this.repository)) this.onClose(); })
            }.width('100%')
          }
        }
      }.padding({ left: UiTokens.pageInset, right: UiTokens.pageInset, top: 16, bottom: 20 })
        .width('100%').height('100%').backgroundColor($r('app.color.sn_background'))
    }.hideTitleBar(true).onBackPressed(() => { this.back(); return true; })
      .backgroundColor($r('app.color.sn_background'))
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
  }

  // Keep the RepeatItem reference so reused virtual rows receive their current item and ID.
  @Builder
  private taskRow($$: RepeatItem<TaskRow>) {
    Column({ space: 8 }) {
      Row({ space: 4 }) {
        Checkbox({ name: $$.item.item.id }).select($$.item.item.isDone).width(48).height(48).padding(12)
          .selectedColor($r('app.color.sn_accent')).mark({ strokeColor: $r('app.color.sn_on_accent') })
          .enabled(!this.vm.readOnly && !this.vm.busy)
          .onChange((value: boolean) => this.vm.updateItem($$.item.item.id, $$.item.item.text, value))
          .accessibilityText('完成任务：' + $$.item.item.text)
        if (this.vm.readOnly) {
          Text($$.item.item.text).layoutWeight(1).fontColor($r('app.color.sn_text')).copyOption(CopyOptions.LocalDevice)
        } else {
          TextInput({ text: $$.item.item.text, placeholder: '任务内容' }).layoutWeight(1).height(48).maxLength(100000)
            .id('task-input-' + $$.item.item.id).enterKeyType(EnterKeyType.Next)
            .fontColor($r('app.color.sn_text')).backgroundColor(Color.Transparent).enabled(!this.vm.busy)
            .onChange((value: string) => this.vm.updateItem($$.item.item.id, value))
            .onSubmit((key: EnterKeyType, event: SubmitEvent) => {
              event.keepEditableState(); this.focusTask(this.vm.next($$.item.item.id));
            })
            .onAppear(() => {
              if (this.pendingFocus === $$.item.item.id) this.focusWhenReady($$.item.item.id, this.focusGeneration);
            })
            .onFocus(() => { if (this.pendingFocus === $$.item.item.id) this.pendingFocus = ''; })
            .accessibilityText('任务内容')
        }
        if (!this.vm.readOnly) {
          Button({ type: ButtonType.Normal }) {
            Path().commands(this.childArrowPath()).width(22).height(22)
              .fill(Color.Transparent).stroke($r('app.color.sn_secondary')).strokeWidth(1.6)
              .strokeLineCap(LineCapStyle.Round).strokeLineJoin(LineJoinStyle.Round).accessibilityLevel('no')
          }.width(44).height(48).backgroundColor(Color.Transparent)
            .enabled(!this.vm.busy && $$.item.depth < 15)
            .onClick(() => this.focusTask(this.vm.add($$.item.item.id)))
            .accessibilityText('添加子任务：' + $$.item.item.text)
          Button({ type: ButtonType.Normal }) {
            SymbolGlyph($r('sys.symbol.ellipsis_circle')).fontSize(18).fontColor([$r('app.color.sn_secondary')]).accessibilityLevel('no')
          }.width(44).height(48).backgroundColor(Color.Transparent).enabled(!this.vm.busy)
            .bindMenu((): void => { this.rowMenu($$.item); }).accessibilityText('任务更多操作：' + $$.item.item.text)
        }
      }.width('100%')
    }.padding({ left: 4 + Math.min($$.item.depth, 3) * 12, right: 4, top: 4, bottom: 4 })
      .backgroundColor($r('app.color.sn_background'))
      .border({ width: { bottom: 0.5 }, color: $r('app.color.sn_line') })
  }

  @Builder
  private deleteAction($$: RepeatItem<TaskRow>) {
    Button('删除', { type: ButtonType.Normal }).width(72).height(56).borderRadius(8)
      .backgroundColor($r('app.color.sn_danger')).fontColor($r('app.color.sn_on_danger'))
      .enabled(!this.vm.busy).onClick(() => this.removeTask($$.item))
      .accessibilityText('删除任务：' + $$.item.item.text)
  }
  @Builder
  private rowMenu(row: TaskRow) {
    Menu() {
      MenuItem({ content: '添加子任务' }).enabled(row.depth < 15).onClick(() => this.focusTask(this.vm.add(row.item.id)))
      MenuItem({ content: '删除任务及子任务' }).onClick(() => this.removeTask(row))
    }
  }

  @Builder
  private listMenu() {
    Menu() {
      if (!this.vm.readOnly) {
        MenuItem({ content: this.vm.draft.weeklyTemplateDays ? '已应用一周模板' : '应用一周模板' })
          .enabled(!this.vm.draft.weeklyTemplateDays).onClick(async () => {
            if (await this.confirm('应用一周模板？', '已有任务归入今天，生成周一至周日分组。每张清单只能应用一次。')) this.vm.applyWeekly();
          })
      }
      if (!this.vm.isNew) {
        MenuItem({ content: this.vm.draft.isArchived ? '恢复清单' : '归档清单' }).onClick(async () => {
          if (await this.vm.archive(this.repository)) this.onClose();
        })
        if (!this.vm.readOnly) {
          MenuItem({ content: '删除清单' }).onClick(async () => {
            if (await this.confirm('删除清单？', '清单和全部子任务将删除，无法恢复。') && await this.vm.delete(this.repository)) this.onClose();
          })
        }
      }
    }
  }
}
