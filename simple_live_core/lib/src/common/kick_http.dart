import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:simple_live_core/src/common/core_error.dart';
import 'package:simple_live_core/src/common/http_client.dart';
import 'package:simple_live_core/src/common/core_text.dart';

class KickHttpResponse {
  final int statusCode;
  final String body;
  KickHttpResponse(this.statusCode, this.body);
}

/// 发送一次 HTTP 请求
typedef KickHttpRequest =
    Future<KickHttpResponse> Function(
      String method,
      Uri url,
      Map<String, String> headers,
      String? body,
    );

/// Kick 网页接口的 HTTP 传输
///
/// kick.com 位于 Cloudflare 之后，会按 TLS 指纹拦截 dart:io 发出的请求
/// （返回 403 "Request blocked by security policy"）。系统自带的 TLS 实现
/// 不受影响，因此桌面端默认调用系统 curl；移动端由应用通过 [request]
/// 注入平台原生实现。
class KickHttp {
  /// 应用注入的原生请求实现，优先使用
  static KickHttpRequest? request;

  static Future<KickHttpResponse> send(
    String method,
    Uri url, {
    Map<String, String> headers = const {},
    String? body,
  }) async {
    if (request != null) {
      return request!(method, url, headers, body);
    }
    return sendDefault(method, url, headers: headers, body: body);
  }

  /// 不经过注入实现的默认请求：桌面端用系统 curl，其余用 dart:io
  static Future<KickHttpResponse> sendDefault(
    String method,
    Uri url, {
    Map<String, String> headers = const {},
    String? body,
  }) async {
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      try {
        return await _curl(method, url, headers, body);
      } on ProcessException {
        // 没有 curl 时退回 dart:io
      }
    }
    return _dio(method, url, headers, body);
  }

  /// curl 的命令行参数。请求头和请求体不在这里：命令行别的进程读得到，登录令牌
  /// （Authorization、Cookie）不能出现在里面，改由标准输入交给 curl（[curlConfig]）
  static List<String> curlArgs(String method, Uri url) => [
        "-s",
        "--compressed",
        "--max-time",
        "20",
        "-X",
        method,
        "-w",
        "\n%{http_code}",
        "--config",
        "-",
        url.toString(),
      ];

  /// 启动 curl（测试里换掉，看实际交给它的命令行参数）
  static Future<Process> Function(String executable, List<String> arguments)
      startCurl = Process.start;

  /// 交给 curl 的配置（--config -，从标准输入读）：每个请求头一行，请求体一行。
  /// 请求体用 data-raw（原样发送，开头的 @ 不当成文件名）。
  /// 配置里带不了 NUL 和 Ctrl-Z（[curlCanCarry]），带着它们的请求不发
  static String curlConfig(Map<String, String> headers, String? body) {
    var out = StringBuffer();
    headers.forEach((key, value) {
      out.writeln('header = "${_curlQuote("$key: $value")}"');
    });
    if (body != null) {
      out.writeln('data-raw = "${_curlQuote(body)}"');
    }
    return out.toString();
  }

  /// curl 配置里双引号内的写法：反斜杠、双引号、换行、回车、制表符要转义
  static String _curlQuote(String text) => text
      .replaceAll(r"\", r"\\")
      .replaceAll('"', r'\"')
      .replaceAll("\n", r"\n")
      .replaceAll("\r", r"\r")
      .replaceAll("\t", r"\t");

  /// 这份配置 curl 能不能原样读到：NUL 会把一行截断，Windows 上 Ctrl-Z 被当成文件结束，
  /// 转义也带不过去。Kick 的请求体都是 JSON（控制字符已转义），平常不会有
  static bool curlCanCarry(String config) =>
      !config.contains("\u0000") && !config.contains("\u001a");

  /// curl 这一次算不算失败（[status] 是它报的 HTTP 状态码，没有时为 0）。
  /// 没有状态码的非零退出都算。有状态码时，响应肯定没收全的也算：18（比 Content-Length 少）、
  /// 28（超时）。别的退出码照旧按状态码处理，它们有的出在响应收全以后（对方没有正常关闭连接）
  static bool curlFailed(int exitCode, int status) =>
      exitCode != 0 && (status == 0 || exitCode == 18 || exitCode == 28);

  static Future<KickHttpResponse> _curl(
    String method,
    Uri url,
    Map<String, String> headers,
    String? body,
  ) async {
    var config = curlConfig(headers, body);
    if (!curlCanCarry(config)) {
      // 发出去的会是截短的请求：不发
      throw CoreError("请求 Kick 失败".t);
    }
    var process = await startCurl(
      Platform.isWindows ? "curl.exe" : "curl",
      curlArgs(method, url),
    );
    try {
      process.stdin.add(utf8.encode(config));
      await process.stdin.close();
    } on IOException {
      // curl 没读完配置就退出了（比如一行超过它的上限）：下面按它的退出码报错
    }
    var output = process.stdout.transform(utf8.decoder).join();
    process.stderr.drain<void>();
    var exitCode = await process.exitCode;
    var text = await output;
    var split = text.lastIndexOf("\n");
    var status = int.tryParse(split >= 0 ? text.substring(split + 1) : "") ?? 0;
    if (curlFailed(exitCode, status)) {
      throw CoreError("请求 Kick 失败(curl {exitCode})".tf({"exitCode": exitCode}));
    }
    return KickHttpResponse(status, split >= 0 ? text.substring(0, split) : "");
  }

  static Future<KickHttpResponse> _dio(
    String method,
    Uri url,
    Map<String, String> headers,
    String? body,
  ) async {
    try {
      var response = await HttpClient.instance.dio.requestUri<String>(
        url,
        data: body,
        options: Options(
          method: method,
          headers: headers,
          responseType: ResponseType.plain,
          validateStatus: (_) => true,
        ),
      );
      return KickHttpResponse(response.statusCode ?? 0, response.data ?? "");
    } catch (e) {
      throw CoreError("请求 Kick 失败".t);
    }
  }
}
