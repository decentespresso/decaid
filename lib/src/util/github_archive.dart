import 'dart:convert';

import 'package:reaprime/src/services/github_credentials.dart';
import 'package:reaprime/src/services/github_rate_limit.dart';
import 'package:reaprime/src/services/github_request.dart';
import 'package:reaprime/src/services/release_request.dart';
import 'package:reaprime/src/util/remote_error.dart';
import 'package:reaprime/src/util/user_facing_exception.dart';

class GitHubAsset {
  final String name;
  final String downloadUrl;
  final int? id;
  final String? digest;
  final DateTime? updatedAt;

  const GitHubAsset({
    required this.name,
    required this.downloadUrl,
    this.id,
    this.digest,
    this.updatedAt,
  });
}

class GitHubRelease {
  final String tag;
  final List<GitHubAsset> assets;

  const GitHubRelease({required this.tag, required this.assets});

  List<GitHubAsset> get zipAssets =>
      assets.where((a) => a.name.toLowerCase().endsWith('.zip')).toList();
}

class GitHubReleaseCache {
  static const capacity = 32;
  final _entries = <String, ({String etag, GitHubRelease release})>{};

  void _store(String url, String? etag, GitHubRelease release) {
    if (etag == null || etag.isEmpty) return;
    if (_entries.length == capacity && !_entries.containsKey(url)) {
      _entries.remove(_entries.keys.first);
    }
    _entries[url] = (etag: etag, release: release);
  }
}

Future<GitHubRelease> _fetchRelease(
  String url, {
  required GithubRateLimit rateLimit,
  required GitHubReleaseCache cache,
  bool includePrerelease = false,
  GithubCredentialProvider? credentials,
}) async {
  final cached = cache._entries[url];
  var response = await githubGet(
    url,
    rateLimit: rateLimit,
    headers: {if (cached != null) 'If-None-Match': cached.etag},
    allowNotModified: true,
    credentials: credentials,
  );
  if (response.statusCode == 304) {
    if (cached != null) return cached.release;
    response = await githubGet(
      url,
      rateLimit: rateLimit,
      credentials: credentials,
    );
  }
  cache._entries.remove(url);
  final decoded = jsonDecode(response.body);
  final GitHubRelease release;
  if (includePrerelease) {
    if (decoded is! List) {
      throw const UserFacingFormatException(
        'GitHub returned invalid release data. Check the source and try again.',
      );
    }
    if (decoded.isEmpty) {
      throw const UserFacingFormatException(
        'No releases published for this repository.',
      );
    }
    release = _releaseFromJson(decoded.first);
  } else {
    release = _releaseFromJson(decoded);
  }
  cache._store(url, response.headers['etag'], release);
  return release;
}

void validateGitHubRepo(String repo) {
  final parts = repo.split('/');
  if (parts.length != 2 || parts.any((p) => p.isEmpty)) {
    throw const UserFacingFormatException(
      'Invalid GitHub repo. Use: owner/repo',
    );
  }
}

Future<GitHubRelease> fetchLatestGitHubRelease(
  String repo, {
  bool includePrerelease = false,
  GithubRateLimit? rateLimit,
  GitHubReleaseCache? cache,
  GithubCredentialProvider? credentials,
}) async {
  validateGitHubRepo(repo);
  final url = includePrerelease
      ? 'https://api.github.com/repos/$repo/releases'
      : 'https://api.github.com/repos/$repo/releases/latest';
  return _fetchRelease(
    url,
    rateLimit: rateLimit ?? GithubRateLimit(),
    cache: cache ?? GitHubReleaseCache(),
    includePrerelease: includePrerelease,
    credentials: credentials,
  );
}

Future<GitHubRelease> fetchGitHubReleaseByTag(
  String repo,
  String tag, {
  GithubRateLimit? rateLimit,
  GitHubReleaseCache? cache,
  GithubCredentialProvider? credentials,
}) async {
  validateGitHubRepo(repo);
  return _fetchRelease(
    'https://api.github.com/repos/$repo/releases/tags/$tag',
    rateLimit: rateLimit ?? GithubRateLimit(),
    cache: cache ?? GitHubReleaseCache(),
    credentials: credentials,
  );
}

GitHubRelease _releaseFromJson(Object? release) {
  if (release case {'tag_name': final String tag, 'assets': final List assets}
      when tag.isNotEmpty) {
    return GitHubRelease(
      tag: tag,
      assets: [for (final asset in assets) _assetFromJson(asset)],
    );
  }
  throw const UserFacingFormatException(
    'GitHub returned invalid release data. Check the source and try again.',
  );
}

GitHubAsset _assetFromJson(Object? asset) {
  if (asset is! Map) {
    throw const UserFacingFormatException(
      'GitHub returned invalid release assets. Check the source and try again.',
    );
  }
  final name = asset['name'];
  final url = asset['browser_download_url'];
  if (name is! String || name.isEmpty || url is! String || url.isEmpty) {
    throw const UserFacingFormatException(
      'GitHub returned invalid release assets. Check the source and try again.',
    );
  }
  final id = asset['id'];
  final digest = asset['digest'];
  final updatedAt = asset['updated_at'];
  return GitHubAsset(
    name: name,
    downloadUrl: url,
    id: id is int ? id : null,
    digest: digest is String && digest.isNotEmpty ? digest : null,
    updatedAt: updatedAt is String
        ? DateTime.tryParse(updatedAt)?.toUtc()
        : null,
  );
}

final _branchSegmentPattern = RegExp(r'^[A-Za-z0-9_][A-Za-z0-9._-]*$');

/// Accepts only a plain branch name: `/`-separated segments of ASCII letters,
/// digits, `.`, `_` and `-`, none empty, starting with `.` or `-`, holding
/// `..` or ending in `.` or `.lock`, and no `refs/` prefix. Such a name cannot
/// change the API path it is put into, and it cannot name a pull request ref.
void validateGitHubBranch(String branch) {
  final segments = branch.split('/');
  final valid =
      branch.length <= 255 &&
      segments.first != 'refs' &&
      segments.every(
        (segment) =>
            _branchSegmentPattern.hasMatch(segment) &&
            !segment.contains('..') &&
            !segment.endsWith('.') &&
            !segment.endsWith('.lock'),
      );
  if (!valid) {
    throw const UserFacingFormatException(
      'Invalid branch name. Use the name of a branch of the repository, '
      'such as main.',
    );
  }
}

/// The commit at the tip of [branch] of [repo].
///
/// Resolved through the branches endpoint, which knows only the repository's
/// own branches, so a pull request ref or a commit that exists only in a fork
/// is refused instead of being served as if [repo] published it.
Future<String> fetchGitHubBranchCommit(
  String repo,
  String branch, {
  GithubRateLimit? rateLimit,
  GithubCredentialProvider? credentials,
}) async {
  validateGitHubRepo(repo);
  validateGitHubBranch(branch);
  final response = await githubGet(
    'https://api.github.com/repos/$repo/branches/$branch',
    rateLimit: rateLimit ?? GithubRateLimit(),
    credentials: credentials,
  );
  if (jsonDecode(response.body) case {'commit': {'sha': final String commit}}
      when commit.isNotEmpty) {
    return commit;
  }
  throw const UserFacingFormatException(
    'GitHub returned no commit for this branch.',
  );
}

String gitHubCommitArchiveUrl(String repo, String commit) =>
    'https://github.com/$repo/archive/$commit.zip';

Future<List<int>> downloadGitHubArchive(String url) async {
  final response = await releaseGet(url);
  if (response.statusCode != 200) {
    throw remoteHttpError(response.statusCode);
  }
  return response.bodyBytes;
}
