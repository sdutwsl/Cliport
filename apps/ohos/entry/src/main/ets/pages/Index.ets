import { abilityAccessCtrl, common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { invoke } from 'libcliport.so';

interface Config {
  dir: string;
  name: string;
  platform: string;
  text_only: boolean;
}

interface Command {
  op: string;
  config?: Config;
  id?: string;
  code?: string;
  text?: string;
  paused?: boolean;
  address?: string;
}

interface Device {
  name: string;
  platform: string;
  id: string;
  online?: boolean;
  code?: string;
  approved?: boolean;
}

interface Status {
  name: string;
  id: string;
  addresses: string[];
  port: number;
  discovered: Device[];
  trusted: Device[];
  pending: Device[];
  paused: boolean;
  mdns: boolean;
  warning?: string;
  sent: number;
  received: number;
}

interface Content {
  origin: string;
  clock: number;
  text?: string;
}

interface Receipt {
  delivered: number;
}

interface Reply<T> {
  result: T;
  error?: string;
}

async function rpc<T>(command: Command): Promise<T> {
  const reply = JSON.parse(await invoke(JSON.stringify(command))) as Reply<T>;
  if (reply.error) {
    throw new Error(reply.error);
  }
  return reply.result;
}

@Entry
@Component
struct Index {
  @StorageLink('active') active: boolean = true;
  @State status: Status | undefined = undefined;
  @State caption: string = '正在启动…';
  @State autoShare: boolean = false;
  @State peerId: string = '';
  @State address: string = '';
  @State outgoing: string = '';
  private board: pasteboard.SystemPasteboard = pasteboard.getSystemPasteboard();
  private timer: number = -1;
  private refreshing: boolean = false;
  private applied: string = '';
  private previous: string = '';
  private listening: boolean = false;

  aboutToAppear(): void {
    this.start();
  }

  aboutToDisappear(): void {
    clearInterval(this.timer);
    this.stopListening();
  }

  private async start(): Promise<void> {
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      this.status = await rpc<Status>({ op: 'start', config: {
        dir: ctx.filesDir + '/cliport', name: 'HarmonyOS · Cliport', platform: 'HarmonyOS NEXT', text_only: true
      } });
      this.caption = '请在两台设备上核对配对码';
      clearInterval(this.timer);
      this.timer = setInterval(() => { this.refresh(); }, 900);
    } catch (e) {
      this.caption = '启动失败 ' + (e as Error).message;
    }
  }

  private async refresh(): Promise<void> {
    if (this.refreshing || !this.active) {
      return;
    }
    this.refreshing = true;
    try {
      const current = await rpc<Status>({ op: 'status' });
      this.status = current;
      if (current.paused || !this.active) {
        return;
      }
      const clip = await rpc<Content | null>({ op: 'read' });
      if (clip && clip.text && clip.origin !== current.id && this.active) {
        const stamp = clip.origin + '/' + clip.clock.toString();
        if (stamp !== this.applied) {
          this.previous = clip.text;
          await this.board.setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, clip.text));
          this.applied = stamp;
          this.caption = '已写入本机剪贴板';
        }
      }
    } catch (e) {
      this.caption = (e as Error).message;
    } finally {
      this.refreshing = false;
    }
  }

  private async action(cmd: Command): Promise<void> {
    try {
      const receipt = await rpc<Receipt>(cmd);
      if (cmd.op === 'send') {
        this.caption = '已送达 ' + receipt.delivered.toString() + ' 台设备';
        this.outgoing = '';
      } else {
        this.caption = cmd.op === 'pair' ? '连接中，请核对双方配对码' : '操作已提交';
      }
      await this.refresh();
    } catch (e) {
      this.caption = (e as Error).message;
    }
  }

  private onCopy = (): void => {
    if (this.autoShare && this.active && !this.status?.paused) {
      this.readBoard(false);
    }
  };

  private stopListening(): void {
    this.autoShare = false;
    if (this.listening) {
      try {
        this.board.off('update', this.onCopy);
      } catch (e) {
        this.caption = '无法停止剪贴板监听';
      }
      this.listening = false;
    }
  }

  private async readBoard(force: boolean): Promise<void> {
    try {
      const text = (await this.board.getData()).getPrimaryText();
      if (text && (force || (this.autoShare && text !== this.previous)) && this.active) {
        this.previous = text;
        await this.action({ op: 'send', text: text });
      }
    } catch (e) {
      this.caption = '读取失败，请使用下方输入框粘贴文本';
    }
  }

  private async enable(auto: boolean): Promise<void> {
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const grant = await abilityAccessCtrl.createAtManager().requestPermissionsFromUser(
        context, ['ohos.permission.READ_PASTEBOARD']);
      if (grant.authResults[0] !== 0) {
        this.caption = '未授权读取，仍可手动输入文本';
        return;
      }
      if (auto) {
        this.board.on('update', this.onCopy);
        this.listening = true;
        this.autoShare = true;
        this.caption = '已开启前台文本监听';
      } else {
        await this.readBoard(true);
      }
    } catch (e) {
      this.caption = (e as Error).message;
    }
  }

  @Builder
  device(item: Device, kind: string) {
    Column({ space: 8 }) {
      Row({ space: 12 }) {
        Column({ space: 3 }) {
          Text(item.name).fontWeight(FontWeight.Medium).fontSize(18).fontColor('#123D39')
          Text(item.platform + ' · ' + item.id.substring(0, 12)).fontSize(13).fontColor('#586F6B')
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        if (kind === 'found') {
          Button('配对').backgroundColor('#006F61').onClick(() => this.action({ op: 'pair', id: item.id }))
        } else if (kind === 'trusted') {
          Text(item.online ? '已连接' : '离线').fontColor('#006F61')
          Button('撤销').backgroundColor('#FBE7E3').fontColor('#973D31')
            .onClick(() => this.action({ op: 'revoke', id: item.id }))
        }
      }.width('100%')
      if (kind === 'pending') {
        Text('核对两端的配对码').fontSize(14)
        Text(item.code).fontSize(32).letterSpacing(6).fontWeight(FontWeight.Bold)
        Row({ space: 16 }) {
          Button('拒绝').backgroundColor('#FBE7E3').fontColor('#973D31')
            .onClick(() => this.action({ op: 'reject', id: item.id }))
          Button(item.approved ? '等待对方确认' : '一致，允许配对').enabled(!item.approved)
            .backgroundColor('#006F61').onClick(() => this.action({ op: 'approve', id: item.id, code: item.code }))
        }
      }
    }.padding(18).backgroundColor('#FFFFFF').borderRadius(16).width('100%')
  }

  build() {
    Scroll() {
      Column({ space: 16 }) {
        Row({ space: 10 }) {
          Image($r('app.media.mark')).width(44).height(44)
          Text('Cliport').fontSize(28).fontWeight(FontWeight.Bold).fontColor('#083E3D').layoutWeight(1)
          if (this.status) {
            Button(this.status.paused ? '继续同步' : '暂停同步').backgroundColor('#006F61')
              .onClick(() => this.action({ op: 'pause', paused: !this.status?.paused }))
          }
        }.width('100%')
        if (this.status) {
          Column({ space: 9 }) {
            Text(this.status.paused ? '同步已暂停' : '局域网 · 加密同步').fontSize(20).fontColor(Color.White)
            Text('已发送 ' + this.status.sent + '    已接收 ' + this.status.received).fontColor('#BBF4DE')
            Text(this.status.id).fontColor('#E0F5EB').fontSize(13).copyOption(CopyOptions.LocalDevice)
            Text(this.status.addresses.join('  ') || ('UDP ' + this.status.port.toString()))
              .fontColor('#BBF4DE').fontSize(13)
          }.width('100%').alignItems(HorizontalAlign.Start).backgroundColor('#083E3D').borderRadius(20).padding(20)
          Text(this.caption).fontSize(14).fontColor('#365A54')
          if (this.status.warning) {
            Text(this.status.warning).fontSize(14).fontColor('#9B432F')
          }
          ForEach(this.status.pending, (item: Device) => { this.device(item, 'pending') })
          Text('配对设备').fontWeight(FontWeight.Bold).fontSize(20).fontColor('#123D39')
          ForEach(this.status.trusted, (item: Device) => { this.device(item, 'trusted') })
          ForEach(this.status.discovered, (item: Device) => { this.device(item, 'found') })
          if (!this.status.trusted.length && !this.status.discovered.length) {
            Text('没有发现设备。请检查双方是否在同一局域网，或输入公钥和地址。').fontSize(14).fontColor('#586F6B')
          }
          TextInput({ placeholder: '对端完整公钥', text: this.peerId }).onChange((v: string) => this.peerId = v)
          TextInput({ placeholder: 'IPv4:端口', text: this.address }).onChange((v: string) => this.address = v)
          Button('手动配对').enabled(this.peerId.length === 64 && this.address.length > 0)
            .backgroundColor('#006F61').onClick(() => this.action({ op: 'pair', id: this.peerId, address: this.address }))
          Divider()
          Row() {
            Text('前台自动发送新复制的文本').layoutWeight(1).fontColor('#123D39')
            Toggle({ type: ToggleType.Switch, isOn: this.autoShare }).selectedColor('#006F61')
              .onChange((checked: boolean) => {
                if (checked) { this.enable(true); } else { this.stopListening(); }
              })
          }.width('100%')
          Button('发送当前剪贴板').backgroundColor('#D7F3E9').fontColor('#083E3D').onClick(() => this.enable(false))
          TextArea({ placeholder: '或直接粘贴要发送的文本', text: this.outgoing }).onChange((v: string) => this.outgoing = v)
          Button('发送文本').backgroundColor('#006F61').enabled(this.outgoing.length > 0 && !this.status.paused)
            .onClick(() => this.action({ op: 'send', text: this.outgoing }))
        } else {
          Text(this.caption)
          Button('重试').onClick(() => this.start())
        }
      }.width('100%').constraintSize({ maxWidth: 720 }).padding(24).alignItems(HorizontalAlign.Start)
    }.width('100%').height('100%').backgroundColor('#F2F6F4')
  }
}
