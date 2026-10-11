// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'offline_database.dart';

// ignore_for_file: type=lint
class $OfflineEntriesTable extends OfflineEntries
    with TableInfo<$OfflineEntriesTable, OfflineEntry> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $OfflineEntriesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _videoIdMeta = const VerificationMeta(
    'videoId',
  );
  @override
  late final GeneratedColumn<String> videoId = GeneratedColumn<String>(
    'video_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _titleMeta = const VerificationMeta('title');
  @override
  late final GeneratedColumn<String> title = GeneratedColumn<String>(
    'title',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _localPathMeta = const VerificationMeta(
    'localPath',
  );
  @override
  late final GeneratedColumn<String> localPath = GeneratedColumn<String>(
    'local_path',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _partialPathMeta = const VerificationMeta(
    'partialPath',
  );
  @override
  late final GeneratedColumn<String> partialPath = GeneratedColumn<String>(
    'partial_path',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _bytesDownloadedMeta = const VerificationMeta(
    'bytesDownloaded',
  );
  @override
  late final GeneratedColumn<int> bytesDownloaded = GeneratedColumn<int>(
    'bytes_downloaded',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _totalBytesMeta = const VerificationMeta(
    'totalBytes',
  );
  @override
  late final GeneratedColumn<int> totalBytes = GeneratedColumn<int>(
    'total_bytes',
    aliasedName,
    true,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _statusMeta = const VerificationMeta('status');
  @override
  late final GeneratedColumn<String> status = GeneratedColumn<String>(
    'status',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('queued'),
  );
  static const VerificationMeta _errorMeta = const VerificationMeta('error');
  @override
  late final GeneratedColumn<String> error = GeneratedColumn<String>(
    'error',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _updatedAtMeta = const VerificationMeta(
    'updatedAt',
  );
  @override
  late final GeneratedColumn<DateTime> updatedAt = GeneratedColumn<DateTime>(
    'updated_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: false,
    defaultValue: currentDateAndTime,
  );
  @override
  List<GeneratedColumn> get $columns => [
    videoId,
    title,
    localPath,
    partialPath,
    bytesDownloaded,
    totalBytes,
    status,
    error,
    updatedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'offline_entries';
  @override
  VerificationContext validateIntegrity(
    Insertable<OfflineEntry> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('video_id')) {
      context.handle(
        _videoIdMeta,
        videoId.isAcceptableOrUnknown(data['video_id']!, _videoIdMeta),
      );
    } else if (isInserting) {
      context.missing(_videoIdMeta);
    }
    if (data.containsKey('title')) {
      context.handle(
        _titleMeta,
        title.isAcceptableOrUnknown(data['title']!, _titleMeta),
      );
    } else if (isInserting) {
      context.missing(_titleMeta);
    }
    if (data.containsKey('local_path')) {
      context.handle(
        _localPathMeta,
        localPath.isAcceptableOrUnknown(data['local_path']!, _localPathMeta),
      );
    } else if (isInserting) {
      context.missing(_localPathMeta);
    }
    if (data.containsKey('partial_path')) {
      context.handle(
        _partialPathMeta,
        partialPath.isAcceptableOrUnknown(
          data['partial_path']!,
          _partialPathMeta,
        ),
      );
    }
    if (data.containsKey('bytes_downloaded')) {
      context.handle(
        _bytesDownloadedMeta,
        bytesDownloaded.isAcceptableOrUnknown(
          data['bytes_downloaded']!,
          _bytesDownloadedMeta,
        ),
      );
    }
    if (data.containsKey('total_bytes')) {
      context.handle(
        _totalBytesMeta,
        totalBytes.isAcceptableOrUnknown(data['total_bytes']!, _totalBytesMeta),
      );
    }
    if (data.containsKey('status')) {
      context.handle(
        _statusMeta,
        status.isAcceptableOrUnknown(data['status']!, _statusMeta),
      );
    }
    if (data.containsKey('error')) {
      context.handle(
        _errorMeta,
        error.isAcceptableOrUnknown(data['error']!, _errorMeta),
      );
    }
    if (data.containsKey('updated_at')) {
      context.handle(
        _updatedAtMeta,
        updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {videoId};
  @override
  OfflineEntry map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return OfflineEntry(
      videoId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}video_id'],
      )!,
      title: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}title'],
      )!,
      localPath: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}local_path'],
      )!,
      partialPath: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}partial_path'],
      ),
      bytesDownloaded: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}bytes_downloaded'],
      )!,
      totalBytes: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}total_bytes'],
      ),
      status: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}status'],
      )!,
      error: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}error'],
      ),
      updatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}updated_at'],
      )!,
    );
  }

  @override
  $OfflineEntriesTable createAlias(String alias) {
    return $OfflineEntriesTable(attachedDatabase, alias);
  }
}

