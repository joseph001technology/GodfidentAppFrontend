package com.example.godfident_flutter

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.database.Cursor
import android.database.DatabaseUtils
import android.database.sqlite.SQLiteConstraintException
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import java.util.concurrent.Executors

/**
 * Online Videos (saved links to videos that stay on Instagram / TikTok / Facebook / YouTube ...).
 *
 *  - STORAGE: a small SQLite database in the app's private storage (godfident_online_videos.db).
 *    Android's own SQLite - no extra library. Since Online Videos moved to the Godfident account (Django/PostgreSQL),
 *    this database is only a CACHE of the account's records (plus titles / thumbnail addresses, which can be looked
 *    up again) and the place where shared links wait until they have been saved to the account. It stores no video files.
 *  - SHARE: receives ACTION_SEND text from Android's share menu. The share first lands in the screenless
 *    ShareReceiverActivity (the only share filter, see AndroidManifest.xml), which forwards it to MainActivity;
 *    this plugin reads it there and hands it to Dart. Works when Godfident is closed (the intent that started
 *    MainActivity is read when the plugin attaches) and when it is open (onNewIntent).
 *  - CONNECTIVITY: tells Dart when the phone gains/loses internet, so thumbnails and playback
 *    resume by themselves.
 *  - OPENING: opens a link in the platform's own app (YouTube, Instagram, TikTok, Facebook ...), or in the browser
 *    when no such app can handle it. Godfident never plays online videos itself.
 *
 * Nothing in this file touches the network or the Godfident server (that is done from Dart).
 * Registered from MainActivity.configureFlutterEngine; it does not touch any other feature.
 */
