// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

package com.nox.nox_iptv

/**
 * What each player app is told and what it says back (ExternalPlayerBridge), as plain values so a
 * test can read them. Sources for Vimu: https://vimu.tv/player-api (`forcename`, `startfrom`, the
 * result action, its codes 0 / 1 / 4, `position` / `duration`); codes 2 / 3, the other packages
 * and duration -1 on an error are what the Lampa app's code handles (github.com/lampa-app/LAMPA).
 */
object ExternalPlayerExtras {
    const val VLC = "org.videolan.vlc"

    /** Vimu, Vimu HD and an older Vimu. */
    val vimuPackages = setOf("net.gtvbox.videoplayer", "net.gtvbox.vimuhd", "net.gtvbox.vimu")

    const val COMPLETED = "playback_completion"
    const val ERROR = "error"

    /**
     * The extras of one launch. [pkg] null = Android's chooser: every app's names together, each
     * app reads its own. VLC reads `position` as a Long, the others as an Int.
     */
    fun launch(pkg: String?, title: String?, headers: Map<String, String>?, positionMs: Long): Map<String, Any> {
        val extras = LinkedHashMap<String, Any>()
        title?.let {
            extras["title"] = it
            // Vimu reads its own name; the others don't know it.
            if (pkg != VLC) extras["forcename"] = it
        }
        if (!headers.isNullOrEmpty()) {
            extras["headers"] = headers.flatMap { listOf(it.key, it.value) }.toTypedArray()
        }
        if (positionMs > 0) {
            if (pkg == VLC) {
                extras["position"] = positionMs
            } else {
                val ms = positionMs.coerceAtMost(Int.MAX_VALUE.toLong()).toInt()
                extras["position"] = ms
                // Vimu. Without a place of ours nothing is sent: its own memory stays in charge.
                extras["startfrom"] = ms
            }
        }
        extras["return_result"] = true
        return extras
    }

    /**
     * The answer in MX Player's shape for Dart: `code`, `position`, `duration` (ms, above 0 only),
     * `endBy` (`playback_completion`, `user`, `error`). Vimu says the end with result code 1 and a
     * failure with 4; another app's 1 (MX Player's error codes start there) is never an end.
     */
    fun result(code: Int, action: String?, extras: Map<String, Any?>, pkg: String?): Map<String, Any?> {
        fun number(vararg keys: String): Long? =
            keys.firstNotNullOfOrNull { (extras[it] as? Number)?.toLong()?.takeIf { v -> v > 0 } }
        val vimu = action?.startsWith("net.gtvbox.") == true || pkg in vimuPackages
        val endBy = when {
            vimu && code == 1 -> COMPLETED
            vimu && code == 4 -> ERROR
            else -> extras["end_by"] as? String
        }
        return mapOf(
            "code" to code,
            "position" to number("extra_position", "position"),
            "duration" to number("extra_duration", "duration"),
            "endBy" to endBy,
            // Send log: which app's answer this was, and what it held.
            "answer" to "${action ?: "no action"} ${extras.keys.sorted()}",
        )
    }
}
