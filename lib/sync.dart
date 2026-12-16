/// 云端备份：把本地数据推到 GitHub / Gitee 仓库。
///
/// 用 `dart:io` 的 HttpClient 直接调 API，不额外引依赖。
/// token 只存在本机 settings.json，不上传、不外发。
library;

import 'dart:convert';
import 'dart:io';

/// 远端同步目录：里面按日期放 YYYY-MM-DD.json，每天一个文件
const String kDefaultSyncPath = 'clippings';

/// 预填的 Gitee 备份仓库（公开信息，token 不在这里）。
const String kDefaultGiteeOwner = 'milay';
const String kDefaultGiteeRepo = 'clippings-storage';
const String kDefaultGiteeBranch = 'master';

/// 一个远程仓库的配置。
class RemoteRepo {
  final String platform; // 'github' | 'gitee'
  final String owner;
  final String repo;
  final String branch;
  final String token;
  final String path;

  const RemoteRepo({
    required this.platform,
    this.owner = '',
    this.repo = '',
    this.branch = 'main',
    this.token = '',
    this.path = kDefaultSyncPath,
  });

  bool get isConfigured =>
      owner.trim().isNotEmpty && repo.trim().isNotEmpty && token.trim().isNotEmpty;

  String get label => platform == 'gitee' ? 'Gitee' : 'GitHub';

  String get summary {
    if (owner.trim().isEmpty || repo.trim().isEmpty) return '未配置';
    final b = branch.trim().isEmpty ? 'main' : branch.trim();
    final base = '${owner.trim()}/${repo.trim()} · $b';
    return token.trim().isEmpty ? '$base · 待填令牌' : base;
  }

  Map<String, dynamic> toJson() => {
        'platform': platform,
        'owner': owner,
        'repo': repo,
        'branch': branch,
        'token': token,
        'path': path,
      };

  factory RemoteRepo.fromJson(Map<String, dynamic> json, String platform) => RemoteRepo(
        platform: (json['platform'] as String?) ?? platform,
        owner: (json['owner'] as String?) ?? '',
        repo: (json['repo'] as String?) ?? '',
        branch: (json['branch'] as String?) ?? 'main',
        token: (json['token'] as String?) ?? '',
        path: (json['path'] as String?) ?? kDefaultSyncPath,
      );

  RemoteRepo copyWith({
    String? owner,
    String? repo,
    String? branch,
    String? token,
    String? path,
  }) =>
      RemoteRepo(
        platform: platform,
        owner: owner ?? this.owner,
        repo: repo ?? this.repo,
        branch: branch ?? this.branch,
        token: token ?? this.token,
        path: path ?? this.path,
      );
}

class SyncResult {
  final String label;
  final bool ok;
  final String message;
  const SyncResult(this.label, this.ok, this.message);
}

/// 把一份 JSON 备份推到指定仓库（同路径覆盖）。
Future<SyncResult> uploadBackup(
  RemoteRepo repo,
  String payload, {
  String message = 'clippings backup',
}) async {
  if (!repo.isConfigured) return SyncResult(repo.label, false, '未配置仓库');

  final branch = repo.branch.trim().isEmpty ? 'main' : repo.branch.trim();
  final path = repo.path.trim().isEmpty ? kDefaultSyncPath : repo.path.trim();
  final content = base64Encode(utf8.encode(payload));

  final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
  try {
    return repo.platform == 'gitee'
        ? await _uploadGitee(client, repo, content, branch, path, message)
        : await _uploadGithub(client, repo, content, branch, path, message);
  } on SocketException {
    return SyncResult(repo.label, false, '连不上网络');
  } on HttpException catch (error) {
    return SyncResult(repo.label, false, '网络出错：${error.message}');
  } catch (error) {
    return SyncResult(repo.label, false, '同步失败：$error');
  } finally {
    client.close(force: true);
  }
}

String _encodePath(String path) =>
    path.split('/').where((seg) => seg.isNotEmpty).map(Uri.encodeComponent).join('/');

String _describe(int status, String body) {
  switch (status) {
    case 401:
      return 'Token 无效或已过期';
    case 403:
      return 'Token 没有写入权限';
    case 404:
      return '仓库或分支不存在（私有库要确认 token 有 repo 权限）';
    case 413:
    case 422:
      return '仓库拒绝了这次提交，可能内容太大或分支受保护';
    default:
      final trimmed = body.trim();
      final brief = trimmed.length > 120 ? '${trimmed.substring(0, 120)}…' : trimmed;
      return 'HTTP $status${brief.isEmpty ? '' : '：$brief'}';
  }
}

