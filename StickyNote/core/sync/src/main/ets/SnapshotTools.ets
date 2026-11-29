import { SyncData, TaskItem, copySnapshot, validateSnapshot } from 'core.model';
import { util } from '@kit.ArkTS';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';

export function forSync(data: SyncData): SyncData {
  const copy = copySnapshot(data);
  for (const note of copy.notes) {
    note.left = 200; note.top = 200; note.width = 220; note.height = 220;
    note.isOpen = false; note.backgroundImagePath = '';
  }
  for (const list of copy.taskLists) {
    list.left = 200; list.top = 150; list.isOpen = false; list.forceShow = false; list.backgroundImagePath = null;
  }
  validateSnapshot(copy);
  return copy;
}

// A client-local digest, never a substitute for the receiving device's version.
// Fixed field order removes JSON key-order differences across .NET and ArkTS.
export async function contentHash(data: SyncData): Promise<string> {
  const copy = forSync(data);
  const tasks = (items: TaskItem[]): string => JSON.stringify(items.map((item: TaskItem) =>
    JSON.stringify([item.id, item.text, item.isDone, item.order, tasks(item.subItems)])));
  const notes = copy.notes.map(note => JSON.stringify([note.id, note.title, note.text, note.color,
    note.backgroundImageMode, note.fontSize, note.textColor, note.opacity, note.hoverToShow,
    note.isLocked, note.isArchived, new Date(note.createdAt).toISOString()]));
  const lists = copy.taskLists.map(list => JSON.stringify([list.id, list.title, list.color, list.textColor,
    list.backgroundImageMode, list.opacity, list.fontSize, list.fontFamily, list.hoverToShow,
    list.showCompleted, list.width, list.height, list.isLocked, list.isArchived, tasks(list.items),
    list.weeklyTemplateDays ? JSON.stringify(Object.keys(list.weeklyTemplateDays).sort().map((key: string) =>
      key + ':' + list.weeklyTemplateDays![key])) : '']));
  if (!canIUse('SystemCapability.Security.CryptoFramework.MessageDigest')) throw new Error('当前设备不支持同步所需的摘要算法。');
  try {
    const digest = cryptoFramework.createMd('SHA256');
    await digest.update({ data: new util.TextEncoder().encodeInto(JSON.stringify([notes, lists])) });
    return Array.from((await digest.digest()).data).map((byte: number) => byte.toString(16).padStart(2, '0')).join('');
  } catch (error) { throw new Error('无法计算同步摘要，请重试。'); }
}

export function chooseDirection(baselineRevision: number | undefined, baselineHash: string,
  localHash: string, remoteHash: string, remoteRevision: number, localEmpty: boolean): string {
  if (localHash === remoteHash) return 'none';
  if (baselineRevision === undefined || !baselineHash) return remoteRevision === 0 ? 'upload' : localEmpty ? 'download' : 'conflict';
  if (remoteRevision < baselineRevision) return 'conflict';
  if (localHash === baselineHash) return 'download';
  if (remoteHash === baselineHash) return 'upload';
  return 'conflict';
}
