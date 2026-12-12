/// What kind of device this is, as the device reports itself: `phone`,
/// `tablet` or `computer`.
///
/// Sent next to the operating system, because the operating system alone
/// cannot tell a tablet from a phone. Older or unknown values are kept as an
/// empty string, and the UI falls back to the operating system.
abstract final class DeviceForm {
  static const String phone = 'phone';
  static const String tablet = 'tablet';
  static const String computer = 'computer';

  static const Set<String> all = {phone, tablet, computer};

  /// [value] when it is a known form, otherwise the empty string.
  static String normalize(Object? value) => value is String && all.contains(value) ? value : '';
}
