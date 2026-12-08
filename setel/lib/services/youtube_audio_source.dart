import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import '../core/errors.dart';

class StreamChunkException implements Exception {
  final String? videoId;
  final String range;
  final int? statusCode;
  final String message;

  StreamChunkException({
    this.videoId,
    required this.range,
    this.statusCode,
    required this.message,
  });

  @override
  String toString() =>
      'StreamChunkException(videoId: $videoId, range: $range, status: $statusCode, message: $message)';
}

class SeekBeyondEofException extends StreamChunkException {
  final int? totalBytes;

  SeekBeyondEofException({
    super.videoId,
    required super.range,
    required super.statusCode,
    required super.message,
    this.totalBytes,
  });

  @override
  String toString() =>
      'SeekBeyondEofException(videoId: $videoId, range: $range, status: $statusCode, totalBytes: $totalBytes, message: $message)';
}

/// Probe ukuran total (bytes) audio stream dari YouTube CDN via header Content-Range (Range: bytes=0-0).
/// Mengembalikan total bytes jika berhasil, atau null jika gagal/timeout (tidak pernah throw).
Future<int?> probeStreamTotalBytes(
  Uri url,
  Map<String, String> headers, {
  int? tag,
  String? videoId,
  HttpClient? httpClient,
  Duration timeout = const Duration(seconds: 5),
  String logTag = 'YouTubeService',
}) async {
  HttpClient? client;
  final ownsClient = httpClient == null;
  try {
    client = httpClient ?? HttpClient();
    client.connectionTimeout = timeout;

    final req = await client.getUrl(url).timeout(timeout);
    headers.forEach((k, v) => req.headers.set(k, v));
    req.headers.set('Range', 'bytes=0-0');

    final resp = await req.close().timeout(timeout);
    try {
      if (resp.statusCode == 206) {
        final contentRange = resp.headers.value('content-range');
        if (contentRange != null) {
          final match = RegExp(r'/(\d+)$').firstMatch(contentRange.trim());
          if (match != null) {
            final total = int.tryParse(match.group(1) ?? '');
            if (total != null && total > 0) {
              debugPrint(
                  '[$logTag] probe totalBytes itag=${tag ?? 'unknown'}: 0 -> $total (Content-Range)');
              return total;
            }
          }
        }
      } else if (resp.statusCode == 200 && resp.contentLength > 0) {
        final total = resp.contentLength;
        debugPrint(
            '[$logTag] probe totalBytes itag=${tag ?? 'unknown'}: 0 -> $total (Content-Length 200)');
        return total;
      }
    } finally {
      await resp.drain().catchError((_) {});
    }
  } catch (e) {
    debugPrint('[$logTag] probe totalBytes itag=${tag ?? 'unknown'} error: $e');
  } finally {
    if (ownsClient && client != null) {
      client.close(force: true);
    }
  }

  debugPrint(
      '[$logTag] probe totalBytes itag=${tag ?? 'unknown'} GAGAL, tetap 0');
  return null;
}

Future<int> _probeByteRangeStatus(
  HttpClient client,
  Uri url,
  Map<String, String> headers,
  String rangeHeader,
  Duration timeout,
) async {
  final req = await client.getUrl(url).timeout(timeout);
  headers.forEach((k, v) => req.headers.set(k, v));
  req.headers.set('Range', rangeHeader);

  final resp = await req.close().timeout(timeout);
  try {
    return resp.statusCode;
  } finally {
    try {
      final socket =
          await resp.detachSocket().timeout(const Duration(seconds: 1));
      socket.destroy();
    } catch (_) {
      try {
        await resp.drain<void>().timeout(const Duration(seconds: 1));
      } catch (_) {}
    }
  }
}

