import { Note, TaskList, TaskItem, SyncData, validateSnapshot } from 'core.model';
import { forSync } from './SnapshotTools';

class Identified { id: string = ''; title?: string; text?: string; }

class MergeState {
  conflicts: number = 0;
  record: string = '';
  details: string[] = [];
  preference: string;
  constructor(preference: string) { this.preference = preference; }
  equal<T>(left: T, right: T): boolean { return JSON.stringify(left) === JSON.stringify(right); }
  conflict(field: string): void {
    this.conflicts++;
    const detail = this.record + '：' + field;
    if (this.details.length < 12 && !this.details.includes(detail)) this.details.push(detail);
  }
  choose<T>(base: T | undefined, left: T, right: T, field: string = '内容'): T {
    if (this.equal(left, right)) return left;
    if (this.equal(base, left)) return right;
    if (this.equal(base, right)) return left;
    this.conflict(field);
    return this.preference === 'remote' ? right : left;
  }
}

export class PeerMergeResult {
  data: SyncData;
  conflicts: number;
  details: string[];
  constructor(data: SyncData, conflicts: number, details: string[]) { this.data = data; this.conflicts = conflicts; this.details = details; }
}

function mergeItems<T extends Identified>(base: T[], left: T[], right: T[], state: MergeState,
  merge: (base: T | undefined, left: T, right: T) => T): T[] {
  const result: T[] = [];
  const ids = new Set<string>();
  for (const item of left.concat(right).concat(base)) ids.add(item.id);
  for (const id of ids) {
    const b = base.find((item: T) => item.id === id);
    const l = left.find((item: T) => item.id === id);
    const r = right.find((item: T) => item.id === id);
    if (l && r) { result.push(merge(b, l, r)); continue; }
    const survivor = l || r;
    if (!survivor) continue;
    if (!b) { result.push(survivor); continue; }
    if (state.equal(b, survivor)) continue; // Unchanged on one side, deleted on the other.
    state.record = '「' + (survivor.title || survivor.text || '未命名记录').slice(0, 32) + '」';
    state.conflict('一端删除，另一端编辑');
    const selected = state.preference === 'remote' ? r : l;
    if (selected) result.push(selected);
  }
  return result;
}

function mergeTask(base: TaskItem | undefined, left: TaskItem, right: TaskItem, state: MergeState): TaskItem {
  state.record = '任务「' + (left.text || right.text || '未命名任务').slice(0, 32) + '」';
  const result = new TaskItem(); result.id = left.id;
  result.text = state.choose(base?.text, left.text, right.text, '正文');
  result.isDone = state.choose(base?.isDone, left.isDone, right.isDone, '完成状态');
  result.order = state.choose(base?.order, left.order, right.order, '排序');
  result.subItems = mergeItems(base?.subItems || [], left.subItems, right.subItems, state,
    (b: TaskItem | undefined, l: TaskItem, r: TaskItem) => mergeTask(b, l, r, state));
  return result;
}

function mergeNote(base: Note | undefined, left: Note, right: Note, state: MergeState): Note {
  state.record = '便签「' + (left.title || right.title || '未命名便签').slice(0, 32) + '」';
  const result = JSON.parse(JSON.stringify(left)) as Note;
  result.title = state.choose(base?.title, left.title, right.title, '标题');
  result.text = state.choose(base?.text, left.text, right.text, '正文');
  result.color = state.choose(base?.color, left.color, right.color, '颜色');
  result.backgroundImageMode = state.choose(base?.backgroundImageMode, left.backgroundImageMode, right.backgroundImageMode, '背景样式');
  result.fontSize = state.choose(base?.fontSize, left.fontSize, right.fontSize, '字号');
  result.textColor = state.choose(base?.textColor, left.textColor, right.textColor, '文字颜色');
  result.opacity = state.choose(base?.opacity, left.opacity, right.opacity, '透明度');
  result.hoverToShow = state.choose(base?.hoverToShow, left.hoverToShow, right.hoverToShow, '悬停显示');
  result.isLocked = state.choose(base?.isLocked, left.isLocked, right.isLocked, '锁定状态');
  result.isArchived = state.choose(base?.isArchived, left.isArchived, right.isArchived, '归档状态');
  result.createdAt = state.choose(base?.createdAt, left.createdAt, right.createdAt, '创建时间');
  return result;
}

function mergeList(base: TaskList | undefined, left: TaskList, right: TaskList, state: MergeState): TaskList {
  state.record = '清单「' + (left.title || right.title || '未命名清单').slice(0, 32) + '」';
  const result = JSON.parse(JSON.stringify(left)) as TaskList;
  result.title = state.choose(base?.title, left.title, right.title, '标题');
  result.color = state.choose(base?.color, left.color, right.color, '颜色');
  result.textColor = state.choose(base?.textColor, left.textColor, right.textColor, '文字颜色');
  result.backgroundImageMode = state.choose(base?.backgroundImageMode, left.backgroundImageMode, right.backgroundImageMode, '背景样式');
  result.opacity = state.choose(base?.opacity, left.opacity, right.opacity, '透明度');
  result.fontSize = state.choose(base?.fontSize, left.fontSize, right.fontSize, '字号');
  result.fontFamily = state.choose(base?.fontFamily, left.fontFamily, right.fontFamily, '字体');
  result.hoverToShow = state.choose(base?.hoverToShow, left.hoverToShow, right.hoverToShow, '悬停显示');
  result.showCompleted = state.choose(base?.showCompleted, left.showCompleted, right.showCompleted, '完成项显示');
  result.width = state.choose(base?.width, left.width, right.width, '宽度');
  result.height = state.choose(base?.height, left.height, right.height, '高度');
  result.isLocked = state.choose(base?.isLocked, left.isLocked, right.isLocked, '锁定状态');
  result.isArchived = state.choose(base?.isArchived, left.isArchived, right.isArchived, '归档状态');
  result.weeklyTemplateDays = state.choose(base?.weeklyTemplateDays, left.weeklyTemplateDays, right.weeklyTemplateDays, '一周分组');
  result.items = mergeItems(base?.items || [], left.items, right.items, state,
    (b: TaskItem | undefined, l: TaskItem, r: TaskItem) => mergeTask(b, l, r, state));
  return result;
}

// Merge against the last snapshot acknowledged by both ends; no wall-clock last-writer wins.
export function mergePeerData(baseline: SyncData | undefined, local: SyncData, remote: SyncData,
  preference: string = ''): PeerMergeResult {
  const base = forSync(baseline || new SyncData()), left = forSync(local), right = forSync(remote);
  for (const data of [base, left, right]) {
    for (const note of data.notes) note.createdAt = new Date(note.createdAt).toISOString();
  }
  const state = new MergeState(preference), data = new SyncData();
  data.notes = mergeItems(base.notes, left.notes, right.notes, state,
    (b: Note | undefined, l: Note, r: Note) => mergeNote(b, l, r, state));
  data.taskLists = mergeItems(base.taskLists, left.taskLists, right.taskLists, state,
    (b: TaskList | undefined, l: TaskList, r: TaskList) => mergeList(b, l, r, state));
  validateSnapshot(data);
  return new PeerMergeResult(data, state.conflicts, state.details);
}
