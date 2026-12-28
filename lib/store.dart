/// 本地存储：JSON 文件（clips.json / tags.json）放在应用私有目录。
/// 用 ChangeNotifier 驱动 UI 刷新；写入走「临时文件 + rename」保证原子性。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'backup.dart';
import 'bridge.dart';
import 'core.dart';
import 'models.dart';
import 'sync.dart';
import 'sync_diff.dart';
import 'zip.dart';

/// 一次「从远程更新到本地」的预演结果：还没落盘，等用户确认
class PullPreview {
  final RemoteRepo repo;
  final BackupContent content;
  final ClipDiff diff;

  /// 远端一共有多少个日期文件（YYYY-MM-DD.json）
  final int dayCount;

  /// 标签 / 设置的差异（远端 config.json 对比本地）
  final ConfigDiff configDiff;

  /// 远端 config.json 里的设置（仅白名单字段会被应用）
  final Map<String, dynamic> remoteSettings;

  const PullPreview({
    required this.repo,
    required this.content,
    required this.diff,
    this.dayCount = 0,
    this.configDiff = const ConfigDiff.empty(),
    this.remoteSettings = const {},
  });
}

class AppStats {
  final int total;
  final int week;
  final int uncategorized;
  final Map<ClipType, int> byType;

  const AppStats({
    required this.total,
    required this.week,
    required this.uncategorized,
    required this.byType,
  });
}

class ClipStore extends ChangeNotifier {
  ClipStore._();

  static final ClipStore instance = ClipStore._();

  final List<Clip> _clips = [];
  final List<AppTag> _tags = [];

  String _dir = '';
  bool _ready = false;
  bool _memoryOnly = false;

  bool get isReady => _ready;
  bool get isMemoryOnly => _memoryOnly;

  List<Clip> get clips => List.unmodifiable(_clips);

  List<AppTag> get tags => List.unmodifiable(_tags);

  String get dataDir => _dir;

  File imageFile(String fileName) => File('$_dir/images/$fileName');

  String imagePath(String fileName) => '$_dir/images/$fileName';

  Directory get exportDir => Directory('$_dir/exports');

  String get clipsFile => '$_dir/clips.json';

  String get tagsFile => '$_dir/tags.json';

  /// clips.json 最近一次已知的修改时间，用于判断磁盘上是否有别的写入
  DateTime? _clipsMtime;

  /// 测试用：把单例恢复到「刚创建」的状态，用来模拟杀掉进程再打开
  @visibleForTesting
  void resetForTest() {
    _clips.clear();
    _tags.clear();
    _dir = '';
    _ready = false;
    _memoryOnly = false;
    _demoSeeded = false;
    _clipsMtime = null;
    _themeMode = 'system';
    _exportFormat = 'md';
    _exportGroup = true;
    _exportImages = true;
  }

  Future<void> init() async {
    if (_ready) return;
    _dir = await Bridge.filesDir();
    try {
      await Directory('$_dir/images').create(recursive: true);
      await Directory('$_dir/exports').create(recursive: true);
      await _load();
      await _ensureFixedTag();
      // 注意：只判「列表为空」会在「用户主动清空后重启」时把示例数据种回来，
      // 所以必须同时满足「没种过」。
      if (shouldSeedDemo(hasClips: _clips.isNotEmpty, demoSeeded: _demoSeeded)) {
        await seedDemo(silent: true);
      }
    } catch (error, stack) {
      // 目录不可写时退化为纯内存，至少保证本次会话可用
      _memoryOnly = true;
      debugPrint('ClipStore init failed: $error\n$stack');
    }
    _ready = true;
    notifyListeners();
  }

