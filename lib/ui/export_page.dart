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
  /// 选中的日期 key（YYYY-MM-DD），支持多选
  final Set<String> _selectedKeys = <String>{};

  /// 选中的标签。空集合表示不限标签；选中多个时命中任意一个即可
  final Set<String> _filterTags = <String>{};

  /// 勾选的内容 id。跨日期汇总，只保留仍属于选中日期的那些
  final Set<String> _pickedIds = <String>{};

  bool _initialized = false;
  bool _busy = false;
  bool _syncing = false;

  /// 第一次进页面默认选今天（今天没数据就退到最近有数据的一天）；
  /// 之后只做两件事：清掉已被删空的日期、清掉失效的勾选。
  void _syncSelection(List<ExportDateGroup> groups) {
    if (!_initialized) {
      _initialized = true;
      final key = defaultExportDateKey(groups);
      if (key != null) {
        _selectedKeys.add(key);
        final group = _group(groups, key);
        if (group != null) _pickedIds.addAll(group.clips.map((clip) => clip.id));
      }
      return;
    }

    final validKeys = groups.map((group) => group.key).toSet();
    // 只清理被删空的日期。用户主动取消到一天不剩时保持空状态，
    // 否则「先取消今天、再选别的日期」会被自动回退打断。
    _selectedKeys.removeWhere((key) => !validKeys.contains(key));

    final validIds = <String>{};
    for (final group in groups) {
      if (!_selectedKeys.contains(group.key)) continue;
      validIds.addAll(group.clips.map((clip) => clip.id));
    }
    _pickedIds.removeWhere((id) => !validIds.contains(id));
  }

  ExportDateGroup? _group(List<ExportDateGroup> groups, String? key) {
    if (key == null) return null;
    for (final group in groups) {
      if (group.key == key) return group;
    }
    return null;
  }

  /// 选中的日期分组，保持「新 → 旧」的顺序
  List<ExportDateGroup> get _selectedGroups {
    final groups = groupByExportDate(ClipStore.instance.clips);
    return groups.where((group) => _selectedKeys.contains(group.key)).toList();
  }

  /// 某个日期分组里，当前标签筛选下可见的条目
  List<Clip> _visibleClips(ExportDateGroup group) =>
      filterClipsByTags(group.clips, _filterTags);

  /// 真正要导出的内容：选中日期里、命中标签筛选、且被勾选的条目
  List<Clip> get _selectedClips {
    final result = <Clip>[];
    for (final group in _selectedGroups) {
      result.addAll(_visibleClips(group).where((clip) => _pickedIds.contains(clip.id)));
    }
    return result;
  }

  /// 点日期：选中/取消。选中时默认把当天全部加入，取消时把当天全部移出，
  /// 这样「选日期＝导出那天全部」仍然成立，同时可以再逐条取消。
  void _toggleDate(ExportDateGroup group) {
    setState(() {
      if (_selectedKeys.contains(group.key)) {
        _selectedKeys.remove(group.key);
        _pickedIds.removeAll(group.clips.map((clip) => clip.id));
      } else {
        _selectedKeys.add(group.key);
        _pickedIds.addAll(group.clips.map((clip) => clip.id));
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

  /// 全选只作用于当前筛选下可见的条目
  bool _allPicked(ExportDateGroup group) {
    final visible = _visibleClips(group);
    return visible.isNotEmpty && visible.every((clip) => _pickedIds.contains(clip.id));
  }

  void _toggleGroupAll(ExportDateGroup group) {
    final visible = _visibleClips(group);
    setState(() {
      if (_allPicked(group)) {
        _pickedIds.removeAll(visible.map((clip) => clip.id));
      } else {
        _pickedIds.addAll(visible.map((clip) => clip.id));
      }
    });
  }

  /// 全选所有日期：只把当前标签筛选下可见的条目加进来
  void _toggleAllDates(List<ExportDateGroup> groups) {
    final allSelected = groups.every((group) => _selectedKeys.contains(group.key));
    setState(() {
      if (allSelected) {
        _selectedKeys.clear();
        _pickedIds.clear();
      } else {
        for (final group in groups) {
          _selectedKeys.add(group.key);
          _pickedIds.addAll(_visibleClips(group).map((clip) => clip.id));
        }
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

  String get _baseName => buildExportBaseNameForKeys(_selectedKeys);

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
    if (_selectedKeys.isEmpty) return;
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
                '远程 ${diff.remoteTotal} 条 · 本地 $localCount 条',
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
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          if (!diff.identical)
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

          final allDatesSelected =
              groups.isNotEmpty && groups.every((group) => _selectedKeys.contains(group.key));
          final selectedGroups = groups.where((group) => _selectedKeys.contains(group.key)).toList();
          // 只有当前筛选下还有内容的日期才值得展示
          final visibleGroups = [
            for (final group in selectedGroups)
              if (_visibleClips(group).isNotEmpty) group,
          ];
          final selectedCount = <Clip>[
            for (final group in visibleGroups)
              ..._visibleClips(group).where((clip) => _pickedIds.contains(clip.id)),
          ].length;
          final selectedLabel = selectedCount == 0
              ? '还没有勾选内容'
              : '$selectedCount 条 · ${visibleGroups.length} 天';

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
                    const SizedBox(height: 14),
                    SectionHeader(
                      title: '选择日期',
                      trailing: groups.isEmpty
                          ? null
                          : '已选 ${_selectedKeys.length} 天 / 共 ${groups.length} 天',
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
                      for (final group in groups)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: _DateRow(
                            label: group.label,
                            date: group.key,
                            count: group.count,
                            active: _selectedKeys.contains(group.key),
                            onTap: () => _toggleDate(group),
                          ),
                        ),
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
                    if (selectedGroups.isNotEmpty && visibleGroups.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Text(
                          '这些日期里没有带「${_filterTags.join(' / ')}」的内容，换个标签或取消筛选试试。',
                          style: TextStyle(fontSize: 12, height: 1.7, color: c.sub),
                        ),
                      ),
                    if (visibleGroups.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      const SectionHeader(title: '导出内容'),
                      for (final group in visibleGroups) ...[
                        _GroupHeader(
                          group: group,
                          total: _visibleClips(group).length,
                          pickedCount: _visibleClips(group)
                              .where((clip) => _pickedIds.contains(clip.id))
                              .length,
                          allPicked: _allPicked(group),
                          onToggleAll: () => _toggleGroupAll(group),
                        ),
                        for (final clip in _visibleClips(group))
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
                if (_selectedKeys.isNotEmpty)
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
                              : (selectedCount == 0 ? '先勾选要导出的内容' : '导出 $selectedLabel'),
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

class _DateRow extends StatelessWidget {
  final String label;
  final String date;
  final int count;
  final bool active;
  final VoidCallback onTap;

  const _DateRow({
    required this.label,
    required this.date,
    required this.count,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      color: c.card,
      borderRadius: BorderRadius.circular(AppRadii.row),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadii.row),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadii.row),
            border: Border.all(color: active ? c.accent : c.line, width: active ? 1.4 : 1),
          ),
          child: Row(
            children: [
              Icon(Icons.calendar_month_rounded, size: 18, color: active ? c.accent : c.weak),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: active ? c.accent : c.ink,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(date, style: TextStyle(fontSize: 11, color: c.weak)),
                  ],
                ),
              ),
              Text('$count 条', style: TextStyle(fontSize: 11, color: c.sub)),
              const SizedBox(width: 10),
              Container(
                width: 20,
                height: 20,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: active ? c.accent : Colors.transparent,
                  border: Border.all(color: active ? c.accent : c.weak, width: 1.6),
                ),
                child: active
                    ? Icon(
                        Icons.check_rounded,
                        size: 13,
                        color: isDark ? const Color(0xFF151917) : Colors.white,
                      )
                    : null,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 单个日期分组的标题行：日期 + 已选/总数 + 全选
class _GroupHeader extends StatelessWidget {
  final ExportDateGroup group;

  /// 当前筛选下的条数。没有筛选时等于当天总数
  final int total;
  final int pickedCount;
  final bool allPicked;
  final VoidCallback onToggleAll;

  const _GroupHeader({
    required this.group,
    required this.total,
    required this.pickedCount,
    required this.allPicked,
    required this.onToggleAll,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '${group.label} · 已选 $pickedCount / $total 条',
              style: TextStyle(fontSize: 11, color: c.weak),
            ),
          ),
          TextButton(
            onPressed: onToggleAll,
            child: Text(allPicked ? '取消全选' : '全选', style: const TextStyle(fontSize: 12)),
          ),
        ],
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
