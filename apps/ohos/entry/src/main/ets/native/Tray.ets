import { common } from '@kit.AbilityKit';
import { deviceInfo, emitter } from '@kit.BasicServicesKit';
import { statusBarManager } from '@kit.DeskTopExtensionKit';
import { image } from '@kit.ImageKit';
import { invoke } from 'libcliport.so';

interface MenuEvent {
  menuCode?: string;
}

interface PauseState {
  paused: boolean;
}

interface StatusReply {
  result?: PauseState;
}

export class Tray {
  private ctx: common.UIAbilityContext;
  private registered: boolean = false;
  private disposed: boolean = false;

  constructor(ctx: common.UIAbilityContext) {
    this.ctx = ctx;
  }

  private open = (): void => {
    this.ctx.startAbility({ bundleName: this.ctx.abilityInfo.bundleName, abilityName: this.ctx.abilityInfo.name })
      .catch(() => console.warn('Cannot restore the main window'));
  };

  private menu = (event: emitter.EventData): void => {
    const payload = event.data as MenuEvent | undefined;
    const code = payload?.menuCode;
    if (code === 'pause') {
      this.togglePause().catch(() => console.warn('Cannot change sync state'));
    } else if (code === 'quit') {
      this.quit().catch(() => console.warn('Cannot exit Cliport'));
    } else {
      this.open();
    }
  };

  private async togglePause(): Promise<void> {
    const state = JSON.parse(await invoke('{"op":"status"}')) as StatusReply;
    if (state.result) {
      await invoke(state.result.paused ? '{"op":"pause","paused":false}' : '{"op":"pause","paused":true}');
    }
  }

  private async quit(): Promise<void> {
    AppStorage.setOrCreate('minimizeOnClose', false);
    await invoke('{"op":"stop"}');
    await this.ctx.terminateSelf();
  }

  private async icon(resource: Resource): Promise<image.PixelMap> {
    const data = await this.ctx.resourceManager.getMediaContent(resource.id);
    const source = image.createImageSource(data.buffer as ArrayBuffer);
    try {
      return await source.createPixelMap({ desiredSize: { width: 48, height: 48 } });
    } finally {
      await source.release();
    }
  }

  async install(): Promise<void> {
    if (deviceInfo.sdkApiVersion < 14 || !canIUse('SystemCapability.PCService.StatusBarManager')) {
      return;
    }
    const white = await this.icon($r('app.media.tray_light'));
    const black = await this.icon($r('app.media.tray_dark'));
    if (this.disposed) {
      return;
    }
    statusBarManager.on('statusBarIconClick', this.open);
    statusBarManager.on('rightMenuClick', this.menu);
    this.registered = true;
    const item: statusBarManager.StatusBarItem = {
      icons: { white: white, black: black },
      quickOperation: { title: 'Cliport', abilityName: '', height: 120 },
      statusBarGroupMenu: [[
        { title: '显示 Cliport', menuAction: { abilityName: 'EntryAbility' } },
        { title: '暂停 / 继续同步', menuAction: { abilityName: 'EntryAbility', notifyOnly: true, menuCode: 'pause' } },
        { title: '停止同步并退出', menuAction: { abilityName: 'EntryAbility', notifyOnly: true, menuCode: 'quit' } }
      ]]
    };
    statusBarManager.addToStatusBar(this.ctx, item, (error) => {
      if (!this.disposed) {
        AppStorage.setOrCreate('trayAvailable', !error);
      }
    });
  }

  dispose(): void {
    this.disposed = true;
    if (this.registered && deviceInfo.sdkApiVersion >= 14 && canIUse('SystemCapability.PCService.StatusBarManager')) {
      try {
        statusBarManager.off('statusBarIconClick', this.open);
        statusBarManager.off('rightMenuClick', this.menu);
        statusBarManager.removeFromStatusBar(this.ctx);
      } catch (e) {
        console.warn('Cannot remove Cliport from the status bar');
      }
      this.registered = false;
    }
    AppStorage.setOrCreate('trayAvailable', false);
  }
}