  Future<void> _load() async {
    final clipsFile = File(this.clipsFile);
    if (await clipsFile.exists()) {
      final raw = await clipsFile.readAsString();
      final list = jsonDecode(raw) as List<dynamic>;
      _clips
        ..clear()
        ..addAll(list.map((e) => Clip.fromJson(e as Map<String, dynamic>)));
      _clips.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      _clipsMtime = await clipsFile.lastModified();
    }

    final tagsFile = File(this.tagsFile);
    if (await tagsFile.exists()) {
      final raw = await tagsFile.readAsString();
      final list = jsonDecode(raw) as List<dynamic>;
      _tags
        ..clear()
        ..addAll(list.map((e) => AppTag.fromJson(e as Map<String, dynamic>)));
    }

    final settingsFile = File(settingsPath);
    if (await settingsFile.exists()) {
      final raw = await settingsFile.readAsString();
      final map = jsonDecode(raw) as Map<String, dynamic>;
      _themeMode = map['themeMode'] as String? ?? 'system';
      _exportFormat = map['exportFormat'] as String? ?? 'md';
      _exportGroup = map['exportGroup'] as bool? ?? true;
      _exportImages = map['exportImages'] as bool? ?? true;
      // 兼容旧版本：settings.json 存在但没有 demoSeeded 字段，说明是 1.1.1 之前的安装，
      // 已经种过数据了。这里默认 true，避免升级后示例数据突然又冒回来。
      // （全新安装时 settings.json 根本不存在，走不到这里，仍会正常种一次。）
      _demoSeeded = map['demoSeeded'] as bool? ?? true;
      _fetchMetadata = map['fetchMetadata'] as bool? ?? true;
      _lastSyncAt = DateTime.tryParse(map['lastSyncAt'] as String? ?? '');
      final gh = map['githubRepo'];
      if (gh is Map<String, dynamic>) {
        _githubRepo = RemoteRepo.fromJson(gh, 'github');
      }
      final ge = map['giteeRepo'];
      if (ge is Map<String, dynamic>) {
        _giteeRepo = RemoteRepo.fromJson(ge, 'gitee');
      }
    }
  }

  /// 磁盘上的数据被别人改过就重新加载。
  /// 正常情况下 singleTask 只会有这一个实例；这是兜底，防止
  /// 极端情况（进程被回收后重启、用户手动清数据）读到过期快照。
  Future<void> reloadIfChanged() async {
    if (_memoryOnly || !_ready) return;
    try {
      final file = File(clipsFile);
      if (!await file.exists()) return;
      final mtime = await file.lastModified();
      if (_clipsMtime != null && !mtime.isAfter(_clipsMtime!)) return;
      await _load();
      notifyListeners();
    } catch (_) {
      // 读不到就保持现状，不打断界面
    }
  }

  Future<void> _persistClips() async {
    if (_memoryOnly) return;
    await _atomicWrite(clipsFile, jsonEncode(_clips.map((e) => e.toJson()).toList()));
    try {
      _clipsMtime = await File(clipsFile).lastModified();
    } catch (_) {}
  }

  Future<void> _persistTags() async {
    if (_memoryOnly) return;
    await _atomicWrite(tagsFile, jsonEncode(_tags.map((e) => e.toJson()).toList()));
  }

  Future<void> _atomicWrite(String path, String content) async {
    final tmp = File('$path.tmp');
    await tmp.writeAsString(content, flush: true);
    await tmp.rename(path);
  }

  /* ------------------------------ 设置 ------------------------------ */

  String get settingsPath => '$_dir/settings.json';

  String _themeMode = 'system';
  String _exportFormat = 'md';
  bool _exportGroup = true;
  bool _exportImages = true;

  /// 是否已经种过示例数据。用来区分「首次安装」和「用户主动清空」。
  bool _demoSeeded = false;

  /// 保存链接时是否抓取网页标题（需要联网，可在设置里关闭）
  bool _fetchMetadata = true;

  /// 最近一次成功同步（推送成功 / 拉取应用成功）的时间，null 表示从未同步过
  DateTime? _lastSyncAt;

  /// 云端备份仓库配置（token 只存本机）
  /// Gitee 预填好仓库地址，用户只需要贴一次令牌
  RemoteRepo _githubRepo = const RemoteRepo(platform: 'github');
  RemoteRepo _giteeRepo = const RemoteRepo(
    platform: 'gitee',
    owner: kDefaultGiteeOwner,
    repo: kDefaultGiteeRepo,
    branch: kDefaultGiteeBranch,
  );

  String get themeMode => _themeMode;

  String get exportFormat => _exportFormat;

  bool get exportGroup => _exportGroup;

  bool get exportImages => _exportImages;

  bool get fetchMetadata => _fetchMetadata;

  DateTime? get lastSyncAt => _lastSyncAt;

  RemoteRepo get githubRepo => _githubRepo;

  RemoteRepo get giteeRepo => _giteeRepo;

