module.exports = ({ load, MemoryStore, root, setSocketFactory }) => {
  const test = require('node:test'), assert = require('node:assert/strict'), crypto = require('node:crypto');
  const { NativeSocketAdapter, createFixture } = require('./peer-test-support.cjs');
  const { parseInvitation, requireActive, encodeFrame, PeerFrameReader, parsePeerResponse } = load('core/sync/src/main/ets/PeerProtocol.ets');
  const { PeerClient } = load('core/sync/src/main/ets/PeerClient.ets');
  const { PeerSession } = load('core/sync/src/main/ets/PeerSession.ets');
  const { NoteRepository } = load('core/data/src/main/ets/NoteRepository.ets');
  const { SyncData, createNote, createTask, createTaskList } = load('core/model/Index.ets');
  const { mergePeerData } = load('core/sync/src/main/ets/PeerMerge.ets');
  const clone = value => JSON.parse(JSON.stringify(value));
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

  test('three-way merge combines independent fields, records and nested task changes without mutating inputs', () => {
    const base = new SyncData(), note = createNote(), list = createTaskList(), task = createTask();
    note.title = '原始'; note.text = '正文'; list.items.push(task); base.notes.push(note); base.taskLists.push(list);
    const local = clone(base), remote = clone(base);
    local.notes[0].title = '手机标题'; remote.notes[0].text = '电脑正文';
    local.taskLists[0].items[0].text = '手机任务'; remote.taskLists[0].items[0].isDone = true;
    const added = createNote(); remote.notes.push(added); const before = JSON.stringify([base, local, remote]);
    const result = mergePeerData(base, local, remote);
    assert.equal(result.conflicts, 0); assert.equal(result.data.notes.length, 2);
    assert.equal(result.data.notes[0].title, '手机标题'); assert.equal(result.data.notes[0].text, '电脑正文');
    assert.equal(result.data.taskLists[0].items[0].text, '手机任务'); assert.equal(result.data.taskLists[0].items[0].isDone, true);
    assert.equal(JSON.stringify([base, local, remote]), before);
  });

  test('three-way merge propagates deletion and pauses delete-versus-edit conflicts', () => {
    const base = new SyncData(), note = createNote(); base.notes.push(note);
    const deleted = new SyncData(), edited = clone(base); edited.notes[0].text = '不能丢失';
    assert.equal(mergePeerData(base, deleted, base).data.notes.length, 0);
    assert.equal(mergePeerData(base, base, deleted).data.notes.length, 0);
    assert.equal(mergePeerData(base, deleted, edited).conflicts, 1);
    assert.equal(mergePeerData(base, deleted, edited, 'remote').data.notes[0].text, '不能丢失');
    assert.equal(mergePeerData(base, deleted, edited, 'local').data.notes.length, 0);
  });

  test('conflict choices affect only overlapping fields and initial pairing preserves distinct records', () => {
    const base = new SyncData(), note = createNote(); base.notes.push(note);
    const local = clone(base), remote = clone(base); local.notes[0].title = '手机'; remote.notes[0].title = '电脑';
    remote.notes[0].text = '应自动合并';
    assert.equal(mergePeerData(base, local, remote).conflicts, 1);
    const chosen = mergePeerData(base, local, remote, 'local');
    assert.equal(chosen.data.notes[0].title, '手机'); assert.equal(chosen.data.notes[0].text, '应自动合并');
    const other = new SyncData(); other.notes.push(createNote());
    assert.equal(mergePeerData(undefined, local, other).data.notes.length, 2);
    assert.equal(mergePeerData(undefined, local, remote).conflicts, 2);
  });

  test('paired TLS sessions survive invitation expiry and use a distinct session credential', async () => {
    const fixture = await createFixture(root, new SyncData()); setSocketFactory(() => new NativeSocketAdapter());
    const client = new PeerClient(fixture.code);
    try {
      await client.pair(); fixture.state.pairingExpired = true;
      client.invitation.expiresAt = new Date(0).toISOString();
      await client.read(); await client.write(new SyncData(), fixture.state.version);
      assert.notEqual(fixture.state.requests[0].key, fixture.state.requests[1].key);
      assert.equal(fixture.state.requests[1].key, fixture.state.requests[2].key);
      const unpaired = new PeerClient(fixture.code);
      try { await assert.rejects(unpaired.read(), /配对/); } finally { unpaired.close(); }
    } finally { client.close(); await fixture.close(); }
  });

  function autoFixture() {
    const store = new MemoryStore(), repo = new NoteRepository(store);
    let remote = new SyncData(), version = 1, writes = 0, failure = false;
    const transport = { async pair() { return this.read(); }, async read() {
      if (failure) throw new Error('temporary network outage'); return { version: String(version), data: clone(remote) };
    }, async write(data, expected) { assert.equal(expected, String(version)); remote = clone(data); version++; writes++; return String(version); }, close() {} };
    const session = new PeerSession(() => transport);
    return { store, repo, session, get remote() { return remote; }, get writes() { return writes; },
      changeRemote(change) { change(remote); version++; }, fail(value) { failure = value; } };
  }

  test('automatic sessions repeatedly synchronize uploads, downloads, merged edits and deletions', async () => {
    const f = autoFixture();
    try {
      const note = createNote(); note.text = '手机初始'; await f.repo.save(note);
      f.session.pairingCode = 'test'; await f.session.connect(f.repo, true); await f.session.syncNow();
      assert.equal(f.session.connected, true); assert.equal(f.remote.notes[0].text, '手机初始');
      f.changeRemote(data => { data.notes[0].title = '电脑修改'; });
      const edited = await f.repo.find(note.id); edited.text = '手机修改'; await f.repo.save(edited);
      await f.session.syncNow(); assert.equal(f.remote.notes[0].text, '手机修改');
      assert.equal((await f.repo.find(note.id)).title, '电脑修改');
      await f.repo.delete(note.id); await f.session.syncNow(); assert.equal(f.remote.notes.length, 0);
      f.changeRemote(data => data.notes.push(createNote())); await f.session.syncNow();
      assert.equal((await f.repo.list()).length, 1); assert.equal(f.session.automatic, true);
    } finally { f.session.disconnect(); }
  });

  test('automatic conflict pauses without writes, stale choices are rejected and fresh choices keep other edits', async () => {
    const f = autoFixture();
    try {
      const note = createNote(); await f.repo.save(note); f.session.pairingCode = 'test';
      await f.session.connect(f.repo, true); await f.session.syncNow();
      const edited = await f.repo.find(note.id); edited.text = '手机'; await f.repo.save(edited);
      f.changeRemote(data => { data.notes[0].text = '电脑'; }); const writes = f.writes;
      await f.session.syncNow(); assert.equal(f.session.conflicts, 1); assert.equal(f.writes, writes);
      f.changeRemote(data => { data.notes[0].title = '确认期间变化'; });
      await f.session.resolveConflicts('local'); assert.equal(f.writes, writes); assert.equal(f.session.conflicts, 1);
      await f.session.resolveConflicts('local'); assert.equal(f.session.conflicts, 0);
      assert.equal(f.remote.notes[0].text, '手机'); assert.equal(f.remote.notes[0].title, '确认期间变化');
    } finally { f.session.disconnect(); }
  });

  test('automatic sync pauses for drafts/background, recovers after network and backup failures, and never loops unchanged writes', async () => {
    const f = autoFixture();
    try {
      f.session.pairingCode = 'test'; await f.session.connect(f.repo, true); await f.session.syncNow();
      assert.equal(f.writes, 0); f.session.pauseForEditing(true);
      f.changeRemote(data => data.notes.push(createNote())); await f.session.syncNow(); assert.equal((await f.repo.list()).length, 0);
      f.session.pauseForEditing(false); f.session.setForeground(false); await f.session.syncNow(); assert.equal((await f.repo.list()).length, 0);
      f.session.setForeground(true); f.fail(true); await f.session.syncNow(); assert.equal(f.session.connected, true);
      f.fail(false); f.store.failBackup = true; await f.session.syncNow(); assert.equal((await f.repo.list()).length, 0);
      f.store.failBackup = false; await f.session.syncNow(); assert.equal((await f.repo.list()).length, 1);
      const backups = f.store.backups.length; await f.session.syncNow();
      assert.equal(f.store.backups.length, backups); assert.equal(f.writes, 0);
    } finally { f.session.disconnect(); }
  });
};
