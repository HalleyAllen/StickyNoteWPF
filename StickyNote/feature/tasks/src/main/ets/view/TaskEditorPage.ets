import { NoteRepository } from 'core.data';
import { TaskEditorViewModel, TaskRow } from '../viewmodel/TaskEditorViewModel';

@ComponentV2
export struct TaskEditorPage {
  @Require @Param repository: NoteRepository;
  @Param listId: string = '';
  @Event onClose: () => void = () => {};
  @Local private vm: TaskEditorViewModel = new TaskEditorViewModel();
  private confirming: boolean = false;

  aboutToAppear(): void { this.vm.load(this.repository, this.listId); }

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
    if (this.vm.busy || this.confirming) return;
    if (!this.vm.dirty || await this.confirm('放弃未保存的修改？', '返回后，本次修改不会保存。')) this.onClose();
  }

  build() {
    NavDestination() {
      Column({ space: 12 }) {
        Row({ space: 8 }) {
          Button('返回').height(48).backgroundColor(Color.Transparent).fontColor($r('app.color.sn_accent')).onClick(() => this.back()).enabled(!this.vm.busy)
          Text(this.vm.draft.isArchived ? '归档清单' : '编辑清单').fontSize(14).textAlign(TextAlign.Center).layoutWeight(1).fontColor($r('app.color.sn_text'))
          Button({ type: ButtonType.Normal }) {
            Text('更多').fontSize(13).fontColor($r('app.color.sn_secondary'))
          }.width(48).height(48).backgroundColor(Color.Transparent)
            .enabled(!this.vm.loading && !this.vm.failed && !this.vm.busy).bindMenu(this.listMenu).accessibilityText('清单更多操作')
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
          TextInput({ text: this.vm.draft.title, placeholder: '清单标题' }).height(64).fontSize(26).fontWeight(FontWeight.Bold).padding(0).maxLength(1000)
            .fontColor($r('app.color.sn_text')).backgroundColor(Color.Transparent)
            .enabled(!this.vm.readOnly && !this.vm.busy).onChange((value: string) => this.vm.updateTitle(value))
            .accessibilityText('清单标题')
          Row() {
            Text(this.vm.progress).fontColor($r('app.color.sn_secondary')).layoutWeight(1)
            Text('显示完成项').fontSize(14).fontColor($r('app.color.sn_secondary'))
            Toggle({ type: ToggleType.Switch, isOn: this.vm.draft.isArchived || this.vm.draft.showCompleted })
              .enabled(!this.vm.readOnly && !this.vm.busy).onChange((value: boolean) => this.vm.showCompleted(value))
              .accessibilityText('显示已完成任务')
          }.width('100%')
          List({ space: 12 }) {
            Repeat<TaskRow>(this.vm.rows).each((entry: RepeatItem<TaskRow>) => {
              ListItem() { this.taskRow(entry.item) }
            }).key((row: TaskRow) => row.item.id).virtualScroll()
          }.layoutWeight(1).width('100%')
          if (!this.vm.readOnly) {
            Button('＋ 添加任务', { type: ButtonType.Normal }).height(48).width('100%')
              .backgroundColor(Color.Transparent).fontColor($r('app.color.sn_accent'))
              .enabled(!this.vm.busy).onClick(() => this.vm.add())
          }
        }
      }.padding(16).width('100%').height('100%').backgroundColor($r('app.color.sn_background'))
    }.hideTitleBar(true).onBackPressed(() => { this.back(); return true; })
      .backgroundColor($r('app.color.sn_background'))
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
  }

  @Builder
  private taskRow(row: TaskRow) {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Checkbox({ name: row.item.id }).select(row.item.isDone).width(48).height(48).padding(12)
          .enabled(!this.vm.readOnly && !this.vm.busy)
          .onChange((value: boolean) => this.vm.updateItem(row.item.id, row.item.text, value))
          .accessibilityText('完成任务：' + row.item.text)
        if (this.vm.readOnly) {
          Text(row.item.text).layoutWeight(1).fontColor($r('app.color.sn_text'))
        } else {
          TextInput({ text: row.item.text, placeholder: '任务内容' }).layoutWeight(1).height(48).maxLength(100000)
            .fontColor($r('app.color.sn_text')).backgroundColor(Color.Transparent).enabled(!this.vm.busy)
            .onChange((value: string) => this.vm.updateItem(row.item.id, value))
            .accessibilityText('任务内容')
        }
        if (!this.vm.readOnly) {
          Button({ type: ButtonType.Normal }) {
            Text('更多').fontSize(13).fontColor($r('app.color.sn_secondary'))
          }.width(48).height(48).backgroundColor(Color.Transparent).enabled(!this.vm.busy)
            .bindMenu((): void => { this.rowMenu(row); }).accessibilityText('任务更多操作：' + row.item.text)
        }
      }.width('100%')
    }.padding(4).margin({ left: Math.min(row.depth, 3) * 12 })
      .border({ width: { bottom: 0.5 }, color: $r('app.color.sn_line') })
  }
  @Builder
  private rowMenu(row: TaskRow) {
    Menu() {
      MenuItem({ content: '添加子任务' }).enabled(row.depth < 15).onClick(() => this.vm.add(row.item.id))
      MenuItem({ content: '删除任务及子任务' }).onClick(async () => {
        if (await this.confirm('删除任务？', '此任务及其子任务都会移除，保存后生效。')) this.vm.remove(row.item.id);
      })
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
