// Ported from the Open POS Cloud backup companion (app/lib/services/tus.dart).
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'package:pos_app/features/cloud_backup/config.dart';

class UploadException implements Exception {
  UploadException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The upload was asked to stop ([TusUploader.cancelled]).
class UploadCancelledException extends UploadException {
  UploadCancelledException() : super('The backup was stopped.');
}

/// Minimal TUS 1.0 client for Supabase Storage resumable uploads. Sends the
/// file in fixed-size PATCH requests and resumes from the server's offset
/// after a failed chunk.
class TusUploader {
  TusUploader({
    required this.client,
    required this.accessToken,
    required this.anonKey,
    required this.endpoint,
    this.chunkBytes = CloudConfig.uploadChunkBytes,
    this.maxRetries = 3,
    this.cancelled,
  });

  /// Checked before every request: true stops the upload with
  /// [UploadCancelledException].
  final bool Function()? cancelled;

  final http.Client client;
  final Future<String> Function() accessToken;
  final String anonKey;
  final String endpoint;
  final int chunkBytes;
  final int maxRetries;

  Future<Map<String, String>> _auth() async => {
        'Authorization': 'Bearer ${await accessToken()}',
        'apikey': anonKey,
        'Tus-Resumable': '1.0.0',
      };

  /// Uploads [file] to [objectPath] in bucket [CloudConfig.bucket].
  Future<void> upload(File file, String objectPath,
      {void Function(int sent, int total)? onProgress}) async {
    final total = await file.length();
    if (cancelled?.call() ?? false) throw UploadCancelledException();
    String b64(String s) => base64.encode(utf8.encode(s));
    final create = await client.post(Uri.parse(endpoint), headers: {
      ...await _auth(),
      'Upload-Length': '$total',
      'Upload-Metadata': 'bucketName ${b64(CloudConfig.bucket)},'
          'objectName ${b64(objectPath)},'
          'contentType ${b64('application/octet-stream')},'
          'cacheControl ${b64('3600')}',
      'x-upsert': 'false',
    });
    if (create.statusCode != 201) {
      throw UploadException(
          'Could not start the upload (${create.statusCode}).');
    }
    final loc = create.headers['location'];
    if (loc == null) throw UploadException('No upload location returned.');
    final base = Uri.parse(endpoint);
    final url = base.resolve(loc);
    // The chunks carry the user's token: only ever to the storage host.
    if (url.scheme != base.scheme ||
        url.host != base.host ||
        url.port != base.port) {
      throw UploadException('The upload location was not the storage host.');
    }

    var offset = 0;
    final raf = await file.open();
    try {
      var failures = 0;
      while (offset < total) {
        if (cancelled?.call() ?? false) throw UploadCancelledException();
        final n = (total - offset) < chunkBytes ? total - offset : chunkBytes;
        await raf.setPosition(offset);
        final bytes = Uint8List.fromList(await raf.read(n));
        http.Response res;
        try {
          res = await client.patch(url,
              headers: {
                ...await _auth(),
                'Upload-Offset': '$offset',
                'Content-Type': 'application/offset+octet-stream',
              },
              body: bytes);
        } on SocketException {
          res = http.Response('', 599);
        } on http.ClientException {
          res = http.Response('', 599);
        }
        if (res.statusCode == 204 || res.statusCode == 200) {
          offset =
              int.tryParse(res.headers['upload-offset'] ?? '') ?? offset + n;
          failures = 0;
          onProgress?.call(offset, total);
        } else {
          if (++failures > maxRetries) {
            throw UploadException('Upload failed (${res.statusCode}).');
          }
          offset = await _serverOffset(url, offset);
        }
      }
    } finally {
      await raf.close();
    }
  }

  Future<int> _serverOffset(Uri url, int fallback) async {
    try {
      final r = await client.head(url, headers: await _auth());
      return int.tryParse(r.headers['upload-offset'] ?? '') ?? fallback;
    } catch (_) {
      return fallback;
    }
  }
}

/// Splits a file length into upload chunk ranges (display and tests).
List<(int, int)> chunkRanges(int total, int chunk) {
  final out = <(int, int)>[];
  for (var o = 0; o < total; o += chunk) {
    out.add((o, (o + chunk) > total ? total : o + chunk));
  }
  return out;
}
