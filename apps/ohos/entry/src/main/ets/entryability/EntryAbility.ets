import { UIAbility } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';

export default class EntryAbility extends UIAbility {
  onWindowStageCreate(stage: window.WindowStage): void {
    try {
      stage.loadContent('pages/Index').catch(() => console.error('Cannot load Cliport'));
    } catch (e) {
      console.error('Cannot initialize Cliport');
    }
  }

  onForeground(): void {
    AppStorage.setOrCreate('active', true);
  }

  onBackground(): void {
    AppStorage.setOrCreate('active', false);
  }
}
