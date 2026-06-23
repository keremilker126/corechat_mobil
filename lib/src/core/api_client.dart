import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'http_client_factory.dart';
import 'models.dart';

String get coreChatDevicePlatform {
  switch (defaultTargetPlatform) {
    case TargetPlatform.android:
      return 'android';
    case TargetPlatform.windows:
      return 'windows';
    case TargetPlatform.linux:
      return 'linux';
    case TargetPlatform.iOS:
    case TargetPlatform.macOS:
    case TargetPlatform.fuchsia:
      return 'linux';
  }
}

String get coreChatDeviceName {
  switch (coreChatDevicePlatform) {
    case 'android':
      return 'CoreChat Android';
    case 'windows':
      return 'CoreChat Windows';
    case 'linux':
      return 'CoreChat Linux';
    default:
      return 'CoreChat';
  }
}

class CoreChatApi {
  CoreChatApi(this._prefs, {http.Client? client})
    : _client = client ?? createCoreChatHttpClient();
  static final Uri baseUri = Uri.parse('https://corechat.fun/');
  static const String _apiPrefix = 'api/mobile/';
  static const String _accessKey = 'corechat.access';
  static const String _refreshKey = 'corechat.refresh';
  static const String _accessExpireKey = 'corechat.access.expire';
  static const String _refreshExpireKey = 'corechat.refresh.expire';
  static const String _cookieKey = 'corechat.cookies';
  static const String _userKey = 'corechat.user';
  final SharedPreferences _prefs;
  final http.Client _client;
  String? _accessToken;
  String? _refreshToken;
  DateTime? _accessExpiresAt;
  DateTime? _refreshExpiresAt;
  String? _cookie;
  AppUser? currentUser;
  String? get accessToken => _accessToken;
  bool get hasSession =>
      (_accessToken?.isNotEmpty ?? false) &&
      (_refreshToken?.isNotEmpty ?? false);
  Future<String> validAccessToken() async {
    await _ensureFreshToken();
    return _accessToken ?? '';
  }

  Future<void> loadSession() async {
    _accessToken = _prefs.getString(_accessKey);
    _refreshToken = _prefs.getString(_refreshKey);
    _accessExpiresAt = dateOf(_prefs.getString(_accessExpireKey));
    _refreshExpiresAt = dateOf(_prefs.getString(_refreshExpireKey));
    _cookie = _prefs.getString(_cookieKey);
    final cachedUser = _prefs.getString(_userKey);
    if ((cachedUser ?? '').isNotEmpty) {
      try {
        currentUser = AppUser.fromJson(jsonDecode(cachedUser!));
      } catch (_) {
        currentUser = null;
        await _prefs.remove(_userKey);
      }
    }
  }

  Future<void> clearSession() async {
    _accessToken = null;
    _refreshToken = null;
    _accessExpiresAt = null;
    _refreshExpiresAt = null;
    _cookie = null;
    currentUser = null;
    await _prefs.remove(_accessKey);
    await _prefs.remove(_refreshKey);
    await _prefs.remove(_accessExpireKey);
    await _prefs.remove(_refreshExpireKey);
    await _prefs.remove(_cookieKey);
    await _prefs.remove(_userKey);
  }

  Uri resolveUrl(String value, {Map<String, Object?>? query}) {
    final uri = value.startsWith('http')
        ? Uri.parse(value)
        : baseUri.resolve(
            '$_apiPrefix${value.startsWith('/') ? value.substring(1) : value}',
          );
    if (query == null || query.isEmpty) return uri;
    final merged = <String, String>{...uri.queryParameters};
    for (final entry in query.entries) {
      if (entry.value != null) merged[entry.key] = entry.value.toString();
    }
    return uri.replace(queryParameters: merged);
  }

  Future<ApiResult<SecurityChallenge>> securityCode(String purpose) async {
    final result = await _sendJson(
      () => _request('GET', 'security-code/$purpose'),
      auth: false,
      mobileHeader: false,
    );
    return ApiResult(
      message: result.message,
      data: SecurityChallenge.fromJson(result.data),
    );
  }

