import { NoteRepository } from 'core.data';
import { Logger, errorMessage } from 'common.util';
import { SyncTransport, TransportSnapshot } from './SyncTransport';
import { PeerClient } from './PeerClient';
import { forSync, contentHash } from './SnapshotTools';
import { SyncData } from 'core.model';
import { mergePeerData } from './PeerMerge';

@ObservedV2
export class PeerSession {
  @Trace pairingCode: string = '';
  @Trace busy: boolean = false;
  @Trace connected: boolean = false;
  @Trace status: string = '在电脑开启接收后，粘贴完整配对码。';
  @Trace summary: string = '';
  @Trace automatic: boolean = false;
  @Trace conflicts: number = 0;
  @Trace conflictSummary: string = '';
  @Trace lastSynced: string = '';
  onDataChanged: () => void = () => {};
  private baseline?: SyncData;
  private repository?: NoteRepository;
  private timer?: number;
  private foreground: boolean = true;
  private editing: boolean = false;
  private retryMs: number = 3000;
  private conflictRevision: number = -1;
  private conflictVersion: string = '';
  private client?: SyncTransport;
  private remote?: TransportSnapshot;
  private localRevision: number = -1;
  private generation: number = 0;
  private factory: (code: string) => SyncTransport;
  constructor(factory: (code: string) => SyncTransport = (code: string) => new PeerClient(code)) { this.factory = factory; }

  async connect(repository: NoteRepository, automatic: boolean = false): Promise<void> {
    if (this.busy) return;
    const code = this.pairingCode;
    this.disconnect(); this.busy = true;
    const generation = this.generation, log = Logger.begin('PeerConnect');
    try {
      this.status = '正在验证电脑身份并读取数据…';
      this.client = this.factory(code);
      if (automatic && !this.client.pair) throw new Error('当前连接方式不支持自动同步。');
      const remote = automatic ? await this.client.pair!() : await this.client.read();
      const local = await repository.capture();
      if (generation !== this.generation) return;
      this.remote = remote; this.localRevision = local.revision; this.connected = true;
      this.summary = `本机：${local.data.notes.length} 张便签、${local.data.taskLists.length} 份清单。\n电脑：${remote.data.notes.length} 张便签、${remote.data.taskLists.length} 份清单。`;
      this.status = '已连接，请选择同步方向。'; this.pairingCode = ''; log.success();
      this.automatic = automatic; this.repository = repository;
      if (automatic) this.status = '已配对，正在合并两端内容…';
    } catch (error) {
      log.failure(error as Error);
      if (generation === this.generation) { this.disconnect(); this.status = '连接失败：' + errorMessage(error as Error); }
    } finally { if (generation === this.generation) this.busy = false; }
    if (this.automatic && this.connected) this.schedule(0);
  }

  private clearTimer(): void { if (this.timer !== undefined) clearTimeout(this.timer); this.timer = undefined; }

  private schedule(delay: number): void {
    this.clearTimer();
    if (!this.automatic || !this.connected || !this.foreground || this.editing || this.conflicts) return;
    this.timer = setTimeout(() => { this.timer = undefined; this.syncNow().catch((error: Error) => Logger.error('PeerAutoLoop', error)); }, delay);
  }

  setForeground(value: boolean): void {
    this.foreground = value;
    if (!this.automatic) return;
    if (!value) { this.clearTimer(); this.status = '应用在后台，自动同步暂停；回到前台后继续。'; }
    else if (!this.conflicts) { this.status = '正在恢复自动同步…'; this.schedule(0); }
  }

  pauseForEditing(value: boolean): void {
    this.editing = value;
    if (!this.automatic) return;
    if (value) { this.clearTimer(); this.status = '正在编辑，保存并返回后继续自动同步。'; }
    else this.schedule(0);
  }

  async resolveConflicts(preference: string): Promise<void> {
    if (!this.conflicts || !['local', 'remote'].includes(preference)) return;
    await this.syncNow(preference);
  }

