part of 'main.dart';

extension _Sending on _DashboardState {
  Future<void> submit(Json message, {bool clear = false}) async {
    if (sending) return;
    update(() => sending = true);
    final result = await act(message);
    if (!mounted) return;
    update(() => sending = false);
    if (result == null) return;
    if (result['delivered'] == 0) {
      notice('未送达，请检查连接、文件接收开关或对端同步状态');
      return;
    }
    if (clear && draft.text == message['text']) {
      draft.clear();
      update(() => pastedHtml = null);
    }
    notice("已送达 ${result['delivered']} 台设备");
    if (state?['history'] == true) await loadHistory();
  }

  Future<void> chooseFile({bool image = false}) async {
    const png = XTypeGroup(
      label: 'PNG',
      extensions: ['png'],
      mimeTypes: ['image/png'],
      uniformTypeIdentifiers: ['public.png'],
    );
    try {
      final file = await openFile(acceptedTypeGroups: image ? [png] : []);
      if (file != null && mounted) {
        await submit({
          'op': image ? 'send_image' : 'send_file',
          'path': file.path,
        });
      }
    } catch (error) {
      if (mounted) notice('无法读取所选文件。$error');
    }
  }

  Future<void> pasteDraft() async {
    try {
      final clip = desktop
          ? null
          : await NativeClient.sharing.invokeMapMethod<String, String>(
              'readSafeText',
            );
      final text = desktop
          ? (await Clipboard.getData(Clipboard.kTextPlain))?.text
          : clip?['text'];
      if (!mounted) return;
      if (text == null || text.isEmpty) {
        notice('剪贴板中没有可用的文本');
        return;
      }
      draft.text = text;
      update(() => pastedHtml = rich ? (clip?['html']) : null);
    } catch (error) {
      if (mounted) notice('粘贴失败。$error');
    }
  }

  Future<void> loadInbox() async {
    try {
      final files = await client.command({'op': 'inbox'});
      if (mounted && files is List) update(() => inbox = files.cast<Json>());
    } catch (e) {
      if (mounted) notice('无法读取收件箱。$e');
    }
  }

  Future<void> saveAttachment(Json item) async {
    try {
      if (!desktop) {
        await NativeClient.sharing.invokeMethod<void>('saveFile', item);
        return;
      }
      final target = await getSaveLocation(
        suggestedName: item['name'] as String,
      );
      if (target == null || target.path == item['path']) return;
      await File(item['path'] as String).copy(target.path);
      if (mounted) notice('已另存文件');
    } catch (e) {
      if (mounted) notice('保存失败。$e');
    }
  }

