import { AbilityConstant, Configuration, UIAbility, Want, errorManager } from '@kit.AbilityKit';
import { Logger } from 'common.util';
import { window } from '@kit.ArkUI';
import { AppServices } from '../bootstrap/AppServices';

export default class EntryAbility extends UIAbility {
  private rejectionObserver: errorManager.GlobalObserver = (error: errorManager.GlobalError): void => {
    Logger.error('UnhandledRejection', error);
  };
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    AppServices.initialize(this.context);
    Logger.info('Ability', 'created');
    try { errorManager.on('globalUnhandledRejectionDetected', this.rejectionObserver); }
    catch (error) { Logger.error('ObserveRejections', error as Error); }
  }

  onDestroy(): void {
    AppServices.get().peer.disconnect();
    Logger.info('Ability', 'destroyed');
    try { errorManager.off('globalUnhandledRejectionDetected', this.rejectionObserver); }
    catch (error) { Logger.error('RemoveRejectionObserver', error as Error); }
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    Logger.info('Ability', 'window_created');
    this.loadWindow(windowStage).catch((error: Error) => Logger.error('PrepareWindow', error));
  }

  private async loadWindow(windowStage: window.WindowStage): Promise<void> {
    const services = AppServices.get();
    try { services.applyTheme(await services.settings.theme()); }
    catch (error) { Logger.error('InitialTheme', error as Error); }
    try { services.bindWindow(windowStage.getMainWindowSync()); }
    catch (error) { Logger.error('BindMainWindow', error as Error); }
    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        Logger.error('LoadContent', err);
        return;
      }
      Logger.info('LoadContent', 'success');
    });

  }

  onConfigurationUpdate(configuration: Configuration): void {
    AppServices.get().refreshSystemBars();
  }

  onWindowStageDestroy(): void {
    AppServices.get().bindWindow(undefined);
    // Main window is destroyed, release UI related resources
    Logger.info('Ability', 'window_destroyed');
  }

  onForeground(): void {
    AppServices.get().peer.setForeground(true);
    // Ability has brought to foreground
    Logger.info('Ability', 'foreground');
  }

  onBackground(): void {
    AppServices.get().peer.setForeground(false);
    // Ability has back to background
    Logger.info('Ability', 'background');
  }
}
