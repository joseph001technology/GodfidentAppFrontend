package com.example.godfident_flutter

/**
 * Decides WHAT is blocked. Pure Kotlin on purpose (no Android classes), so the exact
 * same rules can be compiled and tested on any computer.
 *
 * Why this exists: the first version squashed an address into one string of letters and
 * blocked it if a blocked word appeared ANYWHERE inside. Short words then matched the middle
 * of ordinary names: "ass" hit "class", "bass", "assets", "classic-songs"; "sex" hit "essex";
 * "tit" hit "title". Every phone-wide lookup (song sites, social-media CDNs, app servers) was
 * checked that way, so harmless sites were blocked and the phone felt broken.
 *
 * Now a blocked WORD only matches WHOLE words:
 *   - the text is cut into words at every character that is not a letter or digit
 *     ("free-movies.com/watch?q=a+b" -> free, movies, com, watch, q, a, b);
 *   - the word must equal a word exactly, or its plural: "sex" blocks "sex-videos.com" and "sexes.net",
 *     not "essex.ac.uk"; "anal" blocks "anal.example", not "analytics.google.com";
 *   - to ALSO block longer words that start with it, end it with a star: "porn*" blocks "pornhub"
 *     and "pornography" (but still not "corner"). This is explicit on purpose: short words
 *     are the ones that appear inside harmless names, so the person decides where it is worth it;
 *   - a phrase ("free movies") matches those words one after another, or joined ("freemovies");
 *   - words that are not plain a-z / 0-9 (Arabic, Chinese, accents ...) are matched as text,
 *     because those scripts do not put spaces between words.
 *
 * Hosts the phone needs to work at all (Google/Apple/Microsoft system services, push messages,
 * connectivity checks, big CDNs, Godfident's own server) are NEVER blocked by a word, and an
 * explicit entry for one of them is ignored, so a careless entry cannot cut the phone off.
 */
object SiteMatcher {

    // ───────────────────────── words ─────────────────────────

    private val PERCENT_ESCAPE = Regex("%[0-9a-fA-F]{2}")

    /** Lower-case words: each run of letters/digits. Percent-escapes ("%20") count as separators. */
    fun words(text: String): List<String> {
        val out = ArrayList<String>()
        val sb = StringBuilder()
        for (ch in PERCENT_ESCAPE.replace(text, " ").lowercase()) {
            if (ch.isLetterOrDigit()) {
                sb.append(ch)
            } else if (sb.isNotEmpty()) {
                out.add(sb.toString())
                sb.setLength(0)
            }
        }
        if (sb.isNotEmpty()) out.add(sb.toString())
        return out
    }

    /** Parts of every web address. Blocking one of these as a "word" would block half the internet. */
    private val STRUCTURAL_WORDS = setOf(
        "www", "www2", "www3", "com", "net", "org", "edu", "gov", "http", "https", "html", "htm", "php",
        "api", "cdn", "static", "assets",
    )

    private class Keyword(val parts: List<String>, val joined: String, val plainLatin: Boolean, val prefix: Boolean)

    private fun compile(raw: String): Keyword? {
        val prefix = raw.trim().endsWith("*")
        val parts = words(raw)
        val joined = parts.joinToString("")
        val plainLatin = joined.all { it in 'a'..'z' || it in '0'..'9' }
        // Latin words need 3+ letters (shorter ones sit inside far too many names);
        // 2 characters is a whole word in Chinese, Japanese, Korean ...
        if (joined.length < (if (plainLatin) 3 else 2)) return null
        if (parts.size == 1 && parts[0] in STRUCTURAL_WORDS) return null
        return Keyword(parts, joined, plainLatin, prefix)
    }

    /** [token] is [word] or its plural; with [prefix] (keyword ended with a star) also any word starting with it. */
    private fun wordMatches(token: String, word: String, prefix: Boolean): Boolean =
        token == word || token == word + "s" || token == word + "es" || (prefix && token.startsWith(word))

