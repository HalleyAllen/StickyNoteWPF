export enum AppRoute {
  NoteEditor = 'NoteEditor',
  TaskEditor = 'TaskEditor',
  ServerSync = 'ServerSync',
  PeerSync = 'PeerSync'
}

export class NoteEditorParams {
  noteId: string;
  constructor(noteId: string = '') { this.noteId = noteId; }
}
