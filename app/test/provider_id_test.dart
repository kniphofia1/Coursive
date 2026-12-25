import 'package:coursive/features/settings/provider_presets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a blank compatible endpoint takes its id from the host', () {
    expect(providerIdFromUrl('https://api.example.com/v1'), 'api.example.com');
    expect(providerIdFromUrl('http://localhost:8080/v1'), 'localhost');
    expect(providerIdFromUrl('https://192.168.1.5:1234/v1'), '192.168.1.5');
    expect(providerIdFromUrl('  https://Example.COM/v1  '), 'example.com');
    expect(providerIdFromUrl(''), '');
    expect(providerIdFromUrl('not a url'), '');
  });

  test('the derived id is one the host accepts', () {
    for (final base in [
      'https://api.example.com/v1',
      'http://localhost:8080/v1',
      'https://192.168.1.5:1234/v1',
      'https://我的.example.com/v1',
    ]) {
      final id = providerIdFromUrl(base);
      expect(providerIdPattern.hasMatch(id), isTrue, reason: '$base -> "$id"');
    }
  });

  test('an id the host would refuse is refused here first', () {
    expect(providerIdPattern.hasMatch(''), isFalse);
    expect(providerIdPattern.hasMatch('bad/id'), isFalse);
    expect(providerIdPattern.hasMatch('-leading'), isFalse);
    expect(providerIdPattern.hasMatch('has space'), isFalse);
    expect(providerIdPattern.hasMatch('ok.id_1-x'), isTrue);
  });
}
