import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_transfer/src/transfer_progress.dart';

void main() {
  test('remaining time is phase local and hidden without a usable rate', () {
    expect(transferRemaining(100, 1000, 100), '预计剩余 10 秒');
    expect(transferRemaining(0, 120000, 1000), '预计剩余 2 分钟');
    expect(transferRemaining(0, 7200000, 1000), '预计剩余 2 小时');
    expect(transferRemaining(0, null, 100), '');
    expect(transferRemaining(0, 100, 0), '');
    expect(transferRemaining(0, 100, null), '');
    expect(transferRemaining(100, 100, 10), '');
    expect(transferRemaining(0, 100, double.infinity), '');
  });
}
