import { Note, SyncData, TaskItem, TaskList } from './Models';

function validId(id: string, ids: Set<string>): boolean {
  if (typeof id !== 'string' || !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(id)
    || /^0{8}-0{4}-0{4}-0{4}-0{12}$/.test(id) || ids.has(id.toLowerCase())) return false;
  ids.add(id.toLowerCase());
  return true;
}

function validStyle(color: string, textColor: string, opacity: number, fontSize: number): boolean {
  return typeof color === 'string' && /^#([0-9a-f]{6}|[0-9a-f]{8})$/i.test(color)
    && typeof textColor === 'string' && /^#([0-9a-f]{6}|[0-9a-f]{8})$/i.test(textColor)
    && Number.isFinite(opacity) && opacity >= 0 && opacity <= 1
    && Number.isFinite(fontSize) && fontSize >= 1 && fontSize <= 300;
}

function validText(text: string, maximum: number): boolean {
  return typeof text === 'string' && text.length <= maximum;
}

export function validateSnapshot(data: SyncData): void {
  if (!data || !Array.isArray(data.notes) || !Array.isArray(data.taskLists)) throw new Error('数据格式不正确。');
  if (data.notes.length + data.taskLists.length > 2000) throw new Error('便签和清单总数不能超过 2000。');
  const ids = new Set<string>();
  let taskCount = 0;
  const checkTasks = (items: TaskItem[], depth: number): void => {
    if (!Array.isArray(items) || depth > 16) throw new Error('任务层级无效。');
    for (const item of items) {
      if (!item || ++taskCount > 10000 || !validId(item.id, ids) || !validText(item.text, 100000)
        || typeof item.isDone !== 'boolean' || !Number.isSafeInteger(item.order)) throw new Error('任务数据无效。');
      checkTasks(item.subItems, depth + 1);
    }
  };
  for (const note of data.notes) {
    if (!note || !validId(note.id, ids) || !validText(note.title, 1000) || !validText(note.text, 500000)
      || !validStyle(note.color, note.textColor, note.opacity, note.fontSize)
      || typeof note.isLocked !== 'boolean' || typeof note.isArchived !== 'boolean'
      || !Number.isFinite(Date.parse(note.createdAt))) throw new Error('便签数据无效。');
  }
  for (const list of data.taskLists) {
    if (!list || !validId(list.id, ids) || !validText(list.title, 1000) || !validText(list.fontFamily, 200)
      || !validStyle(list.color, list.textColor, list.opacity, list.fontSize)
      || typeof list.showCompleted !== 'boolean' || typeof list.isArchived !== 'boolean') throw new Error('清单数据无效。');
    if (list.weeklyTemplateDays) {
      const keys = Object.keys(list.weeklyTemplateDays);
      const values = Object.values(list.weeklyTemplateDays);
      const weekdays = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];
      if (keys.length !== 7 || keys.some((key: string) => !weekdays.includes(key))
        || new Set<string>(values).size !== 7 || values.some((id: string) => !validId(id, new Set<string>()))) {
        throw new Error('一周模板分组信息无效。');
      }
    }
    checkTasks(list.items, 0);
  }
}

export function decodeSnapshot(json: string): SyncData {
  const data = JSON.parse(json) as SyncData;
  // The original protocol predates archive/template fields.
  if (data && Array.isArray(data.notes)) {
    data.notes.forEach((note: Note) => { if (note && note.isArchived === undefined) note.isArchived = false; });
  }
  if (data && Array.isArray(data.taskLists)) {
    data.taskLists.forEach((list: TaskList) => {
      if (list && list.isArchived === undefined) list.isArchived = false;
      if (list && list.showCompleted === undefined) list.showCompleted = true;
    });
  }
  validateSnapshot(data);
  return data;
}