  /// 至少配好一个仓库才能同步
  bool get hasRemoteRepo => _githubRepo.isConfigured || _giteeRepo.isConfigured;

  RemoteRepo repoFor(String platform) =>
      platform == 'gitee' ? _giteeRepo : _githubRepo;

  Future<void> setRemoteRepo(RemoteRepo repo) async {
    if (repo.platform == 'gitee') {
      _giteeRepo = repo;
    } else {
      _githubRepo = repo;
    }
    await _persistSettings();
    notifyListeners();
  }

  Future<void> setThemeMode(String mode) async {
    if (_themeMode == mode) return;
    _themeMode = mode;
    await _persistSettings();
    notifyListeners();
  }

  Future<void> setExportOptions({String? format, bool? group, bool? images}) async {
    if (format != null) _exportFormat = format;
    if (group != null) _exportGroup = group;
    if (images != null) _exportImages = images;
    await _persistSettings();
    notifyListeners();
  }

  Future<void> setFetchMetadata(bool value) async {
    if (_fetchMetadata == value) return;
    _fetchMetadata = value;
    await _persistSettings();
    notifyListeners();
  }

  Future<void> _persistSettings() async {
    if (_memoryOnly) return;
    await _atomicWrite(
      settingsPath,
      jsonEncode({
        'themeMode': _themeMode,
        'exportFormat': _exportFormat,
        'exportGroup': _exportGroup,
        'exportImages': _exportImages,
        'demoSeeded': _demoSeeded,
        'fetchMetadata': _fetchMetadata,
        if (_lastSyncAt != null) 'lastSyncAt': _lastSyncAt!.toIso8601String(),
        'githubRepo': _githubRepo.toJson(),
        'giteeRepo': _giteeRepo.toJson(),
      }),
    );
  }

  /// 云端备份用的载荷：结构数据 + 图片文件名清单（不含图片二进制）。
  String buildSyncPayload() {
    final images = <String>{};
    for (final clip in _clips) {
      final name = clip.imageFileName;
      if (name != null && name.isNotEmpty) images.add(name);
    }
    final data = {
      'app': 'clippings',
      'formatVersion': 1,
      'exportedAt': DateTime.now().toIso8601String(),
      'clips': _clips.map((clip) => clip.toJson()).toList(),
      'tags': _tags.map((tag) => tag.toJson()).toList(),
      'settings': {
        'themeMode': _themeMode,
        'exportFormat': _exportFormat,
        'exportGroup': _exportGroup,
        'exportImages': _exportImages,
        'fetchMetadata': _fetchMetadata,
      },
      'images': images.toList(),
    };
    return const JsonEncoder.withIndent('  ').convert(data);
  }

  /// 参与同步的设置项（白名单；同步仓库配置 / token 永远不同步）
  Map<String, dynamic> _syncableSettings() => {
        'themeMode': _themeMode,
        'exportFormat': _exportFormat,
        'exportGroup': _exportGroup,
        'exportImages': _exportImages,
        'fetchMetadata': _fetchMetadata,
      };

  /// 待同步的全部文件：每天的 YYYY-MM-DD.json + 配置 config.json
  Map<String, String> buildSyncFiles() {
    final files = buildDailySyncPayloads(_clips);
    files[kSyncConfigName] = buildConfigSyncPayload(_tags, _syncableSettings());
    return files;
  }

  /// 推到所有已配置的仓库：日期文件 + config.json，没变的文件跳过
  Future<List<SyncResult>> syncToRemotes() async {
    final files = buildSyncFiles();
    final results = <SyncResult>[];
    for (final repo in [_githubRepo, _giteeRepo]) {
      if (!repo.isConfigured) continue;
      results.add(
        await pushDailyBackups(repo, files, messagePrefix: 'clippings ${formatDate(DateTime.now())}'),
      );
    }
    if (results.isEmpty) {
      results.add(const SyncResult('云端', false, '还没有配置同步仓库'));
    }
    if (results.any((result) => result.ok)) {
      await _markSynced();
    }
    return results;
  }

  /// 记录一次成功同步的时间并落盘（推送成功 / 拉取应用成功时调用）
  Future<void> _markSynced() async {
    _lastSyncAt = DateTime.now();
    await _persistSettings();
    notifyListeners();
  }

