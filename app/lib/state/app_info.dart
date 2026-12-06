import '../l10n/l10n.dart';
import 'feather_ui_flags.dart';

/// Build-time app metadata.
///
/// There is no package_info plugin in the dependency set, so the version is a
/// constant kept in sync with `pubspec.yaml` (checked by tooling tests). Release builds can
/// override it with `--dart-define=DSH_APP_VERSION=1.2.0+7`.
abstract final class AppInfo {
  static const version = String.fromEnvironment('DSH_APP_VERSION', defaultValue: '1.7.0+1');

  /// "1.0.0 (1)" for display.
  static String get displayVersion {
    final parts = version.split('+');
    return parts.length == 2 ? '${parts[0]} (${parts[1]})' : version;
  }

  /// DSH Feather display name (used when [FeatherUiFlags.minimalShell] is enabled at app startup).
  static const featherName = 'DSH Feather';

  /// Upstream DSH Go display name (retained when [FeatherUiFlags.minimalShell] is false so
  /// upstream golden baselines stay byte-identical).
  static const upstreamName = 'DSH Go';

  /// The app's name as the phone shows it: launcher, Recents, notifications, system
  /// settings, the licence page. Matches `android:label` in AndroidManifest.xml.
  static String get name => FeatherUiFlags.minimalShell ? featherName : upstreamName;

  /// Tagline displayed in DSH Feather branding & attribution surfaces.
  static const tagline = 'Inspired by DeepSeek Harness';

  /// Fork repository (DSH Feather) and upstream attribution links.
  static const forkRepo = 'mjyoke1111/dsh-Go';
  static const forkRepoUrl = 'https://github.com/$forkRepo';
  static const upstreamRepo = 'ccch1mneyyy/dsh-Go';
  static const upstreamRepoUrl = 'https://github.com/$upstreamRepo';
  static const deepseekHarnessRepo = 'deepseek-ai/deepseek-harness';
  static const deepseekHarnessUrl = 'https://github.com/$deepseekHarnessRepo';
  static const licenseName = 'AGPL-3.0';
  static const licenseUrl = 'https://github.com/$forkRepo/blob/main/LICENSE';

  /// The in-app wordmark: the drawer's lockup, the welcome page and the brand mark's
  /// spoken label.
  static const wordmark = 'DSH';

  /// Required wording: the app is built on DSH but is not an official DeepSeek product.
  /// Shown on the About and licence pages.
  static String get disclaimer => appL10n.stateAppDisclaimer;

  /// The line under the brand mark (welcome page, 关于 dsh-go).
  static String get slogan => appL10n.appSlogan;

  /// The original DSH Go author and their personal profiles, not project pages.
  static const author = 'ccch1mneyyy';
  static const authorBilibiliName = 'ccchimneyyy';
  static const authorBilibiliUrl = 'https://b23.tv/9WBns6Y';
  static const authorXHandle = '@cccch1mneyyyy';
  static const authorXUrl = 'https://x.com/cccch1mneyyyy';
  static const authorGithubUrl = 'https://github.com/ccch1mneyyy';

  static const deepseekPlatform = 'https://platform.deepseek.com/api_keys';
  static const remoteConsole = 'https://dsh.r2049.cn/app';

  /// DSH Remote's upstream, credited under the DSH Remote card as its GitHub
  /// handle and name.
  static const remoteProject = 'liguobao/ds-harness-remote';
  static const remoteProjectUrl = 'https://github.com/$remoteProject';
}
