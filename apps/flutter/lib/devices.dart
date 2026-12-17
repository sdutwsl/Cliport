part of 'main.dart';

const titleStyle = TextStyle(
  fontSize: 26,
  fontWeight: FontWeight.w700,
  letterSpacing: -.5,
  color: ink,
);
const sectionStyle = TextStyle(
  fontSize: 17,
  fontWeight: FontWeight.w700,
  color: ink,
);
const detailStyle = TextStyle(color: muted, fontSize: 13, height: 1.6);

EdgeInsets pageInsets(BuildContext context) {
  final roomy = MediaQuery.sizeOf(context).width > 700;
  return EdgeInsets.fromLTRB(
    roomy ? 36 : 18,
    roomy ? 36 : 22,
    roomy ? 36 : 18,
    40,
  );
}

String serviceDescription(Json state) {
  final service = state['background'] as Json? ?? {};
  final enabled = service['enabled'] == true;
  return [
    if (enabled && service['running'] == true)
      '后台服务运行中'
    else if (enabled && service['starting'] == true)
      '正在启动后台服务'
    else if (enabled)
      '后台服务未运行，请在前台重新保存设置'
    else
      '仅前台连接，切换应用后会断开',
    if (enabled &&
        service['applied'] != null &&
        service['applied'] == state['revision'])
      '最新文本已在后台写入剪贴板',
    if (service['warning'] is String) service['warning'],
    if (enabled && service['notifications'] == false) '未允许显示通知，可在应用内关闭后台',
    if (enabled && service['restricted'] == true) '系统已限制此应用的后台活动',
    if (enabled && service['powerSave'] == true) '省电模式可能延迟连接',
  ].join(' · ');
}