  async syncNow(preference: string = ''): Promise<void> {
    if (!this.automatic || !this.connected || this.busy || !this.repository || !this.client
      || !this.foreground || this.editing || this.conflicts > 0 && !preference) return;
    this.clearTimer(); this.busy = true;
    const repository = this.repository, client = this.client, generation = this.generation;
    const log = Logger.begin('PeerAutoSync');
    let delay = 3000;
    const active = (): boolean => generation === this.generation && this.automatic && this.foreground && !this.editing;
    try {
      const local = await repository.capture(), remote = await client.read();
      if (!active()) return;
      if (preference && (local.revision !== this.conflictRevision || remote.version !== this.conflictVersion)) {
        preference = ''; // A choice only authorizes the conflict snapshot the user actually saw.
      }
      const merged = mergePeerData(this.baseline, local.data, remote.data, preference);
      this.summary = `本机：${local.data.notes.length} 张便签、${local.data.taskLists.length} 份清单。\n电脑：${remote.data.notes.length} 张便签、${remote.data.taskLists.length} 份清单。`;
      if (merged.conflicts && !preference) {
        this.conflicts = merged.conflicts; this.conflictSummary = merged.details.join('\n');
        this.conflictRevision = local.revision; this.conflictVersion = remote.version;
        this.status = `有 ${merged.conflicts} 处冲突，自动同步已暂停。选择后仅处理冲突处，其他修改继续合并。`;
        Logger.info('PeerAutoSync', 'conflict'); return;
      }
      const localHash = await contentHash(local.data), remoteHash = await contentHash(remote.data);
      const mergedHash = await contentHash(merged.data);
      if (!active()) return;
      if ((await repository.capture()).revision !== local.revision) { this.status = '本机刚有修改，正在等待下一轮同步。'; return; }
      if (mergedHash !== remoteHash) await client.write(merged.data, remote.version);
      if (!active()) return;
      if (mergedHash !== localHash) {
        await repository.replaceFromSync(merged.data, local.revision);
        this.onDataChanged();
      }
      if (generation !== this.generation) return;
      this.baseline = forSync(merged.data); this.remote = remote;
      this.localRevision = (await repository.capture()).revision;
      this.conflicts = 0; this.conflictSummary = ''; this.conflictVersion = ''; this.conflictRevision = -1;
      this.retryMs = 3000;
      if (mergedHash !== localHash || mergedHash !== remoteHash || !this.lastSynced) this.lastSynced = new Date().toISOString();
      this.status = '自动同步中，两端已保存的修改会自动合并。';
      log.success();
    } catch (error) {
      log.failure(error as Error);
      if (generation === this.generation) {
        delay = this.retryMs; this.retryMs = Math.min(30000, this.retryMs * 2);
        this.status = '本轮同步未完成，数据基线保留；将在 ' + Math.ceil(delay / 1000) + ' 秒后重试。' + errorMessage(error as Error);
      }
    } finally {
      if (generation === this.generation) { this.busy = false; this.schedule(delay); }
    }
  }

  async transfer(repository: NoteRepository, direction: string, confirm: () => Promise<boolean>): Promise<boolean> {
    if (this.busy || !this.connected || !this.client || !this.remote || !['upload', 'download'].includes(direction)) return false;
    this.busy = true;
    const generation = this.generation, client = this.client, remote = this.remote;
    const log = Logger.begin(direction === 'upload' ? 'PeerUpload' : 'PeerDownload');
    try {
      if (!await confirm()) {
        Logger.record('INFO', log.scope, 'cancelled', log.id, Date.now() - log.started);
        this.status = '已取消，没有替换数据。'; return false;
      }
      if (generation !== this.generation) return false;
      this.status = direction === 'upload' ? '正在发送，等待电脑确认接收…' : '正在读取并备份本机数据…';
      const local = await repository.capture();
      if (local.revision !== this.localRevision) throw new Error('本机数据已修改，请重新连接后选择方向。');
      const latest = await client.read();
      if (latest.version !== remote.version) throw new Error('电脑数据已变化，请重新连接后核对。');
      if (generation !== this.generation) return false;
      if (direction === 'download') {
        await repository.replaceFromSync(forSync(latest.data), local.revision);
        this.status = '已接收电脑数据，替换前的本机内容已备份。';
      } else {
        await client.write(forSync(local.data), latest.version);
        this.status = (await repository.capture()).revision === local.revision ? '电脑已确认接收本机数据。' : '电脑已接收，但本机又有新修改，请重新连接核对。';
      }
      this.client?.close(); this.client = undefined; this.remote = undefined; this.connected = false; this.summary = '';
      log.success(); return true;
    } catch (error) {
      log.failure(error as Error);
      if (generation === this.generation) {
        this.disconnect(); this.status = '同步未确认完成：' + errorMessage(error as Error) + ' 请重新连接核对，不能视为已回滚。';
      }
      return false;
    } finally { this.busy = false; }
  }

  disconnect(): void {
    this.busy = false;
    this.clearTimer(); this.automatic = false; this.baseline = undefined; this.repository = undefined;
    this.conflicts = 0; this.conflictSummary = ''; this.lastSynced = ''; this.retryMs = 3000; this.conflictRevision = -1; this.conflictVersion = '';
    this.generation++; this.client?.close(); this.client = undefined; this.remote = undefined;
    this.connected = false; this.pairingCode = ''; this.summary = ''; this.localRevision = -1;
    this.status = '已断开设备连接。';
  }
}
