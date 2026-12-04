import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart' as ja;
import 'package:setel/core/errors.dart';
import 'package:setel/models/song.dart';
import 'package:setel/models/song_chapter.dart';
import 'package:setel/services/audio_handler.dart';
import 'package:setel/services/audio_player_service.dart';
import 'package:setel/services/youtube_audio_source.dart';
import 'package:setel/services/youtube_service.dart';

class MockAudioPlayerForSeekAndFocus implements ja.AudioPlayer {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  bool _playing = false;
  Duration _mockPosition = Duration.zero;
  Duration? _mockDuration;
  int playCallCount = 0;
  int pauseCallCount = 0;
  int stopCallCount = 0;
  int seekCallCount = 0;
  int setAudioSourceCallCount = 0;

  Duration? lastSeekPosition;
  Duration? lastSetAudioSourceInitialPosition;

  Future<void> Function(Duration position)? onSeek;
  Future<void> Function()? onPlay;
  Future<Duration?> Function(ja.AudioSource source, {bool preload, Duration? initialPosition, int? initialIndex})? onSetAudioSource;

  final _playerStateController = StreamController<ja.PlayerState>.broadcast();
  final _playbackEventController = StreamController<ja.PlaybackEvent>.broadcast();
  final _positionController = StreamController<Duration>.broadcast();
  final _durationController = StreamController<Duration?>.broadcast();
  final _processingStateController = StreamController<ja.ProcessingState>.broadcast();

  @override
  bool get playing => _playing;

  @override
  Duration get position => _mockPosition;

  @override
  Duration? get duration => _mockDuration;

  @override
  Stream<ja.PlayerState> get playerStateStream => _playerStateController.stream;

  @override
  Stream<ja.PlaybackEvent> get playbackEventStream => _playbackEventController.stream;

  @override
  Stream<Duration> get positionStream => _positionController.stream;

  @override
  Stream<Duration?> get durationStream => _durationController.stream;

  @override
  Stream<ja.ProcessingState> get processingStateStream => _processingStateController.stream;

  @override
  Duration get bufferedPosition => Duration.zero;

  @override
  ja.ProcessingState get processingState => ja.ProcessingState.ready;

  @override
  int? get currentIndex => 0;

  @override
  List<ja.IndexedAudioSource> get sequence => [];

  @override
  List<int> get shuffleIndices => [];

  @override
  Future<void> setSpeed(double speed) async {}

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> setLoopMode(ja.LoopMode loopMode) async {}

  @override
  Future<void> setShuffleModeEnabled(bool enabled) async {}

  void emitState({required bool playing, ja.ProcessingState processingState = ja.ProcessingState.ready}) {
    _playing = playing;
    _playerStateController.add(ja.PlayerState(playing, processingState));
  }

  void emitPlaybackError(Object error) {
    _playbackEventController.addError(error);
  }

  void emitProcessingState(ja.ProcessingState state) {
    _processingStateController.add(state);
    _playerStateController.add(ja.PlayerState(_playing, state));
  }

  void setMockPosition(Duration pos) {
    _mockPosition = pos;
    _positionController.add(pos);
  }

  void setMockDuration(Duration dur) {
    _mockDuration = dur;
    _durationController.add(dur);
  }

  @override
  Future<Duration?> setAudioSource(
    ja.AudioSource source, {
    bool preload = true,
    Duration? initialPosition,
    int? initialIndex,
  }) async {
    setAudioSourceCallCount++;
    lastSetAudioSourceInitialPosition = initialPosition;
    if (onSetAudioSource != null) {
      return await onSetAudioSource!(source, preload: preload, initialPosition: initialPosition, initialIndex: initialIndex);
    }
    return Duration.zero;
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    seekCallCount++;
    lastSeekPosition = position;
    if (onSeek != null && position != null) {
      await onSeek!(position);
      return;
    }
    _mockPosition = position ?? Duration.zero;
  }

  @override
  Future<void> play() async {
    playCallCount++;
    if (onPlay != null) {
      await onPlay!();
      return;
    }
    _playing = true;
    _playerStateController.add(ja.PlayerState(true, ja.ProcessingState.ready));
  }

  @override
  Future<void> pause() async {
    pauseCallCount++;
    _playing = false;
    _playerStateController.add(ja.PlayerState(false, ja.ProcessingState.ready));
  }

  @override
  Future<void> dispose() async {
    await _playerStateController.close();
    await _playbackEventController.close();
  }

  @override
  Future<void> stop() async {
    stopCallCount++;
    _playing = false;
    _playerStateController.add(ja.PlayerState(false, ja.ProcessingState.idle));
  }
}

class FakeConfigurableYouTubeService implements YouTubeService {
  int resolveStreamUrlCallCount = 0;
  int resolveNonOpusStreamCallCount = 0;

  bool isOpusStream = false;
  Future<AudioStreamResult> Function(String videoId, {int clientStartIndex})? onResolveStreamUrl;
  Future<AudioStreamResult> Function(String videoId, {int clientStartIndex})? onResolveNonOpusStream;
  Future<List<SongChapter>> Function(String videoId)? onGetChapters;

  @override
  Future<AudioStreamResult> resolveStreamUrl(String videoId, {int clientStartIndex = 0}) async {
    resolveStreamUrlCallCount++;
    if (onResolveStreamUrl != null) {
      return await onResolveStreamUrl!(videoId, clientStartIndex: clientStartIndex);
    }
    return AudioStreamResult(
      url: Uri.parse('https://example.com/audio.m4a'),
      headers: {},
      totalBytes: 1048576,
      contentType: isOpusStream ? 'audio/webm' : 'audio/mp4',
      codec: isOpusStream ? 'opus' : 'mp4a',
    );
  }