Future<String?> _githubSha(HttpClient client, RemoteRepo repo, String branch, String path) async {
  final uri = Uri.parse(
    'https://api.github.com/repos/${repo.owner.trim()}/${repo.repo.trim()}/contents/${_encodePath(path)}',
  ).replace(queryParameters: {'ref': branch});
  final request = await client.getUrl(uri);
  request.headers.set('Authorization', 'Bearer ${repo.token.trim()}');
  request.headers.set('Accept', 'application/vnd.github+json');
  request.headers.set('User-Agent', 'clippings-app');
  final response = await request.close();
  final body = await response.transform(utf8.decoder).join();
  if (response.statusCode == 200) {
    final decoded = jsonDecode(body);
    // 目录或空结果时是 List，当作「文件还不存在」
    if (decoded is Map<String, dynamic>) return decoded['sha'] as String?;
    return null;
  }
  if (response.statusCode == 404) return null;
  throw _SyncError(_describe(response.statusCode, body));
}

Future<SyncResult> _uploadGithub(
  HttpClient client,
  RemoteRepo repo,
  String content,
  String branch,
  String path,
  String message,
) async {
  String? sha;
  try {
    sha = await _githubSha(client, repo, branch, path);
  } on _SyncError catch (error) {
    return SyncResult(repo.label, false, error.message);
  }

  final uri = Uri.parse(
    'https://api.github.com/repos/${repo.owner.trim()}/${repo.repo.trim()}/contents/${_encodePath(path)}',
  );
  final request = await client.putUrl(uri);
  request.headers.set('Authorization', 'Bearer ${repo.token.trim()}');
  request.headers.set('Accept', 'application/vnd.github+json');
  request.headers.set('User-Agent', 'clippings-app');
  request.headers.contentType = ContentType.json;
  request.write(jsonEncode({
    'message': message,
    'content': content,
    'branch': branch,
    if (sha != null) 'sha': sha,
  }));

  final response = await request.close();
  final body = await response.transform(utf8.decoder).join();
  if (response.statusCode == 200 || response.statusCode == 201) {
    return SyncResult(repo.label, true, '已同步到 ${repo.summary}');
  }
  return SyncResult(repo.label, false, _describe(response.statusCode, body));
}

Future<SyncResult> _uploadGitee(
  HttpClient client,
  RemoteRepo repo,
  String content,
  String branch,
  String path,
  String message,
) async {
  final token = repo.token.trim();
  final base =
      'https://gitee.com/api/v5/repos/${repo.owner.trim()}/${repo.repo.trim()}/contents/${_encodePath(path)}';

  Future<String?> fetchSha() async {
    final getUri = Uri.parse(base).replace(queryParameters: {
      'access_token': token,
      'ref': branch,
    });
    final request = await client.getUrl(getUri);
    request.headers.set('Accept', 'application/json');
    final response = await request.close();
    final body = await response.transform(utf8.decoder).join();
    if (response.statusCode == 404) return null;
    if (response.statusCode != 200) {
      throw _SyncError(_describe(response.statusCode, body));
    }
    final decoded = jsonDecode(body);
    // Gitee 在文件不存在时返回 [] + 200（不是 404），这里必须兼容 List。
    if (decoded is Map<String, dynamic>) return decoded['sha'] as String?;
    return null;
  }

  /// 返回 (结果, 是否提示「文件已存在」)
  Future<(SyncResult, bool)> push(String? sha) async {
    // Gitee 的规则：新建用 POST，更新必须用 PUT + sha；用 POST 更新会报「文件名已存在」。
    final endpoint = Uri.parse(base);
    final request = sha == null ? await client.postUrl(endpoint) : await client.putUrl(endpoint);
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode({
      'access_token': token,
      'content': content,
      'message': message,
      'branch': branch,
      if (sha != null) 'sha': sha,
    }));
    final response = await request.close();
    final body = await response.transform(utf8.decoder).join();
    if (response.statusCode == 200 || response.statusCode == 201) {
      return (SyncResult(repo.label, true, '已同步到 ${repo.summary}'), false);
    }
    final lowered = body.toLowerCase();
    final exists = body.contains('已存在') || lowered.contains('exist');
    return (SyncResult(repo.label, false, _describe(response.statusCode, body)), exists);
  }

  String? sha;
  try {
    sha = await fetchSha();
  } on _SyncError catch (error) {
    return SyncResult(repo.label, false, error.message);
  }

  var (result, exists) = await push(sha);
  // Gitee 偶尔会先返回 [] 拿不到 sha，POST 就报「文件名已存在」。
  // 这里重新取一次 sha 再推，自愈这个时序问题。
  if (!result.ok && exists && sha == null) {
    try {
      final retrySha = await fetchSha();
      if (retrySha != null) {
        (result, _) = await push(retrySha);
      }
    } on _SyncError catch (_) {
      // 重试失败就保留第一次的错误信息
    }
  }
  return result;
}

