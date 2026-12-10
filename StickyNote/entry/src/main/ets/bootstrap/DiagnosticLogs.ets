import { common } from '@kit.AbilityKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { Logger, LogSink } from 'common.util';
import { util } from '@kit.ArkTS';

// Three bounded private files survive process restarts. No storage permission is needed.
export class DiagnosticLogs implements LogSink {
  private directory: string;
  private ready: boolean = false;
  private context: common.UIAbilityContext;
  private readonly limit: number = 256 * 1024;
  constructor(context: common.UIAbilityContext) {
    this.context = context;
    this.directory = context.filesDir + '/diagnostic-logs';
    Logger.configure(this);
    try {
      if (!fs.accessSync(this.directory)) fs.mkdirSync(this.directory);
      this.ready = true;
      Logger.info('Application', 'session_started');
    } catch (error) { Logger.error('LogInitialize', error as Error); }
  }

  append(line: string): void {
    try {
    if (!this.ready) throw new Error('Log directory unavailable');
    const current = this.path(0);
    if (fs.accessSync(current) && fs.statSync(current).size + line.length * 4 > this.limit) {
      if (fs.accessSync(this.path(2))) fs.unlinkSync(this.path(2));
      if (fs.accessSync(this.path(1))) fs.renameSync(this.path(1), this.path(2));
      fs.renameSync(current, this.path(1));
    }
    const file = fs.openSync(current, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.APPEND);
    try { this.writeAll(file.fd, line); } finally { fs.closeSync(file); }
    } catch (error) { throw error as Error; }
  }

  async export(): Promise<boolean> {
    try {
    if (!this.ready) throw new Error('日志暂不可用，请检查设备存储空间。');
    const options = new picker.DocumentSaveOptions();
    options.newFileNames = ['stickynote-diagnostics-' + Date.now() + '.txt'];
    const locations = await new picker.DocumentViewPicker(this.context).save(options);
    if (!locations.length) return false;
    Logger.info('Diagnostics', 'export');
    let content = 'StickyNote diagnostics v1; app 1.0.0\nPersistence failures in current session: ' + Logger.writeFailures + '\n';
    for (let index = 2; index >= 0; index--) {
      if (fs.accessSync(this.path(index))) content += fs.readTextSync(this.path(index));
    }
    const target = fs.openSync(locations[0], fs.OpenMode.WRITE_ONLY | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    try { this.writeAll(target.fd, content); } finally { fs.closeSync(target); }
    return true;
    } catch (error) { Logger.error('LogExport', error as Error); throw new Error('日志导出失败，请重试。'); }
  }

  private writeAll(fd: number, content: string): void {
    try {
      const bytes = new util.TextEncoder().encodeInto(content);
      let written = 0;
      while (written < bytes.byteLength) {
        const count = fs.writeSync(fd, bytes.buffer.slice(bytes.byteOffset + written, bytes.byteOffset + bytes.byteLength) as ArrayBuffer);
        if (count <= 0) throw new Error('Log write incomplete');
        written += count;
      }
    } catch (error) { throw error as Error; }
  }

  private path(index: number): string { return this.directory + '/runtime-' + index + '.jsonl'; }
}
