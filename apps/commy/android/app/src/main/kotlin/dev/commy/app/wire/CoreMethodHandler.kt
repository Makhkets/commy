package dev.commy.app.wire

import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.os.Build
import android.provider.Settings
import dev.commy.app.AppShortcuts
import dev.commy.app.tunnel.AppLanguage
import dev.commy.app.tunnel.BootReceiver
import dev.commy.app.tunnel.CoreSetup
import dev.commy.app.tunnel.LiveProbe
import dev.commy.app.tunnel.LocalListener
import dev.commy.app.tunnel.RuleSetCandidate
import dev.commy.app.tunnel.ServerProbes
import dev.commy.app.tunnel.TunnelController
import dev.commy.app.tunnel.TunnelNotifications
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.nekohasekai.libbox.Libbox
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

/**
 * Tunnel, system and measurement methods on `dev.commy.app/core`.
 *
 * Every branch answers exactly once, with `success` or with `error`. A silent
 * path here is a button that does nothing and a future waiting forever, which
 * is worse than any failure code.
 *
 * [scope] is confined to the main looper, so `MethodChannel.Result` is always
 * touched from there.
 */
internal class CoreMethodHandler(
    private val context: Context,
    private val scope: CoroutineScope,
    private val permission: VpnPermission,
) : MethodChannel.MethodCallHandler {

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method !in KNOWN) {
            result.notImplemented()
            return
        }
        scope.launch {
            try {
                result.success(dispatch(call))
            } catch (error: CancellationException) {
                // The engine went away mid-call. Nobody is left to answer to.
                throw error
            } catch (error: WireException) {
                result.error(error.code, error.detail, null)
            } catch (error: Throwable) {
                result.error(
                    Wire.Errors.UNKNOWN,
                    error.message ?: error.javaClass.simpleName,
                    null,
                )
            }
        }
    }

    private suspend fun dispatch(call: MethodCall): Any? = when (call.method) {
        Wire.Methods.START -> {
            val config = configArgument(call)
            // Consent first: bringing the service up before asking would show
            // a foreground notification for a tunnel the user is about to
            // refuse.
            permission.ensure(context)
            permission.requestNotifications()
            TunnelController.start(context, config)
            null
        }

        Wire.Methods.STOP -> {
            TunnelController.stop()
            null
        }

        Wire.Methods.RELOAD -> {
            TunnelController.reload(configArgument(call))
            null
        }

        Wire.Methods.SELECT -> {
            val request = jsonArgument(call)
            TunnelController.select(
                group = request.getString(Wire.Keys.GROUP),
                tag = request.getString(Wire.Keys.TAG),
            )
            null
        }

        Wire.Methods.CAN_SHARE_PORT -> withContext(Dispatchers.IO) {
            val port = call.arguments as? Int ?: return@withContext false
            LocalListener.available(LocalListener(port, shared = true), TunnelController.localListener)
        }

        Wire.Methods.CHECK_RULE_SET -> withContext(Dispatchers.IO) {
            val tag = call.arguments as? String ?: return@withContext false
            RuleSetCandidate.check(context.filesDir, tag) { document ->
                CoreSetup.ensure(context)
                Libbox.checkConfig(document)
            }
        }

        Wire.Methods.CLOSE_CONNECTION -> {
            val request = jsonArgument(call)
            TunnelController.closeConnection(
                id = request.getString(Wire.Keys.ID),
                start = request.getLong(Wire.Keys.START),
            )
        }

        Wire.Methods.URL_TEST -> {
            val request = jsonArgument(call)
            val delay = TunnelController.urlTest(LiveProbe(request, DEFAULT_TIMEOUT_MS))
            // An explicit null, not a missing key: "we could not measure it" is
            // an answer, and the screen draws a dash for it.
            JSONObject().put(Wire.Keys.DELAY_MS, delay ?: JSONObject.NULL).toString()
        }

        Wire.Methods.PROXIES -> TunnelController.proxies()

        Wire.Methods.VERSION -> Libbox.version()

        Wire.Methods.OPEN_VPN_SETTINGS -> {
            // NEW_TASK because the call arrives on the application context:
            // the handler is built with `context.applicationContext` so it
            // outlives any one activity.
            val intent = Intent(Settings.ACTION_VPN_SETTINGS)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            // Not every build ships the VPN settings activity — some
            // manufacturer images bury it, and Android TV has none at all.
            // Falling back to the general settings screen is better than an
            // ActivityNotFoundException on a row the user just tapped.
            runCatching { context.startActivity(intent) }.getOrElse {
                context.startActivity(
                    Intent(Settings.ACTION_SETTINGS)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                )
            }
            null
        }

        Wire.Methods.SET_START_ON_BOOT -> {
            BootReceiver.setEnabled(context, boolArgument(call))
            null
        }

        Wire.Methods.SET_LOCALE -> {
            // An empty string, or no argument at all, is "follow the system".
            val tag = call.arguments as? String
            AppLanguage.store(context, tag)
            // Android 13+ keeps a language per app as well, under Settings →
            // Apps → Commy → Language (`localeConfig`). Kept equal to the
            // app's own choice, so the two never disagree; a pick made there
            // comes back through [Wire.Methods.APP_LOCALE].
            AppLanguage.mirrorToSystem(context, tag)
            // The ongoing notification follows on its next tick and the tile
            // the next time the shade opens; the channels have to be told.
            TunnelNotifications(context).relabel()
            // Sent at every launch as well as on a change, which makes it the
            // one place the launcher shortcuts are (re)published from — after
            // the first frame, never before it (rule R11).
            withContext(Dispatchers.IO) { AppShortcuts.publish(context) }
            null
        }

        Wire.Methods.APP_LOCALE -> AppLanguage.systemTag(context)

        Wire.Methods.INSTALLED_APPS -> installedApps()

        Wire.Methods.DEVICE_INFO -> deviceInfo()

        Wire.Methods.PROBE_OUTBOUNDS -> {
            val request = jsonArgument(call)
            // The core's own answer, passed through: `{tag: milliseconds}`,
            // 0 for a server that did not answer.
            runCatching {
                ServerProbes.outbounds(
                    context = context,
                    config = request.getString(Wire.Keys.CONFIG),
                    url = request.getString(Wire.Keys.URL),
                    timeoutMs = request.optLong(Wire.Keys.TIMEOUT_MS, DEFAULT_TIMEOUT_MS),
                )
            }.getOrElse { throw WireException.from(Wire.Errors.CONFIG_INVALID, it) }
        }

        Wire.Methods.PING -> {
            val request = jsonArgument(call)
            val delay = ServerProbes.echo(
                host = request.getString(Wire.Keys.HOST),
                timeoutMs = request.optLong(Wire.Keys.TIMEOUT_MS, DEFAULT_TIMEOUT_MS),
            )
            // An explicit null, as for urlTest: "no echo" is an answer.
            JSONObject().put(Wire.Keys.DELAY_MS, delay ?: JSONObject.NULL).toString()
        }

        else -> null
    }

    /**
     * What this device calls itself, as `{os, osVersion, model}`.
     *
     * Three strings for the subscription request (#21, queue): panels that
     * limit devices list them by `x-device-os`, `x-ver-os` and
     * `x-device-model`, and `dart:io` can supply none of them honestly — it
     * reports a kernel build string where a panel wants `16`, and has no
     * notion of a model at all.
     *
     * `Build.MODEL` is the marketing name of the hardware ("Pixel 8"), the
     * same string Happ and INCY send. It is not an identifier: millions of
     * devices share it, it does not change when the app is reinstalled, and
     * it is one of the values the device sends to every website in its
     * user agent already.
     */
    private fun deviceInfo(): String = JSONObject()
        .put(Wire.Keys.OS, ANDROID)
        .put(Wire.Keys.OS_VERSION, Build.VERSION.RELEASE.orEmpty())
        .put(Wire.Keys.MODEL, Build.MODEL.orEmpty())
        .toString()

    /**
     * Every app the launcher can start, as `[{package, label, isSystem}]`.
     *
     * Launchable apps only, and deliberately so. Listing *every* installed
     * package on Android 11+ needs `QUERY_ALL_PACKAGES`, which Google treats
     * as a sensitive permission and which a per-app picker does not need: the
     * apps a person wants to route are the ones they can open. The manifest
     * declares the matching `<queries>` block instead. The cost is real and
     * worth naming — a background-only app the user wanted to exclude will
     * not be in this list.
     *
     * Our own package is filtered out. It is always excluded from the tunnel
     * anyway (`InboundSectionBuilder`), so offering it as a choice would be
     * offering a choice that is not one.
     *
     * No icons. A few hundred bitmaps over a method channel, to draw a list
     * that scrolls past most of them, is not a trade worth making.
     *
     * On the IO pool, not the main looper this handler answers on. A label is
     * read out of that app's own resources, which have to be opened first,
     * and on a phone with a couple of hundred apps that adds up to a visible
     * pause — during which Flutter's frames and every touch wait on the same
     * thread, so the page opening the list froze mid-transition. `Result` is
     * still answered on the main looper: the handler's scope resumes there.
     */
    private suspend fun installedApps(): String = withContext(Dispatchers.IO) {
        val manager = context.packageManager
        val launchable = Intent(Intent.ACTION_MAIN)
            .addCategory(Intent.CATEGORY_LAUNCHER)
        val resolved = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            manager.queryIntentActivities(
                launchable,
                PackageManager.ResolveInfoFlags.of(0L),
            )
        } else {
            @Suppress("DEPRECATION")
            manager.queryIntentActivities(launchable, 0)
        }

        val seen = HashSet<String>()
        val apps = JSONArray()
        for (entry in resolved) {
            val info: ApplicationInfo = entry.activityInfo.applicationInfo
            if (info.packageName == context.packageName) {
                continue
            }
            if (!seen.add(info.packageName)) {
                // An app with several launcher entries is still one app.
                continue
            }
            apps.put(
                JSONObject()
                    .put(Wire.Keys.PACKAGE, info.packageName)
                    .put(Wire.Keys.LABEL, manager.getApplicationLabel(info).toString())
                    .put(Wire.Keys.IS_SYSTEM, info.isSystemImage()),
            )
        }
        apps.toString()
    }

    private fun ApplicationInfo.isSystemImage(): Boolean =
        (flags and (ApplicationInfo.FLAG_SYSTEM or ApplicationInfo.FLAG_UPDATED_SYSTEM_APP)) != 0

    private fun configArgument(call: MethodCall): String = call.arguments as? String
        ?: throw WireException(
            Wire.Errors.CONFIG_INVALID,
            "${call.method} expects the configuration JSON as a string",
        )

    private fun boolArgument(call: MethodCall): Boolean = call.arguments as? Boolean
        ?: throw WireException(
            Wire.Errors.UNKNOWN,
            "${call.method} expects a boolean argument",
        )

    private fun jsonArgument(call: MethodCall): JSONObject {
        val raw = call.arguments as? String ?: throw WireException(
            Wire.Errors.UNKNOWN,
            "${call.method} expects a JSON string argument",
        )
        return runCatching { JSONObject(raw) }.getOrElse {
            throw WireException(Wire.Errors.UNKNOWN, "${call.method} got malformed JSON")
        }
    }

    private companion object {
        const val DEFAULT_TIMEOUT_MS = 5_000L

        /** `x-device-os`, spelled the way panels list devices. */
        const val ANDROID = "Android"

        val KNOWN = setOf(
            Wire.Methods.START,
            Wire.Methods.STOP,
            Wire.Methods.RELOAD,
            Wire.Methods.SELECT,
            Wire.Methods.CHECK_RULE_SET,
            Wire.Methods.CAN_SHARE_PORT,
            Wire.Methods.CLOSE_CONNECTION,
            Wire.Methods.URL_TEST,
            Wire.Methods.PROXIES,
            Wire.Methods.VERSION,
            Wire.Methods.OPEN_VPN_SETTINGS,
            Wire.Methods.SET_START_ON_BOOT,
            Wire.Methods.SET_LOCALE,
            Wire.Methods.APP_LOCALE,
            Wire.Methods.INSTALLED_APPS,
            Wire.Methods.DEVICE_INFO,
            Wire.Methods.PROBE_OUTBOUNDS,
            Wire.Methods.PING,
        )
    }
}
