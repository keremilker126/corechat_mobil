import 'dart:typed_data';

typedef JsonMap = Map<String, dynamic>;

dynamic pick(JsonMap map, String key, [String? fallback, String? fallback2, String? fallback3]) {
  if (map.containsKey(key)) return map[key];
  if (fallback != null && map.containsKey(fallback)) return map[fallback];
  if (fallback2 != null && map.containsKey(fallback2)) return map[fallback2];
  if (fallback3 != null && map.containsKey(fallback3)) return map[fallback3];
  return null;
}

JsonMap asMap(dynamic value) {
  if (value is Map) {
    return value.map((key, item) => MapEntry(key.toString(), item));
  }
  return <String, dynamic>{};
}

List<T> asList<T>(dynamic value, T Function(dynamic item) parse) {
  if (value is Iterable) return value.map(parse).toList(growable: false);
  return <T>[];
}

String? stringOf(dynamic value) {
  if (value == null) return null;
  final text = value.toString();
  return text.isEmpty ? null : text;
}

int intOf(dynamic value, [int fallback = 0]) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '') ?? fallback;
}

bool boolOf(dynamic value, [bool fallback = false]) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  final text = value?.toString().toLowerCase();
  if (text == 'true') return true;
  if (text == 'false') return false;
  return fallback;
}

DateTime? dateOf(dynamic value) {
  final text = stringOf(value);
  if (text == null) return null;
  return DateTime.tryParse(text)?.toLocal();
}

class ApiResult<T> {
  const ApiResult({required this.message, this.data});
  final String message;
  final T? data;
}

class ApiException implements Exception {
  ApiException(this.message, {this.statusCode});
  final String message;
  final int? statusCode;
  bool get isUnauthorized => statusCode == 401 || statusCode == 403;
  @override
  String toString() => message;
}

const permanentSuperAdminEmails = <String>{
  'keremilker126@gmail.com',
  'keremilker56@gmail.com',
  'mehmedkaan46@gmail.com',
};

String normalizedEmail(String? email) => (email ?? '').trim().toLowerCase();

class UploadFile {
  const UploadFile({required this.fieldName, required this.name, required this.bytes});

  final String fieldName;
  final String name;
  final Uint8List bytes;
}

class SecurityChallenge {
  const SecurityChallenge({required this.purpose, this.code, this.provider, this.siteKey});

  final String purpose;
  final String? code;
  final String? provider;
  final String? siteKey;
  bool get needsBotToken => provider == 'turnstile' && code == null;

  factory SecurityChallenge.fromJson(dynamic value) {
    final map = asMap(value);
    return SecurityChallenge(
      purpose: stringOf(pick(map, 'purpose')) ?? '',
      code: stringOf(pick(map, 'code')),
      provider: stringOf(pick(map, 'provider')),
      siteKey: stringOf(pick(map, 'siteKey')),
    );
  }
}

class AppUser {
  const AppUser({
    required this.id,
    required this.coreCode,
    required this.name,
    this.nickname,
    this.displayName,
    this.gender,
    this.age,
    this.email,
    this.role,
    this.isBanned = false,
    this.photoUrl,
    this.unread = 0,
    this.isFriend = false,
  });

  final int id;
  final String coreCode;
  final String name;
  final String? nickname;
  final String? displayName;
  final String? gender;
  final int? age;
  final String? email;
  final String? role;
  final bool isBanned;
  final String? photoUrl;
  final int unread;
  final bool isFriend;

  String get shownName => displayName ?? nickname ?? name;
  bool get isPermanentSuperAdmin =>
      permanentSuperAdminEmails.contains(normalizedEmail(email));
  bool get canUseAdmin =>
      role == 'Admin' || role == 'SuperAdmin' || isPermanentSuperAdmin;
  bool get isSuperAdmin => role == 'SuperAdmin' || isPermanentSuperAdmin;
  String get adminRoleLabel {
    if (isPermanentSuperAdmin) return 'Üst yönetici';
    if ((role ?? '').isNotEmpty) return role!;
    return 'Kullanıcı';
  }

  JsonMap toJson() => <String, dynamic>{
    'id': id,
    'coreCode': coreCode,
    'name': name,
    if (nickname != null) 'nickname': nickname,
    if (displayName != null) 'displayName': displayName,
    if (gender != null) 'gender': gender,
    if (age != null) 'age': age,
    if (email != null) 'email': email,
    if (role != null) 'role': role,
    'isBanned': isBanned,
    if (photoUrl != null) 'photoUrl': photoUrl,
    'unread': unread,
    'isFriend': isFriend,
  };

