// Host checks execute production ETS through the SDK TypeScript compiler.
// Platform adapters are mocked; these checks do not replace device/UI tests.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const test = require('node:test');
global.canIUse = () => true;
const { DatabaseSync } = require('node:sqlite');
let sqliteDatabase;
let documentSaveTargets = [];
let peerSocketFactory;
const root = path.resolve(__dirname, '..');
const compilerPath = process.argv[2];
if (!compilerPath) throw new Error('Pass the SDK ets-loader/node_modules/typescript path.');
const ts = require(path.resolve(compilerPath));
const cache = new Map();
const modules = { 'core.model': 'core/model/Index.ets', 'core.data': 'core/data/Index.ets',
  'core.sync': 'core/sync/Index.ets',
  'common.util': 'common/util/Index.ets' };

function load(file) {
  file = path.resolve(root, file);
  if (cache.has(file)) return cache.get(file).exports;
  const module = { exports: {} };
  cache.set(file, module);
  // Reactivity is checked by the ArkTS build/device, not simulated on the host.
  const source = fs.readFileSync(file, 'utf8').replace(/@(ObservedV2|Trace|Computed)\b/g, '');
  const code = ts.transpileModule(source, { fileName: file.replace(/\.ets$/, '.ts'), compilerOptions: {
    module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022
  }}).outputText;
  const resolve = name => {
    if (name === '@kit.ArkTS') return { url: { URL }, util: { generateRandomUUID: crypto.randomUUID,
      Base64Helper: class { decodeSync(value) { return new Uint8Array(Buffer.from(value, 'base64')); } encodeToStringSync(value) { return Buffer.from(value).toString('base64'); } },
      TextDecoder: class { static create(encoding, options) { const decoder = new TextDecoder(encoding, options); return { decodeToString: bytes => decoder.decode(bytes) }; } },
      TextEncoder: class { encodeInto(text) { return new TextEncoder().encode(text); } } } };
    if (name === '@kit.CryptoArchitectureKit') return { cryptoFramework: { createMd() {
      const hash = crypto.createHash('sha256');
      return { async update(blob) { hash.update(blob.data); }, async digest() { return { data: new Uint8Array(hash.digest()) }; } };
    } } };
    if (name === '@kit.NetworkKit') return { socket: { Protocol: { TLSv12: 'TLSv1.2', TLSv13: 'TLSv1.3' }, constructTLSSocketInstance() { return peerSocketFactory(); } }, http: { RequestMethod: { GET: 'GET', POST: 'POST', PUT: 'PUT' },
      HttpDataType: { STRING: 0 }, createHttp() {
        return { destroy() {}, async request(address, options) {
          const response = await fetch(address, { method: options.method, headers: options.header,
            body: options.method === 'GET' ? undefined : options.extraData,
            redirect: 'manual', signal: AbortSignal.timeout(options.readTimeout) }).catch(error => {
              throw new Error('Host HTTP failed: ' + error.message + ' ' + (error.cause?.code || error.cause?.message || ''));
            });
          const bytes = new Uint8Array(await response.arrayBuffer());
          if (bytes.length > options.maxLimit) throw new Error('response too large');
          return { responseCode: response.status, result: new TextDecoder().decode(bytes) };
        }};
      } } };
    if (name === '@kit.PerformanceAnalysisKit') return { hilog: { error() {}, info() {} } };
    if (name === '@kit.CoreFileKit') return { fileIo: {
      accessSync: fs.existsSync, mkdirSync: fs.mkdirSync, statSync: fs.statSync, unlinkSync: fs.unlinkSync,
      renameSync: fs.renameSync, readTextSync: name => fs.readFileSync(name, 'utf8'),
      OpenMode: { CREATE: fs.constants.O_CREAT, WRITE_ONLY: fs.constants.O_WRONLY, APPEND: fs.constants.O_APPEND, TRUNC: fs.constants.O_TRUNC },
      openSync: (name, flags) => ({ fd: fs.openSync(name, flags) }),
      writeSync: (fd, content) => fs.writeSync(fd, content instanceof ArrayBuffer ? new Uint8Array(content) : content), closeSync: file => fs.closeSync(file.fd)
    }, picker: { DocumentSaveOptions: class {}, DocumentViewPicker: class { async save() { return documentSaveTargets; } } } };
    if (name === '@kit.ArkData') return { relationalStore: {
      SecurityLevel: { S1: 1 },
      async getRdbStore() {
        const database = sqliteDatabase;
        return {
          async executeSql(sql, args = []) { database.prepare(sql).run(...args); },
          async querySql(sql) {
            const row = database.prepare(sql).get();
            return { goToFirstRow: () => !!row, getLong: i => Object.values(row)[i],
              getString: i => Object.values(row)[i], close() {} };
          },
          async close() {}
        };
      }
    }};
    if (modules[name]) return load(modules[name]);
    if (name.startsWith('.')) return load(path.resolve(path.dirname(file), name + '.ets'));
    throw new Error('Unexpected runtime dependency: ' + name);
  };
  new Function('require', 'exports', 'module', code)(resolve, module.exports, module);
  return module.exports;
}