  /// 下载远端的全部文件（日期文件 + config.json）并与本地对比，不落盘。
  Future<(PullPreview?, String?)> previewPull() async {
    for (final repo in [_githubRepo, _giteeRepo]) {
      if (!repo.isConfigured) continue;
      final (files, error) = await fetchAllDailyFiles(repo);
      if (files == null) return (null, error ?? '读取失败');
      try {
        final configRaw = files[kSyncConfigName];
        final dayFiles = {
          for (final entry in files.entries)
            if (entry.key != kSyncConfigName) entry.key: entry.value,
        };
        final parsed = parseDailySyncFiles(dayFiles);
        final config = configRaw == null ? null : parseSyncConfig(configRaw);
        // 标签优先取 config.json；老数据没有 config.json 时退回日期文件里带的 tags
        final remoteTags = config != null ? config.tags : parsed.tags;
        final remoteSettings = config?.settings ?? const <String, dynamic>{};
        final content = BackupContent(
          manifest: parsed.manifest,
          clips: parsed.clips,
          tags: remoteTags,
          images: const {},
        );
        final diff = compareClips(_clips, content.clips);
        final configDiff = compareConfig(
          localTags: _tags,
          remoteTags: remoteTags,
          localSettings: _syncableSettings(),
          remoteSettings: remoteSettings,
        );
        return (
          PullPreview(
            repo: repo,
            content: content,
            diff: diff,
            dayCount: dayFiles.length,
            configDiff: configDiff,
            remoteSettings: remoteSettings,
          ),
          null,
        );
      } catch (error) {
        return (null, '备份解析失败：$error');
      }
    }
    return (null, '还没有配置同步仓库');
  }

  /// 应用预演结果。
  /// [replace] 为 true：用远端整体覆盖本地（内容 + 标签 + 白名单设置）。
  /// [replace] 为 false：只补远端新增的内容与标签，本地已有的（含改过的）和本地设置一律保留。
  Future<int> applyPull(PullPreview preview, {required bool replace}) async {
    if (replace) {
      final total = await applyBackup(preview.content, replace: true);
      await _applySyncedSettings(preview.remoteSettings);
      await _markSynced();
      return total;
    }

    // 1) 内容：只加本地没有的
    final localIds = {for (final clip in _clips) clip.id};
    final onlyNew = preview.content.clips
        .where((clip) => !localIds.contains(clip.id))
        .toList();
    if (onlyNew.isNotEmpty) {
      final content = BackupContent(
        manifest: preview.content.manifest,
        clips: onlyNew,
        tags: const [],
        images: const {},
      );
      await applyBackup(content, replace: false);
    }

    // 2) 标签：只补本地没有的（本地已有标签的颜色 / 顺序保持不动）
    var tagsChanged = false;
    for (final tag in preview.content.tags) {
      if (_tags.any((existing) => existing.name == tag.name)) continue;
      _tags.add(tag);
      tagsChanged = true;
    }
    if (tagsChanged) {
      await _persistTags();
      notifyListeners();
    }
    await _markSynced();
    return _clips.length;
  }

  /// 把 config.json 里的白名单设置应用到本地（只在「覆盖」时调用）
  Future<void> _applySyncedSettings(Map<String, dynamic> settings) async {
    final theme = settings['themeMode'];
    if (theme is String && const ['light', 'dark', 'system'].contains(theme)) {
      _themeMode = theme;
    }
    final format = settings['exportFormat'];
    if (format is String && const ['md', 'txt'].contains(format)) {
      _exportFormat = format;
    }
    final group = settings['exportGroup'];
    if (group is bool) _exportGroup = group;
    final images = settings['exportImages'];
    if (images is bool) _exportImages = images;
    final fetch = settings['fetchMetadata'];
    if (fetch is bool) _fetchMetadata = fetch;
    await _persistSettings();
    notifyListeners();
  }

  /* ------------------------------ clips ------------------------------ */

  Future<void> addClip(Clip clip) async {
    final index = _clips.indexWhere((item) => item.id == clip.id);
    if (index >= 0) {
      _clips[index] = clip;
    } else {
      _clips.insert(0, clip);
    }
    _clips.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    await _persistClips();
    notifyListeners();
  }

  Future<void> updateClip(Clip clip) async {
    final index = _clips.indexWhere((item) => item.id == clip.id);
    if (index < 0) return;
    _clips[index] = clip;
    await _persistClips();
    notifyListeners();
  }

