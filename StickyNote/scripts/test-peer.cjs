module.exports = ({ load, MemoryStore, root, setSocketFactory }) => {
  const test = require('node:test'), assert = require('node:assert/strict'), crypto = require('node:crypto');
  const { NativeSocketAdapter, createFixture } = require('./peer-test-support.cjs');
  const { parseInvitation, requireActive, encodeFrame, PeerFrameReader, parsePeerResponse } = load('core/sync/src/main/ets/PeerProtocol.ets');
  const { PeerClient } = load('core/sync/src/main/ets/PeerClient.ets');
  const { PeerSession } = load('core/sync/src/main/ets/PeerSession.ets');
  const { NoteRepository } = load('core/data/src/main/ets/NoteRepository.ets');
  const { SyncData, createNote } = load('core/model/Index.ets');
  const encode = value => 'sn1:' + Buffer.from(JSON.stringify(value)).toString('base64');
  const invitation = { protocol: 1, address: '192.168.1.20', port: 47831, key: 'a'.repeat(64), fingerprint: 'b'.repeat(64), expiresAt: new Date(Date.now() + 600000).toISOString() };

  test('peer invitations reject public hosts, malformed data, credentials and expired codes', () => {
    assert.equal(parseInvitation(encode(invitation)).port, 47831);
    for (const address of ['8.8.8.8', 'localhost', '192.168.001.1', '172.32.0.1', '169.255.0.1', '10.0.0.256', '::1']) assert.throws(() => parseInvitation(encode({ ...invitation, address })));
    assert.throws(() => parseInvitation(encode({ ...invitation, protocol: 2 })));
    assert.throws(() => parseInvitation(encode({ ...invitation, port: 0 })));
    assert.throws(() => parseInvitation(encode({ ...invitation, fingerprint: 'bad' })));
    assert.throws(() => requireActive(parseInvitation(encode({ ...invitation, expiresAt: new Date(0).toISOString() }))));
    assert.throws(() => parseInvitation('sn1:' + 'A'.repeat(5000)));
  });
  test('peer frames handle fragmented UTF-8 and reject oversize, trailing bytes and excessive JSON depth', () => {
    const payload = JSON.stringify({ status: 'ok', message: '中文🙂', snapshot: { version: 'opaque', data: new SyncData() } });
    const reader = new PeerFrameReader(); const frame = encodeFrame(payload); let result;
    for (const byte of frame) { const next = reader.push(new Uint8Array([byte])); if (next !== undefined) result = next; }
    assert.equal(result, payload); assert.equal(parsePeerResponse(result).version, 'opaque');
    assert.throws(() => new PeerFrameReader().push(new Uint8Array([0, 32, 0, 1])));
    assert.throws(() => new PeerFrameReader().push(new Uint8Array([0, 0, 0, 0])));
    assert.throws(() => new PeerFrameReader().push(new Uint8Array([...encodeFrame('中'), 0])));
    assert.throws(() => parsePeerResponse('['.repeat(97) + '0' + ']'.repeat(97)));
    assert.throws(() => parsePeerResponse(JSON.stringify({ status: 'rejected', message: 'private remote content' })), error => !error.message.includes('private'));
  });
  test('peer TLS roundtrip pins certificates and preserves opaque versions, nested and archived content', async () => {
    const fixture = await createFixture(root, new SyncData()); setSocketFactory(() => new NativeSocketAdapter());
    const client = new PeerClient(fixture.code);
    try {
      const first = await client.read(); assert.equal(first.version, 'opaque-computer-v1');
      const data = new SyncData(); const note = createNote(); note.text = '中文内容'; note.isArchived = true; data.notes.push(note);
      assert.equal(await client.write(data, first.version), 'opaque-computer-v2');
      assert.equal((await client.read()).data.notes[0].isArchived, true);
      assert.equal(fixture.state.requests[1].expectedVersion, 'opaque-computer-v1');
      fixture.state.reject = true; await assert.rejects(client.write(data, 'opaque-computer-v2'), /拒绝/);
      fixture.state.reject = false; fixture.state.corruptAck = true;
      await assert.rejects(client.write(data, 'opaque-computer-v2'), /内容不同/);
    } finally { client.close(); await fixture.close(); }
  });
  test('peer TLS certificate mismatch sends no secret or data, and pending reads can be cancelled', async () => {
    const fixture = await createFixture(root, new SyncData()); let adapter;
    setSocketFactory(() => (adapter = new NativeSocketAdapter()));
    const wrong = new PeerClient(encode({ ...fixture.invitation, fingerprint: '0'.repeat(64) }));
    try {
      await assert.rejects(wrong.read(), /证书/); assert.equal(adapter.bytesSent, 0); assert.equal(fixture.state.requests.length, 0);
      const client = new PeerClient(fixture.code); fixture.state.hang = true;
      const pending = client.read(); const timer = setTimeout(() => client.close(), 100);
      await assert.rejects(pending, /断开/); clearTimeout(timer);
    } finally { wrong.close(); await fixture.close(); }
  });
  test('peer session confirms direction, protects local revisions and backs up before replacing', async () => {
    const store = new MemoryStore(), repo = new NoteRepository(store), data = new SyncData();
    const remoteNote = createNote(); remoteNote.text = '电脑'; data.notes.push(remoteNote);
    let remoteVersion = 'v1', writes = 0;
    const transport = { async read() { return { version: remoteVersion, data }; }, async write(snapshot, expected) { assert.equal(expected, 'v1'); writes++; return 'v2'; }, close() {} };
    const session = new PeerSession(code => { assert.equal(code, 'pair-code'); return transport; });
    session.pairingCode = 'pair-code'; await session.connect(repo); assert.equal(session.connected, true); assert.equal(session.pairingCode, '');
    assert.equal(await session.transfer(repo, 'download', async () => false), false); assert.equal(store.writes, 0);
    assert.equal(await session.transfer(repo, 'download', async () => true), true); assert.equal(store.backups.length, 1); assert.equal((await repo.list())[0].text, '电脑');
    session.pairingCode = 'pair-code'; await session.connect(repo); const local = createNote(); await repo.save(local);
    assert.equal(await session.transfer(repo, 'upload', async () => true), false); assert.equal(writes, 0);
    session.pairingCode = 'pair-code'; await session.connect(repo); remoteVersion = 'changed';
    assert.equal(await session.transfer(repo, 'upload', async () => true), false); assert.equal(writes, 0);
  });
  test('peer download backup failure never replaces memory or persisted notes', async () => {
    const store = new MemoryStore(), repo = new NoteRepository(store); const local = createNote(); local.text = '本机保留'; await repo.save(local);
    const session = new PeerSession(() => ({ async read() { return { version: 'v1', data: new SyncData() }; }, async write() { return 'v2'; }, close() {} }));
    session.pairingCode = 'test'; await session.connect(repo); store.failBackup = true;
    assert.equal(await session.transfer(repo, 'download', async () => true), false); assert.equal((await repo.list())[0].text, '本机保留');
  });
};