class OnlineVideoPlugin : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler,
    PluginRegistry.NewIntentListener {

    companion object {
        const val CHANNEL = "com.godfident/online_videos"
    }

    private var ctx: Context? = null
    private var activity: Activity? = null
    private var binding: ActivityPluginBinding? = null
    private var channel: MethodChannel? = null
    private var db: OvDb? = null
    private val io = Executors.newSingleThreadExecutor() // one thread: database calls never overlap
    private val main = Handler(Looper.getMainLooper())

    private var netCallback: ConnectivityManager.NetworkCallback? = null
    private var lastOnline: Boolean? = null

    // ───────────── plugin lifecycle ─────────────

    override fun onAttachedToEngine(b: FlutterPlugin.FlutterPluginBinding) {
        ctx = b.applicationContext
        db = OvDb(b.applicationContext)
        channel = MethodChannel(b.binaryMessenger, CHANNEL).also { it.setMethodCallHandler(this) }
        registerNetwork()
    }

    override fun onDetachedFromEngine(b: FlutterPlugin.FlutterPluginBinding) {
        unregisterNetwork()
        channel?.setMethodCallHandler(null)
        channel = null
        io.shutdown()
        try { db?.close() } catch (_: Exception) {}
        db = null
        ctx = null
    }

    override fun onAttachedToActivity(b: ActivityPluginBinding) {
        activity = b.activity
        binding = b
        b.addOnNewIntentListener(this)
        // Godfident was started by a share while it was closed: the starting intent carries the text.
        handleIntent(b.activity.intent)
    }

    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()

    override fun onReattachedToActivityForConfigChanges(b: ActivityPluginBinding) = onAttachedToActivity(b)

    override fun onDetachedFromActivity() {
        binding?.removeOnNewIntentListener(this)
        binding = null
        activity = null
    }

    /** Godfident was already open and a share arrived. */
    override fun onNewIntent(intent: Intent): Boolean {
        handleIntent(intent)
        return false // let MainActivity and the other plugins see the intent too
    }

    // ───────────── share intake ─────────────

    /**
     * Only plain-text shares (what Instagram, TikTok, Facebook and YouTube send for "Share link").
     * Everything else (the app's normal launch, alarm / session intents ...) is ignored, so the
     * existing launch behaviour is untouched.
     */
    private fun handleIntent(intent: Intent?) {
        if (intent == null) return
        val action = intent.action
        if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE) return
        // Re-opened from the recent-apps list: the old share intent comes back. Do not save it again.
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return

        val textParts = mutableListOf<String>()

        // 1. EXTRA_TEXT as CharSequence or String
        val extraText = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()
            ?: intent.getStringExtra(Intent.EXTRA_TEXT)
        if (!extraText.isNullOrBlank()) textParts.add(extraText)

        // 1b. EXTRA_TEXT list for SEND_MULTIPLE
        intent.getCharSequenceArrayListExtra(Intent.EXTRA_TEXT)?.forEach { cs ->
            if (!cs.isNullOrBlank()) textParts.add(cs.toString())
        }
        intent.getStringArrayListExtra(Intent.EXTRA_TEXT)?.forEach { s ->
            if (!s.isNullOrBlank()) textParts.add(s)
        }

        // 2. Data URI
        intent.dataString?.takeIf { it.isNotBlank() }?.let { textParts.add(it) }

        // 3. ClipData
        intent.clipData?.let { cd ->
            for (i in 0 until cd.itemCount) {
                val item = cd.getItemAt(i)
                item.text?.toString()?.takeIf { it.isNotBlank() }?.let { textParts.add(it) }
                item.uri?.toString()?.takeIf { it.isNotBlank() }?.let { textParts.add(it) }
            }
        }

        // 4. EXTRA_STREAM if URI
        if (intent.hasExtra(Intent.EXTRA_STREAM)) {
            @Suppress("DEPRECATION")
            val stream = intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
            if (stream != null && (stream.scheme == "http" || stream.scheme == "https")) {
                textParts.add(stream.toString())
            }
        }

        if (textParts.isEmpty()) return
        val text = textParts.distinct().joinToString(" ")
        val subject = intent.getStringExtra(Intent.EXTRA_SUBJECT)
            ?: intent.getStringExtra(Intent.EXTRA_TITLE)
            ?: ""

        android.util.Log.d("GodfidentShare", "[OnlineVideoPlugin] Received share intent: text='$text', subject='$subject'")

        // Consume it, so a re-delivered intent (process restore, rotation) is not handled twice.
        intent.action = null
        intent.removeExtra(Intent.EXTRA_TEXT)

        // Written to the database at once, so the link survives being signed out, offline, or the app being
        // killed before it is saved to the account. Dart removes it (ackShare) only after it was saved.
        val d = db ?: return
        try {
            io.execute {
                try { d.enqueueShare(text, subject) } catch (_: Exception) {}
                // Dart may not be running yet (cold start): it asks by itself when it starts. If it is, this wakes it.
                main.post { try { channel?.invokeMethod("shared", null) } catch (_: Exception) {} }
            }
        } catch (_: Exception) {}
    }

    // ───────────── connectivity ─────────────

    private fun isOnlineNow(): Boolean {
        val c = ctx ?: return true
        val cm = c.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return true
        return try {
            if (Build.VERSION.SDK_INT >= 23) {
                val n = cm.activeNetwork
                val caps = if (n == null) null else cm.getNetworkCapabilities(n)
                caps != null &&
                    caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
                    caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
            } else {
                @Suppress("DEPRECATION")
                cm.activeNetworkInfo?.isConnected == true
            }
        } catch (_: SecurityException) {
            true // cannot tell: do not block the person
        }
    }

    private fun pushOnline(online: Boolean) {
        if (lastOnline == online) return
        lastOnline = online
        main.post { try { channel?.invokeMethod("connectivity", online) } catch (_: Exception) {} }
    }

    private fun registerNetwork() {
        try {
            val c = ctx ?: return
            val cm = c.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return
            val cb = object : ConnectivityManager.NetworkCallback() {
                override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
                    pushOnline(
                        caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
                            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
                    )
                }

                override fun onLost(network: Network) {
                    pushOnline(isOnlineNow())
                }
            }
            cm.registerNetworkCallback(
                NetworkRequest.Builder().addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET).build(), cb
            )
            netCallback = cb
        } catch (_: Exception) {
            // Needs ACCESS_NETWORK_STATE (declared in the manifest). Without it Dart simply asks isOnline on demand.
        }
    }

    private fun unregisterNetwork() {
        try {
            val cb = netCallback ?: return
            (ctx?.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager)?.unregisterNetworkCallback(cb)
        } catch (_: Exception) {}
        netCallback = null
    }

    // ───────────── opening ─────────────

    private fun httpUri(raw: String): Uri? {
        val u = try { Uri.parse(raw) } catch (_: Exception) { return null }
        return if (u.scheme == "https" || u.scheme == "http") u else null
    }

    /** The platform's own app for a link's host (tried first, by package name, so it works on every Android version). */
    private fun appPackagesFor(uri: Uri): List<String> {
        val h = (uri.host ?: "").lowercase().removePrefix("www.")
        fun on(vararg d: String) = d.any { h == it || h.endsWith(".$it") }
        return when {
            on("youtube.com", "youtu.be") -> listOf("com.google.android.youtube")
            on("instagram.com", "instagr.am") -> listOf("com.instagram.android")
            on("tiktok.com") -> listOf("com.zhiliaoapp.musically", "com.ss.android.ugc.trill")
            on("facebook.com", "fb.watch", "fb.com") -> listOf("com.facebook.katana", "com.facebook.lite")
            on("vimeo.com") -> listOf("com.vimeo.android.videoapp")
            else -> emptyList()
        }
    }

    /**
     * Opens the link where it lives. Returns "app", "browser" or "failed".
     *  1. the platform's own app, if it is installed and accepts the link;
     *  2. Android 11+: any NON-browser app that handles this kind of link (App Links / deep links);
     *  3. the phone's default browser.
     * The video is never played inside Godfident and nothing is downloaded.
     */
    private fun openExternal(url: String): String {
        val uri = httpUri(url) ?: return "failed"
        val from: Context = activity ?: ctx ?: return "failed"

        fun launch(i: Intent): Boolean {
            i.addCategory(Intent.CATEGORY_BROWSABLE)
            if (activity == null) i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            return try {
                from.startActivity(i)
                true
            } catch (_: ActivityNotFoundException) {
                false
            } catch (_: SecurityException) {
                false
            }
        }

        for (pkg in appPackagesFor(uri)) {
            if (launch(Intent(Intent.ACTION_VIEW, uri).setPackage(pkg))) return "app"
        }
        if (Build.VERSION.SDK_INT >= 30) {
            // Throws ActivityNotFoundException (caught above) when only browsers could open the link.
            if (launch(Intent(Intent.ACTION_VIEW, uri).addFlags(Intent.FLAG_ACTIVITY_REQUIRE_NON_BROWSER))) return "app"
        }
        return if (launch(Intent(Intent.ACTION_VIEW, uri))) "browser" else "failed"
    }

    // ───────────── method channel ─────────────

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "page" -> dbCall(result) {
                it.page(
                    call.argument<Int>("offset") ?: 0,
                    (call.argument<Int>("limit") ?: 24).coerceIn(1, 100),
                    call.argument<String>("scope") ?: "all",
                    call.argument<String>("collectionId")
                )
            }
            "add" -> dbCall(result) {
                it.add(
                    call.argument<String>("id") ?: "",
                    call.argument<String>("url") ?: "",
                    call.argument<String>("key") ?: "",
                    call.argument<String>("platform") ?: "other",
                    call.argument<String>("title"),
                    call.argument<String>("thumbUrl"),
                    call.argument<String>("collectionId")
                )
            }
            "get" -> dbCall(result) { it.get(call.argument<String>("id") ?: "") }
            "remove" -> dbCall(result) { it.remove(call.argument<String>("id") ?: "") }
            "setCollection" -> dbCall(result) {
                it.setCollection(call.argument<String>("id") ?: "", call.argument<String>("collectionId"))
            }
            "rename" -> dbCall(result) {
                it.rename(call.argument<String>("id") ?: "", call.argument<String>("title") ?: "")
            }
            "saveMeta" -> dbCall(result) {
                it.saveMeta(
                    call.argument<String>("id") ?: "",
                    call.argument<String>("title"),
                    call.argument<String>("thumbUrl"),
                    call.argument<Int>("state") ?: 0
                )
            }
            "collections" -> dbCall(result) { it.collections() }
            "createCollection" -> dbCall(result) {
                it.createCollection(call.argument<String>("id") ?: "", call.argument<String>("name") ?: "")
            }
            "renameCollection" -> dbCall(result) {
                it.renameCollection(call.argument<String>("id") ?: "", call.argument<String>("name") ?: "")
            }
            "deleteCollection" -> dbCall(result) { it.deleteCollection(call.argument<String>("id") ?: "") }

            "upsertRemote" -> dbCall(result) {
                @Suppress("UNCHECKED_CAST")
                it.upsertRemote((call.argument<List<Map<String, Any?>>>("items")) ?: emptyList())
            }
            "syncCollections" -> dbCall(result) {
                @Suppress("UNCHECKED_CAST")
                it.syncCollections((call.argument<List<Map<String, Any?>>>("collections")) ?: emptyList())
            }
            "clearCache" -> dbCall(result) { it.clearCache() }

            "takePendingShare" -> dbCall(result) { it.nextShare((call.argument<Number>("afterId") ?: 0).toLong()) }
            "ackShare" -> dbCall(result) { it.ackShare((call.argument<Number>("id") ?: 0).toLong()) }
            "pendingShareCount" -> dbCall(result) { it.pendingShareCount() }
            "isOnline" -> result.success(isOnlineNow())
            "openExternal" -> result.success(openExternal(call.argument<String>("url") ?: ""))
            else -> result.notImplemented()
        }
    }

    /** Runs a database call off the main thread and answers on the main thread. */
    private fun dbCall(result: MethodChannel.Result, work: (OvDb) -> Any?) {
        val d = db
        if (d == null) {
            result.error("no_db", "Online videos database is not ready.", null)
            return
        }
        try {
            io.execute {
                try {
                    val out = work(d)
                    main.post { result.success(out) }
                } catch (e: Throwable) {
                    main.post { result.error("db", e.message, null) }
                }
            }
        } catch (e: Throwable) {
            result.error("db", e.message, null)
        }
    }
}

