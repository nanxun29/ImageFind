import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';

part 'offline_database.g.dart';

class OfflineEntries extends Table {
  TextColumn get videoId => text()();
  TextColumn get title => text()();
  TextColumn get localPath => text()();
  TextColumn get partialPath => text().nullable()();
  IntColumn get bytesDownloaded => integer().withDefault(const Constant(0))();
  IntColumn get totalBytes => integer().nullable()();
  TextColumn get status => text().withDefault(const Constant('queued'))();
  TextColumn get error => text().nullable()();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column<Object>> get primaryKey => {videoId};
}

@DriftDatabase(tables: [OfflineEntries])
final class OfflineDatabase extends _$OfflineDatabase {
  OfflineDatabase([QueryExecutor? executor])
    : super(executor ?? driftDatabase(name: 'imagefind_offline'));

  @override
  int get schemaVersion => 1;

  Stream<List<OfflineEntry>> watchDownloads() => (select(
    offlineEntries,
  )..orderBy([(row) => OrderingTerm.desc(row.updatedAt)])).watch();

  Future<void> saveDownload(OfflineEntriesCompanion value) =>
      into(offlineEntries).insertOnConflictUpdate(value);

  Future<void> removeDownload(String videoId) => (delete(
    offlineEntries,
  )..where((row) => row.videoId.equals(videoId))).go();

  Future<OfflineEntry?> downloadFor(String videoId) => (select(
    offlineEntries,
  )..where((row) => row.videoId.equals(videoId))).getSingleOrNull();
}
