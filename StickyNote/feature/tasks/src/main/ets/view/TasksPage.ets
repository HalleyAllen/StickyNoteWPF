import { TaskList, TaskItem } from 'core.model';
import { NoteRepository } from 'core.data';
import { EmptyState, PageHeading, CreateAction, UiTokens } from 'common.ui';

@ComponentV2
export struct TasksPage {
  @Require @Param repository: NoteRepository;
  @Param archived: boolean = false;
  @Param refreshToken: number = 0;
  @Event onEdit: (id: string) => void = () => {};
  @Local private lists: TaskList[] = [];
  @Local private query: string = '';
  @Local private loading: boolean = true;
  @Local private error: string = '';
  private generation: number = 0;

  aboutToAppear(): void { this.load(); }
  @Monitor('refreshToken', 'archived')
  onRefresh(): void { this.load(); }

  private async load(): Promise<void> {
    const generation = ++this.generation;
    this.loading = true; this.error = '';
    try { const lists = await this.repository.listTasks(this.archived); if (generation === this.generation) this.lists = lists; }
    catch (error) { if (generation === this.generation) this.error = '清单读取失败，请重试。'; }
    finally { if (generation === this.generation) this.loading = false; }
  }

  private matches(items: TaskItem[], keyword: string): boolean {
    return items.some((item: TaskItem) => item.text.toLocaleLowerCase().includes(keyword) || this.matches(item.subItems, keyword));
  }

  @Computed
  get visibleLists(): TaskList[] {
    const keyword = this.query.trim().toLocaleLowerCase();
    return this.lists.filter((list: TaskList) => !keyword || list.title.toLocaleLowerCase().includes(keyword) || this.matches(list.items, keyword));
  }

  private total(items: TaskItem[]): number {
    return items.reduce((count: number, item: TaskItem) => count + 1 + this.total(item.subItems), 0);
  }
  private completed(items: TaskItem[]): number {
    return items.reduce((count: number, item: TaskItem) => count + (item.isDone ? 1 : 0) + this.completed(item.subItems), 0);
  }

  build() {
    Column({ space: 16 }) {
      PageHeading({ title: this.archived ? '完成的事，妥善收藏。' : '让计划，有条不紊。',
        subtitle: this.archived ? '恢复后继续原来的计划。' : '把大事拆小，一步一步完成。' })
      Search({ value: this.query, placeholder: '搜索清单和任务' }).height(48).borderRadius(8)
        .fontColor($r('app.color.sn_text')).backgroundColor($r('app.color.sn_surface'))
        .onChange((value: string) => { this.query = value; })
      if (this.loading) {
        LoadingProgress().width(40).layoutWeight(1).color($r('app.color.sn_accent'))
      } else if (this.error) {
        Column() {
        EmptyState({ title: '暂时无法读取', message: this.error, actionLabel: '重试', onAction: () => { this.load(); } })
        }.layoutWeight(1).justifyContent(FlexAlign.Center)
      } else if (!this.visibleLists.length) {
        Column() {
        EmptyState({ title: this.query ? '没有找到相关清单' : this.archived ? '暂无归档清单' : '把计划变成行动',
          message: this.query ? '试试其他关键词。' : '将任务拆成小步骤，逐一完成。',
          actionLabel: '', onAction: () => this.onEdit('') })
        }.layoutWeight(1).justifyContent(FlexAlign.Center)
      } else {
        List({ space: 12 }) {
          Repeat<TaskList>(this.visibleLists).each((entry: RepeatItem<TaskList>) => {
            ListItem() {
              Button({ type: ButtonType.Normal }) {
                Column({ space: 12 }) {
                  Text(entry.item.title || '未命名清单').fontSize(20).fontColor($r('app.color.sn_text'))
                  Text('已完成 ' + this.completed(entry.item.items) + '/' + this.total(entry.item.items))
                    .fontSize(14).fontColor($r('app.color.sn_secondary'))
                  Progress({ value: this.completed(entry.item.items), total: Math.max(1, this.total(entry.item.items)), type: ProgressType.Linear })
                    .width('100%').height(4).color($r('app.color.sn_accent')).backgroundColor($r('app.color.sn_soft'))
                  Text(entry.item.items.find((item: TaskItem) => !item.isDone)?.text || '所有根任务已完成')
                    .fontSize(14).fontColor($r('app.color.sn_secondary')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                }.padding(20).alignItems(HorizontalAlign.Start).width('100%')
              }.width('100%').borderRadius(UiTokens.cardRadius).backgroundColor($r('app.color.sn_surface'))
                .onClick(() => this.onEdit(entry.item.id))
            }
          }).key((list: TaskList) => list.id).virtualScroll()
        }.layoutWeight(1).width('100%')
      }
      if (!this.archived) {
        Row() {
          Blank()
          CreateAction({ label: '新建清单', available: !this.loading && !this.error, onAction: () => this.onEdit('') })
        }.width('100%')
      }
    }.padding(20).width('100%').height('100%').backgroundColor($r('app.color.sn_background'))
  }
}
