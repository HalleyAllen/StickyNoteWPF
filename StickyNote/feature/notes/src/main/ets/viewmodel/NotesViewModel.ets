import { Note } from 'core.model';
import { NoteRepository } from 'core.data';
import { Logger } from 'common.util';

@ObservedV2
export class NotesViewModel {
  @Trace notes: Note[] = [];
  @Trace query: string = '';
  @Trace archived: boolean = false;
  @Trace loading: boolean = true;
  @Trace error: string = '';
  private generation: number = 0;

  @Computed
  get visibleNotes(): Note[] {
    const keyword = this.query.trim().toLocaleLowerCase();
    return this.notes.filter((note: Note) => !keyword || note.title.toLocaleLowerCase().includes(keyword)
      || note.text.toLocaleLowerCase().includes(keyword))
      .sort((a: Note, b: Note) => Date.parse(b.createdAt) - Date.parse(a.createdAt));
  }

  async load(repository: NoteRepository): Promise<void> {
    const generation = ++this.generation;
    this.loading = true;
    this.error = '';
    try {
      const notes = await repository.list(this.archived);
      if (generation === this.generation) this.notes = notes;
    } catch (error) {
      Logger.error('Notes', error as Error);
      if (generation === this.generation) this.error = '便签读取失败，请重试。原有数据不会被覆盖。';
    } finally {
      if (generation === this.generation) this.loading = false;
    }
  }
}
