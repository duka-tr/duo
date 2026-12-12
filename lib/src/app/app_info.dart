/// Version shown in the app and sent to other devices. A test keeps it in
/// step with `pubspec.yaml`.
const String appVersion = '1.0.0';

/// Who makes Duo, shown under About.
const String makerName = 'duka.tr';

// The only links in the app; they are opened only when the person taps them
// under About (decision D-19).

/// Address of the source code.
final Uri sourceCodeUri = Uri.parse('https://github.com/duka-tr/duo');

/// Duo's page on the maker's website.
final Uri websiteUri = Uri.parse('https://duka.tr/duo/');

/// Duo's privacy policy.
final Uri privacyPolicyUri = Uri.parse('https://duka.tr/duo/privacy/');

/// Where people write for help.
final Uri supportUri = Uri.parse('mailto:support@duka.tr');

/// [websiteUri] as shown to people.
const String websiteLabel = 'duka.tr/duo';