class OfflineEntry extends DataClass implements Insertable<OfflineEntry> {
  final String videoId;
  final String title;
  final String localPath;
  final String? partialPath;
  final int bytesDownloaded;
  final int? totalBytes;
  final String status;
  final String? error;
  final DateTime updatedAt;
  const OfflineEntry({
    required this.videoId,
    required this.title,
    required this.localPath,
    this.partialPath,
    required this.bytesDownloaded,
    this.totalBytes,
    required this.status,
    this.error,
    required this.updatedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['video_id'] = Variable<String>(videoId);
    map['title'] = Variable<String>(title);
    map['local_path'] = Variable<String>(localPath);
    if (!nullToAbsent || partialPath != null) {
      map['partial_path'] = Variable<String>(partialPath);
    }
    map['bytes_downloaded'] = Variable<int>(bytesDownloaded);
    if (!nullToAbsent || totalBytes != null) {
      map['total_bytes'] = Variable<int>(totalBytes);
    }
    map['status'] = Variable<String>(status);
    if (!nullToAbsent || error != null) {
      map['error'] = Variable<String>(error);
    }
    map['updated_at'] = Variable<DateTime>(updatedAt);
    return map;
  }

  OfflineEntriesCompanion toCompanion(bool nullToAbsent) {
    return OfflineEntriesCompanion(
      videoId: Value(videoId),
      title: Value(title),
      localPath: Value(localPath),
      partialPath: partialPath == null && nullToAbsent
          ? const Value.absent()
          : Value(partialPath),
      bytesDownloaded: Value(bytesDownloaded),
      totalBytes: totalBytes == null && nullToAbsent
          ? const Value.absent()
          : Value(totalBytes),
      status: Value(status),
      error: error == null && nullToAbsent
          ? const Value.absent()
          : Value(error),
      updatedAt: Value(updatedAt),
    );
  }

  factory OfflineEntry.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return OfflineEntry(
      videoId: serializer.fromJson<String>(json['videoId']),
      title: serializer.fromJson<String>(json['title']),
      localPath: serializer.fromJson<String>(json['localPath']),
      partialPath: serializer.fromJson<String?>(json['partialPath']),
      bytesDownloaded: serializer.fromJson<int>(json['bytesDownloaded']),
      totalBytes: serializer.fromJson<int?>(json['totalBytes']),
      status: serializer.fromJson<String>(json['status']),
      error: serializer.fromJson<String?>(json['error']),
      updatedAt: serializer.fromJson<DateTime>(json['updatedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'videoId': serializer.toJson<String>(videoId),
      'title': serializer.toJson<String>(title),
      'localPath': serializer.toJson<String>(localPath),
      'partialPath': serializer.toJson<String?>(partialPath),
      'bytesDownloaded': serializer.toJson<int>(bytesDownloaded),
      'totalBytes': serializer.toJson<int?>(totalBytes),
      'status': serializer.toJson<String>(status),
      'error': serializer.toJson<String?>(error),
      'updatedAt': serializer.toJson<DateTime>(updatedAt),
    };
  }

  OfflineEntry copyWith({
    String? videoId,
    String? title,
    String? localPath,
    Value<String?> partialPath = const Value.absent(),
    int? bytesDownloaded,
    Value<int?> totalBytes = const Value.absent(),
    String? status,
    Value<String?> error = const Value.absent(),
    DateTime? updatedAt,
  }) => OfflineEntry(
    videoId: videoId ?? this.videoId,
    title: title ?? this.title,
    localPath: localPath ?? this.localPath,
    partialPath: partialPath.present ? partialPath.value : this.partialPath,
    bytesDownloaded: bytesDownloaded ?? this.bytesDownloaded,
    totalBytes: totalBytes.present ? totalBytes.value : this.totalBytes,
    status: status ?? this.status,
    error: error.present ? error.value : this.error,
    updatedAt: updatedAt ?? this.updatedAt,
  );
  OfflineEntry copyWithCompanion(OfflineEntriesCompanion data) {
    return OfflineEntry(
      videoId: data.videoId.present ? data.videoId.value : this.videoId,
      title: data.title.present ? data.title.value : this.title,
      localPath: data.localPath.present ? data.localPath.value : this.localPath,
      partialPath: data.partialPath.present
          ? data.partialPath.value
          : this.partialPath,
      bytesDownloaded: data.bytesDownloaded.present
          ? data.bytesDownloaded.value
          : this.bytesDownloaded,
      totalBytes: data.totalBytes.present
          ? data.totalBytes.value
          : this.totalBytes,
      status: data.status.present ? data.status.value : this.status,
      error: data.error.present ? data.error.value : this.error,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('OfflineEntry(')
          ..write('videoId: $videoId, ')
          ..write('title: $title, ')
          ..write('localPath: $localPath, ')
          ..write('partialPath: $partialPath, ')
          ..write('bytesDownloaded: $bytesDownloaded, ')
          ..write('totalBytes: $totalBytes, ')
          ..write('status: $status, ')
          ..write('error: $error, ')
          ..write('updatedAt: $updatedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    videoId,
    title,
    localPath,
    partialPath,
    bytesDownloaded,
    totalBytes,
    status,
    error,
    updatedAt,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is OfflineEntry &&
          other.videoId == this.videoId &&
          other.title == this.title &&
          other.localPath == this.localPath &&
          other.partialPath == this.partialPath &&
          other.bytesDownloaded == this.bytesDownloaded &&
          other.totalBytes == this.totalBytes &&
          other.status == this.status &&
          other.error == this.error &&
          other.updatedAt == this.updatedAt);
}

class OfflineEntriesCompanion extends UpdateCompanion<OfflineEntry> {
  final Value<String> videoId;
  final Value<String> title;
  final Value<String> localPath;
  final Value<String?> partialPath;
  final Value<int> bytesDownloaded;
  final Value<int?> totalBytes;
  final Value<String> status;
  final Value<String?> error;
  final Value<DateTime> updatedAt;
  final Value<int> rowid;
  const OfflineEntriesCompanion({
    this.videoId = const Value.absent(),
    this.title = const Value.absent(),
    this.localPath = const Value.absent(),
    this.partialPath = const Value.absent(),
    this.bytesDownloaded = const Value.absent(),
    this.totalBytes = const Value.absent(),
    this.status = const Value.absent(),
    this.error = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  OfflineEntriesCompanion.insert({
    required String videoId,
    required String title,
    required String localPath,
    this.partialPath = const Value.absent(),
    this.bytesDownloaded = const Value.absent(),
    this.totalBytes = const Value.absent(),
    this.status = const Value.absent(),
    this.error = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : videoId = Value(videoId),
       title = Value(title),
       localPath = Value(localPath);
  static Insertable<OfflineEntry> custom({
    Expression<String>? videoId,
    Expression<String>? title,
    Expression<String>? localPath,
    Expression<String>? partialPath,
    Expression<int>? bytesDownloaded,
    Expression<int>? totalBytes,
    Expression<String>? status,
    Expression<String>? error,
    Expression<DateTime>? updatedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (videoId != null) 'video_id': videoId,
      if (title != null) 'title': title,
      if (localPath != null) 'local_path': localPath,
      if (partialPath != null) 'partial_path': partialPath,
      if (bytesDownloaded != null) 'bytes_downloaded': bytesDownloaded,
      if (totalBytes != null) 'total_bytes': totalBytes,
      if (status != null) 'status': status,
      if (error != null) 'error': error,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  OfflineEntriesCompanion copyWith({
    Value<String>? videoId,
    Value<String>? title,
    Value<String>? localPath,
    Value<String?>? partialPath,
    Value<int>? bytesDownloaded,
    Value<int?>? totalBytes,
    Value<String>? status,
    Value<String?>? error,
    Value<DateTime>? updatedAt,
    Value<int>? rowid,
  }) {
    return OfflineEntriesCompanion(
      videoId: videoId ?? this.videoId,
      title: title ?? this.title,
      localPath: localPath ?? this.localPath,
      partialPath: partialPath ?? this.partialPath,
      bytesDownloaded: bytesDownloaded ?? this.bytesDownloaded,
      totalBytes: totalBytes ?? this.totalBytes,
      status: status ?? this.status,
      error: error ?? this.error,
      updatedAt: updatedAt ?? this.updatedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (videoId.present) {
      map['video_id'] = Variable<String>(videoId.value);
    }
    if (title.present) {
      map['title'] = Variable<String>(title.value);
    }
    if (localPath.present) {
      map['local_path'] = Variable<String>(localPath.value);
    }
    if (partialPath.present) {
      map['partial_path'] = Variable<String>(partialPath.value);
    }
    if (bytesDownloaded.present) {
      map['bytes_downloaded'] = Variable<int>(bytesDownloaded.value);
    }
    if (totalBytes.present) {
      map['total_bytes'] = Variable<int>(totalBytes.value);
    }
    if (status.present) {
      map['status'] = Variable<String>(status.value);
    }
    if (error.present) {
      map['error'] = Variable<String>(error.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<DateTime>(updatedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('OfflineEntriesCompanion(')
          ..write('videoId: $videoId, ')
          ..write('title: $title, ')
          ..write('localPath: $localPath, ')
          ..write('partialPath: $partialPath, ')
          ..write('bytesDownloaded: $bytesDownloaded, ')
          ..write('totalBytes: $totalBytes, ')
          ..write('status: $status, ')
          ..write('error: $error, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $UploadEntriesTable extends UploadEntries
    with TableInfo<$UploadEntriesTable, UploadEntry> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $UploadEntriesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _keyMeta = const VerificationMeta('key');
  @override
  late final GeneratedColumn<String> key = GeneratedColumn<String>(
    'key',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _uploadIdMeta = const VerificationMeta(
    'uploadId',
  );
  @override
  late final GeneratedColumn<String> uploadId = GeneratedColumn<String>(
    'upload_id',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _sourceIdMeta = const VerificationMeta(
    'sourceId',
  );
  @override
  late final GeneratedColumn<String> sourceId = GeneratedColumn<String>(
    'source_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _filenameMeta = const VerificationMeta(
    'filename',
  );
  @override
  late final GeneratedColumn<String> filename = GeneratedColumn<String>(
    'filename',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _localPathMeta = const VerificationMeta(
    'localPath',
  );
  @override
  late final GeneratedColumn<String> localPath = GeneratedColumn<String>(
    'local_path',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _sourcePathMeta = const VerificationMeta(
    'sourcePath',
  );
  @override
  late final GeneratedColumn<String> sourcePath = GeneratedColumn<String>(
    'source_path',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _sizeBytesMeta = const VerificationMeta(
    'sizeBytes',
  );
  @override
  late final GeneratedColumn<int> sizeBytes = GeneratedColumn<int>(
    'size_bytes',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _chunkSizeMeta = const VerificationMeta(
    'chunkSize',
  );
  @override
  late final GeneratedColumn<int> chunkSize = GeneratedColumn<int>(
    'chunk_size',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _totalChunksMeta = const VerificationMeta(
    'totalChunks',
  );
  @override
  late final GeneratedColumn<int> totalChunks = GeneratedColumn<int>(
    'total_chunks',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _receivedJsonMeta = const VerificationMeta(
    'receivedJson',
  );
  @override
  late final GeneratedColumn<String> receivedJson = GeneratedColumn<String>(
    'received_json',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('[]'),
  );
  static const VerificationMeta _bytesSentMeta = const VerificationMeta(
    'bytesSent',
  );
  @override
  late final GeneratedColumn<int> bytesSent = GeneratedColumn<int>(
    'bytes_sent',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _statusMeta = const VerificationMeta('status');
  @override
  late final GeneratedColumn<String> status = GeneratedColumn<String>(
    'status',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('queued'),
  );
  static const VerificationMeta _conflictMeta = const VerificationMeta(
    'conflict',
  );
  @override
  late final GeneratedColumn<String> conflict = GeneratedColumn<String>(
    'conflict',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('rename'),
  );
  static const VerificationMeta _relativePathMeta = const VerificationMeta(
    'relativePath',
  );
  @override
  late final GeneratedColumn<String> relativePath = GeneratedColumn<String>(
    'relative_path',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _errorMeta = const VerificationMeta('error');
  @override
  late final GeneratedColumn<String> error = GeneratedColumn<String>(
    'error',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<DateTime> createdAt = GeneratedColumn<DateTime>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: false,
    defaultValue: currentDateAndTime,
  );
  static const VerificationMeta _updatedAtMeta = const VerificationMeta(
    'updatedAt',
  );
  @override
  late final GeneratedColumn<DateTime> updatedAt = GeneratedColumn<DateTime>(
    'updated_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: false,
    defaultValue: currentDateAndTime,
  );
  @override
  List<GeneratedColumn> get $columns => [
    key,
    uploadId,
    sourceId,
    filename,
    localPath,
    sourcePath,
    sizeBytes,
    chunkSize,
    totalChunks,
    receivedJson,
    bytesSent,
    status,
    conflict,
    relativePath,
    error,
    createdAt,
    updatedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'upload_entries';
  @override
  VerificationContext validateIntegrity(
    Insertable<UploadEntry> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('key')) {
      context.handle(
        _keyMeta,
        key.isAcceptableOrUnknown(data['key']!, _keyMeta),
      );
    } else if (isInserting) {
      context.missing(_keyMeta);
    }
    if (data.containsKey('upload_id')) {
      context.handle(
        _uploadIdMeta,
        uploadId.isAcceptableOrUnknown(data['upload_id']!, _uploadIdMeta),
      );
    }
    if (data.containsKey('source_id')) {
      context.handle(
        _sourceIdMeta,
        sourceId.isAcceptableOrUnknown(data['source_id']!, _sourceIdMeta),
      );
    } else if (isInserting) {
      context.missing(_sourceIdMeta);
    }
    if (data.containsKey('filename')) {
      context.handle(
        _filenameMeta,
        filename.isAcceptableOrUnknown(data['filename']!, _filenameMeta),
      );
    } else if (isInserting) {
      context.missing(_filenameMeta);
    }
    if (data.containsKey('local_path')) {
      context.handle(
        _localPathMeta,
        localPath.isAcceptableOrUnknown(data['local_path']!, _localPathMeta),
      );
    }
    if (data.containsKey('source_path')) {
      context.handle(
        _sourcePathMeta,
        sourcePath.isAcceptableOrUnknown(data['source_path']!, _sourcePathMeta),
      );
    }
    if (data.containsKey('size_bytes')) {
      context.handle(
        _sizeBytesMeta,
        sizeBytes.isAcceptableOrUnknown(data['size_bytes']!, _sizeBytesMeta),
      );
    } else if (isInserting) {
      context.missing(_sizeBytesMeta);
    }
    if (data.containsKey('chunk_size')) {
      context.handle(
        _chunkSizeMeta,
        chunkSize.isAcceptableOrUnknown(data['chunk_size']!, _chunkSizeMeta),
      );
    }
    if (data.containsKey('total_chunks')) {
      context.handle(
        _totalChunksMeta,
        totalChunks.isAcceptableOrUnknown(
          data['total_chunks']!,
          _totalChunksMeta,
        ),
      );
    }
    if (data.containsKey('received_json')) {
      context.handle(
        _receivedJsonMeta,
        receivedJson.isAcceptableOrUnknown(
          data['received_json']!,
          _receivedJsonMeta,
        ),
      );
    }
    if (data.containsKey('bytes_sent')) {
      context.handle(
        _bytesSentMeta,
        bytesSent.isAcceptableOrUnknown(data['bytes_sent']!, _bytesSentMeta),
      );
    }
    if (data.containsKey('status')) {
      context.handle(
        _statusMeta,
        status.isAcceptableOrUnknown(data['status']!, _statusMeta),
      );
    }
    if (data.containsKey('conflict')) {
      context.handle(
        _conflictMeta,
        conflict.isAcceptableOrUnknown(data['conflict']!, _conflictMeta),
      );
    }
    if (data.containsKey('relative_path')) {
      context.handle(
        _relativePathMeta,
        relativePath.isAcceptableOrUnknown(
          data['relative_path']!,
          _relativePathMeta,
        ),
      );
    }
    if (data.containsKey('error')) {
      context.handle(
        _errorMeta,
        error.isAcceptableOrUnknown(data['error']!, _errorMeta),
      );
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    }
    if (data.containsKey('updated_at')) {
      context.handle(
        _updatedAtMeta,
        updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {key};
  @override
  UploadEntry map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return UploadEntry(
      key: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}key'],
      )!,
      uploadId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}upload_id'],
      ),
      sourceId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}source_id'],
      )!,
      filename: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}filename'],
      )!,
      localPath: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}local_path'],
      )!,
      sourcePath: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}source_path'],
      )!,
      sizeBytes: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}size_bytes'],
      )!,
      chunkSize: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}chunk_size'],
      )!,
      totalChunks: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}total_chunks'],
      )!,
      receivedJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}received_json'],
      )!,
      bytesSent: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}bytes_sent'],
      )!,
      status: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}status'],
      )!,
      conflict: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}conflict'],
      )!,
      relativePath: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}relative_path'],
      )!,
      error: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}error'],
      ),
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}created_at'],
      )!,
      updatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}updated_at'],
      )!,
    );
  }

  @override
  $UploadEntriesTable createAlias(String alias) {
    return $UploadEntriesTable(attachedDatabase, alias);
  }
}