  /// 删除一条收藏。
  /// [keepImage] 为 true 时先留着图片，给「撤销」留余地；
  /// 撤销窗口结束后再调 [purgeImage] 清理，避免撤销回来图没了。
  Future<void> deleteClip(String id, {bool keepImage = false}) async {
    final index = _clips.indexWhere((item) => item.id == id);
    if (index < 0) return;
    final removed = _clips.removeAt(index);
    if (!keepImage && removed.imageFileName != null) {
      await purgeImage(removed.imageFileName!);
    }
    await _persistClips();
    notifyListeners();
  }

  /// 清理不再被引用的图片文件
  Future<void> purgeImage(String fileName) async {
    try {
      final file = imageFile(fileName);
      if (await file.exists()) await file.delete();
    } catch (_) {
      // 图片删不掉不影响主流程
    }
  }

  /* ------------------------------ tags ------------------------------ */

  List<TagCount> get tagCounts {
    final counts = <String, int>{};
    for (final clip in _clips) {
      for (final tag in clip.tags) {
        counts[tag] = (counts[tag] ?? 0) + 1;
      }
    }
    final colors = {for (final tag in _tags) tag.name: tag.color};
    final names = <String>{...counts.keys, ...colors.keys};
    final list = names
        .map((name) => TagCount(
              name: name,
              count: counts[name] ?? 0,
              color: colors[name] ?? 0xFF2F6A54,
            ))
        .toList()
      ..sort((a, b) => b.count != a.count ? b.count.compareTo(a.count) : a.name.compareTo(b.name));
    return list;
  }

  Future<void> ensureTags(Iterable<String> names) async {
    var changed = false;
    for (final name in names) {
      final trimmed = name.trim();
      if (trimmed.isEmpty) continue;
      if (_tags.any((tag) => tag.name == trimmed)) continue;
      _tags.add(AppTag(name: trimmed, color: _palette[_tags.length % _palette.length]));
      changed = true;
    }
    if (changed) {
      await _persistTags();
      // 标签是独立于收藏的集合：新建后必须通知界面重绘，
      // 否则「标签」页要等重启重新读盘才看得到（本次修复的 bug）。
      notifyListeners();
    }
  }

  Future<void> renameTag(String from, String to) async {
    // 固定标签不允许改名
    if (from == kFixedDoneTag) return;
    final target = to.trim();
    if (target.isEmpty || from == target) return;
    for (var i = 0; i < _clips.length; i++) {
      final clip = _clips[i];
      if (!clip.tags.contains(from)) continue;
      final next = clip.tags.map((tag) => tag == from ? target : tag).toSet().toList();
      _clips[i] = clip.copyWith(tags: next);
    }
    _tags.removeWhere((tag) => tag.name == from);
    await ensureTags([target]);
    await _persistClips();
    notifyListeners();
  }

  /// 固定标签「已完成」始终存在，老库升级时自动补上
  Future<void> _ensureFixedTag() async {
    if (_tags.any((tag) => tag.name == kFixedDoneTag)) return;
    _tags.add(const AppTag(name: kFixedDoneTag));
    await _persistTags();
  }

  Future<void> deleteTag(String name) async {
    // 固定标签不允许删除
    if (name == kFixedDoneTag) return;
    for (var i = 0; i < _clips.length; i++) {
      final clip = _clips[i];
      if (!clip.tags.contains(name)) continue;
      _clips[i] = clip.copyWith(tags: clip.tags.where((tag) => tag != name).toList());
    }
    _tags.removeWhere((tag) => tag.name == name);
    await _persistClips();
    await _persistTags();
    notifyListeners();
  }

  AppStats get stats {
    final weekAgo = DateTime.now().subtract(const Duration(days: 7));
    final byType = <ClipType, int>{ClipType.link: 0, ClipType.text: 0, ClipType.image: 0};
    var week = 0;
    var uncategorized = 0;
    for (final clip in _clips) {
      byType[clip.type] = (byType[clip.type] ?? 0) + 1;
      if (clip.createdAt.isAfter(weekAgo)) week++;
      if (clip.tags.isEmpty) uncategorized++;
    }
    return AppStats(
      total: _clips.length,
      week: week,
      uncategorized: uncategorized,
      byType: byType,
    );
  }

