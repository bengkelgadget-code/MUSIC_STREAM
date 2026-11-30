package com.bengkel.setel

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.os.Build
import java.util.concurrent.ConcurrentHashMap

class OtaInstallReceiver : BroadcastReceiver() {
    companion object {
        private val callbacks =
            ConcurrentHashMap<Int, (Int, String?, Intent?) -> Unit>()

        fun registerCallback(
            sessionId: Int,
            callback: (Int, String?, Intent?) -> Unit,
        ) {
            callbacks[sessionId] = callback
        }

        fun unregisterCallback(sessionId: Int) {
            callbacks.remove(sessionId)
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        val sessionId = intent.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, -1)
        val status = intent.getIntExtra(
            PackageInstaller.EXTRA_STATUS,
            PackageInstaller.STATUS_FAILURE,
        )
        val message = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)
        val confirmIntent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra(Intent.EXTRA_INTENT)
        }

        val callback = callbacks.remove(sessionId)
        if (callback != null) {
            callback(status, message, confirmIntent)
            return
        }

        if (status == PackageInstaller.STATUS_PENDING_USER_ACTION && confirmIntent != null) {
            confirmIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(confirmIntent)
        }
    }
}
