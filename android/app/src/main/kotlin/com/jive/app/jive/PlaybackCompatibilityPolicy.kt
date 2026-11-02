package com.jive.app.jive

/** Only device/OS combinations verified on hardware belong in automatic mode. */
object PlaybackCompatibilityPolicy {
    fun enabled(mode: String, manufacturer: String, model: String, sdk: Int): Boolean =
        when (mode) {
            "compatible" -> true
            "standard" -> false
            else -> manufacturer.equals("HUAWEI", ignoreCase = true) &&
                model.equals("JAD-AL50", ignoreCase = true) && sdk == 31
        }
}
