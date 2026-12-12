import 'package:simple_live_core/src/model/tars/huya_user_id.dart';
import 'package:tars_dart/tars/codec/tars_input_stream.dart';
import 'package:tars_dart/tars/codec/tars_output_stream.dart';
import 'package:tars_dart/tars/codec/tars_struct.dart';

// 虎牙“上头条”（GameEventMessageBoard）的结构。序号照网页端 room_normal.js 的
// GameEventMessageBoard 系列结构；只读写用到的字段，读的结构另写 writeTo 供测试拼数据

/// 读上头条列表（servant wupui，func getHeadLineMessageBoard）
class HuyaGetMessageBoardReq extends TarsStruct {
  /// 主播 uid
  int lPid = 0; //tag 0
  /// 翻页游标：上一页最后一条的 sOffset，第一页为空
  String sOffset = ""; //tag 1
  HuyaUserId tId = HuyaUserId(); //tag 2
  int iMessageBoardScope = 0; //tag 3
  /// 每页条数（网页端用 10）
  int iPageSize = 50; //tag 4

  @override
  void readFrom(TarsInputStream input) {
    lPid = input.read(lPid, 0, false);
    sOffset = input.read(sOffset, 1, false);
    tId = input.read(tId, 2, false);
    iMessageBoardScope = input.read(iMessageBoardScope, 3, false);
    iPageSize = input.read(iPageSize, 4, false);
  }

  @override
  void writeTo(TarsOutputStream output) {
    output.write(lPid, 0);
    output.write(sOffset, 1);
    output.write(tId, 2);
    output.write(iMessageBoardScope, 3);
    output.write(iPageSize, 4);
  }

  @override
  Object deepCopy() => HuyaGetMessageBoardReq()
    ..lPid = lPid
    ..sOffset = sOffset
    ..tId = tId.deepCopy() as HuyaUserId
    ..iMessageBoardScope = iMessageBoardScope
    ..iPageSize = iPageSize;

  @override
  void displayAsString(StringBuffer sb, int level) {}
}

/// 上头条里的一个人（MessageUser）
class HuyaMessageUser extends TarsStruct {
  int lUid = 0; //tag 0
  String sNick = ""; //tag 1
  /// 头像，完整地址
  String sAvatar = ""; //tag 2
  int lRoomId = 0; //tag 3
  int iIsLive = 0; //tag 4

  @override
  void readFrom(TarsInputStream input) {
    lUid = input.read(lUid, 0, false);
    sNick = input.read(sNick, 1, false);
    sAvatar = input.read(sAvatar, 2, false);
    lRoomId = input.read(lRoomId, 3, false);
    iIsLive = input.read(iIsLive, 4, false);
  }

  @override
  void writeTo(TarsOutputStream output) {
    output.write(lUid, 0);
    output.write(sNick, 1);
    output.write(sAvatar, 2);
    output.write(lRoomId, 3);
    output.write(iIsLive, 4);
  }

  @override
  Object deepCopy() => HuyaMessageUser()
    ..lUid = lUid
    ..sNick = sNick
    ..sAvatar = sAvatar
    ..lRoomId = lRoomId
    ..iIsLive = iIsLive;

  @override
  void displayAsString(StringBuffer sb, int level) {}
}

/// 一条上头条（GameEventMessageBoardInfo）
class HuyaMessageBoardInfo extends TarsStruct {
  /// 发送人
  HuyaMessageUser tMessageUser = HuyaMessageUser(); //tag 0
  /// 内容，可能带 HTML 实体
  String sContent = ""; //tag 1
  /// 档位价，单位元
  int iCost = 0; //tag 2
  // tag 3 sCampIcon 是阵营图标，用不到
  /// 展示总时长，秒
  int iTotalSec = 0; //tag 4
  /// 取数那一刻的剩余秒数
  int iCountDown = 0; //tag 5
  /// 排序键，也是翻页游标
  String sOffset = ""; //tag 6
  // tag 7 iScore 用不到
  /// 扩展字段：count、iItemType（道具 id）、lExpireTime（结束时刻，Unix 秒）、lPid
  Map<String, String> mExt = {}; //tag 8
  /// 头条 id，去重用
  int lMessageId = 0; //tag 9
  /// 被上头条的主播
  HuyaMessageUser tTarUser = HuyaMessageUser(); //tag 10
  /// 档位 1–5
  int iLevel = 0; //tag 11
  /// 实付，单位分
  int iCostPay = 0; //tag 12
  /// 含义不明，实测为 -1
  int iUnknown13 = 0; //tag 13

