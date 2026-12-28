/// 06 批量导出：日期多选 + 内容勾选（单选/全选）、md/txt、图片打包、文件预览、悬浮导出。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import '../bridge.dart';
import '../core.dart';
import '../models.dart';
import '../store.dart';
import '../theme.dart';
import '../widgets.dart';
import '../zip.dart';
import 'done_page.dart';

class ExportPage extends StatefulWidget {
  const ExportPage({super.key});

  @override
  State<ExportPage> createState() => _ExportPageState();
}

class _ExportPageState extends State<ExportPage> {
  /// 已展开的日期（YYYY-MM-DD）。点日期行在展开 / 收起之间切换，不改勾选
  final Set<String> _expandedKeys = <String>{};

  /// 选中的标签。空集合表示不限标签；选中多个时命中任意一个即可
  final Set<String> _filterTags = <String>{};

  /// 勾选的内容 id，跨日期汇总
  final Set<String> _pickedIds = <String>{};

  bool _initialized = false;
  bool _busy = false;
  bool _syncing = false;

  /// 第一次进页面默认查看今天（并勾选当天）；之后清理失效的日期与勾选。
  void _syncSelection(List<ExportDateGroup> groups) {
    if (!_initialized) {
      _initialized = true;
      final key = defaultExportDateKey(groups);
      if (key != null) {
        _expandedKeys.add(key);
        final group = _group(groups, key);
        if (group != null) {
          _pickedIds.addAll(group.clips.map((clip) => clip.id));
        }
      }
      return;
    }

    final validKeys = groups.map((group) => group.key).toSet();
    _expandedKeys.removeWhere((key) => !validKeys.contains(key));

    final validIds = <String>{
      for (final group in groups) ...group.clips.map((clip) => clip.id),
    };
    _pickedIds.removeWhere((id) => !validIds.contains(id));
  }

  ExportDateGroup? _group(List<ExportDateGroup> groups, String? key) {
    if (key == null) return null;
    for (final group in groups) {
      if (group.key == key) return group;
    }
    return null;
  }

  /// 某个日期分组里，当前标签筛选下可见的条目
  List<Clip> _visibleClips(ExportDateGroup group) =>
      filterClipsByTags(group.clips, _filterTags);

  /// 当前筛选下所有可见条目（计数用）
  List<Clip> _allVisibleClips(List<ExportDateGroup> groups) => [
        for (final group in groups) ..._visibleClips(group),
      ];

  /// 真正要导出的内容：命中筛选且被勾选的条目（可跨多天）
  List<Clip> get _selectedClips {
    final groups = groupByExportDate(ClipStore.instance.clips);
    return [
      for (final group in groups)
        ..._visibleClips(group).where((clip) => _pickedIds.contains(clip.id)),
    ];
  }

  /// 点日期行：展开 / 收起当天的收藏，不改勾选
  void _toggleExpanded(String key) {
    setState(() {
      if (!_expandedKeys.remove(key)) _expandedKeys.add(key);
    });
  }