const { Logger } = load(modules['common.util']);
test('structured logs correlate operations and exclude arbitrary error messages, secrets and absolute paths', () => {
  const lines = []; Logger.configure({ append: line => lines.push(line) });
  const error = new Error('password=secret note body token'); error.code = 14800001;
  error.stack = 'Error: password=secret note body token\n at save (C:/Users/private-name/project/Store.ets:42:9)';
  const span = Logger.begin('StorageWrite'); span.failure(error);
  const records = lines.map(JSON.parse);
  assert.equal(records[0].operation, records[1].operation); assert.equal(records[1].code, 14800001);
  assert.deepEqual(records[1].frames, ['Store.ets:42:9']); assert.ok(records[1].elapsedMs >= 0);
  assert.ok(!lines.join('').match(/password|secret|note body|private-name|C:\//));
});
test('log sink failure cannot break business operations or cause recursive logging', () => {
  const before = Logger.writeFailures;
  Logger.configure({ append() { throw new Error('disk full'); } });
  assert.doesNotThrow(() => Logger.error('ReadStore', new Error('secret')));
  assert.equal(Logger.writeFailures, before + 1); Logger.configure({ append() {} });
});
test('persistent logs rotate within bounds, survive restart and export through selected destination', async () => {
  const { DiagnosticLogs } = load('entry/src/main/ets/bootstrap/DiagnosticLogs.ets');
  const parent = path.resolve(root, '../Tests/TestResults'); fs.mkdirSync(parent, { recursive: true });
  const directory = fs.mkdtempSync(path.join(parent, 'diagnostic-'));
  const logs = new DiagnosticLogs({ filesDir: directory });
  for (let i = 0; i < 6000; i++) Logger.info('StorageRead', 'success');
  const logDir = path.join(directory, 'diagnostic-logs'); const names = fs.readdirSync(logDir);
  assert.equal(names.length, 3);
  for (const name of names) {
    assert.ok(fs.statSync(path.join(logDir, name)).size <= 256 * 1024);
    fs.readFileSync(path.join(logDir, name), 'utf8').trim().split('\n').forEach(line => JSON.parse(line));
  }
  const previous = fs.readFileSync(path.join(logDir, 'runtime-0.jsonl'), 'utf8');
  const reopened = new DiagnosticLogs({ filesDir: directory });
  assert.ok(fs.readFileSync(path.join(logDir, 'runtime-0.jsonl'), 'utf8').includes(previous.trim()));
  assert.equal(await reopened.export(), false);
  const exported = path.join(directory, 'export.txt'); documentSaveTargets = [exported];
  assert.equal(await logs.export(), true); assert.ok(fs.readFileSync(exported, 'utf8').includes('StickyNote diagnostics v1'));
  documentSaveTargets = []; Logger.configure({ append() {} });
});

const { SyncData, TaskList, TaskItem, createNote, copySnapshot, decodeSnapshot, validateSnapshot } = load(modules['core.model']);
const { NoteRepository } = load('core/data/src/main/ets/NoteRepository.ets');
const { RdbSnapshotStore } = load('core/data/src/main/ets/SnapshotStore.ets');
const { NoteEditorViewModel } = load('feature/notes/src/main/ets/viewmodel/NoteEditorViewModel.ets');

class MemoryStore {
  backups = [];
  failBackup = false;
  async backup(data) { if (this.failBackup) throw new Error('backup failed'); this.backups.push(copySnapshot(data)); }
  data = new SyncData();
  writes = 0;
  reads = 0;
  failRead = false;
  failWrite = false;
  async read() {
    this.reads++;
    if (this.failRead) throw new Error('disk unavailable');
    return copySnapshot(this.data);
  }
  async write(data) {
    this.writes++;
    if (this.failWrite) throw new Error('disk full');
    this.data = copySnapshot(data);
  }
}

test('new note survives repository recreation and returned copies are isolated', async () => {
  const store = new MemoryStore();
  const repo = new NoteRepository(store);
  const note = createNote(); note.title = '灵感'; note.text = '中文\n正文';
  await repo.save(note);
  note.text = 'external mutation';
  const restored = await new NoteRepository(store).find(note.id);
  assert.equal(restored.text, '中文\n正文');
  restored.title = 'modified copy';
  assert.equal((await repo.find(note.id)).title, '灵感');
});

test('simultaneous saves retain both notes and capture queued inputs', async () => {
  const store = new MemoryStore();
  const repo = new NoteRepository(store);
  const a = createNote(), b = createNote(); b.text = 'captured';
  const first = repo.save(a), second = repo.save(b);
  b.text = 'later edit';
  await Promise.all([first, second]);
  assert.equal((await repo.list()).length, 2);
  assert.equal((await repo.find(b.id)).text, 'captured');
});

test('failed writes preserve committed memory and disk, and allow retry', async () => {
  const store = new MemoryStore(); const repo = new NoteRepository(store);
  const note = createNote(); note.text = 'before'; await repo.save(note);
  store.failWrite = true; note.text = 'after';
  await assert.rejects(repo.save(note), /disk full/);
  assert.equal((await repo.find(note.id)).text, 'before');
  assert.equal(store.data.notes[0].text, 'before');
  store.failWrite = false; await repo.save(note);
  assert.equal((await repo.find(note.id)).text, 'after');
});

test('read failure never becomes an empty writable dataset', async () => {
  const store = new MemoryStore(); store.failRead = true;
  const repo = new NoteRepository(store);
  await assert.rejects(repo.list()); await assert.rejects(repo.save(createNote()));
  assert.equal(store.writes, 0);
  store.failRead = false; await repo.save(createNote());
  assert.equal((await repo.list()).length, 1);
});

test('simultaneous initial reads and writes share initialization', async () => {
  const store = new MemoryStore(); const repo = new NoteRepository(store);
  await Promise.all([repo.list(), repo.list(), repo.save(createNote())]);
  assert.equal(store.reads, 1); assert.equal((await repo.list()).length, 1);
});

test('archive/restore keeps styles, nested tasks and weekly template metadata intact', async () => {
  const store = new MemoryStore();
  const note = createNote(); note.isOpen = true; note.color = '#FF123456';
  const list = new TaskList(); list.id = crypto.randomUUID(); list.showCompleted = false;
  const parent = new TaskItem(); parent.id = crypto.randomUUID();
  const child = new TaskItem(); child.id = crypto.randomUUID(); child.isDone = true;
  parent.subItems.push(child); list.items.push(parent);
  list.weeklyTemplateDays = Object.fromEntries(['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday']
    .map(day => [day, crypto.randomUUID()]));
  store.data.notes.push(note); store.data.taskLists.push(list);
  const tasksBefore = JSON.stringify(store.data.taskLists);
  const repo = new NoteRepository(store);
  await repo.setArchived(note.id, true);
  assert.equal((await repo.list()).length, 0); assert.equal((await repo.list(true)).length, 1);
  await repo.setArchived(note.id, false);
  assert.equal((await repo.find(note.id)).color, '#FF123456');
  assert.equal((await repo.find(note.id)).isOpen, false);
  assert.equal(JSON.stringify(store.data.taskLists), tasksBefore);
});

test('locked/archived content rejects edits; missing deletes reject', async () => {
  const store = new MemoryStore(); const locked = createNote(); locked.isLocked = true;
  const archived = createNote(); archived.isArchived = true;
  store.data.notes.push(locked, archived); const repo = new NoteRepository(store);
  await assert.rejects(repo.save(locked)); await assert.rejects(repo.delete(locked.id));
  await assert.rejects(repo.save(archived)); await assert.rejects(repo.delete(crypto.randomUUID()));
  assert.equal(store.writes, 0);
});

test('delete persists and does not affect other notes', async () => {
  const store = new MemoryStore(); const repo = new NoteRepository(store);
  const a = createNote(), b = createNote(); await repo.save(a); await repo.save(b);
  await repo.delete(a.id); assert.deepEqual((await new NoteRepository(store).list()).map(n => n.id), [b.id]);
});

test('codec migrates legacy optional flags and rejects malformed or duplicate IDs', () => {
  const data = new SyncData(); const note = createNote(); delete note.isArchived; data.notes.push(note);
  assert.equal(decodeSnapshot(JSON.stringify(data)).notes[0].isArchived, false);
  assert.throws(() => decodeSnapshot('{broken'));
  assert.throws(() => decodeSnapshot('{}'));
  const valid = decodeSnapshot(JSON.stringify(data));
  const duplicate = JSON.parse(JSON.stringify(valid.notes[0])); duplicate.id = duplicate.id.toUpperCase();
  valid.notes.push(duplicate); assert.throws(() => validateSnapshot(valid));
});

test('invalid nested task snapshots cannot overwrite existing data', async () => {
  const store = new MemoryStore(); const list = new TaskList(); list.id = crypto.randomUUID();
  let items = list.items;
  for (let i = 0; i < 17; i++) { const task = new TaskItem(); task.id = crypto.randomUUID(); items.push(task); items = task.subItems; }
  store.data.taskLists.push(list); const repo = new NoteRepository(store);
  await assert.rejects(repo.save(createNote())); assert.equal(store.writes, 0);
});

test('editor retains draft on failed save and saves on retry', async () => {
  const store = new MemoryStore(); const repo = new NoteRepository(store); const vm = new NoteEditorViewModel();
  await vm.load(repo, ''); vm.title = '草稿'; vm.text = '不能丢失'; store.failWrite = true;
  assert.equal(await vm.save(repo), false); assert.equal(vm.text, '不能丢失');
  assert.equal(vm.dirty, true); assert.equal(vm.saving, false); assert.ok(vm.error);
  store.failWrite = false; assert.equal(await vm.save(repo), true);
  assert.equal(vm.dirty, false); assert.equal((await repo.list())[0].text, '不能丢失');
});

test('editor load failure blocks saving a fabricated empty note', async () => {
  const store = new MemoryStore(); const repo = new NoteRepository(store); const vm = new NoteEditorViewModel();
  await vm.load(repo, crypto.randomUUID()); assert.equal(vm.loadFailed, true);
  assert.equal(await vm.save(repo), false); assert.equal(store.writes, 0);
});

test('production storage SQL saves snapshots and rotates the previous version atomically', async () => {
  sqliteDatabase = new DatabaseSync(':memory:');
  try {
    const store = new RdbSnapshotStore({});
    assert.equal((await store.read()).notes.length, 0);
    const repo = new NoteRepository(store); const note = createNote(); note.text = 'first';
    await repo.save(note); note.text = 'second'; await repo.save(note);
    const recreated = new NoteRepository(new RdbSnapshotStore({}));
    assert.equal((await recreated.find(note.id)).text, 'second');
    const previous = sqliteDatabase.prepare('SELECT previous_payload FROM snapshot WHERE id=1').get();
    assert.equal(JSON.parse(previous.previous_payload).notes[0].text, 'first');
  } finally { sqliteDatabase.close(); }
});

test('SQLite abort preserves both snapshots and adapter read errors do not permit overwrites', async () => {
  sqliteDatabase = new DatabaseSync(':memory:');
  try {
    const repo = new NoteRepository(new RdbSnapshotStore({}));
    const note = createNote(); note.text = 'safe'; await repo.save(note);
    sqliteDatabase.exec("CREATE TRIGGER reject_write BEFORE UPDATE ON snapshot BEGIN SELECT RAISE(ABORT, 'disk failure'); END");
    note.text = 'unsaved'; await assert.rejects(repo.save(note));
    assert.equal((await repo.find(note.id)).text, 'safe');
    assert.equal(JSON.parse(sqliteDatabase.prepare('SELECT payload FROM snapshot').get().payload).notes[0].text, 'safe');
    sqliteDatabase.exec('DROP TRIGGER reject_write');
    sqliteDatabase.exec("UPDATE snapshot SET payload = '{invalid'");
    const reopened = new NoteRepository(new RdbSnapshotStore({}));
    await assert.rejects(reopened.list()); await assert.rejects(reopened.save(createNote()));
    assert.equal(sqliteDatabase.prepare('SELECT payload FROM snapshot').get().payload, '{invalid');
  } finally { sqliteDatabase.close(); }
});

const { TaskEditorViewModel } = load('feature/tasks/src/main/ets/viewmodel/TaskEditorViewModel.ets');

test('task Enter navigates existing siblings and creates an empty sibling at the end', async () => {
  const vm = new TaskEditorViewModel(); await vm.load(new NoteRepository(new MemoryStore()), '');
  const first = vm.next(); assert.ok(first); assert.equal(vm.draft.items[0].text, '');
  assert.equal(vm.next(first), first); assert.equal(vm.draft.items.length, 1);
  vm.updateItem(first, '第一项'); const second = vm.next(first);
  assert.notEqual(second, first); assert.equal(vm.draft.items.length, 2);
  assert.equal(vm.next(first), second); assert.equal(vm.draft.items.length, 2);
  assert.equal(vm.next(), first); assert.equal(vm.next('missing'), '');
});

test('Enter inside child tasks preserves nesting and skips hidden completed siblings', async () => {
  const vm = new TaskEditorViewModel(); await vm.load(new NoteRepository(new MemoryStore()), '');
  const parent = vm.add(), otherParent = vm.add(), child = vm.add(parent);
  vm.updateItem(child, '子任务'); const hidden = vm.add(parent); vm.updateItem(hidden, '已完成', true);
  vm.showCompleted(false); const next = vm.next(child);
  assert.equal(vm.draft.items.length, 2); assert.equal(vm.draft.items[1].id, otherParent);
  assert.deepEqual(vm.draft.items[0].subItems.map(item => item.id), [child, next, hidden]);
  assert.equal(vm.next(child), next); assert.equal(vm.rows.find(row => row.item.id === next).depth, 1);
  vm.showCompleted(true); assert.equal(vm.next(next), hidden);
});

test('return saves changed tasks, avoids writing untouched drafts and retains drafts on failure', async () => {
  const store = new MemoryStore(), repo = new NoteRepository(store), vm = new TaskEditorViewModel();
  await vm.load(repo, ''); assert.equal(await vm.saveOnExit(repo), true); assert.equal(store.writes, 0);
  const parent = vm.add(), child = vm.add(parent); vm.updateItem(child, '保留草稿');
  store.failWrite = true; assert.equal(await vm.saveOnExit(repo), false);
  assert.equal(vm.dirty, true); assert.equal(vm.draft.items[0].subItems[0].text, '保留草稿');
  store.failWrite = false; assert.equal(await vm.saveOnExit(repo), true); assert.equal(vm.dirty, false);
  const reopened = new TaskEditorViewModel(); await reopened.load(repo, vm.draft.id);
  assert.equal(reopened.draft.items[0].subItems[0].text, '保留草稿');
  reopened.remove(parent); assert.equal(await reopened.saveOnExit(repo), true);
  assert.equal((await repo.findTaskList(vm.draft.id)).items.length, 0);
});

test('read-only task editors cannot create focus targets or save changes on return', async () => {
  const store = new MemoryStore(), repo = new NoteRepository(store), vm = new TaskEditorViewModel();
  await vm.load(repo, ''); const id = vm.add(); await vm.save(repo);
  await repo.archiveTaskList(vm.draft.id, true); await vm.load(repo, vm.draft.id);
  const before = JSON.stringify(vm.draft), writes = store.writes;
  assert.equal(vm.next(id), ''); assert.equal(vm.add(id), '');
  assert.equal(await vm.saveOnExit(repo), true); assert.equal(store.writes, writes);
  assert.equal(JSON.stringify(vm.draft), before);
});
test('note and task saves use the same queue without losing either dataset', async () => {
  const store = new MemoryStore(), repo = new NoteRepository(store);
  const note = createNote(), vm = new TaskEditorViewModel(); await vm.load(repo, ''); vm.add();
  await Promise.all([repo.save(note), vm.save(repo)]);
  assert.equal((await repo.list()).length, 1); assert.equal((await repo.listTasks()).length, 1);
  assert.equal((await new NoteRepository(store).findTaskList(vm.draft.id)).items.length, 1);
});
test('task edits, completion filtering and archive preserve nested content and preferences', async () => {
  const store = new MemoryStore(), repo = new NoteRepository(store), vm = new TaskEditorViewModel();
  await vm.load(repo, ''); vm.add(); const id = vm.draft.items[0].id;
  vm.add(id); const child = vm.draft.items[0].subItems[0].id;
  vm.updateItem(child, 'child', true); vm.showCompleted(false);
  assert.equal(vm.rows.length, 1); assert.equal(await vm.save(repo), true);
  assert.equal(await vm.archive(repo), true); assert.equal((await repo.listTasks()).length, 0);
  await vm.load(repo, vm.draft.id); assert.equal(vm.rows.length, 2);
  assert.equal(vm.draft.showCompleted, false); assert.equal(vm.readOnly, true);
  assert.equal(await vm.archive(repo), true); await vm.load(repo, vm.draft.id);
  assert.equal(vm.rows.length, 1); assert.equal(vm.draft.items[0].subItems[0].isDone, true);
});
test('weekly template wraps existing tasks once and keeps stable grouping IDs', async () => {
  const repo = new NoteRepository(new MemoryStore()), vm = new TaskEditorViewModel(); await vm.load(repo, '');
  vm.add(); const originalId = vm.draft.items[0].id; vm.applyWeekly(1);
  assert.equal(vm.draft.items.length, 7); assert.equal(vm.draft.items[0].subItems[0].id, originalId);
  const before = JSON.stringify(vm.draft); vm.applyWeekly(2); assert.equal(JSON.stringify(vm.draft), before);
  assert.equal(await vm.save(repo), true);
  const reopened = new TaskEditorViewModel(); await reopened.load(repo, vm.draft.id);
  assert.deepEqual(reopened.draft.weeklyTemplateDays, vm.draft.weeklyTemplateDays);
});
test('task save failure preserves draft and persisted version; subtree deletion is explicit', async () => {
  const store = new MemoryStore(), repo = new NoteRepository(store), vm = new TaskEditorViewModel();
  await vm.load(repo, ''); vm.add(); const id = vm.draft.items[0].id; vm.add(id); await vm.save(repo);
  vm.remove(id); assert.equal(vm.draft.items.length, 0); store.failWrite = true;
  assert.equal(await vm.save(repo), false); assert.equal(vm.dirty, true);
  assert.equal((await repo.findTaskList(vm.draft.id)).items[0].subItems.length, 1);
  store.failWrite = false; assert.equal(await vm.save(repo), true);
  assert.equal((await repo.findTaskList(vm.draft.id)).items.length, 0);
});
test('task editor rejects child depth overflow and refuses locked edits', async () => {
  const store = new MemoryStore(), repo = new NoteRepository(store), vm = new TaskEditorViewModel(); await vm.load(repo, '');
  vm.add(); let parent = vm.draft.items[0].id;
  for (let depth = 1; depth < 16; depth++) { vm.add(parent); parent = vm.rows[depth].item.id; }
  vm.add(parent); assert.equal(vm.rows.length, 16); assert.ok(vm.error);
  await vm.save(repo); store.data.taskLists[0].isLocked = true;
  const locked = new TaskEditorViewModel(); await locked.load(new NoteRepository(store), vm.draft.id);
  const before = JSON.stringify(locked.draft); locked.add(); locked.remove(parent);
  assert.equal(JSON.stringify(locked.draft), before); assert.equal(await locked.save(repo), false);
});

const { TasksViewModel } = load('feature/tasks/src/main/ets/viewmodel/TasksViewModel.ets');

function overviewFixture() {
  const list = new TaskList(); list.id = crypto.randomUUID(); list.title = '日常'; list.showCompleted = false;
  const parent = new TaskItem(); parent.id = crypto.randomUUID(); parent.text = '分组'; parent.isDone = true;
  const child = new TaskItem(); child.id = crypto.randomUUID(); child.text = '整理书架';
  const grandchild = new TaskItem(); grandchild.id = crypto.randomUUID(); grandchild.text = '保留完成记录'; grandchild.isDone = true;
  child.subItems.push(grandchild); parent.subItems.push(child); list.items.push(parent);
  const store = new MemoryStore(); store.data.taskLists.push(list);
  return { store, list, parent, child, grandchild, repo: new NoteRepository(store) };
}

test('overview expands every task depth and completed item without rewriting filter preferences', async () => {
  const { repo, list, child } = overviewFixture(); const vm = new TasksViewModel();
  await vm.load(repo); assert.equal(vm.rows.length, 1); vm.expanded = true;
  assert.deepEqual(vm.rows.map(row => row.item ? row.depth : 'header'), ['header', 0, 1, 2]);
  assert.equal(vm.rows.at(-1).last, true); assert.equal(new Set(vm.rows.map(row => row.key)).size, 4);
  assert.equal(vm.completed(vm.lists[0].items), 2); assert.equal(vm.total(vm.lists[0].items), 3);
  assert.equal(vm.nextPending(vm.lists[0].items), child.text);
  vm.query = '书架'; assert.equal(vm.rows.length, 4); vm.query = '不存在'; assert.equal(vm.rows.length, 0);
  assert.equal((await repo.findTaskList(list.id)).showCompleted, false);
});

test('inline task updates use latest queued data and preserve concurrent notes and sibling changes', async () => {
  const { repo, list, parent, child } = overviewFixture();
  const latest = await repo.findTaskList(list.id); latest.title = '新名称'; latest.color = '#FF123456';
  const note = createNote(); note.text = '与勾选同时保存';
  await Promise.all([repo.saveTaskList(latest), repo.setTaskDone(list.id, child.id, true),
    repo.setTaskDone(list.id, parent.id, false), repo.save(note)]);
  const saved = await repo.findTaskList(list.id);
  assert.equal(saved.title, '新名称'); assert.equal(saved.color, '#FF123456');
  assert.equal(saved.items[0].isDone, false); assert.equal(saved.items[0].subItems[0].isDone, true);
  assert.equal(saved.items[0].subItems[0].subItems.length, 1); assert.equal((await repo.find(note.id)).text, note.text);
});

test('inline task updates reject stale archived views, locked lists and missing task IDs', async () => {
  const { store, repo, list, child } = overviewFixture(); const vm = new TasksViewModel(); await vm.load(repo);
  await repo.archiveTaskList(list.id, true);
  assert.equal(await vm.setDone(repo, list.id, child.id, true), false); assert.ok(vm.mutationError);
  assert.equal((await repo.findTaskList(list.id)).items[0].subItems[0].isDone, false);
  await repo.archiveTaskList(list.id, false);
  await assert.rejects(repo.setTaskDone(list.id, crypto.randomUUID(), true), /任务已不存在/);
  store.data.taskLists[0].isLocked = true; const locked = new NoteRepository(store);
  await assert.rejects(locked.setTaskDone(list.id, child.id, true), /只读/);
  assert.equal((await locked.findTaskList(list.id)).items[0].subItems[0].isDone, false);
});

test('overview retains committed checkboxes after disk failure and allows retry', async () => {
  const { store, repo, list, child } = overviewFixture(); const vm = new TasksViewModel(); await vm.load(repo); vm.expanded = true;
  const before = vm.lists[0]; store.failWrite = true;
  assert.equal(await vm.setDone(repo, list.id, child.id, true), false);
  assert.equal(vm.busy, false); assert.ok(vm.mutationError); assert.notEqual(vm.lists[0], before);
  assert.equal(vm.lists[0].items[0].subItems[0].isDone, false);
  assert.equal((await repo.findTaskList(list.id)).items[0].subItems[0].isDone, false);
  store.failWrite = false; assert.equal(await vm.setDone(repo, list.id, child.id, true), true);
  assert.equal(vm.mutationError, ''); assert.equal(vm.expanded, true);
  assert.equal((await new NoteRepository(store).findTaskList(list.id)).items[0].subItems[0].isDone, true);
});

test('archived overview remains view-only and restoration re-enables task updates', async () => {
  const { repo, list, child } = overviewFixture(); await repo.archiveTaskList(list.id, true);
  const vm = new TasksViewModel(); vm.archived = true; vm.expanded = true; await vm.load(repo);
  assert.equal(vm.rows.length, 4); assert.equal(await vm.setDone(repo, list.id, child.id, true), false);
  await repo.archiveTaskList(list.id, false); vm.archived = false; await vm.load(repo);
  assert.equal(await vm.setDone(repo, list.id, child.id, true), true);
  assert.equal((await repo.findTaskList(list.id)).showCompleted, false);
});

const { chooseDirection, contentHash, forSync } = load('core/sync/src/main/ets/SnapshotTools.ets');
const { ServerClient, normalizeUrl } = load('core/sync/src/main/ets/ServerClient.ets');
const { SyncSession } = load('core/sync/src/main/ets/SyncSession.ets');
test('sync decisions cover initial data, deletions, concurrent changes and revision rollback', () => {
  assert.equal(chooseDirection(undefined, '', 'L', 'R', 0, false), 'upload');
  assert.equal(chooseDirection(undefined, '', 'L', 'R', 1, true), 'download');
  assert.equal(chooseDirection(undefined, '', 'L', 'R', 1, false), 'conflict');
  assert.equal(chooseDirection(1, 'B', 'L', 'B', 1, true), 'upload');
  assert.equal(chooseDirection(1, 'B', 'B', 'R', 2, false), 'download');
  assert.equal(chooseDirection(1, 'B', 'L', 'R', 2, false), 'conflict');
  assert.equal(chooseDirection(2, 'B', 'B', 'R', 1, false), 'conflict');
});
test('sync digest ignores JSON key order, local geometry, images and equivalent timezones', async () => {
  const data = new SyncData(); data.notes.push(createNote()); const original = await contentHash(data);
  const note = data.notes[0]; note.left += 50; note.backgroundImagePath = '/local/image'; note.isOpen = true;
  note.createdAt = new Date(note.createdAt).toISOString().replace('Z', '+00:00');
  data.notes[0] = Object.fromEntries(Object.entries(note).reverse());
  assert.equal(await contentHash(data), original); assert.equal(forSync(data).notes[0].backgroundImagePath, '');
  data.notes[0].text = 'changed'; assert.notEqual(await contentHash(data), original);
});
test('sync replacement requires matching revision and durable backup before commit', async () => {
  const store = new MemoryStore(), repo = new NoteRepository(store); await repo.save(createNote());
  const before = await repo.capture(); const incoming = new SyncData(); incoming.notes.push(createNote());
  store.failBackup = true; await assert.rejects(repo.replaceFromSync(incoming, before.revision));
  assert.equal((await repo.list())[0].id, before.data.notes[0].id);
  store.failBackup = false; await repo.save(createNote());
  await assert.rejects(repo.replaceFromSync(incoming, before.revision)); assert.equal(store.backups.length, 0);
  const current = await repo.capture(); await repo.replaceFromSync(incoming, current.revision);
  assert.equal(store.backups[0].notes.length, 2); assert.equal((await repo.list())[0].id, incoming.notes[0].id);
});
test('RDB sync backup is retained separately from later normal saves', async () => {
  sqliteDatabase = new DatabaseSync(':memory:');
  try {
    const repo = new NoteRepository(new RdbSnapshotStore({})); const note = createNote(); note.text = 'before sync'; await repo.save(note);
    const current = await repo.capture(); await repo.replaceFromSync(new SyncData(), current.revision);
    await repo.save(createNote());
    const backup = sqliteDatabase.prepare('SELECT payload FROM sync_backup').get();
    assert.equal(JSON.parse(backup.payload).notes[0].text, 'before sync');
  } finally { sqliteDatabase.close(); }
});
test('server URL rejects remote HTTP and embedded credentials, query strings and fragments', () => {
  for (const address of ['http://192.168.1.10:5080', 'https://user:pass@example.com', 'https://example.com?x=1', 'https://example.com/#x']) {
    assert.throws(() => normalizeUrl(address));
  }
  assert.equal(normalizeUrl('https://example.com/sync'), 'https://example.com/sync/');
});
test('HTTP protocol roundtrip and session sync: register, upload, download, conflict and logout', async () => {
  // A loopback protocol fixture; native HTTP/TLS and .NET hosting still need device integration.
  const http = require('node:http'); let data = new SyncData(), revision = 0; let expired = false; let race = false;
  const server = http.createServer(async (req, res) => {
    res.setHeader('Content-Type', 'application/json');
    const reply = (code, payload) => { res.statusCode = code; res.end(payload ? JSON.stringify(payload) : ''); };
    if (req.headers['x-server-key'] !== 'test-key') return reply(401, { message: 'bad key' });
    let body = ''; for await (const chunk of req) body += chunk;
    if (req.url.startsWith('/api/auth/') && req.url !== '/api/auth/logout') {
      return reply(200, { userId: 'test-user', username: 'tester', token: 'session', expiresAt: new Date(Date.now() + 60000).toISOString() });
    }
    if (expired || req.headers.authorization !== 'Bearer session') return reply(401, { message: 'expired' });
    if (req.url === '/api/auth/logout') { expired = true; return reply(204); }
    if (req.method === 'GET') return reply(200, { revision, data });
    const upload = JSON.parse(body);
    if (race || upload.expectedRevision !== revision) return reply(409, { message: 'changed remotely' });
    data = upload.data; revision++; return reply(200, { revision });
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  const address = 'http://127.0.0.1:' + server.address().port;
  try {
    const session = new SyncSession(); session.address = address; session.key = 'test-key'; session.username = 'tester'; session.password = 'password';
    await session.login(true); assert.equal(session.loggedIn, true, session.status); assert.equal(session.password, '');
    const store = new MemoryStore(), repo = new NoteRepository(store); const note = createNote(); note.text = 'local'; await repo.save(note);
    assert.equal(await session.sync(repo, async () => 'cancel'), true); assert.equal(data.notes[0].text, 'local');
    data.notes[0].text = 'remote'; revision++;
    assert.equal(await session.sync(repo, async () => 'cancel'), true); assert.equal((await repo.find(note.id)).text, 'remote');
    assert.equal(store.backups.length, 1);
    const changed = await repo.find(note.id); changed.text = 'local again'; await repo.save(changed);
    data.notes[0].text = 'remote again'; revision++;
    assert.equal(await session.sync(repo, async () => 'cancel'), false); assert.equal((await repo.find(note.id)).text, 'local again');
    race = true; assert.equal(await session.sync(repo, async () => 'upload'), false); race = false;
    assert.equal(await session.sync(repo, async () => 'download'), true); assert.equal((await repo.find(note.id)).text, 'remote again');
    const other = new NoteRepository(new MemoryStore());
    const fresh = new SyncSession(); fresh.address = address; fresh.key = 'test-key'; fresh.username = 'tester'; fresh.password = 'password'; await fresh.login(false);
    assert.equal(await fresh.sync(other, async () => 'cancel'), true); assert.equal((await other.list())[0].text, 'remote again');
    session.key = 'edited'; assert.equal(await session.sync(repo, async () => 'upload'), false); session.key = 'test-key';
    await session.logout(); assert.equal(session.loggedIn, false);
    await assert.rejects(new ServerClient(address, 'test-key', 'session').read(), /expired/);
  } finally { server.closeAllConnections(); await new Promise(resolve => server.close(resolve)); }
});

require('./test-peer.cjs')({ load, MemoryStore, root, setSocketFactory: factory => { peerSocketFactory = factory; } });
