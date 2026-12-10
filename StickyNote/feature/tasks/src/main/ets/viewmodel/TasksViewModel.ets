import { TaskList, TaskItem } from 'core.model';
import { NoteRepository } from 'core.data';
import { errorMessage, Logger } from 'common.util';

export class TaskListRow {
  list: TaskList;
  item?: TaskItem;
  depth: number;
  last: boolean = false;
  key: string;
  constructor(list: TaskList, item?: TaskItem, depth: number = 0) {
    this.list = list; this.item = item; this.depth = depth;
    this.key = list.id + '/' + (item ? item.id : 'header');
  }
}

@ObservedV2
export class TasksViewModel {
  @Trace lists: TaskList[] = [];
  @Trace query: string = '';
  @Trace archived: boolean = false;
  @Trace expanded: boolean = false;
  @Trace loading: boolean = true;
  @Trace error: string = '';
  @Trace mutationError: string = '';
  @Trace busy: boolean = false;
  private generation: number = 0;

  @Computed
  get visibleLists(): TaskList[] {
    const keyword = this.query.trim().toLocaleLowerCase();
    return this.lists.filter((list: TaskList) => !keyword || list.title.toLocaleLowerCase().includes(keyword)
      || this.matches(list.items, keyword));
  }

  @Computed
  get rows(): TaskListRow[] {
    const rows: TaskListRow[] = [];
    for (const list of this.visibleLists) {
      rows.push(new TaskListRow(list));
      if (this.expanded) this.appendRows(rows, list, list.items, 0);
      rows[rows.length - 1].last = true;
    }
    return rows;
  }

  async load(repository: NoteRepository): Promise<void> {
    const generation = ++this.generation;
    this.loading = true; this.error = ''; this.mutationError = '';
    try {
      const lists = await repository.listTasks(this.archived);
      if (generation === this.generation) this.lists = lists;
    } catch (error) {
      Logger.error('TaskListLoad', error as Error);
      if (generation === this.generation) this.error = '清单读取失败，请重试。';
    } finally { if (generation === this.generation) this.loading = false; }
  }

  async setDone(repository: NoteRepository, listId: string, taskId: string, done: boolean): Promise<boolean> {
    const list = this.lists.find((item: TaskList) => item.id === listId);
    if (this.busy || this.loading || this.error || this.archived || !list || list.isArchived || list.isLocked) return false;
    const generation = ++this.generation;
    this.busy = true; this.mutationError = '';
    try {
      await repository.setTaskDone(listId, taskId, done);
      const lists = await repository.listTasks(this.archived);
      if (generation === this.generation) this.lists = lists;
      return true;
    } catch (error) {
      Logger.error('TaskCompletion', error as Error);
      if (generation === this.generation) {
        this.mutationError = '任务更新失败，请重试。' + errorMessage(error as Error);
        // Fresh DTOs reset a checkbox's transient native selection after a failed write.
        this.lists = this.lists.map((item: TaskList) => JSON.parse(JSON.stringify(item)) as TaskList);
      }
      return false;
    } finally { this.busy = false; }
  }

  total(items: TaskItem[]): number {
    return items.reduce((count: number, item: TaskItem) => count + 1 + this.total(item.subItems), 0);
  }

  completed(items: TaskItem[]): number {
    return items.reduce((count: number, item: TaskItem) => count + (item.isDone ? 1 : 0) + this.completed(item.subItems), 0);
  }

  nextPending(items: TaskItem[]): string {
    for (const item of items) {
      if (!item.isDone) return item.text || '未命名任务';
      const child = this.nextPending(item.subItems);
      if (child) return child;
    }
    return '';
  }

  private matches(items: TaskItem[], keyword: string): boolean {
    return items.some((item: TaskItem) => item.text.toLocaleLowerCase().includes(keyword) || this.matches(item.subItems, keyword));
  }

  private appendRows(rows: TaskListRow[], list: TaskList, items: TaskItem[], depth: number): void {
    for (const item of items) {
      rows.push(new TaskListRow(list, item, depth));
      this.appendRows(rows, list, item.subItems, depth + 1);
    }
  }
}
