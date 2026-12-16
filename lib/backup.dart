/// 备份包格式：一个 zip，内含
///   manifest.json   标识、schema 版本、导出时间与统计
///   clips.json      全部收藏
///   tags.json       全部标签
///   images/…        图片原文件（文件名与 clips 里的引用一致）
///
/// 这里只有纯函数（打包 / 解析 / 合并判定），文件读写放在 store 里，
/// 这样格式能直接在单测里验证，不用碰磁盘。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'core.dart';
import 'models.dart';
import 'zip.dart';

const String backupAppId = 'com.stonemii.clippings';
const int backupSchema = 1;

const String backupManifestName = 'manifest.json';
const String backupClipsName = 'clips.json';
const String backupTagsName = 'tags.json';
const String backupImagesPrefix = 'images/';

class BackupException implements Exception {
  final String message;

  const BackupException(this.message);

  @override
  String toString() => message;
}

class BackupManifest {
  final int schema;
  final DateTime exportedAt;
  final int clipCount;
  final int tagCount;
  final int imageCount;

  const BackupManifest({
    required this.schema,
    required this.exportedAt,
    required this.clipCount,
    required this.tagCount,
    required this.imageCount,
  });
}

class BackupContent {
  final BackupManifest manifest;
  final List<Clip> clips;
  final List<AppTag> tags;
  final Map<String, Uint8List> images;

  const BackupContent({
    required this.manifest,
    required this.clips,
    required this.tags,
    required this.images,
  });

  int get clipCount => clips.length;

  int get tagCount => tags.length;

  int get imageCount => images.length;
}

/// 远端配置文件名：标签 + 非敏感设置单独放这一个文件。
/// 这样新建标签不会让每个日期文件都变化（以前 tags 嵌在日期文件里，改标签要重推全部）。
const String kSyncConfigName = 'config.json';

/// 按日期拆分的同步载荷：每天一个 JSON 文件（文件名 YYYY-MM-DD.json → 内容），只放当天的 clips。
/// 不含时间戳等每次都会变的东西，同一份数据两次生成完全一致，远端才能按字节判断「没变跳过」。
Map<String, String> buildDailySyncPayloads(List<Clip> clips) {
  final byDate = <String, List<Clip>>{};
  for (final clip in clips) {
    byDate.putIfAbsent(formatDate(clip.createdAt), () => []).add(clip);
  }
  final encoder = const JsonEncoder.withIndent('  ');
  final result = <String, String>{};
  for (final entry in byDate.entries) {
    result['${entry.key}.json'] = encoder.convert({
      'app': 'clippings',
      'formatVersion': 1,
      'kind': 'day',
      'date': entry.key,
      'clips': entry.value.map((clip) => clip.toJson()).toList(),
    });
  }
  return result;
}

/// 配置同步载荷：标签定义 + 非敏感设置（不含同步仓库 / token）
String buildConfigSyncPayload(List<AppTag> tags, Map<String, dynamic> settings) {
  return const JsonEncoder.withIndent('  ').convert({
    'app': 'clippings',
    'formatVersion': 1,
    'kind': 'config',
    'tags': tags.map((tag) => tag.toJson()).toList(),
    'settings': settings,
  });
}

class SyncConfig {
  final List<AppTag> tags;
  final Map<String, dynamic> settings;

  const SyncConfig({required this.tags, required this.settings});
}

/// 解析 config.json；内容坏了返回 null
SyncConfig? parseSyncConfig(String raw) {
  try {
    final map = jsonDecode(raw) as Map<String, dynamic>;
    final tags = <AppTag>[];
    for (final item in map['tags'] as List<dynamic>? ?? const []) {
      if (item is Map<String, dynamic>) {
        final tag = AppTag.fromJson(item);
        if (tag.name.isNotEmpty) tags.add(tag);
      }
    }
    final settings = map['settings'] as Map<String, dynamic>? ?? const <String, dynamic>{};
    return SyncConfig(tags: tags, settings: settings);
  } catch (_) {
    return null;
  }
}

