import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { NoteRepository, RdbSnapshotStore, SettingsStore } from 'core.data';
import { SyncSession, PeerSession } from 'core.sync';
import { Logger } from 'common.util';
import { DiagnosticLogs } from './DiagnosticLogs';
import { window } from '@kit.ArkUI';
import { resourceManager } from '@kit.LocalizationKit';

// Entry is the composition root. Feature modules never look up a global Context.
export class AppServices {
  private static instance?: AppServices;
  readonly notes: NoteRepository;
  readonly logs: DiagnosticLogs;
  readonly settings: SettingsStore;
  readonly sync: SyncSession = new SyncSession();
  readonly peer: PeerSession = new PeerSession();
  private context: common.UIAbilityContext;
  private mainWindow?: window.Window;
  private theme: string = 'system';

  private constructor(context: common.UIAbilityContext) {
    this.context = context;
    this.logs = new DiagnosticLogs(context);
    this.notes = new NoteRepository(new RdbSnapshotStore(context));
    this.settings = new SettingsStore(context);
  }

  applyTheme(theme: string): void {
    const mode = theme === 'dark' ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK
      : theme === 'light' ? ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT : ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
    try { this.context.getApplicationContext().setColorMode(mode); this.theme = theme; this.refreshSystemBars(); }
    catch (error) { Logger.error('ApplyTheme', error as Error); throw new Error('无法应用主题，请重试。'); }
  }

  bindWindow(mainWindow?: window.Window): void {
    this.mainWindow = mainWindow;
    this.refreshSystemBars();
  }

  refreshSystemBars(): void {
    if (!this.mainWindow) return;
    try {
      const configuration = this.context.resourceManager.getConfigurationSync();
      if (this.theme === 'dark') configuration.colorMode = resourceManager.ColorMode.DARK;
      else if (this.theme === 'light') configuration.colorMode = resourceManager.ColorMode.LIGHT;
      const resources = this.context.resourceManager.getOverrideResourceManager(configuration);
      const background = resources.getColorSync($r('app.color.sn_background').id);
      const foreground = resources.getColorSync($r('app.color.sn_text').id);
      this.mainWindow.setWindowSystemBarProperties({
        statusBarColor: '#' + (background >>> 0).toString(16).padStart(8, '0'),
        statusBarContentColor: '#' + (foreground >>> 0).toString(16).padStart(8, '0'),
        enableStatusBarAnimation: false
      }).catch((error: Error) => Logger.error('StatusBarAppearance', error));
    } catch (error) { Logger.error('StatusBarAppearance', error as Error); }
  }

  static initialize(context: common.UIAbilityContext): void {
    AppServices.instance = new AppServices(context);
  }

  static get(): AppServices {
    if (!AppServices.instance) throw new Error('应用尚未初始化。');
    return AppServices.instance;
  }
}
