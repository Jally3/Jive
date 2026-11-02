package com.jive.app.jive

import org.junit.Assert.*
import org.junit.Test

class PlaybackCompatibilityPolicyTest {
    @Test fun exactVerifiedDeviceOnly() {
        assertTrue(PlaybackCompatibilityPolicy.enabled("automatic", "HUAWEI", "JAD-AL50", 31))
        assertFalse(PlaybackCompatibilityPolicy.enabled("automatic", "HUAWEI", "JAD-AL50", 30))
        assertFalse(PlaybackCompatibilityPolicy.enabled("automatic", "HUAWEI", "JAD-AL50", 32))
        assertFalse(PlaybackCompatibilityPolicy.enabled("automatic", "HUAWEI", "OTHER", 31))
        assertFalse(PlaybackCompatibilityPolicy.enabled("automatic", "OTHER", "JAD-AL50", 31))
    }

    @Test fun explicitPreferenceOverridesDevicePolicy() {
        assertFalse(PlaybackCompatibilityPolicy.enabled("standard", "HUAWEI", "JAD-AL50", 31))
        assertTrue(PlaybackCompatibilityPolicy.enabled("compatible", "OTHER", "OTHER", 34))
        assertTrue(PlaybackCompatibilityPolicy.enabled("broken", "huawei", "jad-al50", 31))
    }
}
