import 'package:dio/dio.dart';
import 'package:simple_live_tv_app/app/log.dart';

class CustomLogInterceptor extends Interceptor {
  /// 日志里不写内容的请求头、响应头（登录凭据）
  static const Set<String> kSecretHeaders = {
    "cookie",
    "set-cookie",
    "authorization",
  };

  /// 写进日志的请求头、响应头：登录凭据只写“已隐藏”
  static Map<String, dynamic> maskHeaders(Map<String, dynamic> headers) => {
        for (var e in headers.entries)
          e.key: kSecretHeaders.contains(e.key.toLowerCase())
              ? "（已隐藏）"
              : e.value,
      };

  /// 写进日志的返回内容：登录接口（扫码登录）的返回带着凭据，不写
  static Object? maskData(Uri uri, Object? data) =>
      uri.path.contains("passport-login") ? "（登录接口，不记录）" : data;

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    options.extra["ts"] = DateTime.now().millisecondsSinceEpoch;

    super.onRequest(options, handler);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    var time =
        DateTime.now().millisecondsSinceEpoch - err.requestOptions.extra["ts"];
    Log.e('''【HTTP请求错误-${err.type}】 耗时:${time}ms
${err.message}

Request Method：${err.requestOptions.method}
Response Code：${err.response?.statusCode}
Request URL：${err.requestOptions.uri}
Request Query：${err.requestOptions.queryParameters}
Request Data：${err.requestOptions.data}
Request Headers：${maskHeaders(err.requestOptions.headers)}
Response Headers：${maskHeaders(err.response?.headers.map ?? {})}
Response Data：${maskData(err.requestOptions.uri, err.response?.data)}''', err.stackTrace);
    super.onError(err, handler);
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    var time = DateTime.now().millisecondsSinceEpoch -
        response.requestOptions.extra["ts"];
    Log.i(
      '''【HTTP请求响应】 耗时:${time}ms
Request Method：${response.requestOptions.method}
Request Code：${response.statusCode}
Request URL：${response.requestOptions.uri}
Request Query：${response.requestOptions.queryParameters}
Request Data：${response.requestOptions.data}
Request Headers：${maskHeaders(response.requestOptions.headers)}
Response Headers：${maskHeaders(response.headers.map)}
Response Data：${maskData(response.requestOptions.uri, response.data)}''',
    );
    super.onResponse(response, handler);
  }
}
