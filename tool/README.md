# Blocking-rules check

`SiteMatcherCheck.kt` tests `SiteMatcher.kt` (the website / word blocking rules).
Run on any computer with the Kotlin compiler:

    kotlinc android/app/src/main/kotlin/com/example/godfident_flutter/SiteMatcher.kt tool/SiteMatcherCheck.kt -include-runtime -d check.jar && java -jar check.jar
