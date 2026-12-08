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