/// 把拉回来的多个日期文件合并成一份 BackupContent，供对比 / 应用使用。
/// 单个坏文件跳过，不影响其它日期。
BackupContent parseDailySyncFiles(Map<String, String> files) {
  final clips = <Clip>[];
  final tags = <String, AppTag>{};
  for (final raw in files.values) {
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      for (final item in map['clips'] as List<dynamic>? ?? const []) {
        clips.add(Clip.fromJson(item as Map<String, dynamic>));
      }
      for (final item in map['tags'] as List<dynamic>? ?? const []) {
        final tag = AppTag.fromJson(item as Map<String, dynamic>);
        if (tag.name.isNotEmpty) tags.putIfAbsent(tag.name, () => tag);
      }
    } catch (_) {
      // 跳过坏文件
    }
  }
  return BackupContent(
    manifest: BackupManifest(
      schema: backupSchema,
      exportedAt: DateTime.fromMillisecondsSinceEpoch(0),
      clipCount: clips.length,
      tagCount: tags.length,
      imageCount: 0,
    ),
    clips: clips,
    tags: tags.values.toList(),
    images: const {},
  );
}

/// 解析云端同步用的 JSON（结构数据，无图片二进制）。
/// 与 zip 备份的 schema 不同，是 `buildSyncPayload` 生成的那份。
BackupContent parseSyncPayload(String raw) {
  final map = jsonDecode(raw) as Map<String, dynamic>;
  final clips = (map['clips'] as List<dynamic>? ?? const [])
      .map((item) => Clip.fromJson(item as Map<String, dynamic>))
      .toList();
  final tags = (map['tags'] as List<dynamic>? ?? const [])
      .map((item) => AppTag.fromJson(item as Map<String, dynamic>))
      .toList();
  final exportedAt =
      DateTime.tryParse(map['exportedAt'] as String? ?? '') ?? DateTime.fromMillisecondsSinceEpoch(0);
  return BackupContent(
    manifest: BackupManifest(
      schema: backupSchema,
      exportedAt: exportedAt,
      clipCount: clips.length,
      tagCount: tags.length,
      imageCount: 0,
    ),
    clips: clips,
    tags: tags,
    images: const {},
  );
}

/// 打包成 zip 条目（不含文件 I/O）
List<ZipEntry> buildBackupEntries({
  required List<Clip> clips,
  required List<AppTag> tags,
  required Map<String, List<int>> images,
  required DateTime now,
}) {
  final manifest = {
    'app': backupAppId,
    'schema': backupSchema,
    'exportedAt': now.toIso8601String(),
    'clips': clips.length,
    'tags': tags.length,
    'images': images.length,
  };

  final entries = <ZipEntry>[
    ZipEntry(backupManifestName, utf8.encode(jsonEncode(manifest)), modified: now),
    ZipEntry(
      backupClipsName,
      utf8.encode(jsonEncode(clips.map((clip) => clip.toJson()).toList())),
      modified: now,
    ),
    ZipEntry(
      backupTagsName,
      utf8.encode(jsonEncode(tags.map((tag) => tag.toJson()).toList())),
      modified: now,
    ),
  ];

  for (final entry in images.entries) {
    entries.add(ZipEntry('$backupImagesPrefix${entry.key}', entry.value, modified: now));
  }

  return entries;
}

