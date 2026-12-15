import { socket } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { SyncData } from 'core.model';
import { Logger } from 'common.util';
import { SyncTransport, TransportSnapshot } from './SyncTransport';
import { PeerInvitation, parseInvitation, requireActive, encodeFrame, PeerFrameReader, parsePeerResponse, parsePeerSessionKey, decodeUtf8 } from './PeerProtocol';
import { forSync, contentHash } from './SnapshotTools';

export class PeerClient implements SyncTransport {
  private invitation: PeerInvitation;
  private active?: socket.TLSSocket;
  private cancel?: () => void;
  private closed: boolean = false;
  private sessionKey: string = '';
  constructor(code: string) { this.invitation = parseInvitation(code); requireActive(this.invitation); }

  read(): Promise<TransportSnapshot> {
    return this.request(JSON.stringify({ protocol: 1, key: this.sessionKey || this.invitation.key, operation: 'read' }));
  }

  pair(): Promise<TransportSnapshot> {
    return this.request(JSON.stringify({ protocol: 1, key: this.invitation.key, operation: 'pair' }), true);
  }

  async write(data: SyncData, expectedVersion: string): Promise<string> {
    if (!expectedVersion.length || expectedVersion.length > 128) throw new Error('设备版本无效，请重新连接。');
    const copy = forSync(data);
    const snapshot = await this.request(JSON.stringify({ protocol: 1, key: this.sessionKey || this.invitation.key, operation: 'write', expectedVersion: expectedVersion, data: copy }));
    if (await contentHash(copy) !== await contentHash(snapshot.data)) throw new Error('电脑确认的内容与发送内容不同，请重新连接核对。');
    return snapshot.version;
  }

  close(): void { this.closed = true; this.cancel?.(); this.sessionKey = ''; }

  private async fingerprint(bytes: Uint8Array): Promise<string> {
    // getRemoteCertificate may return PEM or DER; Windows hashes the DER certificate bytes.
    if (bytes[0] === 45) {
      const pem = decodeUtf8(bytes);
      const match = /^-----BEGIN CERTIFICATE-----\s+([A-Za-z0-9+/=\s]+)-----END CERTIFICATE-----\s*$/.exec(pem);
      if (!match) throw new Error('电脑证书格式无效。');
      bytes = new util.Base64Helper().decodeSync(match[1].replace(/\s/g, ''));
    }
    if (!bytes.length || bytes.length > 65536) throw new Error('电脑证书格式无效。');
    if (!canIUse('SystemCapability.Security.CryptoFramework.MessageDigest')) throw new Error('当前设备不支持证书指纹验证。');
    try {
      const digest = cryptoFramework.createMd('SHA256'); await digest.update({ data: bytes });
      return Array.from((await digest.digest()).data).map((value: number) => value.toString(16).padStart(2, '0')).join('');
    } catch (error) { Logger.error('PeerCertificateDigest', error as Error); throw new Error('无法验证电脑证书，请重试。'); }
  }

  private request(text: string, pairing: boolean = false): Promise<TransportSnapshot> {
    if (this.closed || this.active) return Promise.reject(new Error('连接不可用，请重新连接。'));
    if (pairing || !this.sessionKey) requireActive(this.invitation);
    const frame = encodeFrame(text), tls = socket.constructTLSSocketInstance(); this.active = tls;
    const log = Logger.begin('PeerRequest');
    return new Promise<TransportSnapshot>((resolve, reject) => {
      let settled = false, verified = false;
      const reader = new PeerFrameReader();
      let timer: number = 0;
      const cleanup = (): void => {
        try {
          tls.off('message'); tls.off('close'); tls.off('error');
          tls.close().catch(() => {});
        } catch (ignored) { /* Cleanup must never suppress the operation result. */ }
      };
      const finish = (error?: Error, snapshot?: TransportSnapshot): void => {
        if (settled) return;
        settled = true; clearTimeout(timer); this.active = undefined; this.cancel = undefined;
        cleanup();
        if (error) { log.failure(error); reject(error); }
        else { log.success(); resolve(snapshot!); }
      };
      this.cancel = () => finish(new Error('已断开设备连接。'));
      timer = setTimeout(() => finish(new Error('设备响应超时，结果未确认；请重新连接并核对数据。')), 60000);
      const listen = (): void => {
      tls.on('message', (message: socket.SocketMessageInfo) => {
        try {
          Logger.info('PeerTLS', 'received');
          if (!verified) throw new Error('设备在验证身份前发送了数据。');
          const result = reader.push(new Uint8Array(message.message));
          if (result !== undefined) {
            const snapshot = parsePeerResponse(result);
            if (pairing) this.sessionKey = parsePeerSessionKey(result);
            finish(undefined, snapshot);
          }
        } catch (error) { finish(error as Error); }
      });
      tls.on('close', () => finish(new Error('设备连接已关闭，结果未确认；请重新连接并核对数据。')));
      tls.on('error', () => finish(new Error('无法连接电脑，请检查同一网络、接收状态和防火墙。')));
      };
      const connect = async (): Promise<void> => {
        await tls.bind({ address: '0.0.0.0', port: 0, family: 1 });
        if (settled) { cleanup(); return; }
        listen();
        // This protocol trusts only the invitation's fingerprint, not the public CA store.
        // No key or snapshot is sent until the explicit pin comparison succeeds.
        await tls.connect({ address: { address: this.invitation.address, port: this.invitation.port, family: 1 },
          secureOptions: { protocols: [socket.Protocol.TLSv12, socket.Protocol.TLSv13] }, skipRemoteValidation: true, timeout: 10000 });
        if (settled) { cleanup(); return; }
        const certificate = await tls.getRemoteCertificate();
        const actual = await this.fingerprint(certificate.data);
        if (settled) { cleanup(); return; }
        if (actual !== this.invitation.fingerprint.toLowerCase()) throw new Error('电脑证书与配对码不符，已阻止发送数据。');
        if (pairing || !this.sessionKey) requireActive(this.invitation);
        verified = true;
        Logger.info('PeerTLS', 'identity_verified');
        await tls.send(frame.buffer as ArrayBuffer);
      };
      connect().catch((error: Error) => finish(error));
    });
  }
}
