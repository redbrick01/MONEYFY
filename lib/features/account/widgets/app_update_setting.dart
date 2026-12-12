import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:moneyfy/components/cards/status_card.dart';
import 'package:moneyfy/components/feedback/app_snackbar.dart';
import 'package:moneyfy/components/icons/app_icon.dart';
import 'package:moneyfy/components/rows/settings_action_row.dart';
import 'package:moneyfy/components/section_card.dart';
import 'package:moneyfy/design_system/context_extensions.dart';
import 'package:moneyfy/design_system/spec.dart';
import 'package:moneyfy/features/account/services/app_update_service.dart';

class AppUpdateSetting extends StatefulWidget {
  const AppUpdateSetting({
    super.key,
    required this.isActive,
    this.installedVersion = appReleaseVersion,
    this.embedded = false,
  });

  final bool isActive;
  final String installedVersion;
  final bool embedded;

  @override
  State<AppUpdateSetting> createState() => _AppUpdateSettingState();
}

class _AppUpdateSettingState extends State<AppUpdateSetting> {
  static const _upToDateMessage = '현재 설치된 버전이 최신이에요.';
  final _package = UpdatePackage.current;
  AppRelease? _latestRelease;
  String? _developmentVersion;
  bool _isUpToDate = false;
  bool _isChecking = false;
  bool _isOpeningDownload = false;

  @override
  void initState() {
    super.initState();
    if (widget.installedVersion.isEmpty) _loadDevelopmentVersion();
    if (widget.isActive) _checkAutomatically();
  }

  @override
  void didUpdateWidget(covariant AppUpdateSetting oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.installedVersion.isEmpty &&
        oldWidget.installedVersion.isNotEmpty) {
      _loadDevelopmentVersion();
    }
    if (widget.isActive && !oldWidget.isActive) _checkAutomatically();
  }

  Future<void> _loadDevelopmentVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (!mounted || info.version.isEmpty) return;
      final buildNumber = info.buildNumber;
      setState(() {
        _developmentVersion = buildNumber.isEmpty
            ? info.version
            : '${info.version}+$buildNumber';
      });
    } catch (_) {
      // The public release can still be checked if package metadata is missing.
    }
  }

  void _checkAutomatically() {
    if (_package == null || widget.installedVersion.isEmpty) return;
    _checkForUpdate();
  }

  Future<void> _checkForUpdate({bool manual = false}) async {
    if (_isChecking) return;
    setState(() => _isChecking = true);
    final client = http.Client();
    try {
      final release = await fetchLatestAppRelease(client, _package);
      if (!mounted) return;
      final installedVersion = widget.installedVersion;
      final isNewer =
          release != null &&
          (installedVersion.isEmpty ||
              isNewerAppVersion(release.version, installedVersion));
      setState(() {
        _latestRelease = release;
        _isUpToDate = release != null && !isNewer;
      });
      if ((isNewer && release.downloadUri != null) ||
          !manual ||
          !widget.isActive) {
        return;
      }
      final message = switch (release) {
        null => '공개 릴리스가 아직 없어요.',
        _ when !isNewer => _upToDateMessage,
        _ when _package == null => '이 기기용 공개 설치 파일은 제공하지 않아요.',
        _ => '이 기기용 설치 파일이 아직 게시되지 않았어요.',
      };
      AppSnackBar.showInfo(context, message, hasFloatingNavInset: true);
    } catch (_) {
      if (!mounted || !manual || !widget.isActive) return;
      AppSnackBar.showError(
        context,
        '업데이트를 확인하지 못했어요. 다시 시도해 주세요.',
        hasFloatingNavInset: true,
      );
    } finally {
      client.close();
      if (mounted) setState(() => _isChecking = false);
    }
  }

  Future<void> _download(Uri uri) async {
    if (_isOpeningDownload) return;
    setState(() => _isOpeningDownload = true);
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // The system can fail to open the download URL.
    } finally {
      if (mounted) setState(() => _isOpeningDownload = false);
    }
    if (!mounted || !widget.isActive) return;
    AppSnackBar.showError(
      context,
      '다운로드를 열지 못했어요. 다시 시도해 주세요.',
      hasFloatingNavInset: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDevelopment = widget.installedVersion.isEmpty;
    final currentVersion = isDevelopment
        ? '현재 버전 ${_developmentVersion ?? '확인 불가'} (개발 빌드)'
        : '현재 버전 ${widget.installedVersion}';
    final release = _latestRelease;
    final latestVersion = release == null
        ? null
        : '최신 공개 버전 ${release.version}';
    final uri = release?.downloadUri;
    if (latestVersion != null && uri != null && !_isUpToDate) {
      final title = isDevelopment ? '공개 버전 다운로드' : '새 업데이트가 있어요';
      final downloadLabel = _isOpeningDownload ? '다운로드 여는 중…' : '다운로드';
      final onDownload = _isOpeningDownload ? null : () => _download(uri);
      return Semantics(
        liveRegion: true,
        child: widget.embedded
            ? SettingsActionRow(
                icon: VisualSpec.icon.sync,
                title: title,
                subtitle: '$latestVersion · $downloadLabel\n$currentVersion',
                subtitleMaxLines: null,
                enabled: !_isOpeningDownload,
                onTap: onDownload,
              )
            : StatusCard(
                icon: AppIconName.sync,
                title: title,
                description: latestVersion,
                meta: currentVersion,
                primaryLabel: downloadLabel,
                onPrimary: onDownload,
                iconBackgroundColor: context.colors.primaryContainer,
                iconColor: context.colors.primary,
              ),
      );
    }

    final row = SettingsActionRow(
      icon: VisualSpec.icon.sync,
      title: _isChecking ? '업데이트 확인 중…' : '업데이트 확인',
      subtitle: [
        if (_isUpToDate && !_isChecking) _upToDateMessage,
        currentVersion,
        ?latestVersion,
        if (_package == null) '이 기기용 공개 설치 파일은 제공하지 않아요.',
      ].join('\n'),
      subtitleMaxLines: null,
      enabled: !_isChecking,
      onTap: () => _checkForUpdate(manual: true),
    );
    return widget.embedded ? row : SectionCard(child: row);
  }
}