/// 从仓库读回备份 JSON。成功返回 (内容, null)，失败返回 (null, 原因)。
Future<(String?, String?)> downloadBackup(RemoteRepo repo) async {
  if (!repo.isConfigured) return (null, '未配置仓库');
  final branch = repo.branch.trim().isEmpty ? 'main' : repo.branch.trim();
  final path = repo.path.trim().isEmpty ? kDefaultSyncPath : repo.path.trim();
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
  try {
    final encoded = await _downloadContent(client, repo, branch, path);
    if (encoded == null) return (null, '远程还没有备份，先推送一次');
    final cleaned = encoded.replaceAll(RegExp(r'\s'), '');
    return (utf8.decode(base64Decode(cleaned)), null);
  } on SocketException {
    return (null, '连不上网络');
  } on _SyncError catch (error) {
    return (null, error.message);
  } catch (error) {
    return (null, '读取失败：$error');
  } finally {
    client.close(force: true);
  }
}

Future<String?> _downloadContent(
  HttpClient client,
  RemoteRepo repo,
  String branch,
  String path,
) async {
  if (repo.platform == 'gitee') {
    final uri = Uri.parse(
      'https://gitee.com/api/v5/repos/${repo.owner.trim()}/${repo.repo.trim()}/contents/${_encodePath(path)}',
    ).replace(queryParameters: {
      'access_token': repo.token.trim(),
      'ref': branch,
    });
    final request = await client.getUrl(uri);
    final response = await request.close();
    final body = await response.transform(utf8.decoder).join();
    if (response.statusCode == 404) return null;
    if (response.statusCode != 200) throw _SyncError(_describe(response.statusCode, body));
    final decoded = jsonDecode(body);
    // 文件不存在时 Gitee 返回 []，当作「还没有备份」
    if (decoded is Map<String, dynamic>) return decoded['content'] as String?;
    return null;
  }

  final uri = Uri.parse(
    'https://api.github.com/repos/${repo.owner.trim()}/${repo.repo.trim()}/contents/${_encodePath(path)}',
  ).replace(queryParameters: {'ref': branch});
  final request = await client.getUrl(uri);
  request.headers.set('Authorization', 'Bearer ${repo.token.trim()}');
  request.headers.set('Accept', 'application/vnd.github+json');
  request.headers.set('User-Agent', 'clippings-app');
  final response = await request.close();
  final body = await response.transform(utf8.decoder).join();
  if (response.statusCode == 404) return null;
  if (response.statusCode != 200) throw _SyncError(_describe(response.statusCode, body));
  final decoded = jsonDecode(body);
  if (decoded is Map<String, dynamic>) return decoded['content'] as String?;
  return null;
}

/// 远端目录：兼容旧配置里写的 `clippings/backup.json`，自动取其所在目录
String syncDirOf(RemoteRepo repo) {
  var dir = repo.path.trim();
  if (dir.isEmpty) dir = kDefaultSyncPath;
  if (dir.toLowerCase().endsWith('.json')) {
    final slash = dir.lastIndexOf('/');
    dir = slash > 0 ? dir.substring(0, slash) : '';
  }
  dir = dir.replaceAll(RegExp(r'/+'), '/');
  while (dir.startsWith('/')) {
    dir = dir.substring(1);
  }
  while (dir.endsWith('/')) {
    dir = dir.substring(0, dir.length - 1);
  }
  return dir.isEmpty ? kDefaultSyncPath : dir;
}

/// 远端只认这两类文件：日期文件 YYYY-MM-DD.json 和配置 config.json
final RegExp _dayFilePattern = RegExp(r'^(config|\d{4}-\d{2}-\d{2})\.json$');

String _contentUrl(RemoteRepo repo, String path) => repo.platform == 'gitee'
    ? 'https://gitee.com/api/v5/repos/${repo.owner.trim()}/${repo.repo.trim()}/contents/${_encodePath(path)}'
    : 'https://api.github.com/repos/${repo.owner.trim()}/${repo.repo.trim()}/contents/${_encodePath(path)}';

