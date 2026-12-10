import { hilog } from '@kit.PerformanceAnalysisKit';

export function errorMessage(error: Error): string {
  return error.message || '操作失败，请重试。';
}

export interface LogSink { append(line: string): void; }

class CodedError extends Error { code?: number; }

export class LogSpan {
  readonly id: string;
  readonly started: number = Date.now();
  readonly scope: string;
  constructor(id: string, scope: string) { this.id = id; this.scope = scope; }
  success(): void { Logger.record('INFO', this.scope, 'success', this.id, Date.now() - this.started); }
  failure(error: Error): void { Logger.record('ERROR', this.scope, 'failure', this.id, Date.now() - this.started, error); }
}

export class Logger {
  private static sink?: LogSink;
  private static sequence: number = 0;
  private static session: string = Date.now().toString(36);
  static writeFailures: number = 0;

  static configure(sink: LogSink): void { Logger.sink = sink; }
  static begin(scope: string): LogSpan {
    const span = new LogSpan(Logger.session + '-' + (++Logger.sequence), scope);
    Logger.record('INFO', scope, 'start', span.id);
    return span;
  }
  static info(scope: string, event: string): void { Logger.record('INFO', scope, event); }
  static error(scope: string, error: Error): void {
    Logger.record('ERROR', scope, 'error', '', 0, error);
  }

  static record(level: string, scope: string, event: string, operation: string = '', elapsedMs: number = 0, error?: Error): void {
    // Callers supply fixed operation names only. Arbitrary messages/response bodies are never logged.
    let code = 0;
    const frames: string[] = [];
    if (error) {
      const candidate = (error as CodedError).code;
      if (typeof candidate === 'number' && Number.isFinite(candidate)) code = candidate;
      const stack = (error.stack || '').split('\n').slice(1).join('\n');
      const pattern = /([A-Za-z0-9_.-]+\.(?:ets|ts|js)):(\d+):(\d+)/g;
      let match: RegExpExecArray | null;
      while ((match = pattern.exec(stack)) !== null && frames.length < 8) frames.push(match[0].slice(-160));
    }
    const line = JSON.stringify({ time: new Date().toISOString(), session: Logger.session, sequence: ++Logger.sequence,
      level: level, scope: scope.slice(0, 64), event: event.slice(0, 64), operation: operation, elapsedMs: elapsedMs,
      code: code, frames: frames }) + '\n';
    try {
      if (level === 'ERROR') hilog.error(0x0000, 'StickyNote', '%{public}s', line);
      else hilog.info(0x0000, 'StickyNote', '%{public}s', line);
    } catch (ignored) { /* Logging must not change the operation's result. */ }
    try { Logger.sink?.append(line); }
    catch (ignored) {
      Logger.writeFailures++;
      try { hilog.error(0x0000, 'StickyNote', '%{public}s', 'Diagnostic log persistence failed'); } catch (ignoredAgain) {}
    }
  }
}
