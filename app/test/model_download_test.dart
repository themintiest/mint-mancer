// Downloading a Model from the Models page: the whole App against a fake
// Catalog server on this computer, real files and a fake Engine that reports
// what is installed when it starts.
import 'dart:async';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/src/services/catalog_source.dart';

import 'support/app.dart';
import 'support/catalog_server.dart';
import 'support/image_files.dart';
import 'support/model_download.dart';

void main() {
  testWidgets('a Model is downloaded, installed and used for a Job', (
    tester,
  ) async {
    final app = await ModelDownload.start(tester);
    await app.publish((s) => s.publish([TestPackage(s)]));
    await app.openModels();
    expect(app.server.requests, isEmpty, reason: 'the user asked for nothing');

    await app.openDialog();
    expect(find.text('Download the Model “Fast”?'), findsOneWidget);
    expect(find.textContaining('License: BSD-3-Clause'), findsOneWidget);
    expect(app.server.requested, ['catalog.json', 'license.txt']);

    await app.tap(find.widgetWithText(FilledButton, 'Download'));
    await app.waitForInstalled();

    expect(app.installed, ['1.0.0']);
    expect(
      Directory('${app.packages.path}/$fastModelId/1.0.0')
          .listSync()
          .map((file) => file.uri.pathSegments.last)
          .toSet(),
      {'package.json', 'weights.param', 'weights.bin', 'LICENSE'},
    );
    expect(app.leftovers, isEmpty);
    expect(app.engines.started, hasLength(2));

    // Chosen in the side panel, it runs the next Job.
    await app.tap(find.text('Image'));
    await dropFiles(tester, [ImageFiles(tempFolder()).png('a.png', 40, 30)]);
    await app.tap(find.byKey(const ValueKey('model-setting')));
    await app.tap(find.text('Fast').last);
    await app.tap(find.widgetWithText(FilledButton, 'Upscale'));
    expect(app.engines.current.jobRuns.single['model'], fastModelId);
  });

  testWidgets('a request tells the server nothing about the user', (
    tester,
  ) async {
    final app = await ModelDownload.start(tester);
    await app.publish((s) => s.publish([TestPackage(s)]));
    await app.openModels();
    await app.download();
    await app.waitForInstalled();

    for (final (path: _, :headers) in app.server.requests) {
      expect(headers['user-agent'], 'MintMancer');
      expect(headers.keys.toSet(), {
        'user-agent',
        'accept-encoding',
        'host',
        'connection',
      });
    }
  });

  testWidgets('a cancelled download leaves nothing behind', (tester) async {
    final app = await ModelDownload.start(tester);
    final until = Completer<void>();
    app.server.waits[packageFile] = (after: 200, until: until);
    await app.publish((s) => s.publish([TestPackage(s)]));
    await app.openModels();
    await app.download();
    await app.waitFor(find.textContaining('0.0 MB of'));

    await app.tap(find.text('Cancel'));
    await app.waitFor(find.widgetWithText(FilledButton, 'Download…'));

    until.complete();
    expect(app.installed, isEmpty);
    expect(app.leftovers, isEmpty);
    expect(app.engines.started, hasLength(1));
  });

  testWidgets('the running Job finishes before a Package is installed', (
    tester,
  ) async {
    final app = await ModelDownload.start(tester);
    await app.publish((s) => s.publish([TestPackage(s)]));
    await app.openModels();
    await app.tap(find.text('Image'));
    await dropFiles(tester, [ImageFiles(tempFolder()).png('a.png', 40, 30)]);
    await app.tap(find.widgetWithText(FilledButton, 'Upscale'));
    await app.tap(find.text('Models'));

    await app.download();
    await app.waitFor(find.textContaining('A running upscale finishes first'));
    await settleRealTime(tester);
    expect(app.installed, isEmpty);
    expect(app.engines.started, hasLength(1));

    app.engines.current.succeed();
    await app.waitForInstalled();
    expect(app.installed, ['1.0.0']);
  });

  testWidgets('an update replaces the older version', (tester) async {
    final app = await ModelDownload.start(tester);
    Directory('${app.packages.path}/$fastModelId/1.0.0')
        .createSync(recursive: true);
    await app.publish((s) => s.publish([TestPackage(s, version: '1.1.0')]));
    await app.openModels();
    await app.tap(find.text('Find Models'));
    await app.waitFor(find.text('Update…'));
    await app.tap(find.text('Update…'));
    await app.waitFor(find.textContaining(fastModelLicense.trim()));
    await app.tap(find.widgetWithText(FilledButton, 'Download'));
    await app.waitForInstalled();

    expect(app.installed, ['1.1.0']);
    expect(app.leftovers, isEmpty);
  });

  testWidgets('what an earlier session left behind is deleted', (tester) async {
    final app = await ModelDownload.start(tester);
    for (final name in ['downloads', 'installing/x-1.0.0']) {
      Directory('${app.folder.path}/$name').createSync(recursive: true);
    }
    await app.openModels();
    await settleRealTime(tester);
    expect(app.leftovers, isEmpty);
  });

  testWidgets('an App that trusts no key offers no downloads', (tester) async {
    final app = await ModelDownload.start(tester);
    await app.openModels(
      source: CatalogSource.ofThisApp(environment: const {}, release: true),
    );
    // Once a key is published this App has one to trust, and offers them.
    expect(
      find.text('Find Models'),
      CatalogSource.ofThisApp(environment: const {}).enabled
          ? findsOneWidget
          : findsNothing,
    );
  });

  test('a release build ignores another Catalog, key and certificate', () {
    final environment = {
      catalogUrlVariable: 'https://localhost:1/catalog.json',
      catalogKeyVariable: '${'A' * 43}=',
      catalogCertificateVariable: 'test/support/catalog_server.crt',
    };
    final debug = CatalogSource.ofThisApp(
      environment: environment,
      release: false,
    );
    expect(debug.url.host, 'localhost');
    expect(debug.trustedKeys.single.publicKey, '${'A' * 43}=');
    expect(debug.certificate, isNotNull);

    final release = CatalogSource.ofThisApp(
      environment: environment,
      release: true,
    );
    expect(release.url, Uri.parse(CatalogSource.publishedCatalog));
    expect(
      release.trustedKeys.map((key) => key.publicKey),
      isNot(contains('${'A' * 43}=')),
    );
    expect(release.certificate, isNull);
  });

  testWidgets('the released keys refuse what a test key signed', (
    tester,
  ) async {
    final app = await ModelDownload.start(tester);
    await app.publish((s) => s.publish([TestPackage(s)]));
    final other = (await tester.runAsync(() => SigningKey.of(9)))!;
    // The released keys, and one more so that the App offers downloads even
    // while it has none.
    await app.openModels(
      source: CatalogSource(
        url: app.server.source.url,
        certificate: app.server.source.certificate,
        redirectHosts: app.server.source.redirectHosts,
        trustedKeys: [
          ...CatalogSource.ofThisApp(
            environment: const {},
            release: true,
          ).trustedKeys,
          other.trusted,
        ],
      ),
    );
    await app.tap(find.text('Find Models'));
    await app.waitFor(find.textContaining('comes from its makers'));
  });

  group('the Catalog', () {
    /// Fetches the Catalog that [publish] serves, and expects [message].
    void refuses(
      String description,
      String message,
      Future<void> Function(CatalogServer server) publish, {
      Future<void> Function(ModelDownload app)? first,
    }) => testWidgets('is refused $description', (tester) async {
      final app = await ModelDownload.start(tester);
      await app.openModels();
      await first?.call(app);
      await app.publish(publish);
      await app.tap(
        first == null
            ? find.text('Find Models')
            : find.text('Refresh the list'),
      );
      await app.waitFor(find.textContaining(message));
      expect(find.text('Download…'), findsNothing);
    });

    refuses(
      'without a signature by a trusted key',
      'comes from its makers',
      (s) async =>
          s.publish([TestPackage(s)], signedBy: [await SigningKey.of(2)]),
    );
    refuses('when it is not a Catalog', 'comes from its makers', (s) async {
      s.files['catalog.json'] = [1, 2, 3];
    });
    refuses(
      'when it has expired',
      'has expired',
      (s) => s.publish([
        TestPackage(s),
      ], expires: clock.now().subtract(const Duration(days: 1))),
    );
    refuses(
      'when it is of a later format',
      'newer version of MintMancer',
      (s) => s.publish([TestPackage(s)], schemaVersion: 2, valid: false),
    );
    refuses(
      'when it is older than the last one accepted',
      'older than the one you had',
      (s) => s.publish([TestPackage(s)], version: 6),
      first: (app) async {
        await app.publish((s) => s.publish([TestPackage(s)], version: 7));
        await app.tap(find.text('Find Models'));
        await app.waitFor(find.text('Download…'));
      },
    );
    refuses(
      'when it is redirected to another host',
      'isn’t available right now',
      (s) async {
        await s.publish([TestPackage(s)]);
        s.redirects['catalog.json'] = s.address.replaceFirst(
          'localhost',
          '127.0.0.1',
        );
      },
    );
    refuses('when it is redirected off HTTPS', 'isn’t available right now', (
      s,
    ) async {
      await s.publish([TestPackage(s)]);
      s.redirects['catalog.json'] = s.address.replaceFirst('https', 'http');
    });
    refuses('after too many redirects', 'isn’t available right now', (s) async {
      await s.publish([TestPackage(s)]);
      s.redirects['catalog.json'] = '/get/catalog.json';
    });
    refuses('when the server has none', 'isn’t available right now', (s) async {
      s.files.clear();
    });

    testWidgets('is asked for once more when it is being replaced', (
      tester,
    ) async {
      final app = await ModelDownload.start(tester);
      await app.publish((s) => s.publish([TestPackage(s)]));
      app.server.missing['catalog.json'] = 1;
      await app.openModels();
      await app.tap(find.text('Find Models'));
      await app.waitFor(find.text('Download…'));
    });

    testWidgets('is accepted with a second signature by an unknown key', (
      tester,
    ) async {
      final app = await ModelDownload.start(tester);
      await app.publish(
        (s) async => s.publish(
          [TestPackage(s)],
          signedBy: [await SigningKey.of(2), s.key],
          packagesSignedBy: [await SigningKey.of(2), s.key],
        ),
      );
      await app.openModels();
      await app.download();
      await app.waitForInstalled();
    });

    testWidgets('no server at all is a connection problem', (tester) async {
      final app = await ModelDownload.start(tester);
      await app.openModels(
        source: CatalogSource(
          url: Uri.parse('https://localhost:1/catalog.json'),
          trustedKeys: app.server.source.trustedKeys,
        ),
      );
      await app.tap(find.text('Find Models'));
      await app.waitFor(find.textContaining('couldn’t connect'));
    });
  });

  testWidgets('a Model this computer or App can’t use can’t be downloaded', (
    tester,
  ) async {
    for (final (change, message) in [
      ({'min_app_version': '99.0.0'}, 'Needs a newer version of MintMancer.'),
      (
        {
          'runtimes': ['torch'],
        },
        'Can’t run on this computer.',
      ),
    ]) {
      final app = await ModelDownload.start(tester);
      await app.publish(
        (s) => s.publish([TestPackage(s)..entry.addAll(change)]),
      );
      await app.openModels();
      await app.tap(find.text('Find Models'));
      await app.waitFor(find.text(message));
      final button = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Download…'),
      );
      expect(button.onPressed, isNull);
      await closeApp(tester);
    }
  });

  group('a Package', () {
    /// Downloads the Package that [publish] serves, and expects [message] and
    /// a packages folder that never changed.
    void refuses(
      String description,
      String message,
      Future<void> Function(CatalogServer server) publish, {
      bool skip = false,
    }) => testWidgets('is refused $description', (tester) async {
      final app = await ModelDownload.start(tester);
      await app.publish(publish);
      await app.openModels();
      await app.download();
      await app.waitFor(find.textContaining(message));
      expect(app.installed, isEmpty);
      expect(app.leftovers, isEmpty);
      expect(app.engines.started, hasLength(1));
      expect(find.widgetWithText(FilledButton, 'Download…'), findsOneWidget);
    }, skip: skip);

    refuses(
      'without a signature by a trusted key',
      'comes from its makers',
      (s) async => s.publish(
        [TestPackage(s)],
        packagesSignedBy: [await SigningKey.of(2)],
      ),
    );
    refuses('when a file is not the signed one', 'was damaged', (s) {
      final package = TestPackage(s);
      package.files['weights.param'] = [1, 2, 3];
      return s.publish([package]);
    });
    refuses('when a file is missing', 'was damaged', (s) {
      final package = TestPackage(s);
      package.files.remove('weights.bin');
      return s.publish([package]);
    });
    refuses('when a file would land outside it', 'comes from its makers', (s) {
      final package = TestPackage(s);
      (package.manifest['files']! as List<Object?>).add({
        'path': '../outside',
        'sha256': '0' * 64,
      });
      return s.publish([package]);
    });
    refuses('when it is another one', 'comes from its makers', (s) {
      final package = TestPackage(s);
      package.manifest['version'] = '0.9.0';
      return s.publish([package]);
    });
    refuses('when it is for a newer Engine', 'newer version of MintMancer', (
      s,
    ) {
      final package = TestPackage(s);
      package.manifest['compatible_engine'] = {'min': '9.0.0'};
      return s.publish([package]);
    });
    refuses('when its license is not the one shown', 'comes from its makers', (
      s,
    ) {
      final package = TestPackage(s);
      package.manifest['license'] = {
        'id': 'BSD-3-Clause',
        'files': ['weights.param'],
      };
      return s.publish([package]);
    });
    refuses('when it unpacks to more than said', 'was damaged', (s) {
      final package = TestPackage(s);
      package.entry['unpacked_size'] = 1000;
      return s.publish([package]);
    });
    refuses('when the file was changed', 'was damaged', (s) async {
      await s.publish([TestPackage(s)]);
      final bytes = [...s.files[packageFile]!];
      bytes[bytes.length ~/ 2] ^= 1;
      s.files[packageFile] = bytes;
    });
    refuses('when the file is longer than said', 'was damaged', (s) async {
      await s.publish([TestPackage(s)]);
      s.files[packageFile] = [...s.files[packageFile]!, 0];
    });
    refuses(
      'when the drive has too little room',
      'enough free space',
      (s) {
        final package = TestPackage(s);
        package.entry['unpacked_size'] = 1 << 60;
        return s.publish([package]);
      },
      // The App reads the free space from Windows.
      skip: !Platform.isWindows,
    );
    refuses('when the connection breaks', 'couldn’t connect', (s) async {
      await s.publish([TestPackage(s)]);
      s.cutOff[packageFile] = 300;
    });
  });

  testWidgets('a license that is not the listed one stops the download', (
    tester,
  ) async {
    final app = await ModelDownload.start(tester);
    await app.publish((s) async {
      await s.publish([TestPackage(s)]);
      s.files['license.txt'] = List.filled(fastModelLicense.length, 65);
    });
    await app.openModels();
    await app.tap(find.text('Find Models'));
    await app.waitFor(find.text('Download…'));
    await app.tap(find.text('Download…'));
    await app.waitFor(find.textContaining('was damaged'));
    expect(find.widgetWithText(FilledButton, 'Download'), findsNothing);
    expect(app.server.requested, isNot(contains(packageFile)));
  });
}
