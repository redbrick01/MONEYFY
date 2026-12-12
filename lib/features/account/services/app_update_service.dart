import 'dart:convert';
import 'dart:ffi';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:pub_semver/pub_semver.dart';

const appReleaseVersion = String.fromEnvironment('MONEYFY_RELEASE_VERSION');

enum UpdatePackage {
  android('moneyfy-android.apk'),
  macos('moneyfy-macos-arm64.zip'),
  windows('moneyfy-windows-x64.zip'),
  linux('moneyfy-linux-x64.tar.gz');

  const UpdatePackage(this.fileName);

  final String fileName;

  static UpdatePackage? get current {
    if (kIsWeb) return null;
    return switch (Abi.current()) {
      Abi.androidArm || Abi.androidArm64 || Abi.androidX64 => android,
      Abi.macosArm64 => macos,
      Abi.windowsX64 => windows,
      Abi.linuxX64 => linux,
      _ => null,
    };
  }
}

typedef AppRelease = ({String version, Uri? downloadUri});

const _repository = 'redbrick01/Moneyfi';
final _releaseTag = RegExp(
  r'^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-build\.(0|[1-9][0-9]*))?$',
);

Future<AppRelease?> fetchLatestAppRelease(
  http.Client client,
  UpdatePackage? package,
) async {
  final response = await client
      .get(
        Uri.https('api.github.com', '/repos/$_repository/releases/latest'),
        headers: {'Accept': 'application/vnd.github+json'},
      )
      .timeout(const Duration(seconds: 10));
  if (response.statusCode == 404) return null;
  if (response.statusCode != 200) {
    throw http.ClientException(
      'Release lookup failed (${response.statusCode})',
    );
  }

  final release = jsonDecode(response.body);
  if (release is! Map<String, dynamic> ||
      release['draft'] != false ||
      release['prerelease'] != false) {
    throw const FormatException('Expected a published stable release');
  }
  final tag = release['tag_name'];
  final assets = release['assets'];
  if (tag is! String || !_releaseTag.hasMatch(tag) || assets is! List) {
    throw const FormatException('Invalid release information');
  }
  final hasPackage =
      package != null &&
      assets.any(
        (asset) =>
            asset is Map &&
            asset['name'] == package.fileName &&
            asset['state'] == 'uploaded',
      );
  return (
    version: tag.substring(1),
    downloadUri: hasPackage
        ? Uri.https(
            'github.com',
            '/$_repository/releases/download/$tag/${package.fileName}',
          )
        : null,
  );
}

bool isNewerAppVersion(String latestVersion, String installedVersion) =>
    Version.parse(latestVersion) > Version.parse(installedVersion);
