import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:clippings/backup.dart';
import 'package:clippings/core.dart';
import 'package:clippings/models.dart';
import 'package:clippings/sync_diff.dart';
import 'package:clippings/zip.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('类型识别', () {
    test('链接 + 混排文字 → link，并解析站点名', () {
      final result = detectContent(
        text: '刷到好内容别急着读完，先存下来。 https://sspai.com/post/84217',
      );
      expect(result, isNotNull);
      expect(result!.type, ClipType.link);
      expect(result.url, 'https://sspai.com/post/84217');
      expect(result.domain, 'sspai.com');
      expect(result.source, contains('少数派'));
      expect(result.title, '刷到好内容别急着读完，先存下来');
    });

    test('显式标题优先于正文首句', () {
      final result = detectContent(
        title: '把灵感存进第二大脑',
        text: '这是一段正文 https://mp.weixin.qq.com/s/abc',
        url: 'https://mp.weixin.qq.com/s/abc',
      );
      expect(result!.title, '把灵感存进第二大脑');
      expect(result.domain, 'mp.weixin.qq.com');
      expect(result.source, contains('微信公众号'));
    });

    test('纯文本 → text，标题取首句并截断', () {
      final result = detectContent(
        text: '「信息的价值不在于收藏那一刻，而在于重新找到它的那一刻。」后面还有很多内容。',
      );
      expect(result!.type, ClipType.text);
      expect(result.url, isEmpty);
      expect(result.title.startsWith('「信息'), isTrue);
      expect(result.title.length, lessThanOrEqualTo(27));
    });

    test('空输入返回 null', () {
      expect(detectContent(), isNull);
      expect(detectContent(text: '   '), isNull);
    });

    test('parseDomain 去掉 www，非法输入返回空串', () {
      expect(parseDomain('https://www.sspai.com/post/1'), 'sspai.com');
      expect(parseDomain('not a url'), '');
    });

    test('分享参数组合解析', () {
      final result = detectFromShare(
        title: '周末在颐和路拍到的光',
        text: '那天下午的光刚好落在梧桐叶上',
        url: 'https://www.xiaohongshu.com/discovery/item/123',
      );
      expect(result!.type, ClipType.link);
      expect(result.domain, 'xiaohongshu.com');
      expect(result.title, '周末在颐和路拍到的光');
    });
  });

  group('检索与分组', () {
    final clips = [
      Clip(
        id: 'a',
        type: ClipType.link,
        title: '如何用一张卡片整理零散灵感',
        summary: '把刷到的好内容先存下来',
        source: '少数派 · sspai.com',
        url: 'https://sspai.com/post/84217',
        domain: 'sspai.com',
        tags: const ['效率工具'],
        createdAt: DateTime(2026, 11, 11, 10),
      ),
      Clip(
        id: 'b',
        type: ClipType.image,
        title: '周末在颐和路拍到的光',
        summary: '梧桐叶上的下午',
        source: '小红书 · xiaohongshu.com',
        url: '',
        domain: '',
        tags: const ['摄影'],
        createdAt: DateTime(2026, 11, 11, 9),
      ),
    ];

    test('命中标题、标签、来源域名', () {
      expect(searchClips(clips, keyword: '卡片').length, 1);
      expect(searchClips(clips, keyword: '摄影').length, 1);
      expect(searchClips(clips, keyword: 'xiaohongshu').length, 1);
      expect(searchClips(clips, keyword: '').length, 2);
    });

    test('类型筛选与关键词叠加', () {
      expect(searchClips(clips, keyword: '光', type: ClipType.image).length, 1);
      expect(searchClips(clips, keyword: '光', type: ClipType.link).length, 0);
    });

    test('按今天 / 昨天 / 更早分组', () {
      final now = DateTime(2026, 11, 11, 12);
      final groups = groupByDay([
        Clip(
          id: '1',
          type: ClipType.text,
          title: 't1',
          summary: '',
          source: '',
          url: '',
          domain: '',
          tags: const [],
          createdAt: now.subtract(const Duration(hours: 1)),
        ),
        Clip(
          id: '2',
          type: ClipType.text,
          title: 't2',
          summary: '',
          source: '',
          url: '',
          domain: '',
          tags: const [],
          createdAt: now.subtract(const Duration(hours: 26)),
        ),
        Clip(
          id: '3',
          type: ClipType.text,
          title: 't3',
          summary: '',
          source: '',
          url: '',
          domain: '',
          tags: const [],
          createdAt: now.subtract(const Duration(days: 5)),
        ),
      ], now: now);

      expect(groups[0].label, '今天');
      expect(groups[1].label, '昨天');
      expect(RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(groups[2].label), isTrue);
    });
  });

  group('导出', () {
    final clip = Clip(
      id: 'a',
      type: ClipType.link,
      title: '如何用一张卡片整理零散灵感',
      summary: '把刷到的好内容先存下来',
      source: '少数派 · sspai.com',
      url: 'https://sspai.com/post/84217',
      domain: 'sspai.com',
      tags: const ['效率工具', '待读'],
      createdAt: DateTime(2026, 11, 11, 10),
    );

    test('Markdown 包含链接语法、标签与来源', () {
      final content = exportMarkdown([clip], groupByTime: false, now: DateTime(2026, 11, 11));
      expect(content.startsWith('# 我的剪藏'), isTrue);
      expect(content, contains('### [如何用一张卡片整理零散灵感](https://sspai.com/post/84217)'));
      expect(content, contains('标签：效率工具 / 待读'));
      expect(content, contains('来源：少数派 · sspai.com'));
      expect(content, contains('---'));
    });

    test('按时间分组时输出二级标题', () {
      final now = DateTime(2026, 11, 11, 12);
      final today = Clip(
        id: 'a',
        type: ClipType.link,
        title: '标题',
        summary: '',
        source: '',
        url: '',
        domain: '',
        tags: const [],
        createdAt: now.subtract(const Duration(hours: 1)),
      );
      expect(exportMarkdown([today], now: now), contains('## 今天'));
    });

    test('纯文本不含 Markdown 语法', () {
      final content = exportText([clip], groupByTime: false);
      expect(content, contains('· 如何用一张卡片整理零散灵感'));
      expect(content.contains('###'), isFalse);
    });

    test('空列表有兜底文案', () {
      expect(exportMarkdown([], now: DateTime(2026, 11, 11)), contains('暂无内容'));
    });

    test('文件名按日期与格式生成', () {
      final ts = DateTime(2026, 11, 11);
      expect(buildExportFileName('md', now: ts), 'clips-2026-11-11.md');
      expect(buildExportFileName('txt', now: ts), 'clips-2026-11-11.txt');
    });

    test('图片使用相对路径引用', () {
      final withImage = Clip(
        id: 'img',
        type: ClipType.image,
        title: '照片',
        summary: '',
        source: '',
        url: '',
        domain: '',
        tags: const [],
        createdAt: DateTime(2026, 11, 11),
        imageFileName: 'img_1.jpg',
      );
      final content = exportMarkdown([withImage], groupByTime: false, now: DateTime(2026, 11, 11));
      expect(content, contains('![照片](images/img_1.jpg)'));
    });
  });

  group('标签推荐', () {
    test('来源站点 + 类型组合，最多 3 个', () {
      final tags = suggestTags(
        const Detected(
          type: ClipType.link,
          title: '',
          summary: '',
          source: '',
          url: '',
          domain: 'sspai.com',
        ),
        const [
          TagCount(name: '效率工具', count: 9, color: 0xFF2F6A54),
          TagCount(name: '待读', count: 4, color: 0xFF2F6A54),
          TagCount(name: '旅行', count: 1, color: 0xFF2F6A54),
        ],
      );
      expect(tags, contains('效率工具'));
      expect(tags, contains('待读'));
      expect(tags.length, lessThanOrEqualTo(3));
    });

    test('纯文本归类到摘录', () {
      final tags = suggestTags(
        const Detected(
          type: ClipType.text,
          title: '',
          summary: '',
          source: '',
          url: '',
          domain: '',
        ),
        const [],
      );
      expect(tags, ['摘录']);
    });
  });

  group('导出链接与压缩包', () {
    final linkClip = Clip(
      id: 'a',
      type: ClipType.link,
      title: '标题',
      summary: '摘要',
      source: '少数派',
      url: 'https://sspai.com/post/84217',
      domain: 'sspai.com',
      tags: const [],
      createdAt: DateTime(2026, 11, 11, 10),
    );

    test('Markdown 与纯文本都单列原文链接', () {
      final md = exportMarkdown([linkClip], groupByTime: false, now: DateTime(2026, 11, 11));
      expect(md, contains('- 原文：https://sspai.com/post/84217'));
      final txt = exportText([linkClip], groupByTime: false, now: DateTime(2026, 11, 11));
      expect(txt, contains('  原文：https://sspai.com/post/84217'));
    });

    test('纯文本可带图片相对路径', () {
      final imgClip = Clip(
        id: 'i',
        type: ClipType.image,
        title: '照片',
        summary: '',
        source: '',
        url: '',
        domain: '',
        tags: const [],
        createdAt: DateTime(2026, 11, 11),
        imageFileName: 'img_1.jpg',
      );
      expect(exportText([imgClip], groupByTime: false), isNot(contains('图片：')));
      expect(
        exportText([imgClip], groupByTime: false, includeImages: true),
        contains('  图片：images/img_1.jpg'),
      );
    });

    test('压缩包与基础文件名', () {
      final ts = DateTime(2026, 11, 11);
      expect(buildExportBaseName(now: ts), 'clips-2026-11-11');
      expect(buildExportZipFileName(now: ts), 'clips-2026-11-11.zip');
    });

    test('crc32 命中标准校验向量', () {
      // 通用校验向量："123456789" → 0xCBF43926
      expect(crc32(utf8.encode('123456789')), 0xCBF43926);
      expect(crc32(const []), 0);
    });

    test('ZIP 结构：本地头 / 中央目录 / EOCD 数量与偏移自洽', () {
      final bytes = buildZipArchive([
        ZipEntry('a.md', utf8.encode('# hi'), modified: DateTime(2026, 11, 11, 10)),
        ZipEntry(
          'images/b.jpg',
          Uint8List.fromList(List.filled(10, 7)),
          modified: DateTime(2026, 11, 11, 10),
        ),
      ]);

      expect(bytes.sublist(0, 4), [0x50, 0x4b, 0x03, 0x04]); // PK\x03\x04
      final data = ByteData.sublistView(bytes);
      final eocd = bytes.length - 22;
      expect(data.getUint32(eocd, Endian.little), 0x06054b50);
      expect(data.getUint16(eocd + 8, Endian.little), 2); // 本盘条目数
      expect(data.getUint16(eocd + 10, Endian.little), 2); // 总条目数

      final cdSize = data.getUint32(eocd + 12, Endian.little);
      final cdOffset = data.getUint32(eocd + 16, Endian.little);
      expect(cdOffset + cdSize, eocd); // 中央目录之后紧接 EOCD
      expect(data.getUint32(cdOffset, Endian.little), 0x02014b50);
    });

    test('有图片且开关打开 → 走压缩包', () {
      final plan = planExport(
        [linkClip],
        format: 'md',
        includeImages: true,
        hasImages: true,
        now: DateTime(2026, 11, 11),
      );
      expect(plan.asZip, isTrue);
      expect(plan.fileName, 'clips-2026-11-11.zip');
      expect(plan.textFileName, 'clips-2026-11-11.md');
      expect(plan.mime, 'application/zip');
      expect(plan.content, contains('- 原文：https://sspai.com/post/84217'));
    });

    test('没有图片或关掉开关 → 单个文本文件', () {
      final noImage = planExport(
        [linkClip],
        format: 'md',
        includeImages: true,
        hasImages: false,
        now: DateTime(2026, 11, 11),
      );
      expect(noImage.asZip, isFalse);
      expect(noImage.fileName, 'clips-2026-11-11.md');
      expect(noImage.mime, 'text/markdown');

      final offSwitch = planExport(
        [linkClip],
        format: 'txt',
        includeImages: false,
        hasImages: true,
        now: DateTime(2026, 11, 11),
      );
      expect(offSwitch.asZip, isFalse);
      expect(offSwitch.fileName, 'clips-2026-11-11.txt');
      expect(offSwitch.mime, 'text/plain');
    });
  });

  group('按日期导出', () {
    Clip dated(String id, DateTime at) => Clip(
          id: id,
          type: ClipType.text,
          title: id,
          summary: '',
          source: '',
          url: '',
          domain: '',
          tags: const [],
          createdAt: at,
        );

    final clips = [
      dated('a', DateTime(2026, 11, 11, 9)),
      dated('b', DateTime(2026, 11, 11, 15)),
      dated('c', DateTime(2026, 11, 10, 20)),
      dated('d', DateTime(2026, 11, 6, 8)),
    ];
    final now = DateTime(2026, 11, 11, 18);

    test('只列有数据的日期，按新到旧，每天内按时间倒序', () {
      final groups = groupByExportDate(clips, now: now);
      expect(groups.map((g) => g.key).toList(), ['2026-11-11', '2026-11-10', '2026-11-06']);
      expect(groups.map((g) => g.label).toList(), ['今天', '昨天', '2026-11-06']);
      expect(groups.first.count, 2);
      expect(groups.first.clips.map((c) => c.id).toList(), ['b', 'a']);
    });

    test('默认选中今天；今天没数据则退到最近有数据的那天', () {
      final groups = groupByExportDate(clips, now: now);
      expect(defaultExportDateKey(groups, now: now), '2026-11-11');
      expect(
        defaultExportDateKey(groups, now: DateTime(2026, 11, 12)),
        '2026-11-11',
      );
      expect(defaultExportDateKey(const [], now: now), isNull);
    });

    test('文件名用所选日期，正文分组仍按当前日期', () {
      final day = groupByExportDate(clips, now: now).last;
      final plan = planExport(
        day.clips,
        format: 'md',
        now: now,
        fileDate: DateTime.parse(day.key),
      );
      expect(plan.fileName, 'clips-2026-11-06.md');
      expect(plan.content, contains('## 2026-11-06'));
      expect(plan.content, isNot(contains('## 今天')));
    });
  });

  group('示例数据判定', () {
    test('首次安装：一条都没有且没种过 → 种', () {
      expect(shouldSeedDemo(hasClips: false, demoSeeded: false), isTrue);
    });

    test('用户清空后重启：没有内容但已经种过 → 不种（本次修复的 bug）', () {
      expect(shouldSeedDemo(hasClips: false, demoSeeded: true), isFalse);
    });

    test('已经有内容 → 永远不种', () {
      expect(shouldSeedDemo(hasClips: true, demoSeeded: false), isFalse);
      expect(shouldSeedDemo(hasClips: true, demoSeeded: true), isFalse);
    });
  });

  group('编辑收藏', () {
    Clip base({ClipType type = ClipType.text, String url = '', String? image}) => Clip(
          id: 'edit-1',
          type: type,
          title: '原标题',
          summary: '原正文',
          source: type == ClipType.link ? '少数派 · sspai.com' : '剪贴板 · 文本',
          url: url,
          domain: parseDomain(url),
          tags: const ['旧标签'],
          createdAt: DateTime(2026, 11, 26, 10),
          imageFileName: image,
        );

    test('改链接后类型、域名、来源一起更新', () {
      final edited = buildEditedClip(
        base(),
        title: '新标题',
        summary: '新正文',
        url: 'https://www.sspai.com/post/1',
        tags: const ['新标签'],
        createdAt: DateTime(2026, 11, 20, 9),
      );
      expect(edited.type, ClipType.link);
      expect(edited.domain, 'sspai.com');
      expect(edited.source, '少数派 · sspai.com');
      expect(edited.title, '新标题');
      expect(edited.summary, '新正文');
      expect(edited.tags, ['新标签']);
      expect(edited.createdAt, DateTime(2026, 11, 20, 9));
      expect(edited.id, 'edit-1', reason: '编辑不能变成新条目');
    });

    test('手输不带协议的链接自动补 https，并去掉粘贴带进来的中文标点', () {
      final edited = buildEditedClip(
        base(),
        title: '标题',
        summary: '',
        url: 'example.com/a，',
        tags: const [],
        createdAt: DateTime(2026, 11, 26, 10),
      );
      expect(edited.url, 'https://example.com/a');
      expect(edited.type, ClipType.link);
      expect(edited.domain, 'example.com');
    });

    test('清空链接后退回文本；标题留空时保留原标题', () {
      final original = base(type: ClipType.link, url: 'https://sspai.com/post/1');
      final edited = buildEditedClip(
        original,
        title: '   ',
        summary: '正文',
        url: '',
        tags: const [],
        createdAt: original.createdAt,
      );
      expect(edited.type, ClipType.text);
      expect(edited.title, '原标题');
      expect(edited.source, '剪藏库 · 文本');
      expect(edited.url, isEmpty);
      expect(edited.domain, isEmpty);
    });

    test('图片收藏即使填了链接也仍是图片类型', () {
      final original = base(image: 'pic.jpg');
      final edited = buildEditedClip(
        original,
        title: '图',
        summary: '',
        url: 'https://sspai.com/a',
        tags: const [],
        createdAt: original.createdAt,
      );
      expect(edited.type, ClipType.image);
      expect(edited.imageFileName, 'pic.jpg');
      expect(edited.url, 'https://sspai.com/a');
    });
  });

  group('多日期导出', () {
    Clip clipAt(DateTime time) => Clip(
          id: 'multi-${time.month}-${time.day}',
          type: ClipType.text,
          title: '一条 ${time.day} 号的内容',
          summary: '正文',
          source: '剪贴板 · 文本',
          url: '',
          domain: '',
          tags: const [],
          createdAt: time,
        );

    final clips = [
      clipAt(DateTime(2026, 11, 20, 9)),
      clipAt(DateTime(2026, 11, 26, 10)),
    ];

    test('只选一天时文件名只带这个日期', () {
      expect(buildExportBaseNameForKeys(['2026-11-26']), 'clips-2026-11-26');
    });

    test('选多天时文件名用最早到最晚，顺序无关', () {
      expect(
        buildExportBaseNameForKeys(['2026-11-26', '2026-11-20', '2026-11-23']),
        'clips-2026-11-20_2026-11-26',
      );
    });

    test('没有选中日期时退回当天', () {
      expect(buildExportBaseNameForKeys(const []), startsWith('clips-'));
    });

    test('baseName 覆盖默认文件名，zip 内正文名也跟着走', () {
      const range = 'clips-2026-11-20_2026-11-26';
      final md = planExport(clips, format: 'md', baseName: range);
      expect(md.fileName, '$range.md');

      final zip = planExport(
        clips,
        format: 'md',
        baseName: range,
        includeImages: true,
        hasImages: true,
      );
      expect(zip.fileName, '$range.zip');
      expect(zip.textFileName, '$range.md');
    });

    test('多选日期的内容会一起进正文，并保留各自日期分组', () {
      final content = exportMarkdown(clips, groupByTime: true, now: DateTime(2026, 11, 26, 12));
      expect(content, contains('2026-11-20'));
      expect(content, contains('今天'));
    });
  });

  group('标题解析', () {
    test('用户改过的标题优先，首尾空格会去掉', () {
      expect(resolveClipTitle('  我改的标题  ', '自动标题'), '我改的标题');
    });

    test('用户清空时退回自动标题', () {
      expect(resolveClipTitle('   ', '自动抓到的标题'), '自动抓到的标题');
    });

    test('两者都空时用兜底文案，不会存空标题', () {
      expect(resolveClipTitle('', ''), '未命名收藏');
    });
  });

  group('标签筛选', () {
    Clip item(String id, List<String> tags) => Clip(
          id: id,
          type: ClipType.text,
          title: id,
          summary: '',
          source: '',
          url: '',
          domain: '',
          tags: tags,
          createdAt: DateTime(2026, 11, 26, 9),
        );

    final clips = [
      item('a', ['设计']),
      item('b', ['开发', '设计']),
      item('c', <String>[]),
    ];

    test('不选标签时不过滤', () {
      expect(filterClipsByTags(clips, <String>{}).length, 3);
    });

    test('命中任一选中标签即保留', () {
      final picked = filterClipsByTags(clips, {'设计'});
      expect(picked.map((clip) => clip.id), ['a', 'b']);
    });

    test('多标签是「任一」而不是「同时满足」', () {
      expect(filterClipsByTags(clips, {'开发', '设计'}).length, 2);
    });

    test('没有标签的内容会被过滤掉', () {
      final picked = filterClipsByTags(clips, {'设计'});
      expect(picked.any((clip) => clip.id == 'c'), isFalse);
    });

    test('是严格相等，不会把名字包含它的标签带出来', () {
      final list = [
        item('x', ['设计']),
        item('y', ['设计稿']),
        item('z', ['网页设计']),
      ];
      final picked = filterClipsByTags(list, {'设计'});
      expect(picked.map((clip) => clip.id), ['x']);
    });

    test('标签首尾空格不影响匹配', () {
      final list = [item('x', [' 设计 ']), item('y', ['设计'])];
      expect(filterClipsByTags(list, {'设计'}).length, 2);
      expect(filterClipsByTags(list, {' 设计 '}).length, 2);
    });

    test('只有空白标签时视为不筛选', () {
      expect(filterClipsByTags(clips, {'  '}).length, 3);
    });
  });

  group('云端备份解析', () {
    test('同步载荷能被解析回内容与标签', () {
      final clip = Clip(
        id: 'c1',
        type: ClipType.text,
        title: '标题',
        summary: '摘要',
        source: '',
        url: '',
        domain: '',
        tags: ['设计'],
        createdAt: DateTime(2026, 12, 8, 10),
      );
      final raw = jsonEncode({
        'app': 'clippings',
        'formatVersion': 1,
        'exportedAt': '2026-12-08T10:00:00.000',
        'clips': [clip.toJson()],
        'tags': [const AppTag(name: '设计').toJson()],
        'settings': <String, dynamic>{},
        'images': <String>[],
      });
      final content = parseSyncPayload(raw);
      expect(content.clipCount, 1);
      expect(content.clips.first.title, '标题');
      expect(content.tagCount, 1);
      expect(content.manifest.exportedAt, DateTime(2026, 12, 8, 10));
    });

    test('缺字段时按空处理，不抛异常', () {
      final content = parseSyncPayload('{"app":"clippings"}');
      expect(content.clipCount, 0);
      expect(content.tagCount, 0);
    });
  });

  group('云端对比', () {
    Clip make(String id, String title) => Clip(
          id: id,
          type: ClipType.text,
          title: title,
          summary: '',
          source: '',
          url: '',
          domain: '',
          tags: const [],
          createdAt: DateTime(2026, 12, 8, 10),
        );

    test('分出新增 / 内容不同 / 仅本地 / 一致', () {
      final diff = compareClips(
        [make('a', 'A'), make('b', 'B 改'), make('c', 'C')],
        [make('a', 'A'), make('b', 'B'), make('d', 'D')],
      );
      expect(diff.remoteOnly.map((clip) => clip.id), ['d']);
      expect(diff.changed.map((clip) => clip.id), ['b']);
      expect(diff.localOnly.map((clip) => clip.id), ['c']);
      expect(diff.sameCount, 1);
      expect(diff.remoteTotal, 3);
      expect(diff.identical, isFalse);
    });

    test('完全一致时 identical 为真', () {
      final diff = compareClips([make('a', 'A')], [make('a', 'A')]);
      expect(diff.identical, isTrue);
      expect(diff.sameCount, 1);
    });

    test('标签顺序不同不算改动', () {
      Clip taggy(String id, List<String> tags) => Clip(
            id: id,
            type: ClipType.text,
            title: 'T',
            summary: '',
            source: '',
            url: '',
            domain: '',
            tags: tags,
            createdAt: DateTime(2026, 12, 8, 10),
          );
      final diff = compareClips(
        [taggy('a', ['设计', '工具'])],
        [taggy('a', ['工具', '设计'])],
      );
      expect(diff.changed, isEmpty);
      expect(diff.sameCount, 1);
    });
  });

  group('按日期拆分的同步载荷', () {
    Clip make(String id, DateTime at) => Clip(
          id: id,
          type: ClipType.text,
          title: 'T-$id',
          summary: '',
          source: '',
          url: '',
          domain: '',
          tags: const [],
          createdAt: at,
        );

    test('同一天的进同一个文件，不同日期拆成不同文件名', () {
      final files = buildDailySyncPayloads([
        make('a', DateTime(2026, 12, 8, 9)),
        make('b', DateTime(2026, 12, 8, 21)),
        make('c', DateTime(2026, 12, 9, 1)),
      ]);
      expect(files.keys.toSet(), {'2026-12-08.json', '2026-12-09.json'});
      final day8 = jsonDecode(files['2026-12-08.json']!) as Map<String, dynamic>;
      expect((day8['clips'] as List).length, 2);
      expect(day8['date'], '2026-12-08');
      // 标签已移到 config.json，日期文件里不再塞 tags
      expect(day8.containsKey('tags'), isFalse);
    });

    test('同一份数据两次生成完全一致（可直接和远端比字节）', () {
      final clips = [make('a', DateTime(2026, 12, 8, 9))];
      expect(buildDailySyncPayloads(clips), buildDailySyncPayloads(clips));
    });

    test('多个日期文件能合并回内容', () {
      final files = buildDailySyncPayloads([
        make('a', DateTime(2026, 12, 8, 9)),
        make('b', DateTime(2026, 12, 9, 1)),
      ]);
      final content = parseDailySyncFiles(files);
      expect(content.clipCount, 2);
    });

    test('坏文件跳过，其它日期仍能读', () {
      final files = {
        '2026-12-08.json': jsonEncode({
          'clips': [make('a', DateTime(2026, 12, 8, 9)).toJson()],
        }),
        '2026-12-09.json': '{bad json',
      };
      final content = parseDailySyncFiles(files);
      expect(content.clipCount, 1);
    });

    test('config.json 带标签与设置，能解析回来', () {
      final raw = buildConfigSyncPayload(
        [const AppTag(name: '设计'), const AppTag(name: '已完成')],
        {'themeMode': 'dark', 'exportFormat': 'txt'},
      );
      final config = parseSyncConfig(raw)!;
      expect(config.tags.map((tag) => tag.name).toList(), ['设计', '已完成']);
      expect(config.settings['themeMode'], 'dark');
      expect(config.settings['exportFormat'], 'txt');
    });

    test('config.json 缺字段不抛，坏内容返回 null', () {
      expect(parseSyncConfig('{"app":"clippings"}')?.tags, isEmpty);
      expect(parseSyncConfig('bad'), isNull);
    });

    test('配置差异：远端多 / 本地独有 / 设置不同', () {
      final diff = compareConfig(
        localTags: [const AppTag(name: '设计'), const AppTag(name: '旧标签')],
        remoteTags: [const AppTag(name: '设计'), const AppTag(name: '新标签')],
        localSettings: {'themeMode': 'light', 'exportFormat': 'md'},
        remoteSettings: {'themeMode': 'dark', 'exportFormat': 'md'},
      );
      expect(diff.remoteOnlyTags, ['新标签']);
      expect(diff.localOnlyTags, ['旧标签']);
      expect(diff.changedSettings, ['themeMode']);
      expect(diff.identical, isFalse);
      expect(diff.hasChanges, isTrue);
    });
  });

  group('分享文本里的 @提及', () {
    test('开头 @用户名 不占标题，标题取后面的正文', () {
      final r = detectContent(text: '@张三 今天读到一篇讲 RAG 的文章')!;
      expect(r.title, isNot(contains('@张三')));
      expect(r.title, contains('今天读到'));
      expect(r.summary, contains('@张三')); // 原文仍完整保留在摘要
    });

    test('带链接时去掉 @ 提及，标题用站点兜底', () {
      final r = detectContent(text: '@张三 https://sspai.com/post/1')!;
      expect(r.type, ClipType.link);
      expect(r.title, isNot(contains('@张三')));
      expect(r.title, contains('少数派'));
    });

    test('整段只有 @用户名 时原样保留', () {
      final r = detectContent(text: '@张三')!;
      expect(r.title, '@张三');
    });

    test('分享的标题里带 @ 前缀也会被剥掉', () {
      final r = detectContent(text: '正文在这里', title: '@李四 有用的标题')!;
      expect(r.title, '有用的标题');
    });

    test('x.com 链接只有 URL 时标题显示「X 上的内容」', () {
      final r = detectContent(text: 'https://x.com/jack/status/20')!;
      expect(r.type, ClipType.link);
      expect(r.domain, 'x.com');
      expect(r.title, 'X 上的内容');
    });
  });

  test('版本号与 pubspec 一致', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, contains('version: $kAppVersion+'));
  });
}
