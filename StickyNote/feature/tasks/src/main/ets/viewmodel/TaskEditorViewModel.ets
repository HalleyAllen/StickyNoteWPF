import { TaskList, TaskItem, SyncData, validateSnapshot, createTaskList, createTask } from 'core.model';
import { NoteRepository } from 'core.data';
import { errorMessage, Logger } from 'common.util';

export class TaskRow {
  item: TaskItem;
  depth: number;
  constructor(item: TaskItem, depth: number) { this.item = item; this.depth = depth; }
}

@ObservedV2
export class TaskEditorViewModel {
  @Trace draft: TaskList = new TaskList();
  @Trace loading: boolean = true;
  @Trace busy: boolean = false;
  @Trace failed: boolean = false;
  @Trace error: string = '';
  @Trace isNew: boolean = true;
  private baseline: string = '';

  get dirty(): boolean { return !this.loading && !this.failed && JSON.stringify(this.draft) !== this.baseline; }
  get readOnly(): boolean { return this.draft.isArchived || this.draft.isLocked; }

  @Computed
  get rows(): TaskRow[] {
    const rows: TaskRow[] = [];
    const visit = (items: TaskItem[], depth: number): void => {
      for (const item of items) {
        if (this.draft.isArchived || this.draft.showCompleted || !item.isDone) {
          rows.push(new TaskRow(item, depth)); visit(item.subItems, depth + 1);
        }
      }
    };
    visit(this.draft.items, 0);
    return rows;
  }

  @Computed
  get progress(): string {
    let total = 0; let done = 0;
    const visit = (items: TaskItem[]): void => {
      items.forEach((item: TaskItem) => { total++; if (item.isDone) done++; visit(item.subItems); });
    };
    visit(this.draft.items);
    return `已完成 ${done}/${total}`;
  }

  async load(repository: NoteRepository, id: string): Promise<void> {
    this.loading = true; this.failed = false; this.error = '';
    try {
      this.draft = id ? await repository.findTaskList(id) : createTaskList();
      this.isNew = !id;
      this.baseline = JSON.stringify(this.draft);
    } catch (error) { Logger.error('TaskEditorLoad', error as Error); this.failed = true; this.error = '读取失败，请重试。'; }
    finally { this.loading = false; }
  }

  updateTitle(title: string): void { this.edit((list: TaskList) => { list.title = title; }); }
  showCompleted(value: boolean): void { this.edit((list: TaskList) => { list.showCompleted = value; }); }

  updateItem(id: string, text: string, done?: boolean): void {
    this.edit((list: TaskList) => {
      const item = this.find(list.items, id);
      if (!item) return;
      item.text = text;
      if (done !== undefined) item.isDone = done;
    });
  }