extension _Devices on _DashboardState {
  Widget devicesPage() {
    final pending = devices('pending');
    final known = devices('trusted');
    final nearby = devices(
      'discovered',
    ).where((p) => !pending.any((v) => v['id'] == p['id'])).toList();
    return RefreshIndicator(
      onRefresh: refresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: pageInsets(context),
        children: [
          Row(
            children: [
              const Expanded(child: Text('我的设备', style: titleStyle)),
              IconButton(
                tooltip: '本机信息',
                onPressed: identity,
                icon: const Icon(Icons.info_outline_rounded, color: muted),
              ),
              const SizedBox(width: 6),
              FilledButton.icon(
                onPressed: manual,
                icon: const Icon(Icons.add, size: 19),
                label: const Text('手动配对'),
              ),
            ],
          ),
          const SizedBox(height: 24),
          LayoutBuilder(
            builder: (context, box) {
              final art = box.maxWidth > 530;
              return Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(22),
                  color: const Color(0xff0b4643),
                ),
                clipBehavior: Clip.antiAlias,
                child: Row(
                  children: [
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.all(art ? 28 : 20),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  paused
                                      ? Icons.pause_circle_outline_rounded
                                      : Icons.lock_outline_rounded,
                                  size: 16,
                                  color: const Color(0xffa5efd3),
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  state!['relay'] == null
                                      ? '局域网 · 加密同步'
                                      : state!['relay_connected'] == true
                                      ? '中继已连接 · 加密同步'
                                      : '正在连接中继',
                                  style: const TextStyle(
                                    color: Color(0xffa5efd3),
                                    fontSize: 13,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            Text(
                              paused
                                  ? '同步已暂停'
                                  : online == 0
                                  ? '等待设备连接'
                                  : '$online 台设备已连接',
                              style: const TextStyle(
                                fontSize: 25,
                                fontWeight: FontWeight.w700,
                                color: Colors.white,
                              ),
                            ),
                            const SizedBox(height: 5),
                            Text(
                              '已发送 ${state!['sent']}    ·    已接收 ${state!['received']}',
                              style: const TextStyle(
                                fontSize: 13,
                                color: Color(0xffd4ebe5),
                              ),
                            ),
                            const SizedBox(height: 18),
                            FilledButton.icon(
                              style: FilledButton.styleFrom(
                                backgroundColor: const Color(0xffc2f3df),
                                foregroundColor: ink,
                                minimumSize: const Size(102, 39),
                              ),
                              onPressed: () =>
                                  act({'op': 'pause', 'paused': !paused}),
                              icon: Icon(
                                paused
                                    ? Icons.play_arrow_rounded
                                    : Icons.pause_rounded,
                                size: 17,
                              ),
                              label: Text(paused ? '继续同步' : '暂停同步'),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (art)
                      const Padding(
                        padding: EdgeInsets.only(right: 18),
                        child: CustomPaint(
                          size: Size(245, 164),
                          painter: BannerArt(),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
          if (Platform.isAndroid)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                state!['background']?['enabled'] == true &&
                        state!['background']?['running'] == true
                    ? Icons.sync_rounded
                    : Icons.sync_disabled_rounded,
                color: teal,
              ),
              title: const Text('后台运行'),
              subtitle: Text(serviceDescription(state!), style: detailStyle),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => go(2),
            ),
          if (state!['warning'] != null)
            Padding(
              padding: const EdgeInsets.only(top: 14),
              child: Text(
                state!['warning'],
                style: const TextStyle(color: Colors.deepOrange),
              ),
            ),
          for (final p in pending) confirmation(p),
          if (known.isNotEmpty) ...[
            heading('已配对', known.length),
            listing(known, true),
          ],
          heading('附近设备', nearby.length, refreshButton: true),
          if (nearby.isNotEmpty)
            listing(nearby, false)
          else
            Panel(
              child: Column(
                children: [
                  const SizedBox(height: 12),
                  const CircleAvatar(
                    radius: 27,
                    backgroundColor: pale,
                    child: Icon(Icons.radar_rounded, size: 30, color: teal),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    state!['mdns'] == true ? '正在寻找附近的设备' : '自动发现已关闭',
                    style: sectionStyle,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    state!['mdns'] == true
                        ? '在同一局域网的另一台设备上打开 Cliport。'
                        : '可在设置中启用 mDNS，或使用完整公钥手动配对。',
                    textAlign: TextAlign.center,
                    style: detailStyle,
                  ),
                  const SizedBox(height: 12),
                  TextButton(
                    onPressed: identity,
                    child: const Text('查看本机连接信息'),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget heading(String text, int count, {bool refreshButton = false}) =>
      Padding(
        padding: const EdgeInsets.only(top: 22, bottom: 8),
        child: Row(
          children: [
            Text(text, style: sectionStyle),
            const SizedBox(width: 9),
            Text('$count', style: detailStyle),
            const Spacer(),
            if (refreshButton)
              IconButton(
                tooltip: '刷新',
                onPressed: refresh,
                icon: const Icon(Icons.refresh_rounded, color: muted, size: 21),
              ),
          ],
        ),
      );
  Widget listing(List<Json> peers, bool trusted) => Panel(
    padding: const EdgeInsets.symmetric(horizontal: 18),
    child: Column(
      children: [
        for (final p in peers) ...[
          if (p != peers.first) const Divider(),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: pale,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(deviceIcon(p['platform']), color: teal),
                ),
                const SizedBox(width: 13),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        p['name'],
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 16,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        "${p['platform']}  ·  ${p['id'].substring(0, 10)}",
                        style: detailStyle,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                if (trusted) ...[
                  Text(
                    p['online'] != true
                        ? '离线'
                        : switch (p['path']) {
                            'direct' => '直连',
                            'relay' => '中继',
                            _ => '在线',
                          },
                    style: TextStyle(color: p['online'] == true ? teal : muted),
                  ),
                  IconButton(
                    onPressed: () => details(p),
                    icon: const Icon(Icons.more_horiz),
                    tooltip: '设备详情',
                  ),
                ] else
                  OutlinedButton(
                    onPressed: () => pair(p['id'], null),
                    child: const Text('配对'),
                  ),
              ],
            ),
          ),
        ],
      ],
    ),
  );

  Widget confirmation(Json peer) => Padding(
    padding: const EdgeInsets.only(top: 20),
    child: Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text("与 ${peer['name']} 配对", style: sectionStyle),
          const SizedBox(height: 6),
          const Text('请核对两台设备显示的配对码。只有两边都确认后，才会开始同步。', style: detailStyle),
          const SizedBox(height: 8),
          // Keep the six digits distinct from the selectable public key.
          // Android otherwise exposes only the value of the merged node.
          Semantics(
            container: true,
            label: "配对码 ${peer['code']}",
            excludeSemantics: true,
            child: Text(
              peer['code'],
              style: const TextStyle(
                fontSize: 34,
                letterSpacing: 7,
                color: teal,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          Semantics(
            container: true,
            child: SelectableText(peer['id'], style: detailStyle),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              FilledButton(
                onPressed: peer['approved'] == true
                    ? null
                    : () => act({
                        'op': 'approve',
                        'id': peer['id'],
                        'code': peer['code'],
                      }),
                child: Text(peer['approved'] == true ? '等待对方确认' : '配对码一致'),
              ),
              TextButton(
                onPressed: () => act({'op': 'reject', 'id': peer['id']}),
                child: const Text('拒绝'),
              ),
            ],
          ),
        ],
      ),
    ),
  );

  Future<void> pair(String id, String? address) async {
    if (await act({'op': 'pair', 'id': id, 'address': address}) != null) {
      notice('已请求配对，请核对两端的配对码');
    }
  }

  Future<void> manual() async {
    String id = '', address = '';
    final answer = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('手动配对'),
        content: SizedBox(
          width: 410,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('请从另一台设备的「本机信息」获取完整公钥和地址。', style: detailStyle),
                const SizedBox(height: 18),
                TextField(
                  autofocus: true,
                  maxLines: 2,
                  onChanged: (v) => id = v.trim(),
                  decoration: const InputDecoration(
                    labelText: '设备公钥',
                    hintText: '64 位十六进制 ID',
                  ),
                ),
                const SizedBox(height: 14),
                TextField(
                  onChanged: (v) => address = v.trim(),
                  decoration: const InputDecoration(
                    labelText: 'IP 和端口',
                    hintText: '192.168.1.8:48100',
                  ),
                ),
                if (state!['relay'] != null)
                  const Text('使用同一中继时可以留空地址。', style: detailStyle),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('请求配对'),
          ),
        ],
      ),
    );
    if (answer == true && mounted) {
      await pair(id, address.isEmpty ? null : address);
    }
  }

  Future<void> identity() => details(state!, local: true);

  Future<void> details(Json device, {bool local = false}) async {
    final remove = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(local ? '本机信息' : device['name']),
        content: SizedBox(
          width: 400,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  "${device['name']} · ${device['platform']}",
                  style: sectionStyle,
                ),
                const SizedBox(height: 18),
                const Text('设备公钥', style: detailStyle),
                SelectableText(device['id']),
                const SizedBox(height: 14),
                if (local) ...[
                  Text("本地地址 · UDP ${device['port']}", style: detailStyle),
                  for (final address in device['addresses'])
                    SelectableText(address),
                ] else ...[
                  if (device['address'] != null)
                    SelectableText(device['address']),
                  const SizedBox(height: 10),
                  const Text('撤销信任后，重新连接需要双方再次确认。', style: detailStyle),
                ],
              ],
            ),
          ),
        ),
        actions: [
          if (!local)
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('撤销信任', style: TextStyle(color: Colors.red)),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
    if (remove == true && mounted) {
      await act({'op': 'revoke', 'id': device['id']});
    }
  }
}