  @override
  void readFrom(TarsInputStream input) {
    tMessageUser = input.read(tMessageUser, 0, false);
    sContent = input.read(sContent, 1, false);
    iCost = input.read(iCost, 2, false);
    iTotalSec = input.read(iTotalSec, 4, false);
    iCountDown = input.read(iCountDown, 5, false);
    sOffset = input.read(sOffset, 6, false);
    mExt = input.readMap<String, String>({"": ""}, 8, false);
    lMessageId = input.read(lMessageId, 9, false);
    tTarUser = input.read(tTarUser, 10, false);
    iLevel = input.read(iLevel, 11, false);
    iCostPay = input.read(iCostPay, 12, false);
    iUnknown13 = input.read(iUnknown13, 13, false);
  }

  @override
  void writeTo(TarsOutputStream output) {
    output.write(tMessageUser, 0);
    output.write(sContent, 1);
    output.write(iCost, 2);
    output.write(iTotalSec, 4);
    output.write(iCountDown, 5);
    output.write(sOffset, 6);
    output.write(mExt, 8);
    output.write(lMessageId, 9);
    output.write(tTarUser, 10);
    output.write(iLevel, 11);
    output.write(iCostPay, 12);
    output.write(iUnknown13, 13);
  }

  @override
  Object deepCopy() => HuyaMessageBoardInfo()
    ..tMessageUser = tMessageUser.deepCopy() as HuyaMessageUser
    ..sContent = sContent
    ..iCost = iCost
    ..iTotalSec = iTotalSec
    ..iCountDown = iCountDown
    ..sOffset = sOffset
    ..mExt = Map.of(mExt)
    ..lMessageId = lMessageId
    ..tTarUser = tTarUser.deepCopy() as HuyaMessageUser
    ..iLevel = iLevel
    ..iCostPay = iCostPay
    ..iUnknown13 = iUnknown13;

  @override
  void displayAsString(StringBuffer sb, int level) {}
}

/// 上头条面板（GameEventMessageBoardPanel），推送 2001314 的内容也是它
class HuyaMessageBoardPanel extends TarsStruct {
  // tag 0 tBattleInfo 是阵营对战，用不到
  List<HuyaMessageBoardInfo> vGameEventMessageBoardInfo = []; //tag 1
  /// 接口返回 1，收起面板的推送是 0
  int iPanelState = 0; //tag 2

  @override
  void readFrom(TarsInputStream input) {
    vGameEventMessageBoardInfo = input.readList<HuyaMessageBoardInfo>(
      [HuyaMessageBoardInfo()],
      1,
      false,
    );
    iPanelState = input.read(iPanelState, 2, false);
  }

  @override
  void writeTo(TarsOutputStream output) {
    output.write(vGameEventMessageBoardInfo, 1);
    output.write(iPanelState, 2);
  }

  @override
  Object deepCopy() => HuyaMessageBoardPanel()
    ..vGameEventMessageBoardInfo = vGameEventMessageBoardInfo
        .map((e) => e.deepCopy() as HuyaMessageBoardInfo)
        .toList()
    ..iPanelState = iPanelState;

  @override
  void displayAsString(StringBuffer sb, int level) {}
}

/// 上头条列表的返回（GetGameEventMessageBoardRsp），样式表等其余字段不读
class HuyaGetMessageBoardRsp extends TarsStruct {
  HuyaMessageBoardPanel tMessageBoardPanel = HuyaMessageBoardPanel(); //tag 1

  @override
  void readFrom(TarsInputStream input) {
    tMessageBoardPanel = input.read(tMessageBoardPanel, 1, false);
  }

  @override
  void writeTo(TarsOutputStream output) {
    output.write(tMessageBoardPanel, 1);
  }

  @override
  Object deepCopy() => HuyaGetMessageBoardRsp()
    ..tMessageBoardPanel =
        tMessageBoardPanel.deepCopy() as HuyaMessageBoardPanel;

  @override
  void displayAsString(StringBuffer sb, int level) {}
}
