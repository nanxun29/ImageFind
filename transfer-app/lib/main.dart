import 'dart:async';
import 'package:flutter/material.dart';
import 'src/app.dart';
import 'src/worker.dart';

@pragma('vm:entry-point')
void backgroundTransferMain() {
  unawaited(startTransferWorker());
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const TransferApp());
}