  @override
  Future<AudioStreamResult> resolveNonOpusStream(String videoId, {int clientStartIndex = 0}) async {
    resolveNonOpusStreamCallCount++;
    if (onResolveNonOpusStream != null) {
      return await onResolveNonOpusStream!(videoId, clientStartIndex: clientStartIndex);
    }
    return AudioStreamResult(
      url: Uri.parse('https://example.com/audio_aac.m4a'),
      headers: {},
      totalBytes: 1048576,
      contentType: 'audio/mp4',
      codec: 'mp4a',
    );
  }

  @override
  Future<List<Song>> search(String query, {int limit = 25}) async => [];
  @override
  Future<List<String>> getSuggestions(String query) async => [];
  @override
  Future<List<SongChapter>> getChapters(String videoId) async =>
      onGetChapters != null ? await onGetChapters!(videoId) : [];
  @override
  Future<List<Song>> getRelatedSongs(String videoId, {int limit = 20}) async => [];
  @override
  Future<Song> fetchMetadata(String videoId) async => const Song(
        videoId: 'v1',
        title: 'Title',
        artist: 'Artist',
        durationMs: 180000,
        thumbnailUrl: '',
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('v1.3.15 Seek & Focus Recovery Tests', () {
    late MockAudioPlayerForSeekAndFocus mockPlayer;
    late SetelAudioHandler handler;
    late FakeConfigurableYouTubeService youTubeService;
    late StreamController<AudioInterruptionEvent> interruptionController;
    late AudioPlayerServiceImpl playerService;

    const testSong = Song(
      videoId: 'test_song_v15',
      title: 'Test Song v1.3.15',
      artist: 'Artist',
      durationMs: 100000, // 100 seconds
      thumbnailUrl: '',
    );

    setUp(() {
      mockPlayer = MockAudioPlayerForSeekAndFocus();
      mockPlayer.setMockDuration(const Duration(seconds: 100));
      handler = SetelAudioHandler();
      youTubeService = FakeConfigurableYouTubeService();
      interruptionController = StreamController<AudioInterruptionEvent>.broadcast();

      playerService = AudioPlayerServiceImpl(
        player: mockPlayer,
        audioHandler: handler,
        youTubeService: youTubeService,
        testInterruptionStream: interruptionController.stream,
      );
    });

    tearDown(() {
      playerService.dispose();
      interruptionController.close();
      YouTubeAudioSource.resetLastChunkError();
    });

    // 1A: Seek gagal dengan stream Opus -> recovery mencoba non-Opus (verifikasi resolveNonOpusStream dipanggil)
    test('1A: Seek gagal pada stream Opus mencoba fallback resolveNonOpusStream', () async {
      youTubeService.isOpusStream = true;
      await playerService.playSong(testSong);
      mockPlayer.emitState(playing: true);
      mockPlayer.setMockPosition(const Duration(seconds: 10));

      // Simulasi seek gagal pada player
      mockPlayer.onSeek = (pos) async {
        throw PlatformException(code: '0', message: 'Source error during seek');
      };

      // Mock setAudioSource pada recovery attempt 1 (resolveStreamUrl) gagal
      int setSourceCount = 0;
      mockPlayer.onSetAudioSource = (source, {preload = true, initialPosition, initialIndex}) async {
        setSourceCount++;
        if (setSourceCount == 1) {
          // Attempt 1 gagal
          throw PlatformException(code: '0', message: 'Opus source failed');
        }
        // Attempt 2 (non-Opus) sukses
        return Duration.zero;
      };

      await playerService.seek(const Duration(seconds: 50));

      // Verifikasi bahwa resolveNonOpusStream dipanggil untuk fallback
      expect(youTubeService.resolveNonOpusStreamCallCount, 1);
      expect(playerService.playbackError, isNull);
    });

    // 1A: Seek gagal pada stream non-Opus -> retry URL segar (resolveStreamUrl), bukan non-Opus
    test('1A: Seek gagal pada stream non-Opus mencoba retry resolveStreamUrl segar', () async {
      youTubeService.isOpusStream = false;
      await playerService.playSong(testSong);
      mockPlayer.emitState(playing: true);

      mockPlayer.onSeek = (pos) async {
        throw PlatformException(code: '0', message: 'Source error');
      };

      int setSourceCount = 0;
      mockPlayer.onSetAudioSource = (source, {preload = true, initialPosition, initialIndex}) async {
        setSourceCount++;
        if (setSourceCount == 1) {
          throw PlatformException(code: '0', message: 'Stream failed');
        }
        return Duration.zero;
      };

      await playerService.seek(const Duration(seconds: 50));

      // Verifikasi resolveNonOpusStream TIDAK dipanggil, melainkan resolveStreamUrl
      expect(youTubeService.resolveNonOpusStreamCallCount, 0);
      expect(youTubeService.resolveStreamUrlCallCount, greaterThanOrEqualTo(2));
      expect(playerService.playbackError, isNull);
    });

    // 1B: seek-beyond-eof -> posisi di-clamp ke durasi - 2 detik dan seek ulang SEKALI
    test('1B: seek-beyond-eof clamp ke duration - 2s dan coba seek ulang sekali', () async {
      await playerService.playSong(testSong);
      mockPlayer.emitState(playing: true);
      mockPlayer.setMockDuration(const Duration(seconds: 100));

      int seekAttempts = 0;
      mockPlayer.onSeek = (pos) async {
        seekAttempts++;
        if (seekAttempts == 1) {
          // Attempt pertama melempar SeekBeyondEofException
          throw SeekBeyondEofException(
            videoId: testSong.videoId,
            range: '1000-2000',
            statusCode: 416,
            totalBytes: 1500,
            message: 'seek-beyond-eof: Range Not Satisfiable',
          );
        }
        // Attempt kedua (clamped ke 98s) berhasil
        mockPlayer.setMockPosition(pos);
      };

      // Minta seek ke 105 detik (> durasi - 2s)
      await playerService.seek(const Duration(seconds: 105));

      // Verifikasi seek dipanggil 2x: pertama 105s, kedua di-clamp ke 98s (100 - 2)
      expect(seekAttempts, 2);
      expect(mockPlayer.lastSeekPosition, const Duration(seconds: 98));
      expect(playerService.playbackError, isNull);
    });

    // 1B: seek di 2 detik terakhir -> tidak ada error, diperlakukan sebagai akhir lagu
    test('1B: seek di 2 detik terakhir lagu diperlakukan sebagai akhir lagu tanpa error', () async {
      await playerService.playSong(testSong);
      mockPlayer.emitState(playing: true);
      mockPlayer.setMockDuration(const Duration(seconds: 100));

      mockPlayer.onSeek = (pos) async {
        throw SeekBeyondEofException(
          videoId: testSong.videoId,
          range: '1000-2000',
          statusCode: 416,
          totalBytes: 1500,
          message: 'seek-beyond-eof: Range Not Satisfiable',
        );
      };

      // Seek langsung ke posisi 99s (dalam 2 detik terakhir dari 100s)
      await playerService.seek(const Duration(seconds: 99));

      // Tidak ada error yang ditampilkan ke user
      expect(playerService.playbackError, isNull);
      // Pemutaran dihentikan / selesai (ProcessingState idle/completed)
      expect(mockPlayer.playing, isFalse);
    });

    // 1C: Race recovery - simulasikan kegagalan seek yang JUGA memicu _handlePlaybackError bersamaan
    test('1C: Race recovery guard mencegah setAudioSource bersamaan dan mencatat RECOVERY-SKIP', () async {
      await playerService.playSong(testSong);
      mockPlayer.emitState(playing: true);

      // Siapkan onSetAudioSource dengan jeda agar guard aktif selama proses berjalan
      final setAudioSourceCompleter = Completer<void>();
      int setSourceCount = 0;

      mockPlayer.onSetAudioSource = (source, {preload = true, initialPosition, initialIndex}) async {
        setSourceCount++;
        await setAudioSourceCompleter.future;
        return Duration.zero;
      };

      mockPlayer.onSeek = (pos) async {
        throw PlatformException(code: '0', message: 'Seek failed');
      };

      // Jalankan seek (yang akan memicu recovery seek)
      final seekFuture = playerService.seek(const Duration(seconds: 30));
      await pumpEventQueue();

      // Secara bersamaan, playbackEventStream memicu _handlePlaybackError
      mockPlayer.emitPlaybackError(PlatformException(code: '0', message: 'Stream error'));
      await pumpEventQueue();

      // Lepaskan delay setAudioSource
      setAudioSourceCompleter.complete();
      await seekFuture;

      // setAudioSource hanya dipanggil untuk recovery pertama yang memegang guard
      expect(setSourceCount, 1);
    });

    // 1E: (a) event begin tiba SAAT player sudah ter-pause oleh ExoPlayer (playing == false) -> end tetap resume
    test('1E (a): focus begin tiba saat player sudah ter-pause tetap menyimpan flag dan end me-resume', () async {
      await playerService.playSong(testSong);
      mockPlayer.emitState(playing: true);
      mockPlayer.setMockPosition(const Duration(seconds: 40));

      // ExoPlayer mem-pause LEBIH DULU
      mockPlayer.emitState(playing: false);

      // Event begin tiba sesudah playing == false
      interruptionController.add(
        AudioInterruptionEvent(true, AudioInterruptionType.pause),
      );
      await pumpEventQueue();

      final playCallsBefore = mockPlayer.playCallCount;

      // Event end tiba -> tetap auto-resume
      interruptionController.add(
        AudioInterruptionEvent(false, AudioInterruptionType.pause),
      );
      await pumpEventQueue();

      expect(mockPlayer.playCallCount, greaterThan(playCallsBefore));
    });

    // 1E: (b) user pause manual lalu interupsi begin/end -> TIDAK ada auto-resume
    test('1E (b): user pause manual lalu interupsi begin/end TIDAK auto-resume', () async {
      await playerService.playSong(testSong);
      mockPlayer.emitState(playing: true);

      // User mem-pause secara manual lewat togglePlayPause
      await playerService.togglePlayPause();
      expect(mockPlayer.playing, isFalse);

      final playCallsBefore = mockPlayer.playCallCount;

      // Interupsi begin tiba
      interruptionController.add(
        AudioInterruptionEvent(true, AudioInterruptionType.pause),
      );
      await pumpEventQueue();

      // Interupsi end tiba
      interruptionController.add(
        AudioInterruptionEvent(false, AudioInterruptionType.pause),
      );
      await pumpEventQueue();

      // Tidak boleh ada pemanggilan play()
      expect(mockPlayer.playCallCount, playCallsBefore);
    });

    // 1E: (c) end dengan play() yang throw -> recovery penuh berjalan (resolveStreamUrl + setAudioSource)
    test('1E (c): focus end dengan play() throw memicu recovery penuh auto-resume', () async {
      await playerService.playSong(testSong);
      mockPlayer.emitState(playing: true);
      mockPlayer.setMockPosition(const Duration(seconds: 25));

      interruptionController.add(
        AudioInterruptionEvent(true, AudioInterruptionType.pause),
      );
      await pumpEventQueue();

      // Simulasikan play() throw saat resume
      bool playThrew = false;
      mockPlayer.onPlay = () async {
        if (!playThrew) {
          playThrew = true;
          throw PlatformException(code: '0', message: 'Player in invalid state');
        }
        mockPlayer.emitState(playing: true);
      };

      final setAudioSourceBefore = mockPlayer.setAudioSourceCallCount;

      // Event end tiba -> play() throw -> recovery penuh berjalan
      interruptionController.add(
        AudioInterruptionEvent(false, AudioInterruptionType.pause),
      );
      await Future.delayed(const Duration(milliseconds: 400));
      await pumpEventQueue();

      // setAudioSource dipanggil dalam recovery penuh
      expect(mockPlayer.setAudioSourceCallCount, greaterThan(setAudioSourceBefore));
    });

    // 1E: (d) recovery penuh gagal -> _playbackError terisi pesan manusiawi + tombol play manual tetap bisa dipanggil
    test('1E (d): focus recovery gagal mengisi _playbackError pesan manusiawi dan play manual tetap berfungsi', () async {
      await playerService.playSong(testSong);
      mockPlayer.emitState(playing: true);
      mockPlayer.setMockPosition(const Duration(seconds: 25));

      interruptionController.add(
        AudioInterruptionEvent(true, AudioInterruptionType.pause),
      );
      await pumpEventQueue();

      // play() throw
      mockPlayer.onPlay = () async {
        throw PlatformException(code: '0', message: 'Player state error');
      };

      // Recovery setAudioSource juga gagal
      mockPlayer.onSetAudioSource = (source, {preload = true, initialPosition, initialIndex}) async {
        throw PlatformException(code: '0', message: 'Recovery setAudioSource failed');
      };

      // Event end tiba
      interruptionController.add(
        AudioInterruptionEvent(false, AudioInterruptionType.pause),
      );
      await Future.delayed(const Duration(milliseconds: 400));
      await pumpEventQueue();

      // _playbackError terisi pesan manusiawi
      expect(playerService.playbackError, contains('Pemutaran terhenti oleh notifikasi lain'));

      // Verifikasi user masih bisa menekan tombol play manual (tidak disabled/terblokir)
      mockPlayer.onPlay = null; // Normal kembali
      mockPlayer.onSetAudioSource = null;
      await playerService.togglePlayPause();
      expect(playerService.playbackError, isNull);
    });
  });

  group('v1.3.17 Seek Deadlock, Chapter & Play Recovery Tests', () {
    late MockAudioPlayerForSeekAndFocus mockPlayer;
    late SetelAudioHandler handler;
    late FakeConfigurableYouTubeService youTubeService;
    late StreamController<AudioInterruptionEvent> interruptionController;
    late AudioPlayerServiceImpl playerService;

    const compilationSong = Song(
      videoId: 'comp_60m',
      title: 'Kompilasi 60 Menit',
      artist: 'Channel',
      durationMs: 3600000,
      thumbnailUrl: '',
    );

    setUp(() {
      mockPlayer = MockAudioPlayerForSeekAndFocus();
      mockPlayer.setMockDuration(const Duration(minutes: 60));
      handler = SetelAudioHandler();
      youTubeService = FakeConfigurableYouTubeService();
      interruptionController = StreamController<AudioInterruptionEvent>.broadcast();

      playerService = AudioPlayerServiceImpl(
        player: mockPlayer,
        audioHandler: handler,
        youTubeService: youTubeService,
        testInterruptionStream: interruptionController.stream,
        seekTimeout: const Duration(milliseconds: 120),
      );
    });

    tearDown(() {
      playerService.dispose();
      interruptionController.close();
      YouTubeAudioSource.resetLastChunkError();
    });

    test('seek hang + idle state langsung memicu seek recovery tanpa menggantung', () async {
      await playerService.playSong(compilationSong);
      mockPlayer.emitState(playing: true);

      mockPlayer.onSeek = (_) => Completer<void>().future;

      final seekFuture = playerService.seek(const Duration(seconds: 50));
      await pumpEventQueue();

      // Simulasikan ExoPlayer masuk idle diam-diam tanpa menyelesaikan seekResult
      mockPlayer.emitState(playing: false, processingState: ja.ProcessingState.idle);

      await seekFuture;
      expect(mockPlayer.setAudioSourceCallCount, 2);
      expect(mockPlayer.lastSetAudioSourceInitialPosition, const Duration(seconds: 50));
      expect(mockPlayer.playing, isTrue);
      expect(playerService.playbackError, isNull);
    });

    test('seek hang melampaui timeout otomatis memicu seek recovery', () async {
      await playerService.playSong(compilationSong);
      mockPlayer.emitState(playing: true);

      mockPlayer.onSeek = (_) => Completer<void>().future;

      await playerService.seek(const Duration(seconds: 60));
      expect(mockPlayer.setAudioSourceCallCount, 2);
      expect(mockPlayer.lastSetAudioSourceInitialPosition, const Duration(seconds: 60));
      expect(mockPlayer.playing, isTrue);
      expect(playerService.playbackError, isNull);
    });

    test('chapter next/previous melompat tepat 1 bab per klik dan otomatis play bila sempat jeda', () async {
      youTubeService.onGetChapters = (_) async => const [
        SongChapter(title: 'Bab 1', positionMs: 0),
        SongChapter(title: 'Bab 2', positionMs: 300000),
        SongChapter(title: 'Bab 3', positionMs: 600000),
        SongChapter(title: 'Bab 4', positionMs: 900000),
      ];

      PlayerState? latestState;
      final sub = playerService.playerState.listen((s) => latestState = s);
      addTearDown(sub.cancel);

      await playerService.playSong(compilationSong);
      await pumpEventQueue();
      expect(latestState?.chapters.length, 4);
      expect(latestState?.chapterIndex, 0);

      // Pause lalu tekan next chapter -> harus lompat ke Bab 2 (index 1) dan mulai memutar
      mockPlayer.emitState(playing: false);
      await playerService.next();
      await pumpEventQueue();
      expect(mockPlayer.lastSeekPosition, const Duration(milliseconds: 300000));
      expect(latestState?.chapterIndex, 1);
      expect(mockPlayer.playing, isTrue);

      await playerService.next();
      await pumpEventQueue();
      expect(mockPlayer.lastSeekPosition, const Duration(milliseconds: 600000));
      expect(latestState?.chapterIndex, 2);

      await playerService.previous();
      await pumpEventQueue();
      expect(mockPlayer.lastSeekPosition, const Duration(milliseconds: 300000));
      expect(latestState?.chapterIndex, 1);
    });

    test('recoveryAttempts ter-reset sesudah recovery sehat sehingga error kedua tetap pulih', () async {
      await playerService.playSong(compilationSong);
      mockPlayer.emitState(playing: true);

      mockPlayer.setMockPosition(const Duration(seconds: 20));
      mockPlayer.emitPlaybackError(PlatformException(code: '0', message: 'Chunk error 1'));
      await pumpEventQueue();
      expect(mockPlayer.setAudioSourceCallCount, 2);
      expect(mockPlayer.playing, isTrue);

      mockPlayer.setMockPosition(const Duration(seconds: 45));
      mockPlayer.emitPlaybackError(PlatformException(code: '0', message: 'Chunk error 2'));
      await pumpEventQueue();
      expect(mockPlayer.setAudioSourceCallCount, 3);
      expect(mockPlayer.lastSetAudioSourceInitialPosition, const Duration(seconds: 45));
      expect(mockPlayer.playing, isTrue);
      expect(playerService.playbackError, isNull);
    });

    test('togglePlayPause memulihkan dari idle ke posisi terakhir & memutar ulang dari completed', () async {
      // Bagian A: idle setelah error + position reset ke 0 -> pulih ke 42s
      await playerService.playSong(compilationSong);
      mockPlayer.emitState(playing: true);
      mockPlayer.setMockPosition(const Duration(seconds: 42));
      await pumpEventQueue();

      mockPlayer.onSetAudioSource = (_, {preload = true, initialPosition, initialIndex}) async {
        throw PlatformException(code: '0', message: 'Network drop');
      };
      mockPlayer.emitPlaybackError(PlatformException(code: '0', message: 'Source error'));
      await pumpEventQueue();

      expect(mockPlayer.stopCallCount, greaterThanOrEqualTo(1));
      mockPlayer.setMockPosition(Duration.zero);
      expect(playerService.playbackError, isNotNull);

      mockPlayer.onSetAudioSource = null;
      await playerService.togglePlayPause();
      expect(mockPlayer.lastSetAudioSourceInitialPosition, const Duration(seconds: 42));
      expect(mockPlayer.playing, isTrue);
      expect(playerService.playbackError, isNull);

      // Bagian B: state completed -> togglePlayPause seek ke awal dan memutar
      mockPlayer.setMockPosition(const Duration(minutes: 59, seconds: 58));
      mockPlayer.emitProcessingState(ja.ProcessingState.completed);
      await pumpEventQueue();

      await playerService.togglePlayPause();
      expect(mockPlayer.lastSeekPosition, Duration.zero);
      expect(mockPlayer.playing, isTrue);
    });

    test('kompilasi 60m terputus pada 55m (sisa 5m < 10%) tetap memicu recovery', () async {
      await playerService.playSong(compilationSong);
      mockPlayer.emitState(playing: true);
      mockPlayer.setMockDuration(const Duration(minutes: 60));
      mockPlayer.setMockPosition(const Duration(minutes: 55));

      mockPlayer.emitProcessingState(ja.ProcessingState.completed);
      await pumpEventQueue();

      expect(mockPlayer.setAudioSourceCallCount, 2);
      expect(mockPlayer.lastSetAudioSourceInitialPosition, const Duration(minutes: 55));
      expect(mockPlayer.playing, isTrue);
    });

    test('ProcessingState.completed saat seek tengah lagu memicu seek recovery & tidak lompat ke lagu lain', () async {
      const nextTrack = Song(
        videoId: 'next_track_q',
        title: 'Lagu Berikutnya',
        artist: 'Artist 2',
        durationMs: 200000,
        thumbnailUrl: '',
      );
      PlayerState? latestState;
      final sub = playerService.playerState.listen((s) => latestState = s);
      addTearDown(sub.cancel);

      await playerService.playQueue([compilationSong, nextTrack]);
      mockPlayer.emitState(playing: true);
      mockPlayer.setMockDuration(const Duration(minutes: 60));

      mockPlayer.onSeek = (pos) {
        // Simulasikan ExoPlayer masuk STATE_ENDED prematur tepat setelah seek ke 30m
        mockPlayer.setMockPosition(const Duration(minutes: 60));
        mockPlayer.emitProcessingState(ja.ProcessingState.completed);
        return Completer<void>().future;
      };

      await playerService.seek(const Duration(minutes: 30));
      await pumpEventQueue();

      expect(latestState?.currentSong?.videoId, compilationSong.videoId);
      expect(mockPlayer.setAudioSourceCallCount, 2);
      expect(mockPlayer.lastSetAudioSourceInitialPosition, const Duration(minutes: 30));
      expect(mockPlayer.playing, isTrue);
      expect(playerService.playbackError, isNull);
    });

    test('error playbackEvent saat seek aktif ditangani 1x oleh seek tanpa _handlePlaybackError auto-skip queue', () async {
      const nextTrack = Song(
        videoId: 'next_track_2',
        title: 'Lagu Berikutnya 2',
        artist: 'Artist 2',
        durationMs: 200000,
        thumbnailUrl: '',
      );
      PlayerState? latestState;
      final sub = playerService.playerState.listen((s) => latestState = s);
      addTearDown(sub.cancel);

      await playerService.playQueue([compilationSong, nextTrack]);
      mockPlayer.emitState(playing: true);

      mockPlayer.onSeek = (pos) {
        // Simulasikan native error pada stream bersamaan dengan seek hang
        mockPlayer.emitPlaybackError(PlatformException(code: '0', message: 'Source error 403'));
        return Completer<void>().future;
      };

      await playerService.seek(const Duration(minutes: 20));
      await pumpEventQueue();

      // Tetap di compilationSong dan recovery dijalankan tepat 1x oleh seek()
      expect(latestState?.currentSong?.videoId, compilationSong.videoId);
      expect(mockPlayer.setAudioSourceCallCount, 2);
      expect(mockPlayer.lastSetAudioSourceInitialPosition, const Duration(minutes: 20));
      expect(mockPlayer.playing, isTrue);
    });

    test('double tap next() cepat pada kompilasi berpindah Bab 0 -> 1 -> 2 secara berurutan', () async {
      youTubeService.onGetChapters = (_) async => const [
        SongChapter(title: 'Bab 1', positionMs: 0),
        SongChapter(title: 'Bab 2', positionMs: 300000),
        SongChapter(title: 'Bab 3', positionMs: 600000),
      ];
      PlayerState? latestState;
      final sub = playerService.playerState.listen((s) => latestState = s);
      addTearDown(sub.cancel);

      await playerService.playSong(compilationSong);
      await pumpEventQueue();

      final seek1Gate = Completer<void>();
      mockPlayer.onSeek = (pos) async {
        if (pos == const Duration(milliseconds: 300000) && !seek1Gate.isCompleted) {
          await seek1Gate.future;
        }
        mockPlayer.setMockPosition(pos);
      };

      final next1Future = playerService.next();
      await pumpEventQueue();
      final next2Future = playerService.next();
      seek1Gate.complete();

      await Future.wait([next1Future, next2Future]);
      await pumpEventQueue();

      expect(mockPlayer.lastSeekPosition, const Duration(milliseconds: 600000));
      expect(latestState?.chapterIndex, 2);
    });

    test('kompilasi dengan durationMs awal 0 otomatis memuat chapters saat durationStream tiba > 10m', () async {
      const unknownDurComp = Song(
        videoId: 'comp_unknown_dur',
        title: 'Kompilasi Tanpa Durasi Awal',
        artist: 'Channel',
        durationMs: 0,
        thumbnailUrl: '',
      );
      youTubeService.onGetChapters = (_) async => const [
        SongChapter(title: 'Bab A', positionMs: 0),
        SongChapter(title: 'Bab B', positionMs: 300000),
      ];
      PlayerState? latestState;
      final sub = playerService.playerState.listen((s) => latestState = s);
      addTearDown(sub.cancel);

      await playerService.playSong(unknownDurComp);
      await pumpEventQueue();
      expect(latestState?.chapters, isEmpty);

      mockPlayer.setMockDuration(const Duration(minutes: 45));
      await pumpEventQueue();

      expect(latestState?.chapters.length, 2);
      expect(latestState?.chapterIndex, 0);
    });

    test('seek recovery merotasi clientStartIndex saat stream awal ditolak 403', () async {
      final requestedIndices = <int>[];
      youTubeService.onResolveStreamUrl = (videoId, {int clientStartIndex = 0}) async {
        requestedIndices.add(clientStartIndex);
        return AudioStreamResult(
          url: Uri.parse('https://example.com/audio_$clientStartIndex.m4a'),
          headers: {},
          totalBytes: 2000000,
          contentType: 'audio/mp4',
          codec: 'mp4a.40.2',
          clientName: 'androidSdkless',
        );
      };

      await playerService.playSong(compilationSong);
      mockPlayer.emitState(playing: true);

      YouTubeAudioSource.lastChunkError = ChunkErrorInfo(
        videoId: compilationSong.videoId,
        statusCode: 403,
        range: '1500000-2024287',
        clientName: 'androidSdkless',
      );
      mockPlayer.onSeek = (_) async {
        throw PlatformException(code: '0', message: 'Source error 403');
      };

      await playerService.seek(const Duration(minutes: 15));

      final androidSdklessIdx = YouTubeServiceImpl.findClientIndex('androidSdkless');
      final expectedRotated = (androidSdklessIdx + 1) % YouTubeServiceImpl.streamClients.length;
      expect(requestedIndices, [0, expectedRotated]);
      expect(playerService.playbackError, isNull);
    });
  });

  group('v1.3.19 Load Rotation, Diagnostic Logging & Pending Seek Timeout', () {
    late MockAudioPlayerForSeekAndFocus mockPlayer;
    late SetelAudioHandler handler;
    late FakeConfigurableYouTubeService youTubeService;
    late StreamController<AudioInterruptionEvent> interruptionController;
    late AudioPlayerServiceImpl playerService;
    late DateTime fakeNow;

    const shortSong = Song(
      videoId: 'v19_short',
      title: 'Test Short v1.3.19',
      artist: 'Artist',
      durationMs: 180000,
      thumbnailUrl: '',
    );

    setUp(() {
      fakeNow = DateTime(2026, 12, 4, 12, 0, 0);
      mockPlayer = MockAudioPlayerForSeekAndFocus();
      mockPlayer.setMockDuration(const Duration(seconds: 180));
      handler = SetelAudioHandler();
      youTubeService = FakeConfigurableYouTubeService();
      interruptionController = StreamController<AudioInterruptionEvent>.broadcast();

      playerService = AudioPlayerServiceImpl(
        player: mockPlayer,
        audioHandler: handler,
        youTubeService: youTubeService,
        testInterruptionStream: interruptionController.stream,
        clock: () => fakeNow,
      );
    });

    tearDown(() {
      playerService.dispose();
      interruptionController.close();
      YouTubeAudioSource.resetLastChunkError();
    });

    test('load gagal pada klien X merotasi retry ke clientStartIndex = X+1 (non-Opus dan Opus)', () async {
      final nonOpusStartIndices = <int>[];
      final iosIdx = YouTubeServiceImpl.findClientIndex('ios');
      final expectedNext =
          (iosIdx + 1) % YouTubeServiceImpl.streamClients.length;

      youTubeService.onResolveStreamUrl = (videoId, {int clientStartIndex = 0}) async {
        nonOpusStartIndices.add(clientStartIndex);
        return AudioStreamResult(
          url: Uri.parse('https://example.com/non_opus_$clientStartIndex.m4a'),
          headers: {},
          totalBytes: 1500000,
          contentType: 'audio/mp4',
          codec: 'mp4a.40.2',
          clientName: 'ios',
          tag: 140,
          seekSupported: true,
        );
      };

      int calls = 0;
      mockPlayer.onSetAudioSource = (source, {preload = true, initialPosition, initialIndex}) async {
        calls++;
        if (calls == 1) {
          throw PlatformException(code: '0', message: 'Source error');
        }
        return const Duration(seconds: 180);
      };

      await playerService.playSong(shortSong);
      expect(nonOpusStartIndices, [0, expectedNext]);

      // Juga verifikasi fallback Opus -> Non-Opus memakai X+1 (bukan 0)
      final opusFallbackStartIndices = <int>[];
      final androidIdx = YouTubeServiceImpl.findClientIndex('android');
      final expectedAfterAndroid =
          (androidIdx + 1) % YouTubeServiceImpl.streamClients.length;

      youTubeService.onResolveStreamUrl = (videoId, {int clientStartIndex = 0}) async {
        return AudioStreamResult(
          url: Uri.parse('https://example.com/opus_$clientStartIndex.webm'),
          headers: {},
          totalBytes: 1500000,
          contentType: 'audio/webm',
          codec: 'opus',
          clientName: 'android',
          tag: 249,
          seekSupported: false,
        );
      };
      youTubeService.onResolveNonOpusStream = (videoId, {int clientStartIndex = 0}) async {
        opusFallbackStartIndices.add(clientStartIndex);
        return AudioStreamResult(
          url: Uri.parse('https://example.com/aac_$clientStartIndex.m4a'),
          headers: {},
          totalBytes: 1500000,
          contentType: 'audio/mp4',
          codec: 'mp4a.40.2',
          clientName: 'ios',
          tag: 140,
          seekSupported: true,
        );
      };

      calls = 0;
      await playerService.playSong(shortSong);
      expect(opusFallbackStartIndices, [expectedAfterAndroid]);
    });

    test('log RESOLVE-OK dan DIAGNOSIS mencetak klien + itag aktual (bukan hardcode androidSdkless)', () async {
      final logs = <String>[];
      final originalDebugPrint = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) {
        if (message != null) logs.add(message);
      };
      addTearDown(() {
        debugPrint = originalDebugPrint;
      });

      youTubeService.onResolveStreamUrl = (videoId, {int clientStartIndex = 0}) async {
        return AudioStreamResult(
          url: Uri.parse('https://example.com/ios_140.m4a'),
          headers: {},
          totalBytes: 2500000,
          contentType: 'audio/mp4',
          codec: 'mp4a.40.2',
          clientName: 'ios',
          tag: 140,
          seekSupported: true,
        );
      };

      mockPlayer.onSetAudioSource = (source, {preload = true, initialPosition, initialIndex}) async {
        throw PlatformException(code: '0', message: 'Source error 403');
      };

      try {
        await playerService.playSong(shortSong);
      } catch (_) {}

      final resolveLogs =
          logs.where((l) => l.contains('[AudioPlayerService] RESOLVE-OK')).toList();
      expect(resolveLogs, isNotEmpty);
      expect(resolveLogs.first, contains('client=ios'));
      expect(resolveLogs.first, contains('itag=140'));
      expect(resolveLogs.first, contains('seekSupported=true'));

      final diagLogs =
          logs.where((l) => l.contains('[AudioPlayerService] DIAGNOSIS')).toList();
      expect(diagLogs, isNotEmpty);
      expect(diagLogs.first, contains('client=ios'));
      expect(diagLogs.first, contains('itag=140'));
      expect(diagLogs.first, isNot(contains('client=androidSdkless')));
    });

    test('seek pending > 45 detik membersihkan _pendingSeekTarget sehingga _handlePlaybackError dan track-end tidak di-skip', () async {
      final logs = <String>[];
      final originalDebugPrint = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) {
        if (message != null) logs.add(message);
      };
      addTearDown(() {
        debugPrint = originalDebugPrint;
      });

      youTubeService.onResolveStreamUrl = (videoId, {int clientStartIndex = 0}) async {
        return AudioStreamResult(
          url: Uri.parse('https://example.com/ok_$clientStartIndex.m4a'),
          headers: {},
          totalBytes: 2000000,
          contentType: 'audio/mp4',
          codec: 'mp4a.40.2',
          clientName: 'androidSdkless',
          tag: 140,
          seekSupported: true,
        );
      };

      // Kasus 1: Pending seek masih < 45 detik -> _handlePlaybackError WAJIB di-skip
      final localPlayer = MockAudioPlayerForSeekAndFocus();
      localPlayer.setMockDuration(const Duration(seconds: 180));
      final localHandler = SetelAudioHandler();
      final freshService = AudioPlayerServiceImpl(
        player: localPlayer,
        audioHandler: localHandler,
        youTubeService: youTubeService,
        testInterruptionStream: interruptionController.stream,
        seekTimeout: const Duration(seconds: 120),
        clock: () => fakeNow,
      );
      addTearDown(freshService.dispose);

      await freshService.playSong(shortSong);
      localPlayer.emitState(playing: true);

      final seek1Completer = Completer<void>();
      localPlayer.onSeek = (_) => seek1Completer.future;
      addTearDown(() {
        if (!seek1Completer.isCompleted) seek1Completer.complete();
      });

      final seek1Future = freshService.seek(const Duration(seconds: 60));
      await pumpEventQueue();

      fakeNow = fakeNow.add(const Duration(seconds: 10));
      localPlayer.emitPlaybackError(
          PlatformException(code: '0', message: 'Mid-seek transient error'));
      await pumpEventQueue();
      expect(
        logs.any((l) => l.contains('RECOVERY-SKIP: _handlePlaybackError dilewati')),
        isTrue,
      );
      if (!seek1Completer.isCompleted) seek1Completer.complete();
      await seek1Future;

      // Kasus 2: Pending seek > 45 detik -> guard dibersihkan dan _handlePlaybackError BERJALAN
      logs.clear();
      final beforeStaleCount = youTubeService.resolveStreamUrlCallCount;
      final seek2Completer = Completer<void>();
      localPlayer.onSeek = (_) => seek2Completer.future;
      addTearDown(() {
        if (!seek2Completer.isCompleted) seek2Completer.complete();
      });

      final seek2Future = freshService.seek(const Duration(seconds: 60));
      await pumpEventQueue();

      fakeNow = fakeNow.add(const Duration(seconds: 50));
      localPlayer.emitPlaybackError(
          PlatformException(code: '0', message: 'Stalled stream error'));
      await pumpEventQueue();

      expect(logs.any((l) => l.contains('SEEK-TIMEOUT')), isTrue);
      expect(
        logs.any((l) => l.contains('RECOVERY-SKIP: _handlePlaybackError dilewati')),
        isFalse,
      );
      expect(youTubeService.resolveStreamUrlCallCount, greaterThan(beforeStaleCount));
      if (!seek2Completer.isCompleted) seek2Completer.complete();
      await seek2Future;

      // Kasus 3: _handleTrackEnded pada pending seek > 45 detik TIDAK diabaikan
      logs.clear();
      final seek3Completer = Completer<void>();
      localPlayer.onSeek = (_) => seek3Completer.future;
      addTearDown(() {
        if (!seek3Completer.isCompleted) seek3Completer.complete();
      });

      final seek3Future = freshService.seek(const Duration(seconds: 60));
      await pumpEventQueue();
      fakeNow = fakeNow.add(const Duration(seconds: 50));
      localPlayer.setMockPosition(const Duration(seconds: 10));
      localPlayer.emitProcessingState(ja.ProcessingState.completed);
      await pumpEventQueue();

      expect(
        logs.any((l) => l.contains('TRACK-END diabaikan')),
        isFalse,
      );
      expect(logs.any((l) => l.contains('TRACK-END videoId=v19_short')), isTrue);

      if (!seek3Completer.isCompleted) seek3Completer.complete();
      await seek3Future;
    });

    test('seek recovery gagal total di kedua attempt menyetel playbackError & memancarkan state sebelum throw', () async {
      await playerService.playSong(shortSong);
      mockPlayer.emitState(playing: true);
      await pumpEventQueue();

      final states = <PlayerState>[];
      final sub = playerService.playerState.listen(states.add);
      addTearDown(sub.cancel);

      mockPlayer.onSeek = (_) async {
        throw PlatformException(code: '0', message: 'Source error seek');
      };
      mockPlayer.onSetAudioSource = (source, {preload = true, initialPosition, initialIndex}) async {
        throw PlatformException(code: '0', message: 'Source error load');
      };

      await expectLater(
        () => playerService.seek(const Duration(seconds: 45)),
        throwsA(isA<AppException>()),
      );
      await pumpEventQueue();

      expect(playerService.playbackError, isNotNull);
      expect(states, isNotEmpty);
      expect(states.last.playbackError, playerService.playbackError);
    });
  });
}
