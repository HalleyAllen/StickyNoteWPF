import { NoteRepository } from 'core.data';
import { EmptyState, PageHeading, CreateAction, UiTokens, IconAction } from 'common.ui';
import { TasksViewModel, TaskListRow } from '../viewmodel/TasksViewModel';

@ComponentV2
export struct TasksPage {
  @Require @Param repository: NoteRepository;
  @Param archived: boolean = false;
  @Param showHeading: boolean = true;
  @Param refreshToken: number = 0;
  @Event onEdit: (id: string) => void = () => {};
  @Local private vm: TasksViewModel = new TasksViewModel();

  aboutToAppear(): void { this.vm.archived = this.archived; this.vm.load(this.repository); }
  @Monitor('refreshToken', 'archived')
  onRefresh(): void { this.vm.archived = this.archived; this.vm.load(this.repository); }

  build() {
    Column({ space: 16 }) {
      if (this.showHeading) {
        PageHeading({ title: '清单', subtitle: this.vm.loading ? '正在读取…' : this.vm.error ? '' : `${this.vm.lists.length} 份清单` })
      }
      Search({ value: this.vm.query, placeholder: '搜索清单' }).height(46).borderRadius(UiTokens.cardRadius)
        .fontColor($r('app.color.sn_text')).backgroundColor($r('app.color.sn_surface'))
        .onChange((value: string) => { this.vm.query = value; }).accessibilityText('搜索清单和任务')
      Row() {
        Text(this.archived ? '已归档清单' : '全部清单').fontSize(14).fontWeight(FontWeight.Medium).fontColor($r('app.color.sn_text'))
        Blank()
        IconAction({ icon: this.vm.expanded ? $r('sys.symbol.chevron_up') : $r('sys.symbol.chevron_down'),
          label: this.vm.expanded ? '收起全部清单' : '展开全部清单', active: this.vm.expanded,
          available: !this.vm.loading && !this.vm.error && this.vm.visibleLists.length > 0,
          onAction: () => { this.vm.expanded = !this.vm.expanded; } })
      }.width('100%')
      if (this.vm.mutationError) {
        Text(this.vm.mutationError).fontSize(14).fontColor($r('app.color.sn_danger')).width('100%')
      }
      if (this.vm.loading) {
        LoadingProgress().width(40).layoutWeight(1).color($r('app.color.sn_accent'))
      } else if (this.vm.error) {
        Column() {
          EmptyState({ title: '暂时无法读取', message: this.vm.error, actionLabel: '重试', onAction: () => this.vm.load(this.repository) })
        }.layoutWeight(1).justifyContent(FlexAlign.Center)
      } else if (!this.vm.visibleLists.length) {
        Column() {
          EmptyState({ title: this.vm.query ? '没有找到相关清单' : this.archived ? '还没有归档清单' : '还没有清单',
            message: this.vm.query ? '试试其他关键词。' : this.archived ? '归档的清单可以随时恢复。' : '点击新建，列出要做的事。' })
        }.layoutWeight(1).justifyContent(FlexAlign.Center)
      } else {
        List() {
          Repeat<TaskListRow>(this.vm.rows).each((entry: RepeatItem<TaskListRow>) => {
            ListItem() {
              if (entry.item.item) { this.taskRow(entry.item) }
              else { this.listHeading(entry.item) }
            }
          }).key((row: TaskListRow) => row.key).virtualScroll()
        }.layoutWeight(1).width('100%')
      }
      if (!this.archived) {
        Row() {
          Blank()
          CreateAction({ label: '新建清单', available: !this.vm.loading && !this.vm.error && !this.vm.busy, onAction: () => this.onEdit('') })
        }.width('100%')
      }
    }.padding({ left: UiTokens.pageInset, right: UiTokens.pageInset, top: this.showHeading ? 24 : 0, bottom: 20 })
      .width('100%').height('100%').backgroundColor($r('app.color.sn_background'))
  }

  @Builder
  private listHeading(row: TaskListRow) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 12 }) {
        Column({ space: 12 }) {
          Text(row.list.title || '未命名清单').fontSize(17).fontWeight(FontWeight.Medium).fontColor($r('app.color.sn_text'))
          if (!this.vm.expanded || !row.list.items.length) {
            Text(this.vm.nextPending(row.list.items) || (row.list.items.length ? '全部完成' : '还没有任务'))
              .fontSize(13).fontColor($r('app.color.sn_secondary')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          Progress({ value: this.vm.completed(row.list.items), total: Math.max(1, this.vm.total(row.list.items)), type: ProgressType.Linear })
            .width('100%').height(3).color($r('app.color.sn_accent')).backgroundColor($r('app.color.sn_line'))
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        Text(`${this.vm.completed(row.list.items)} / ${this.vm.total(row.list.items)}`).fontSize(13).fontColor($r('app.color.sn_secondary'))
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([$r('app.color.sn_secondary')]).accessibilityLevel('no')
      }.padding(18).width('100%')
    }.width('100%').margin({ top: 12 }).backgroundColor($r('app.color.sn_surface'))
      .borderRadius({ topLeft: 8, topRight: 8, bottomLeft: row.last ? 8 : 0, bottomRight: row.last ? 8 : 0 })
      .enabled(!this.vm.busy).onClick(() => this.onEdit(row.list.id))
      .accessibilityText('打开清单：' + (row.list.title || '未命名清单') + (row.list.isArchived || row.list.isLocked ? '，只读' : ''))
  }

  @Builder
  private taskRow(row: TaskListRow) {
    Row({ space: 4 }) {
      Checkbox({ name: row.key }).select(row.item!.isDone).width(44).height(44).padding(12)
        .selectedColor($r('app.color.sn_accent')).mark({ strokeColor: $r('app.color.sn_on_accent') })
        .enabled(!this.vm.busy && !row.list.isArchived && !row.list.isLocked)
        .onChange((done: boolean) => this.vm.setDone(this.repository, row.list.id, row.item!.id, done))
        .accessibilityText('完成任务：' + (row.item!.text || '未命名任务'))
      Text(row.item!.text || '未命名任务').fontSize(15).layoutWeight(1)
        .fontColor(row.item!.isDone ? $r('app.color.sn_secondary') : $r('app.color.sn_text'))
        .decoration({ type: row.item!.isDone ? TextDecorationType.LineThrough : TextDecorationType.None })
    }.constraintSize({ minHeight: 52 }).padding({ left: 6 + Math.min(row.depth, 3) * 12, right: 18, bottom: row.last ? 10 : 0 })
      .width('100%').backgroundColor($r('app.color.sn_surface'))
      .borderRadius({ bottomLeft: row.last ? 8 : 0, bottomRight: row.last ? 8 : 0 })
  }
}
