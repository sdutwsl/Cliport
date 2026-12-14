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
    if (clear && draft.text == message['text']) draft.clear();
    notice("已送达 ${result['delivered']} 台设备");
    if (state?['history'] == true) await loadHistory();
  }

  Future<void> chooseFile() async {
    final file = await openFile();
    if (file != null && mounted) {
      await submit({'op': 'send_file', 'path': file.path});
    }
  }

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
              minLines: 6,
              maxLines: 12,
              decoration: const InputDecoration(
                hintText: '在这里输入或粘贴文本…',
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 16),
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
                            'op': 'send',
                            'text': draft.text,
                          }, clear: true);
                        },
                  icon: const Icon(Icons.send_rounded, size: 18),
                  label: Text(sending ? '发送中…' : '发送文本'),
                ),
                OutlinedButton.icon(
                  onPressed: () async {
                    final clip = await Clipboard.getData(Clipboard.kTextPlain);
                    if (mounted && clip?.text != null) draft.text = clip!.text!;
                  },
                  icon: const Icon(Icons.content_paste_rounded, size: 18),
                  label: const Text('粘贴'),
                ),
              ],
            ),
          ],
        ),
      ),
      if (desktop) ...[
        const SizedBox(height: 16),
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('文件', style: sectionStyle),
              const SizedBox(height: 7),
              const Text('单个文件最大 512 MiB。接收方需在设置中允许接收文件。', style: detailStyle),
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: paused || online == 0 || sending ? null : chooseFile,
                icon: const Icon(Icons.attach_file_rounded, size: 18),
                label: const Text('选择并发送文件'),
              ),
            ],
          ),
        ),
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
            onTap: () => draft.text = item['text'],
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
  const Settings({
    super.key,
    required this.client,
    required this.state,
    required this.onSave,
    required this.onClear,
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
      'mdns',
    ])
      if (widget.state.containsKey(k)) k: widget.state[k],
  };
  final form = GlobalKey<FormState>();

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
        const Text('同步设置', style: titleStyle),
        const SizedBox(height: 22),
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
                    s == null || s.trim().isEmpty ? '请输入名称' : null,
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
                          uri.userInfo.isEmpty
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
              if (desktop) ...[
                toggle('text_only', '仅同步文本', '关闭后可自动同步图片和 HTML。'),
                if (options['text_only'] != true)
                  toggle('share_files', '复制文件时自动发送', '仅发送单个普通文件。请注意敏感文件。'),
                toggle('receive_files', '允许接收文件', '文件保存在本机数据目录的 inbox 中。'),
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
          child: FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) widget.onSave(options);
            },
            child: const Text('保存并重启同步服务'),
          ),
        ),
      ],
    ),
  );
}