  add(parentId: string = ''): string {
    let addedId = '';
    this.edit((list: TaskList) => {
      let items = list.items;
      const days = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];
      const target = parentId || (list.weeklyTemplateDays ? list.weeklyTemplateDays[days[new Date().getDay()]] : '');
      if (target) {
        const parent = this.find(list.items, target);
        if (!parent) return;
        if (this.depth(list.items, target, 0) >= 15) throw new Error('子任务最多支持 16 层。');
        items = parent.subItems;
      }
      const item = createTask(); item.text = '';
      item.order = items.reduce((max: number, task: TaskItem) => Math.max(max, task.order), 0) + 1;
      items.push(item);
      addedId = item.id;
    });
    return addedId && this.find(this.draft.items, addedId) ? addedId : '';
  }

  next(id: string = ''): string {
    if (this.busy || this.readOnly || this.loading || this.failed) return '';
    if (!id) return this.rows[0]?.item.id || this.add();
    const siblings = this.siblings(this.draft.items, id);
    if (!siblings) return '';
    const index = siblings.findIndex((item: TaskItem) => item.id === id);
    const following = siblings.slice(index + 1).find((item: TaskItem) => this.draft.showCompleted || !item.isDone);
    if (following) return following.id;
    // Repeated Enter on an empty trailing row must not create endless blank tasks.
    if (!siblings[index].text.trim()) return id;
    let addedId = '';
    this.edit((list: TaskList) => {
      const items = this.siblings(list.items, id);
      if (!items) return;
      const item = createTask(); item.text = '';
      item.order = items.reduce((max: number, task: TaskItem) => Math.max(max, task.order), 0) + 1;
      items.splice(items.findIndex((entry: TaskItem) => entry.id === id) + 1, 0, item);
      addedId = item.id;
    });
    return addedId && this.find(this.draft.items, addedId) ? addedId : '';
  }

  async saveOnExit(repository: NoteRepository): Promise<boolean> {
    if (this.busy) return false;
    if (!this.dirty || this.readOnly) return true;
    return this.save(repository);
  }

  remove(id: string): void {
    this.edit((list: TaskList) => {
      const remove = (items: TaskItem[]): TaskItem[] => items.filter((item: TaskItem) => item.id !== id)
        .map((item: TaskItem) => { item.subItems = remove(item.subItems); return item; });
      list.items = remove(list.items);
    });
  }

  applyWeekly(today: number = new Date().getDay()): void {
    this.edit((list: TaskList) => {
      if (list.weeklyTemplateDays) return;
      const keys = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
      const labels = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
      const existing = list.items;
      const days: Record<string, string> = {};
      list.items = keys.map((key: string, index: number) => {
        const group = createTask(); group.text = labels[index]; group.order = 7 - index;
        group.subItems = (index + 1) % 7 === today && existing.length ? existing : [createTask()];
        days[key] = group.id;
        return group;
      });
      list.weeklyTemplateDays = days;
    });
  }

  async save(repository: NoteRepository): Promise<boolean> {
    if (this.busy || this.failed || this.loading || this.readOnly) return false;
    return this.run(async () => {
      await repository.saveTaskList(this.draft);
      this.baseline = JSON.stringify(this.draft); this.isNew = false;
    });
  }

  async archive(repository: NoteRepository): Promise<boolean> {
    if (this.busy || this.isNew) return false;
    if (this.dirty && !this.readOnly && !await this.save(repository)) return false;
    return this.run(() => repository.archiveTaskList(this.draft.id, !this.draft.isArchived));
  }

  async delete(repository: NoteRepository): Promise<boolean> {
    if (this.busy || this.isNew || this.readOnly) return false;
    return this.run(() => repository.deleteTaskList(this.draft.id));
  }

  private async run(action: () => Promise<void>): Promise<boolean> {
    this.busy = true; this.error = '';
    try { await action(); return true; }
    catch (error) { Logger.error('TaskEditorOperation', error as Error); this.error = '操作失败，草稿已保留。' + errorMessage(error as Error); return false; }
    finally { this.busy = false; }
  }

  private edit(action: (list: TaskList) => void): void {
    if (this.busy || this.readOnly || this.loading || this.failed) return;
    const copy = JSON.parse(JSON.stringify(this.draft)) as TaskList;
    try {
      action(copy);
      const snapshot = new SyncData(); snapshot.taskLists = [copy]; validateSnapshot(snapshot);
      this.draft = copy; this.error = '';
    }
    catch (error) { this.error = errorMessage(error as Error); }
  }

  private find(items: TaskItem[], id: string): TaskItem | undefined {
    for (const item of items) {
      if (item.id === id) return item;
      const found = this.find(item.subItems, id); if (found) return found;
    }
    return undefined;
  }

  private siblings(items: TaskItem[], id: string): TaskItem[] | undefined {
    if (items.some((item: TaskItem) => item.id === id)) return items;
    for (const item of items) {
      const found = this.siblings(item.subItems, id); if (found) return found;
    }
    return undefined;
  }

  private depth(items: TaskItem[], id: string, depth: number): number {
    for (const item of items) {
      if (item.id === id) return depth;
      const found = this.depth(item.subItems, id, depth + 1); if (found >= 0) return found;
    }
    return -1;
  }
}