/// Memverifikasi apakah CDN mengizinkan request Range di mid-range DAN chunk awal (`bytes=0-1023`).
/// Hanya HTTP 206 (Partial Content) yang dianggap seekable/terverifikasi.
/// Mengembalikan `false` pada 401/403/410 maupun 200 (Range diabaikan),
/// dan tetap fail-open (`true`) pada error jaringan/timeout atau file <= 1.2 MB.
Future<bool> probeStreamMidRangeSupport(
  Uri url,
  Map<String, String> headers,
  int totalBytes, {
  int? tag,
  String? videoId,
  HttpClient? httpClient,
  Duration timeout = const Duration(seconds: 4),
  String logTag = 'YouTubeService',
}) async {
  if (totalBytes <= 1200 * 1024) {
    return true;
  }

  final offset = totalBytes > 3145728 ? totalBytes ~/ 2 : totalBytes - 512;
  HttpClient? client;
  final ownsClient = httpClient == null;
  try {
    client = httpClient ?? HttpClient();
    client.connectionTimeout = timeout;

    final probes = <({String label, String range})>[
      (label: 'mid-range', range: 'bytes=$offset-$offset'),
      (label: 'chunk-0', range: 'bytes=0-1023'),
    ];

    for (final probe in probes) {
      final statusCode = await _probeByteRangeStatus(
        client,
        url,
        headers,
        probe.range,
        timeout,
      );
      if (statusCode == 403 || statusCode == 401 || statusCode == 410) {
        debugPrint(
            '[$logTag] probe ${probe.label} itag=${tag ?? 'unknown'} videoId=$videoId range=${probe.range} -> HTTP $statusCode (seek/play diblokir)');
        return false;
      }
      if (statusCode != HttpStatus.partialContent) {
        debugPrint(
            '[$logTag] probe ${probe.label} itag=${tag ?? 'unknown'} videoId=$videoId range=${probe.range} -> HTTP $statusCode (bukan 206, Range diabaikan)');
        return false;
      }
    }
    return true;
  } catch (e) {
    debugPrint(
        '[$logTag] probe mid-range itag=${tag ?? 'unknown'} error non-fatal: $e');
    return true;
  } finally {
    if (ownsClient && client != null) {
      client.close(force: true);
    }
  }
}

/// Custom [StreamAudioSource] untuk memutar YouTube audio stream tanpa hambatan.
///
/// Melalui kelas ini, just_audio menjalankan proxy lokal (127.0.0.1) sehingga ExoPlayer
/// meminta range ke localhost, dan kelas ini mengambil byte audio dari YouTube CDN
/// dalam chunk aman (512KB) dengan User-Agent yang sesuai serta retry otomatis bila ada gangguan jaringan.
class YouTubeAudioSource extends StreamAudioSource {
  static ChunkErrorInfo? lastChunkError;
  static StreamChunkException? lastChunkException;
  static void resetLastChunkError() {
    lastChunkError = null;
    lastChunkException = null;
  }

  final Uri uri;
  final Map<String, String> headers;
  final int totalBytes;
  final String contentType;
  final String? videoId;
  final String? clientName;
  final int? itag;
  final bool isOpus;
  final Future<({Uri url, Map<String, String> headers, int totalBytes})> Function(
      {bool fallbackNonOpus})? onReResolveUrl;
  final HttpClient? httpClient;
  final Duration chunkTimeout;

  Future<int?>? _probeFuture;
  int? _probedTotalBytes;

  YouTubeAudioSource({
    required this.uri,
    required this.headers,
    required this.totalBytes,
    required this.contentType,
    this.videoId,
    this.clientName,
    this.itag,
    this.isOpus = false,
    this.onReResolveUrl,
    this.httpClient,
    this.chunkTimeout = const Duration(seconds: 15),
    super.tag,
  });

