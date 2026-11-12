package com.jive.app.jive

import org.junit.Assert.*
import org.junit.Test

class PgyerDownloadPolicyTest {
    @Test fun lateActivityResultCannotConsumeRetryEvenWithoutResultData() {
        val results = PgyerDownloadResults()
        val first = results.start()
        results.cancel()
        val retry = results.start()
        assertFalse(results.finish(first))
        assertTrue(results.finish(retry))
        assertFalse(results.finish(retry))
    }
    @Test fun recreatedBridgeDoesNotReuseAnOldActivityRequestCode() {
        val old = PgyerDownloadResults()
        val first = old.start()
        old.cancel()
        val recreated = PgyerDownloadResults()
        val retry = recreated.start()
        assertFalse(recreated.finish(first))
        assertTrue(recreated.finish(retry))
    }
    @Test fun cancelledLaunchCannotReopenAndOldCancelCannotCloseRetry() {
        val session = PgyerDownloadSession()
        session.start("first")
        session.cancel("first")
        assertFalse(session.isActive("first"))
        session.start("retry")
        session.cancel("first")
        assertTrue(session.isActive("retry"))
        assertFalse(session.isActive("first"))
    }
    @Test fun pinsPagesAndRejectsCredentialLinks() {
        val key = "a".repeat(32)
        assertTrue(PgyerDownloadPolicy.isPage("https://www.pgyer.com/$key"))
        assertFalse(PgyerDownloadPolicy.isPage("https://www.pgyer.com/jive-android"))
        assertFalse(PgyerDownloadPolicy.isPage("https://www.pgyer.com/$key?_api_key=secret"))
        assertFalse(PgyerDownloadPolicy.isPage("https://www.pgyer.com.evil.example/$key"))
    }
    @Test fun downloadsOnlyFromHttpsPgyerHosts() {
        assertTrue(PgyerDownloadPolicy.isDownload("https://oss.pgyer.com/app.apk?auth_key=temporary"))
        assertTrue(PgyerDownloadPolicy.isDownload("https://pgyer-apps-cfw.appmeme.com/app.apk?key=temporary"))
        assertFalse(PgyerDownloadPolicy.isDownload("http://oss.pgyer.com/app.apk"))
        assertFalse(PgyerDownloadPolicy.isDownload("https://oss.pgyer.com.evil.example/app.apk"))
        assertFalse(PgyerDownloadPolicy.isDownload("https://user:password@oss.pgyer.com/app.apk"))
        assertFalse(PgyerDownloadPolicy.isDownload("https://oss.pgyer.com/app.apk?_api_key=secret"))
    }
}
