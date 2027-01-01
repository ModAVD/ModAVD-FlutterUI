typedef Json = Map<String, dynamic>;
Json obj(Object? value) => value is Json ? value : {};
List<Json> rows(Object? value) =>
    value is List ? value.whereType<Json>().toList() : [];
String val(dynamic value, [String fallback = '']) =>
    value == null || value == '' ? fallback : value.toString();

final _hexSecret = RegExp(r'[\da-fA-F]{64}\b');
final _proxyCredentials = RegExp(r'(https?://|socks5://)[^ /@]+@');
final _accessSecret = RegExp(
  r'(?:[?&](?:t|token|key|cdk)=|Bearer\s+)[^\s&]+',
  caseSensitive: false,
);

String safe(Object? text) {
  var value = '$text';
  if (value.length >= 64) value = value.replaceAll(_hexSecret, '[***]');
  if (value.contains('@')) value = value.replaceAll(_proxyCredentials, '***@');
  return value.replaceAll(_accessSecret, '[***]');
}