  Future<ApiResult<AppUser>> login({
    required String email,
    required String password,
    String? securityCode,
    String? botToken,
  }) async {
    final result = await _sendJson(
      () => _request(
        'POST',
        'auth/login',
        body: {
          'email': email,
          'password': password,
          if ((securityCode ?? '').isNotEmpty) 'securityCode': securityCode,
          if ((botToken ?? '').isNotEmpty) 'botToken': botToken,
          'devicePlatform': coreChatDevicePlatform,
          'deviceName': coreChatDeviceName,
          'notificationsEnabled': true,
        },
      ),
      auth: false,
    );
    final map = asMap(result.data);
    await _storeTokens(map);
    await _storeCurrentUser(AppUser.fromJson(pick(map, 'user')));
    return ApiResult(message: result.message, data: currentUser!);
  }

  Future<ApiResult<String?>> register({
    required String name,
    required String age,
    required String gender,
    required String email,
    required String password,
    required String confirmPassword,
    required UploadFile profilePhoto,
    String? nickname,
    String? securityCode,
    String? botToken,
  }) async {
    final result = await _sendJson(
      () => _multipart(
        'POST',
        'auth/register',
        fields: {
          'Name': name,
          if ((nickname ?? '').isNotEmpty) 'Nickname': nickname!,
          'Age': age,
          'Gender': gender,
          'Email': email,
          'Password': password,
          'ConfirmPassword': confirmPassword,
          if ((securityCode ?? '').isNotEmpty) 'SecurityCode': securityCode!,
          if ((botToken ?? '').isNotEmpty) 'BotToken': botToken!,
        },
        files: [
          UploadFile(
            fieldName: 'ProfilePhoto',
            name: profilePhoto.name,
            bytes: profilePhoto.bytes,
          ),
        ],
      ),
      auth: false,
    );
    return ApiResult(
      message: result.message,
      data: stringOf(pick(asMap(result.data), 'coreCode')),
    );
  }

  Future<ApiResult<void>> resendVerification(
    String email,
    String securityCode, {
    String? botToken,
  }) => _empty(
    _sendJson(
      () => _request(
        'POST',
        'auth/resend-verification',
        body: {
          'email': email,
          'securityCode': securityCode,
          if ((botToken ?? '').isNotEmpty) 'botToken': botToken,
        },
      ),
      auth: false,
    ),
  );
  Future<ApiResult<void>> forgotPassword(
    String email,
    String securityCode, {
    String? botToken,
  }) => _empty(
    _sendJson(
      () => _request(
        'POST',
        'auth/forgot-password',
        body: {
          'email': email,
          'securityCode': securityCode,
          if ((botToken ?? '').isNotEmpty) 'botToken': botToken,
        },
      ),
      auth: false,
    ),
  );
  Future<ApiResult<void>> resetPassword({
    required String token,
    required String password,
    required String confirmPassword,
    required String securityCode,
    String? botToken,
  }) => _empty(
    _sendJson(
      () => _request(
        'POST',
        'auth/reset-password',
        body: {
          'token': token,
          'password': password,
          'confirmPassword': confirmPassword,
          'securityCode': securityCode,
          if ((botToken ?? '').isNotEmpty) 'botToken': botToken,
        },
      ),
      auth: false,
    ),
  );
  Future<ApiResult<void>> confirmEmail(String token) => _empty(
    _sendJson(
      () => _request('GET', 'auth/confirm-email', query: {'token': token}),
      auth: false,
      mobileHeader: false,
    ),
  );
  Future<void> logout() async {
    try {
      await _sendJson(() => _request('POST', 'auth/logout'));
    } finally {
      await clearSession();
    }
  }

  Future<AppUser> me() async {
    final result = await _sendJson(() => _request('GET', 'me'));
    await _storeCurrentUser(AppUser.fromJson(result.data));
    return currentUser!;
  }

  Future<AppUser> updateNickname(String nickname) async {
    final result = await _sendJson(
      () => _request('PATCH', 'me/nickname', body: {'nickname': nickname}),
    );
    await _storeCurrentUser(AppUser.fromJson(result.data));
    return currentUser!;
  }