  factory AppUser.fromJson(dynamic value) {
    final map = asMap(value);
    return AppUser(
      id: intOf(pick(map, 'id', 'Id')),
      coreCode: stringOf(pick(map, 'coreCode', 'CoreCode')) ?? '',
      name: stringOf(pick(map, 'name', 'Name')) ?? '',
      nickname: stringOf(pick(map, 'nickname', 'Nickname')),
      displayName: stringOf(pick(map, 'displayName', 'DisplayName')),
      gender: stringOf(pick(map, 'gender', 'Gender')),
      age: pick(map, 'age', 'Age') == null ? null : intOf(pick(map, 'age', 'Age')),
      email: stringOf(pick(map, 'email', 'Email')),
      role: stringOf(pick(map, 'role', 'Role')),
      isBanned: boolOf(pick(map, 'isBanned', 'IsBanned')),
      photoUrl: stringOf(pick(map, 'photoUrl', 'PhotoUrl')),
      unread: intOf(pick(map, 'unread', 'Unread')),
      isFriend: boolOf(pick(map, 'isFriend', 'IsFriend')),
    );
  }
}

class ChatGroup {
  const ChatGroup({
    required this.id,
    required this.name,
    required this.ownerId,
    this.createdAt,
    this.photoUrl,
    this.hasPhoto = false,
    this.unread = 0,
  });

  final int id;
  final String name;
  final int ownerId;
  final DateTime? createdAt;
  final String? photoUrl;
  final bool hasPhoto;
  final int unread;

  bool isOwner(int userId) => ownerId == userId;

  factory ChatGroup.fromJson(dynamic value) {
    final map = asMap(value);
    return ChatGroup(
      id: intOf(pick(map, 'id', 'Id')),
      name: stringOf(pick(map, 'name', 'Name')) ?? '',
      ownerId: intOf(pick(map, 'ownerId', 'OwnerId')),
      createdAt: dateOf(pick(map, 'createdAt', 'CreatedAt')),
      photoUrl: stringOf(pick(map, 'photoUrl', 'PhotoUrl')),
      hasPhoto: boolOf(pick(map, 'hasPhoto', 'HasPhoto')),
      unread: intOf(pick(map, 'unread', 'Unread')),
    );
  }
}

class VoiceRoom {
  const VoiceRoom({required this.id, required this.name, this.createdAt});
  final int id;
  final String name;
  final DateTime? createdAt;

  factory VoiceRoom.fromJson(dynamic value) {
    final map = asMap(value);
    return VoiceRoom(
      id: intOf(pick(map, 'id', 'Id')),
      name: stringOf(pick(map, 'name', 'Name')) ?? '',
      createdAt: dateOf(pick(map, 'createdAt', 'CreatedAt')),
    );
  }
}

class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.sentAt,
    required this.senderId,
    this.content,
    this.sender,
    this.receiverId,
    this.groupId,
    this.fileType,
    this.originalFileName,
    this.contentType,
    this.fileSize,
    this.mediaUrl,
    this.downloadUrl,
  });

  final int id;
  final String? content;
  final DateTime sentAt;
  final int senderId;
  final AppUser? sender;
  final int? receiverId;
  final int? groupId;
  final String? fileType;
  final String? originalFileName;
  final String? contentType;
  final int? fileSize;
  final String? mediaUrl;
  final String? downloadUrl;

  bool get hasFile => mediaUrl != null || downloadUrl != null;
  bool get isImage => (fileType ?? '').toLowerCase() == 'image';
  String get fileLabel => originalFileName ?? fileType ?? 'Dosya eki';

  factory ChatMessage.fromJson(dynamic value) {
    final map = asMap(value);
    return ChatMessage(
      id: intOf(pick(map, 'id', 'Id')),
      content: stringOf(pick(map, 'content', 'Content')),
      sentAt: dateOf(pick(map, 'sentAt', 'SentAt')) ?? DateTime.now(),
      senderId: intOf(pick(map, 'senderId', 'SenderId')),
      sender: pick(map, 'sender', 'Sender') == null ? null : AppUser.fromJson(pick(map, 'sender', 'Sender')),
      receiverId: pick(map, 'receiverId', 'ReceiverId') == null ? null : intOf(pick(map, 'receiverId', 'ReceiverId')),
      groupId: pick(map, 'groupId', 'GroupId') == null ? null : intOf(pick(map, 'groupId', 'GroupId')),
      fileType: stringOf(pick(map, 'fileType', 'FileType')),
      originalFileName: stringOf(pick(map, 'originalFileName', 'OriginalFileName')),
      contentType: stringOf(pick(map, 'contentType', 'ContentType')),
      fileSize: pick(map, 'fileSize', 'FileSize') == null ? null : intOf(pick(map, 'fileSize', 'FileSize')),
      mediaUrl: stringOf(pick(map, 'mediaUrl', 'MediaUrl')),
      downloadUrl: stringOf(pick(map, 'downloadUrl', 'DownloadUrl')),
    );
  }
}

