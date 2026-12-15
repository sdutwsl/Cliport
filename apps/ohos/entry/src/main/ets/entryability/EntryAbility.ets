import { UIAbility } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { window } from '@kit.ArkUI';
import { invoke } from 'libcliport.so';
import { Tray } from '../native/Tray';

export default class EntryAbility extends UIAbility {
  private tray?: Tray;

  onWindowStageCreate(stage: window.WindowStage): void {
    AppStorage.setOrCreate('visible', true);
    AppStorage.setOrCreate('minimizeOnClose', true);
    AppStorage.setOrCreate('canMinimize', false);
    try {
      stage.on('windowStageEvent', (event: window.WindowStageEventType) => {
        if (event === window.WindowStageEventType.HIDDEN || event === window.WindowStageEventType.SHOWN) {
          AppStorage.setOrCreate('visible', event === window.WindowStageEventType.SHOWN);
        }
      });
      if (deviceInfo.sdkApiVersion >= 14 &&
          (deviceInfo.deviceType === '2in1' || canIUse('SystemCapability.PCService.StatusBarManager'))) {
        const main = stage.getMainWindowSync();
        stage.on('windowStageClose', (): boolean => {
          if (!AppStorage.get<boolean>('minimizeOnClose')) {
            return false;
          }
          main.minimize().catch(() => {
            AppStorage.setOrCreate('minimizeOnClose', false);
            this.context.moveAbilityToBackground().catch(() => console.warn('Cannot minimize Cliport'));
          });
          return true;
        });
        AppStorage.setOrCreate('canMinimize', true);
        if (canIUse('SystemCapability.PCService.StatusBarManager')) {
          this.tray = new Tray(this.context);
          this.tray.install().catch(() => console.warn('Status bar unavailable'));
        }
      }
    } catch (e) {
      console.warn('Window close interception unavailable');
    }
    stage.loadContent('pages/Index').catch(() => console.error('Cannot load Cliport'));
  }

  onWindowStageDestroy(): void {
    this.tray?.dispose();
  }

  onDestroy(): void {
    invoke('{"op":"stop"}').catch(() => console.warn('Cannot stop sync'));
  }

  onForeground(): void {
    AppStorage.setOrCreate('active', true);
  }

  onBackground(): void {
    AppStorage.setOrCreate('active', false);
  }
}
