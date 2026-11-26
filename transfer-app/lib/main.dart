import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'src/app.dart';
import 'src/worker.dart';

@pragma('vm:entry-point')
void backgroundTransferMain() {
  unawaited(startTransferWorker());
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(
      ['libsmb2'],
      '${await rootBundle.loadString('assets/licenses/libsmb2.txt')}\n'
      '${await rootBundle.loadString('assets/licenses/LGPL-2.1.txt')}',
    );
  });
  runApp(const TransferApp());
}