class GroupInvitation {
  const GroupInvitation({required this.id, required this.group, this.expiresAtUtc});
  final int id;
  final ChatGroup group;
  final DateTime? expiresAtUtc;

  factory GroupInvitation.fromJson(dynamic value) {
    final map = asMap(value);
    return GroupInvitation(
      id: intOf(pick(map, 'id', 'Id')),
      group: ChatGroup.fromJson(pick(map, 'group', 'Group')),
      expiresAtUtc: dateOf(pick(map, 'expiresAtUtc', 'ExpiresAtUtc')),
    );
  }
}

class ChatDashboard {
  const ChatDashboard({
    this.contacts = const <AppUser>[],
    this.friends = const <AppUser>[],
    this.groups = const <ChatGroup>[],
    this.invitations = const <GroupInvitation>[],
    this.unreadTotal = 0,
  });

  final List<AppUser> contacts;
  final List<AppUser> friends;
  final List<ChatGroup> groups;
  final List<GroupInvitation> invitations;
  final int unreadTotal;

  factory ChatDashboard.empty() => const ChatDashboard();

  factory ChatDashboard.fromJson(dynamic value) {
    final map = asMap(value);
    return ChatDashboard(
      contacts: asList(pick(map, 'contacts'), AppUser.fromJson),
      friends: asList(pick(map, 'friends'), AppUser.fromJson),
      groups: asList(pick(map, 'groups'), ChatGroup.fromJson),
      invitations: asList(pick(map, 'invitations'), GroupInvitation.fromJson),
      unreadTotal: intOf(pick(map, 'unreadTotal')),
    );
  }
}

class DirectThread {
  const DirectThread({
    required this.user,
    required this.messages,
    this.isBlocked = false,
    this.hasMore = false,
    this.nextBeforeId,
  });

  final AppUser user;
  final bool isBlocked;
  final List<ChatMessage> messages;
  final bool hasMore;
  final int? nextBeforeId;

  factory DirectThread.fromJson(dynamic value) {
    final map = asMap(value);
    return DirectThread(
      user: AppUser.fromJson(pick(map, 'user')),
      isBlocked: boolOf(pick(map, 'isBlocked')),
      messages: asList(pick(map, 'messages'), ChatMessage.fromJson),
      hasMore: boolOf(pick(map, 'hasMore')),
      nextBeforeId: pick(map, 'nextBeforeId') == null ? null : intOf(pick(map, 'nextBeforeId')),
    );
  }
}

class GroupThread {
  const GroupThread({
    required this.group,
    required this.members,
    required this.voiceRooms,
    required this.messages,
    this.hasMore = false,
    this.nextBeforeId,
  });

  final ChatGroup group;
  final List<AppUser> members;
  final List<VoiceRoom> voiceRooms;
  final List<ChatMessage> messages;
  final bool hasMore;
  final int? nextBeforeId;

  factory GroupThread.fromJson(dynamic value) {
    final map = asMap(value);
    return GroupThread(
      group: ChatGroup.fromJson(pick(map, 'group')),
      members: asList(pick(map, 'members'), AppUser.fromJson),
      voiceRooms: asList(pick(map, 'voiceRooms'), VoiceRoom.fromJson),
      messages: asList(pick(map, 'messages'), ChatMessage.fromJson),
      hasMore: boolOf(pick(map, 'hasMore')),
      nextBeforeId: pick(map, 'nextBeforeId') == null ? null : intOf(pick(map, 'nextBeforeId')),
    );
  }
}

class RealtimeConfig {
  const RealtimeConfig({required this.hubUrl});
  final String hubUrl;

  factory RealtimeConfig.fromJson(dynamic value) {
    final map = asMap(value);
    return RealtimeConfig(hubUrl: stringOf(pick(map, 'hubUrl')) ?? '');
  }
}

