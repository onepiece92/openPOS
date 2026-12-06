/// The signed-in user's tokens, as GoTrue returns them. Kept only in the
/// Keychain.
class CloudSession {
  const CloudSession({
    required this.accessToken,
    required this.refreshToken,
    required this.expiresAt,
    required this.userId,
    this.email,
    this.appleSub,
  });

  final String accessToken;
  final String refreshToken;
  final DateTime expiresAt;
  final String userId;
  final String? email;

  /// The Apple user id (`sub`) this account signed in with: from the
  /// `apple` entry of `user.identities` in GoTrue's token answer. Kept with
  /// the session so Delete account can check, on the device, that a new
  /// Apple sign-in is the same Apple ID before anything is sent.
  final String? appleSub;

  /// The `sub` of the `apple` identity in a GoTrue user object, or null.
  static String? appleSubOf(Map<String, dynamic> user) {
    for (final i in (user['identities'] as List? ?? const [])) {
      if (i is! Map || i['provider'] != 'apple') continue;
      final data = i['identity_data'];
      final sub = data is Map ? data['sub'] : null;
      if (sub is String && sub.isNotEmpty) return sub;
      final id = i['id'];
      if (id is String && id.isNotEmpty) return id;
    }
    return null;
  }

  /// From a `/auth/v1/token` response (id_token or refresh_token grant).
  factory CloudSession.fromGoTrue(Map<String, dynamic> j, DateTime now) {
    final user = Map<String, dynamic>.from((j['user'] as Map?) ?? const {});
    final at = j['expires_at'];
    final expires = at is num
        ? DateTime.fromMillisecondsSinceEpoch(at.toInt() * 1000, isUtc: true)
        : now.add(Duration(seconds: (j['expires_in'] as num? ?? 3600).toInt()));
    return CloudSession(
      accessToken: j['access_token'] as String,
      refreshToken: j['refresh_token'] as String,
      expiresAt: expires,
      userId: user['id'] as String,
      email: user['email'] as String?,
      appleSub: appleSubOf(user),
    );
  }

  Map<String, dynamic> toJson() => {
        'access_token': accessToken,
        'refresh_token': refreshToken,
        'expires_at': expiresAt.toUtc().toIso8601String(),
        'user_id': userId,
        'email': email,
        'apple_sub': appleSub,
      };

  factory CloudSession.fromJson(Map<String, dynamic> j) => CloudSession(
        accessToken: j['access_token'] as String,
        refreshToken: j['refresh_token'] as String,
        expiresAt: DateTime.parse(j['expires_at'] as String),
        userId: j['user_id'] as String,
        email: j['email'] as String?,
        appleSub: j['apple_sub'] as String?,
      );
}

/// What `my_access()` says the user may do: upload (subscribed), read
/// (lapsed: restore only, for a while) or none.
enum CloudAccess {
  upload,
  read,
  none;

  static CloudAccess parse(Object? v) => switch (v) {
        'upload' => CloudAccess.upload,
        'read' => CloudAccess.read,
        _ => CloudAccess.none,
      };

  bool get canUpload => this == CloudAccess.upload;
  bool get canRestore => this != CloudAccess.none;
}

class RemoteBackup {
  RemoteBackup({
    required this.id,
    required this.objectPath,
    required this.sizeBytes,
    required this.kind,
    required this.createdAt,
    this.deviceId,
    this.deviceName,
    this.schemaVersion,
    this.sha256,
  });
  final String id;
  final String objectPath;
  final int sizeBytes;
  final String kind; // auto | manual
  final DateTime createdAt;

  /// The install that made it (see CloudDevice), when the server knows.
  final String? deviceId;
  final String? deviceName;

  /// The Open POS database version it was made with, when the server
  /// lists it: checked before anything is downloaded.
  final int? schemaVersion;

  /// The file's SHA-256 (64 lowercase hex) as the uploading device sent
  /// it, when the server lists one: compared after a download to tell a
  /// damaged file. A corruption check only.
  final String? sha256;

  /// [userId] builds the object path when the listing leaves it out
  /// (`<user>/<id>.opcb`, as the server names every object).
  factory RemoteBackup.fromJson(Map<String, dynamic> j, {String? userId}) {
    final id = j['id'] as String;
    final sv = j['schema_version'];
    final sum = j['sha256'];
    return RemoteBackup(
      id: id,
      objectPath: (j['object_path'] as String?) ?? '$userId/$id.opcb',
      sizeBytes: (j['size_bytes'] as num).toInt(),
      kind: (j['kind'] as String?) ?? 'manual',
      createdAt: DateTime.parse(j['created_at'] as String).toLocal(),
      deviceId: j['device_id'] as String?,
      deviceName:
          (j['device_name'] as String?) ?? (j['device_label'] as String?),
      schemaVersion: sv is num ? sv.toInt() : null,
      sha256: sum is String && RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(sum)
          ? sum.toLowerCase()
          : null,
    );
  }
}

/// The account's backups and how much of its space they use.
class BackupList {
  const BackupList(this.backups,
      {this.usedBytes,
      this.quotaBytes,
      this.readOnlyUntil,
      this.hadSubscription});
  final List<RemoteBackup> backups;
  final int? usedBytes;
  final int? quotaBytes;

  /// When restore-only access ends (`read_only_until`): the server sends
  /// it only while access is `read` and it knows when the subscription
  /// lapsed. Null when missing or not an instant the app can trust.
  final DateTime? readOnlyUntil;

  /// The account has, or has had, a subscription: the server's
  /// `entitlements` list is not empty. Null when the answer has no such
  /// list (then the app says nothing either way).
  final bool? hadSubscription;

  /// `read_only_until` as an instant, or null. Only a string with its own
  /// time zone counts ("…Z" or an offset): without one the app would have
  /// to guess which instant the server meant, and could show a later one.
  static DateTime? parseReadOnlyUntil(Object? v) {
    if (v is! String) return null;
    final t = DateTime.tryParse(v);
    return t != null && t.isUtc ? t : null;
  }
}

class UploadTicket {
  UploadTicket(this.uploadId, this.objectPath);

  /// The upload session's id (it becomes the backup's id): what
  /// finish-upload and abort-upload take.
  final String uploadId;
  final String objectPath;
}

/// A subscription as the store reports it. [price] is the store's own
/// localised string; the app never hard-codes a price.
class Plan {
  Plan(
      {required this.productId,
      required this.title,
      required this.price,
      required this.yearly,
      this.handle});
  final String productId;
  final String title;
  final String price;
  final bool yearly;

  /// The store's own object, used to buy.
  final Object? handle;
}

/// A finished (or failed) store purchase. [receipt] is the StoreKit 2
/// signed transaction (JWS) the server verifies.
class PurchaseEvent {
  PurchaseEvent(this.productId, this.receipt,
      {this.error, this.renewal, this.notBought = false, this.pending = false});
  final String productId;
  final String receipt;
  final String? error;

  /// The store ended the purchase without one and without an error: the
  /// user cancelled, or it waits for someone's approval (Ask to Buy).
  /// Nothing to verify and nothing to say; the plan buttons come back.
  final bool notBought;

  /// With [notBought]: the purchase waits for someone's approval (Ask to
  /// Buy). It may still come through later, as a store update.
  final bool pending;

  /// The subscription's signed renewal info (JWS), when the store gives
  /// it; sent as the optional `renewal` field.
  final String? renewal;
}
