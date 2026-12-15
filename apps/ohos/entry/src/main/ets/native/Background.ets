import { common, wantAgent } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { notificationManager } from '@kit.NotificationKit';

export async function requestNotices(ctx: common.UIAbilityContext): Promise<void> {
  if (!await notificationManager.isNotificationEnabled()) {
    await notificationManager.requestEnableNotification(ctx);
  }
}

// One continuous task only while an active, trusted device is connected.
// System cancellation is final until another explicit user action.
export class BackgroundConnection {
  running: boolean = false;
  suspended: boolean = false;
  private busy: boolean = false;
  private blocked: boolean = false;
  private disposed: boolean = false;
  private watching: boolean = false;
  private taskId: number = -1;
  private ctx: common.UIAbilityContext;
  private report: (message: string) => void;

  constructor(ctx: common.UIAbilityContext, report: (message: string) => void) {
    this.ctx = ctx;
    this.report = report;
    if (deviceInfo.sdkApiVersion >= 15) {
      try {
        backgroundTaskManager.on('continuousTaskCancel', this.cancelled);
        this.watching = true;
        if (deviceInfo.sdkApiVersion >= 20) {
          backgroundTaskManager.on('continuousTaskSuspend', this.onSuspend);
          backgroundTaskManager.on('continuousTaskActive', this.onActive);
        }
      } catch (e) {
        this.report('系统不支持监听后台任务变化');
      }
    }
  }

  private onSuspend = (info: backgroundTaskManager.ContinuousTaskSuspendInfo): void => {
    if (deviceInfo.sdkApiVersion >= 20 && this.running && !this.disposed &&
        (this.taskId < 0 || info.continuousTaskId === this.taskId)) {
      this.suspended = true;
      this.report('系统已暂时挂起后台连接');
    }
  };

  private onActive = (info: backgroundTaskManager.ContinuousTaskActiveInfo): void => {
    if (deviceInfo.sdkApiVersion >= 20 && this.running && !this.disposed &&
        (this.taskId < 0 || info.id === this.taskId)) {
      this.suspended = false;
      this.report('后台设备连接已恢复');
    }
  };

  private cancelled = (info: backgroundTaskManager.ContinuousTaskCancelInfo): void => {
    if (deviceInfo.sdkApiVersion < 15 || this.disposed || !this.running ||
        (this.taskId >= 0 && this.taskId !== info.id)) {
      return;
    }
    this.running = false;
    this.blocked = true;
    this.report('后台连接已被取消，原因码 ' + info.reason.toString() + '。需要时请重新保存设置。');
  };

  retry(): void {
    this.blocked = false;
  }

  async update(enabled: boolean, connected: boolean, visible: boolean): Promise<void> {
    if (this.disposed || this.busy || this.blocked) {
      return;
    }
    this.busy = true;
    try {
      if (!enabled || !connected) {
        await this.stop();
        this.report(enabled ? '等待已配对设备连接后申请后台运行' : '未开启后台连接');
        return;
      }
      if (this.running || !visible) {
        return;
      }
      const agent = await wantAgent.getWantAgent({
        wants: [{ bundleName: this.ctx.abilityInfo.bundleName, abilityName: this.ctx.abilityInfo.name }],
        operationType: wantAgent.OperationType.START_ABILITY,
        requestCode: 1,
        wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      });
      if (this.disposed) {
        return;
      }
      const task = await backgroundTaskManager.startBackgroundRunning(
        this.ctx, ['multiDeviceConnection'], agent);
      this.taskId = task.continuousTaskId ?? -1;
      this.running = true;
      this.suspended = false;
      if (this.disposed) {
        await this.stop();
        return;
      }
      this.report('后台设备连接已启动，可通过系统通知返回');
    } catch (e) {
      this.blocked = true;
      this.report('后台任务未能切换，请检查通知权限和系统限制。' + (e as Error).message);
    } finally {
      this.busy = false;
    }
  }

  async stop(): Promise<void> {
    if (this.running) {
      this.running = false;
      try {
        await backgroundTaskManager.stopBackgroundRunning(this.ctx);
      } catch (e) {
        this.running = true;
        throw new Error((e as Error).message);
      }
    }
  }

  async dispose(): Promise<void> {
    this.disposed = true;
    if (this.watching) {
      try {
        backgroundTaskManager.off('continuousTaskCancel', this.cancelled);
        if (deviceInfo.sdkApiVersion >= 20) {
          backgroundTaskManager.off('continuousTaskSuspend', this.onSuspend);
          backgroundTaskManager.off('continuousTaskActive', this.onActive);
        }
      } catch (e) {
        console.warn('Cannot unregister task listener');
      }
    }
    await this.stop();
  }
}
