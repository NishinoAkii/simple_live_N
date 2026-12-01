// 虎牙登录 Cookie（网页登录 huya.com 后的整串 Cookie）的读取。
// 登录用于获取登录用户可看的清晰度

/// Cookie 串里名为 [name] 的值，没有时为空串
String huyaCookieValue(String cookie, String name) {
  for (var part in cookie.split(";")) {
    var eq = part.indexOf("=");
    if (eq > 0 && part.substring(0, eq).trim() == name) {
      return part.substring(eq + 1).trim();
    }
  }
  return "";
}

/// 登录 Cookie 里的 uid（yyuid），没有或不是数字时为 0
int huyaCookieUid(String cookie) =>
    int.tryParse(huyaCookieValue(cookie, "yyuid")) ?? 0;

/// 登录 Cookie 里的昵称（没有时用用户名），是 URL 编码的；都没有时为空串
String huyaCookieName(String cookie) {
  for (var key in const ["nickname", "username"]) {
    var raw = huyaCookieValue(cookie, key);
    if (raw.isEmpty) {
      continue;
    }
    try {
      return Uri.decodeComponent(raw);
    } catch (_) {
      return raw;
    }
  }
  return "";
}
