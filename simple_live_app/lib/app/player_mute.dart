import 'package:media_kit/media_kit.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/player_drag_adjust.dart';
import 'package:simple_live_app/app/volume_boost.dart';

/// 快捷键的静音：只把这个播放器的音量调成 0，不改设置里记着的音量；
/// 取消静音、调音量时回到设置里的音量
class PlayerMute {
  static final Expando<bool> _muted = Expando("PlayerMute");

  static bool isMuted(Player player) => _muted[player] ?? false;

  /// 播放器自己的音量：手机上音量由系统管（音量键、手势），播放器一直开满
  /// （开了音量增强时是增益，见 [VolumeBoost]），别的设备同步过来的音量不会让它没声音；
  /// 电脑上是设置里的音量
  static double get outputVolume => PlayerDragAdjust.usesSystemVolume
      ? VolumeBoost.phoneOutput
      : AppSettingsController.instance.playerVolume.value;

  /// 手机上静音时调大了系统音量（音量键、手势）：取消静音
  static bool unmutesOnSystemVolume(double? before, double now) =>
      before != null && now > before;

  /// 切换，返回切换后是否静音
  static bool toggle(Player player, {double? volume}) {
    var muted = !isMuted(player);
    _muted[player] = muted;
    player.setVolume(muted ? 0 : volume ?? outputVolume);
    return muted;
  }

  /// 调了音量：不再算静音（新音量由调用的地方设）
  static void clear(Player player) {
    _muted[player] = false;
  }

  /// 音量 ±[delta]（0 到音量增强的上限），返回新的音量
  static double step(double current, double delta) =>
      VolumeBoost.clamp(current + delta);
}