  /// 树形展开区：缩进显示当天的收藏，顶部带「全选这一天」
  Widget _expandedArea(ExportDateGroup group) {
    final c = context.colors;
    final visible = _visibleClips(group);
    if (visible.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 0, 10),
        child: Text(
          _filterTags.isEmpty ? '这一天没有内容' : '这一天没有带「${_filterTags.join(' / ')}」的内容',
          style: TextStyle(fontSize: 11, height: 1.6, color: c.sub),
        ),
      );
    }
    final picked = visible.where((clip) => _pickedIds.contains(clip.id)).length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 0, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (visible.length > 1)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => _setGroupChecked(group),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 30),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                ),
                icon: Icon(
                  picked == visible.length
                      ? Icons.check_circle_rounded
                      : Icons.done_all_rounded,
                  size: 15,
                ),
                label: Text(
                  picked == visible.length ? '取消这一天' : '全选这一天',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ),
          for (final clip in visible)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: ClipCard(
                clip: clip,
                selectable: true,
                selected: _pickedIds.contains(clip.id),
                onTap: () => _toggleClip(clip),
              ),
            ),
        ],
      ),
    );
  }

  /// 三态：true 全部选中 / null 部分选中 / false 未选
  bool? _groupCheckState(ExportDateGroup group) {
    final visible = _visibleClips(group);
    if (visible.isEmpty) return false;
    final picked = visible.where((clip) => _pickedIds.contains(clip.id)).length;
    if (picked == 0) return false;
    if (picked == visible.length) return true;
    return null;
  }

  /// 点日期勾选框：未选或部分 → 全选当天；全选 → 取消当天
  void _setGroupChecked(ExportDateGroup group) {
    final visible = _visibleClips(group);
    final state = _groupCheckState(group);
    setState(() {
      if (state == true) {
        _pickedIds.removeAll(visible.map((clip) => clip.id));
      } else {
        _pickedIds.addAll(visible.map((clip) => clip.id));
      }
    });
  }

  void _toggleClip(Clip clip) {
    setState(() {
      if (_pickedIds.contains(clip.id)) {
        _pickedIds.remove(clip.id);
      } else {
        _pickedIds.add(clip.id);
      }
    });
  }

  /// 所有日期是否都已全选（只算当前筛选下可见的条目）
  bool _allDatesChecked(List<ExportDateGroup> groups) {
    final visible = _allVisibleClips(groups);
    return visible.isNotEmpty && visible.every((clip) => _pickedIds.contains(clip.id));
  }

  /// 全选 / 取消全选所有日期
  void _toggleAllDates(List<ExportDateGroup> groups) {
    final visible = _allVisibleClips(groups);
    final allChecked = _allDatesChecked(groups);
    setState(() {
      if (allChecked) {
        _pickedIds.removeAll(visible.map((clip) => clip.id));
      } else {
        _pickedIds.addAll(visible.map((clip) => clip.id));
      }
    });
  }

  void _toggleFilterTag(String name) {
    setState(() {
      if (_filterTags.contains(name)) {
        _filterTags.remove(name);
      } else {
        _filterTags.add(name);
      }
    });
  }

  /// 当前选中内容里，真实存在于磁盘的图片（文件名 → 文件）
  Future<Map<String, File>> _collectImages(List<Clip> clips) async {
    final store = ClipStore.instance;
    final result = <String, File>{};
    for (final clip in clips) {
      final name = clip.imageFileName;
      if (name == null || result.containsKey(name)) continue;
      final file = store.imageFile(name);
      if (await file.exists()) result[name] = file;
    }
    return result;
  }

  String get _baseName {
    final keys = [
      for (final clip in _selectedClips) formatDate(clip.createdAt),
    ].toSet().toList()
      ..sort();
    return buildExportBaseNameForKeys(keys);
  }

  ExportPlan _plan() {
    final store = ClipStore.instance;
    return planExport(
      _selectedClips,
      format: store.exportFormat,
      groupByTime: store.exportGroup,
      includeImages: store.exportImages,
      baseName: _baseName,
    );
  }

  String _preview() {
    final clips = _selectedClips;
    if (clips.isEmpty) return '还没有勾选内容。';
    final lines = _plan().content.split('\n');
    final head = lines.take(14).join('\n');
    return lines.length > 14 ? '$head\n…' : head;
  }

  Future<void> _export() async {
    final clips = _selectedClips;
    if (clips.isEmpty) return;
    setState(() => _busy = true);
    final store = ClipStore.instance;
    try {
      final dir = Directory('${store.dataDir}/exports');
      await dir.create(recursive: true);

      final images = store.exportImages ? await _collectImages(clips) : <String, File>{};
      final now = DateTime.now();
      // hasImages 用「真实存在的图片」判断，避免勾了开关但图已丢失时产出空包
      // baseName 只影响文件名；正文里的「今天/昨天」仍按真实当前时间分组
      final plan = planExport(
        clips,
        format: store.exportFormat,
        groupByTime: store.exportGroup,
        includeImages: store.exportImages,
        hasImages: images.isNotEmpty,
        now: now,
        baseName: _baseName,
      );

      final file = File('${dir.path}/${plan.fileName}');
      if (plan.asZip) {
        // 正文与 images/ 同在一个压缩包里；正文里的 `![](images/xxx.jpg)`
        // 是相对路径，解压后直接能显示。
        final entries = <ZipEntry>[
          ZipEntry(plan.textFileName, utf8.encode(plan.content), modified: now),
        ];
        for (final entry in images.entries) {
          final bytes = await entry.value.readAsBytes();
          var modified = now;
          try {
            modified = await entry.value.lastModified();
          } catch (_) {}
          entries.add(ZipEntry('images/${entry.key}', bytes, modified: modified));
        }
        await file.writeAsBytes(buildZipArchive(entries), flush: true);
      } else {
        await file.writeAsString(plan.content, flush: true);
      }

      final size = await file.length();
      // 导出目录只是给系统分享用的中转站，留最近几份就够，别一直涨
      await store.pruneExports();
      final shared = await Bridge.shareFile(file.path, plan.mime, title: plan.fileName);

      if (!mounted) return;
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => DonePage(
            fileName: plan.fileName,
            filePath: file.path,
            byteSize: size,
            count: clips.length,
            format: plan.asZip ? 'zip' : store.exportFormat,
            shared: shared,
            imageCount: images.length,
          ),
        ),
      );
    } catch (error) {
      if (mounted) showToast(context, '导出失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 把全部数据推到已配置的远程仓库
  Future<void> _syncToCloud() async {
    final store = ClipStore.instance;
    if (!store.hasRemoteRepo) {
      showToast(context, '还没配置同步仓库，去「设置 → 云端同步」填一下');
      return;
    }
    setState(() => _syncing = true);
    try {
      final results = await store.syncToRemotes();
      if (!mounted) return;
      final failed = results.where((result) => !result.ok).toList();
      if (failed.isEmpty) {
        final names = results.map((result) => result.label).join('、');
        showToast(context, '已同步到 $names');
      } else {
        showToast(context, '${failed.first.label}：${failed.first.message}');
      }
    } catch (error) {
      if (mounted) showToast(context, '同步失败：$error');
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  /// 从远程拉回：先比对差异，再让用户决定怎么合并
  Future<void> _pullFromCloud() async {
    final store = ClipStore.instance;
    if (!store.hasRemoteRepo) {
      showToast(context, '还没配置同步仓库，去「设置 → 云端同步」填一下');
      return;
    }
    setState(() => _syncing = true);
    try {
      final (preview, error) = await store.previewPull();
      if (!mounted) return;
      if (preview == null) {
        showToast(context, error ?? '读取失败');
        return;
      }
      final choice = await _showPullDiff(preview);
      if (choice == null || !mounted) return;
      final total = await store.applyPull(preview, replace: choice == 'replace');
      if (!mounted) return;
      showToast(
        context,
        choice == 'replace' ? '已用远程覆盖本地，共 $total 条' : '已补入远程新增，当前共 $total 条',
      );
    } catch (error) {
      if (mounted) showToast(context, '更新失败：$error');
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<String?> _showPullDiff(PullPreview preview) {
    final c = context.colors;
    final diff = preview.diff;
    final newTitles = diff.remoteOnly.take(5).map((clip) => '· ${clip.title}').join('\n');
    final localCount = ClipStore.instance.clips.length;

    return showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          '${preview.repo.label} 与本地对比',
          style: const TextStyle(fontSize: 16),
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '远端 ${preview.dayCount} 个日期文件 · ${diff.remoteTotal} 条 · 本地 $localCount 条',
                style: TextStyle(fontSize: 12, color: c.sub),
              ),
              const SizedBox(height: 10),
              _diffRow('远程新增', '${diff.remoteOnly.length} 条', '本地没有，加进来'),
              _diffRow('内容不同', '${diff.changed.length} 条', '两边都有，内容不一样'),
              _diffRow('只在本地', '${diff.localOnly.length} 条', '远程没有，本地留着'),
              _diffRow('完全一致', '${diff.sameCount} 条', '不用动'),
              if (newTitles.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text('新增内容包括：', style: TextStyle(fontSize: 12, color: c.ink)),
                const SizedBox(height: 4),
                Text(newTitles, style: TextStyle(fontSize: 11, height: 1.5, color: c.sub)),
                if (diff.remoteOnly.length > 5)
                  Text(
                    '等 ${diff.remoteOnly.length} 条',
                    style: TextStyle(fontSize: 11, color: c.weak),
                  ),
              ],
              if (diff.changed.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(
                  '选「覆盖」会把这 ${diff.changed.length} 条的本地修改换成远程版本。',
                  style: TextStyle(fontSize: 11, height: 1.5, color: c.accent),
                ),
              ],
              if (!preview.configDiff.identical) ...[
                const SizedBox(height: 10),
                Text('配置（config.json）', style: TextStyle(fontSize: 12, color: c.ink)),
                const SizedBox(height: 4),
                if (preview.configDiff.remoteOnlyTags.isNotEmpty)
                  Text(
                    '远端多 ${preview.configDiff.remoteOnlyTags.length} 个标签：'
                    '${preview.configDiff.remoteOnlyTags.take(5).join('、')}'
                    '${preview.configDiff.remoteOnlyTags.length > 5 ? ' 等' : ''}',
                    style: TextStyle(fontSize: 11, height: 1.5, color: c.sub),
                  ),
                if (preview.configDiff.localOnlyTags.isNotEmpty)
                  Text(
                    '本地独有 ${preview.configDiff.localOnlyTags.length} 个标签：'
                    '${preview.configDiff.localOnlyTags.take(5).join('、')}'
                    '${preview.configDiff.localOnlyTags.length > 5 ? ' 等' : ''}',
                    style: TextStyle(fontSize: 11, height: 1.5, color: c.sub),
                  ),
                if (preview.configDiff.changedSettings.isNotEmpty)
                  Text(
                    '设置不同：${preview.configDiff.changedSettings.length} 项'
                    '（${preview.configDiff.changedSettings.join('、')}）',
                    style: TextStyle(fontSize: 11, height: 1.5, color: c.sub),
                  ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          if (!diff.identical || preview.configDiff.hasChanges)
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop('merge'),
              child: const Text('只补远程新增'),
            ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop('replace'),
            child: const Text('用远程覆盖本地'),
          ),
        ],
      ),
    );
  }

  Widget _diffRow(String title, String count, String note) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          SizedBox(
            width: 68,
            child: Text(title, style: TextStyle(fontSize: 12, color: c.ink)),
          ),
          Text(
            count,
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.ink),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(note, style: TextStyle(fontSize: 11, color: c.weak)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final accentFg =
        Theme.of(context).brightness == Brightness.dark ? const Color(0xFF151917) : Colors.white;
    final store = ClipStore.instance;

    return Scaffold(
      backgroundColor: c.bg,
      body: ListenableBuilder(
        listenable: store,
        builder: (context, _) {
          final groups = groupByExportDate(store.clips);
          _syncSelection(groups);

          final allDatesSelected = _allDatesChecked(groups);
          final allVisible = _allVisibleClips(groups);
          final totalCount = allVisible.length;
          final selectedCount = allVisible
              .where((clip) => _pickedIds.contains(clip.id))
              .length;

          return SafeArea(
            bottom: false,
            child: Stack(
              children: [
                ListView(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 220),
                  children: [
                    PageHeader(
                      eyebrow: '批量导出',
                      title: '导出内容',
                      action: PopupMenuButton<String>(
                        enabled: !_syncing,
                        onSelected: (value) {
                          if (value == 'pull') {
                            _pullFromCloud();
                          } else {
                            _syncToCloud();
                          }
                        },
                        itemBuilder: (context) => const [
                          PopupMenuItem(
                            value: 'pull',
                            child: Text('从远程更新到本地', style: TextStyle(fontSize: 13)),
                          ),
                          PopupMenuItem(
                            value: 'push',
                            child: Text('推送到远程', style: TextStyle(fontSize: 13)),
                          ),
                        ],
                        child: Container(
                          height: 34,
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          decoration: BoxDecoration(
                            color: c.accent,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (_syncing)
                                SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: accentFg,
                                  ),
                                )
                              else
                                Icon(Icons.sync_rounded, size: 16, color: accentFg),
                              const SizedBox(width: 6),
                              Text(
                                '同步',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: accentFg,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '日期定范围，标签缩内容，两者可以叠加。',
                      style: TextStyle(fontSize: 12, height: 1.6, color: c.sub),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Icon(Icons.cloud_done_outlined, size: 13, color: c.weak),
                        const SizedBox(width: 4),
                        Text(
                          store.lastSyncAt == null
                              ? '最近同步：还没同步过'
                              : '最近同步：${formatDateTime(store.lastSyncAt!)}',
                          style: TextStyle(fontSize: 11, color: c.weak),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    SectionHeader(
                      title: '选择日期',
                      trailing: groups.isEmpty
                          ? null
                          : '已选 $selectedCount / 共 $totalCount 条',
                    ),
                    if (groups.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton.icon(
                            onPressed: () => _toggleAllDates(groups),
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(horizontal: 8),
                              minimumSize: const Size(0, 30),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              visualDensity: VisualDensity.compact,
                            ),
                            icon: Icon(
                              allDatesSelected
                                  ? Icons.check_circle_rounded
                                  : Icons.done_all_rounded,
                              size: 15,
                            ),
                            label: Text(
                              allDatesSelected ? '取消全选' : '全选所有日期',
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                        ),
                      ),
                    if (groups.isEmpty)
                      const EmptyView(
                        icon: Icons.ios_share_rounded,
                        title: '还没有内容可导出',
                        description: '先存几条收藏，再回来打包成 Markdown 或纯文本。',
                      )
                    else
                      for (final group in groups) ...[
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: _DateRow(
                            label: group.label,
                            date: group.key,
                            count: _visibleClips(group).length,
                            checked: _groupCheckState(group),
                            expanded: _expandedKeys.contains(group.key),
                            onTap: () => _toggleExpanded(group.key),
                            onCheck: () => _setGroupChecked(group),
                          ),
                        ),
                        if (_expandedKeys.contains(group.key)) _expandedArea(group),
                      ],
                    if (store.tags.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      SectionHeader(
                        title: '筛选标签',
                        trailing: _filterTags.isEmpty ? '不选则不限' : '已选 ${_filterTags.length} 个',
                      ),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          for (final tag in store.tags)
                            TagPill(
                              label: _filterTags.contains(tag.name) ? '✓ ${tag.name}' : tag.name,
                              ghost: !_filterTags.contains(tag.name),
                              onTap: () => _toggleFilterTag(tag.name),
                            ),
                        ],
                      ),
                    ],
                    const SectionHeader(title: '导出格式'),
                    Row(
                      children: [
                        Expanded(
                          child: _FormatCard(
                            title: 'Markdown .md',
                            subtitle: '含标题、标签、原文链接',
                            active: store.exportFormat == 'md',
                            onTap: () => store.setExportOptions(format: 'md'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _FormatCard(
                            title: '纯文本 .txt',
                            subtitle: '仅正文，体积最小',
                            active: store.exportFormat == 'txt',
                            onTap: () => store.setExportOptions(format: 'txt'),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    _SwitchRow(
                      label: '包含图片（自动打包成 zip）',
                      value: store.exportImages,
                      onChanged: (v) => store.setExportOptions(images: v),
                    ),
                    _SwitchRow(
                      label: '按收藏时间分组',
                      value: store.exportGroup,
                      onChanged: (v) => store.setExportOptions(group: v),
                    ),
                    const SectionHeader(title: '文件预览', trailing: '前 14 行'),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: c.soft,
                        borderRadius: BorderRadius.circular(AppRadii.row),
                      ),
                      child: Text(
                        _preview(),
                        style: TextStyle(fontSize: 11, height: 1.7, color: c.ink, fontFamily: 'monospace'),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      '无图片导出 .md / .txt；勾选内容含图片时导出 .zip，解压后正文可直接看到配图。',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 11, color: c.weak),
                    ),
                  ],
                ),
                if (selectedCount > 0 || _busy)
                  Positioned(
                    left: 20,
                    right: 20,
                    bottom: 96,
                    child: SizedBox(
                      height: 50,
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: c.accent,
                          foregroundColor: Theme.of(context).brightness == Brightness.dark
                              ? const Color(0xFF151917)
                              : Colors.white,
                          elevation: 8,
                          shadowColor: Colors.black.withValues(alpha: 0.28),
                          shape: const StadiumBorder(),
                        ),
                        onPressed: (_busy || selectedCount == 0) ? null : _export,
                        icon: _busy
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.ios_share_rounded, size: 18),
                        label: Text(
                          _busy
                              ? '正在生成…'
                              : (selectedCount == 0
                                  ? '先勾选要导出的内容'
                                  : '导出 $selectedCount / $totalCount 条'),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// 日期节点：左边三态勾选框，点行本身展开 / 收起当天的收藏（树形分支）
class _DateRow extends StatelessWidget {
  final String label;
  final String date;
  final int count;
  final bool? checked;
  final bool expanded;
  final VoidCallback onTap;
  final VoidCallback onCheck;

  const _DateRow({
    required this.label,
    required this.date,
    required this.count,
    required this.checked,
    required this.expanded,
    required this.onTap,
    required this.onCheck,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;

    return Material(
      color: expanded ? c.accentSoft : c.card,
      borderRadius: BorderRadius.circular(AppRadii.row),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadii.row),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadii.row),
            border: Border.all(color: expanded ? c.accent : c.line, width: expanded ? 1.4 : 1),
          ),
          child: Row(
            children: [
              Checkbox(
                value: checked,
                tristate: true,
                onChanged: (_) => onCheck(),
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.ink),
                    ),
                    const SizedBox(height: 2),
                    Text(date, style: TextStyle(fontSize: 11, color: c.weak)),
                  ],
                ),
              ),
              Text('$count 条', style: TextStyle(fontSize: 11, color: c.sub)),
              const SizedBox(width: 4),
              AnimatedRotation(
                turns: expanded ? 0.5 : 0,
                duration: const Duration(milliseconds: 160),
                child: Icon(Icons.expand_more_rounded, size: 20, color: c.weak),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FormatCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final bool active;
  final VoidCallback onTap;

  const _FormatCard({
    required this.title,
    required this.subtitle,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: active ? c.accentSoft : c.card,
          borderRadius: BorderRadius.circular(AppRadii.row),
          border: Border.all(color: active ? c.accent : c.line, width: active ? 1.5 : 1),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: active ? c.accent : c.ink,
              ),
            ),
            const SizedBox(height: 4),
            Text(subtitle, style: TextStyle(fontSize: 10, height: 1.5, color: active ? c.sub : c.weak)),
          ],
        ),
      ),
    );
  }
}

class _SwitchRow extends StatelessWidget {
  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;

  const _SwitchRow({required this.label, required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(child: Text(label, style: TextStyle(fontSize: 12, color: c.ink))),
          Switch(
            value: value,
            onChanged: onChanged,
            activeThumbColor: Theme.of(context).brightness == Brightness.dark
                ? const Color(0xFF151917)
                : Colors.white,
            activeTrackColor: c.accent,
          ),
        ],
      ),
    );
  }
}
