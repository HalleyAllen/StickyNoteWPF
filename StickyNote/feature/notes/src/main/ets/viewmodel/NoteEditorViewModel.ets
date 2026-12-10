import { Note, createNote } from 'core.model';
import { NoteRepository } from 'core.data';
import { Logger, errorMessage } from 'common.util';

@ObservedV2
export class NoteEditorViewModel {
  @Trace title: string = '';
  @Trace text: string = '';
  @Trace loading: boolean = true;
  @Trace saving: boolean = false;
  @Trace error: string = '';
  @Trace loadFailed: boolean = false;
  @Trace readOnly: boolean = false;
  @Trace archived: boolean = false;
  @Trace isNew: boolean = true;
  @Trace createdAt: string = '';
  private note: Note = new Note();

  get dirty(): boolean {
    return this.title !== this.note.title || this.text !== this.note.text;
  }

  async load(repository: NoteRepository, id: string): Promise<void> {
    this.loading = true;
    this.error = '';
    this.loadFailed = false;
    try {
      this.note = id ? await repository.find(id) : createNote();
      this.isNew = !id;
      this.title = this.note.title;
      this.text = this.note.text;
      this.createdAt = this.note.createdAt;
      this.archived = this.note.isArchived;
      this.readOnly = this.note.isLocked || this.archived;
    } catch (error) {
      Logger.error('NoteEditor', error as Error);
      this.loadFailed = true;
      this.error = '便签读取失败，请重试或返回列表。';
    } finally {
      this.loading = false;
    }
  }

  async save(repository: NoteRepository): Promise<boolean> {
    if (this.saving || this.loading || this.loadFailed || this.readOnly) return false;
    this.saving = true;
    this.error = '';
    try {
      const draft = JSON.parse(JSON.stringify(this.note)) as Note;
      draft.title = this.title;
      draft.text = this.text;
      await repository.save(draft);
      this.note = draft;
      return true;
    } catch (error) {
      Logger.error('NoteEditor', error as Error);
      this.error = '保存失败，草稿仍在当前页面。' + errorMessage(error as Error);
      return false;
    } finally {
      this.saving = false;
    }
  }

  async remove(repository: NoteRepository): Promise<boolean> {
    if (this.saving || this.isNew || this.readOnly) return false;
    return this.change(() => repository.delete(this.note.id));
  }

  async toggleArchive(repository: NoteRepository): Promise<boolean> {
    if (this.saving || this.isNew) return false;
    return this.change(() => repository.setArchived(this.note.id, !this.archived));
  }

  private async change(operation: () => Promise<void>): Promise<boolean> {
    this.saving = true;
    this.error = '';
    try {
      await operation();
      return true;
    } catch (error) {
      Logger.error('NoteEditor', error as Error);
      this.error = '操作失败，内容已保留。' + errorMessage(error as Error);
      return false;
    } finally {
      this.saving = false;
    }
  }
}