    private fun matchesAsWords(tokens: List<String>, k: Keyword): Boolean {
        // 1. one word is the whole keyword written without spaces ("freemovies")
        for (t in tokens) if (wordMatches(t, k.joined, k.prefix)) return true
        // 2. a phrase: its words one after another ("free" "movies")
        val n = k.parts.size
        if (n > 1) {
            var i = 0
            while (i + n <= tokens.size) {
                var ok = true
                for (j in 0 until n) {
                    val t = tokens[i + j]
                    val w = k.parts[j]
                    val good = if (j == n - 1) wordMatches(t, w, k.prefix) else t == w
                    if (!good) { ok = false; break }
                }
                if (ok) return true
                i++
            }
        }
        return false
    }

    /** True if [text] (a host name, a typed address or a search) contains a blocked word or phrase. */
    fun hasBlockedWord(text: String, keywords: Set<String>): Boolean {
        if (keywords.isEmpty() || text.isBlank()) return false
        val tokens = words(text)
        if (tokens.isEmpty()) return false
        var joinedText: String? = null
        for (raw in keywords) {
            val k = compile(raw) ?: continue
            if (k.plainLatin) {
                if (matchesAsWords(tokens, k)) return true
            } else {
                val all = joinedText ?: tokens.joinToString("").also { joinedText = it }
                if (all.contains(k.joined)) return true
            }
        }
        return false
    }

    // ───────────────────────── hosts ─────────────────────────

    fun cleanDomain(raw: String): String =
        raw.lowercase().trim().removePrefix("http://").removePrefix("https://")
            .substringBefore('/').substringBefore('?').substringBefore(':').removePrefix("www.").trimEnd('.')

    /** [h] is [d] or a sub-domain of it. */
    fun sameOrSub(h: String, d: String): Boolean = h == d || h.endsWith(".$d")

    /**
     * Names the phone itself depends on. Keep in step with `RestrictionStore.neverBlock` (Dart),
     * which refuses these when typed so the person is told why.
     */
    private val ESSENTIAL_HOSTS = setOf(
        // Google / Android: connectivity checks, push messages (FCM), Play, sign-in, system services
        "googleapis.com", "gstatic.com", "gvt1.com", "gvt2.com", "android.com", "pki.goog",
        "play.google.com", "mtalk.google.com", "clients3.google.com", "clients4.google.com",
        "android.clients.google.com", "accounts.google.com",
        // Apple
        "apple.com", "icloud.com", "mzstatic.com",
        // Microsoft
        "microsoft.com", "msftconnecttest.com", "windowsupdate.com",
        // Phone makers
        "samsung.com", "samsungapps.com", "xiaomi.com", "miui.com", "hicloud.com", "huawei.com",
        // Certificates and time
        "digicert.com", "letsencrypt.org", "ntp.org",
        // Shared CDNs / hosting that thousands of apps (including this one) use
        "cloudflare.com", "cloudfront.net", "akamaized.net", "akamaihd.net", "fastly.net", "amazonaws.com",
        "firebaseio.com", "firebaseapp.com",
        // Godfident's own server
        "godfidentappbackend.onrender.com",
    )

    fun isEssential(host: String): Boolean {
        val h = host.lowercase().trimEnd('.')
        return ESSENTIAL_HOSTS.any { sameOrSub(h, it) }
    }