  Future<ApiResult<void>> changePassword(
    String current,
    String next,
    String confirm,
  ) => _empty(
    _sendJson(
      () => _request(
        'POST',
        'auth/change-password',
        body: {
          'currentPassword': current,
          'newPassword': next,
          'confirmPassword': confirm,
        },
      ),
    ),
  );
  Future<ApiResult<void>> updateProfilePhoto(UploadFile file) => _empty(
    _sendJson(
      () => _multipart(
        'POST',
        'me/photo',
        files: [
          UploadFile(fieldName: 'File', name: file.name, bytes: file.bytes),
        ],
      ),
    ),
  );
  Future<ApiResult<void>> updateRingtone(UploadFile file) => _empty(
    _sendJson(
      () => _multipart(
        'POST',
        'me/ringtone',
        files: [
          UploadFile(fieldName: 'File', name: file.name, bytes: file.bytes),
        ],
      ),
    ),
  );
  Future<List<AppUser>> searchUsers(String query) async {
    final result = await _sendJson(
      () => _request('GET', 'users/search', query: {'q': query}),
    );
    return asList(result.data, AppUser.fromJson);
  }

  Future<ChatDashboard> chats() async {
    final result = await _sendJson(() => _request('GET', 'chats'));
    return ChatDashboard.fromJson(result.data);
  }

  Future<List<AppUser>> friends() async {
    final result = await _sendJson(() => _request('GET', 'friends'));
    return asList(result.data, AppUser.fromJson);
  }

  Future<AppUser> addFriend(String code) async {
    final result = await _sendJson(() => _request('POST', 'friends/$code'));
    return AppUser.fromJson(result.data);
  }

  Future<ApiResult<void>> removeFriend(String code) =>
      _empty(_sendJson(() => _request('DELETE', 'friends/$code')));
  Future<DirectThread> directThread(String code, {int? beforeId}) async {
    final result = await _sendJson(
      () => _request(
        'GET',
        'chats/direct/$code',
        query: {if (beforeId != null) 'beforeId': beforeId, 'take': 50},
      ),
    );
    return DirectThread.fromJson(result.data);
  }

  Future<GroupThread> groupThread(int id, {int? beforeId}) async {
    final result = await _sendJson(
      () => _request(
        'GET',
        'chats/groups/$id',
        query: {if (beforeId != null) 'beforeId': beforeId, 'take': 50},
      ),
    );
    return GroupThread.fromJson(result.data);
  }

  Future<ApiResult<void>> markDirectRead(String code, int lastMessageId) =>
      _empty(
        _sendJson(
          () => _request(
            'POST',
            'chats/direct/$code/read',
            body: {'lastMessageId': lastMessageId},
          ),
        ),
      );
  Future<ApiResult<void>> markGroupRead(int id, int lastMessageId) => _empty(
    _sendJson(
      () => _request(
        'POST',
        'chats/groups/$id/read',
        body: {'lastMessageId': lastMessageId},
      ),
    ),
  );
  Future<ChatMessage> sendMessage({
    String? receiverCode,
    int? groupId,
    String? content,
    UploadFile? attachment,
  }) async {
    final result = await _sendJson(
      () => _multipart(
        'POST',
        'messages',
        fields: {
          if ((receiverCode ?? '').isNotEmpty) 'ReceiverCode': receiverCode!,
          if (groupId != null) 'GroupId': '$groupId',
          if ((content ?? '').trim().isNotEmpty) 'Content': content!.trim(),
        },
        files: [
          if (attachment != null)
            UploadFile(
              fieldName: 'Attachment',
              name: attachment.name,
              bytes: attachment.bytes,
            ),
        ],
      ),
    );
    return ChatMessage.fromJson(result.data);
  }

