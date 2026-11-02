package com.jive.app.jive

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper

/** Separate process so Flutter's process-wide renderer initialization starts fresh. */
class PlaybackRestartActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val previousPid = intent.getIntExtra("previousPid", -1)
        if (previousPid > 0 && previousPid != android.os.Process.myPid()) {
            android.os.Process.killProcess(previousPid)
        }
        Handler(Looper.getMainLooper()).postDelayed({
            startActivity(Intent(this, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
            finish()
        }, 350)
    }
}
