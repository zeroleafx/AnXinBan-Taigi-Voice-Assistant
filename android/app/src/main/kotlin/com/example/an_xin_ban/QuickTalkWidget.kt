package com.example.an_xin_ban

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.widget.RemoteViews
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * The home-screen widget (快速小工具): a large button that opens the app
 * listening, and one that opens the help card.
 *
 * It also remembers when the last one is taken off the home screen, so the
 * app can tell "removed" apart from "never added" and offer it again.
 */
open class QuickTalkWidget : AppWidgetProvider() {
  protected open val showsReminder = false

  override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
    val views = views(context, showsReminder)
    for (id in ids) manager.updateAppWidget(id, views)
  }

  // The first one is on the home screen again.
  override fun onEnabled(context: Context) = rememberRemoved(context, false)

  // The last one was taken off. There was one, so it was not "never added".
  override fun onDisabled(context: Context) = rememberRemoved(context, !placed(context))

  companion object {
    const val FAMILY_PREFIX = "com.example.an_xin_ban.widget.FAMILY."
    const val ACTION_LISTEN = "com.example.an_xin_ban.widget.LISTEN"
    const val ACTION_HELP = "com.example.an_xin_ban.widget.HELP"
    private const val PREFERENCES = "quick_talk_widget"
    private const val REMOVED = "removed"

    private fun views(context: Context, reminder: Boolean): RemoteViews {
      val family = preferences(context).getString("familyElders", null)
      if (family != null) {
        val elders = org.json.JSONArray(family)
        return RemoteViews(context.packageName, R.layout.quick_talk_family).apply {
          setOnClickPendingIntent(R.id.widget_family, open(context, FAMILY_PREFIX + "dashboard", 3))
          setViewVisibility(R.id.widget_family_grid, if (reminder) android.view.View.VISIBLE else android.view.View.GONE)
          val rows = listOf(R.id.widget_family_first, R.id.widget_family_second)
          for ((index, row) in rows.withIndex()) {
            val elder = elders.optJSONObject(index)
            val pair = reminder && index == 0 && elders.length() == 0
            setViewVisibility(row, if (reminder && (elder != null || pair)) android.view.View.VISIBLE else android.view.View.GONE)
            if (elder != null || pair) {
              setTextViewText(row, elder?.getString("name") ?: context.getString(R.string.widget_family_pair))
              val target = elder?.getString("id") ?: "pair"
              setOnClickPendingIntent(row, open(context, FAMILY_PREFIX + target, 4 + index))
            }
          }
        }
      }
      return RemoteViews(
        context.packageName,
        if (reminder) R.layout.quick_talk_reminder else R.layout.quick_talk_widget,
      ).apply {
        setOnClickPendingIntent(R.id.widget_listen, open(context, ACTION_LISTEN, 1))
        if (reminder) {
          setOnClickPendingIntent(R.id.widget_help, open(context, ACTION_HELP, 2))
          setViewVisibility(R.id.widget_reminder,
            if (preferences(context).contains("reminder")) android.view.View.VISIBLE else android.view.View.GONE)
          setTextViewText(
            R.id.widget_reminder,
            preferences(context).getString("reminder", null)
              ?: context.getString(R.string.widget_no_reminder),
          )
        }
      }

    }

    private fun open(context: Context, action: String, code: Int): PendingIntent =
      PendingIntent.getActivity(
        context,
        code,
        Intent(context, MainActivity::class.java)
          .setAction(action)
          .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
      )

    private fun provider(context: Context) = ComponentName(context, QuickTalkWidget::class.java)

    private fun preferences(context: Context) =
      context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)

    private fun rememberRemoved(context: Context, removed: Boolean) {
      preferences(context).edit().putBoolean(REMOVED, removed).apply()
    }

    private fun placed(context: Context) =
      AppWidgetManager.getInstance(context).let { manager ->
        manager.getAppWidgetIds(provider(context)).isNotEmpty() ||
          manager.getAppWidgetIds(reminderProvider(context)).isNotEmpty()
      }

    private fun reminderProvider(context: Context) =
      ComponentName(context, ReminderTalkWidget::class.java)

    /** Whether the launcher lets the app ask to add the widget (Android 8 and later). */
    private fun pinSupported(context: Context) =
      Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
        AppWidgetManager.getInstance(context).isRequestPinAppWidgetSupported

    /** The launcher shows its own "add to home screen" sheet; the person decides there. */
    private fun requestPin(context: Context): Boolean =
      pinSupported(context) &&
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
        AppWidgetManager.getInstance(context).requestPinAppWidget(provider(context), null, null)

    fun register(activity: MainActivity, flutterEngine: FlutterEngine): MethodChannel {
      val context = activity.applicationContext
      return MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "anxinban/home_widget").apply {
        setMethodCallHandler { call, result ->
          when (call.method) {
            "status" ->
              result.success(
                mapOf(
                  // Any launcher can add it from its own list; the app says how
                  // where it cannot ask the launcher.
                  "supported" to true,
                  "canPin" to pinSupported(context),
                  "placed" to placed(context),
                  "removed" to preferences(context).getBoolean(REMOVED, false),
                )
              )
            "setFamilyWidget" -> {
              val elders = (call.arguments as? List<*>)?.let { org.json.JSONArray(it).toString() }
              val saved = preferences(context)
              if (saved.getString("familyElders", null) != elders) {
                saved.edit().putString("familyElders", elders).apply()
                val manager = AppWidgetManager.getInstance(context)
                manager.updateAppWidget(provider(context), views(context, reminder = false))
                manager.updateAppWidget(reminderProvider(context), views(context, reminder = true))
              }
              result.success(null)
            }
            "peekFamilyTap", "takeFamilyTap" -> {
              val tap = activity.widgetTap(take = false)?.takeIf { it.startsWith("family:") }
              if (tap != null && call.method == "takeFamilyTap") activity.widgetTap(take = true)
              result.success(tap?.removePrefix("family:"))
            }
            "setReminder" -> {
              val summary = call.arguments as? String
              val saved = preferences(context)
              if (saved.getString("reminder", null) != summary) {
                saved.edit().putString("reminder", summary).apply()
                AppWidgetManager.getInstance(context)
                  .updateAppWidget(reminderProvider(context), views(context, reminder = true))
              }
              result.success(null)
            }
            "requestPin" -> result.success(requestPin(context))
            "forgetRemoval" -> {
              rememberRemoved(context, false)
              result.success(null)
            }
            "hasTap" -> result.success(activity.widgetTap(take = false) != null)
            "takeTap" -> result.success(activity.widgetTap(take = true))
            else -> result.notImplemented()
          }
        }
      }
    }
  }
}

class ReminderTalkWidget : QuickTalkWidget() {
  override val showsReminder = true
}
