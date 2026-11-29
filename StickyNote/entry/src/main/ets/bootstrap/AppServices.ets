import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { NoteRepository, RdbSnapshotStore, SettingsStore } from 'core.data';
import { SyncSession } from 'core.sync';

// Entry is the composition root. Feature modules never look up a global Context.
export class AppServices {
  private static instance?: AppServices;
  readonly notes: NoteRepository;
  readonly settings: SettingsStore;
  readonly sync: SyncSession = new SyncSession();
  private context: common.UIAbilityContext;

  private constructor(context: common.UIAbilityContext) {
    this.context = context;
    this.notes = new NoteRepository(new RdbSnapshotStore(context));
    this.settings = new SettingsStore(context);
  }

  applyTheme(theme: string): void {
    const mode = theme === 'dark' ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK
      : theme === 'light' ? ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT : ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
    try { this.context.getApplicationContext().setColorMode(mode); }
    catch (error) { throw new Error('无法应用主题，请重试。'); }
  }

  static initialize(context: common.UIAbilityContext): void {
    AppServices.instance = new AppServices(context);
  }

  static get(): AppServices {
    if (!AppServices.instance) throw new Error('应用尚未初始化。');
    return AppServices.instance;
  }
}
