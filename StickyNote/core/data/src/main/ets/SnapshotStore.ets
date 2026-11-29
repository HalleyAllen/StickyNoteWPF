import { common } from '@kit.AbilityKit';
import { relationalStore } from '@kit.ArkData';
import { SyncData, decodeSnapshot, validateSnapshot } from 'core.model';
import { Logger } from 'common.util';

export interface SnapshotStore {
  read(): Promise<SyncData>;
  write(data: SyncData): Promise<void>;
  backup(data: SyncData): Promise<void>;
}

export class RdbSnapshotStore implements SnapshotStore {
  private database?: relationalStore.RdbStore;
  private opening?: Promise<relationalStore.RdbStore>;

  private context: common.UIAbilityContext;

  constructor(context: common.UIAbilityContext) { this.context = context; }

  private async open(): Promise<relationalStore.RdbStore> {
    if (this.database) return this.database;
    if (this.opening) return this.opening;
    this.opening = this.openDatabase();
    try {
      this.database = await this.opening;
      return this.database;
    } finally {
      this.opening = undefined;
    }
  }

  private async openDatabase(): Promise<relationalStore.RdbStore> {
    try {
      const database = await relationalStore.getRdbStore(this.context, {
        name: 'stickynote.db', securityLevel: relationalStore.SecurityLevel.S1
      });
      try {
        // The previous snapshot rotates atomically with the current one.
        await database.executeSql('CREATE TABLE IF NOT EXISTS snapshot (id INTEGER PRIMARY KEY CHECK(id = 1), payload TEXT NOT NULL, previous_payload TEXT, schema_version INTEGER NOT NULL)');
        await database.executeSql('CREATE TABLE IF NOT EXISTS sync_backup (id INTEGER PRIMARY KEY AUTOINCREMENT, created_at TEXT NOT NULL, payload TEXT NOT NULL)');
      } catch (error) {
        await database.close();
        throw error as Error;
      }
      return database;
    } catch (error) {
      Logger.error('OpenStore', error as Error);
      throw new Error('无法打开本地数据库，请检查设备存储空间后重试。');
    }
  }

  async read(): Promise<SyncData> {
    try {
      const database = await this.open();
      const result = await database.querySql('SELECT payload, schema_version FROM snapshot WHERE id = 1');
      try {
        if (!result.goToFirstRow()) return new SyncData();
        if (result.getLong(1) !== 1) throw new Error('数据版本不受支持，请更新应用。');
        return decodeSnapshot(result.getString(0));
      } finally {
        result.close();
      }
    } catch (error) {
      Logger.error('ReadStore', error as Error);
      throw error as Error;
    }
  }

  async write(data: SyncData): Promise<void> {
    try {
      validateSnapshot(data);
      const database = await this.open();
      await database.executeSql('INSERT INTO snapshot (id, payload, schema_version) VALUES (1, ?, 1) ON CONFLICT(id) DO UPDATE SET previous_payload = snapshot.payload, payload = excluded.payload', [JSON.stringify(data)]);
    } catch (error) {
      Logger.error('WriteStore', error as Error);
      throw error as Error;
    }
  }

  async backup(data: SyncData): Promise<void> {
    try {
      validateSnapshot(data);
      const database = await this.open();
      await database.executeSql('INSERT INTO sync_backup (created_at, payload) VALUES (?, ?)', [new Date().toISOString(), JSON.stringify(data)]);
    } catch (error) {
      Logger.error('SyncBackup', error as Error);
      throw new Error('本机备份失败，已取消数据替换。');
    }
  }
}
