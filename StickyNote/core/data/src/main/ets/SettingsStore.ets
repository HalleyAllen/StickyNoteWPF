import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { Logger } from 'common.util';

export class SettingsStore {
  private context: common.UIAbilityContext;
  constructor(context: common.UIAbilityContext) { this.context = context; }

  async theme(): Promise<string> {
    try {
      const store = await preferences.getPreferences(this.context, { name: 'settings' });
      const value = await store.get('theme', 'dark');
      return value === 'light' || value === 'dark' ? value : 'system';
    } catch (error) { Logger.error('SettingsRead', error as Error); throw new Error('无法读取设置，请重试。'); }
  }

  async setTheme(theme: string): Promise<void> {
    if (!['system', 'light', 'dark'].includes(theme)) throw new Error('主题无效。');
    try {
      const store = await preferences.getPreferences(this.context, { name: 'settings' });
      await store.put('theme', theme); await store.flush();
    } catch (error) { Logger.error('SettingsWrite', error as Error); throw new Error('设置保存失败，请重试。'); }
  }
}