/**
 * The Online Videos database - a CACHE of the person's account (the server is the source of truth).
 *
 *  videos          one row per saved link, with the id the server gave it. dedupe_key is UNIQUE: the same video
 *                  can never appear twice, however the link was shared (the key is worked out in Dart, see
 *                  video_link.dart). title / thumb_url / meta_state are regenerable presentation data kept only here.
 *  collections     the person's collections. Deleting one never deletes videos (their collection_id becomes NULL).
 *  pending_shares  links received from the share menu that are not saved to the account yet (signed out / offline).
 *                  A row is deleted only after the server accepted the link.
 *
 * Paging is done here with LIMIT / OFFSET, so opening the library reads one page of rows, not all of them.
 */
private class OvDb(c: Context) : SQLiteOpenHelper(c.applicationContext, "godfident_online_videos.db", null, 2) {

    companion object {
        private const val COLS = "id, url, platform, title, thumb_url, collection_id, added_at, meta_state, title_edited"
    }

    override fun onConfigure(db: SQLiteDatabase) {
        super.onConfigure(db)
        db.setForeignKeyConstraintsEnabled(true)
    }

    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL("CREATE TABLE collections (id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, created_at INTEGER NOT NULL)")
        db.execSQL("CREATE UNIQUE INDEX idx_collections_name ON collections(name COLLATE NOCASE)")
        db.execSQL(
            "CREATE TABLE videos (" +
                "id TEXT PRIMARY KEY NOT NULL, " +
                "url TEXT NOT NULL, " +
                "dedupe_key TEXT NOT NULL UNIQUE, " +
                "platform TEXT NOT NULL, " +
                "title TEXT, " +
                "thumb_url TEXT, " +
                "collection_id TEXT REFERENCES collections(id) ON DELETE SET NULL, " +
                "added_at INTEGER NOT NULL, " +
                "meta_state INTEGER NOT NULL DEFAULT 0, " +
                "title_edited INTEGER NOT NULL DEFAULT 0)"
        )
        db.execSQL("CREATE INDEX idx_videos_added ON videos(added_at DESC, id DESC)")
        db.execSQL("CREATE INDEX idx_videos_collection ON videos(collection_id, added_at DESC)")
        createPending(db)
    }

    private fun createPending(db: SQLiteDatabase) {
        db.execSQL(
            "CREATE TABLE IF NOT EXISTS pending_shares (" +
                "id INTEGER PRIMARY KEY AUTOINCREMENT, text TEXT NOT NULL, subject TEXT NOT NULL, created_at INTEGER NOT NULL)"
        )
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
        // Never drop anything here; only add.
        if (oldVersion < 2) createPending(db)
    }

    private fun str(c: Cursor, i: Int): String? = if (c.isNull(i)) null else c.getString(i)

    private fun row(c: Cursor): Map<String, Any?> = mapOf(
        "id" to c.getString(0),
        "url" to c.getString(1),
        "platform" to c.getString(2),
        "title" to str(c, 3),
        "thumbUrl" to str(c, 4),
        "collectionId" to str(c, 5),
        "addedAt" to c.getLong(6),
        "metaState" to c.getInt(7),
        "titleEdited" to c.getInt(8)
    )

    // ───────────── videos ─────────────

    fun page(offset: Int, limit: Int, scope: String, collectionId: String?): Map<String, Any?> {
        val where: String
        val args: Array<String>
        when (scope) {
            "collection" -> { where = "WHERE collection_id = ?"; args = arrayOf(collectionId ?: "") }
            "none" -> { where = "WHERE collection_id IS NULL"; args = emptyArray() }
            else -> { where = ""; args = emptyArray() }
        }
        val rd = readableDatabase
        val items = ArrayList<Map<String, Any?>>()
        // One extra row tells whether there is a next page without a second query.
        rd.rawQuery(
            "SELECT $COLS FROM videos $where ORDER BY added_at DESC, id DESC LIMIT ? OFFSET ?",
            args + arrayOf((limit + 1).toString(), offset.toString())
        ).use { c -> while (c.moveToNext()) items.add(row(c)) }
        val hasMore = items.size > limit
        if (hasMore) items.removeAt(items.size - 1)
        val total = DatabaseUtils.longForQuery(rd, "SELECT COUNT(*) FROM videos $where", args)
        return mapOf("items" to items, "hasMore" to hasMore, "total" to total)
    }

    fun get(id: String): Map<String, Any?>? {
        readableDatabase.rawQuery("SELECT $COLS FROM videos WHERE id = ?", arrayOf(id)).use { c ->
            return if (c.moveToFirst()) row(c) else null
        }
    }

    private fun byKey(key: String): Map<String, Any?>? {
        readableDatabase.rawQuery("SELECT $COLS FROM videos WHERE dedupe_key = ?", arrayOf(key)).use { c ->
            return if (c.moveToFirst()) row(c) else null
        }
    }

    private fun collectionExists(id: String): Boolean =
        DatabaseUtils.longForQuery(readableDatabase, "SELECT COUNT(*) FROM collections WHERE id = ?", arrayOf(id)) > 0

    /** Saves a link, or reports the one already saved. Never needs a title, thumbnail or the network. */
    fun add(
        id: String, url: String, key: String, platform: String,
        title: String?, thumbUrl: String?, collectionId: String?
    ): Map<String, Any?> {
        if (id.isEmpty() || url.isEmpty() || key.isEmpty()) throw IllegalArgumentException("empty link")
        byKey(key)?.let { return mapOf("status" to "duplicate", "video" to it) }

        val cv = ContentValues()
        cv.put("id", id)
        cv.put("url", url)
        cv.put("dedupe_key", key)
        cv.put("platform", platform)
        if (!title.isNullOrBlank()) cv.put("title", title.trim()) else cv.putNull("title")
        if (!thumbUrl.isNullOrBlank()) cv.put("thumb_url", thumbUrl) else cv.putNull("thumb_url")
        if (collectionId != null && collectionExists(collectionId)) cv.put("collection_id", collectionId) else cv.putNull("collection_id")
        cv.put("added_at", System.currentTimeMillis())
        cv.put("meta_state", 0)
        cv.put("title_edited", 0)

        val rowId = try {
            writableDatabase.insertOrThrow("videos", null, cv)
        } catch (_: SQLiteConstraintException) {
            -1L // lost a race to the same key: report it as a duplicate below
        }
        if (rowId == -1L) {
            byKey(key)?.let { return mapOf("status" to "duplicate", "video" to it) }
            throw IllegalStateException("could not save")
        }
        val saved = get(id) ?: throw IllegalStateException("saved row not found")
        return mapOf("status" to "added", "video" to saved)
    }

    fun remove(id: String): Boolean = writableDatabase.delete("videos", "id = ?", arrayOf(id)) > 0

    fun setCollection(id: String, collectionId: String?): Boolean {
        val cv = ContentValues()
        if (collectionId != null && collectionExists(collectionId)) cv.put("collection_id", collectionId) else cv.putNull("collection_id")
        return writableDatabase.update("videos", cv, "id = ?", arrayOf(id)) > 0
    }

    /** The person's own title. Empty = go back to the platform's title (looked up again later). */
    fun rename(id: String, title: String): Boolean {
        val t = title.trim()
        val cv = ContentValues()
        if (t.isEmpty()) {
            cv.putNull("title"); cv.put("title_edited", 0); cv.put("meta_state", 0)
        } else {
            cv.put("title", t.take(200)); cv.put("title_edited", 1)
        }
        return writableDatabase.update("videos", cv, "id = ?", arrayOf(id)) > 0
    }

    /** What the one-time lookup found. A platform title never replaces one the person typed. */
    fun saveMeta(id: String, title: String?, thumbUrl: String?, state: Int): Boolean {
        val wd = writableDatabase
        val cv = ContentValues()
        cv.put("meta_state", state)
        if (!thumbUrl.isNullOrBlank()) cv.put("thumb_url", thumbUrl)
        val n = wd.update("videos", cv, "id = ?", arrayOf(id))
        if (!title.isNullOrBlank()) {
            wd.execSQL("UPDATE videos SET title = ? WHERE id = ? AND title_edited = 0", arrayOf(title.trim().take(200), id))
        }
        return n > 0
    }

    // ───────────── cache of the account's records ─────────────

    /**
     * Stores records fetched from the server and returns the stored rows (with the title / thumbnail the phone already
     * had). The server decides the id, link, platform, collection, date and the title the person typed; the phone keeps
     * ownership of the regenerable title / thumbnail / lookup state.
     */
    fun upsertRemote(items: List<Map<String, Any?>>): List<Map<String, Any?>> {
        val wd = writableDatabase
        val out = ArrayList<Map<String, Any?>>()
        wd.beginTransaction()
        try {
            for (m in items) {
                val id = m["id"] as? String ?: continue
                val url = m["url"] as? String ?: continue
                val key = m["key"] as? String ?: continue
                val platform = m["platform"] as? String ?: "other"
                val collectionId = (m["collectionId"] as? String)?.takeIf { collectionExists(it) }
                val custom = (m["customTitle"] as? String)?.trim().orEmpty()
                val addedAt = (m["addedAt"] as? Number)?.toLong() ?: System.currentTimeMillis()

                // An older row for the same video under another id (saved before accounts): the server's row wins.
                wd.delete("videos", "dedupe_key = ? AND id <> ?", arrayOf(key, id))

                val existing = get(id)
                val cv = ContentValues()
                cv.put("url", url)
                cv.put("dedupe_key", key)
                cv.put("platform", platform)
                cv.put("added_at", addedAt)
                if (collectionId != null) cv.put("collection_id", collectionId) else cv.putNull("collection_id")
                if (existing == null) {
                    cv.put("id", id)
                    val hint = (m["titleHint"] as? String)?.trim().orEmpty()
                    val title = if (custom.isNotEmpty()) custom else hint
                    if (title.isNotEmpty()) cv.put("title", title.take(200)) else cv.putNull("title")
                    cv.put("title_edited", if (custom.isNotEmpty()) 1 else 0)
                    val thumb = (m["thumbHint"] as? String)?.trim().orEmpty()
                    if (thumb.isNotEmpty()) cv.put("thumb_url", thumb) else cv.putNull("thumb_url")
                    cv.put("meta_state", 0)
                    wd.insertOrThrow("videos", null, cv)
                } else {
                    if (custom.isNotEmpty()) {
                        cv.put("title", custom.take(200)); cv.put("title_edited", 1)
                    } else if ((existing["titleEdited"] as? Int) == 1) {
                        // The title was renamed back to nothing on another phone: look the platform's title up again.
                        cv.putNull("title"); cv.put("title_edited", 0); cv.put("meta_state", 0)
                    }
                    wd.update("videos", cv, "id = ?", arrayOf(id))
                }
                get(id)?.let { out.add(it) }
            }
            wd.setTransactionSuccessful()
        } finally {
            wd.endTransaction()
        }
        return out
    }

    /** Makes the cached collections match the server's list. Videos of a removed collection become "not sorted". */
    fun syncCollections(list: List<Map<String, Any?>>): Boolean {
        val wd = writableDatabase
        wd.beginTransaction()
        try {
            val keep = HashSet<String>()
            for (m in list) {
                val id = m["id"] as? String ?: continue
                val name = (m["name"] as? String)?.trim()?.take(60) ?: continue
                keep.add(id)
                // A different local collection with the same name would break the unique name index.
                wd.execSQL("UPDATE videos SET collection_id = NULL WHERE collection_id IN (SELECT id FROM collections WHERE name = ? COLLATE NOCASE AND id <> ?)", arrayOf(name, id))
                wd.delete("collections", "name = ? COLLATE NOCASE AND id <> ?", arrayOf(name, id))
                val cv = ContentValues()
                cv.put("name", name)
                if (wd.update("collections", cv, "id = ?", arrayOf(id)) == 0) {
                    cv.put("id", id); cv.put("created_at", System.currentTimeMillis())
                    wd.insertOrThrow("collections", null, cv)
                }
            }
            val stale = ArrayList<String>()
            wd.rawQuery("SELECT id FROM collections", null).use { c -> while (c.moveToNext()) if (!keep.contains(c.getString(0))) stale.add(c.getString(0)) }
            for (id in stale) {
                wd.execSQL("UPDATE videos SET collection_id = NULL WHERE collection_id = ?", arrayOf(id))
                wd.delete("collections", "id = ?", arrayOf(id))
            }
            wd.setTransactionSuccessful()
            return true
        } finally {
            wd.endTransaction()
        }
    }

    /** Sign-out / another account: forget the cached library. Shares waiting to be saved are NOT touched. */
    fun clearCache(): Boolean {
        val wd = writableDatabase
        wd.beginTransaction()
        try {
            wd.delete("videos", null, null)
            wd.delete("collections", null, null)
            wd.setTransactionSuccessful()
            return true
        } finally {
            wd.endTransaction()
        }
    }

    // ───────────── shares waiting to be saved ─────────────

    /** Keeps a received share until it is saved. Capped, and the same text twice is kept once. */
    fun enqueueShare(text: String, subject: String) {
        val wd = writableDatabase
        val now = System.currentTimeMillis()
        wd.delete("pending_shares", "created_at < ?", arrayOf((now - 30L * 24 * 3600 * 1000).toString()))
        if (DatabaseUtils.longForQuery(wd, "SELECT COUNT(*) FROM pending_shares WHERE text = ?", arrayOf(text)) > 0) return
        val cv = ContentValues()
        cv.put("text", text); cv.put("subject", subject); cv.put("created_at", now)
        wd.insert("pending_shares", null, cv)
        wd.execSQL("DELETE FROM pending_shares WHERE id NOT IN (SELECT id FROM pending_shares ORDER BY id DESC LIMIT 20)")
    }

    /** The oldest waiting share with an id above [afterId], or null. It stays stored until [ackShare]. */
    fun nextShare(afterId: Long): Map<String, Any?>? {
        readableDatabase.rawQuery(
            "SELECT id, text, subject FROM pending_shares WHERE id > ? ORDER BY id ASC LIMIT 1", arrayOf(afterId.toString())
        ).use { c ->
            return if (c.moveToFirst()) mapOf("id" to c.getLong(0), "text" to c.getString(1), "subject" to c.getString(2)) else null
        }
    }

    fun ackShare(id: Long): Boolean = writableDatabase.delete("pending_shares", "id = ?", arrayOf(id.toString())) > 0

    fun pendingShareCount(): Long = DatabaseUtils.longForQuery(readableDatabase, "SELECT COUNT(*) FROM pending_shares", null)

    // ───────────── collections ─────────────

    fun collections(): Map<String, Any?> {
        val rd = readableDatabase
        val list = ArrayList<Map<String, Any?>>()
        rd.rawQuery(
            "SELECT c.id, c.name, COUNT(v.id) FROM collections c " +
                "LEFT JOIN videos v ON v.collection_id = c.id GROUP BY c.id ORDER BY c.name COLLATE NOCASE", null
        ).use { c -> while (c.moveToNext()) list.add(mapOf("id" to c.getString(0), "name" to c.getString(1), "count" to c.getInt(2))) }
        val total = DatabaseUtils.longForQuery(rd, "SELECT COUNT(*) FROM videos", null)
        val unsorted = DatabaseUtils.longForQuery(rd, "SELECT COUNT(*) FROM videos WHERE collection_id IS NULL", null)
        return mapOf("collections" to list, "total" to total, "unsorted" to unsorted)
    }

    /** Creates a collection. A name that already exists (any capitalisation) returns the existing one. */
    fun createCollection(id: String, name: String): Map<String, Any?> {
        val n = name.trim().take(60)
        if (id.isEmpty() || n.isEmpty()) throw IllegalArgumentException("empty name")
        readableDatabase.rawQuery("SELECT id, name FROM collections WHERE name = ? COLLATE NOCASE", arrayOf(n)).use { c ->
            if (c.moveToFirst()) return mapOf("id" to c.getString(0), "name" to c.getString(1), "count" to 0)
        }
        val cv = ContentValues()
        cv.put("id", id); cv.put("name", n); cv.put("created_at", System.currentTimeMillis())
        writableDatabase.insertOrThrow("collections", null, cv)
        return mapOf("id" to id, "name" to n, "count" to 0)
    }

    fun renameCollection(id: String, name: String): Boolean {
        val n = name.trim().take(60)
        if (n.isEmpty()) return false
        val cv = ContentValues()
        cv.put("name", n)
        return try {
            writableDatabase.update("collections", cv, "id = ?", arrayOf(id)) > 0
        } catch (_: SQLiteConstraintException) {
            false // another collection already has that name
        }
    }

    /** Removes the collection only. Its videos stay saved and become "not sorted". */
    fun deleteCollection(id: String): Boolean {
        val wd = writableDatabase
        wd.beginTransaction()
        try {
            val cv = ContentValues()
            cv.putNull("collection_id")
            wd.update("videos", cv, "collection_id = ?", arrayOf(id))
            val n = wd.delete("collections", "id = ?", arrayOf(id))
            wd.setTransactionSuccessful()
            return n > 0
        } finally {
            wd.endTransaction()
        }
    }
}
