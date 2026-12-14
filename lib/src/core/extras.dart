/// A key for a value in [Extras].
///
/// Two keys are the same key only if they are the same object. A `const`
/// key with the same type and [name] is the same object. Declare each key
/// one time, as a top-level `const`.
///
/// ```dart
/// const tenant = Extra<String>('my_app.tenant');
/// ```
final class Extra<T> {
  /// Creates a key with [name]. The name is for logs and errors only.
  const Extra(this.name);

  /// The name of the key.
  final String name;

  @override
  String toString() => 'Extra<$T>($name)';
}

/// An immutable set of values that a request carries to its wires.
///
/// A wire reads a value with [get]. The transport does not send the
/// values. Each wire that copies a request with `Request.copyWith` keeps
/// its extras.
///
/// ```dart
/// final extras = Extras.of(logMode, LogMode.never);
/// final mode = extras.get(logMode); // LogMode.never
/// ```
final class Extras {
  /// Creates a set with no values.
  const Extras.empty() : _values = const {};

  /// Creates a set with one value, [value] for [key].
  Extras.of(Extra<Object?> key, Object? value) : _values = Map.unmodifiable({key: value});

  const Extras._(this._values);

  final Map<Extra<Object?>, Object?> _values;

  /// Returns the value for [key], or `null` if the set has no value for it.
  T? get<T>(Extra<T> key) => _values[key] as T?;

  /// Whether the set has a value for [key].
  bool contains(Extra<Object?> key) => _values.containsKey(key);

  /// Whether the set has no values.
  bool get isEmpty => _values.isEmpty;

  /// The keys of the set.
  Iterable<Extra<Object?>> get keys => _values.keys;

  /// Returns a copy with [value] for [key]. It replaces the old value.
  Extras put<T>(Extra<T> key, T value) => Extras._(Map.unmodifiable({..._values, key: value}));

  /// Returns a copy without a value for [key].
  Extras remove(Extra<Object?> key) => contains(key) ? Extras._(Map.unmodifiable({..._values}..remove(key))) : this;

  /// Returns a copy with the values of [other] added. A value of [other]
  /// replaces the value of the same key.
  Extras merge(Extras other) {
    if (other.isEmpty) return this;
    if (isEmpty) return other;
    return Extras._(Map.unmodifiable({..._values, ...other._values}));
  }

  @override
  String toString() => 'Extras(${_values.entries.map((e) => '${e.key.name}: ${e.value}').join(', ')})';
}