  // Invariant: bila rangeRequestsSupported == true dan ada kemungkinan request range masuk,
  // contentLength untuk request range terbuka tidak boleh null.
  @override
  Future<StreamAudioResponse> request([int? start, int? end]) async {
    final startByte = start ?? 0;

    int effectiveTotalBytes = totalBytes;
    if (effectiveTotalBytes <= 0) {
      if (_probedTotalBytes == null) {
        _probeFuture ??= probeStreamTotalBytes(
          uri,
          headers,
          tag: itag ?? (tag is int ? tag as int : null),
          videoId: videoId,
          httpClient: httpClient,
          logTag: 'YouTubeAudioSource',
        );
        _probedTotalBytes = await _probeFuture;
      }
      if (_probedTotalBytes != null && _probedTotalBytes! > 0) {
        effectiveTotalBytes = _probedTotalBytes!;
      }
    }

    final bool rangeSupported = effectiveTotalBytes > 0;
    if (!rangeSupported) {
      debugPrint(
          '[YouTubeAudioSource] totalBytes tidak diketahui untuk itag ${itag ?? (tag is int ? tag : 'unknown')} (videoId: $videoId), range dimatikan (seek jadi lambat tapi putar jalan)');
    }

    final int? requestedEnd = (end != null && end > startByte)
        ? end
        : (effectiveTotalBytes > 0 ? effectiveTotalBytes : null);

    final int? contentLength = requestedEnd != null
        ? (requestedEnd - startByte)
        : (rangeSupported ? null : -1);

    // Seek/chapter ke posisi DI LUAR akhir stream audio (start > totalBytes):
    // JANGAN kembalikan respons kosong (contentLength <= 0 membuat proxy
    // just_audio menutup stream -> ExoPlayer 'completed' -> seek gagal tanpa
    // klasifikasi). Lempar SeekBeyondEofException supaya seek() masuk jalur
    // 1B (clamp / 5 detik lebih awal / akhir lagu), bukan recovery buta yang
    // mengulang posisi mustahil yang sama.
    // BATASNYA sengaja '>' (bukan '>='): request yang start-nya TEPAT di EOF
    // (start == totalBytes) adalah probe akhir-file yang sah dari just_audio
    // dan HARUS berakhir normal dengan stream kosong (kontrak test lama
    // 'status 416 dengan current >= totalBytes ...' — server 416 ditangani
    // di byteStream). Seek chapter ke posisi di luar EOF selalu mendarat
    // di start > totalBytes, jadi kasus nyatanya tetap tertangkap.
    // Hanya bila totalBytes diketahui; bila tidak diketahui, biarkan
    // perilaku lama (range dimatikan).
    if (effectiveTotalBytes > 0 && startByte > effectiveTotalBytes) {
      lastChunkError = ChunkErrorInfo(
        videoId: videoId,
        statusCode: 416,
        range: '$startByte-${requestedEnd ?? effectiveTotalBytes}',
        clientName: clientName,
      );
      final beyondEofErr = SeekBeyondEofException(
        videoId: videoId,
        range: '$startByte-${requestedEnd ?? effectiveTotalBytes}',
        statusCode: 416,
        totalBytes: effectiveTotalBytes,
        message:
            'seek-beyond-eof: posisi $startByte di luar totalBytes $effectiveTotalBytes',
      );
      lastChunkException = beyondEofErr;
      debugPrint(
          '[YouTubeAudioSource] request() start=$startByte >= totalBytes=$effectiveTotalBytes, lempar SeekBeyondEofException (videoId: $videoId)');
      throw beyondEofErr;
    }

    Stream<List<int>> byteStream() async* {
      var client = httpClient ?? HttpClient();
      client.connectionTimeout = const Duration(seconds: 10);
      const chunkSize = 512 * 1024; // 512 KB chunk aman & responsif
      var currentUri = uri;
      var currentHeaders = Map<String, String>.of(headers);
      var currentTotalBytes = effectiveTotalBytes;
      var current = startByte;
      int? effectiveEnd = requestedEnd;
      bool hasReResolved416 = false;
      bool hasReResolvedMidStream = false;
      bool hasCorrectedTotalBytes = false;
      int totalStreamedBytes = 0;

      try {
        while (effectiveEnd == null || current < effectiveEnd) {
          var to = effectiveEnd != null
              ? min(current + chunkSize - 1, effectiveEnd - 1)
              : current + chunkSize - 1;
          int expectedBytes = to - current + 1;
          int retryCount = 0;
          bool chunkSuccess = false;

          while (retryCount < 3 && !chunkSuccess) {
            HttpClientRequest? req;
            HttpClientResponse? resp;
            try {
              req = await client.getUrl(currentUri);
              currentHeaders.forEach((k, v) => req!.headers.set(k, v));
              req.headers.set('Range', 'bytes=$current-$to');
              resp = await req.close().timeout(chunkTimeout);

              // Status 416 (Range Not Satisfiable)
              if (resp.statusCode == 416) {
                await resp.drain().catchError((_) {});
                debugPrint(
                    '[YouTubeAudioSource] Status 416 diterima (current: $current, totalBytes: $currentTotalBytes, videoId: $videoId)');
                if (currentTotalBytes > 0 && current >= currentTotalBytes) {
                  debugPrint(
                      '[YouTubeAudioSource] current ($current) >= totalBytes ($currentTotalBytes), stream berakhir normal.');
                  return;
                }
                // Bila belum mencapai totalBytes, coba resolve ulang URL stream 1x lalu lanjutkan
                if (onReResolveUrl != null && !hasReResolved416) {
                  hasReResolved416 = true;
                  debugPrint(
                      '[YouTubeAudioSource] Mencoba re-resolve URL stream untuk 416 pada videoId: $videoId...');
                  try {
                    final fresh = await onReResolveUrl!();
                    currentUri = fresh.url;
                    currentHeaders = Map<String, String>.of(fresh.headers);
                    if (fresh.totalBytes > 0 && fresh.totalBytes != currentTotalBytes) {
                      debugPrint(
                          '[YouTubeAudioSource] totalBytes diperbarui via re-resolve 416: lama=$currentTotalBytes baru=${fresh.totalBytes} (videoId: $videoId)');
                      currentTotalBytes = fresh.totalBytes;
                      if (requestedEnd == null || requestedEnd == totalBytes) {
                        effectiveEnd = fresh.totalBytes;
                      }
                    }
                    continue;
                  } catch (e) {
                    debugPrint(
                        '[YouTubeAudioSource] Gagal re-resolve URL stream untuk 416: $e');
                  }
                }
                if (currentTotalBytes <= 0) {
                  debugPrint(
                      '[YouTubeAudioSource] totalBytes <= 0 dan server membalas 416, stream berakhir normal.');
                  return;
                }
                lastChunkError = ChunkErrorInfo(
                  videoId: videoId,
                  statusCode: 416,
                  range: '$current-$to',
                  clientName: clientName,
                );
                final beyondEofErr = SeekBeyondEofException(
                  videoId: videoId,
                  range: '$current-$to',
                  statusCode: 416,
                  totalBytes: currentTotalBytes,
                  message:
                      'seek-beyond-eof: Range Not Satisfiable ($current-$to) totalBytes=$currentTotalBytes',
                );
                lastChunkException = beyondEofErr;
                throw beyondEofErr;
              }

              // Status harus 206 (Partial Content) atau 200 (OK)
              if (resp.statusCode != 206 && resp.statusCode != 200) {
                await resp.drain().catchError((_) {});
                debugPrint(
                    '[YouTubeAudioSource] Chunk $current-$to gagal (status: ${resp.statusCode}, retry: ${retryCount + 1}/3, videoId: $videoId)');

                // 1A: Self-healing untuk SEMUA chunk bila status 403, 404, atau 429 (maks 1x per byteStream)
                if ((resp.statusCode == 403 ||
                        resp.statusCode == 404 ||
                        resp.statusCode == 429) &&
                    onReResolveUrl != null &&
                    !hasReResolvedMidStream) {
                  hasReResolvedMidStream = true;
                  lastChunkError = ChunkErrorInfo(
                    videoId: videoId,
                    statusCode: resp.statusCode,
                    range: '$current-$to',
                    clientName: clientName,
                  );
                  debugPrint(
                      '[YouTubeAudioSource] Chunk $current-$to gagal status ${resp.statusCode} (videoId: $videoId). Mencoba self-healing re-resolve 1x (fallbackNonOpus: false)...');
                  try {
                    // Selalu pertahankan format/codec yang sama saat re-resolve di tengah stream
                    // agar bytes tidak berubah container (mis. WebM -> MP4) di dalam extractor aktif.
                    final fresh =
                        await onReResolveUrl!(fallbackNonOpus: false);
                    currentUri = fresh.url;
                    currentHeaders = Map<String, String>.of(fresh.headers);
                    if (fresh.totalBytes > 0 && fresh.totalBytes != currentTotalBytes) {
                      debugPrint(
                          '[YouTubeAudioSource] totalBytes diperbarui via self-healing: lama=$currentTotalBytes baru=${fresh.totalBytes} (videoId: $videoId)');
                      currentTotalBytes = fresh.totalBytes;
                      if (requestedEnd == null || requestedEnd == totalBytes) {
                        effectiveEnd = fresh.totalBytes;
                      }
                    }
                    debugPrint(
                        '[YouTubeAudioSource] Self-healing re-resolve berhasil untuk range $current-$to (status: ${resp.statusCode}, URL baru: ${fresh.url})');
                    continue; // Coba chunk yang SAMA lagi dengan URL baru
                  } catch (reErr) {
                    debugPrint(
                        '[YouTubeAudioSource] Self-healing re-resolve gagal: $reErr');
                  }
                }

                retryCount++;
                if (retryCount < 3) {
                  await Future.delayed(const Duration(milliseconds: 250));
                  continue;
                }

                lastChunkError = ChunkErrorInfo(
                  videoId: videoId,
                  statusCode: resp.statusCode,
                  range: '$current-$to',
                  clientName: clientName,
                );

                debugPrint(
                    '[YouTubeAudioSource] Stream berakhir prematur / gagal setelah 3x retry pada range $current-$to (status: ${resp.statusCode}, videoId: $videoId)');
                final chunkErr = StreamChunkException(
                  videoId: videoId,
                  range: '$current-$to',
                  statusCode: resp.statusCode,
                  message:
                      'Gagal streaming chunk setelah 3 percobaan (status: ${resp.statusCode})',
                );
                lastChunkException = chunkErr;
                throw chunkErr;
              }

              // 1C: Pada respons 206 PERTAMA tiap byteStream, parse TOTAL dari Content-Range (bytes a-b/TOTAL)
              int? contentRangeStart;
              final contentRange = resp.headers.value('content-range');
              if (contentRange != null && contentRange.startsWith('bytes ')) {
                final slashIdx = contentRange.indexOf('/');
                if (slashIdx != -1) {
                  final rangePart = contentRange.substring(6, slashIdx);
                  final totalPart = contentRange.substring(slashIdx + 1).trim();
                  final parts = rangePart.split('-');
                  if (parts.length == 2) {
                    contentRangeStart = int.tryParse(parts[0]);
                    final rangeEnd = int.tryParse(parts[1]);
                    if (rangeEnd != null) {
                      expectedBytes = rangeEnd - current + 1;
                      to = rangeEnd;
                    }
                  }
                  final serverTotal = int.tryParse(totalPart);
                  if (serverTotal != null && serverTotal > 0 && !hasCorrectedTotalBytes) {
                    hasCorrectedTotalBytes = true;
                    if (totalBytes <= 0) {
                      _probedTotalBytes ??= serverTotal;
                    }
                    if (serverTotal != currentTotalBytes) {
                      debugPrint(
                          '[YouTubeAudioSource] totalBytes dikoreksi manifest=$currentTotalBytes server=$serverTotal videoId=$videoId');
                      currentTotalBytes = serverTotal;
                      if (requestedEnd == null || requestedEnd == totalBytes) {
                        effectiveEnd = serverTotal;
                      }
                    }
                  }
                }
              }

              final timedStream = resp.timeout(chunkTimeout);

              if (resp.statusCode == 206 &&
                  expectedBytes >= 64 * 1024 &&
                  contentRangeStart == current) {
                // Streaming progresif untuk chunk besar 206 agar ExoPlayer segera menerima
                // byte pertama (~100ms, tidak terkena read timeout 8 detik saat seek/bab).
                final chunkEndTarget = to;
                await for (final data in timedStream) {
                  if (data.isEmpty) continue;
                  final remaining = chunkEndTarget - current + 1;
                  if (remaining <= 0) break;
                  final out = data.length <= remaining
                      ? data
                      : data.sublist(0, remaining);
                  yield out;
                  totalStreamedBytes += out.length;
                  current += out.length;
                  if (current > chunkEndTarget) {
                    break;
                  }
                }
                if (current <= chunkEndTarget) {
                  final missing = chunkEndTarget - current + 1;
                  debugPrint(
                      '[YouTubeAudioSource] Stream 206 terhenti lebih awal (kurang $missing bytes, range sisa: $current-$chunkEndTarget, retry: ${retryCount + 1}/3, videoId: $videoId)');
                  retryCount++;
                  if (retryCount < 3) {
                    to = chunkEndTarget;
                    expectedBytes = missing;
                    await Future.delayed(const Duration(milliseconds: 250));
                    continue;
                  }
                  lastChunkError = ChunkErrorInfo(
                    videoId: videoId,
                    statusCode: resp.statusCode,
                    range: '$current-$chunkEndTarget',
                    clientName: clientName,
                  );
                  final chunkErr = StreamChunkException(
                    videoId: videoId,
                    range: '$current-$chunkEndTarget',
                    statusCode: resp.statusCode,
                    message:
                        'Stream 206 terhenti prematur (kurang $missing bytes) setelah 3x retry',
                  );
                  lastChunkException = chunkErr;
                  throw chunkErr;
                }
                chunkSuccess = true;
              } else {
                final chunkBuffer = BytesBuilder(copy: false);

                if (resp.statusCode == 200) {
                  debugPrint(
                      '[YouTubeAudioSource] Status 200 diterima untuk range $current-$to (videoId: $videoId), memotong hanya jendela yang diminta.');
                  // Ambil hanya jendela [current, to] dari body
                  int streamPos = 0;
                  await for (final data in timedStream) {
                    final chunkStart = streamPos;
                    final chunkEnd = streamPos + data.length - 1;
                    streamPos += data.length;

                    if (chunkEnd >= current && chunkStart <= to) {
                      final sliceStart = max(0, current - chunkStart);
                      final sliceEnd = min(data.length, to - chunkStart + 1);
                      if (sliceStart < sliceEnd) {
                        chunkBuffer.add(data.sublist(sliceStart, sliceEnd));
                      }
                    }
                    if (streamPos > to) {
                      break;
                    }
                  }
                  // 1D: Tutup respons 200 agar koneksi tidak menggantung & reset client
                  try {
                    final socket = await resp.detachSocket();
                    socket.destroy();
                  } catch (_) {}
                  if (httpClient == null) {
                    try {
                      client.close(force: true);
                    } catch (_) {}
                    client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
                  }
                } else {
                  // 206 Partial Content kecil: buffer untuk menjaga integritas retry body pendek
                  await for (final chunk in timedStream) {
                    chunkBuffer.add(chunk);
                  }
                }

                // Verifikasi integritas chunk: byte yang benar-benar diterima vs expectedBytes
                if (chunkBuffer.length < expectedBytes) {
                  debugPrint(
                      '[YouTubeAudioSource] Body pendek: diterima ${chunkBuffer.length} dari $expectedBytes bytes (range: $current-$to, retry: ${retryCount + 1}/3, videoId: $videoId)');
                  retryCount++;
                  if (retryCount < 3) {
                    await Future.delayed(const Duration(milliseconds: 250));
                    continue;
                  }
                  lastChunkError = ChunkErrorInfo(
                    videoId: videoId,
                    statusCode: resp.statusCode,
                    range: '$current-$to',
                    clientName: clientName,
                  );
                  debugPrint(
                      '[YouTubeAudioSource] Stream berakhir prematur / gagal: body pendek setelah 3x retry pada range $current-$to (videoId: $videoId)');
                  final chunkErr = StreamChunkException(
                    videoId: videoId,
                    range: '$current-$to',
                    statusCode: resp.statusCode,
                    message:
                        'Body lebih pendek dari yang diminta (${chunkBuffer.length}/$expectedBytes bytes) setelah 3x retry',
                  );
                  lastChunkException = chunkErr;
                  throw chunkErr;
                }

                // Chunk sukses: emit byte ke stream dan majukan current
                final chunkLen = chunkBuffer.length;
                yield chunkBuffer.takeBytes();
                chunkSuccess = true;
                totalStreamedBytes += chunkLen;
                current = to + 1;
              }
            } catch (e) {
              if (e is StreamChunkException) rethrow;

              // Bersihkan request / response yang gagal
              try {
                req?.abort();
              } catch (_) {}
              if (resp != null) {
                try {
                  final socket = await resp.detachSocket();
                  socket.destroy();
                } catch (_) {}
              }

              // 1B: Timeout handling per chunk
              if (e is TimeoutException) {
                debugPrint(
                    '[YouTubeAudioSource] Timeout baca chunk $current-$to (tidak ada byte dalam ${chunkTimeout.inSeconds} detik, retry: ${retryCount + 1}/3, videoId: $videoId)');
                retryCount++;
                if (retryCount >= 3) {
                  lastChunkError = ChunkErrorInfo(
                    videoId: videoId,
                    statusCode: null,
                    range: '$current-$to',
                    clientName: clientName,
                  );
                  debugPrint(
                      '[YouTubeAudioSource] Stream berakhir prematur / gagal: timeout baca chunk setelah 3x retry pada range $current-$to (videoId: $videoId)');
                  final chunkErr = StreamChunkException(
                    videoId: videoId,
                    range: '$current-$to',
                    statusCode: null,
                    message:
                        'Timeout baca chunk (tidak ada byte ${chunkTimeout.inSeconds} detik)',
                  );
                  lastChunkException = chunkErr;
                  throw chunkErr;
                }
                await Future.delayed(const Duration(milliseconds: 250));
                continue;
              }

              debugPrint(
                  '[YouTubeAudioSource] Exception saat fetch chunk $current-$to: $e (retry: ${retryCount + 1}/3, videoId: $videoId)');
              retryCount++;
              if (retryCount >= 3) {
                lastChunkError = ChunkErrorInfo(
                  videoId: videoId,
                  statusCode: null,
                  range: '$current-$to',
                  clientName: clientName,
                );
                debugPrint(
                    '[YouTubeAudioSource] Stream berakhir prematur / gagal setelah 3x retry pada range $current-$to (error: $e, videoId: $videoId)');
                throw StreamChunkException(
                  videoId: videoId,
                  range: '$current-$to',
                  message: 'Exception fetch chunk: $e',
                );
              }
              await Future.delayed(const Duration(milliseconds: 250));
            }
          }

          if (!chunkSuccess) {
            break;
          }
        }

        // Stream selesai normal
        final finalTotal = effectiveEnd ?? currentTotalBytes;
        debugPrint(
            '[YouTubeAudioSource] Stream selesai normal videoId=$videoId totalBytes=$finalTotal totalStreamed=$totalStreamedBytes');
      } finally {
        if (httpClient == null) {
          client.close(force: true);
        }
      }
    }

    return StreamAudioResponse(
      rangeRequestsSupported: rangeSupported,
      sourceLength: rangeSupported ? effectiveTotalBytes : null,
      contentLength: contentLength,
      offset: rangeSupported ? startByte : null,
      contentType: contentType,
      stream: byteStream(),
    );
  }
}
