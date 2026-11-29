import { util } from '@kit.ArkTS';

// camelCase fields mirror Shared/Models on Windows. UI state stays in ViewModels.
export class Note {
  id: string = '';
  title: string = '';
  text: string = '';
  left: number = 200;
  top: number = 200;
  width: number = 220;
  height: number = 220;
  color: string = '#FF4B5058';
  backgroundImagePath: string = '';
  backgroundImageMode: string = 'Stretch';
  fontSize: number = 14;
  textColor: string = '#FFFFFFFF';
  opacity: number = 0.85;
  hoverToShow: boolean = false;
  isLocked: boolean = false;
  isOpen: boolean = false;
  isArchived: boolean = false;
  createdAt: string = '';
}

export class TaskItem {
  id: string = '';
  text: string = '';
  isDone: boolean = false;
  order: number = 0;
  subItems: TaskItem[] = [];
}

export class TaskList {
  id: string = '';
  title: string = '任务清单';
  color: string = '#FF4B5058';
  textColor: string = '#FFFFFFFF';
  backgroundImagePath: string | null = null;
  backgroundImageMode: string = 'Fill';
  opacity: number = 0.85;
  fontSize: number = 14;
  fontFamily: string = 'Microsoft YaHei';
  forceShow: boolean = false;
  hoverToShow: boolean = false;
  showCompleted: boolean = true;
  left: number = 200;
  top: number = 150;
  width: number = 320;
  height: number = 360;
  isLocked: boolean = false;
  isOpen: boolean = false;
  isArchived: boolean = false;
  items: TaskItem[] = [];
  weeklyTemplateDays?: Record<string, string>;
}

export class SyncData {
  notes: Note[] = [];
  taskLists: TaskList[] = [];
}

export function createNote(): Note {
  const note = new Note();
  note.id = util.generateRandomUUID();
  note.createdAt = new Date().toISOString();
  return note;
}

export function copySnapshot(data: SyncData): SyncData {
  return JSON.parse(JSON.stringify(data)) as SyncData;
}

export function createTaskList(): TaskList {
  const list = new TaskList();
  list.id = util.generateRandomUUID();
  return list;
}

export function createTask(): TaskItem {
  const item = new TaskItem();
  item.id = util.generateRandomUUID();
  item.text = '新任务';
  return item;
}
