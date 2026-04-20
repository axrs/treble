/// An immutable set of HTTP headers.
///
/// A header name can have more than one value. The comparison of names
/// ignores letter case. Each change returns a new instance.
final class Headers {
  /// Creates a set that has no headers.
  const Headers.empty() : _entries = const [];

  const Headers._(this._entries);

  /// Creates a set from [values].
  ///
  /// If a value is an [Iterable], each element becomes one header value.
  /// Each other value becomes text with `toString`.
  factory Headers.of(Map<String, Object> values) {
    final entries = <MapEntry<String, String>>[];
    for (final MapEntry(:key, :value) in values.entries) {
      if (value is Iterable<Object?>) {
        entries.addAll(value.map((item) => MapEntry(key, '$item')));
      } else {
        entries.add(MapEntry(key, '$value'));
      }
    }
    return Headers._(List.unmodifiable(entries));
  }

  final List<MapEntry<String, String>> _entries;

  /// The name and value pairs, in the sequence that the caller added them.
  List<MapEntry<String, String>> get entries => _entries;

  /// Whether the set has no headers.
  bool get isEmpty => _entries.isEmpty;

  /// Returns all values of the header [name].
  ///
  /// The list is empty if the header is not in the set.
  List<String> values(String name) => [
    for (final entry in _entries)
      if (_same(entry.key, name)) entry.value,
  ];

  /// Returns the first value of the header [name], or `null`.
  String? first(String name) {
    for (final entry in _entries) {
      if (_same(entry.key, name)) return entry.value;
    }
    return null;
  }

  /// Whether the set has the header [name].
  bool contains(String name) => first(name) != null;

  /// Returns a copy that has one more [value] for the header [name].
  Headers add(String name, Object value) =>
      Headers._(List.unmodifiable([..._entries, MapEntry(name, '$value')]));

  /// Returns a copy in which [value] is the only value of the header [name].
  Headers set(String name, Object value) => reset(name).add(name, value);

  /// Returns a copy that does not have the header [name].
  Headers reset(String name) => Headers._(
    List.unmodifiable(_entries.where((entry) => !_same(entry.key, name))),
  );

  /// Returns a copy that also has all headers of [other].
  Headers addAll(Headers other) =>
      Headers._(List.unmodifiable([..._entries, ...other._entries]));

  /// Returns the headers as a map from each name to its values.
  ///
  /// The names are in lower case.
  Map<String, List<String>> toMap() {
    final map = <String, List<String>>{};
    for (final entry in _entries) {
      map.putIfAbsent(entry.key.toLowerCase(), () => []).add(entry.value);
    }
    return map;
  }

  static bool _same(String left, String right) =>
      left.toLowerCase() == right.toLowerCase();

  @override
  bool operator ==(Object other) {
    if (other is! Headers || other._entries.length != _entries.length) {
      return false;
    }
    for (var i = 0; i < _entries.length; i++) {
      if (!_same(_entries[i].key, other._entries[i].key) ||
          _entries[i].value != other._entries[i].value) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll(
    _entries.map((e) => Object.hash(e.key.toLowerCase(), e.value)),
  );

  @override
  String toString() =>
      _entries.map((entry) => '${entry.key}: ${entry.value}').join('\n');
}
