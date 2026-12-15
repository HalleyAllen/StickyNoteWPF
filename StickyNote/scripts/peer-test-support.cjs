const tls = require('node:tls');
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const { execFileSync } = require('node:child_process');

class NativeSocketAdapter {
  handlers = new Map();
  bytesSent = 0;
  bound = false;
  on(name, callback) { if (!this.bound) throw new Error('Native TLS listeners must be registered after bind'); this.handlers.set(name, callback); }
  off(name) { this.handlers.delete(name); }
  async bind() { this.bound = true; }
  connect(options) {
    return new Promise((resolve, reject) => {
      this.connection = tls.connect({ host: options.address.address, port: options.address.port,
        rejectUnauthorized: !options.skipRemoteValidation, minVersion: 'TLSv1.2' }, resolve);
      this.connection.on('error', error => { reject(error); this.handlers.get('error')?.(error); });
      this.connection.on('close', () => this.handlers.get('close')?.());
      this.connection.on('data', bytes => this.handlers.get('message')?.({ message: Uint8Array.from(bytes).buffer }));
    });
  }
  async getRemoteCertificate() { return { data: new Uint8Array(this.connection.getPeerCertificate().raw) }; }
  send(data) { this.bytesSent += data.byteLength; return new Promise((resolve, reject) => this.connection.write(Buffer.from(data), error => error ? reject(error) : resolve())); }
  async close() { this.connection?.destroy(); }
}

async function createFixture(root, initialData) {
  const parent = path.resolve(root, '../Tests/TestResults'); fs.mkdirSync(parent, { recursive: true });
  const directory = fs.mkdtempSync(path.join(parent, 'peer-tls-'));
  const keyPath = path.join(directory, 'key.pem'), certPath = path.join(directory, 'cert.pem');
  const gitOpenSsl = 'C:/Program Files/Git/usr/bin/openssl.exe';
  const openssl = process.env.PEER_TEST_OPENSSL || (process.platform === 'win32' && fs.existsSync(gitOpenSsl) ? gitOpenSsl : 'openssl');
  execFileSync(openssl, ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', keyPath, '-out', certPath,
    '-subj', '/CN=StickyNote-Peer', '-days', '1'], { stdio: 'ignore', windowsHide: true });
  const cert = fs.readFileSync(certPath), key = fs.readFileSync(keyPath);
  const state = { data: initialData, version: 'opaque-computer-v1', requests: [], reject: false, hang: false };
  const secret = crypto.randomBytes(32).toString('hex');
  const sessionSecret = crypto.randomBytes(32).toString('hex');
  const server = tls.createServer({ cert, key, minVersion: 'TLSv1.2' }, stream => {
    let bytes = Buffer.alloc(0);
    stream.on('error', () => {}); stream.setTimeout(3000, () => stream.destroy());
    stream.on('data', chunk => {
      bytes = Buffer.concat([bytes, chunk]); if (bytes.length < 4) return;
      const length = bytes.readUInt32BE(0); if (length > 2 * 1024 * 1024) { stream.destroy(); return; }
      if (bytes.length < length + 4) return;
      const request = JSON.parse(bytes.subarray(4, length + 4)); state.requests.push(request);
      if (state.hang) return;
      let response;
      if (!(request.key === secret && !state.pairingExpired || request.key === sessionSecret && state.paired)) response = { status: 'unauthorized' };
      else if (request.operation === 'pair') {
        state.paired = !state.rejectPair;
        response = state.rejectPair ? { status: 'rejected' } : { status: 'ok', sessionKey: sessionSecret, snapshot: { version: state.version, data: state.data } };
      }
      else if (request.operation === 'write' && (state.reject || request.expectedVersion !== state.version)) response = { status: 'rejected' };
      else {
        if (request.operation === 'write') { state.data = request.data; state.writeCount = (state.writeCount || 0) + 1; state.version = 'opaque-computer-v' + (state.writeCount + 1); }
        response = { status: 'ok', snapshot: { version: state.version, data: state.corruptAck && request.operation === 'write' ? { notes: [], taskLists: [] } : state.data } };
      }
      const body = Buffer.from(JSON.stringify(response)); const prefix = Buffer.alloc(4); prefix.writeUInt32BE(body.length);
      stream.write(prefix.subarray(0, 1)); stream.write(prefix.subarray(1)); stream.end(body);
    });
  });
  server.on('tlsClientError', () => {});
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  const invitation = { protocol: 1, address: '127.0.0.1', port: server.address().port, key: secret,
    fingerprint: new crypto.X509Certificate(cert).fingerprint256.replace(/:/g, ''), expiresAt: new Date(Date.now() + 600000).toISOString() };
  return { state, invitation, code: 'sn1:' + Buffer.from(JSON.stringify(invitation)).toString('base64'),
    close: () => new Promise(resolve => server.close(resolve)) };
}
module.exports = { NativeSocketAdapter, createFixture };
