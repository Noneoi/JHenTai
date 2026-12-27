import 'dart:io';

import 'package:collection/collection.dart';

import '../consts/eh_consts.dart';

class CookieUtil {
  static List<Cookie> parse2Cookies(String? cookiesString) {
    if (cookiesString == null || cookiesString.isEmpty) {
      return [];
    }
    try {
      final result = <Cookie>[];
      for (final field in cookiesString.split(';')) {
        final pair = field.trim();
        final separator = pair.indexOf('=');
        if (separator <= 0) {
          return [];
        }
        result.add(Cookie(pair.substring(0, separator), pair.substring(separator + 1)));
      }
      return result;
    } on FormatException {
      // A FormatException can include the original input. Never log it here.
      return [];
    }
  }

  /// A response may carry several separate Set-Cookie headers. Attributes
  /// belong to the first pair and must never be treated as independent cookies.
  static Future<bool> saveRefreshedIgneous(Iterable<String>? headers, Future<void> Function(List<Cookie>) save) async {
    Cookie? result;
    for (final header in headers ?? const <String>[]) {
      try {
        final cookie = Cookie.fromSetCookieValue(header);
        if (cookie.name == EHConsts.igneousCookieName) {
          result = cookie;
        }
      } on HttpException {
        continue;
      } on FormatException {
        continue;
      }
    }
    if (result == null || result.value.isEmpty || result.value == 'mystery') {
      return false;
    }
    await save([Cookie(result.name, result.value)]);
    return true;
  }

  static String parse2String(List<Cookie> cookies) {
    return cookies.map((cookie) => '${cookie.name}=${cookie.value}').join('; ');
  }

  static bool validateCookiesString(String? cookiesString) {
    if (cookiesString?.isEmpty ?? false) {
      return false;
    }
    RegExpMatch? match = RegExp(r'ipb_member_id=(\w+).*ipb_pass_hash=(\w+)').firstMatch(cookiesString!);
    String? ipbMemberId = match?.group(1);
    String? ipbPassHash = match?.group(2);
    return (ipbMemberId != null && ipbPassHash != null && ipbMemberId != '0' && ipbPassHash != '0');
  }

  static bool validateCookies(List<Cookie> cookies) {
    String? ipbMemberId = cookies.firstWhereOrNull((cookie) => cookie.name == 'ipb_member_id')?.value;
    String? ipbPassHash = cookies.firstWhereOrNull((cookie) => cookie.name == 'ipb_pass_hash')?.value;
    return (ipbMemberId != null && ipbPassHash != null && ipbMemberId != '0' && ipbPassHash != '0');
  }
}
