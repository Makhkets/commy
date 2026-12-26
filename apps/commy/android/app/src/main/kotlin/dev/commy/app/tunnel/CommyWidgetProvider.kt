package dev.commy.app.tunnel

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.util.SizeF
import android.util.TypedValue
import android.view.View
import android.widget.RemoteViews
import androidx.annotation.RequiresApi
import androidx.core.content.ContextCompat
import dev.commy.app.MainActivity
import dev.commy.app.R
import dev.commy.app.wire.IntentBus
import dev.commy.app.wire.Wire

/**
 * The launcher can open the app or request a stop. Only Dart holds the keys
 * for starting the tunnel (R2). The widget never gets a configuration.
 * [TunnelController.watchWidgets] delivers changes without periodic polling.
 */
class CommyWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        TunnelController.watchWidgets(context)
        render(context, manager, ids, TunnelController.state)
    }

    override fun onAppWidgetOptionsChanged(
        context: Context,
        manager: AppWidgetManager,
        id: Int,
        options: Bundle,
    ) {
        // Older launchers do not choose a responsive layout themselves.
        onUpdate(context, manager, intArrayOf(id))
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != ACTION_STOP) {
            super.onReceive(context, intent)
            return
        }
        // The launcher may still be showing the previous state. A late stop
        // must never start the service or open a connect flow after shutdown.
        if (tileTapStops(coreUp = TunnelController.isRunning, state = TunnelController.state)) {
            runCatching {
                context.startService(
                    Intent(context, CommyVpnService::class.java).setAction(CommyVpnService.ACTION_STOP),
                )
            }
        }
        refresh(context, TunnelController.state)
    }

    companion object {
        private const val ACTION_STOP = "dev.commy.app.widget.STOP"
        private const val REQUEST_STOP = 41
        private const val REQUEST_OPEN = 42
        private const val REQUEST_CONNECT = 43
        private const val FLAGS = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE

        /** Redraws every Commy widget on screen for [state]. */
        fun refresh(context: Context, state: String) {
            val manager = AppWidgetManager.getInstance(context)
            val ids = manager.getAppWidgetIds(ComponentName(context, CommyWidgetProvider::class.java))
            if (ids.isNotEmpty()) render(context, manager, ids, state)
        }

        private fun render(context: Context, manager: AppWidgetManager, ids: IntArray, state: String) {
            val strings = AppLanguage.localize(context, AppLanguage.tag(context))
            val layout = WidgetLayout(context.resources.configuration.fontScale)
            val widget = WidgetContent(context, strings, state)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                manager.updateAppWidget(ids, widget.responsive(layout))
                return
            }
            // Each instance can occupy a different number of launcher cells.
            for (id in ids) {
                val options = manager.getAppWidgetOptions(id)
                val width = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH)
                val height = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT)
                manager.updateAppWidget(id, widget.views(layout.fit(width.toFloat(), height.toFloat())))
            }
        }

        private fun open(context: Context, connect: Boolean): PendingIntent {
            val intent = Intent(context, MainActivity::class.java)
                .setAction(Intent.ACTION_MAIN)
                .addCategory(Intent.CATEGORY_LAUNCHER)
                .setFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            if (connect) intent.putExtra(IntentBus.EXTRA_CONNECT, true)
            val code = if (connect) REQUEST_CONNECT else REQUEST_OPEN
            return PendingIntent.getActivity(context, code, intent, FLAGS)
        }
    }

    private class WidgetContent(
        private val context: Context,
        private val strings: Context,
        private val state: String,
    ) {
        private val action = WidgetAction.forState(state)
        private val rootIntent = open(context, connect = false)
        private val buttonIntent = when (action) {
            WidgetAction.CONNECT -> open(context, connect = true)
            WidgetAction.CANCEL, WidgetAction.DISCONNECT -> PendingIntent.getBroadcast(
                context,
                REQUEST_STOP,
                Intent(context, CommyWidgetProvider::class.java).setAction(ACTION_STOP),
                FLAGS,
            )
            WidgetAction.WAIT -> null
        }
        private val label = strings.getString(
            when (action) {
                WidgetAction.CONNECT -> R.string.widget_connect
                WidgetAction.CANCEL -> R.string.widget_cancel
                WidgetAction.DISCONNECT -> R.string.widget_disconnect
                WidgetAction.WAIT -> R.string.widget_wait
            },
        )

        @RequiresApi(Build.VERSION_CODES.S)
        fun responsive(layout: WidgetLayout): RemoteViews {
            // A launcher can resize or rotate without waking the app.
            val sizes = mutableMapOf<SizeF, RemoteViews>()
            for (width in listOf(1f, layout.dotWidth, layout.fullStatusWidth, layout.buttonWidth)) {
                for (height in listOf(1f, layout.titleHeight)) {
                    sizes[SizeF(width, height)] = views(layout.fit(width, height))
                }
            }
            return RemoteViews(sizes)
        }

        fun views(face: WidgetLayout.Face): RemoteViews {
            val connected = state == Wire.States.CONNECTED
            val primary = action == WidgetAction.CONNECT
            val background = if (primary) R.drawable.widget_button_on else R.drawable.widget_button_off
            val tint = ContextCompat.getColor(
                context,
                when (action) {
                    WidgetAction.CONNECT -> R.color.widget_button_text
                    WidgetAction.WAIT -> R.color.widget_text_tertiary
                    else -> R.color.widget_text
                },
            )
            return RemoteViews(context.packageName, R.layout.widget_commy).apply {
                setTextViewText(R.id.widget_status, status(face.shortStatus))
                // At high font scales the shortest translation can need the
                // space normally used by the dot. Keep scaling the label.
                val size = if (face.dense) R.dimen.widget_action_text else R.dimen.widget_status_text
                setTextViewTextSize(
                    R.id.widget_status,
                    TypedValue.COMPLEX_UNIT_PX,
                    strings.resources.getDimension(size),
                )
                setViewVisibility(R.id.widget_dot, if (face.dense) View.GONE else View.VISIBLE)
                setViewVisibility(R.id.widget_title, if (face.showTitle) View.VISIBLE else View.GONE)
                setViewVisibility(R.id.widget_button, if (face.showButtonText) View.VISIBLE else View.GONE)
                setViewVisibility(R.id.widget_power, if (face.showButtonText) View.GONE else View.VISIBLE)
                setViewVisibility(R.id.widget_action, if (buttonIntent == null) View.GONE else View.VISIBLE)
                setViewVisibility(R.id.widget_waiting, if (buttonIntent == null) View.VISIBLE else View.GONE)
                setTextViewText(R.id.widget_button, label)
                setImageViewResource(R.id.widget_power, R.drawable.ic_tile)
                setInt(
                    R.id.widget_dot,
                    "setBackgroundResource",
                    if (connected) R.drawable.widget_dot_on else R.drawable.widget_dot_off,
                )
                setInt(R.id.widget_button, "setBackgroundResource", background)
                setInt(R.id.widget_power, "setBackgroundResource", background)
                setTextColor(R.id.widget_button, tint)
                setInt(R.id.widget_power, "setColorFilter", tint)
                setOnClickPendingIntent(R.id.widget_root, rootIntent)
                setOnClickPendingIntent(R.id.widget_action, buttonIntent)
                setContentDescription(R.id.widget_action, label)
                setContentDescription(
                    R.id.widget_root,
                    "${strings.getString(R.string.app_name)}: ${status(short = false)}",
                )
            }
        }

        private fun status(short: Boolean): String = strings.getString(
            when (state) {
                Wire.States.STARTING -> if (short) R.string.widget_starting_short else R.string.notification_starting
                Wire.States.CONNECTED -> if (short) R.string.widget_connected_short else R.string.notification_connected
                Wire.States.STOPPING -> if (short) R.string.widget_stopping_short else R.string.notification_stopping
                Wire.States.ERROR -> if (short) R.string.widget_idle_short else R.string.notification_error
                else -> if (short) R.string.widget_idle_short else R.string.notification_idle
            },
        )
    }
}