class RealtimeMessageChange {
  const RealtimeMessageChange({
    required this.eventType,
    this.changeId,
    this.conversationKey,
    this.conversationKind,
    this.messageId,
    this.senderId,
    this.senderCode,
    this.senderName,
    this.actorId,
    this.receiverId,
    this.groupId,
    this.groupName,
    this.preview,
    this.notificationTitle,
    this.notificationBody,
  });

  final String eventType;
  final String? changeId;
  final String? conversationKey;
  final String? conversationKind;
  final int? messageId;
  final int? senderId;
  final String? senderCode;
  final String? senderName;
  final int? actorId;
  final int? receiverId;
  final int? groupId;
  final String? groupName;
  final String? preview;
  final String? notificationTitle;
  final String? notificationBody;

  bool matchesDirect(String code) => conversationKind == 'direct' && senderCode == code;
  bool matchesGroup(int id) => conversationKind == 'group' && groupId == id;
  String get notificationKey {
    final explicit = changeId ?? conversationKey;
    if ((explicit ?? '').isNotEmpty) return explicit!;
    if (messageId != null) {
      final groupPart = groupId == null ? '' : 'g$groupId';
      final senderPart = senderId == null ? senderCode ?? '' : 's$senderId';
      final receiverPart = receiverId == null ? '' : 'r$receiverId';
      return 'message:$messageId:$groupPart:$senderPart:$receiverPart';
    }
    final messagePart = messageId == null ? '' : 'm$messageId';
    final groupPart = groupId == null ? '' : 'g$groupId';
    final senderPart = senderId == null ? senderCode ?? '' : 's$senderId';
    final receiverPart = receiverId == null ? '' : 'r$receiverId';
    final previewPart = preview ?? notificationBody ?? '';
    return '$eventType:$conversationKind:$messagePart:$groupPart:$senderPart:$receiverPart:$previewPart';
  }

  factory RealtimeMessageChange.fromJson(dynamic value, {String? eventType}) {
    final map = asMap(value);
    return RealtimeMessageChange(
      eventType: eventType ?? stringOf(pick(map, 'eventType')) ?? 'refresh',
      changeId: stringOf(pick(map, 'changeId', 'id', 'notificationId')),
      conversationKey: stringOf(pick(map, 'conversationKey')),
      conversationKind: stringOf(pick(map, 'conversationKind')),
      messageId: pick(map, 'messageId') == null ? null : intOf(pick(map, 'messageId')),
      senderId: pick(map, 'senderId') == null ? null : intOf(pick(map, 'senderId')),
      senderCode: stringOf(pick(map, 'senderCode')),
      senderName: stringOf(pick(map, 'senderName')),
      actorId: pick(map, 'actorId') == null ? null : intOf(pick(map, 'actorId')),
      receiverId: pick(map, 'receiverId') == null ? null : intOf(pick(map, 'receiverId')),
      groupId: pick(map, 'groupId') == null ? null : intOf(pick(map, 'groupId')),
      groupName: stringOf(pick(map, 'groupName')),
      preview: stringOf(pick(map, 'preview')),
      notificationTitle: stringOf(pick(map, 'notificationTitle')),
      notificationBody: stringOf(pick(map, 'notificationBody')),
    );
  }
}

class UserReport {
  const UserReport({
    required this.id,
    required this.reporter,
    required this.reportedUser,
    required this.reason,
    this.createdAt,
    this.evidenceUrl,
  });

  final int id;
  final AppUser reporter;
  final AppUser reportedUser;
  final String reason;
  final DateTime? createdAt;
  final String? evidenceUrl;

  factory UserReport.fromJson(dynamic value) {
    final map = asMap(value);
    return UserReport(
      id: intOf(pick(map, 'id', 'Id')),
      reporter: AppUser.fromJson(pick(map, 'reporter', 'Reporter')),
      reportedUser: AppUser.fromJson(pick(map, 'reportedUser', 'ReportedUser')),
      reason: stringOf(pick(map, 'reason', 'Reason')) ?? '',
      createdAt: dateOf(pick(map, 'createdAt', 'CreatedAt')),
      evidenceUrl: stringOf(pick(map, 'evidenceUrl', 'EvidenceUrl')),
    );
  }
}

class AdminPanelData {
  const AdminPanelData({this.users = const <AppUser>[], this.reports = const <UserReport>[]});

  final List<AppUser> users;
  final List<UserReport> reports;

  factory AdminPanelData.fromJson(dynamic value) {
    final map = asMap(value);
    return AdminPanelData(
      users: asList(pick(map, 'users'), AppUser.fromJson),
      reports: asList(pick(map, 'reports'), UserReport.fromJson),
    );
  }
}