/// 列出远端目录下的日期文件（只认 YYYY-MM-DD.json，忽略 backup.json 等杂项）
Future<Map<String, String>> _listRemoteDayFiles(
  HttpClient client,
  RemoteRepo repo,
  String branch,
  String dir,
) async {
  final uri = repo.platform == 'gitee'
      ? Uri.parse(_contentUrl(repo, dir)).replace(queryParameters: {
          'access_token': repo.token.trim(),
          'ref': branch,
        })
      : Uri.parse(_contentUrl(repo, dir)).replace(queryParameters: {'ref': branch});
  final request = await client.getUrl(uri);
  if (repo.platform == 'gitee') {
    request.headers.set('Accept', 'application/json');
  } else {
    request.headers.set('Authorization', 'Bearer ${repo.token.trim()}');
    request.headers.set('Accept', 'application/vnd.github+json');
    request.headers.set('User-Agent', 'clippings-app');
  }
  final response = await request.close();
  final body = await response.transform(utf8.decoder).join();
  if (response.statusCode == 404) return {};
  if (response.statusCode != 200) throw _SyncError(_describe(response.statusCode, body));
  final decoded = jsonDecode(body);
  // 目录不存在 / 为空：Gitee 返回 []，GitHub 404；都当作还没有日期文件
  if (decoded is! List) return {};
  final result = <String, String>{};
  for (final item in decoded) {
    if (item is! Map<String, dynamic>) continue;
    final name = item['name'] as String?;
    final sha = item['sha'] as String?;
    final type = item['type'] as String?;
    if (name == null || sha == null) continue;
    if (type != null && type != 'file') continue;
    if (!_dayFilePattern.hasMatch(name)) continue;
    result[name] = sha;
  }
  return result;
}

Future<String?> _fetchRemoteText(
  HttpClient client,
  RemoteRepo repo,
  String branch,
  String path,
) async {
  final encoded = await _downloadContent(client, repo, branch, path);
  if (encoded == null) return null;
  final cleaned = encoded.replaceAll(RegExp(r'\s'), '');
  return utf8.decode(base64Decode(cleaned));
}

Future<String?> _fetchRemoteSha(
  HttpClient client,
  RemoteRepo repo,
  String branch,
  String path,
) async {
  final uri = repo.platform == 'gitee'
      ? Uri.parse(_contentUrl(repo, path)).replace(queryParameters: {
          'access_token': repo.token.trim(),
          'ref': branch,
        })
      : Uri.parse(_contentUrl(repo, path)).replace(queryParameters: {'ref': branch});
  final request = await client.getUrl(uri);
  if (repo.platform != 'gitee') {
    request.headers.set('Authorization', 'Bearer ${repo.token.trim()}');
    request.headers.set('Accept', 'application/vnd.github+json');
    request.headers.set('User-Agent', 'clippings-app');
  }
  final response = await request.close();
  final body = await response.transform(utf8.decoder).join();
  if (response.statusCode != 200) return null;
  final decoded = jsonDecode(body);
  if (decoded is Map<String, dynamic>) return decoded['sha'] as String?;
  return null;
}

/// 写一个远端文件：Gitee 新建用 POST、更新用 PUT + sha；GitHub 统一 PUT
Future<SyncResult> _writeRemoteFile(
  HttpClient client,
  RemoteRepo repo,
  String branch,
  String path,
  String text, {
  String? sha,
  required String message,
}) async {
  final endpoint = Uri.parse(_contentUrl(repo, path));
  final encoded = base64Encode(utf8.encode(text));

  if (repo.platform == 'gitee') {
    final request = sha == null ? await client.postUrl(endpoint) : await client.putUrl(endpoint);
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode({
      'access_token': repo.token.trim(),
      'content': encoded,
      'message': message,
      'branch': branch,
      if (sha != null) 'sha': sha,
    }));
    final response = await request.close();
    final body = await response.transform(utf8.decoder).join();
    if (response.statusCode == 200 || response.statusCode == 201) {
      return SyncResult(repo.label, true, '');
    }
    return SyncResult(repo.label, false, _describe(response.statusCode, body));
  }

  final request = await client.putUrl(endpoint);
  request.headers.set('Authorization', 'Bearer ${repo.token.trim()}');
  request.headers.set('Accept', 'application/vnd.github+json');
  request.headers.set('User-Agent', 'clippings-app');
  request.headers.contentType = ContentType.json;
  request.write(jsonEncode({
    'message': message,
    'content': encoded,
    'branch': branch,
    if (sha != null) 'sha': sha,
  }));
  final response = await request.close();
  final body = await response.transform(utf8.decoder).join();
  if (response.statusCode == 200 || response.statusCode == 201) {
    return SyncResult(repo.label, true, '');
  }
  return SyncResult(repo.label, false, _describe(response.statusCode, body));
}

