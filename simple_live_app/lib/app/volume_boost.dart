import 'package:media_kit/media_kit.dart';
import 'package:simple_live_app/app/active_players.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/player_drag_adjust.dart';
import 'package:simple_live_app/app/player_mute.dart';

/// 音量增强（1.28.0）：播放器音量可以超过 100%，上限是设置里选的。
/// 电脑上音量条、快捷键、滚轮、手势都能调到上限；手机上 0–100% 仍是系统音量，
/// 系统音量开满后继续上滑，加的是播放器增益
class VolumeBoost {
  /// 设置里的选项，100 是关闭
  static const options = [100, 150, 200, 300];

  /// 音量上限（%）
  static double get max {
    var value = AppSettingsController.instance.volumeBoost.value;
    return options.contains(value) ? value.toDouble() : 100;
  }

  static double clamp(double volume) => volume.clamp(0.0, max).toDouble();

  /// 手机上的播放器增益（100% 起）。打开直播间时回到 100%
  static double phoneGain = 100;

  /// 手机上开满系统音量后的播放器音量
  static double get phoneOutput => phoneGain.clamp(100.0, max).toDouble();

  /// 手机竖滑的起点（1 = 系统音量开满）：开满时算上增益
  static double phoneStart(double system) =>
      system >= 0.995 ? phoneOutput / 100 : system;

  /// 手机竖滑到 [percent]：100% 以内调系统音量，增益回到 100%；
  /// 超过时系统音量开满，增益是 [percent]
  static ({double system, double gain}) phoneSplit(int percent) =>
      percent <= 100
          ? (system: percent / 100, gain: 100)
          : (system: 1, gain: percent.toDouble());

  /// 设播放器的 volume-max（mpv 默认 130）
  static Future<void> apply(Player player) async {
    try {
      var platform = player.platform;
      if (platform is NativePlayer) {
        await platform.setProperty('volume-max', max.round().toString());
      }
    } catch (_) {}
  }

  /// 改了上限：开着的播放器跟着改；记的音量、增益超过新上限时降下来
  static Future<void> changed() async {
    var settings = AppSettingsController.instance;
    var top = max;
    if (settings.playerVolume.value > top) {
      settings.setPlayerVolume(top);
    }
    if (phoneGain > top) {
      phoneGain = top;
    }
    for (var player in ActivePlayers.all) {
      await apply(player);
      if (player.state.volume > top) {
        await player.setVolume(PlayerMute.outputVolume);
      }
    }
  }

  /// 竖滑的范围（0 到上限，1 = 100%）
  static double get dragMax => max / 100;

  /// 手机用系统音量时的竖滑起点；电脑上是记的音量
  static double dragStart(double? system) =>
      PlayerDragAdjust.usesSystemVolume && system != null
          ? phoneStart(system)
          : AppSettingsController.instance.playerVolume.value / 100;
}
