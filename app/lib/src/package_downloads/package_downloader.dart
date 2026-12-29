import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Why a download failed.
enum DownloadFailure {
  /// The server couldn't be reached, or the connection broke or stalled.
  unreachable,

  /// The server doesn't have the file.
  notFound,

  /// The server answered with anything else but the file.
  refused,

  /// The server sent more or less than the size expected.
  wrongSize,

  /// The user cancelled it.
  cancelled,
}

class DownloadException implements Exception {
  const DownloadException(this.failure, [this.detail = '']);

  final DownloadFailure failure;

  /// Technical text for the log, never shown on screen.
  final String detail;

  @override
  String toString() => 'DownloadException(${failure.name}: $detail)';
}

/// Cancels a download from outside it.
class DownloadCancellation {
  var _cancelled = false;
  void Function()? _onCancel;

  bool get cancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _onCancel?.call();
  }
}

/// The App's only use of the network: fetches a file over HTTPS, when the
/// user asked for it.
///
/// A request tells the server nothing but the address: a fixed `MintMancer`
/// User-Agent, no cookies, no identifiers. Redirects are followed one at a
/// time, at most [maxRedirects], only over HTTPS and only to the hosts the
/// caller allows.
///
/// It checks sizes only. That a file is the right one is for the caller to
/// check, against a checksum or a signature.
class PackageDownloader {
  /// [certificate], a PEM certificate, is trusted in place of the usual
  /// authorities when it is given: for a server on this computer, in tests
  /// and development.
  const PackageDownloader({
    this.certificate,
    this.connectTimeout = const Duration(seconds: 15),
    this.stallTimeout = const Duration(seconds: 30),
  });

  final String? certificate;

  /// How long connecting to a server may take.
  final Duration connectTimeout;

  /// How long a server may take to answer, and then to send anything more.
  final Duration stallTimeout;

  static const maxRedirects = 5;

  /// The file at [url], held in memory, of at most [maxBytes].
  Future<Uint8List> fetchBytes(
    Uri url, {
    required int maxBytes,
    required Set<String> redirectHosts,
  }) async {
    final bytes = BytesBuilder(copy: false);
    await _fetch(
      url,
      redirectHosts: redirectHosts,
      onData: (data) {
        bytes.add(data);
        if (bytes.length > maxBytes) {
          throw DownloadException(
            DownloadFailure.wrongSize,
            'more than $maxBytes bytes',
          );
        }
      },
    );
    return bytes.takeBytes();
  }

  /// Fetches the file at [url], of exactly [size] bytes, into [target],
  /// replacing it. Reports the bytes received so far to [onProgress].
  ///
  /// Throws [DownloadException], or [FileSystemException] when [target] can't
  /// be written. What was written by then is left for the caller to delete.
  Future<void> fetchFile(
    Uri url,
    File target, {
    required int size,
    required Set<String> redirectHosts,
    DownloadCancellation? cancellation,
    void Function(int received)? onProgress,
  }) async {
    final output = await target.open(mode: FileMode.writeOnly);
    var received = 0;
    try {
      await _fetch(
        url,
        redirectHosts: redirectHosts,
        cancellation: cancellation,
        onData: (data) async {
          received += data.length;
          if (received > size) {
            throw DownloadException(
              DownloadFailure.wrongSize,
              'more than $size bytes',
            );
          }
          await output.writeFrom(data);
          onProgress?.call(received);
        },
      );
      if (received != size) {
        throw DownloadException(
          DownloadFailure.wrongSize,
          '$received of $size bytes',
        );
      }
      await output.flush();
    } finally {
      await output.close();
    }
  }

  Future<void> _fetch(
    Uri url, {
    required Set<String> redirectHosts,
    required FutureOr<void> Function(List<int> data) onData,
    DownloadCancellation? cancellation,
  }) async {
    final client = HttpClient(context: _context())
      ..connectionTimeout = connectTimeout
      ..userAgent = 'MintMancer'
      ..autoUncompress = false;
    void throwIfCancelled() {
      if (cancellation?.cancelled ?? false) {
        throw const DownloadException(DownloadFailure.cancelled);
      }
    }

    // Closing the client breaks off a download, but not the TLS handshake
    // before it: that is left to end by itself.
    final cancelled = Completer<Never>();
    cancelled.future.ignore();
    cancellation?._onCancel = () {
      client.close(force: true);
      cancelled.completeError(
        const DownloadException(DownloadFailure.cancelled),
      );
    };
    try {
      throwIfCancelled();
      final response = await Future.any([
        _open(client, url, redirectHosts, throwIfCancelled),
        cancelled.future,
      ]);
      await for (final data in response.timeout(stallTimeout)) {
        throwIfCancelled();
        await onData(data);
      }
      throwIfCancelled();
    } on FileSystemException {
      rethrow;
    } on IOException catch (e) {
      // SocketException, HttpException, HandshakeException and the like.
      throwIfCancelled();
      throw DownloadException(DownloadFailure.unreachable, '$e');
    } on TimeoutException {
      throwIfCancelled();
      throw const DownloadException(DownloadFailure.unreachable, 'timed out');
    } on StateError catch (e) {
      // A client closed while it connects.
      throwIfCancelled();
      throw DownloadException(DownloadFailure.unreachable, '$e');
    } finally {
      cancellation?._onCancel = null;
      client.close(force: true);
    }
  }

  /// The answer with the file at [url], once every redirect is followed.
  Future<HttpClientResponse> _open(
    HttpClient client,
    Uri url,
    Set<String> redirectHosts,
    void Function() throwIfCancelled,
  ) async {
    var address = url;
    for (var redirects = 0; ; redirects++) {
      if (!address.isScheme('https')) {
        throw DownloadException(
          DownloadFailure.refused,
          'not an HTTPS address: ${address.scheme}://${address.host}',
        );
      }
      // The client's own timeout covers only the connection to a proxy, not
      // the proxy's answer or the TLS handshake that follow.
      final request = await client
          .getUrl(address)
          .timeout(connectTimeout + stallTimeout);
      try {
        throwIfCancelled();
      } on DownloadException {
        request.abort();
        rethrow;
      }
      request
        ..followRedirects = false
        ..persistentConnection = false
        // The bytes as they are: nothing is decompressed on the way.
        ..headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      final response = await request.close().timeout(stallTimeout);
      if (response.statusCode == HttpStatus.ok) return response;
      final location = response.headers.value(HttpHeaders.locationHeader);
      if (!response.isRedirect || location == null) {
        throw DownloadException(
          response.statusCode == HttpStatus.notFound
              ? DownloadFailure.notFound
              : DownloadFailure.refused,
          'status ${response.statusCode} from ${address.host}',
        );
      }
      if (redirects == maxRedirects) {
        throw const DownloadException(
          DownloadFailure.refused,
          'too many redirects',
        );
      }
      try {
        address = address.resolve(location);
      } on FormatException {
        throw const DownloadException(
          DownloadFailure.refused,
          'redirected to a malformed address',
        );
      }
      if (!redirectHosts.contains(address.host)) {
        throw DownloadException(
          DownloadFailure.refused,
          'redirected to ${address.host}',
        );
      }
    }
  }

  SecurityContext? _context() {
    final certificate = this.certificate;
    if (certificate == null) return null;
    try {
      return SecurityContext()
        ..setTrustedCertificatesBytes(utf8.encode(certificate));
    } on TlsException catch (e) {
      throw DownloadException(DownloadFailure.refused, '$e');
    }
  }
}
