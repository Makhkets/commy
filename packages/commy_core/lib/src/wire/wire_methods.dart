/// Method names accepted on the `WireChannels.method` channel.
///
/// Seven for the tunnel, and no more: the tunnel protocol is closed. Adding
/// one means editing the Kotlin side, this list and `docs/wire-protocol.md` in
/// the same pull request.
///
/// [openVpnSettings], [setStartOnBoot], [setLocale], [appLocale],
/// [installedApps],
/// [deviceInfo], [probeOutbounds] and [ping] are not tunnel commands, and they
/// are counted separately for that reason — see their own notes below.
abstract final class WireMethods {
  /// Brings the tunnel up. Argument: the configuration JSON, as a string.
  static const String start = 'start';

  /// Takes the tunnel down. No argument. Idempotent.
  static const String stop = 'stop';

  /// Restarts the core with a new configuration, keeping the TUN device.
  static const String reload = 'reload';

  /// Points a group at one of its members. Argument: `{group, tag}`.
  static const String select = 'select';

  /// Ends a matching connection. Argument: `{id, start}`. Returns a bool.
  static const String closeConnection = 'closeConnection';

  /// Checks the staged rule set. Argument: a tag. Returns a bool.
  static const String checkRuleSet = 'checkRuleSet';

  /// Measures one outbound. Argument: `{tag, url, timeoutMs, group}`.
  static const String urlTest = 'urlTest';

  /// Lists the outbound groups the running core knows about.
  static const String proxies = 'proxies';

  /// Reports the sing-box version string. Not part of the domain port.
  static const String version = 'version';

  /// Asks the OS whether the selected local TCP port can be bound.
  static const String canSharePort = 'canSharePort';

  /// Opens the system VPN settings screen. No argument, no result.
  ///
  /// Not a tunnel command. It exists because the only kill switch on Android
  /// that actually holds is the system one — "Always-on VPN" together with
  /// "Block connections without VPN" — and an app cannot promise that itself:
  /// once the process is killed there is nothing left to block with. So the
  /// app names the guarantee, says who provides it, and offers to open it.
  static const String openVpnSettings = 'openVpnSettings';

  /// Lists the apps the user can pick between for per-app routing.
  ///
  /// No argument. The result is a JSON array of
  /// `{package, label, isSystem}`, as a string.
  ///
  /// Not a tunnel command either, and not one every platform can answer: only
  /// Android routes by application. No icons in the payload — a few hundred
  /// bitmaps over a method channel to draw a list that scrolls past them is
  /// not a trade worth making.
  static const String installedApps = 'installedApps';

  /// What the device calls itself: `{os, osVersion, model}`, as a string.
  ///
  /// No argument. Not a tunnel command, and it exists so that a dependency
  /// does not: panels that limit devices per subscription list them by
  /// `x-device-os`, `x-ver-os` and `x-device-model`, and `dart:io` answers
  /// none of the three honestly — a kernel build string where a panel wants
  /// `16`, and no notion of a model at all. `device_info_plus` would bring
  /// native code along for three strings (CLAUDE.md §7, point 2).
  static const String deviceInfo = 'deviceInfo';

  /// Turns the boot receiver on or off. Argument: a bare `bool`. No result.
  ///
  /// Not a tunnel command either. "Connect on boot" is a stored setting on
  /// the Dart side and a manifest component on the Kotlin side, and the two
  /// have to agree: a receiver enabled while the switch is off runs at every
  /// boot for nothing, and one disabled while the switch is on is a promise
  /// the settings screen makes and nobody keeps.
  static const String setStartOnBoot = 'setStartOnBoot';

  /// Tells the platform which language the user chose in the app. Argument: a
  /// bare language tag, `ru` or `en`, and an empty string for "follow the
  /// system". No result.
  ///
  /// Not a tunnel command. The strings Android draws without Flutter — the
  /// tunnel notification, its channels, the Quick Settings tile — come from
  /// the platform's own resources and followed the system language, whatever
  /// the app was set to. The Kotlin side keeps the tag, because the tile and
  /// the boot reminder are drawn while Flutter is not running.
  static const String setLocale = 'setLocale';

  /// Reads the language Android 13+ keeps for the app (Settings → Apps →
  /// Commy → Language). No argument. Result: a bare language tag; `system`
  /// when the user cleared a language the app had put there; an empty string
  /// for none — always empty below Android 13.
  static const String appLocale = 'appLocale';

  /// Measures every outbound of a configuration by a GET through it, in a
  /// core instance of its own. Argument: `{config, url, timeoutMs}`, where
  /// `config` is the configuration JSON as a string. Result: `{tag: ms}`,
  /// 0 for a server that did not answer.
  ///
  /// Not a tunnel command: it runs with or without a tunnel and never touches
  /// one. It is how the "Ping" setting's GET has an answer before the user
  /// connects — see `CoreClient.probeOutbounds`.
  static const String probeOutbounds = 'probeOutbounds';

  /// One ICMP echo. Argument: `{host, timeoutMs}`. Result: `{delayMs}`, `null`
  /// for no echo.
  ///
  /// Not a tunnel command either: the "Ping" setting's ICMP method.
  /// `dart:io` has no ICMP socket.
  static const String ping = 'ping';
}