    /**
     * Sites that load from several domains. Blocking the main name alone lets the
     * rest of the site (or its app) keep working, which is why some sites seemed
     * "half blocked". Blocking any name in a group blocks the whole group.
     */
    private val SITE_GROUPS: List<Set<String>> = listOf(
        setOf("tiktok.com", "tiktokv.com", "tiktokcdn.com", "tiktokcdn-us.com", "tiktokcdn-eu.com", "ttwstatic.com", "byteoversea.com", "ibytedtos.com", "musical.ly"),
        setOf("youtube.com", "youtu.be", "ytimg.com", "youtube-nocookie.com", "googlevideo.com", "youtubekids.com", "yt.be"),
        setOf("instagram.com", "cdninstagram.com", "instagr.am", "ig.me"),
        setOf("facebook.com", "fb.com", "fb.me", "fbcdn.net", "facebook.net", "fbsbx.com", "messenger.com", "m.me"),
        setOf("twitter.com", "x.com", "t.co", "twimg.com"),
        setOf("snapchat.com", "sc-cdn.net", "snap-dev.net", "snapkit.com"),
        setOf("reddit.com", "redd.it", "redditmedia.com", "redditstatic.com"),
        setOf("netflix.com", "nflxvideo.net", "nflximg.net", "nflxext.com", "nflxso.net"),
        setOf("twitch.tv", "ttvnw.net", "jtvnw.net", "twitchcdn.net"),
        setOf("pinterest.com", "pinimg.com", "pin.it"),
        setOf("whatsapp.com", "whatsapp.net", "wa.me"),
        setOf("telegram.org", "t.me", "telegram.me", "telesco.pe", "tdesktop.com"),
        setOf("discord.com", "discordapp.com", "discord.gg", "discordapp.net", "discord.media"),
    )

    /**
     * Names browsers use for their own encrypted DNS ("Secure DNS"). Answering NXDOMAIN
     * for them makes the browser fall back to the phone's DNS (which we filter).
     */
    private val DOH_HOSTS = setOf(
        "dns.google", "dns.google.com", "dns64.dns.google", "cloudflare-dns.com", "one.one.one.one",
        "mozilla.cloudflare-dns.com", "chrome.cloudflare-dns.com", "security.cloudflare-dns.com",
        "family.cloudflare-dns.com", "dns.quad9.net", "dns9.quad9.net", "dns10.quad9.net", "dns11.quad9.net",
        "doh.opendns.com", "dns.opendns.com", "doh.cleanbrowsing.org", "dns.adguard.com", "dns.adguard-dns.com",
        "dns-family.adguard.com", "doh.dns.sb", "dns.nextdns.io", "doh.mullvad.net", "dns.mullvad.net",
        "use-application-dns.net",
    )

    /**
     * True if the DNS lookup for [host] must fail: it is (or lies on) a blocked site, belongs to the
     * same site group, or its NAME holds a blocked word. Essential hosts are never blocked.
     */
    fun isBlocked(host: String, domains: Set<String>, keywords: Set<String> = emptySet()): Boolean {
        val h = host.lowercase().trimEnd('.')
        if (h.isEmpty()) return false
        // Browser-level encrypted DNS would sidestep the filter entirely.
        if (DOH_HOSTS.any { sameOrSub(h, it) }) return domains.isNotEmpty() || keywords.isNotEmpty()
        if (isEssential(h)) return false
        if (hasBlockedWord(h, keywords)) return true
        for (raw in domains) {
            val d = cleanDomain(raw)
            if (d.isEmpty() || isEssential(d)) continue
            if (sameOrSub(h, d)) return true
            for (g in SITE_GROUPS) {
                if (g.any { sameOrSub(d, it) } && g.any { sameOrSub(h, it) }) return true
            }
        }
        return false
    }

    /**
     * What was typed / opened in a browser address bar: blocked if it is (or lies on) a
     * blocked site, or contains a blocked word anywhere in the address or search text.
     */
    fun addressBlocked(text: String, domains: Set<String>, keywords: Set<String>): Boolean {
        val raw = text.trim().lowercase()
        if (raw.isEmpty()) return false
        if (hasBlockedWord(raw, keywords)) return true
        val host = raw.removePrefix("http://").removePrefix("https://").substringBefore('/')
            .substringBefore('?').substringBefore('#').substringBefore(':')
        if (host.contains('.') && !host.contains(' ') && isBlocked(host, domains)) return true
        return false
    }
}
