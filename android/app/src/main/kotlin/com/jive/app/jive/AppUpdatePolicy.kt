package com.jive.app.jive

import java.io.File

data class UpdatePackageIdentity(
    val packageName: String,
    val versionName: String,
    val versionCode: Long,
    val signers: Set<String>,
)

object AppUpdatePolicy {
    const val MAX_APK_BYTES = 512L * 1024L * 1024L

    fun validateIdentity(installed: UpdatePackageIdentity, candidate: UpdatePackageIdentity, expectedVersion: String) {
        require(candidate.packageName == installed.packageName) { "安装包包名不匹配" }
        require(candidate.versionName == expectedVersion) { "安装包版本不匹配" }
        require(candidate.versionCode >= installed.versionCode) { "安装包版本过低，请重新下载" }
        require(candidate.signers.isNotEmpty() && installed.signers.isNotEmpty() &&
            candidate.signers == installed.signers) { "安装包签名不匹配" }
    }

    fun checkedFile(directory: File, path: String, forInstallation: Boolean): File {
        val file = File(path)
        require(file.absoluteFile == file.canonicalFile &&
            file.parentFile?.canonicalFile == directory.canonicalFile &&
            directory.absoluteFile == directory.canonicalFile) { "安装包路径无效" }
        require(file.isFile && file.length() in 1..MAX_APK_BYTES) { "安装包不存在或大小异常" }
        require(if (forInstallation) file.name == "jive-update.apk" else
            file.name == "jive-update.part" || file.name == "jive-update.apk") { "安装包尚未完成校验" }
        return file
    }
}
