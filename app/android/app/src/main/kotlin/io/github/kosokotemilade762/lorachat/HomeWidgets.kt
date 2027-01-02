package io.github.kosokotemilade762.lorachat

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.view.View
import android.widget.RemoteViews
import org.json.JSONArray
import org.json.JSONObject

/**
 * Home Screen widgets (DECISIONS #94). The app hands over a small JSON
 * snapshot whenever something changes; the widgets only ever show that. They
 * never start the radio or the app by themselves, and "Updated 21:40" says how
 * old the snapshot is.
 */
object HomeWidgets {
    private const val PREFS = "home_widgets"
    private const val KEY = "snapshot"
    const val ACTION_OPEN = "io.github.kosokotemilade762.lorachat.WIDGET_OPEN"

    val kinds: Map<String, Class<out AppWidgetProvider>> = mapOf(
        "unread" to UnreadWidget::class.java,
        "board" to BoardWidget::class.java,
        "pinned" to PinnedWidget::class.java,
        "sos" to SosWidget::class.java,
    )

    fun save(context: Context, json: String) {
        // commit, not apply: message text you've switched off must really be gone.
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString(KEY, json).commit()
        refresh(context)
    }

    /** The app is closing: the board is no longer connected through it. */
    fun markClosed(context: Context) {
        val s = snapshot(context)
        if (!s.has("board")) return
        s.put("board", JSONObject().put("line", "App closed").put("detail", "Open LoRaChat to connect"))
        save(context, s.toString())
    }

    fun snapshot(context: Context): JSONObject = try {
        JSONObject(context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY, null) ?: "{}")
    } catch (e: org.json.JSONException) {
        JSONObject()
    }

    private fun refresh(context: Context) {
        val manager = AppWidgetManager.getInstance(context) ?: return
        for (kind in kinds.values) {
            val name = ComponentName(context, kind)
            val ids = manager.getAppWidgetIds(name)
            if (ids.isEmpty()) continue
            context.sendBroadcast(
                Intent(context, kind)
                    .setAction(AppWidgetManager.ACTION_APPWIDGET_UPDATE)
                    .putExtra(AppWidgetManager.EXTRA_APPWIDGET_IDS, ids),
            )
        }
    }

    /** Asks Android to put a widget on the Home Screen (it shows its own dialog). */
    fun add(context: Context, kind: String): Boolean {
        val provider = kinds[kind] ?: return false
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        val manager = AppWidgetManager.getInstance(context) ?: return false
        if (!manager.isRequestPinAppWidgetSupported) return false
        return manager.requestPinAppWidget(ComponentName(context, provider), null, null)
    }

    /** Opens the app at [route]: "chats", "board", "sos" or "chat:<id>". */
    fun open(context: Context, route: String): PendingIntent = PendingIntent.getActivity(
        context,
        0,
        Intent(context, MainActivity::class.java)
            .setAction(ACTION_OPEN)
            // The data makes each route its own PendingIntent.
            .setData(Uri.fromParts("lorachat-widget", route, null))
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )

    fun updated(s: JSONObject): String =
        if (s.has("updated")) "Updated ${s.getString("updated")}" else "Open LoRaChat once"
}

abstract class SnapshotWidget : AppWidgetProvider() {
    abstract fun build(context: Context, s: JSONObject): RemoteViews

    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val views = build(context, HomeWidgets.snapshot(context))
        for (id in ids) manager.updateAppWidget(id, views)
    }

    protected fun list(s: JSONObject, key: String): JSONArray = s.optJSONArray(key) ?: JSONArray()
}

/** How many unread messages, and from whom. */
class UnreadWidget : SnapshotWidget() {
    private val rows = intArrayOf(R.id.row1, R.id.row2, R.id.row3)

    override fun build(context: Context, s: JSONObject): RemoteViews {
        val v = RemoteViews(context.packageName, R.layout.widget_unread)
        val total = s.optInt("unread")
        v.setTextViewText(R.id.title, if (total == 0) "No new messages" else "$total unread")
        v.setTextViewText(R.id.updated, HomeWidgets.updated(s))
        v.setOnClickPendingIntent(R.id.root, HomeWidgets.open(context, "chats"))
        val chats = list(s, "chats")
        for ((i, row) in rows.withIndex()) {
            val c = chats.optJSONObject(i)
            v.setViewVisibility(row, if (c == null) View.GONE else View.VISIBLE)
            if (c == null) continue
            v.setTextViewText(row, c.getString("line"))
            v.setOnClickPendingIntent(row, HomeWidgets.open(context, "chat:" + c.getString("id")))
        }
        return v
    }
}

/** Whether the board is connected, its battery and who is around. */
class BoardWidget : SnapshotWidget() {
    override fun build(context: Context, s: JSONObject): RemoteViews {
        val v = RemoteViews(context.packageName, R.layout.widget_board)
        val b = s.optJSONObject("board")
        v.setTextViewText(R.id.title, b?.optString("line") ?: "No board yet")
        v.setTextViewText(R.id.detail, b?.optString("detail") ?: "")
        v.setTextViewText(R.id.updated, HomeWidgets.updated(s))
        v.setOnClickPendingIntent(R.id.root, HomeWidgets.open(context, "board"))
        return v
    }
}

/** Up to four pinned chats; tap one to open it. */
class PinnedWidget : SnapshotWidget() {
    private val cells = intArrayOf(R.id.cell1, R.id.cell2, R.id.cell3, R.id.cell4)
    private val letters = intArrayOf(R.id.letter1, R.id.letter2, R.id.letter3, R.id.letter4)
    private val names = intArrayOf(R.id.name1, R.id.name2, R.id.name3, R.id.name4)

    override fun build(context: Context, s: JSONObject): RemoteViews {
        val v = RemoteViews(context.packageName, R.layout.widget_pinned)
        val pinned = list(s, "pinned")
        v.setViewVisibility(R.id.empty, if (pinned.length() == 0) View.VISIBLE else View.GONE)
        v.setOnClickPendingIntent(R.id.root, HomeWidgets.open(context, "chats"))
        for (i in cells.indices) {
            val c = pinned.optJSONObject(i)
            v.setViewVisibility(cells[i], if (c == null) View.GONE else View.VISIBLE)
            if (c == null) continue
            v.setTextViewText(letters[i], c.getString("letter"))
            v.setTextViewText(names[i], c.getString("line"))
            v.setContentDescription(cells[i], c.getString("line"))
            v.setOnClickPendingIntent(cells[i], HomeWidgets.open(context, "chat:" + c.getString("id")))
        }
        return v
    }
}

/** Opens the SOS screen. It never sends anything: that still takes the 3-second hold. */
class SosWidget : SnapshotWidget() {
    override fun build(context: Context, s: JSONObject): RemoteViews {
        val v = RemoteViews(context.packageName, R.layout.widget_sos)
        v.setTextViewText(R.id.detail, if (s.optBoolean("sos")) "Your SOS is on" else "Tap, then hold")
        v.setOnClickPendingIntent(R.id.root, HomeWidgets.open(context, "sos"))
        return v
    }
}
