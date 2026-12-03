import com.example.godfident_flutter.SiteMatcher as New

var failures = 0
fun check(label: String, got: Boolean, want: Boolean) {
    if (got != want) { failures++; println("FAIL  $label  got=$got want=$want") }
}
fun both(label: String, host: String, domains: Set<String>, kw: Set<String>, want: Boolean) {
    check("NEW dns  $label", New.isBlocked(host, domains, kw), want)
}

fun main() {
    val none = emptySet<String>()

    // ---- 1. The reported problem: harmless sites blocked by short words ----
    val kw = setOf("ass", "sex", "tit", "anal", "porn*", "free movies", "gay", "nude")
    val harmless = listOf(
        "classic-songs.com", "bass-music.net", "assets.pinterest.com", "static.assets.spotify.com",
        "essex.ac.uk", "title.example.org", "analytics.google.com", "www.soundcloud.com", "genius.com",
        "i.scdn.co", "open.spotify.com", "music.youtube.com", "cdn.instagram.com", "scontent-lhr8-1.cdninstagram.com",
        "graph.facebook.com", "pbs.twimg.com", "mmg.whatsapp.net", "cdn4.cdn-telegram.org", "azlyrics.com",
        "passport.example.com", "massive.example.com", "grassroots.example.org", "gaymer.example.com".replace("gaymer","games"),
        "mixcloud.com", "audiomack.com", "boomplay.com", "tiktok.com", "snapchat.com", "x.com",
    )
    for (h in harmless) {
        both("harmless $h", h, none, kw, false)
    }

    // ---- 2. Things that SHOULD still be blocked by word ----
    both("sex exact", "sex-videos.com", none, kw, true)
    both("porn prefix", "pornhub.com", none, kw, true)
    both("porn sub", "www.megaporn.com".replace("megaporn","porn"), none, kw, true)
    both("phrase spaced", "watch-free-movies-online.net", none, kw, true)
    both("phrase joined", "freemovies.to", none, kw, true)
    both("phrase joined+ needs star", "freemoviesonline.to", none, kw, false)
    both("phrase joined+ with star", "freemoviesonline.to", none, setOf("free movies*"), true)
    both("tld word", "something.sex", none, kw, true)
    both("plural", "sexes.example.com", none, kw, true)
    both("star prefix pornography", "pornography.example.com", none, kw, true)
    both("no star = exact only", "pornhub.com", none, setOf("porn"), false)
    both("no star exact", "porn.example.com", none, setOf("porn"), true)
    both("star not corner", "corner.example.com", none, setOf("porn*"), false)
    both("star not corn", "popcorn.example.com", none, setOf("corn*"), false)

    // ---- 3. Explicit domains + groups unchanged ----
    val yt = setOf("youtube.com")
    both("domain", "youtube.com", yt, none, true)
    both("domain sub", "m.youtube.com", yt, none, true)
    both("group cdn", "rr3---sn-abc.googlevideo.com", yt, none, true)
    both("not other", "notyoutube.com", yt, none, false)
    both("not other2", "youtube.com.evil.example", yt, none, false)
    both("spotify untouched", "open.spotify.com", yt, none, false)
    both("tiktok group", "v16m.tiktokcdn.com", setOf("tiktok.com"), none, true)
    both("x.com not box.com", "box.com", setOf("x.com"), none, false)
    both("x.com group t.co", "t.co", setOf("x.com"), none, true)
    both("instagram vs fb", "graph.facebook.com", setOf("instagram.com"), none, false)

    // ---- 4. The phone must stay usable ----
    val risky = setOf("play", "google", "cloud", "connect", "check")
    for (h in listOf("play.google.com", "connectivitycheck.gstatic.com", "mtalk.google.com", "www.googleapis.com",
        "godfidentappbackend.onrender.com", "time.android.com", "d1234.cloudfront.net", "ocsp.digicert.com"))
        both("essential $h", h, none, risky, false)
    // explicit careless entries are ignored for essentials
    both("careless gstatic", "connectivitycheck.gstatic.com", setOf("gstatic.com"), none, false)
    both("careless googleapis", "fcm.googleapis.com", setOf("googleapis.com"), none, false)
    // block google.com explicitly: search blocked, but sign-in / FCM / Play keep working
    both("google search", "www.google.com", setOf("google.com"), none, true)
    both("google accounts ok", "accounts.google.com", setOf("google.com"), none, false)
    // structural words as keywords are ignored
    both("kw com", "example.com", none, setOf("com", "www", "net"), false)
    // DoH names still forced to fall back while protection is on
    both("doh", "dns.google", yt, none, true)
    both("doh off", "dns.google", none, none, false)

    // ---- 5. Typed searches / address bar ----
    fun typed(label: String, text: String, want: Boolean) = check("NEW typed $label", New.hasBlockedWord(text, kw), want)
    typed("classic songs", "classic songs 2024", false)
    typed("assignment", "assignment help", false)
    typed("essex", "essex university", false)
    typed("title", "movie title", false)
    typed("sex", "sex", true)
    typed("porn", "best porn sites", true)
    typed("phrase", "Free   Movies online", true)
    typed("phrase hyphen", "free-movies", true)
    typed("phrase pct", "free%20movies", true)
    typed("phrase plus", "free+movies", true)
    typed("joined", "freemovies", true)
    check("NEW typed single word of phrase", New.hasBlockedWord("free songs", kw), false)
    check("NEW typed movies only", New.hasBlockedWord("movies", kw), false)
    // non-Latin keywords fall back to text matching
    check("NEW arabic kw", New.hasBlockedWord("ابحث عن إباحي الآن", setOf("إباحي")), true)
    check("NEW arabic no", New.hasBlockedWord("ابحث عن اغاني", setOf("إباحي")), false)
    check("NEW cjk", New.hasBlockedWord("我想看色情视频", setOf("色情")), true)

    // address bar
    fun addr(label: String, text: String, d: Set<String>, k: Set<String>, want: Boolean) =
        check("NEW addr $label", New.addressBlocked(text, d, k), want)
    addr("url blocked domain", "https://www.youtube.com/watch?v=1", yt, none, true)
    addr("url kw in path", "https://example.com/watch/free-movies", none, kw, true)
    addr("url harmless", "https://example.com/classic-songs", none, kw, false)
    addr("music site", "https://www.azlyrics.com/", yt, kw, false)
    addr("search text", "free movies", none, kw, true)
    addr("empty", "  ", yt, kw, false)

    // tiny keywords are ignored entirely
    check("NEW short kw", New.hasBlockedWord("ab cd", setOf("ab")), false)

    println(if (failures == 0) "ALL CHECKS PASSED" else "$failures FAILURES")
    if (failures > 0) kotlin.system.exitProcess(1)
}
