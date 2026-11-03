package com.jive.app.jive

import java.io.File
import java.nio.file.Files
import org.junit.Assert.*
import org.junit.Test

class AppUpdatePolicyTest {
    private val installed = UpdatePackageIdentity("com.jive.app.jive", "1.1.7", 5L, setOf("cert"))
    private val candidate = installed.copy(versionName = "1.1.8")

    @Test fun acceptsNewVersionWithSameBuildCode() {
        AppUpdatePolicy.validateIdentity(installed, candidate, "1.1.8")
    }

    @Test fun rejectsWrongPackageVersionBuildAndSignature() {
        for (invalid in listOf(
            candidate.copy(packageName = "other.app"),
            candidate.copy(versionName = "1.1.9"),
            candidate.copy(versionCode = 4L),
            candidate.copy(signers = setOf("different")),
            candidate.copy(signers = emptySet()),
        )) {
            assertThrows(IllegalArgumentException::class.java) {
                AppUpdatePolicy.validateIdentity(installed, invalid, "1.1.8")
            }
        }
    }

    @Test fun limitsInstallationToFinishedApkInPrivateUpdateDirectory() {
        val root = Files.createTempDirectory("jive-update-policy").toFile().canonicalFile
        try {
            val part = File(root, "jive-update.part").apply { writeText("part") }
            val apk = File(root, "jive-update.apk").apply { writeText("apk") }
            assertEquals(part, AppUpdatePolicy.checkedFile(root, part.path, false))
            assertEquals(apk, AppUpdatePolicy.checkedFile(root, apk.path, true))
            assertThrows(IllegalArgumentException::class.java) {
                AppUpdatePolicy.checkedFile(root, part.path, true)
            }
            val outside = File(root.parentFile, "outside.apk").apply { writeText("outside") }
            try {
                assertThrows(IllegalArgumentException::class.java) {
                    AppUpdatePolicy.checkedFile(root, outside.path, true)
                }
                val link = File(root, "link.apk")
                Files.createSymbolicLink(link.toPath(), outside.toPath())
                assertThrows(IllegalArgumentException::class.java) {
                    AppUpdatePolicy.checkedFile(root, link.path, true)
                }
            } finally { outside.delete() }
        } finally { root.deleteRecursively() }
    }
}
