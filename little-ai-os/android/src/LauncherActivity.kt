package io.littleai.launcher

import android.Manifest
import android.app.Activity
import android.app.AlertDialog
import android.content.ComponentName
import android.content.ContentUris
import android.content.pm.PackageManager
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ResolveInfo
import android.graphics.Typeface
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.drawable.BitmapDrawable
import android.graphics.Color
import android.animation.ValueAnimator
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.content.res.ColorStateList
import android.os.SystemClock
import android.text.TextUtils
import android.widget.SeekBar
import java.net.URL
import javax.net.ssl.HttpsURLConnection
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.session.MediaController
import android.media.session.MediaSessionManager
import android.media.session.PlaybackState
import android.net.ConnectivityManager
import android.net.Uri
import android.os.BatteryManager
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.provider.CalendarContract
import android.service.notification.NotificationListenerService
import android.text.InputFilter
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.inputmethod.InputMethodManager
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import org.json.JSONArray
import org.json.JSONObject
import java.util.Calendar
import java.util.TimeZone
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

import android.media.AudioAttributes
import android.media.AudioPlaybackConfiguration
import android.util.Log
import java.io.File

class PlaybackAccess : NotificationListenerService() {
    private var releaseFloor: (() -> Unit)? = null
    override fun onListenerConnected() {
        super.onListenerConnected()
        if (android.os.Build.VERSION.SDK_INT >= 26 && android.os.Build.DEVICE == "mocha" && releaseFloor == null) {
            val floor = MediaFloor(getSystemService(AudioManager::class.java))
            floor.start()
            releaseFloor = { floor.stop() }
        }
    }
    private fun detachFloor() {
        releaseFloor?.invoke()
        releaseFloor = null
    }
    override fun onListenerDisconnected() {
        detachFloor()
        super.onListenerDisconnected()
    }
    override fun onDestroy() {
        detachFloor()
        super.onDestroy()
    }
}

@android.annotation.TargetApi(26)
private class MediaFloor(private val audio: AudioManager) : AudioManager.AudioPlaybackCallback() {
    private val handler = Handler(Looper.getMainLooper())
    private val node = File("/sys/devices/system/cpu/cpu0/cpufreq/scaling_min_freq")
    private var connected = false
    private var last = 0
    private var pending = false
    private val drop = Runnable {
        pending = false
        if (connected) refresh(true)
    }
    private fun applyFloor(khz: Int) {
        if (last == khz) return
        try {
            node.writeText("$khz\n")
            last = khz
            Log.i("MediaFloor", "min_kHz=$khz")
        } catch (e: Exception) {
            last = 0
            Log.w("MediaFloor", "min write failed", e)
        }
    }
    private fun refresh(immediate: Boolean) {
        if (!connected) return
        val playing = try {
            audio.activePlaybackConfigurations.any { it.audioAttributes.usage == AudioAttributes.USAGE_MEDIA }
        } catch (e: RuntimeException) {
            Log.w("MediaFloor", "audio status unavailable", e)
            return
        }
        if (playing || immediate) {
            handler.removeCallbacks(drop)
            pending = false
            applyFloor(if (playing) 312000 else 204000)
        } else if (!pending && last != 204000) {
            pending = true
            handler.postDelayed(drop, 1500)
        }
    }
    override fun onPlaybackConfigChanged(configs: MutableList<AudioPlaybackConfiguration>) {
        refresh(false)
    }
    fun start() {
        audio.registerAudioPlaybackCallback(this, handler)
        connected = true
        refresh(true)
        // Bounded retries if the boot-time sysfs grant is not ready.
        for (ms in longArrayOf(3000, 15000, 60000)) {
            handler.postDelayed({ if (last == 0) refresh(true) }, ms)
        }
    }
    fun stop() {
        connected = false
        handler.removeCallbacksAndMessages(null)
        audio.unregisterAudioPlaybackCallback(this)
        applyFloor(204000)
    }
}

class LauncherActivity : Activity() {
    private val darkTheme: Boolean
        get() = when (prefs.getInt("theme", 0)) {
            1 -> false
            2 -> true
            else -> resources.configuration.uiMode and 0x30 == 0x20
        }
    private val canvasColor get() = palette(0xFF182630, 0xFFEAE7DE)
    private val surface get() = palette(0xF0243139, 0xF6FCF9F2)
    private val border get() = palette(0xFF47565C, 0xFFD4D8D2)
    private val well get() = palette(0xFF34434A, 0xFFE6ECE7)
    private val ink get() = palette(0xFFF4F6ED, 0xFF192C34)
    private val muted get() = palette(0xFFD2DBD4, 0xFF394F57)
    private val accent get() = palette(0xFFB9DFD0, 0xFF285B55)
    private val onAccent get() = palette(0xFF172E28, 0xFFFFFFFF)

    private fun palette(dark: Long, light: Long) = (if (darkTheme) dark else light).toInt()

