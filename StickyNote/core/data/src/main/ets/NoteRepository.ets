import { Note, TaskList, TaskItem, SyncData, copySnapshot, validateSnapshot } from 'core.model';
import { SnapshotStore } from './SnapshotStore';
import { Logger } from 'common.util';

export class LocalSnapshot {
  revision: number;
  data: SyncData;
  constructor(revision: number, data: SyncData) { this.revision = revision; this.data = data; }
}

export class NoteRepository {
  private snapshot?: SyncData;
  private loading?: Promise<SyncData>;
  private queue: Promise<void> = Promise.resolve();
  private store: SnapshotStore;
  private revision: number = 0;

  constructor(store: SnapshotStore) { this.store = store; }

  private async load(): Promise<SyncData> {
    if (this.snapshot) return this.snapshot;
    if (this.loading) return this.loading;
    this.loading = this.readSnapshot();
    try { return await this.loading; }
    finally { this.loading = undefined; }
  }

  private async readSnapshot(): Promise<SyncData> {
    const loaded = await this.store.read();
    validateSnapshot(loaded);
    this.snapshot = copySnapshot(loaded);
    return this.snapshot;
  }

  async list(archived: boolean = false): Promise<Note[]> {
    await this.queue;
    return copySnapshot(await this.load()).notes.filter((note: Note) => note.isArchived === archived);
  }

  async find(id: string): Promise<Note> {
    await this.queue;
    const note = copySnapshot(await this.load()).notes.find((item: Note) => item.id === id);
    if (!note) throw new Error('这张便签已不存在，请返回列表。');
    return note;
  }

  save(note: Note): Promise<void> {
    // Freeze the input now: callers may keep editing while the queued operation waits.
    const captured = JSON.parse(JSON.stringify(note)) as Note;
    return this.mutate((next: SyncData): void => {
      const index = next.notes.findIndex((item: Note) => item.id === captured.id);
      if (index >= 0) {
        if (next.notes[index].isLocked || next.notes[index].isArchived) throw new Error('该便签当前为只读状态。');
        next.notes[index] = captured;
      } else {
        next.notes.push(captured);
      }
    });
  }

  delete(id: string): Promise<void> {
    return this.mutate((next: SyncData): void => {
      const existing = next.notes.find((note: Note) => note.id === id);
      if (!existing) throw new Error('这张便签已不存在。');
      if (existing.isLocked) throw new Error('锁定便签不能删除。');
      next.notes = next.notes.filter((note: Note) => note.id !== id);
    });
  }

  setArchived(id: string, archived: boolean): Promise<void> {
    return this.mutate((next: SyncData): void => {
      const note = next.notes.find((item: Note) => item.id === id);
      if (!note) throw new Error('这张便签已不存在。');
      note.isArchived = archived;
      if (archived) note.isOpen = false;
    });
  }

  async listTasks(archived: boolean = false): Promise<TaskList[]> {
    await this.queue;
    return copySnapshot(await this.load()).taskLists.filter((list: TaskList) => list.isArchived === archived);
  }

  async findTaskList(id: string): Promise<TaskList> {
    await this.queue;
    const list = copySnapshot(await this.load()).taskLists.find((item: TaskList) => item.id === id);
    if (!list) throw new Error('清单已不存在，请返回列表。');
    return list;
  }

  saveTaskList(list: TaskList): Promise<void> {
    const captured = JSON.parse(JSON.stringify(list)) as TaskList;
    return this.mutate((next: SyncData): void => {
      const index = next.taskLists.findIndex((item: TaskList) => item.id === captured.id);
      if (index >= 0) {
        if (next.taskLists[index].isLocked || next.taskLists[index].isArchived) throw new Error('清单当前为只读状态。');
        next.taskLists[index] = captured;
      } else next.taskLists.push(captured);
    });
  }

  archiveTaskList(id: string, archived: boolean): Promise<void> {
    return this.mutate((next: SyncData): void => {
      const list = next.taskLists.find((item: TaskList) => item.id === id);
      if (!list) throw new Error('清单已不存在。');
      list.isArchived = archived;
      if (archived) list.isOpen = false;
    });
  }

  setTaskDone(listId: string, taskId: string, done: boolean): Promise<void> {
    // Change the latest queued snapshot instead of saving a potentially stale list from the overview.
    return this.mutate((next: SyncData): void => {
      const list = next.taskLists.find((item: TaskList) => item.id === listId);
      if (!list) throw new Error('清单已不存在。');
      if (list.isArchived || list.isLocked) throw new Error('清单当前为只读状态。');
      const task = this.findTask(list.items, taskId);
      if (!task) throw new Error('任务已不存在，请刷新清单。');
      task.isDone = done;
    });
  }

  private findTask(items: TaskItem[], id: string): TaskItem | undefined {
    for (const item of items) {
      if (item.id === id) return item;
      const found = this.findTask(item.subItems, id);
      if (found) return found;
    }
    return undefined;
  }

  deleteTaskList(id: string): Promise<void> {
    return this.mutate((next: SyncData): void => {
      const list = next.taskLists.find((item: TaskList) => item.id === id);
      if (!list || list.isLocked) throw new Error('清单不存在或已锁定。');
      next.taskLists = next.taskLists.filter((item: TaskList) => item.id !== id);
    });
  }

  async capture(): Promise<LocalSnapshot> {
    await this.queue;
    const data = await this.load();
    return new LocalSnapshot(this.revision, copySnapshot(data));
  }

  replaceFromSync(data: SyncData, expectedRevision: number): Promise<void> {
    const captured = copySnapshot(data);
    const operation = this.queue.then(async (): Promise<void> => {
      if (this.revision !== expectedRevision) throw new Error('同步期间本机数据已修改，请重新同步。');
      const previous = await this.load();
      validateSnapshot(captured);
      for (const note of captured.notes) {
        const local = previous.notes.find((item: Note) => item.id === note.id);
        note.left = local?.left ?? 200; note.top = local?.top ?? 200;
        note.width = local?.width ?? 220; note.height = local?.height ?? 220;
        note.isOpen = false; note.backgroundImagePath = local?.backgroundImagePath ?? '';
      }
      for (const list of captured.taskLists) {
        const local = previous.taskLists.find((item: TaskList) => item.id === list.id);
        list.left = local?.left ?? 200; list.top = local?.top ?? 150;
        list.isOpen = false; list.backgroundImagePath = local?.backgroundImagePath ?? null;
      }
      await this.store.backup(previous);
      await this.store.write(captured);
      this.snapshot = captured; this.revision++;
    });
    this.queue = operation.catch((): void => {});
    return operation;
  }

  private mutate(change: (data: SyncData) => void): Promise<void> {
    const operation = this.queue.then(async (): Promise<void> => {
      const log = Logger.begin('SnapshotMutation');
      try {
      const next = copySnapshot(await this.load());
      change(next);
      validateSnapshot(next);
      await this.store.write(next);
      // Failed writes must never advance the in-memory state.
      this.snapshot = next;
      this.revision++;
      log.success();
      } catch (error) { log.failure(error as Error); throw error as Error; }
    });
    this.queue = operation.catch((): void => {});
    return operation;
  }
}