  Future<void> clearAll() async {
    _clips.clear();
    _tags.clear();
    if (!_memoryOnly) {
      try {
        // 图片和导出中转文件一起清；只删 clips.json 的话，
        // 用户在系统里看到的占用几乎不会变。
        // backups 故意保留：那是用户主动做的恢复副本，清掉就再也回不来了。
        for (final name in ['images', 'exports']) {
          final dir = Directory('$_dir/$name');
          if (!await dir.exists()) continue;
          for (final entity in dir.listSync()) {
            if (entity is File) {
              try {
                await entity.delete();
              } catch (_) {}
            }
          }
        }
        for (final path in [clipsFile, tagsFile]) {
          final file = File(path);
          if (await file.exists()) await file.delete();
        }
      } catch (_) {}
    }
    // 记住「已经种过」：清空是用户的明确意图，重启后不该把示例数据补回来
    _demoSeeded = true;
    await _persistSettings();
    notifyListeners();
  }

  /* ------------------------------ 示例数据 ------------------------------ */

  static const _palette = [
    0xFF2F6A54,
    0xFF6E8F7C,
    0xFF9AAE9F,
    0xFFC1A47C,
    0xFF8C8A80,
    0xFFB5B0A2,
  ];

  Future<void> seedDemo({bool silent = false}) async {
    final now = DateTime.now();
    final demo = <Clip>[
      Clip(
        id: 'seed-link-1',
        type: ClipType.link,
        title: '如何用一张卡片整理零散灵感',
        summary: '把刷到的好内容先存下来，再用标签慢慢归位。',
        source: '少数派 · sspai.com',
        url: 'https://sspai.com/post/84217',
        domain: 'sspai.com',
        tags: const ['效率工具', '待读'],
        createdAt: now.subtract(const Duration(hours: 2)),
      ),
      Clip(
        id: 'seed-text-1',
        type: ClipType.text,
        title: '读到的一段话，先存下来',
        summary: '「信息的价值不在于收藏那一刻，而在于重新找到它的那一刻。」',
        source: '微信 · 11:08',
        url: '',
        domain: '',
        tags: const ['摘录'],
        createdAt: now.subtract(const Duration(hours: 5)),
      ),
      Clip(
        id: 'seed-image-1',
        type: ClipType.image,
        title: '周末在颐和路拍到的光',
        summary: '那天下午的光刚好落在梧桐叶上，路边全是老房子。',
        source: '小红书 · 09:24',
        url: '',
        domain: '',
        tags: const ['摄影'],
        createdAt: now.subtract(const Duration(hours: 8)),
      ),
      Clip(
        id: 'seed-link-2',
        type: ClipType.link,
        title: '南京颐和路的一条 City Walk 路线',
        summary: '从公馆区走到先锋书店，全程 4 公里，适合下午出发。',
        source: '少数派 · sspai.com',
        url: 'https://sspai.com/post/85120',
        domain: 'sspai.com',
        tags: const ['旅行'],
        createdAt: now.subtract(const Duration(hours: 26)),
      ),
    ];

    for (final clip in demo) {
      final index = _clips.indexWhere((item) => item.id == clip.id);
      if (index >= 0) {
        _clips[index] = clip;
      } else {
        _clips.add(clip);
      }
    }
    _clips.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    await ensureTags(demo.expand((clip) => clip.tags));
    _demoSeeded = true;
    await _persistClips();
    await _persistSettings();
    if (!silent) notifyListeners();
  }

  /// 把分享进来的图片归位到 images 目录，返回文件名
  Future<String?> adoptImage(String sourcePath) async {
    try {
      final file = File(sourcePath);
      if (!await file.exists()) return null;
      final name = 'img_${DateTime.now().millisecondsSinceEpoch}.jpg';
      final target = File('$_dir/images/$name');
      await target.parent.create(recursive: true);
      await file.copy(target.path);
      if (file.path != target.path) {
        try {
          await file.delete();
        } catch (_) {}
      }
      return name;
    } catch (_) {
      return null;
    }
  }

  /* ------------------------------ 备份与恢复 ------------------------------ */