class UploadEntry extends DataClass implements Insertable<UploadEntry> {
  /// Local queue key; stable before the server has assigned an upload id.
  final String key;
  final String? uploadId;
  final String sourceId;
  final String filename;

  /// Staged payload inside the app support directory, empty until adopted.
  final String localPath;

  /// Where the picker left the selected file, so an interrupted enqueue can be
  /// adopted again after a restart instead of asking for a re-selection.
  final String sourcePath;
  final int sizeBytes;
  final int chunkSize;
  final int totalChunks;
  final String receivedJson;
  final int bytesSent;
  final String status;
  final String conflict;
  final String relativePath;
  final String? error;
  final DateTime createdAt;
  final DateTime updatedAt;
  const UploadEntry({
    required this.key,
    this.uploadId,
    required this.sourceId,
    required this.filename,
    required this.localPath,
    required this.sourcePath,
    required this.sizeBytes,
    required this.chunkSize,
    required this.totalChunks,
    required this.receivedJson,
    required this.bytesSent,
    required this.status,
    required this.conflict,
    required this.relativePath,
    this.error,
    required this.createdAt,
    required this.updatedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['key'] = Variable<String>(key);
    if (!nullToAbsent || uploadId != null) {
      map['upload_id'] = Variable<String>(uploadId);
    }
    map['source_id'] = Variable<String>(sourceId);
    map['filename'] = Variable<String>(filename);
    map['local_path'] = Variable<String>(localPath);
    map['source_path'] = Variable<String>(sourcePath);
    map['size_bytes'] = Variable<int>(sizeBytes);
    map['chunk_size'] = Variable<int>(chunkSize);
    map['total_chunks'] = Variable<int>(totalChunks);
    map['received_json'] = Variable<String>(receivedJson);
    map['bytes_sent'] = Variable<int>(bytesSent);
    map['status'] = Variable<String>(status);
    map['conflict'] = Variable<String>(conflict);
    map['relative_path'] = Variable<String>(relativePath);
    if (!nullToAbsent || error != null) {
      map['error'] = Variable<String>(error);
    }
    map['created_at'] = Variable<DateTime>(createdAt);
    map['updated_at'] = Variable<DateTime>(updatedAt);
    return map;
  }

  UploadEntriesCompanion toCompanion(bool nullToAbsent) {
    return UploadEntriesCompanion(
      key: Value(key),
      uploadId: uploadId == null && nullToAbsent
          ? const Value.absent()
          : Value(uploadId),
      sourceId: Value(sourceId),
      filename: Value(filename),
      localPath: Value(localPath),
      sourcePath: Value(sourcePath),
      sizeBytes: Value(sizeBytes),
      chunkSize: Value(chunkSize),
      totalChunks: Value(totalChunks),
      receivedJson: Value(receivedJson),
      bytesSent: Value(bytesSent),
      status: Value(status),
      conflict: Value(conflict),
      relativePath: Value(relativePath),
      error: error == null && nullToAbsent
          ? const Value.absent()
          : Value(error),
      createdAt: Value(createdAt),
      updatedAt: Value(updatedAt),
    );
  }

  factory UploadEntry.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return UploadEntry(
      key: serializer.fromJson<String>(json['key']),
      uploadId: serializer.fromJson<String?>(json['uploadId']),
      sourceId: serializer.fromJson<String>(json['sourceId']),
      filename: serializer.fromJson<String>(json['filename']),
      localPath: serializer.fromJson<String>(json['localPath']),
      sourcePath: serializer.fromJson<String>(json['sourcePath']),
      sizeBytes: serializer.fromJson<int>(json['sizeBytes']),
      chunkSize: serializer.fromJson<int>(json['chunkSize']),
      totalChunks: serializer.fromJson<int>(json['totalChunks']),
      receivedJson: serializer.fromJson<String>(json['receivedJson']),
      bytesSent: serializer.fromJson<int>(json['bytesSent']),
      status: serializer.fromJson<String>(json['status']),
      conflict: serializer.fromJson<String>(json['conflict']),
      relativePath: serializer.fromJson<String>(json['relativePath']),
      error: serializer.fromJson<String?>(json['error']),
      createdAt: serializer.fromJson<DateTime>(json['createdAt']),
      updatedAt: serializer.fromJson<DateTime>(json['updatedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'key': serializer.toJson<String>(key),
      'uploadId': serializer.toJson<String?>(uploadId),
      'sourceId': serializer.toJson<String>(sourceId),
      'filename': serializer.toJson<String>(filename),
      'localPath': serializer.toJson<String>(localPath),
      'sourcePath': serializer.toJson<String>(sourcePath),
      'sizeBytes': serializer.toJson<int>(sizeBytes),
      'chunkSize': serializer.toJson<int>(chunkSize),
      'totalChunks': serializer.toJson<int>(totalChunks),
      'receivedJson': serializer.toJson<String>(receivedJson),
      'bytesSent': serializer.toJson<int>(bytesSent),
      'status': serializer.toJson<String>(status),
      'conflict': serializer.toJson<String>(conflict),
      'relativePath': serializer.toJson<String>(relativePath),
      'error': serializer.toJson<String?>(error),
      'createdAt': serializer.toJson<DateTime>(createdAt),
      'updatedAt': serializer.toJson<DateTime>(updatedAt),
    };
  }

  UploadEntry copyWith({
    String? key,
    Value<String?> uploadId = const Value.absent(),
    String? sourceId,
    String? filename,
    String? localPath,
    String? sourcePath,
    int? sizeBytes,
    int? chunkSize,
    int? totalChunks,
    String? receivedJson,
    int? bytesSent,
    String? status,
    String? conflict,
    String? relativePath,
    Value<String?> error = const Value.absent(),
    DateTime? createdAt,
    DateTime? updatedAt,
  }) => UploadEntry(
    key: key ?? this.key,
    uploadId: uploadId.present ? uploadId.value : this.uploadId,
    sourceId: sourceId ?? this.sourceId,
    filename: filename ?? this.filename,
    localPath: localPath ?? this.localPath,
    sourcePath: sourcePath ?? this.sourcePath,
    sizeBytes: sizeBytes ?? this.sizeBytes,
    chunkSize: chunkSize ?? this.chunkSize,
    totalChunks: totalChunks ?? this.totalChunks,
    receivedJson: receivedJson ?? this.receivedJson,
    bytesSent: bytesSent ?? this.bytesSent,
    status: status ?? this.status,
    conflict: conflict ?? this.conflict,
    relativePath: relativePath ?? this.relativePath,
    error: error.present ? error.value : this.error,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
  );
  UploadEntry copyWithCompanion(UploadEntriesCompanion data) {
    return UploadEntry(
      key: data.key.present ? data.key.value : this.key,
      uploadId: data.uploadId.present ? data.uploadId.value : this.uploadId,
      sourceId: data.sourceId.present ? data.sourceId.value : this.sourceId,
      filename: data.filename.present ? data.filename.value : this.filename,
      localPath: data.localPath.present ? data.localPath.value : this.localPath,
      sourcePath: data.sourcePath.present
          ? data.sourcePath.value
          : this.sourcePath,
      sizeBytes: data.sizeBytes.present ? data.sizeBytes.value : this.sizeBytes,
      chunkSize: data.chunkSize.present ? data.chunkSize.value : this.chunkSize,
      totalChunks: data.totalChunks.present
          ? data.totalChunks.value
          : this.totalChunks,
      receivedJson: data.receivedJson.present
          ? data.receivedJson.value
          : this.receivedJson,
      bytesSent: data.bytesSent.present ? data.bytesSent.value : this.bytesSent,
      status: data.status.present ? data.status.value : this.status,
      conflict: data.conflict.present ? data.conflict.value : this.conflict,
      relativePath: data.relativePath.present
          ? data.relativePath.value
          : this.relativePath,
      error: data.error.present ? data.error.value : this.error,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('UploadEntry(')
          ..write('key: $key, ')
          ..write('uploadId: $uploadId, ')
          ..write('sourceId: $sourceId, ')
          ..write('filename: $filename, ')
          ..write('localPath: $localPath, ')
          ..write('sourcePath: $sourcePath, ')
          ..write('sizeBytes: $sizeBytes, ')
          ..write('chunkSize: $chunkSize, ')
          ..write('totalChunks: $totalChunks, ')
          ..write('receivedJson: $receivedJson, ')
          ..write('bytesSent: $bytesSent, ')
          ..write('status: $status, ')
          ..write('conflict: $conflict, ')
          ..write('relativePath: $relativePath, ')
          ..write('error: $error, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    key,
    uploadId,
    sourceId,
    filename,
    localPath,
    sourcePath,
    sizeBytes,
    chunkSize,
    totalChunks,
    receivedJson,
    bytesSent,
    status,
    conflict,
    relativePath,
    error,
    createdAt,
    updatedAt,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is UploadEntry &&
          other.key == this.key &&
          other.uploadId == this.uploadId &&
          other.sourceId == this.sourceId &&
          other.filename == this.filename &&
          other.localPath == this.localPath &&
          other.sourcePath == this.sourcePath &&
          other.sizeBytes == this.sizeBytes &&
          other.chunkSize == this.chunkSize &&
          other.totalChunks == this.totalChunks &&
          other.receivedJson == this.receivedJson &&
          other.bytesSent == this.bytesSent &&
          other.status == this.status &&
          other.conflict == this.conflict &&
          other.relativePath == this.relativePath &&
          other.error == this.error &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt);
}

class UploadEntriesCompanion extends UpdateCompanion<UploadEntry> {
  final Value<String> key;
  final Value<String?> uploadId;
  final Value<String> sourceId;
  final Value<String> filename;
  final Value<String> localPath;
  final Value<String> sourcePath;
  final Value<int> sizeBytes;
  final Value<int> chunkSize;
  final Value<int> totalChunks;
  final Value<String> receivedJson;
  final Value<int> bytesSent;
  final Value<String> status;
  final Value<String> conflict;
  final Value<String> relativePath;
  final Value<String?> error;
  final Value<DateTime> createdAt;
  final Value<DateTime> updatedAt;
  final Value<int> rowid;
  const UploadEntriesCompanion({
    this.key = const Value.absent(),
    this.uploadId = const Value.absent(),
    this.sourceId = const Value.absent(),
    this.filename = const Value.absent(),
    this.localPath = const Value.absent(),
    this.sourcePath = const Value.absent(),
    this.sizeBytes = const Value.absent(),
    this.chunkSize = const Value.absent(),
    this.totalChunks = const Value.absent(),
    this.receivedJson = const Value.absent(),
    this.bytesSent = const Value.absent(),
    this.status = const Value.absent(),
    this.conflict = const Value.absent(),
    this.relativePath = const Value.absent(),
    this.error = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  UploadEntriesCompanion.insert({
    required String key,
    this.uploadId = const Value.absent(),
    required String sourceId,
    required String filename,
    this.localPath = const Value.absent(),
    this.sourcePath = const Value.absent(),
    required int sizeBytes,
    this.chunkSize = const Value.absent(),
    this.totalChunks = const Value.absent(),
    this.receivedJson = const Value.absent(),
    this.bytesSent = const Value.absent(),
    this.status = const Value.absent(),
    this.conflict = const Value.absent(),
    this.relativePath = const Value.absent(),
    this.error = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : key = Value(key),
       sourceId = Value(sourceId),
       filename = Value(filename),
       sizeBytes = Value(sizeBytes);
  static Insertable<UploadEntry> custom({
    Expression<String>? key,
    Expression<String>? uploadId,
    Expression<String>? sourceId,
    Expression<String>? filename,
    Expression<String>? localPath,
    Expression<String>? sourcePath,
    Expression<int>? sizeBytes,
    Expression<int>? chunkSize,
    Expression<int>? totalChunks,
    Expression<String>? receivedJson,
    Expression<int>? bytesSent,
    Expression<String>? status,
    Expression<String>? conflict,
    Expression<String>? relativePath,
    Expression<String>? error,
    Expression<DateTime>? createdAt,
    Expression<DateTime>? updatedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (key != null) 'key': key,
      if (uploadId != null) 'upload_id': uploadId,
      if (sourceId != null) 'source_id': sourceId,
      if (filename != null) 'filename': filename,
      if (localPath != null) 'local_path': localPath,
      if (sourcePath != null) 'source_path': sourcePath,
      if (sizeBytes != null) 'size_bytes': sizeBytes,
      if (chunkSize != null) 'chunk_size': chunkSize,
      if (totalChunks != null) 'total_chunks': totalChunks,
      if (receivedJson != null) 'received_json': receivedJson,
      if (bytesSent != null) 'bytes_sent': bytesSent,
      if (status != null) 'status': status,
      if (conflict != null) 'conflict': conflict,
      if (relativePath != null) 'relative_path': relativePath,
      if (error != null) 'error': error,
      if (createdAt != null) 'created_at': createdAt,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  UploadEntriesCompanion copyWith({
    Value<String>? key,
    Value<String?>? uploadId,
    Value<String>? sourceId,
    Value<String>? filename,
    Value<String>? localPath,
    Value<String>? sourcePath,
    Value<int>? sizeBytes,
    Value<int>? chunkSize,
    Value<int>? totalChunks,
    Value<String>? receivedJson,
    Value<int>? bytesSent,
    Value<String>? status,
    Value<String>? conflict,
    Value<String>? relativePath,
    Value<String?>? error,
    Value<DateTime>? createdAt,
    Value<DateTime>? updatedAt,
    Value<int>? rowid,
  }) {
    return UploadEntriesCompanion(
      key: key ?? this.key,
      uploadId: uploadId ?? this.uploadId,
      sourceId: sourceId ?? this.sourceId,
      filename: filename ?? this.filename,
      localPath: localPath ?? this.localPath,
      sourcePath: sourcePath ?? this.sourcePath,
      sizeBytes: sizeBytes ?? this.sizeBytes,
      chunkSize: chunkSize ?? this.chunkSize,
      totalChunks: totalChunks ?? this.totalChunks,
      receivedJson: receivedJson ?? this.receivedJson,
      bytesSent: bytesSent ?? this.bytesSent,
      status: status ?? this.status,
      conflict: conflict ?? this.conflict,
      relativePath: relativePath ?? this.relativePath,
      error: error ?? this.error,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (key.present) {
      map['key'] = Variable<String>(key.value);
    }
    if (uploadId.present) {
      map['upload_id'] = Variable<String>(uploadId.value);
    }
    if (sourceId.present) {
      map['source_id'] = Variable<String>(sourceId.value);
    }
    if (filename.present) {
      map['filename'] = Variable<String>(filename.value);
    }
    if (localPath.present) {
      map['local_path'] = Variable<String>(localPath.value);
    }
    if (sourcePath.present) {
      map['source_path'] = Variable<String>(sourcePath.value);
    }
    if (sizeBytes.present) {
      map['size_bytes'] = Variable<int>(sizeBytes.value);
    }
    if (chunkSize.present) {
      map['chunk_size'] = Variable<int>(chunkSize.value);
    }
    if (totalChunks.present) {
      map['total_chunks'] = Variable<int>(totalChunks.value);
    }
    if (receivedJson.present) {
      map['received_json'] = Variable<String>(receivedJson.value);
    }
    if (bytesSent.present) {
      map['bytes_sent'] = Variable<int>(bytesSent.value);
    }
    if (status.present) {
      map['status'] = Variable<String>(status.value);
    }
    if (conflict.present) {
      map['conflict'] = Variable<String>(conflict.value);
    }
    if (relativePath.present) {
      map['relative_path'] = Variable<String>(relativePath.value);
    }
    if (error.present) {
      map['error'] = Variable<String>(error.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<DateTime>(createdAt.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<DateTime>(updatedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('UploadEntriesCompanion(')
          ..write('key: $key, ')
          ..write('uploadId: $uploadId, ')
          ..write('sourceId: $sourceId, ')
          ..write('filename: $filename, ')
          ..write('localPath: $localPath, ')
          ..write('sourcePath: $sourcePath, ')
          ..write('sizeBytes: $sizeBytes, ')
          ..write('chunkSize: $chunkSize, ')
          ..write('totalChunks: $totalChunks, ')
          ..write('receivedJson: $receivedJson, ')
          ..write('bytesSent: $bytesSent, ')
          ..write('status: $status, ')
          ..write('conflict: $conflict, ')
          ..write('relativePath: $relativePath, ')
          ..write('error: $error, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

abstract class _$OfflineDatabase extends GeneratedDatabase {
  _$OfflineDatabase(QueryExecutor e) : super(e);
  $OfflineDatabaseManager get managers => $OfflineDatabaseManager(this);
  late final $OfflineEntriesTable offlineEntries = $OfflineEntriesTable(this);
  late final $UploadEntriesTable uploadEntries = $UploadEntriesTable(this);
  @override
  Iterable<TableInfo<Table, Object?>> get allTables =>
      allSchemaEntities.whereType<TableInfo<Table, Object?>>();
  @override
  List<DatabaseSchemaEntity> get allSchemaEntities => [
    offlineEntries,
    uploadEntries,
  ];
}

typedef $$OfflineEntriesTableCreateCompanionBuilder =
    OfflineEntriesCompanion Function({
      required String videoId,
      required String title,
      required String localPath,
      Value<String?> partialPath,
      Value<int> bytesDownloaded,
      Value<int?> totalBytes,
      Value<String> status,
      Value<String?> error,
      Value<DateTime> updatedAt,
      Value<int> rowid,
    });
typedef $$OfflineEntriesTableUpdateCompanionBuilder =
    OfflineEntriesCompanion Function({
      Value<String> videoId,
      Value<String> title,
      Value<String> localPath,
      Value<String?> partialPath,
      Value<int> bytesDownloaded,
      Value<int?> totalBytes,
      Value<String> status,
      Value<String?> error,
      Value<DateTime> updatedAt,
      Value<int> rowid,
    });

class $$OfflineEntriesTableFilterComposer
    extends Composer<_$OfflineDatabase, $OfflineEntriesTable> {
  $$OfflineEntriesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get videoId => $composableBuilder(
    column: $table.videoId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get title => $composableBuilder(
    column: $table.title,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get localPath => $composableBuilder(
    column: $table.localPath,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get partialPath => $composableBuilder(
    column: $table.partialPath,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get bytesDownloaded => $composableBuilder(
    column: $table.bytesDownloaded,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get totalBytes => $composableBuilder(
    column: $table.totalBytes,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get status => $composableBuilder(
    column: $table.status,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get error => $composableBuilder(
    column: $table.error,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnFilters(column),
  );
}

class $$OfflineEntriesTableOrderingComposer
    extends Composer<_$OfflineDatabase, $OfflineEntriesTable> {
  $$OfflineEntriesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get videoId => $composableBuilder(
    column: $table.videoId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get title => $composableBuilder(
    column: $table.title,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get localPath => $composableBuilder(
    column: $table.localPath,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get partialPath => $composableBuilder(
    column: $table.partialPath,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get bytesDownloaded => $composableBuilder(
    column: $table.bytesDownloaded,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get totalBytes => $composableBuilder(
    column: $table.totalBytes,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get status => $composableBuilder(
    column: $table.status,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get error => $composableBuilder(
    column: $table.error,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$OfflineEntriesTableAnnotationComposer
    extends Composer<_$OfflineDatabase, $OfflineEntriesTable> {
  $$OfflineEntriesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get videoId =>
      $composableBuilder(column: $table.videoId, builder: (column) => column);

  GeneratedColumn<String> get title =>
      $composableBuilder(column: $table.title, builder: (column) => column);

  GeneratedColumn<String> get localPath =>
      $composableBuilder(column: $table.localPath, builder: (column) => column);

  GeneratedColumn<String> get partialPath => $composableBuilder(
    column: $table.partialPath,
    builder: (column) => column,
  );

  GeneratedColumn<int> get bytesDownloaded => $composableBuilder(
    column: $table.bytesDownloaded,
    builder: (column) => column,
  );

  GeneratedColumn<int> get totalBytes => $composableBuilder(
    column: $table.totalBytes,
    builder: (column) => column,
  );

  GeneratedColumn<String> get status =>
      $composableBuilder(column: $table.status, builder: (column) => column);

  GeneratedColumn<String> get error =>
      $composableBuilder(column: $table.error, builder: (column) => column);

  GeneratedColumn<DateTime> get updatedAt =>
      $composableBuilder(column: $table.updatedAt, builder: (column) => column);
}

class $$OfflineEntriesTableTableManager
    extends
        RootTableManager<
          _$OfflineDatabase,
          $OfflineEntriesTable,
          OfflineEntry,
          $$OfflineEntriesTableFilterComposer,
          $$OfflineEntriesTableOrderingComposer,
          $$OfflineEntriesTableAnnotationComposer,
          $$OfflineEntriesTableCreateCompanionBuilder,
          $$OfflineEntriesTableUpdateCompanionBuilder,
          (
            OfflineEntry,
            BaseReferences<
              _$OfflineDatabase,
              $OfflineEntriesTable,
              OfflineEntry
            >,
          ),
          OfflineEntry,
          PrefetchHooks Function()
        > {
  $$OfflineEntriesTableTableManager(
    _$OfflineDatabase db,
    $OfflineEntriesTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$OfflineEntriesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$OfflineEntriesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$OfflineEntriesTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<String> videoId = const Value.absent(),
                Value<String> title = const Value.absent(),
                Value<String> localPath = const Value.absent(),
                Value<String?> partialPath = const Value.absent(),
                Value<int> bytesDownloaded = const Value.absent(),
                Value<int?> totalBytes = const Value.absent(),
                Value<String> status = const Value.absent(),
                Value<String?> error = const Value.absent(),
                Value<DateTime> updatedAt = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => OfflineEntriesCompanion(
                videoId: videoId,
                title: title,
                localPath: localPath,
                partialPath: partialPath,
                bytesDownloaded: bytesDownloaded,
                totalBytes: totalBytes,
                status: status,
                error: error,
                updatedAt: updatedAt,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String videoId,
                required String title,
                required String localPath,
                Value<String?> partialPath = const Value.absent(),
                Value<int> bytesDownloaded = const Value.absent(),
                Value<int?> totalBytes = const Value.absent(),
                Value<String> status = const Value.absent(),
                Value<String?> error = const Value.absent(),
                Value<DateTime> updatedAt = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => OfflineEntriesCompanion.insert(
                videoId: videoId,
                title: title,
                localPath: localPath,
                partialPath: partialPath,
                bytesDownloaded: bytesDownloaded,
                totalBytes: totalBytes,
                status: status,
                error: error,
                updatedAt: updatedAt,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$OfflineEntriesTableProcessedTableManager =
    ProcessedTableManager<
      _$OfflineDatabase,
      $OfflineEntriesTable,
      OfflineEntry,
      $$OfflineEntriesTableFilterComposer,
      $$OfflineEntriesTableOrderingComposer,
      $$OfflineEntriesTableAnnotationComposer,
      $$OfflineEntriesTableCreateCompanionBuilder,
      $$OfflineEntriesTableUpdateCompanionBuilder,
      (
        OfflineEntry,
        BaseReferences<_$OfflineDatabase, $OfflineEntriesTable, OfflineEntry>,
      ),
      OfflineEntry,
      PrefetchHooks Function()
    >;
typedef $$UploadEntriesTableCreateCompanionBuilder =
    UploadEntriesCompanion Function({
      required String key,
      Value<String?> uploadId,
      required String sourceId,
      required String filename,
      Value<String> localPath,
      Value<String> sourcePath,
      required int sizeBytes,
      Value<int> chunkSize,
      Value<int> totalChunks,
      Value<String> receivedJson,
      Value<int> bytesSent,
      Value<String> status,
      Value<String> conflict,
      Value<String> relativePath,
      Value<String?> error,
      Value<DateTime> createdAt,
      Value<DateTime> updatedAt,
      Value<int> rowid,
    });
typedef $$UploadEntriesTableUpdateCompanionBuilder =
    UploadEntriesCompanion Function({
      Value<String> key,
      Value<String?> uploadId,
      Value<String> sourceId,
      Value<String> filename,
      Value<String> localPath,
      Value<String> sourcePath,
      Value<int> sizeBytes,
      Value<int> chunkSize,
      Value<int> totalChunks,
      Value<String> receivedJson,
      Value<int> bytesSent,
      Value<String> status,
      Value<String> conflict,
      Value<String> relativePath,
      Value<String?> error,
      Value<DateTime> createdAt,
      Value<DateTime> updatedAt,
      Value<int> rowid,
    });

class $$UploadEntriesTableFilterComposer
    extends Composer<_$OfflineDatabase, $UploadEntriesTable> {
  $$UploadEntriesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get key => $composableBuilder(
    column: $table.key,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get uploadId => $composableBuilder(
    column: $table.uploadId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get sourceId => $composableBuilder(
    column: $table.sourceId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get filename => $composableBuilder(
    column: $table.filename,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get localPath => $composableBuilder(
    column: $table.localPath,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get sourcePath => $composableBuilder(
    column: $table.sourcePath,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get sizeBytes => $composableBuilder(
    column: $table.sizeBytes,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get chunkSize => $composableBuilder(
    column: $table.chunkSize,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get totalChunks => $composableBuilder(
    column: $table.totalChunks,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get receivedJson => $composableBuilder(
    column: $table.receivedJson,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get bytesSent => $composableBuilder(
    column: $table.bytesSent,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get status => $composableBuilder(
    column: $table.status,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get conflict => $composableBuilder(
    column: $table.conflict,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get relativePath => $composableBuilder(
    column: $table.relativePath,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get error => $composableBuilder(
    column: $table.error,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnFilters(column),
  );
}

class $$UploadEntriesTableOrderingComposer
    extends Composer<_$OfflineDatabase, $UploadEntriesTable> {
  $$UploadEntriesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get key => $composableBuilder(
    column: $table.key,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get uploadId => $composableBuilder(
    column: $table.uploadId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get sourceId => $composableBuilder(
    column: $table.sourceId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get filename => $composableBuilder(
    column: $table.filename,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get localPath => $composableBuilder(
    column: $table.localPath,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get sourcePath => $composableBuilder(
    column: $table.sourcePath,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get sizeBytes => $composableBuilder(
    column: $table.sizeBytes,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get chunkSize => $composableBuilder(
    column: $table.chunkSize,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get totalChunks => $composableBuilder(
    column: $table.totalChunks,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get receivedJson => $composableBuilder(
    column: $table.receivedJson,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get bytesSent => $composableBuilder(
    column: $table.bytesSent,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get status => $composableBuilder(
    column: $table.status,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get conflict => $composableBuilder(
    column: $table.conflict,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get relativePath => $composableBuilder(
    column: $table.relativePath,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get error => $composableBuilder(
    column: $table.error,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$UploadEntriesTableAnnotationComposer
    extends Composer<_$OfflineDatabase, $UploadEntriesTable> {
  $$UploadEntriesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get key =>
      $composableBuilder(column: $table.key, builder: (column) => column);

  GeneratedColumn<String> get uploadId =>
      $composableBuilder(column: $table.uploadId, builder: (column) => column);

  GeneratedColumn<String> get sourceId =>
      $composableBuilder(column: $table.sourceId, builder: (column) => column);

  GeneratedColumn<String> get filename =>
      $composableBuilder(column: $table.filename, builder: (column) => column);

  GeneratedColumn<String> get localPath =>
      $composableBuilder(column: $table.localPath, builder: (column) => column);

  GeneratedColumn<String> get sourcePath => $composableBuilder(
    column: $table.sourcePath,
    builder: (column) => column,
  );

  GeneratedColumn<int> get sizeBytes =>
      $composableBuilder(column: $table.sizeBytes, builder: (column) => column);

  GeneratedColumn<int> get chunkSize =>
      $composableBuilder(column: $table.chunkSize, builder: (column) => column);

  GeneratedColumn<int> get totalChunks => $composableBuilder(
    column: $table.totalChunks,
    builder: (column) => column,
  );

  GeneratedColumn<String> get receivedJson => $composableBuilder(
    column: $table.receivedJson,
    builder: (column) => column,
  );

  GeneratedColumn<int> get bytesSent =>
      $composableBuilder(column: $table.bytesSent, builder: (column) => column);

  GeneratedColumn<String> get status =>
      $composableBuilder(column: $table.status, builder: (column) => column);

  GeneratedColumn<String> get conflict =>
      $composableBuilder(column: $table.conflict, builder: (column) => column);

  GeneratedColumn<String> get relativePath => $composableBuilder(
    column: $table.relativePath,
    builder: (column) => column,
  );

  GeneratedColumn<String> get error =>
      $composableBuilder(column: $table.error, builder: (column) => column);

  GeneratedColumn<DateTime> get createdAt =>
      $composableBuilder(column: $table.createdAt, builder: (column) => column);

  GeneratedColumn<DateTime> get updatedAt =>
      $composableBuilder(column: $table.updatedAt, builder: (column) => column);
}

class $$UploadEntriesTableTableManager
    extends
        RootTableManager<
          _$OfflineDatabase,
          $UploadEntriesTable,
          UploadEntry,
          $$UploadEntriesTableFilterComposer,
          $$UploadEntriesTableOrderingComposer,
          $$UploadEntriesTableAnnotationComposer,
          $$UploadEntriesTableCreateCompanionBuilder,
          $$UploadEntriesTableUpdateCompanionBuilder,
          (
            UploadEntry,
            BaseReferences<_$OfflineDatabase, $UploadEntriesTable, UploadEntry>,
          ),
          UploadEntry,
          PrefetchHooks Function()
        > {
  $$UploadEntriesTableTableManager(
    _$OfflineDatabase db,
    $UploadEntriesTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$UploadEntriesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$UploadEntriesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$UploadEntriesTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<String> key = const Value.absent(),
                Value<String?> uploadId = const Value.absent(),
                Value<String> sourceId = const Value.absent(),
                Value<String> filename = const Value.absent(),
                Value<String> localPath = const Value.absent(),
                Value<String> sourcePath = const Value.absent(),
                Value<int> sizeBytes = const Value.absent(),
                Value<int> chunkSize = const Value.absent(),
                Value<int> totalChunks = const Value.absent(),
                Value<String> receivedJson = const Value.absent(),
                Value<int> bytesSent = const Value.absent(),
                Value<String> status = const Value.absent(),
                Value<String> conflict = const Value.absent(),
                Value<String> relativePath = const Value.absent(),
                Value<String?> error = const Value.absent(),
                Value<DateTime> createdAt = const Value.absent(),
                Value<DateTime> updatedAt = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => UploadEntriesCompanion(
                key: key,
                uploadId: uploadId,
                sourceId: sourceId,
                filename: filename,
                localPath: localPath,
                sourcePath: sourcePath,
                sizeBytes: sizeBytes,
                chunkSize: chunkSize,
                totalChunks: totalChunks,
                receivedJson: receivedJson,
                bytesSent: bytesSent,
                status: status,
                conflict: conflict,
                relativePath: relativePath,
                error: error,
                createdAt: createdAt,
                updatedAt: updatedAt,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String key,
                Value<String?> uploadId = const Value.absent(),
                required String sourceId,
                required String filename,
                Value<String> localPath = const Value.absent(),
                Value<String> sourcePath = const Value.absent(),
                required int sizeBytes,
                Value<int> chunkSize = const Value.absent(),
                Value<int> totalChunks = const Value.absent(),
                Value<String> receivedJson = const Value.absent(),
                Value<int> bytesSent = const Value.absent(),
                Value<String> status = const Value.absent(),
                Value<String> conflict = const Value.absent(),
                Value<String> relativePath = const Value.absent(),
                Value<String?> error = const Value.absent(),
                Value<DateTime> createdAt = const Value.absent(),
                Value<DateTime> updatedAt = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => UploadEntriesCompanion.insert(
                key: key,
                uploadId: uploadId,
                sourceId: sourceId,
                filename: filename,
                localPath: localPath,
                sourcePath: sourcePath,
                sizeBytes: sizeBytes,
                chunkSize: chunkSize,
                totalChunks: totalChunks,
                receivedJson: receivedJson,
                bytesSent: bytesSent,
                status: status,
                conflict: conflict,
                relativePath: relativePath,
                error: error,
                createdAt: createdAt,
                updatedAt: updatedAt,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$UploadEntriesTableProcessedTableManager =
    ProcessedTableManager<
      _$OfflineDatabase,
      $UploadEntriesTable,
      UploadEntry,
      $$UploadEntriesTableFilterComposer,
      $$UploadEntriesTableOrderingComposer,
      $$UploadEntriesTableAnnotationComposer,
      $$UploadEntriesTableCreateCompanionBuilder,
      $$UploadEntriesTableUpdateCompanionBuilder,
      (
        UploadEntry,
        BaseReferences<_$OfflineDatabase, $UploadEntriesTable, UploadEntry>,
      ),
      UploadEntry,
      PrefetchHooks Function()
    >;

class $OfflineDatabaseManager {
  final _$OfflineDatabase _db;
  $OfflineDatabaseManager(this._db);
  $$OfflineEntriesTableTableManager get offlineEntries =>
      $$OfflineEntriesTableTableManager(_db, _db.offlineEntries);
  $$UploadEntriesTableTableManager get uploadEntries =>
      $$UploadEntriesTableTableManager(_db, _db.uploadEntries);
}