  Future<ApiResult<void>> deleteMessage(int id) =>
      _empty(_sendJson(() => _request('DELETE', 'messages/$id')));
  Future<ApiResult<void>> block(String code) =>
      _empty(_sendJson(() => _request('POST', 'blocks/$code')));
  Future<ApiResult<void>> unblock(String code) =>
      _empty(_sendJson(() => _request('DELETE', 'blocks/$code')));
  Future<ApiResult<void>> reportUser({
    required String code,
    required String reason,
    required UploadFile evidence,
  }) => _empty(
    _sendJson(
      () => _multipart(
        'POST',
        'reports',
        fields: {'UserCode': code, 'Reason': reason},
        files: [
          UploadFile(
            fieldName: 'EvidenceImage',
            name: evidence.name,
            bytes: evidence.bytes,
          ),
        ],
      ),
    ),
  );
  Future<ChatGroup> createGroup(String name, {UploadFile? photo}) async {
    final result = await _sendJson(
      () => _multipart(
        'POST',
        'groups',
        fields: {'Name': name},
        files: [
          if (photo != null)
            UploadFile(
              fieldName: 'GroupPhoto',
              name: photo.name,
              bytes: photo.bytes,
            ),
        ],
      ),
    );
    return ChatGroup.fromJson(result.data);
  }

  Future<ApiResult<void>> updateGroupPhoto(int id, UploadFile photo) => _empty(
    _sendJson(
      () => _multipart(
        'POST',
        'groups/$id/photo',
        files: [
          UploadFile(fieldName: 'File', name: photo.name, bytes: photo.bytes),
        ],
      ),
    ),
  );
  Future<ApiResult<void>> removeGroupPhoto(int id) =>
      _empty(_sendJson(() => _request('DELETE', 'groups/$id/photo')));
  Future<ApiResult<void>> inviteToGroup(int id, String coreCode) => _empty(
    _sendJson(
      () => _request(
        'POST',
        'groups/$id/invitations',
        body: {'coreCode': coreCode},
      ),
    ),
  );
  Future<ApiResult<void>> acceptInvite(int id) =>
      _empty(_sendJson(() => _request('POST', 'invitations/$id/accept')));
  Future<ApiResult<void>> declineInvite(int id) =>
      _empty(_sendJson(() => _request('DELETE', 'invitations/$id')));
  Future<ApiResult<void>> leaveGroup(int id) =>
      _empty(_sendJson(() => _request('POST', 'groups/$id/leave')));
  Future<ApiResult<void>> removeMember(int groupId, int userId) => _empty(
    _sendJson(() => _request('DELETE', 'groups/$groupId/members/$userId')),
  );
  Future<ApiResult<void>> deleteGroup(int id) =>
      _empty(_sendJson(() => _request('DELETE', 'groups/$id')));
  Future<ApiResult<void>> createVoiceRoom(int groupId, String name) => _empty(
    _sendJson(
      () =>
          _request('POST', 'groups/$groupId/voice-rooms', body: {'name': name}),
    ),
  );
  Future<ApiResult<void>> deleteVoiceRoom(int groupId, int roomId) => _empty(
    _sendJson(() => _request('DELETE', 'groups/$groupId/voice-rooms/$roomId')),
  );
  Future<RealtimeConfig> realtimeConfig() async {
    final result = await _sendJson(
      () => _request(
        'GET',
        'realtime/config',
        query: {'clientPlatform': coreChatDevicePlatform},
      ),
    );
    return RealtimeConfig.fromJson(result.data);
  }

  Future<ApiResult<void>> registerNotificationDevice({bool enabled = true}) =>
      _empty(
        _sendJson(
          () => _request(
            'POST',
            'notifications/device',
            body: {
              'devicePlatform': coreChatDevicePlatform,
              'deviceName': coreChatDeviceName,
              'notificationsEnabled': enabled,
            },
          ),
        ),
      );
  Future<AdminPanelData> adminPanel({String? query}) async {
    final result = await _sendJson(
      () => _request(
        'GET',
        'admin',
        query: {if ((query ?? '').isNotEmpty) 'q': query},
      ),
    );
    return AdminPanelData.fromJson(result.data);
  }

  Future<ApiResult<void>> promote(String email) => _empty(
    _sendJson(() => _request('POST', 'admin/promote', body: {'email': email})),
  );
  Future<ApiResult<void>> banUser(int id, String reason) => _empty(
    _sendJson(
      () => _request('POST', 'admin/users/$id/ban', body: {'reason': reason}),
    ),
  );
  Future<ApiResult<void>> unbanUser(int id) =>
      _empty(_sendJson(() => _request('POST', 'admin/users/$id/unban')));
  Future<ApiResult<void>> deleteUser(int id) =>
      _empty(_sendJson(() => _request('DELETE', 'admin/users/$id')));
  Future<ApiResult<void>> resolveReport(int id, String note) => _empty(
    _sendJson(
      () => _request('POST', 'admin/reports/$id/resolve', body: {'note': note}),
    ),
  );
  Future<Uint8List> bytes(String url) async {
    final response = await _sendRaw(
      () => _request('GET', url, absolute: url.startsWith('http')),
      throwOnError: true,
    );
    return response.bodyBytes;
  }

