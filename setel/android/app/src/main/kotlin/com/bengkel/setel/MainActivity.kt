package com.bengkel.setel

import android.app.PendingIntent
import android.content.Intent
import android.content.pm.PackageInstaller
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.util.concurrent.atomic.AtomicBoolean

class MainActivity : AudioServiceActivity() {
    private val CHANNEL = "com.bengkel.setel/installer"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "canRequestPackageInstalls" -> {
                    val allowed = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        packageManager.canRequestPackageInstalls()
                    } else {
                        true
                    }
                    result.success(allowed)
                }

                "openInstallPermissionSettings" -> {
                    try {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            val intent = Intent(
                                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                Uri.parse("package:${applicationContext.packageName}"),
                            ).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            applicationContext.startActivity(intent)
                        }
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("SETTINGS_ERROR", e.localizedMessage, null)
                    }
                }

                "installApk" -> {
                    val filePath = call.argument<String>("filePath")
                    if (filePath == null) {
                        result.error("INVALID_PATH", "filePath is null", null)
                        return@setMethodCallHandler
                    }
                    val file = File(filePath)
                    if (!file.exists()) {
                        result.error("FILE_NOT_FOUND", "File does not exist: $filePath", null)
                        return@setMethodCallHandler
                    }
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                        !packageManager.canRequestPackageInstalls()
                    ) {
                        result.error(
                            "PERMISSION_REQUIRED",
                            "Izin pasang aplikasi dari sumber ini belum diaktifkan",
                            null,
                        )
                        return@setMethodCallHandler
                    }
                    installApkViaPackageInstaller(file, result)
                }

                else -> result.notImplemented()
            }
        }
    }

    private fun installApkViaPackageInstaller(file: File, result: MethodChannel.Result) {
        val replied = AtomicBoolean(false)

        fun replySuccess(value: Boolean) {
            if (replied.compareAndSet(false, true)) {
                runOnUiThread { result.success(value) }
            }
        }

        fun replyError(code: String, message: String?) {
            if (replied.compareAndSet(false, true)) {
                runOnUiThread { result.error(code, message, null) }
            }
        }

        Thread {
            var session: PackageInstaller.Session? = null
            var sessionId = -1
            try {
                val installer = packageManager.packageInstaller
                val params = PackageInstaller.SessionParams(
                    PackageInstaller.SessionParams.MODE_FULL_INSTALL,
                ).apply {
                    setAppPackageName(applicationContext.packageName)
                    setSize(file.length())
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                        setRequireUserAction(
                            PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED,
                        )
                    }
                }

                sessionId = installer.createSession(params)
                session = installer.openSession(sessionId)

                session.openWrite("setel_update.apk", 0, file.length()).use { out ->
                    FileInputStream(file).use { input ->
                        val buffer = ByteArray(64 * 1024)
                        while (true) {
                            val read = input.read(buffer)
                            if (read < 0) break
                            out.write(buffer, 0, read)
                        }
                    }
                    session.fsync(out)
                }

                OtaInstallReceiver.registerCallback(sessionId) { status, message, confirmIntent ->
                    when (status) {
                        PackageInstaller.STATUS_SUCCESS -> {
                            replySuccess(true)
                        }
                        PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                            if (confirmIntent != null) {
                                runOnUiThread {
                                    try {
                                        confirmIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                        startActivity(confirmIntent)
                                        replySuccess(true)
                                    } catch (e: Exception) {
                                        if (!fallbackActionViewInstall(file)) {
                                            replyError("INSTALL_ERROR", e.localizedMessage)
                                        } else {
                                            replySuccess(true)
                                        }
                                    }
                                }
                            } else {
                                replySuccess(fallbackActionViewInstall(file))
                            }
                        }
                        PackageInstaller.STATUS_FAILURE_ABORTED -> {
                            replySuccess(false)
                        }
                        else -> {
                            runOnUiThread {
                                if (fallbackActionViewInstall(file)) {
                                    replySuccess(true)
                                } else {
                                    replyError(
                                        "INSTALL_ERROR",
                                        message ?: "PackageInstaller status=$status",
                                    )
                                }
                            }
                        }
                    }
                }

                val piFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    PendingIntent.FLAG_MUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
                } else {
                    PendingIntent.FLAG_UPDATE_CURRENT
                }
                val callbackIntent = Intent(
                    applicationContext,
                    OtaInstallReceiver::class.java,
                ).apply {
                    action = "com.bengkel.setel.OTA_INSTALL_RESULT"
                }
                val pendingIntent = PendingIntent.getBroadcast(
                    applicationContext,
                    sessionId,
                    callbackIntent,
                    piFlags,
                )

                session.commit(pendingIntent.intentSender)
            } catch (e: Exception) {
                if (sessionId != -1) {
                    OtaInstallReceiver.unregisterCallback(sessionId)
                }
                try {
                    session?.abandon()
                } catch (_: Exception) {}
                runOnUiThread {
                    if (fallbackActionViewInstall(file)) {
                        replySuccess(true)
                    } else {
                        replyError("INSTALL_ERROR", e.localizedMessage)
                    }
                }
            } finally {
                try {
                    session?.close()
                } catch (_: Exception) {}
            }
        }.start()
    }

    private fun fallbackActionViewInstall(file: File): Boolean {
        return try {
            val authority = "${applicationContext.packageName}.ota_update_provider"
            val contentUri: Uri = FileProvider.getUriForFile(applicationContext, authority, file)
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(contentUri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            applicationContext.startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }
}
