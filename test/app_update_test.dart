import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:moneyfy/design_system/app_theme.dart';
import 'package:moneyfy/features/account/screens/my_page.dart';
import 'package:moneyfy/features/account/services/app_update_service.dart';
import 'package:moneyfy/features/account/widgets/app_update_setting.dart';
import 'package:package_info_plus/package_info_plus.dart';

String _releaseBody(
  String fileName, {
  String tag = 'v12.10.3',
  String state = 'uploaded',
}) => jsonEncode({
  'tag_name': tag,
  'draft': false,
  'prerelease': false,
  'assets': [
    {'name': fileName, 'state': state},
  ],
});

void main() {
  test('builds a direct URL for each uploaded platform package', () async {
    for (final package in UpdatePackage.values) {
      final client = MockClient((request) async {
        expect(
          request.url.toString(),
          'https://api.github.com/repos/redbrick01/Moneyfi/releases/latest',
        );
        return http.Response(_releaseBody(package.fileName), 200);
      });
      final release = await fetchLatestAppRelease(client, package);
      expect(release?.version, '12.10.3');
      expect(
        release?.downloadUri.toString(),
        'https://github.com/redbrick01/Moneyfi/releases/download/v12.10.3/${package.fileName}',
      );
    }
  });

  test('preserves the build suffix used by existing releases', () async {
    const package = UpdatePackage.macos;
    final client = MockClient(
      (_) async => http.Response(
        _releaseBody(package.fileName, tag: 'v1.0.0-build.4'),
        200,
      ),
    );
    final release = await fetchLatestAppRelease(client, package);
    expect(release?.version, '1.0.0-build.4');
    expect(
      release?.downloadUri?.path,
      '/redbrick01/Moneyfi/releases/download/v1.0.0-build.4/moneyfy-macos-arm64.zip',
    );
  });

  test(
    'compares version components numerically and never offers a downgrade',
    () {
      expect(isNewerAppVersion('1.10.0', '1.9.9'), isTrue);
      expect(isNewerAppVersion('1.10.0', '1.10.0'), isFalse);
      expect(isNewerAppVersion('1.9.9', '1.10.0'), isFalse);
      expect(isNewerAppVersion('1.0.0-build.10', '1.0.0-build.9'), isTrue);
    },
  );

  test('discards absent or incomplete platform assets', () async {
    final client = MockClient(
      (_) async => http.Response(
        _releaseBody(UpdatePackage.macos.fileName, state: 'starter'),
        200,
      ),
    );
    expect(
      (await fetchLatestAppRelease(client, UpdatePackage.macos))?.downloadUri,
      isNull,
    );
    expect(
      (await fetchLatestAppRelease(client, UpdatePackage.android))?.downloadUri,
      isNull,
    );
  });

  test('checks the public version on devices without an installer', () async {
    final client = MockClient(
      (_) async => http.Response(_releaseBody('moneyfy-android.apk'), 200),
    );
    final release = await fetchLatestAppRelease(client, null);
    expect(release?.version, '12.10.3');
    expect(release?.downloadUri, isNull);
  });

  test('distinguishes no public release from a server failure', () async {
    expect(
      await fetchLatestAppRelease(
        MockClient((_) async => http.Response('', 404)),
        UpdatePackage.macos,
      ),
      isNull,
    );
    await expectLater(
      fetchLatestAppRelease(
        MockClient((_) async => http.Response('', 403)),
        UpdatePackage.macos,
      ),
      throwsA(isA<http.ClientException>()),
    );
  });

  testWidgets('My shows the download card without configuring login', (
    tester,
  ) async {
    PackageInfo.setMockInitialValues(
      appName: 'Moneyfy',
      packageName: 'moneyfy',
      version: '1.2.3',
      buildNumber: '45',
      buildSignature: '',
    );
    await http.runWithClient(
      () async {
        await tester.pumpWidget(
          MaterialApp(theme: AppTheme.light, home: const MyPage()),
        );
        await tester.pumpAndSettle();
        expect(
          tester.getTopLeft(find.byType(AppUpdateSetting)).dy,
          greaterThan(tester.getBottomLeft(find.text('동기화 설정이 필요해요')).dy),
        );
        if (appReleaseVersion.isEmpty) {
          const developmentVersion = '현재 버전 1.2.3+45 (개발 빌드)';
          expect(find.text(developmentVersion), findsOneWidget);
          await tester.tap(find.text('업데이트 확인'));
          await tester.pumpAndSettle();
          expect(find.text('공개 버전 다운로드'), findsOneWidget);
          expect(find.text(developmentVersion), findsOneWidget);
        } else if (!isNewerAppVersion('12.10.3', appReleaseVersion)) {
          expect(find.textContaining('현재 설치된 버전이 최신이에요.'), findsOneWidget);
          expect(find.text('다운로드'), findsNothing);
          return;
        } else {
          expect(find.text('새 업데이트가 있어요'), findsOneWidget);
        }
        expect(find.text('최신 공개 버전 12.10.3'), findsOneWidget);
        expect(find.text('다운로드'), findsOneWidget);
        expect(find.byType(AlertDialog), findsNothing);
      },
      () => MockClient(
        (_) async =>
            http.Response(_releaseBody(UpdatePackage.current!.fileName), 200),
      ),
    );
  }, skip: UpdatePackage.current == null);

  testWidgets(
    'entering My checks again and shows an update only when it can be downloaded',
    (tester) async {
      var requests = 0;
      var tag = 'v12.9.9';
      var assetState = 'uploaded';

      Future<void> setMyActive(bool active) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: Scaffold(
              body: AppUpdateSetting(
                isActive: active,
                installedVersion: '12.9.9',
                embedded: true,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await http.runWithClient(
        () async {
          await setMyActive(false);
          expect(requests, 0);
          await setMyActive(true);
          expect(requests, 1);
          expect(find.text('새 업데이트가 있어요'), findsNothing);
          expect(find.textContaining('현재 설치된 버전이 최신이에요.'), findsOneWidget);

          tag = 'v12.10.3';
          assetState = 'starter';
          await setMyActive(false);
          await setMyActive(true);
          expect(requests, 2);
          expect(find.text('새 업데이트가 있어요'), findsNothing);
          expect(find.textContaining('현재 설치된 버전이 최신이에요.'), findsNothing);
          expect(find.textContaining('최신 공개 버전 12.10.3'), findsOneWidget);

          assetState = 'uploaded';
          await setMyActive(false);
          await setMyActive(true);
          expect(requests, 3);
          expect(find.text('새 업데이트가 있어요'), findsOneWidget);
          expect(
            find.textContaining('최신 공개 버전 12.10.3 · 다운로드'),
            findsOneWidget,
          );

          tag = 'v12.9.8';
          await setMyActive(false);
          await setMyActive(true);
          expect(requests, 4);
          expect(find.textContaining('· 다운로드'), findsNothing);
          expect(find.textContaining('현재 설치된 버전이 최신이에요.'), findsOneWidget);
        },
        () => MockClient((_) async {
          requests++;
          return http.Response(
            _releaseBody(
              UpdatePackage.current!.fileName,
              tag: tag,
              state: assetState,
            ),
            200,
          );
        }),
      );
    },
    skip: UpdatePackage.current == null,
  );
}
