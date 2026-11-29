export enum AppRoute {
  NoteEditor = 'NoteEditor',
  TaskEditor = 'TaskEditor',
  ServerSync = 'ServerSync'
}

export class NoteEditorParams {
  noteId: string;
  constructor(noteId: string = '') { this.noteId = noteId; }
}