    private val handler = Handler(Looper.getMainLooper())
    private val update = object : Runnable {
        override fun run() {
            refreshStatus()
            refreshWallpaper()
            handler.postDelayed(this, 3_000)
        }
    }
    private val playerUpdate = object : Runnable {
        override fun run() {
            refreshPlayer()
            handler.postDelayed(this, 1_000)
        }
    }
    private val prefs by lazy { getSharedPreferences("launcher", MODE_PRIVATE) }
    private val wallpaperNames = listOf("湖面晨雾", "海岸绿坡", "薄雾火山", "晴空海峡", "暮色海滩",
        "海岛金光", "深蓝新月", "夜蓝雪山", "青黛山脊", "蓝调雪谷")
    private val ncrustPackage = "com.takahashirinta.ncrust"
    private var wallpaperIndex = -1
    private var wallpaperBitmap: Bitmap? = null
    private var wallpaperView: ImageView? = null
    private var playerTitle: TextView? = null
    private var playerDetail: TextView? = null
    private var playerToggle: TextView? = null
    private var accessButton: TextView? = null
    private var coverView: ImageView? = null
    private var seekBar: SeekBar? = null
    private var elapsedView: TextView? = null
    private var durationView: TextView? = null
    private var dragging = false
    private var durationMs = 0L
    private var shownTrack: String? = null
    private var dragTrack: String? = null
    private var artworkKey: String? = null
    private var artworkBitmap: Bitmap? = null
    private var seekTarget: Long? = null
    private var seekUntil = 0L
    private val hourMillis = 3_600_000L
    private var settingsExpanded = false
    private var appsExpanded = false
    private var response = ""
    private var summarySequence = 0
    private val calendarPermission = 40
    private val calendarImport = 41
    private lateinit var status: TextView
    private var heroTime: TextView? = null
    private val activityCache = mutableMapOf<String, List<ResolveInfo>>()
    private val iconCache = mutableMapOf<String, android.graphics.drawable.Drawable.ConstantState>()

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        render()
    }

    override fun onResume() {
        super.onResume()
        activityCache.clear()
        iconCache.clear()
        handler.removeCallbacks(update)
        update.run()
        handler.removeCallbacks(playerUpdate)
        playerUpdate.run()
    }

    override fun onPause() {
        handler.removeCallbacks(update)
        handler.removeCallbacks(playerUpdate)
        dragging = false
        super.onPause()
    }

    private fun dp(value: Int) = (value * resources.displayMetrics.density + .5f).toInt()

    private fun column() = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
    private fun row() = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }

    private fun shape(fill: Int, edge: Int = fill, radius: Int = 14) = GradientDrawable().apply {
        setColor(fill)
        setStroke(dp(1), edge)
        cornerRadius = dp(radius).toFloat()
    }

    private fun text(value: String, size: Float, color: Int = ink, bold: Boolean = false) =
        TextView(this).apply {
            this.text = value
            textSize = size
            setTextColor(color)
            if (bold) typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        }

    private fun add(parent: LinearLayout, child: View, top: Int = 0) {
        parent.addView(child, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(top) })
    }

    private fun weighted(parent: LinearLayout, child: View, weight: Float, start: Int = 0) {
        parent.addView(child, LinearLayout.LayoutParams(0, -2, weight).apply { marginStart = dp(start) })
    }

    private fun motionEnabled() = if (android.os.Build.VERSION.SDK_INT >= 26)
        ValueAnimator.areAnimatorsEnabled()
    else Settings.Global.getFloat(contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) > 0f

    private fun button(label: String, selected: Boolean = false, action: () -> Unit) =
        text(label, 14f, if (selected) onAccent else ink, true).apply {
            gravity = Gravity.CENTER
            minHeight = dp(48)
            setPadding(dp(10), dp(5), dp(10), dp(5))
            background = RippleDrawable(
                ColorStateList.valueOf(if (selected) 0x33281747 else 0x44CFBFFF),
                shape(if (selected) accent else well, if (selected) accent else well, 14), null
            )
            isFocusable = true
            setOnFocusChangeListener { view, focused -> view.alpha = if (focused) .78f else 1f }
            setOnTouchListener { view, event ->
                if (motionEnabled()) {
                    val pressedScale = when (event.actionMasked) {
                        MotionEvent.ACTION_DOWN -> .96f
                        MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> 1f
                        else -> null
                    }
                    if (pressedScale != null) {
                        view.animate().cancel()
                        view.animate().scaleX(pressedScale).scaleY(pressedScale)
                            .setDuration(if (pressedScale == 1f) 135 else 85).start()
                    }
                }
                false
            }
            setOnClickListener { action() }
            accessibilityDelegate = object : View.AccessibilityDelegate() {
                override fun onInitializeAccessibilityNodeInfo(host: View, info: android.view.accessibility.AccessibilityNodeInfo) {
                    super.onInitializeAccessibilityNodeInfo(host, info)
                    info.className = "android.widget.Button"
                }
            }
        }

    private fun card() = column().apply {
        setPadding(dp(16), dp(13), dp(16), dp(14))
        background = shape(surface, surface, 23)
    }

    private fun render() {
        window.statusBarColor = Color.TRANSPARENT
        window.navigationBarColor = Color.TRANSPARENT
        if (android.os.Build.VERSION.SDK_INT >= 29) {
            window.isStatusBarContrastEnforced = false
            window.isNavigationBarContrastEnforced = false
        }
        val edgeFlags = View.SYSTEM_UI_FLAG_LAYOUT_STABLE or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or
            View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
        val iconFlags = if (darkTheme) 0 else View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR or
            (if (android.os.Build.VERSION.SDK_INT >= 26) View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR else 0)
        window.decorView.systemUiVisibility = edgeFlags or iconFlags
        heroTime = null
        val root = column().apply {
            setPadding(dp(22), dp(11), dp(22), dp(11))
        }
        val top = row().apply { gravity = Gravity.CENTER_VERTICAL }
        val brand = text("Little AI OS", 18f, ink, true).apply { letterSpacing = .04f }
        weighted(top, brand, 1f)
        status = text("", 14f, ink).apply { gravity = Gravity.END; setPadding(0, 0, dp(13), 0) }
        weighted(top, status, 2f)
        lateinit var settingsButton: TextView
        lateinit var settingsHost: LinearLayout
        var boardRef: View? = null
        settingsButton = button(if (settingsExpanded) "收起设置" else "设置", settingsExpanded) {
            settingsExpanded = !settingsExpanded
            if (settingsExpanded && settingsHost.childCount == 0) settingsHost.addView(settingsPanel())
            settingsHost.visibility = if (settingsExpanded) View.VISIBLE else View.GONE
            settingsButton.showText(if (settingsExpanded) "收起设置" else "设置")
            settingsButton.setTextColor(if (settingsExpanded) onAccent else ink)
            settingsButton.background = RippleDrawable(
                ColorStateList.valueOf(if (settingsExpanded) 0x33281747 else 0x44CFBFFF),
                shape(if (settingsExpanded) accent else well, radius = 14), null)
            boardRef?.let { board ->
                (board.layoutParams as LinearLayout.LayoutParams).apply {
                    topMargin = if (settingsExpanded) dp(12) else 0
                    board.layoutParams = this
                }
            }
        }
        top.addView(settingsButton)
        add(root, top)
        val scroll = ScrollView(this)
        val content = column().apply { setPadding(0, dp(10), 0, dp(9)) }
        scroll.addView(content)
        root.addView(scroll, LinearLayout.LayoutParams(-1, 0, 1f))
        settingsHost = column().apply {
            visibility = if (settingsExpanded) View.VISIBLE else View.GONE
            if (settingsExpanded) addView(settingsPanel())
        }
        add(content, settingsHost)

        val board = row()
        boardRef = board
        val main = column()
        add(main, dashboardHero())
        add(main, assistant(), 14)
        add(main, quote(), 20)

        val side = card()
        add(side, life())
        add(side, separator(), 13)
        add(side, music(), 12)
        add(side, separator(), 12)
        add(side, media(), 12)
        add(side, separator(), 13)
        val shortcuts = row()
        weighted(shortcuts, button("Little Home") { openLittleHome() }, 1f)
        val appToggle = button(if (appsExpanded) "收起应用" else "所有应用", appsExpanded) {
            appsExpanded = !appsExpanded
            render()
        }
        weighted(shortcuts, appToggle, 1f, 8)
        add(side, shortcuts, 12)
        add(side, text("服务器监控未接入", 13f, muted), 9)
        weighted(board, main, 1.28f)
        weighted(board, side, 1f, 20)
        add(content, board, if (settingsExpanded) 12 else 0)
        if (appsExpanded) add(content, apps(), 12)
        val scene = FrameLayout(this).apply {
            setBackgroundColor(canvasColor)
            addView(ImageView(this@LauncherActivity).apply {
                scaleType = ImageView.ScaleType.CENTER_CROP
                wallpaperView = this
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            }, FrameLayout.LayoutParams(-1, -1))
            addView(View(this@LauncherActivity).apply {
                background = GradientDrawable(GradientDrawable.Orientation.TOP_BOTTOM, intArrayOf(
                    palette(0xE0192633, 0xDFF3F0EA), palette(0xCB172631, 0xDCF3F0EA),
                    palette(0x5414232C, 0x15F3F0EA)
                ))
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            }, FrameLayout.LayoutParams(-1, -1))
            addView(root, FrameLayout.LayoutParams(-1, -1))
        }
        scene.setOnApplyWindowInsetsListener { _, insets ->
            root.setPadding(dp(22) + insets.systemWindowInsetLeft, dp(9) + insets.systemWindowInsetTop,
                dp(22) + insets.systemWindowInsetRight, dp(9) + insets.systemWindowInsetBottom)
            insets
        }
        setContentView(scene)
        scene.requestApplyInsets()
        if (appsExpanded) scroll.post { scroll.fullScroll(View.FOCUS_DOWN) }
        refreshStatus()
        refreshWallpaper()
        refreshPlayer()
    }

    private fun TextView.showText(value: CharSequence) {
        if (!TextUtils.equals(text, value)) text = value
    }

    private fun refreshStatus() {
        if (!::status.isInitialized) return
        val now = Date()
        heroTime?.showText(SimpleDateFormat("HH:mm", Locale.CHINA).format(now))
        val conn = getSystemService(CONNECTIVITY_SERVICE) as ConnectivityManager
        val caps = conn.getNetworkCapabilities(conn.activeNetwork)
        val network = when {
            caps == null -> "离线"
            caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_WIFI) -> "Wi-Fi"
            else -> "网络已连接"
        }
        val battery = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val level = battery?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
        val scale = battery?.getIntExtra(BatteryManager.EXTRA_SCALE, -1) ?: -1
        val charge = if (level >= 0 && scale > 0) "   电量 ${level * 100 / scale}%" else ""
        status.showText("$network$charge   ·   Agent 未连接")
    }

    private fun separator() = View(this).apply {
        minimumHeight = dp(1)
        setBackgroundColor(border)
    }

    private fun tasks(): MutableList<String> {
        val stored = JSONArray(prefs.getString("tasks", "[]"))
        return MutableList(stored.length()) { stored.getString(it) }
    }

    private fun saveTasks(items: List<String>) {
        prefs.edit().putString("tasks", JSONArray(items).toString()).apply()
    }

    private fun assistant() = column().apply {
        val input = EditText(this@LauncherActivity).apply {
            hint = "一句话整理今天"
            contentDescription = "AI 指令"
            setTextColor(ink)
            setHintTextColor(muted)
            textSize = 15f
            setSingleLine()
            imeOptions = EditorInfo.IME_FLAG_NO_EXTRACT_UI or EditorInfo.IME_FLAG_NO_FULLSCREEN
            filters = arrayOf(InputFilter.LengthFilter(150))
            minHeight = dp(48)
            setPadding(dp(14), 0, dp(14), 0)
            background = shape(surface, surface, 22)
        }
        val form = row().apply { gravity = Gravity.CENTER_VERTICAL }
        weighted(form, input, 1f)
        form.addView(button("整理今天", true) {
            val cmd = input.text.toString().trim()
            (getSystemService(INPUT_METHOD_SERVICE) as InputMethodManager)
                .hideSoftInputFromWindow(input.windowToken, 0)
            if (cmd.isEmpty()) summarizeToday() else respond(cmd)
        }, LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(8) })
        input.setOnEditorActionListener { _, action, event ->
            if (action == EditorInfo.IME_ACTION_DONE ||
                (event?.keyCode == KeyEvent.KEYCODE_ENTER && event.action == KeyEvent.ACTION_UP)) {
                form.getChildAt(1).performClick()
                true
            } else false
        }
        add(this, form)
        if (response.isNotEmpty()) {
            val result = card()
            val header = row().apply { gravity = Gravity.CENTER_VERTICAL }
            weighted(header, text("今日速览", 18f, ink, true), 1f)
            header.addView(button("收起") {
                summarySequence++
                response = ""
                render()
            })
            add(result, header)
            add(result, text(response, 15f, ink).apply {
                accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
                setLineSpacing(dp(4).toFloat(), 1f)
            }, 4)
            add(this, result, 10)
        }
        isFocusableInTouchMode = true
        requestFocus()
    }

    private fun respond(command: String) {
        val cleaned = command.trimEnd('。', '！', '!', '？', '?')
        if (cleaned in setOf("整理今天", "一句话整理今天", "帮我整理今天", "看看今天有什么", "汇总今天")) {
            summarizeToday()
            return
        }
        summarySequence++
        response = when {
            cleaned == "查看待办" -> tasks().joinToString("、").ifEmpty { "暂无待办。" }
            cleaned == "现在几点" -> SimpleDateFormat("HH:mm", Locale.CHINA).format(Date())
            cleaned.startsWith("添加待办 ") -> {
                val item = cleaned.removePrefix("添加待办 ").trim()
                if (item.isEmpty()) "请输入待办内容。"
                else {
                    saveTasks(tasks().apply { add(item) })
                    "已添加：$item"
                }
            }
            else -> "可用指令：整理今天、添加待办、查看待办、现在几点。"
        }
        render()
    }

    private data class ScheduleItem(val title: String, val start: Long, val end: Long, val allDay: Boolean)
    private data class Schedule(val source: String, val items: List<ScheduleItem>)

    private fun todayKey(): String = SimpleDateFormat("yyyy-MM-dd", Locale.ROOT).format(Date())

    private fun hasCalendarPermission() = checkSelfPermission(Manifest.permission.READ_CALENDAR) ==
        PackageManager.PERMISSION_GRANTED

    private fun snapshot(): Schedule? {
        return try {
            val saved = JSONObject(prefs.getString("calendarSnapshot", "{}"))
            if (saved.optString("date") != todayKey()) return null
            val list = saved.getJSONArray("events")
            val items = (0 until list.length()).map { index ->
                val item = list.getJSONObject(index)
                ScheduleItem(item.getString("title"), item.optLong("start"), item.optLong("end"), item.getBoolean("allDay"))
            }
            Schedule(saved.getString("source"), items)
        } catch (_: org.json.JSONException) {
            null
        }
    }

    private fun systemSchedule(): Schedule? {
        if (!hasCalendarPermission()) return null
        val calendars = CalendarContract.Calendars.CONTENT_URI
        val visible = CalendarContract.Calendars.VISIBLE
        val hasCalendar = contentResolver.query(calendars, arrayOf(CalendarContract.Calendars._ID),
            "$visible=1", null, null)?.use { it.moveToFirst() } ?: false
        if (!hasCalendar) return null
        val midnight = Calendar.getInstance().apply {
            set(Calendar.HOUR_OF_DAY, 0)
            set(Calendar.MINUTE, 0)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
        }
        val tomorrow = (midnight.clone() as Calendar).apply { add(Calendar.DAY_OF_YEAR, 1) }
        val start = midnight.timeInMillis
        val end = tomorrow.timeInMillis
        val utcMidnight = Calendar.getInstance(TimeZone.getTimeZone("UTC")).apply {
            clear()
            set(midnight.get(Calendar.YEAR), midnight.get(Calendar.MONTH), midnight.get(Calendar.DAY_OF_MONTH))
        }.timeInMillis
        val utcEnd = utcMidnight + 86_400_000L
        val instanceUri = CalendarContract.Instances.CONTENT_URI.buildUpon().apply {
            ContentUris.appendId(this, minOf(start, utcMidnight))
            ContentUris.appendId(this, maxOf(end, utcEnd))
        }.build()
        val cols = arrayOf("title", "begin", "end", "allDay", "eventStatus", "selfAttendeeStatus")
        val items = mutableListOf<ScheduleItem>()
        contentResolver.query(instanceUri, cols, "$visible=1", null, "begin ASC")?.use { cursor ->
            while (cursor.moveToNext() && items.size < 100) {
                if (cursor.getInt(4) == CalendarContract.Events.STATUS_CANCELED ||
                    cursor.getInt(5) == CalendarContract.Attendees.ATTENDEE_STATUS_DECLINED) continue
                val startAt = cursor.getLong(1)
                val endAt = maxOf(startAt + 1, cursor.getLong(2))
                val allDay = cursor.getInt(3) != 0
                val (from, to) = if (allDay) utcMidnight to utcEnd else start to end
                if (startAt < to && endAt > from) items.add(
                    ScheduleItem(cursor.getString(0) ?: "未命名日程", startAt, endAt, allDay)
                )
            }
        } ?: return null
        return Schedule("平板系统日历", items)
    }

    private fun summarizeToday() {
        val sequence = ++summarySequence
        response = "正在读取日程和待办…"
        render()
        Thread {
            val system = try { systemSchedule() } catch (_: RuntimeException) { null }
            val schedule = system ?: snapshot()
            val todos = tasks()
            val clock = SimpleDateFormat("HH:mm", Locale.CHINA)
            val dayFormat = SimpleDateFormat("M月d日 EEEE", Locale.CHINA)
            val summary = buildString {
                appendLine(dayFormat.format(Date()))
                appendLine()
                if (schedule == null) {
                    appendLine("日程 · 暂无可读来源")
                    appendLine("在「设置」授权系统日历，或导入当天的日程。")
                } else {
                    appendLine("日程 · ${schedule.items.size} 项（${schedule.source}）")
                    if (schedule.items.isEmpty()) appendLine("今天没有日程。")
                    val dateFormat = SimpleDateFormat("yyyy-MM-dd", Locale.ROOT)
                    val today = todayKey()
                    fun timeLabel(time: Long): String {
                        val date = Date(time)
                        return if (dateFormat.format(date) == today) clock.format(date)
                        else SimpleDateFormat("M/d HH:mm", Locale.CHINA).format(date)
                    }
                    for (event in schedule.items.sortedWith(compareBy({ !it.allDay }, { it.start }))) {
                        val whenText = if (event.allDay) "全天"
                        else if (event.end > event.start) "${timeLabel(event.start)}–${timeLabel(event.end)}"
                        else timeLabel(event.start)
                        appendLine("$whenText  ${event.title}")
                    }
                }
                appendLine()
                appendLine("待办 · ${todos.size} 项未完成（平板本地）")
                if (todos.isEmpty()) append("暂无未完成待办。")
                else todos.forEachIndexed { index, title -> appendLine("${index + 1}. $title") }
            }.trimEnd()
            handler.post {
                if (!isDestroyed && sequence == summarySequence) {
                    response = summary
                    render()
                }
            }
        }.start()
    }

    private fun importCalendar() {
        val picker = Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("application/json")
        try {
            startActivityForResult(picker, calendarImport)
        } catch (_: android.content.ActivityNotFoundException) {
            Toast.makeText(this, "系统没有可用的文件选择器", Toast.LENGTH_SHORT).show()
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != calendarImport || resultCode != RESULT_OK) return
        val uri = data?.data ?: return
        val imported = runCatching {
            contentResolver.openInputStream(uri)!!.bufferedReader(Charsets.UTF_8).use { reader ->
                val buffer = CharArray(4096)
                val value = StringBuilder()
                while (true) {
                    val count = reader.read(buffer)
                    if (count < 0) break
                    require(value.length + count <= 65_536)
                    value.append(buffer, 0, count)
                }
                JSONObject(value.toString()).also { doc ->
                    require(doc.getInt("version") == 1 && doc.getString("date") == todayKey())
                    val events = doc.getJSONArray("events")
                    require(events.length() <= 100)
                    for (i in 0 until events.length()) {
                        val event = events.getJSONObject(i)
                        require(event.getString("title").length in 1..500)
                        if (!event.getBoolean("allDay")) require(event.getLong("start") > 0)
                    }
                    require(doc.getString("source").length in 1..32)
                }
            }
        }.getOrNull()
        if (imported == null) {
            Toast.makeText(this, "日程文件无效，或日期不是今天", Toast.LENGTH_LONG).show()
            return
        }
        prefs.edit().putString("calendarSnapshot", imported.toString()).apply()
        settingsExpanded = false
        summarizeToday()
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, results)
        if (requestCode == calendarPermission && hasCalendarPermission()) {
            settingsExpanded = false
            summarizeToday()
        }
    }

    private fun life() = column().apply {
        val heading = row().apply { gravity = Gravity.CENTER_VERTICAL }
        weighted(heading, text("日程与待办", 19f, ink, true), 1f)
        heading.addView(button("添加", true) { addTaskDialog() })
        add(this, heading)
        val items = tasks()
        val calendarLabel = snapshot()?.source ?: if (hasCalendarPermission()) "已允许读取系统日历" else "日历未连接"
        add(this, text("$calendarLabel  ·  ${items.size} 项本地待办", 14f, muted), 3)
        items.forEachIndexed { index, item ->
            add(this, button("完成  $item") {
                saveTasks(items.apply { removeAt(index) })
                render()
            }, 8)
        }
    }

    private fun addTaskDialog() {
        val input = EditText(this).apply {
            setSingleLine()
            imeOptions = EditorInfo.IME_FLAG_NO_EXTRACT_UI or EditorInfo.IME_FLAG_NO_FULLSCREEN
            filters = arrayOf(InputFilter.LengthFilter(120))
        }
        AlertDialog.Builder(this).setTitle("添加待办").setView(input)
            .setNegativeButton("取消", null).setPositiveButton("添加") { _, _ ->
                val value = input.text.toString().trim()
                if (value.isNotEmpty()) {
                    saveTasks(tasks().apply { add(value) })
                    render()
                }
            }.show()
    }

    private fun activities(category: String): List<ResolveInfo> {
        val intent = Intent(Intent.ACTION_MAIN).addCategory(category)
        return activityCache.getOrPut(category) {
            packageManager.queryIntentActivities(intent, 0)
                .filter { it.activityInfo.packageName != packageName }
                .map { it to it.loadLabel(packageManager).toString().lowercase(Locale.ROOT) }
                .sortedBy { it.second }.map { it.first }
        }
    }

    private fun openApp(app: ResolveInfo, category: String) {
        val component = ComponentName(app.activityInfo.packageName, app.activityInfo.name)
        try {
            startActivity(Intent(Intent.ACTION_MAIN).addCategory(category).setComponent(component)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED))
        } catch (_: android.content.ActivityNotFoundException) {
            Toast.makeText(this, "应用已不可用", Toast.LENGTH_SHORT).show()
        } catch (_: SecurityException) {
            Toast.makeText(this, "系统未允许打开该应用", Toast.LENGTH_SHORT).show()
        }
    }

    private fun dashboardHero() = column().apply {
        setPadding(0, dp(13), 0, dp(9))
        heroTime = text("", if (resources.configuration.screenWidthDp >= 900) 96f else 70f, ink).apply {
            typeface = Typeface.create("sans-serif-light", Typeface.NORMAL)
            letterSpacing = -.06f
            includeFontPadding = false
        }
        add(this, heroTime!!)
        add(this, text(SimpleDateFormat("M月d日  EEEE", Locale.CHINA).format(Date()), 19f, ink, true), 5)
    }

    private data class MediaApp(val title: String, val pkg: String, val description: String)

    private fun media() = column().apply {
        add(this, text("影音与阅读", 17f, ink, true))
        val installed = activities(Intent.CATEGORY_LAUNCHER).associateBy { it.activityInfo.packageName }
        val strip = row()
        listOf(
            MediaApp("PiliPlus", "com.example.piliplus", "视频"),
            MediaApp("阅读", "com.legado.app.release", "书架")
        ).forEachIndexed { index, item ->
            val app = installed[item.pkg]
            val tile = button(if (app != null) item.description else "未安装") {
                if (app != null) openApp(app, Intent.CATEGORY_LAUNCHER)
            }.apply {
                isEnabled = app != null
                contentDescription = item.title + if (app == null) "，未安装" else "，" + item.description
                setPadding(dp(3), dp(8), dp(3), dp(7))
                compoundDrawablePadding = dp(4)
                app?.let { resolved ->
                    val key = resolved.activityInfo.packageName
                    val state = iconCache[key]
                    val loaded = state?.newDrawable(resources) ?: resolved.loadIcon(packageManager).also {
                        it.constantState?.let { saved -> iconCache[key] = saved }
                    }
                    loaded.mutate()
                }?.let { icon ->
                    icon.setBounds(0, 0, dp(35), dp(35))
                    setCompoundDrawablesRelative(null, icon, null, null)
                }
            }
            weighted(strip, tile, 1f, if (index == 0) 0 else 6)
        }
        add(this, strip, 8)
    }

    private fun apps() = card().apply {
        add(this, text("应用列表", 19f, ink, true))
        val installed = activities(Intent.CATEGORY_LAUNCHER)
        if (installed.isEmpty()) add(this, text("没有可显示的应用", 14f, muted), 8)
        installed.chunked(3).forEach { group ->
            val line = row()
            group.forEachIndexed { i, app ->
                weighted(line, button(app.loadLabel(packageManager).toString()) {
                    openApp(app, Intent.CATEGORY_LAUNCHER)
                }, 1f, if (i == 0) 0 else 8)
            }
            repeat(3 - group.size) { weighted(line, View(this@LauncherActivity), 1f, 8) }
            add(this, line, 8)
        }
    }

    private fun openLittleHome() {
        val uri = Uri.parse("https://little-home.tail7e66d7.ts.net/")
        try {
            startActivity(Intent(Intent.ACTION_VIEW, uri).addCategory(Intent.CATEGORY_BROWSABLE))
        } catch (_: android.content.ActivityNotFoundException) {
            Toast.makeText(this, "请安装可打开网页的浏览器", Toast.LENGTH_SHORT).show()
        }
    }

    private fun wallpaperSelection(now: Long = System.currentTimeMillis()): Int {
        val selected = prefs.getInt("wallpaper", 0).coerceIn(wallpaperNames.indices)
        if (!prefs.getBoolean("wallpaperAuto", false)) return selected
        val elapsed = (now - prefs.getLong("wallpaperEpoch", now)).coerceAtLeast(0)
        return (selected + ((elapsed / hourMillis) % wallpaperNames.size).toInt()) % wallpaperNames.size
    }

    private fun refreshWallpaper() {
        val view = wallpaperView ?: return
        val next = wallpaperSelection()
        if (wallpaperIndex != next || wallpaperBitmap == null) {
            wallpaperBitmap = assets.open("wallpapers/$next.jpg").use { stream ->
                BitmapFactory.decodeStream(stream, null, BitmapFactory.Options().apply {
                    inPreferredConfig = Bitmap.Config.RGB_565
                })
            }
            wallpaperIndex = next
        }
        if ((view.drawable as? BitmapDrawable)?.bitmap !== wallpaperBitmap) view.setImageBitmap(wallpaperBitmap)
    }

    private fun saveWallpaper(index: Int, automatic: Boolean) {
        prefs.edit().putInt("wallpaper", index).putBoolean("wallpaperAuto", automatic)
            .putLong("wallpaperEpoch", System.currentTimeMillis()).apply()
        render()
    }

    private fun wallpaperPicker() {
        val content = column().apply { setPadding(dp(14), dp(8), dp(14), dp(10)) }
        val scroll = ScrollView(this).apply { addView(content) }
        val selected = wallpaperSelection()
        val automatic = prefs.getBoolean("wallpaperAuto", false)
        val dialog = AlertDialog.Builder(this).setTitle("选择壁纸").setView(scroll)
            .setNegativeButton("关闭", null).create()
        wallpaperNames.chunked(2).forEachIndexed { rowIndex, pair ->
            val line = row()
            pair.forEachIndexed { columnIndex, name ->
                val index = rowIndex * 2 + columnIndex
                val tile = button(name, selected == index) {
                    dialog.dismiss()
                    saveWallpaper(index, automatic)
                }.apply {
                    val thumbnail = assets.open("wallpapers/$index-preview.jpg").use(BitmapFactory::decodeStream)
                    if (thumbnail != null) {
                        val preview = BitmapDrawable(resources, thumbnail)
                        preview.setBounds(0, 0, dp(112), dp(84))
                        setCompoundDrawablesRelative(null, preview, null, null)
                        compoundDrawablePadding = dp(5)
                    }
                    setPadding(dp(5), dp(8), dp(5), dp(8))
                }
                weighted(line, tile, 1f, if (columnIndex == 0) 0 else 8)
            }
            add(content, line, 8)
        }
        dialog.show()
    }

    private fun quote() = column().apply {
        val choices = listOf(
            "知之者不如好之者，好之者不如乐之者。" to "《论语·雍也》",
            "纸上得来终觉浅，绝知此事要躬行。" to "陆游《冬夜读书示子聿》",
            "不积跬步，无以至千里。" to "《荀子·劝学》",
            "欲穷千里目，更上一层楼。" to "王之涣《登鹳雀楼》",
            "海内存知己，天涯若比邻。" to "王勃《送杜少府之任蜀州》",
            "问渠那得清如许？为有源头活水来。" to "朱熹《观书有感》",
            "千磨万击还坚劲，任尔东西南北风。" to "郑燮《竹石》"
        )
        val day = java.util.Calendar.getInstance().get(java.util.Calendar.DAY_OF_YEAR)
        val (line, source) = choices[(day - 1) % choices.size]
        setPadding(dp(12), dp(10), dp(12), dp(10))
        background = shape(surface, surface, 18)
        add(this, text(line, 16f, ink, true))
        add(this, text(source, 13f, muted), 4)
    }

    private fun controller(): MediaController? {
        val manager = getSystemService(MEDIA_SESSION_SERVICE) as MediaSessionManager
        return try {
            val sessions = manager.getActiveSessions(ComponentName(this, PlaybackAccess::class.java))
                .filter { it.packageName == ncrustPackage }
            sessions.maxByOrNull { session ->
                val metadata = session.metadata
                val state = session.playbackState
                (if (metadata?.getLong(MediaMetadata.METADATA_KEY_DURATION) ?: 0L > 0L) 4 else 0) +
                    (if (metadata?.description?.title != null) 2 else 0) +
                    (if ((state?.actions ?: 0L) and PlaybackState.ACTION_SEEK_TO != 0L) 2 else 0) +
                    (if (state?.state == PlaybackState.STATE_PLAYING) 1 else 0) +
                    (if ((state?.activeQueueItemId ?: -1L) >= 0L) 1 else 0)
            }
        } catch (_: SecurityException) {
            null
        }
    }

    private fun playbackAccessEnabled(): Boolean {
        val enabled = Settings.Secure.getString(contentResolver, "enabled_notification_listeners").orEmpty()
        val listener = ComponentName(this, PlaybackAccess::class.java)
        return enabled.split(':').any { ComponentName.unflattenFromString(it) == listener }
    }

    private fun trackKey(metadata: MediaMetadata?): String? {
        if (metadata == null) return null
        return listOf(metadata.getString(MediaMetadata.METADATA_KEY_MEDIA_ID), metadata.description.title,
            metadata.description.subtitle, metadata.getLong(MediaMetadata.METADATA_KEY_DURATION)).joinToString("|")
    }

    private fun positionText(ms: Long): String {
        val seconds = ms.coerceAtLeast(0L) / 1000
        return if (seconds < 3600) String.format(Locale.ROOT, "%d:%02d", seconds / 60, seconds % 60)
        else String.format(Locale.ROOT, "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }

    private fun playbackPosition(state: PlaybackState?): Long {
        val base = state?.position?.coerceAtLeast(0L) ?: 0L
        if (state?.state != PlaybackState.STATE_PLAYING || state.lastPositionUpdateTime <= 0) return base
        val delta = (SystemClock.elapsedRealtime() - state.lastPositionUpdateTime).coerceAtLeast(0L)
        return (base + (delta * state.playbackSpeed).toLong()).coerceAtLeast(0L)
    }

    private fun artwork(metadata: MediaMetadata?, track: String?) {
        if (metadata == null || track == null) {
            artworkKey = null
            artworkBitmap = null
            coverView?.setImageDrawable(null)
            return
        }
        val uri = metadata.description.iconUri ?: sequenceOf(
            MediaMetadata.METADATA_KEY_ART_URI, MediaMetadata.METADATA_KEY_ALBUM_ART_URI
        ).mapNotNull { metadata.getString(it) }.firstOrNull()?.let(Uri::parse)
        val bitmap = metadata.description.iconBitmap
        val key = "$track|${uri.orEmpty()}|${bitmap?.width}x${bitmap?.height}"
        if (key != artworkKey) {
            artworkKey = key
            artworkBitmap = bitmap?.let {
                if (it.width <= 240 && it.height <= 240) it
                else {
                    val ratio = 240f / maxOf(it.width, it.height)
                    Bitmap.createScaledBitmap(it, (it.width * ratio).toInt().coerceAtLeast(1),
                        (it.height * ratio).toInt().coerceAtLeast(1), true)
                }
            }
            if (artworkBitmap == null && uri != null && uri.scheme in listOf("content", "https")) {
                Thread {
                    val loaded = loadArtwork(uri)
                    handler.post {
                        if (artworkKey == key) {
                            artworkBitmap = loaded
                            coverView?.setImageBitmap(loaded)
                        }
                    }
                }.start()
            }
        }
        val view = coverView ?: return
        if ((view.drawable as? BitmapDrawable)?.bitmap !== artworkBitmap) view.setImageBitmap(artworkBitmap)
    }

    private fun Uri?.orEmpty() = this?.toString().orEmpty()

    private fun loadArtwork(uri: Uri): Bitmap? {
        return try {
            fun read(stream: java.io.InputStream): Bitmap? = stream.use {
                val output = java.io.ByteArrayOutputStream()
                val buffer = ByteArray(8192)
                while (true) {
                    val count = it.read(buffer)
                    if (count < 0) break
                    if (output.size() + count > 1_500_000) return null
                    output.write(buffer, 0, count)
                }
                val bytes = output.toByteArray()
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
                if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
                var sample = 1
                while (maxOf(bounds.outWidth, bounds.outHeight) / sample > 320) sample *= 2
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size,
                    BitmapFactory.Options().apply { inSampleSize = sample })
            }
            if (uri.scheme == "content") contentResolver.openInputStream(uri)?.let { read(it) }
            else {
                val connection = URL(uri.toString()).openConnection() as HttpsURLConnection
                connection.connectTimeout = 2500
                connection.readTimeout = 2500
                connection.instanceFollowRedirects = false
                try {
                    if (connection.responseCode == 200 &&
                        connection.contentType?.startsWith("image/") == true) read(connection.inputStream) else null
                } finally {
                    connection.disconnect()
                }
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun refreshPlayer() {
        if (playerTitle == null) return
        val permitted = playbackAccessEnabled()
        val player = if (permitted) controller() else null
        val metadata = player?.metadata
        val state = player?.playbackState
        val track = trackKey(metadata)
        if (track != shownTrack) {
            shownTrack = track
            dragging = false
            seekTarget = null
        }
        val title = metadata?.description?.title
        val artist = metadata?.getString(MediaMetadata.METADATA_KEY_ARTIST) ?: metadata?.description?.subtitle
        val playing = state?.state == PlaybackState.STATE_PLAYING
        playerTitle?.showText(title ?: "Ncrust")
        playerDetail?.showText(when {
            !permitted -> "连接歌曲信息后显示封面和进度"
            player == null -> "在 Ncrust 开始播放"
            else -> artist ?: "歌手未知"
        })
        playerToggle?.showText(if (player == null) "播放 / 暂停" else if (playing) "暂停" else "播放")
        accessButton?.visibility = if (permitted) View.GONE else View.VISIBLE
        artwork(metadata, track)
        durationMs = metadata?.getLong(MediaMetadata.METADATA_KEY_DURATION)?.coerceAtLeast(0L) ?: 0L
        seekBar?.isEnabled = durationMs > 0 && (state?.actions ?: 0L) and PlaybackState.ACTION_SEEK_TO != 0L
        durationView?.showText(if (durationMs > 0) positionText(durationMs) else "—")
        if (!dragging) {
            val current = playbackPosition(state)
            val pending = seekTarget
            if (pending != null && (SystemClock.elapsedRealtime() >= seekUntil ||
                    kotlin.math.abs(current - pending) < 1000L)) seekTarget = null
            val position = (seekTarget ?: current).coerceAtMost(durationMs)
            seekBar?.progress = if (durationMs > 0) (position * 1000 / durationMs).toInt() else 0
            elapsedView?.showText(if (durationMs > 0) positionText(position) else "—")
        }
    }

    private fun seekTo(progress: Int, track: String?) {
        val player = controller() ?: return
        val metadata = player.metadata
        val duration = metadata?.getLong(MediaMetadata.METADATA_KEY_DURATION) ?: 0L
        val state = player.playbackState
        if (duration <= 0 || track == null || track != trackKey(metadata) ||
            (state?.actions ?: 0L) and PlaybackState.ACTION_SEEK_TO == 0L) return
        val target = duration * progress / 1000
        player.transportControls.seekTo(target)
        seekTarget = target
        seekUntil = SystemClock.elapsedRealtime() + 1500
        refreshPlayer()
    }

    private fun controlPlayback(key: Int) {
        val permitted = playbackAccessEnabled()
        val player = if (permitted) controller() else null
        if (player != null) {
            val controls = player.transportControls
            when (key) {
                KeyEvent.KEYCODE_MEDIA_PREVIOUS -> controls.skipToPrevious()
                KeyEvent.KEYCODE_MEDIA_NEXT -> controls.skipToNext()
                else -> if (player.playbackState?.state == PlaybackState.STATE_PLAYING) controls.pause() else controls.play()
            }
        } else if (permitted) {
            Toast.makeText(this, "请先在 Ncrust 开始播放", Toast.LENGTH_SHORT).show()
        } else {
            val audio = getSystemService(AUDIO_SERVICE) as AudioManager
            audio.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, key))
            audio.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_UP, key))
        }
        handler.postDelayed({ refreshPlayer() }, 250)
    }

    private fun music() = column().apply {
        val heading = row().apply { gravity = Gravity.CENTER_VERTICAL }
        weighted(heading, text("音乐", 19f, ink, true), 1f)
        heading.addView(button("打开 Ncrust") {
            val app = activities(Intent.CATEGORY_LAUNCHER).firstOrNull { it.activityInfo.packageName == ncrustPackage }
            if (app != null) openApp(app, Intent.CATEGORY_LAUNCHER)
            else Toast.makeText(this@LauncherActivity, "Ncrust 未安装", Toast.LENGTH_SHORT).show()
        })
        add(this, heading)
        playerTitle = text("Ncrust", 17f, ink, true).apply {
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        playerDetail = text("", 13f, muted).apply {
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        coverView = ImageView(this@LauncherActivity).apply {
            background = shape(well, well, 12)
            clipToOutline = true
            scaleType = ImageView.ScaleType.CENTER_CROP
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        val summary = row().apply { gravity = Gravity.CENTER_VERTICAL }
        summary.addView(coverView, LinearLayout.LayoutParams(dp(58), dp(58)))
        val labels = column()
        add(labels, playerTitle!!)
        add(labels, playerDetail!!, 2)
        weighted(summary, labels, 1f, 10)
        add(this, summary, 4)

        seekBar = SeekBar(this@LauncherActivity).apply {
            max = 1000
            minimumHeight = dp(48)
            contentDescription = "Ncrust 播放进度"
            progressTintList = ColorStateList.valueOf(accent)
            thumbTintList = ColorStateList.valueOf(accent)
            setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
                override fun onStartTrackingTouch(bar: SeekBar) {
                    dragging = true
                    dragTrack = shownTrack
                }
                override fun onProgressChanged(bar: SeekBar, value: Int, fromUser: Boolean) {
                    if (!fromUser || durationMs <= 0) return
                    elapsedView?.text = positionText(durationMs * value / 1000)
                    if (!dragging) seekTo(value, shownTrack)
                }
                override fun onStopTrackingTouch(bar: SeekBar) {
                    dragging = false
                    seekTo(bar.progress, dragTrack)
                    dragTrack = null
                }
            })
        }
        add(this, seekBar!!)
        val time = row()
        elapsedView = text("—", 12f, muted)
        durationView = text("—", 12f, muted).apply { gravity = Gravity.END }
        weighted(time, elapsedView!!, 1f)
        weighted(time, durationView!!, 1f)
        add(this, time)

        val controls = row()
        weighted(controls, button("上一首") { controlPlayback(KeyEvent.KEYCODE_MEDIA_PREVIOUS) }, 1f)
        playerToggle = button("播放 / 暂停", true) { controlPlayback(KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE) }
        weighted(controls, playerToggle!!, 1.45f, 5)
        weighted(controls, button("下一首") { controlPlayback(KeyEvent.KEYCODE_MEDIA_NEXT) }, 1f, 5)
        add(this, controls, 7)
        accessButton = button("连接 Ncrust 歌曲信息") {
            AlertDialog.Builder(this@LauncherActivity).setTitle("歌曲信息")
                .setMessage("Android 需要你在系统设置中授予 Little AI OS 通知访问权限。桌面用它读取 Ncrust 的媒体会话。")
                .setNegativeButton("取消", null).setPositiveButton("打开设置") { _, _ ->
                    startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
                }.show()
        }
        add(this, accessButton!!, 5)
    }

    private fun settingsPanel() = card().apply {
        add(this, text("桌面设置", 21f, ink, true))
        val auto = prefs.getBoolean("wallpaperAuto", false)
        val wallpaperSettings = row()
        weighted(wallpaperSettings, button("壁纸 · " + wallpaperNames[wallpaperSelection()]) { wallpaperPicker() }, 1f)
        weighted(wallpaperSettings, button(if (auto) "每小时轮换：开" else "每小时轮换：关", auto) {
            saveWallpaper(wallpaperSelection(), !auto)
        }, 1f, 8)
        add(this, wallpaperSettings, 8)
        val calendarSettings = row()
        weighted(calendarSettings, button("读取系统日历") {
            if (hasCalendarPermission()) {
                settingsExpanded = false
                summarizeToday()
            } else requestPermissions(arrayOf(Manifest.permission.READ_CALENDAR), calendarPermission)
        }, 1f)
        weighted(calendarSettings, button("导入今日日程") { importCalendar() }, 1f, 8)
        add(this, calendarSettings, 8)
        val themes = arrayOf("跟随系统", "浅色", "深色")
        val theme = prefs.getInt("theme", 0)
        add(this, button("外观 · ${themes[theme]}") {
            AlertDialog.Builder(this@LauncherActivity).setTitle("桌面外观")
                .setSingleChoiceItems(themes, theme) { dialog, index ->
                    prefs.edit().putInt("theme", index).apply()
                    dialog.dismiss()
                    render()
                }.setNegativeButton("取消", null).show()
        }, 10)
        add(this, button("选择默认桌面") { startActivity(Intent(Settings.ACTION_HOME_SETTINGS)) }, 10)
        add(this, button("打开其他桌面") {
            val homes = activities(Intent.CATEGORY_HOME)
            if (homes.isEmpty()) Toast.makeText(this@LauncherActivity, "未找到其他桌面", Toast.LENGTH_SHORT).show()
            else AlertDialog.Builder(this@LauncherActivity).setTitle("打开其他桌面")
                .setItems(homes.map { it.loadLabel(packageManager).toString() }.toTypedArray()) { _, index ->
                    openApp(homes[index], Intent.CATEGORY_HOME)
                }.show()
        }, 8)
    }
}