  /// 备份、导出目录下的旧文件清理。
  /// 这两类文件都在应用私有目录里，用户平时看不见，但会一直累积：
  /// 备份包带图片，一份可能几十 MB；导出文件每次分享都会留一份。
  /// 不清理的话「应用占用」会越用越大，而用户根本不知道空间被谁吃了。
  Future<void> _pruneFiles(Directory dir, {required int keep, String? suffix}) async {
    if (_memoryOnly) return;
    try {
      if (!await dir.exists()) return;
      final files = <File>[];
      await for (final entity in dir.list()) {
        if (entity is File) {
          if (suffix == null || entity.path.toLowerCase().endsWith(suffix)) {
            files.add(entity);
          }
        }
      }
      if (files.length <= keep) return;
      final stamped = <(File, DateTime)>[];
      for (final file in files) {
        try {
          stamped.add((file, await file.lastModified()));
        } catch (_) {}
      }
      stamped.sort((a, b) => b.$2.compareTo(a.$2));
      for (final entry in stamped.skip(keep)) {
        try {
          await entry.$1.delete();
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// 备份只留最近 [keep] 份（默认 3），最新的那份一定保留
  Future<void> pruneBackups({int keep = 3}) =>
      _pruneFiles(Directory('$_dir/backups'), keep: keep, suffix: '.zip');

  /// 导出文件只留最近 [keep] 份（默认 5）
  Future<void> pruneExports({int keep = 5}) =>
      _pruneFiles(Directory('$_dir/exports'), keep: keep);

  /// 打一个备份包（收藏 + 标签 + 图片），写到 backups/ 下并返回文件
  Future<File> createBackup() async {
    final now = DateTime.now();
    final images = <String, List<int>>{};
    for (final clip in _clips) {
      final name = clip.imageFileName;
      if (name == null || images.containsKey(name)) continue;
      final file = imageFile(name);
      if (!await file.exists()) continue;
      images[name] = await file.readAsBytes();
    }

    final entries = buildBackupEntries(clips: _clips, tags: _tags, images: images, now: now);
    final dir = Directory('$_dir/backups');
    await dir.create(recursive: true);
    final file = File('${dir.path}/${buildBackupFileName(now)}');
    await file.writeAsBytes(buildZipArchive(entries), flush: true);
    // 备份包带图片，一份可能几十 MB；只留最近 3 份，最新的这份一定在
    await pruneBackups();
    return file;
  }

  /// 读取并解析一个备份文件
  Future<BackupContent> readBackupFile(String path) async {
    final file = File(path);
    if (!await file.exists()) throw const BackupException('备份文件不存在');
    final length = await file.length();
    if (length > 200 * 1024 * 1024) {
      throw const BackupException('备份文件超过 200 MB，暂不支持导入');
    }
    final bytes = await file.readAsBytes();
    try {
      return parseBackup(unzipArchive(bytes));
    } on ZipFormatException catch (error) {
      throw BackupException('备份包无法解开：${error.message}');
    }
  }

  /// 应用备份。[replace] 为 true 时清空本地再写入，否则按 id 合并。
  /// 返回导入后的总条数。
  Future<int> applyBackup(BackupContent content, {required bool replace}) async {
    if (replace) {
      _clips.clear();
      _tags.clear();
      try {
        final dir = Directory('$_dir/images');
        if (await dir.exists()) {
          for (final entity in dir.listSync()) {
            if (entity is File) {
              try {
                await entity.delete();
              } catch (_) {}
            }
          }
        }
      } catch (_) {}
    }

    await Directory('$_dir/images').create(recursive: true);
    for (final entry in content.images.entries) {
      // 文件名来自外部包，落地前再挡一次路径跳转
      if (entry.key.isEmpty || entry.key.contains('/') || entry.key.contains('..')) continue;
      try {
        final target = File('$_dir/images/${entry.key}');
        await target.writeAsBytes(entry.value, flush: true);
      } catch (_) {}
    }

    final nextClips = replace ? [...content.clips] : mergeClips(_clips, content.clips);
    final nextTags = replace ? [...content.tags] : mergeTags(_tags, content.tags);
    nextClips.sort((a, b) => b.createdAt.compareTo(a.createdAt));

    _clips
      ..clear()
      ..addAll(nextClips);
    _tags
      ..clear()
      ..addAll(nextTags);

    // 导入过真实数据，之后不该再自动种示例数据
    _demoSeeded = true;
    await _persistClips();
    await _persistTags();
    await _persistSettings();
    notifyListeners();
    return _clips.length;
  }
}
