/// 云端备份与本地数据的差异比对。
/// 纯函数，方便单测；不碰网络和磁盘。
library;

import 'dart:convert';

import 'models.dart';

/// 远程仓库相对本地的新增 / 差异 / 仅本地 情况
class ClipDiff {
  /// 远程有、本地没有
  final List<Clip> remoteOnly;

  /// 两边都有但内容不同（远程版本会覆盖本地）
  final List<Clip> changed;

  /// 本地有、远程没有（可能是本地新增，也可能是远程已删）
  final List<Clip> localOnly;

  /// 完全一致
  final int sameCount;

  const ClipDiff({
    required this.remoteOnly,
    required this.changed,
    required this.localOnly,
    required this.sameCount,
  });

  const ClipDiff.empty()
      : remoteOnly = const [],
        changed = const [],
        localOnly = const [],
        sameCount = 0;

  int get remoteTotal => remoteOnly.length + changed.length + sameCount;

  /// 远程和本地完全一致，不用做任何事
  bool get identical => remoteOnly.isEmpty && changed.isEmpty;
}

String _fingerprint(Clip clip) {
  final tags = [...clip.tags]..sort();
  return jsonEncode({
    'id': clip.id,
    'type': clip.type.name,
    'title': clip.title,
    'summary': clip.summary,
    'source': clip.source,
    'url': clip.url,
    'domain': clip.domain,
    'tags': tags,
    'createdAt': clip.createdAt.toIso8601String(),
    'image': clip.imageFileName,
    'reads': clip.readCount,
  });
}

/// 对比本地与远程：按 id 配对，内容用规范化指纹判断是否相同。
ClipDiff compareClips(List<Clip> local, List<Clip> remote) {
  final localById = {for (final clip in local) clip.id: clip};
  final remoteIds = {for (final clip in remote) clip.id};

  final remoteOnly = <Clip>[];
  final changed = <Clip>[];
  var same = 0;

  for (final item in remote) {
    final mine = localById[item.id];
    if (mine == null) {
      remoteOnly.add(item);
    } else if (_fingerprint(mine) != _fingerprint(item)) {
      changed.add(item);
    } else {
      same++;
    }
  }

  final localOnly = [
    for (final item in local)
      if (!remoteIds.contains(item.id)) item,
  ];

  return ClipDiff(
    remoteOnly: remoteOnly,
    changed: changed,
    localOnly: localOnly,
    sameCount: same,
  );
}

/// 配置（标签 + 设置）差异
class ConfigDiff {
  /// 远端有、本地没有的标签名
  final List<String> remoteOnlyTags;

  /// 本地有、远端没有的标签名
  final List<String> localOnlyTags;

  /// 远端有值且与本地不同的设置项 key
  final List<String> changedSettings;

  const ConfigDiff({
    required this.remoteOnlyTags,
    required this.localOnlyTags,
    required this.changedSettings,
  });

  const ConfigDiff.empty()
      : remoteOnlyTags = const [],
        localOnlyTags = const [],
        changedSettings = const [];

  bool get identical =>
      remoteOnlyTags.isEmpty && localOnlyTags.isEmpty && changedSettings.isEmpty;

  /// 「只补新增」有没有东西可做（远端新增标签 / 设置不同）
  bool get hasChanges => remoteOnlyTags.isNotEmpty || changedSettings.isNotEmpty;
}

/// 参与同步的设置项白名单（同步仓库配置 / token 永远不同步）
const List<String> kSyncSettingKeys = [
  'themeMode',
  'exportFormat',
  'exportGroup',
  'exportImages',
  'fetchMetadata',
];

/// 比较标签集合（按名字）与设置值
ConfigDiff compareConfig({
  required List<AppTag> localTags,
  required List<AppTag> remoteTags,
  required Map<String, dynamic> localSettings,
  required Map<String, dynamic> remoteSettings,
}) {
  final localNames = {for (final tag in localTags) tag.name};
  final remoteNames = {for (final tag in remoteTags) tag.name};
  final remoteOnly = remoteNames.difference(localNames).toList()..sort();
  final localOnly = localNames.difference(remoteNames).toList()..sort();

  final changed = <String>[];
  for (final key in kSyncSettingKeys) {
    if (!remoteSettings.containsKey(key)) continue;
    if (localSettings[key] != remoteSettings[key]) changed.add(key);
  }
  return ConfigDiff(
    remoteOnlyTags: remoteOnly,
    localOnlyTags: localOnly,
    changedSettings: changed,
  );
}