  http.Request _request(
    String method,
    String path, {
    Map<String, Object?>? query,
    Map<String, Object?>? body,
    bool absolute = false,
  }) {
    final request = http.Request(
      method,
      absolute ? Uri.parse(path) : resolveUrl(path, query: query),
    );
    if (body != null) {
      request.headers['content-type'] = 'application/json; charset=utf-8';
      request.body = jsonEncode(body);
    }
    return request;
  }

  http.MultipartRequest _multipart(
    String method,
    String path, {
    Map<String, String> fields = const <String, String>{},
    List<UploadFile> files = const <UploadFile>[],
  }) {
    final request = http.MultipartRequest(method, resolveUrl(path));
    request.fields.addAll(fields);
    for (final file in files) {
      request.files.add(
        http.MultipartFile.fromBytes(
          file.fieldName,
          file.bytes,
          filename: file.name,
        ),
      );
    }
    return request;
  }

  Future<ApiResult<dynamic>> _sendJson(
    FutureOr<http.BaseRequest> Function() build, {
    bool auth = true,
    bool retry = true,
    bool mobileHeader = true,
  }) async {
    final response = await _sendRaw(
      build,
      auth: auth,
      retry: retry,
      mobileHeader: mobileHeader,
    );
    final body = response.body.trim();
    if (body.isEmpty) return const ApiResult(message: 'Tamam');
    final decoded = _decodeEnvelope(body, response.statusCode);
    final map = asMap(decoded);
    final success = boolOf(pick(map, 'success'), response.statusCode < 400);
    final message =
        stringOf(pick(map, 'message')) ??
        (success ? 'Tamam' : 'Islem tamamlanamadi.');
    if (response.statusCode >= 400 || !success) {
      throw ApiException(message, statusCode: response.statusCode);
    }
    return ApiResult(message: message, data: pick(map, 'data'));
  }

  Future<http.Response> _sendRaw(
    FutureOr<http.BaseRequest> Function() build, {
    bool auth = true,
    bool retry = true,
    bool mobileHeader = true,
    bool throwOnError = false,
  }) async {
    if (auth) await _ensureFreshToken();
    final request = await build();
    _applyHeaders(request, auth: auth, mobileHeader: mobileHeader);
    final response = await http.Response.fromStream(
      await _client.send(request),
    );
    await _captureCookies(response);
    if (response.statusCode == 401 &&
        auth &&
        retry &&
        (_refreshToken?.isNotEmpty ?? false)) {
      final refreshed = await _refreshSession();
      if (refreshed) {
        return _sendRaw(
          build,
          auth: auth,
          retry: false,
          mobileHeader: mobileHeader,
          throwOnError: throwOnError,
        );
      }
    }
    if (response.statusCode >= 400 &&
        (throwOnError || response.body.trim().isEmpty)) {
      throw ApiException(
        'Sunucu ${response.statusCode} hatasi dondu.',
        statusCode: response.statusCode,
      );
    }
    return response;
  }

  dynamic _decodeEnvelope(String body, int statusCode) {
    try {
      return jsonDecode(body);
    } on FormatException {
      if (statusCode >= 400) {
        throw ApiException(
          'Sunucu ${statusCode} hatasi dondu.',
          statusCode: statusCode,
        );
      }
      rethrow;
    }
  }

