package com.jive.app.jive

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.Executors

/** Never installs automatically: every install call comes from the confirmation button. */
class AppUpdateInstaller(private val activity: Activity) {
    private val directory get() = File(activity.filesDir.canonicalFile, "updates")
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var disposed = false
    // Accessed on the main thread; workers carry only an immutable snapshot.
    private var installGeneration = 0L

    fun dispose() {
        disposed = true
        installGeneration++
        worker.shutdownNow()
    }

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "prepareDirectory" -> {
                try {
                    check(directory.isDirectory || directory.mkdirs()) { "无法创建更新目录" }
                    result.success(directory.canonicalPath)
                } catch (e: Exception) { result.error("update_directory", e.message, null) }
            }
            "validate", "install" -> {
                val requestGeneration = if (call.method == "install") ++installGeneration else installGeneration
                val path = call.argument<String>("path")
                val version = call.argument<String>("versionName")
                val hash = call.argument<String>("sha256")
                val size = call.argument<Number>("sizeBytes")?.toLong()
                if (path == null || version == null) {
                    result.error("update_arguments", "安装包信息不完整", null)
                    return
                }
                worker.execute {
                    try {
                        val file = validate(path, version, hash, size, call.method == "install")
                        main.post {
                            if (call.method == "install" && requestGeneration != installGeneration) {
                                result.error("update_cancelled", "安装已取消", null)
                            } else if (disposed || activity.isFinishing || activity.isDestroyed) {
                                result.error("update_closed", "更新页面已关闭", null)
                            } else {
                                try {
                                    if (call.method == "install") openInstaller(file, result)
                                    else result.success(null)
                                } catch (e: Exception) {
                                    result.error("update_install", "无法打开系统安装器：${e.message}", null)
                                }
                            }
                        }
                    } catch (e: Exception) {
                        main.post { result.error("update_invalid", e.message ?: "安装包校验失败", null) }
                    }
                }
            }
            "cancelInstall" -> {
                installGeneration++
                result.success(null)
            }
            "openSettings" -> {
                try {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        activity.startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                            Uri.parse("package:${activity.packageName}")))
                    }
                    result.success(null)
                } catch (e: Exception) {
                    result.error("update_settings", "无法打开安装授权设置，请到系统设置中允许 Jive 安装应用", null)
                }
            }
            else -> result.notImplemented()
        }
    }

    @Suppress("DEPRECATION")
    private fun validate(path: String, version: String, hash: String?, size: Long?, installing: Boolean): File {
        val file = AppUpdatePolicy.checkedFile(directory, path, installing)
        require(size == null || size == file.length()) { "安装包大小校验失败" }
        // install requires the exact digest captured by the completed download,
        // including when the remote manifest did not supply one.
        require(!installing || hash != null) { "缺少安装包校验信息" }
        if (hash != null) {
            require(Regex("[a-fA-F0-9]{64}").matches(hash)) { "安装包校验信息无效" }
            val digest = MessageDigest.getInstance("SHA-256")
            file.inputStream().buffered().use { stream ->
                val buffer = ByteArray(65536)
                while (true) {
                    if (Thread.currentThread().isInterrupted) throw InterruptedException()
                    val count = stream.read(buffer)
                    if (count < 0) break
                    digest.update(buffer, 0, count)
                }
            }
            require(hex(digest.digest()).equals(hash, ignoreCase = true)) { "安装包校验失败，请重新下载" }
        }
        val manager = activity.packageManager
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P)
            PackageManager.GET_SIGNING_CERTIFICATES else PackageManager.GET_SIGNATURES
        val installed = manager.getPackageInfo(activity.packageName, flags)
        val candidate = manager.getPackageArchiveInfo(file.path, flags)
            ?: throw IllegalArgumentException("安装包无法解析，请重新下载")
        AppUpdatePolicy.validateIdentity(identity(installed), identity(candidate), version)
        return file
    }

    @Suppress("DEPRECATION")
    private fun identity(info: PackageInfo): UpdatePackageIdentity {
        val signatures = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P)
            info.signingInfo?.apkContentsSigners else info.signatures
        val signers = signatures?.map { signature ->
            hex(MessageDigest.getInstance("SHA-256").digest(signature.toByteArray()))
        }?.toSet() ?: emptySet()
        val code = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) info.longVersionCode
            else info.versionCode.toLong()
        return UpdatePackageIdentity(info.packageName, info.versionName ?: "", code, signers)
    }

    private fun hex(bytes: ByteArray): String = bytes.joinToString("") { "%02x".format(it.toInt() and 0xff) }

    private fun openInstaller(file: File, result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            !activity.packageManager.canRequestPackageInstalls()) {
            result.success("permissionRequired")
            return
        }
        val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.updates", file)
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            clipData = android.content.ClipData.newRawUri("Jive update", uri)
        }
        activity.startActivity(intent)
        result.success("opened")
    }
}
