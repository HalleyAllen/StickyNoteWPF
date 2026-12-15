import { util } from '@kit.ArkTS';
import { SyncData, decodeSnapshot } from 'core.model';
import { TransportSnapshot } from './SyncTransport';

export const PEER_MAX_BYTES: number = 2 * 1024 * 1024;

export class PeerInvitation {
  protocol: number = 1;
  address: string = '';
  port: number = 0;
  key: string = '';
  fingerprint: string = '';
  expiresAt: string = '';
}

export function decodeUtf8(bytes: Uint8Array): string {
  return util.TextDecoder.create('utf-8', { fatal: true }).decodeToString(bytes);
}

export function parseInvitation(code: string): PeerInvitation {
  try {
    const text = code.trim();
    if (text.length > 4096 || !/^sn1:[A-Za-z0-9+/]+={0,2}$/.test(text)) throw new Error();
    const bytes = new util.Base64Helper().decodeSync(text.slice(4));
    if (new util.Base64Helper().encodeToStringSync(bytes) !== text.slice(4)) throw new Error();
    const invitation = JSON.parse(decodeUtf8(bytes)) as PeerInvitation;
    if (!invitation || invitation.protocol !== 1 || typeof invitation.address !== 'string'
      || !Number.isInteger(invitation.port) || invitation.port < 1 || invitation.port > 65535
      || typeof invitation.key !== 'string' || !/^[a-fA-F0-9]{64}$/.test(invitation.key)
      || typeof invitation.fingerprint !== 'string' || !/^[a-fA-F0-9]{64}$/.test(invitation.fingerprint)
      || typeof invitation.expiresAt !== 'string' || !Number.isFinite(Date.parse(invitation.expiresAt))) throw new Error();
    const parts = invitation.address.split('.');
    if (parts.length !== 4 || parts.some((part: string) => !/^\d{1,3}$/.test(part) || Number(part) > 255 || String(Number(part)) !== part)) throw new Error();
    const a = Number(parts[0]), b = Number(parts[1]);
    if (!(a === 10 || a === 127 || a === 172 && b >= 16 && b <= 31 || a === 192 && b === 168 || a === 169 && b === 254)) throw new Error();
    return invitation;
  } catch (error) { throw new Error('配对码无效，请复制完整的 sn1: 配对码。'); }
}

export function requireActive(invitation: PeerInvitation): void {
  if (Date.parse(invitation.expiresAt) <= Date.now()) throw new Error('配对码已过期，请在电脑上重新开启接收。');
}

export function encodeFrame(text: string): Uint8Array {
  const bytes = new util.TextEncoder().encodeInto(text);
  if (!bytes.length || bytes.length > PEER_MAX_BYTES) throw new Error('设备同步数据超过 2 MiB。');
  const frame = new Uint8Array(bytes.length + 4);
  new DataView(frame.buffer).setUint32(0, bytes.length, false);
  frame.set(bytes, 4); return frame;
}

// Incremental bounded parser: TCP/TLS messages do not correspond to protocol frame boundaries.
export class PeerFrameReader {
  private prefix: Uint8Array = new Uint8Array(4);
  private prefixUsed: number = 0;
  private body?: Uint8Array;
  private used: number = 0;
  private complete: boolean = false;
  push(chunk: Uint8Array): string | undefined {
    if (this.complete) throw new Error('设备返回了多余数据。');
    let offset = 0;
    while (this.prefixUsed < 4 && offset < chunk.length) this.prefix[this.prefixUsed++] = chunk[offset++];
    if (this.prefixUsed < 4) return undefined;
    if (!this.body) {
      const size = new DataView(this.prefix.buffer).getUint32(0, false);
      if (!size || size > PEER_MAX_BYTES) throw new Error('设备同步数据大小无效。');
      this.body = new Uint8Array(size);
    }
    if (chunk.length - offset > this.body.length - this.used) throw new Error('设备返回了多余数据。');
    this.body.set(chunk.subarray(offset), this.used); this.used += chunk.length - offset;
    if (this.used !== this.body.length) return undefined;
    this.complete = true;
    return decodeUtf8(this.body);
  }
}

class PeerResponse { status: string = ''; snapshot?: TransportSnapshot; }

export function parsePeerResponse(text: string): TransportSnapshot {
  // Limit JSON nesting before parsing untrusted input; quoted braces do not count.
  let depth = 0, quoted = false, escaped = false;
  for (const character of text) {
    if (quoted) { if (escaped) escaped = false; else if (character === '\\') escaped = true; else if (character === '"') quoted = false; }
    else if (character === '"') quoted = true;
    else if (character === '{' || character === '[') { if (++depth > 96) throw new Error('设备返回的数据层级过深。'); }
    else if (character === '}' || character === ']') depth--;
  }
  const response = JSON.parse(text) as PeerResponse;
  if (!response || response.status !== 'ok') {
    if (response?.status === 'unauthorized') throw new Error('配对已失效，请重新复制电脑配对码。');
    if (response?.status === 'rejected') throw new Error('电脑拒绝接收或数据已变化，请重新连接后同步。');
    if (response?.status === 'unsupported') throw new Error('电脑端尚未支持自动同步，请更新 Windows 客户端并重新开启接收。');
    throw new Error('对方设备未确认同步完成，请重新连接后核对数据。');
  }
  const snapshot = response.snapshot;
  if (!snapshot || typeof snapshot.version !== 'string' || !snapshot.version.length || snapshot.version.length > 128) throw new Error('设备返回的版本无效。');
  const data = decodeSnapshot(JSON.stringify(snapshot.data));
  if (data.notes.some(note => !!note.backgroundImagePath) || data.taskLists.some(list => !!list.backgroundImagePath)) throw new Error('设备数据包含本机图片路径。');
  const result = new TransportSnapshot(); result.version = snapshot.version; result.data = data; return result;
}

class PeerPairResponse { sessionKey: string = ''; }

export function parsePeerSessionKey(text: string): string {
  const response = JSON.parse(text) as PeerPairResponse;
  if (typeof response.sessionKey !== 'string' || !/^[a-fA-F0-9]{64}$/.test(response.sessionKey)) {
    throw new Error('电脑未返回有效的自动同步会话，请更新电脑端后重试。');
  }
  return response.sessionKey;
}
