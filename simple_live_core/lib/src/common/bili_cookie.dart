/// Cookie 里某一项的值，没有时为空
String biliCookieValue(String cookie, String name) =>
    RegExp(
      "(?:^|;\\s*)${RegExp.escape(name)}=([^;]*)",
    ).firstMatch(cookie)?.group(1)?.trim() ??
    "";

/// 登录 Cookie 里的 uid（DedeUserID），没有时为 0
int biliCookieUid(String cookie) =>
    int.tryParse(biliCookieValue(cookie, "DedeUserID")) ?? 0;
