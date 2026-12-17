import { abilityAccessCtrl, common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { invoke } from 'libcliport.so';
import { BackgroundConnection, requestNotices } from '../native/Background';
import { Options, loadOptions, saveOptions } from '../native/Preferences';
import { InboxFile, receiveData, receiveImage, sendSelected, exportFile } from '../native/Media';

interface Config {
  dir: string;
  name: string;
  platform: string;
  text_only: boolean;
  mdns: boolean;
  relay?: string;
  receive_files: boolean;
  history: boolean;
}

interface Command {
  op: string;
  config?: Config;
  id?: string;
  code?: string;
  text?: string;
  paused?: boolean;
  online?: number;
  address?: string;
  html?: string;
  path?: string;
  revision?: string;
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
  relay?: string;
  relay_connected: boolean;
  text_only: boolean;
  receive_files: boolean;
  history: boolean;
  revision?: string;
  warning?: string;
  sent: number;
  received: number;
}

interface Content {
  origin: string;
  clock: number;
  mime?: string;
  html?: string;
  file?: string;
  text?: string;
}

interface Entry {
  time: number;
  text: string;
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
  @StorageLink('active') @Watch('visibilityChanged') active: boolean = true;
  @StorageLink('visible') @Watch('visibilityChanged') visible: boolean = true;
  @StorageLink('canMinimize') canMinimize: boolean = false;
  @StorageLink('trayAvailable') trayAvailable: boolean = false;
  @State minimizeOnClose: boolean = true;
  @State keepConnected: boolean = false;
  @State backgroundText: boolean = false;
  @State backgroundStatus: string = '未开启后台连接';
  private keepAlive?: BackgroundConnection;
  private saved: Options = new Options();
  private attached: boolean = false;
  private waiting: boolean = false;
  private retryTimer: number = -1;
  @State status: Status | undefined = undefined;
  @State caption: string = '正在启动…';
  @State autoShare: boolean = false;
  @State peerId: string = '';
  @State address: string = '';
  @State outgoing: string = '';
  @State showOptions: boolean = false;
  @State changing: boolean = false;
  @State choosing: boolean = false;
  @State name: string = '';
  @State mdns: boolean = true;
  @State relay: string = '';
  @State rich: boolean = false;
  @State files: boolean = false;
  @State history: boolean = false;
  @State inbox: InboxFile[] = [];
  @State recent: Entry[] = [];
  private board: pasteboard.SystemPasteboard = pasteboard.getSystemPasteboard();
  private timer: number = -1;
  private refreshing: boolean = false;
  private applied: string = '';
  private previous: string = '';
  private listening: boolean = false;

  aboutToAppear(): void {
    this.attached = true;
    this.keepAlive = new BackgroundConnection(this.context(), (message: string) => {
      if (this.backgroundStatus !== message) {
        this.backgroundStatus = message;
      }
    });
    this.start();
  }

  aboutToDisappear(): void {
    this.attached = false;
    this.keepAlive?.dispose().catch(() => console.warn('Cannot release background task'));
    clearInterval(this.timer);
    clearTimeout(this.retryTimer);
    this.stopListening();
  }

  private visibilityChanged(): void {
    clearInterval(this.timer);
    clearTimeout(this.retryTimer);
    if (!this.attached || !this.status) {
      return;
    }
    if (this.active && this.visible) {
      this.timer = setInterval(() => { this.refresh(); }, 900);
      this.refresh();
    } else {
      this.watchBackground();
    }
  }

  private async watchBackground(): Promise<void> {
    const previous = this.status;
    if (this.waiting || this.refreshing || this.changing || !this.attached ||
        !previous || (this.active && this.visible) || !this.keepAlive?.running) {
      return;
    }
    // Keep at most one native wait in flight. A foreground transition can
    // refresh independently and does not have to wait for the next message.
    this.waiting = true;
    try {
      const online = previous.trusted.filter((peer: Device) => peer.online === true).length;
      await rpc<Status>({
        op: 'wait_for_change', revision: previous.revision, paused: previous.paused, online: online
      });
    } catch (e) {
      if (this.attached && (!this.active || !this.visible) && this.keepAlive?.running) {
        this.retryTimer = setTimeout(() => { this.refresh(); }, 3500);
      }
      return;
    } finally {
      this.waiting = false;
    }
    if (this.attached && (!this.active || !this.visible) && this.keepAlive?.running) {
      this.refresh();
    }
  }

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private applyBackground(options: Options): void {
    this.saved = options;
    this.keepConnected = options.background;
    this.backgroundText = options.backgroundText;
    this.minimizeOnClose = options.minimizeOnClose;
    AppStorage.setOrCreate('minimizeOnClose', options.minimizeOnClose);
    this.keepAlive?.retry();
  }

  private async exitApp(): Promise<void> {
    if (this.changing) {
      return;
    }
    this.changing = true;
    try {
      this.stopListening();
      await this.keepAlive?.stop();
      await rpc<Receipt>({ op: 'stop' });
      AppStorage.setOrCreate('minimizeOnClose', false);
      await this.context().terminateSelf();
    } catch (e) {
      this.caption = '无法退出，请重试。' + (e as Error).message;
      this.changing = false;
    }
  }

  private async launch(options: Options): Promise<void> {
    const config: Config = {
      dir: this.context().filesDir + '/cliport', name: options.name, platform: 'HarmonyOS NEXT',
      text_only: !options.rich, mdns: options.mdns, receive_files: options.rich && options.receiveFiles,
      history: options.history
    };
    if (options.relay) {
      config.relay = options.relay;
    }
    this.status = await rpc<Status>({ op: 'start', config: config });
    this.name = options.name;
    this.relay = options.relay;
    this.mdns = options.mdns;
    this.rich = options.rich;
    this.files = options.receiveFiles;
    this.history = options.history;
    this.applyBackground(options);
    this.applied = '';
    this.previous = '';
    this.inbox = [];
    this.recent = [];
    this.visibilityChanged();
  }

  private async start(): Promise<void> {
    try {
      await this.launch(await loadOptions(this.context()));
      this.caption = '请在两台设备上核对配对码';
    } catch (e) {
      this.caption = '启动失败 ' + (e as Error).message;
    }
  }

  private async applySettings(): Promise<void> {
    if (this.changing || this.choosing) {
      return;
    }
    const options = new Options();
    options.name = this.name.trim();
    options.relay = this.relay.trim();
    options.mdns = this.mdns;
    options.rich = this.rich;
    options.receiveFiles = this.rich && this.files;
    options.history = this.history;
    options.background = this.keepConnected;
    options.backgroundText = this.backgroundText;
    options.minimizeOnClose = this.minimizeOnClose;
    if (!options.name || (options.relay && !options.relay.startsWith('https://'))) {
      this.caption = '请填写设备名。中继应为 HTTPS 地址或留空。';
      return;
    }
    this.changing = true;
    if (options.background && !this.saved.background) {
      try {
        await requestNotices(this.context());
      } catch (e) {
        this.caption = '请允许后台任务通知后再试。' + (e as Error).message;
        this.changing = false;
        return;
      }
    }
    if (this.saved.name === options.name && this.saved.mdns === options.mdns &&
        this.saved.relay === options.relay && this.saved.rich === options.rich &&
        this.saved.receiveFiles === options.receiveFiles && this.saved.history === options.history) {
      try {
        await saveOptions(this.context(), options);
        this.applyBackground(options);
        this.showOptions = false;
        this.caption = '已保存后台设置';
      } catch (e) {
        this.caption = (e as Error).message;
      } finally {
        this.changing = false;
      }
      await this.refresh();
      return;
    }
    this.stopListening();
    clearInterval(this.timer);
    clearTimeout(this.retryTimer);
    try {
      await this.keepAlive?.stop();
      await rpc<Receipt>({ op: 'stop' });
      await this.launch(options);
      await saveOptions(this.context(), options);
      this.showOptions = false;
      this.caption = '已更新设置，可重新开启前台监听';
    } catch (e) {
      const error = (e as Error).message;
      try {
        await rpc<Receipt>({ op: 'stop' });
      } catch (stopError) {
        this.caption = '停止服务失败，请重试';
        return;
      }
      await this.start();
      this.caption = '未保存，请检查设置。' + error;
    } finally {
      this.changing = false;
    }
  }

  private async selectFile(asImage: boolean): Promise<void> {
    this.choosing = true;
    try {
      await sendSelected(this.context(), asImage, async (path: string): Promise<void> => {
        this.caption = '正在发送…';
        await this.action({ op: asImage ? 'send_image' : 'send_file', path: path });
      });
    } catch (e) {
      this.caption = '发送失败 ' + (e as Error).message;
    } finally {
      this.choosing = false;
    }
  }

  private async save(file: InboxFile): Promise<void> {
    try {
      if (await exportFile(this.context(), file)) {
        this.caption = '已另存文件';
      }
    } catch (e) {
      this.caption = '保存失败 ' + (e as Error).message;
    }
  }

  private async loadList(history: boolean): Promise<void> {
    try {
      if (history) {
        this.recent = await rpc<Entry[]>({ op: 'history' });
      } else {
        this.inbox = await rpc<InboxFile[]>({ op: 'inbox' });
      }
    } catch (e) {
      this.caption = (e as Error).message;
    }
  }

  private async refresh(): Promise<void> {
    if (this.refreshing || this.changing || !this.attached) {
      return;
    }
    if ((!this.active || !this.visible) && !this.keepAlive?.running) {
      return;
    }
    this.refreshing = true;
    try {
      const current = await rpc<Status>({ op: 'status' });
      if (this.changing || !this.attached) {
        return;
      }
      this.status = current;
      const connected = !current.paused && current.trusted.some((device: Device) => device.online === true);
      await this.keepAlive?.update(this.saved.background, connected, this.active && this.visible);
      if (current.paused || this.changing || !this.attached) {
        return;
      }
      const allowBackgroundText = this.saved.background && this.saved.backgroundText && !!this.keepAlive?.running && !this.keepAlive?.suspended;
      if ((!this.active || !this.visible) && !allowBackgroundText) {
        return;
      }
      if (!current.revision || this.applied === current.revision || current.revision.startsWith(current.id + '/')) {
        return;
      }
      const clip = await rpc<Content | null>({ op: 'read' });
      if (!clip || clip.origin === current.id || this.changing || !this.attached) {
        return;
      }
      if (!this.active || !this.visible) {
        if (!allowBackgroundText || !clip.text || !this.keepAlive?.running || this.keepAlive?.suspended) {
          return;
        }
        this.previous = clip.text;
        await receiveData(this.board, pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, clip.text));
        this.applied = clip.origin + '/' + clip.clock.toString();
        return;
      }
      const stamp = clip.origin + '/' + clip.clock.toString();
      if (clip.file) {
        await this.loadList(false);
        this.caption = '已收到文件，可从本机收件箱另存';
      } else if (clip.mime === 'image/png' && !current.text_only) {
        const encoded = await rpc<string>({ op: 'read_image', revision: stamp });
        await receiveImage(this.board, encoded, () => this.active && this.visible && !this.changing && !this.status?.paused);
        this.caption = '已写入图片';
      } else if (clip.text || clip.html) {
        this.previous = clip.text || '';
        const data = clip.html ? pasteboard.createData(pasteboard.MIMETYPE_TEXT_HTML, clip.html)
          : pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.previous);
        if (clip.html && clip.text) {
          data.addRecord(pasteboard.MIMETYPE_TEXT_PLAIN, clip.text);
        }
        await receiveData(this.board, data);
        this.caption = '已写入本机剪贴板';
      }
      this.applied = stamp;
    } catch (e) {
      this.caption = (e as Error).message;
    } finally {
      this.refreshing = false;
      this.watchBackground();
    }
  }

  private async action(cmd: Command): Promise<void> {
    try {
      const receipt = await rpc<Receipt>(cmd);
      if (cmd.op.startsWith('send')) {
        this.caption = '已送达 ' + receipt.delivered.toString() + ' 台设备';
        if (cmd.op === 'send' && receipt.delivered > 0 && cmd.text === this.outgoing) {
          this.outgoing = '';
        }
      } else if (cmd.op === 'clear_history') {
        this.recent = [];
        this.caption = '已清除本机历史';
      } else {
        this.caption = cmd.op === 'pair' ? '连接中，请核对双方配对码' : '操作已提交';
      }
      await this.refresh();
    } catch (e) {
      this.caption = (e as Error).message;
    }
  }

  private onCopy = (): void => {
    if (this.autoShare && this.active && this.visible && !this.status?.paused) {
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
      const data = await this.board.getData();
      if (!force && data.getProperty().tag === 'dev.sdutwsl.cliport') {
        return;
      }
      const html = !this.status?.text_only && data.hasType(pasteboard.MIMETYPE_TEXT_HTML) ? data.getPrimaryHtml() : '';
      const text = data.getPrimaryText() || (html ? data.getRecord(0).toPlainText() : '');
      if (text && (force || (this.autoShare && text !== this.previous)) && this.active && this.visible && !this.changing && !this.status?.paused) {
        this.previous = text;
        if (html) {
          await this.action({ op: 'send_html', text: text, html: html });
        } else {
          await this.action({ op: 'send', text: text });
        }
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
            .onClick(() => {
              this.getUIContext().showAlertDialog({ title: '撤销信任？', message: '将立即断开与 ' + item.name + ' 的连接。',
                primaryButton: { value: '取消', action: () => {} },
                secondaryButton: { value: '撤销', action: () => { this.action({ op: 'revoke', id: item.id }); } } });
            })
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

  @Builder
  setup() {
    Column({ space: 12 }) {
      Text('同步设置').fontWeight(FontWeight.Bold).fontSize(19).fontColor('#123D39')
      Text('后台运行').fontColor('#123D39').fontWeight(FontWeight.Bold)
      if (this.canMinimize) {
        Row() {
          Text('点 × 最小化并保留窗口').layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.minimizeOnClose }).selectedColor('#006F61')
            .onChange((v: boolean) => this.minimizeOnClose = v)
        }.width('100%')
        Text(this.trayAvailable ? '可从状态栏显示窗口、暂停同步或退出。' : '可从任务栏恢复窗口。')
          .fontColor('#586F6B').fontSize(13)
      }
      Row() {
        Text('后台保持设备连接').layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.keepConnected }).selectedColor('#006F61')
          .onChange((v: boolean) => this.keepConnected = v)
      }.width('100%')
      Text('连接可信设备时申请多设备互联长时任务。是否持续运行由系统决定。')
        .fontColor('#586F6B').fontSize(13)
      if (this.keepConnected) {
        Row() {
          Text('在后台写入收到的文本').layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.backgroundText }).selectedColor('#006F61')
            .onChange((v: boolean) => this.backgroundText = v)
        }.width('100%')
        Text('允许覆盖本机剪贴板。后台不会读取剪贴板，未允许写入时回到前台处理。')
          .fontColor('#586F6B').fontSize(13)
      }
      Divider()
      TextInput({ placeholder: '设备名称', text: this.name }).maxLength(30)
        .onChange((v: string) => this.name = v)
      Row() {
        Text('局域网自动发现').layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.mdns }).selectedColor('#006F61')
          .onChange((v: boolean) => this.mdns = v)
      }.width('100%')
      TextInput({ placeholder: '可选中继 https://relay.example.org', text: this.relay })
        .onChange((v: string) => this.relay = v)
      Row() {
        Text('允许图片、HTML 与文件发送').layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.rich }).selectedColor('#006F61')
          .onChange((v: boolean) => this.rich = v)
      }.width('100%')
      if (this.rich) {
        Row() {
          Text('允许接收文件并保存到收件箱').layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.files }).selectedColor('#006F61')
            .onChange((v: boolean) => this.files = v)
        }.width('100%')
      }
      Row() {
        Text('在本机明文保存最近 50 条短文本').layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.history }).selectedColor('#006F61')
          .onChange((v: boolean) => this.history = v)
      }.width('100%')
      Button('清除本机历史').backgroundColor('#FBE7E3').fontColor('#973D31').onClick(() => {
        this.getUIContext().showAlertDialog({ title: '清除本机历史？', message: '此操作无法恢复，收件箱文件会保留。',
          primaryButton: { value: '取消', action: () => {} },
          secondaryButton: { value: '清除', action: () => { this.action({ op: 'clear_history' }); } } });
      })
      Text('过滤器可能遗漏密码。复制敏感信息前请暂停同步。').fontColor('#586F6B').fontSize(13)
      Button('保存设置').backgroundColor('#006F61').enabled(!this.changing && !this.choosing)
        .onClick(() => this.applySettings())
      Button('停止同步并退出').backgroundColor('#FBE7E3').fontColor('#973D31')
        .enabled(!this.changing && !this.choosing).onClick(() => this.exitApp())
    }.padding(18).width('100%').backgroundColor(Color.White).borderRadius(16)
  }

  @Builder
  extras() {
    Row({ space: 8 }) {
      Button('发送 PNG').backgroundColor('#D7F3E9').fontColor('#083E3D')
        .enabled(!this.choosing && !this.status?.paused).onClick(() => this.selectFile(true))
      Button('发送单个文件').backgroundColor('#D7F3E9').fontColor('#083E3D')
        .enabled(!this.choosing && !this.status?.paused).onClick(() => this.selectFile(false))
    }
    Text('PNG 最大 12 MiB。单个文件最大 512 MiB，接收方需允许接收文件。').fontColor('#586F6B').fontSize(13)
    if (this.status?.receive_files) {
      Button('查看本机收件箱').backgroundColor('#006F61').onClick(() => this.loadList(false))
      ForEach(this.inbox, (file: InboxFile) => {
        Row({ space: 8 }) {
          Text(file.name).maxLines(2).layoutWeight(1).fontColor('#123D39')
          Button('另存').backgroundColor('#006F61').onClick(() => this.save(file))
        }.padding(12).backgroundColor(Color.White).width('100%').borderRadius(12)
      })
    }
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
            Text(this.status.paused ? '同步已暂停' : (!this.status.relay ? '局域网 · 加密同步' :
              (this.status.relay_connected ? '中继已连接 · 加密同步' : '正在连接中继'))).fontSize(20).fontColor(Color.White)
            Text('已发送 ' + this.status.sent + '    已接收 ' + this.status.received).fontColor('#BBF4DE')
            Text(this.status.id).fontColor('#E0F5EB').fontSize(13).copyOption(CopyOptions.LocalDevice)
            Text(this.status.addresses.join('  ') || ('UDP ' + this.status.port.toString()))
              .fontColor('#BBF4DE').fontSize(13)
          }.width('100%').alignItems(HorizontalAlign.Start).backgroundColor('#083E3D').borderRadius(20).padding(20)
          Text(this.caption).fontSize(14).fontColor('#365A54')
          Text(this.backgroundStatus).fontSize(13).fontColor('#586F6B')
          if (this.status.warning) {
            Text(this.status.warning).fontSize(14).fontColor('#9B432F')
          }
          Button(this.showOptions ? '收起设置' : '同步设置').backgroundColor('#D7F3E9').fontColor('#083E3D')
            .onClick(() => this.showOptions = !this.showOptions)
          if (this.showOptions) {
            this.setup()
          }
          ForEach(this.status.pending, (item: Device) => { this.device(item, 'pending') })
          Text('配对设备').fontWeight(FontWeight.Bold).fontSize(20).fontColor('#123D39')
          ForEach(this.status.trusted, (item: Device) => { this.device(item, 'trusted') })
          ForEach(this.status.discovered, (item: Device) => { this.device(item, 'found') })
          if (!this.status.trusted.length && !this.status.discovered.length) {
            Text('没有发现设备。请检查双方是否在同一局域网，或输入公钥和地址。').fontSize(14).fontColor('#586F6B')
          }
          TextInput({ placeholder: '对端完整公钥', text: this.peerId }).onChange((v: string) => this.peerId = v)
          TextInput({ placeholder: this.status.relay ? '同一中继下地址可留空' : 'IPv4:端口', text: this.address }).onChange((v: string) => this.address = v)
          Button('手动配对').enabled(this.peerId.trim().length === 64 && (this.address.trim().length > 0 || !!this.status.relay))
            .backgroundColor('#006F61').onClick(() => this.action({ op: 'pair', id: this.peerId.trim(), address: this.address.trim() || undefined }))
          Divider()
          Row() {
            Text('前台自动发送新复制的文本').layoutWeight(1).fontColor('#123D39')
            Toggle({ type: ToggleType.Switch, isOn: this.autoShare }).selectedColor('#006F61')
              .onChange((checked: boolean) => {
                if (checked) { this.enable(true); } else { this.stopListening(); }
              })
          }.width('100%')
          Button('发送当前剪贴板').enabled(!this.status.paused).backgroundColor('#D7F3E9').fontColor('#083E3D').onClick(() => this.enable(false))
          TextArea({ placeholder: '或直接粘贴要发送的文本', text: this.outgoing }).onChange((v: string) => this.outgoing = v)
          Button('发送文本').backgroundColor('#006F61').enabled(this.outgoing.length > 0 && !this.status.paused)
            .onClick(() => this.action({ op: 'send', text: this.outgoing }))
          if (!this.status.text_only) {
            this.extras()
          }
          if (this.status.history) {
            Button('查看本机历史').backgroundColor('#006F61').onClick(() => this.loadList(true))
            ForEach(this.recent, (entry: Entry) => {
              Text(entry.text).maxLines(3).fontSize(15).padding(12).backgroundColor(Color.White)
                .width('100%').borderRadius(12).onClick(() => this.outgoing = entry.text)
            })
          }
        } else {
          Text(this.caption)
          Button('重试').onClick(() => this.start())
        }
      }.width('100%').constraintSize({ maxWidth: 720 }).padding(24).alignItems(HorizontalAlign.Start)
    }.width('100%').height('100%').backgroundColor('#F2F6F4')
  }
}