/// 按日期把本地文件推到远端：内容一致的跳过，只传变化过的日期。
Future<SyncResult> pushDailyBackups(
  RemoteRepo repo,
  Map<String, String> dateFiles, {
  String messagePrefix = 'clippings',
}) async {
  if (!repo.isConfigured) return SyncResult(repo.label, false, '未配置仓库');
  if (dateFiles.isEmpty) return SyncResult(repo.label, false, '本地没有可同步的内容');
  final branch = repo.branch.trim().isEmpty ? 'main' : repo.branch.trim();
  final dir = syncDirOf(repo);
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
  try {
    final remote = await _listRemoteDayFiles(client, repo, branch, dir);
    var created = 0;
    var updated = 0;
    var skipped = 0;
    final errors = <String>[];

    for (final entry in dateFiles.entries) {
      final name = entry.key;
      final path = '$dir/$name';
      final sha = remote[name];
      if (sha != null) {
        final remoteText = await _fetchRemoteText(client, repo, branch, path);
        if (remoteText != null && remoteText == entry.value) {
          skipped++;
          continue;
        }
        final res = await _writeRemoteFile(
          client,
          repo,
          branch,
          path,
          entry.value,
          sha: sha,
          message: '$messagePrefix ${entry.key}',
        );
        if (res.ok) {
          updated++;
        } else {
          errors.add('${entry.key}：${res.message}');
        }
      } else {
        var res = await _writeRemoteFile(
          client,
          repo,
          branch,
          path,
          entry.value,
          message: '$messagePrefix ${entry.key}',
        );
        if (!res.ok && repo.platform == 'gitee' && res.message.contains('已存在')) {
          final fresh = await _fetchRemoteSha(client, repo, branch, path);
          if (fresh != null) {
            res = await _writeRemoteFile(
              client,
              repo,
              branch,
              path,
              entry.value,
              sha: fresh,
              message: '$messagePrefix ${entry.key}',
            );
          }
        }
        if (res.ok) {
          created++;
        } else {
          errors.add('${entry.key}：${res.message}');
        }
      }
    }

    if (errors.isNotEmpty) {
      return SyncResult(
        repo.label,
        false,
        '部分失败（新 $created / 改 $updated / 未变 $skipped）：${errors.first}',
      );
    }
    return SyncResult(
      repo.label,
      true,
      '已同步 ${dateFiles.length} 天：新 $created · 改 $updated · 未变 $skipped',
    );
  } on SocketException {
    return SyncResult(repo.label, false, '连不上网络');
  } on _SyncError catch (error) {
    return SyncResult(repo.label, false, error.message);
  } catch (error) {
    return SyncResult(repo.label, false, '同步失败：$error');
  } finally {
    client.close(force: true);
  }
}

/// 拉取远端全部日期文件：date → 原始 JSON。
Future<(Map<String, String>?, String?)> fetchAllDailyFiles(RemoteRepo repo) async {
  if (!repo.isConfigured) return (null, '未配置仓库');
  final branch = repo.branch.trim().isEmpty ? 'main' : repo.branch.trim();
  final dir = syncDirOf(repo);
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
  try {
    final listing = await _listRemoteDayFiles(client, repo, branch, dir);
    if (listing.isEmpty) return (null, '远端还没有备份，先推送一次');
    final files = <String, String>{};
    for (final name in listing.keys) {
      final path = '$dir/$name';
      final text = await _fetchRemoteText(client, repo, branch, path);
      if (text != null) files[name] = text;
    }
    if (files.isEmpty) return (null, '远端还没有可用的日期文件');
    return (files, null);
  } on SocketException {
    return (null, '连不上网络');
  } on _SyncError catch (error) {
    return (null, error.message);
  } catch (error) {
    return (null, '读取失败：$error');
  } finally {
    client.close(force: true);
  }
}

class _SyncError implements Exception {
  final String message;
  const _SyncError(this.message);
}
