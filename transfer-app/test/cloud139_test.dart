import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_transfer/src/cloud139.dart';

void main() {
  test('139 signature matches protocol vector including Chinese paths', () {
    expect(
      Cloud139.signature(
        '{"name":"视频.mp4"}',
        '2026-10-15 12:00:00',
        '0123456789abcdef',
      ),
      '8C3FDA1F9C46AAD81B06BF5FA9E441A7',
    );
  });
  test('account authorization only goes to provider HTTPS origins', () {
    expect(
      Cloud139.providerHost(Uri.parse('https://personal-njs.yun.139.com/hcy')),
      true,
    );
    expect(
      Cloud139.providerHost(Uri.parse('https://yun.139.com.evil.example')),
      false,
    );
    expect(Cloud139.providerHost(Uri.parse('http://yun.139.com')), false);
  });
}
