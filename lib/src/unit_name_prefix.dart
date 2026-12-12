/// The text a stack puts before each of its systemd unit names, as
/// `UNIT_NAME_PREFIX` gives it: `intersyntactic-enspyr-` makes the runner
/// units `intersyntactic-enspyr-program-contained@suit-101.service` and
/// `intersyntactic-enspyr-program-open@suit-101.service`.
///
/// Its separator is part of it, so it ends in `-`: a prefix missing one is
/// refused rather than run into the role name. It holds only systemd's
/// unit-name characters and no `@`, which would split the template from its
/// instance. There is no empty prefix: a stack on bare names could reach
/// another stack's units.
final class UnitNamePrefix {
  const UnitNamePrefix._(this.text);

  final String text;

  static final _shape = RegExp(r'^[A-Za-z0-9:_.-]*-$');

  /// [raw] as a prefix; null unless it is one.
  static UnitNamePrefix? parse(String raw) =>
      _shape.hasMatch(raw) ? UnitNamePrefix._(raw) : null;

  @override
  bool operator ==(Object other) =>
      other is UnitNamePrefix && other.text == text;

  @override
  int get hashCode => text.hashCode;

  @override
  String toString() => text;
}
