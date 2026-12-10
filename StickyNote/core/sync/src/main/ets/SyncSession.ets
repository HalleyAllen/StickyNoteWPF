import { NoteRepository } from 'core.data';
import { Logger } from 'common.util';
import { chooseDirection, contentHash, forSync } from './SnapshotTools';
import { ServerClient, normalizeUrl } from './ServerClient';

@ObservedV2
export class SyncSession {
  @Trace address: string = '';
  @Trace key: string = '';
  @Trace username: string = '';
  @Trace password: string = '';
  @Trace busy: boolean = false;
  @Trace loggedIn: boolean = false;
  @Trace status: string = '填写 HTTPS 服务器地址、连接密钥和账号。登录不会自动同步。';
  private token: string = '';
  private expiresAt: number = 0;
  private activeUrl: string = '';
  private activeKey: string = '';
  private userId: string = '';
  private activeUsername: string = '';
  private baselineRevision?: number;
  private baselineHash: string = '';

  async login(register: boolean): Promise<void> {
    if (this.busy) return;
    this.busy = true;
    const log = Logger.begin(register ? 'AccountRegister' : 'AccountLogin');
    try {
      const address = normalizeUrl(this.address);
      const result = await new ServerClient(address, this.key).login(this.username.trim(), this.password, register);
      if (this.activeUrl !== address || this.userId !== result.userId) { this.baselineRevision = undefined; this.baselineHash = ''; }
      this.token = result.token; this.userId = result.userId; this.expiresAt = Date.parse(result.expiresAt);
      this.activeUrl = address; this.activeKey = this.key; this.activeUsername = result.username;
      this.address = address; this.username = result.username; this.loggedIn = true;
      this.status = `已登录 ${result.username}。点击立即同步选择或同步数据。`;
      log.success();
    } catch (error) { log.failure(error as Error); this.status = (error as Error).message || '连接失败，请检查服务器地址和网络。'; }
    finally { this.password = ''; this.busy = false; }
  }

  async sync(repository: NoteRepository, choose: (message: string) => Promise<string>): Promise<boolean> {
    if (this.busy) return false;
    this.busy = true;
    const log = Logger.begin('Synchronize');
    this.status = '正在读取服务器数据…';
    try {
      const client = this.client();
      const local = await repository.capture();
      const data = forSync(local.data);
      const localHash = await contentHash(data);
      const remote = await client.read();
      const remoteHash = await contentHash(remote.data);
      let direction = chooseDirection(this.baselineRevision, this.baselineHash, localHash, remoteHash, remote.revision,
        data.notes.length + data.taskLists.length === 0);
      if (direction === 'conflict') {
        direction = await choose(`本机：${data.notes.length} 张便签、${data.taskLists.length} 个清单。\n服务器：${remote.data.notes.length} 张便签、${remote.data.taskLists.length} 个清单。\n\n选择保留哪端的完整数据，不逐条合并。另一端独有的记录也会被替换；下载前备份本机。`);
        if (direction !== 'upload' && direction !== 'download') { Logger.info('Synchronize', 'cancelled'); log.success(); this.status = '已取消同步，两端数据未替换。'; return false; }
      }
      if ((await repository.capture()).revision !== local.revision) throw new Error('同步期间本机数据已修改，请重新同步。');
      let revision = remote.revision;
      let hash = localHash;
      if (direction === 'upload') {
        Logger.info('Synchronize', 'upload');
        revision = await client.write(data, remote.revision);
        this.status = '已上传本机数据。';
      } else if (direction === 'download') {
        Logger.info('Synchronize', 'download');
        await repository.replaceFromSync(forSync(remote.data), local.revision);
        hash = remoteHash;
        this.status = '已接收服务器数据，替换前的本机内容已备份。';
      } else this.status = '两端数据已一致。';
      this.baselineRevision = revision; this.baselineHash = hash;
      if (direction === 'upload' && (await repository.capture()).revision !== local.revision) this.status += '本机又有新修改，请再次同步。';
      log.success(); return true;
    } catch (error) {
      log.failure(error as Error);
      this.status = '同步未确认完成：' + ((error as Error).message || '请检查网络后重试。');
      return false;
    } finally { this.busy = false; }
  }

  async logout(): Promise<void> {
    if (this.busy) return;
    this.busy = true;
    try { await new ServerClient(this.activeUrl, this.activeKey, this.token).logout(); this.status = '已退出登录，本地内容保留。'; }
    catch (error) { Logger.error('AccountLogout', error as Error); this.status = '已清除本机登录。服务器暂不可达，远端会话等待到期。'; }
    finally { this.token = ''; this.loggedIn = false; this.busy = false; }
  }

  private client(): ServerClient {
    if (!this.loggedIn || Date.now() >= this.expiresAt) { this.loggedIn = false; throw new Error('登录已过期，请重新登录。'); }
    if (normalizeUrl(this.address) !== this.activeUrl || this.key !== this.activeKey || this.username.trim() !== this.activeUsername) throw new Error('连接信息已修改，请先重新登录。');
    return new ServerClient(this.activeUrl, this.activeKey, this.token);
  }
}