  Widget inboxView() => Panel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(child: Text('本机收件箱', style: sectionStyle)),
            IconButton(
              onPressed: loadInbox,
              tooltip: '刷新收件箱',
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        if (inbox.isEmpty) const Text('收到的文件将显示在这里。', style: detailStyle),
        for (final file in inbox)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.insert_drive_file_outlined),
            title: Text(
              file['name'] as String,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              "${file['sender']} · ${((file['size'] as int) / 1024).toStringAsFixed(1)} KiB",
            ),
            trailing: IconButton(
              onPressed: () => saveAttachment(file),
              tooltip: '另存文件',
              icon: const Icon(Icons.save_alt_rounded),
            ),
          ),
      ],
    ),
  );

  Widget sendPage() => ListView(
    padding: pageInsets(context),
    children: [
      const Text('发送内容', style: titleStyle),
      const SizedBox(height: 10),
      Text(
        paused
            ? '已暂停同步，请先在设备页继续。'
            : online == 0
            ? '暂无在线设备，请先配对并连接。'
            : '发送给 $online 台在线设备。发送前请检查是否含有敏感信息。',
        style: detailStyle,
      ),
      const SizedBox(height: 22),
      Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('文本', style: sectionStyle),
            const SizedBox(height: 16),
            TextField(
              controller: draft,
              onChanged: (_) {
                if (pastedHtml != null) update(() => pastedHtml = null);
              },
              minLines: 6,
              maxLines: 12,
              decoration: const InputDecoration(
                hintText: '在这里输入或粘贴文本…',
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 16),
            if (rich && pastedHtml != null)
              InputChip(
                label: const Text('将同时发送 HTML'),
                onDeleted: () => update(() => pastedHtml = null),
              ),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: sending || paused || online == 0
                      ? null
                      : () {
                          if (draft.text.isEmpty) {
                            notice('请输入文本');
                            return;
                          }
                          submit({
                            'op': rich && pastedHtml != null
                                ? 'send_html'
                                : 'send',
                            if (rich && pastedHtml != null) 'html': pastedHtml,
                            'text': draft.text,
                          }, clear: true);
                        },
                  icon: const Icon(Icons.send_rounded, size: 18),
                  label: Text(sending ? '发送中…' : '发送文本'),
                ),
                OutlinedButton.icon(
                  onPressed: pasteDraft,
                  icon: const Icon(Icons.content_paste_rounded, size: 18),
                  label: const Text('粘贴'),
                ),
              ],
            ),
          ],
        ),
      ),
      if (rich) ...[
        const SizedBox(height: 16),
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('图片与文件', style: sectionStyle),
              const SizedBox(height: 7),
              const Text(
                'PNG 图片最大 12 MiB。单个文件最大 512 MiB，接收方需允许接收文件。',
                style: detailStyle,
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: paused || online == 0 || sending
                        ? null
                        : () => chooseFile(image: true),
                    icon: const Icon(Icons.image_outlined, size: 18),
                    label: const Text('选择并发送 PNG'),
                  ),
                  OutlinedButton.icon(
                    onPressed: paused || online == 0 || sending
                        ? null
                        : () => chooseFile(),
                    icon: const Icon(Icons.attach_file_rounded, size: 18),
                    label: const Text('选择并发送文件'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
      if (state?['receive_files'] == true) ...[
        const SizedBox(height: 16),
        inboxView(),
      ],
      if (state?['history'] == true) ...[
        const SizedBox(height: 22),
        Row(
          children: [
            const Expanded(child: Text('本机历史', style: sectionStyle)),
            IconButton(
              tooltip: '刷新历史',
              onPressed: loadHistory,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        for (final item in history)
          ListTile(
            leading: const Icon(Icons.history_rounded),
            title: Text(
              item['text'],
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              DateTime.fromMillisecondsSinceEpoch(
                item['time'],
              ).toString().split('.').first,
            ),
            trailing: const Icon(Icons.north_west_rounded, size: 18),
            onTap: () {
              update(() => pastedHtml = null);
              draft.text = item['text'];
            },
          ),
      ],
    ],
  );
}

class Settings extends StatefulWidget {
  final Client client;
  final Json state;
  final Future<void> Function(Json) onSave;
  final Future<void> Function() onClear;
  final bool tray;
  final Future<void> Function()? onQuit;
  const Settings({
    super.key,
    required this.client,
    required this.state,
    required this.onSave,
    required this.onClear,
    required this.tray,
    this.onQuit,
  });
  @override
  State<Settings> createState() => _SettingsState();
}

class _SettingsState extends State<Settings> {
  late final Json options = {
    ...widget.client.options,
    for (final k in [
      'name',
      'history',
      'relay',
      'receive_files',
      'text_only',
      'share_files',
      'headless',
      'mdns',
    ])
      if (widget.state.containsKey(k)) k: widget.state[k],
  };
  final form = GlobalKey<FormState>();

  @override
  void didUpdateWidget(covariant Settings oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The notification can stop the service while the settings form stays
    // open. Saving an unrelated change must not undo that decision.
    final wasEnabled = oldWidget.state['background']?['enabled'];
    final enabled = widget.state['background']?['enabled'];
    if (enabled is bool &&
        wasEnabled != enabled &&
        options['background'] == wasEnabled) {
      options['background'] = enabled;
    }
  }

  void save() {
    if (form.currentState!.validate()) widget.onSave(options);
  }

  Widget toggle(String key, String title, String description) =>
      SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        title: Text(title),
        subtitle: Text(description, style: detailStyle),
        value: options[key] == true,
        onChanged: (value) => setState(() => options[key] = value),
      );

  @override
  Widget build(BuildContext context) => Form(
    key: form,
    child: ListView(
      padding: pageInsets(context),
      children: [
        Row(
          children: [
            const Expanded(child: Text('同步设置', style: titleStyle)),
            FilledButton(onPressed: save, child: const Text('保存')),
          ],
        ),
        const SizedBox(height: 22),
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('后台运行', style: sectionStyle),
              const SizedBox(height: 8),
              if (desktop) ...[
                toggle(
                  'close_to_tray',
                  '点 × 隐藏到托盘',
                  widget.tray
                      ? '同步继续运行。可从托盘或再次启动 Cliport 打开窗口。关闭此项后，点 × 会停止同步并退出。'
                      : '未能创建托盘时，点 × 将最小化窗口。关闭此项后，点 × 会停止同步并退出。',
                ),
                toggle('start_at_login', '登录时自动启动', '仅为当前用户添加启动项，登录后在后台运行。'),
                toggle(
                  'auto_recover',
                  '同步服务异常退出后自动恢复',
                  '短时间内最多重试 4 次。手动停止后不会重启。',
                ),
                if (widget.onQuit != null)
                  TextButton.icon(
                    onPressed: widget.onQuit,
                    icon: const Icon(Icons.power_settings_new),
                    label: const Text('停止同步并退出'),
                  ),
              ],
              if (Platform.isAndroid) ...[
                Text(serviceDescription(widget.state), style: detailStyle),
                toggle(
                  'background',
                  '后台保持连接',
                  '通过前台服务保持设备连接，支持从通知栏暂停和停止。后台不会读取剪贴板。',
                ),
                if (options['background'] == true)
                  toggle(
                    'background_text',
                    '在后台写入收到的文本',
                    '允许已配对设备覆盖本机剪贴板。关闭后，回到应用才会写入。',
                  ),
              ],
              if (Platform.isIOS)
                toggle(
                  'finish_sends',
                  '切换应用后完成发送',
                  '仅为已开始的发送申请有限的后台时间。回到前台后恢复接收和写入。',
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('本机与网络', style: sectionStyle),
              const SizedBox(height: 16),
              TextFormField(
                initialValue: options['name'],
                decoration: const InputDecoration(labelText: '设备名称'),
                maxLength: 30,
                validator: (s) =>
                    s == null ||
                        s.trim().isEmpty ||
                        utf8.encode(s.trim()).length > 96 ||
                        RegExp(r'[\x00-\x1f\x7f]').hasMatch(s)
                    ? '请输入不含控制符的名称，最多 96 字节'
                    : null,
                onChanged: (s) => options['name'] = s.trim(),
              ),
              toggle('mdns', '局域网自动发现', '广播本机名称、平台、公钥和端口。'),
              const SizedBox(height: 10),
              TextFormField(
                initialValue: options['relay'] ?? '',
                decoration: const InputDecoration(
                  labelText: '远程中继（可选）',
                  hintText: 'https://relay.example.org',
                ),
                validator: (s) {
                  if (s == null || s.trim().isEmpty) return null;
                  final uri = Uri.tryParse(s.trim());
                  return uri != null &&
                          uri.scheme == 'https' &&
                          uri.host.isNotEmpty &&
                          uri.userInfo.isEmpty &&
                          (uri.path.isEmpty || uri.path == '/') &&
                          !uri.hasQuery &&
                          !uri.hasFragment &&
                          uri.port <= 65535 &&
                          uri.port > 0
                      ? null
                      : '请输入有效的 HTTPS 地址';
                },
                onChanged: (s) =>
                    options['relay'] = s.trim().isEmpty ? null : s.trim(),
              ),
              const SizedBox(height: 8),
              const Text('留空时仅在局域网连接。使用同一中继的设备可以跨网络配对。', style: detailStyle),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('内容与隐私', style: sectionStyle),
              const SizedBox(height: 8),
              if (Platform.isLinux)
                toggle(
                  'headless',
                  '使用 GNOME Shell 扩展',
                  '需要单独启用 Cliport 扩展。此模式只同步纯文本。',
                ),
              if (!Platform.isLinux || options['headless'] != true)
                toggle('text_only', '仅同步文本', '关闭后可同步 PNG 图片、HTML 和文件。'),
              if (options['text_only'] != true &&
                  (!Platform.isLinux || options['headless'] != true)) ...[
                if (desktop)
                  toggle('share_files', '复制文件时自动发送', '仅发送单个普通文件。请注意敏感文件。'),
                toggle('receive_files', '允许接收文件', '文件会保存在本机收件箱。请仅与可信设备配对。'),
              ],
              if (Platform.isAndroid)
                toggle('foreground', '前台自动发送', '仅在 Cliport 处于前台时读取新复制的文本。'),
              if (Platform.isIOS)
                const Text('可主动粘贴或从系统分享菜单导入文本。前台自动接收。', style: detailStyle),
              toggle('history', '保存文本历史', '在本机明文保留最近 50 条短文本。关闭后可手动清除原有记录。'),
              TextButton.icon(
                onPressed: () async {
                  final ok = await showDialog<bool>(
                    context: context,
                    builder: (context) => AlertDialog(
                      title: const Text('清除本机历史？'),
                      content: const Text('清除后无法恢复，已接收的文件不受影响。'),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(context),
                          child: const Text('取消'),
                        ),
                        FilledButton(
                          onPressed: () => Navigator.pop(context, true),
                          child: const Text('清除'),
                        ),
                      ],
                    ),
                  );
                  if (ok == true) await widget.onClear();
                },
                icon: const Icon(Icons.delete_outline_rounded, size: 18),
                label: const Text('清除本机历史'),
              ),
              const Divider(),
              const SizedBox(height: 14),
              const Text(
                '敏感内容过滤一直开启。过滤可能遗漏密码，请在复制敏感信息前暂停同步。',
                style: detailStyle,
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        Align(
          alignment: Alignment.centerLeft,
          child: FilledButton(onPressed: save, child: const Text('保存设置')),
        ),
      ],
    ),
  );
}
