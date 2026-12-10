import { http } from '@kit.NetworkKit';
import { url, util } from '@kit.ArkTS';
import { SyncData, decodeSnapshot } from 'core.model';
import { forSync } from './SnapshotTools';
import { Logger } from 'common.util';

export class LoginResult {
  userId: string = '';
  username: string = '';
  token: string = '';
  expiresAt: string = '';
}
export class RemoteSnapshot {
  revision: number = 0;
  data: SyncData = new SyncData();
}
class ApiError { message: string = ''; }
class UploadResult { revision: number = 0; }

export function normalizeUrl(value: string): string {
  try {
    const parsed = new url.URL(value.trim());
    const loopback = parsed.hostname === 'localhost' || parsed.hostname === '127.0.0.1' || parsed.hostname === '[::1]';
    if ((parsed.protocol !== 'https:' && !(parsed.protocol === 'http:' && loopback))
      || parsed.username || parsed.password || parsed.search || parsed.hash) throw new Error('Invalid URL');
    return parsed.href.replace(/\/+$/, '') + '/';
  } catch (error) { throw new Error('请输入 HTTPS 服务器地址；仅本机回环地址允许 HTTP。地址不能含账号、查询参数或片段。'); }
}

export class ServerClient {
  private baseUrl: string;
  private key: string;
  private token: string;
  constructor(address: string, key: string, token: string = '') {
    this.baseUrl = normalizeUrl(address); this.key = key; this.token = token;
    if (!key.trim() || /[\r\n]/.test(key + token)) throw new Error('请输入有效的服务器连接密钥。');
  }

  async login(username: string, password: string, register: boolean): Promise<LoginResult> {
    const result = JSON.parse(await this.request(register ? 'api/auth/register' : 'api/auth/login', http.RequestMethod.POST,
      JSON.stringify({ username: username, password: password }))) as LoginResult;
    if (!result.userId || !result.username || !result.token || !Number.isFinite(Date.parse(result.expiresAt))) throw new Error('登录响应无效。');
    return result;
  }

  async read(): Promise<RemoteSnapshot> {
    const result = JSON.parse(await this.request('api/sync', http.RequestMethod.GET)) as RemoteSnapshot;
    if (!Number.isSafeInteger(result.revision) || result.revision < 0) throw new Error('服务器版本无效。');
    result.data = decodeSnapshot(JSON.stringify(result.data));
    // Reject private device paths in remote protocol payloads.
    if (result.data.notes.some(note => !!note.backgroundImagePath) || result.data.taskLists.some(list => !!list.backgroundImagePath)) throw new Error('同步数据包含设备图片路径。');
    return result;
  }

  async write(data: SyncData, revision: number): Promise<number> {
    const result = JSON.parse(await this.request('api/sync', http.RequestMethod.PUT,
      JSON.stringify({ expectedRevision: revision, data: forSync(data) }))) as UploadResult;
    if (!Number.isSafeInteger(result.revision) || result.revision !== revision + 1) throw new Error('服务器上传结果未能确认，请重新同步。');
    return result.revision;
  }

  async logout(): Promise<void> { await this.request('api/auth/logout', http.RequestMethod.POST); }

  private async request(path: string, method: http.RequestMethod, body: string = ''): Promise<string> {
    if (new util.TextEncoder().encodeInto(body).length > 2 * 1024 * 1024) throw new Error('同步数据超过 2 MiB。');
    let request: http.HttpRequest | undefined;
    const log = Logger.begin(method === http.RequestMethod.GET ? 'HttpRead' : method === http.RequestMethod.PUT ? 'HttpWrite' : 'HttpAccount');
    try {
      request = http.createHttp();
      const headers: Record<string, string> = { 'Content-Type': 'application/json', 'X-Server-Key': this.key };
      if (this.token) headers['Authorization'] = 'Bearer ' + this.token;
      const response = await request.request(this.baseUrl + path, {
        method: method, header: headers, extraData: body || undefined, expectDataType: http.HttpDataType.STRING,
        connectTimeout: 25000, readTimeout: 25000, maxLimit: 2 * 1024 * 1024, maxRedirects: 0, usingCache: false
      });
      const text = response.result as string;
      if (response.responseCode < 200 || response.responseCode >= 300) {
        // Only the numeric status is recorded; remote error messages may contain user data.
        Logger.info('HttpStatus', String(response.responseCode));
        let message = '';
        try { message = (JSON.parse(text) as ApiError).message; } catch (error) {}
        throw new Error(message || (response.responseCode === 409 ? '远端数据已变化，请重新同步。'
          : response.responseCode === 401 ? '密钥错误或登录已失效，请重新登录。' : `服务器返回错误 ${response.responseCode}。`));
      }
      log.success(); return text;
    } catch (error) { log.failure(error as Error); throw error as Error; }
    finally { request?.destroy(); }
  }
}
