import { NoteRepository } from 'core.data';
import { Logger, errorMessage } from 'common.util';
import { SyncTransport, TransportSnapshot } from './SyncTransport';
import { PeerClient } from './PeerClient';
import { forSync } from './SnapshotTools';

@ObservedV2
export class PeerSession {
  @Trace pairingCode: string = '';
  @Trace busy: boolean = false;
  @Trace connected: boolean = false;
  @Trace status: string = '在电脑开启接收后，粘贴完整配对码。';
  @Trace summary: string = '';
  private client?: SyncTransport;
  private remote?: TransportSnapshot;
  private localRevision: number = -1;
  private generation: number = 0;
  private factory: (code: string) => SyncTransport;
  constructor(factory: (code: string) => SyncTransport = (code: string) => new PeerClient(code)) { this.factory = factory; }

  async connect(repository: NoteRepository): Promise<void> {
    if (this.busy) return;
    const code = this.pairingCode;
    this.disconnect(); this.busy = true;
    const generation = this.generation, log = Logger.begin('PeerConnect');
    try {
      this.status = '正在验证电脑身份并读取数据…';
      this.client = this.factory(code);
      const remote = await this.client.read();
      const local = await repository.capture();
      if (generation !== this.generation) return;
      this.remote = remote; this.localRevision = local.revision; this.connected = true;
      this.summary = `本机：${local.data.notes.length} 张便签、${local.data.taskLists.length} 份清单。\n电脑：${remote.data.notes.length} 张便签、${remote.data.taskLists.length} 份清单。`;
      this.status = '已连接，请选择同步方向。'; this.pairingCode = ''; log.success();
    } catch (error) {
      log.failure(error as Error);
      if (generation === this.generation) { this.disconnect(); this.status = '连接失败：' + errorMessage(error as Error); }
    } finally { this.busy = false; }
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
    this.generation++; this.client?.close(); this.client = undefined; this.remote = undefined;
    this.connected = false; this.pairingCode = ''; this.summary = ''; this.localRevision = -1;
    this.status = '已断开设备连接。';
  }
}