  void _applyHeaders(
    http.BaseRequest request, {
    required bool auth,
    required bool mobileHeader,
  }) {
    request.headers.putIfAbsent('accept', () => 'application/json');
    if (mobileHeader && request.method != 'GET') {
      request.headers['X-CoreChat-Mobile'] = '1';
    }
    request.headers['X-CoreChat-Platform'] = coreChatDevicePlatform;
    if (auth && (_accessToken?.isNotEmpty ?? false)) {
      request.headers['authorization'] = 'Bearer $_accessToken';
    }
    if (!kIsWeb && (_cookie?.isNotEmpty ?? false)) {
      request.headers['cookie'] = _cookie!;
    }
  }

  Future<void> _ensureFreshToken() async {
    final access = _accessToken;
    if (access == null || access.isEmpty) return;
    final expires = _accessExpiresAt;
    if (expires == null ||
        expires.isAfter(DateTime.now().add(const Duration(seconds: 45))))
      return;
    await _refreshSession();
  }

  Future<bool> _refreshSession() async {
    final refresh = _refreshToken;
    if (refresh == null || refresh.isEmpty) return false;
    final refreshExpires = _refreshExpiresAt;
    if (refreshExpires != null && refreshExpires.isBefore(DateTime.now())) {
      await clearSession();
      return false;
    }
    try {
      final result = await _sendJson(
        () => _request(
          'POST',
          'auth/refresh',
          body: {
            'refreshToken': refresh,
            'devicePlatform': coreChatDevicePlatform,
            'deviceName': coreChatDeviceName,
            'notificationsEnabled': true,
          },
        ),
        auth: false,
        retry: false,
      );
      await _storeTokens(asMap(result.data));
      return true;
    } catch (error) {
      if (error is ApiException && error.isUnauthorized) {
        await clearSession();
      }
      return false;
    }
  }

  Future<void> _storeTokens(JsonMap map) async {
    final accessToken = stringOf(pick(map, 'accessToken'));
    final refreshToken = stringOf(pick(map, 'refreshToken'));
    final accessExpiresAt = dateOf(pick(map, 'accessTokenExpiresAtUtc'));
    final refreshExpiresAt = dateOf(pick(map, 'refreshTokenExpiresAtUtc'));
    if ((accessToken ?? '').isNotEmpty) _accessToken = accessToken;
    if ((refreshToken ?? '').isNotEmpty) _refreshToken = refreshToken;
    if (accessExpiresAt != null) _accessExpiresAt = accessExpiresAt;
    if (refreshExpiresAt != null) _refreshExpiresAt = refreshExpiresAt;
    if ((_accessToken ?? '').isNotEmpty) {
      await _prefs.setString(_accessKey, _accessToken!);
    }
    if ((_refreshToken ?? '').isNotEmpty) {
      await _prefs.setString(_refreshKey, _refreshToken!);
    }
    if (_accessExpiresAt != null) {
      await _prefs.setString(
        _accessExpireKey,
        _accessExpiresAt!.toUtc().toIso8601String(),
      );
    }
    if (_refreshExpiresAt != null) {
      await _prefs.setString(
        _refreshExpireKey,
        _refreshExpiresAt!.toUtc().toIso8601String(),
      );
    }
  }

  Future<void> _storeCurrentUser(AppUser user) async {
    currentUser = user;
    await _prefs.setString(_userKey, jsonEncode(user.toJson()));
  }

  Future<void> _captureCookies(http.Response response) async {
    if (kIsWeb) return;
    final setCookie = response.headers['set-cookie'];
    if (setCookie == null || setCookie.isEmpty) return;
    final cookies = <String, String>{};
    for (final part in (_cookie ?? '').split(';')) {
      final index = part.indexOf('=');
      if (index > 0)
        cookies[part.substring(0, index).trim()] = part
            .substring(index + 1)
            .trim();
    }
    for (final cookie in setCookie.split(RegExp(r',(?=[^ ;]+=)'))) {
      final first = cookie.split(';').first;
      final index = first.indexOf('=');
      if (index > 0)
        cookies[first.substring(0, index).trim()] = first
            .substring(index + 1)
            .trim();
    }
    _cookie = cookies.entries
        .map((entry) => '${entry.key}=${entry.value}')
        .join('; ');
    await _prefs.setString(_cookieKey, _cookie!);
  }

  Future<ApiResult<void>> _empty(Future<ApiResult<dynamic>> future) async {
    final result = await future;
    return ApiResult(message: result.message);
  }
}
