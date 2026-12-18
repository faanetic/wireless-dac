package com.example.wirelessdac

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.projection.MediaProjectionConfig
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Patterns
import android.widget.Button
import android.widget.EditText
import android.widget.TextView
import android.widget.Toast

@Suppress("DEPRECATION")
class MainActivity : Activity() {

    private companion object {
        const val REQ_PERMS = 10
        const val REQ_CAPTURE = 11
    }

    private lateinit var etIp: EditText
    private lateinit var etPort: EditText
    private lateinit var btn: Button
    private lateinit var tvStatus: TextView
    private val handler = Handler(Looper.getMainLooper())
    private var pendingIp = ""
    private var pendingPort = 50005
    private var lastPackets = 0L
    private var lastTick = 0L

    private val ticker = object : Runnable {
        override fun run() { renderStatus(); handler.postDelayed(this, 500) }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_main)
        etIp = findViewById(R.id.etIp)
        etPort = findViewById(R.id.etPort)
        btn = findViewById(R.id.btnToggle)
        tvStatus = findViewById(R.id.tvStatus)

        val prefs = getSharedPreferences("cfg", Context.MODE_PRIVATE)
        etIp.setText(prefs.getString("ip", ""))
        etPort.setText(prefs.getString("port", "50005"))

        btn.setOnClickListener {
            if (StreamState.running) {
                startService(Intent(this, AudioStreamService::class.java)
                    .setAction(AudioStreamService.ACTION_STOP))
            } else {
                val ip = etIp.text.toString().trim()
                val port = etPort.text.toString().toIntOrNull() ?: -1
                if (!Patterns.IP_ADDRESS.matcher(ip).matches()) { toast("IP tidak valid"); return@setOnClickListener }
                if (port !in 1..65535) { toast("Port tidak valid"); return@setOnClickListener }
                prefs.edit().putString("ip", ip).putString("port", port.toString()).apply()
                pendingIp = ip; pendingPort = port
                requestPermsThenCapture()
            }
        }
    }

    override fun onResume() { super.onResume(); handler.post(ticker) }
    override fun onPause() { handler.removeCallbacks(ticker); super.onPause() }

    private fun requestPermsThenCapture() {
        val need = mutableListOf<String>()
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED)
            need += Manifest.permission.RECORD_AUDIO
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED)
            need += Manifest.permission.POST_NOTIFICATIONS
        if (need.isEmpty()) launchCapture() else requestPermissions(need.toTypedArray(), REQ_PERMS)
    }

    override fun onRequestPermissionsResult(code: Int, perms: Array<out String>, res: IntArray) {
        super.onRequestPermissionsResult(code, perms, res)
        if (code != REQ_PERMS) return
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED)
            launchCapture()
        else toast("Izin RECORD_AUDIO diperlukan untuk menangkap audio internal")
    }

    private fun launchCapture() {
        val mpm = getSystemService(MediaProjectionManager::class.java)
        // Android 14+: paksa "seluruh layar" agar audio sistem bisa ditangkap.
        val intent = if (Build.VERSION.SDK_INT >= 34)
            mpm.createScreenCaptureIntent(MediaProjectionConfig.createConfigForDefaultDisplay())
        else mpm.createScreenCaptureIntent()
        startActivityForResult(intent, REQ_CAPTURE)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQ_CAPTURE) return
        if (resultCode != Activity.RESULT_OK || data == null) { toast("Izin tangkap audio ditolak"); return }
        val svc = Intent(this, AudioStreamService::class.java).apply {
            action = AudioStreamService.ACTION_START
            putExtra(AudioStreamService.EXTRA_RESULT_CODE, resultCode)
            putExtra(AudioStreamService.EXTRA_DATA, data)
            putExtra(AudioStreamService.EXTRA_IP, pendingIp)
            putExtra(AudioStreamService.EXTRA_PORT, pendingPort)
        }
        startForegroundService(svc)
    }

    private fun renderStatus() {
        val running = StreamState.running
        btn.text = if (running) "Stop" else "Start"
        etIp.isEnabled = !running
        etPort.isEnabled = !running

        val now = System.currentTimeMillis()
        val pk = StreamState.packetsSent
        val rate = if (lastTick > 0 && now > lastTick) (pk - lastPackets) * 1000 / (now - lastTick) else 0
        lastPackets = pk; lastTick = now

        val peak = StreamState.peakWindow; StreamState.peakWindow = 0
        val level = when {
            !running -> "-"
            peak == 0 -> "HENING (0) – tidak ada audio / diblokir DRM?"
            else -> "${peak * 100 / 32767}%"
        }
        tvStatus.text = buildString {
            appendLine("Status : ${StreamState.status}")
            appendLine("Paket  : $pk  (~$rate/detik)")
            appendLine("Error  : ${StreamState.sendErrors}")
            append("Level  : $level")
        }
    }

    private fun toast(s: String) = Toast.makeText(this, s, Toast.LENGTH_LONG).show()
}
