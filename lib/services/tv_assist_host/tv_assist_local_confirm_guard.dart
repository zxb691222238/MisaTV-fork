// MISA-06-02 A1：电视本机敏感确认层的全局标记。
//
// 导入、直播、EPG、字幕、播放推送以及任何本机确认框打开时置位；
// 手机的方向、确认、返回与连发按键都不得穿透，必须由电视遥控器操作。
abstract final class TvAssistLocalConfirmGuard {
  static bool blocked = false;

  static void resetForTest() => blocked = false;
}
