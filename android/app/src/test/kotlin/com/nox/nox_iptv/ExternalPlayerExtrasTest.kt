// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

package com.nox.nox_iptv

import org.junit.Assert.*
import org.junit.Test

/** What VLC, MX Player, Just Player and Vimu are told, and how their answers read. */
class ExternalPlayerExtrasTest {
    private val vimu = "net.gtvbox.videoplayer"
    private val mx = "com.mxtech.videoplayer.ad"

    @Test fun vimuGetsItsOwnNames() {
        val e = ExternalPlayerExtras.launch(vimu, "Dune", mapOf("User-Agent" to "VesperTV"), 61_000)
        assertEquals("Dune", e["forcename"])
        assertEquals(61_000, e["startfrom"])
        assertTrue(e["startfrom"] is Int)
        assertArrayEquals(arrayOf("User-Agent", "VesperTV"), e["headers"] as Array<*>)
    }

    @Test fun noPlaceOfOursLeavesTheAppsOwnMemory() {
        val e = ExternalPlayerExtras.launch(vimu, "Dune", null, 0)
        assertFalse("startfrom" in e)
        assertFalse("position" in e)
        assertFalse("headers" in e)
    }

    @Test fun mxAndTheChooserKeepTheirInt() {
        for (pkg in listOf(mx, null)) {
            val e = ExternalPlayerExtras.launch(pkg, "Dune", null, 61_000)
            assertEquals("Dune", e["title"])
            assertEquals(61_000, e["position"])
            assertEquals(61_000, e["startfrom"])
            assertEquals(true, e["return_result"])
        }
    }

    @Test fun vlcReadsALong() {
        val e = ExternalPlayerExtras.launch(ExternalPlayerExtras.VLC, "Dune", null, 61_000)
        assertEquals(61_000L, e["position"])
        assertFalse("forcename" in e)
        assertFalse("startfrom" in e)
    }

    @Test fun vimuStoppedSaysWhere() {
        for (code in listOf(0, 2, 3)) {
            val r = ExternalPlayerExtras.result(code, "net.gtvbox.videoplayer.result",
                mapOf("position" to 125_000, "duration" to 5_400_000), vimu)
            assertEquals(125_000L, r["position"])
            assertEquals(5_400_000L, r["duration"])
            assertNull(r["endBy"])
        }
    }

    @Test fun vimuCodeOneIsTheEnd() {
        assertEquals("playback_completion",
            ExternalPlayerExtras.result(1, "net.gtvbox.vimuhd.result", emptyMap(), null)["endBy"])
        // An older Vimu without the action, picked in Settings.
        assertEquals("playback_completion", ExternalPlayerExtras.result(1, null, emptyMap(), vimu)["endBy"])
    }

    @Test fun vimuCodeFourIsAnError() {
        val r = ExternalPlayerExtras.result(4, "net.gtvbox.videoplayer.result",
            mapOf("position" to 0, "duration" to -1), vimu)
        assertEquals("error", r["endBy"])
        assertNull(r["duration"])
    }

    @Test fun anotherAppsCodeOneIsNotTheEnd() {
        assertNull(ExternalPlayerExtras.result(1, "com.mxtech.intent.result.VIEW", emptyMap(), mx)["endBy"])
        assertNull(ExternalPlayerExtras.result(1, null, emptyMap(), null)["endBy"])
    }

    @Test fun mxAndJustPlayerAsBefore() {
        val stopped = ExternalPlayerExtras.result(-1, "com.mxtech.intent.result.VIEW",
            mapOf("position" to 9_000, "duration" to 60_000, "end_by" to "user"), mx)
        assertEquals(9_000L, stopped["position"])
        assertEquals("user", stopped["endBy"])
        assertEquals("playback_completion", ExternalPlayerExtras.result(-1, "com.mxtech.intent.result.VIEW",
            mapOf("end_by" to "playback_completion"), mx)["endBy"])
    }

    @Test fun noAnswerAtAll() {
        val r = ExternalPlayerExtras.result(0, null, emptyMap(), vimu)
        assertNull(r["position"])
        assertNull(r["endBy"])
    }
}
