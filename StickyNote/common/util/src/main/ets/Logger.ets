import { hilog } from '@kit.PerformanceAnalysisKit';

export function errorMessage(error: Error): string {
  return error.message || '操作失败，请重试。';
}

export class Logger {
  static error(scope: string, error: Error): void {
    // Never include note content or serialized snapshots in logs.
    hilog.error(0x0000, scope, '%{public}s', errorMessage(error));
  }
}