/// 解析解包结果。任何不认识的结构都直接抛 [BackupException]，
/// 让界面能给出「这不是剪藏库的备份」这种明确反馈，而不是崩掉。
BackupContent parseBackup(List<UnzippedFile> files) {
  final byName = <String, UnzippedFile>{for (final file in files) file.name: file};

  final manifestFile = byName[backupManifestName];
  if (manifestFile == null) {
    throw const BackupException('这不是「剪藏库」的备份包（缺少 manifest.json）');
  }

  Map<String, dynamic> manifestJson;
  try {
    manifestJson = jsonDecode(utf8.decode(manifestFile.bytes)) as Map<String, dynamic>;
  } catch (_) {
    throw const BackupException('备份包描述文件损坏');
  }

  if (manifestJson['app'] != backupAppId) {
    throw const BackupException('这不是「剪藏库」的备份包');
  }

  final schema = (manifestJson['schema'] as num?)?.toInt() ?? 0;
  if (schema <= 0) throw const BackupException('备份包缺少版本信息');
  if (schema > backupSchema) {
    throw BackupException('备份包来自更新的版本（schema $schema），请先升级应用');
  }

  final clipsFile = byName[backupClipsName];
  if (clipsFile == null) throw const BackupException('备份包缺少收藏数据');

  List<Clip> clips;
  try {
    final raw = jsonDecode(utf8.decode(clipsFile.bytes)) as List<dynamic>;
    clips = raw.map((e) => Clip.fromJson(e as Map<String, dynamic>)).toList();
  } catch (_) {
    throw const BackupException('备份包里的收藏数据无法解析');
  }

  var tags = <AppTag>[];
  final tagsFile = byName[backupTagsName];
  if (tagsFile != null) {
    try {
      final raw = jsonDecode(utf8.decode(tagsFile.bytes)) as List<dynamic>;
      tags = raw.map((e) => AppTag.fromJson(e as Map<String, dynamic>)).toList();
    } catch (_) {
      // 标签坏了不致命：收藏本身才是主体，后续会按内容重新聚合
      tags = <AppTag>[];
    }
  }

  final images = <String, Uint8List>{};
  for (final file in files) {
    if (!file.name.startsWith(backupImagesPrefix)) continue;
    final fileName = file.name.substring(backupImagesPrefix.length);
    if (fileName.isEmpty || fileName.contains('/')) continue;
    images[fileName] = file.bytes;
  }

  final exportedAt = DateTime.tryParse(manifestJson['exportedAt']?.toString() ?? '');

  return BackupContent(
    manifest: BackupManifest(
      schema: schema,
      exportedAt: exportedAt ?? DateTime.fromMillisecondsSinceEpoch(0),
      clipCount: (manifestJson['clips'] as num?)?.toInt() ?? clips.length,
      tagCount: (manifestJson['tags'] as num?)?.toInt() ?? tags.length,
      imageCount: (manifestJson['images'] as num?)?.toInt() ?? images.length,
    ),
    clips: clips,
    tags: tags,
    images: images,
  );
}

/// 本地是不是只有示例数据（或干脆没有）。
/// 这种情况直接覆盖导入即可，不必再问用户「要覆盖还是合并」。
bool onlySampleData(List<Clip> clips) => clips.every((clip) => clip.id.startsWith('seed-'));

/// 合并导入：按 id 去重，同一个 id 以备份里的为准（恢复场景下备份才是权威）
List<Clip> mergeClips(List<Clip> local, List<Clip> incoming) {
  final byId = <String, Clip>{for (final clip in local) clip.id: clip};
  for (final clip in incoming) {
    byId[clip.id] = clip;
  }
  return byId.values.toList()..sort((a, b) => b.createdAt.compareTo(a.createdAt));
}

/// 合并标签：保留本地已有的配色，只补进本地没有的
List<AppTag> mergeTags(List<AppTag> local, List<AppTag> incoming) {
  final byName = <String, AppTag>{for (final tag in local) tag.name: tag};
  for (final tag in incoming) {
    byName.putIfAbsent(tag.name, () => tag);
  }
  return byName.values.toList();
}

/// 备份包文件名：clippings-backup-YYYY-MM-DD.zip
String buildBackupFileName(DateTime now) {
  String two(int v) => v.toString().padLeft(2, '0');
  return 'clippings-backup-${now.year}-${two(now.month)}-${two(now.day)}.zip';
}
