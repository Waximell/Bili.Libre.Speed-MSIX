import 'package:PiliBro/services/audio_handler.dart';
import 'package:PiliBro/services/audio_session.dart';
import 'package:PiliBro/services/playback_focus.dart';

VideoPlayerServiceHandler? videoPlayerServiceHandler;
AudioSessionHandler? audioSessionHandler;

Future<void> setupServiceLocator() async {
  final audio = await initAudioService();
  videoPlayerServiceHandler = audio;
  audioSessionHandler = AudioSessionHandler();
  PlaybackFocus.init();
}

/// Windows 只接系统媒体控制（SMTC，走 audio_service_win），
/// audio_session 那套焦点与打断在桌面端用不上，所以不初始化
Future<void> setupWindowsMediaSession() async {
  videoPlayerServiceHandler = await initAudioService();
}
