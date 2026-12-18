package com.example.wirelessdac

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.drawable.Icon
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioPlaybackCaptureConfiguration
import android.media.AudioRecord
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Process
import kotlin.math.abs
import kotlin.random.Random

/** Status global sederhana yang dibaca UI (polling). */
object StreamState {
    @Volatile var running = false
    @Volatile var packetsSent = 0L
    @Volatile var sendErrors = 0L
    @Volatile var peakWindow = 0          // puncak amplitudo sejak UI terakhir membaca (0 = hening/DRM?)
    @Volatile var status = "Berhenti"
}

class AudioStreamService : Service() {

    companion object {
        const val ACTION_START = "com.example.wirelessdac.START"
        const val ACTION_STOP = "com.example.wirelessdac.STOP"
        const val EXTRA_RESULT_CODE = "resultCode"
        const val EXTRA_DATA = "data"
        const val EXTRA_IP = "ip"
        const val EXTRA_PORT = "port"

        private const val CHANNEL_ID = "wireless_dac"
        private const val NOTIF_ID = 1

        const val SAMPLE_RATE = 48_000
        const val FRAMES_PER_PACKET = 320
        const val BYTES_PER_FRAME = 4                       // 16-bit * 2 channel
        const val PAYLOAD = FRAMES_PER_PACKET * BYTES_PER_FRAME   // 1280
        const val HEADER = 4
    }

    private val main = Handler(Looper.getMainLooper())
    private var projection: MediaProjection? = null
    private var worker: Thread? = null
    private var wifiLock: WifiManager.WifiLock? = null
    @Volatile private var active = false
    private var stopped = true

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> shutdown()
            ACTION_START -> startStreaming(intent)
        }
        return START_NOT_STICKY
    }

    private fun startStreaming(intent: Intent) {
        if (active) return
        val resultCode = intent.getIntExtra(EXTRA_RESULT_CODE, Activity.RESULT_CANCELED)
        val data = readData(intent)
        val ip = intent.getStringExtra(EXTRA_IP).orEmpty()
        val port = intent.getIntExtra(EXTRA_PORT, 50005)

        // WAJIB: startForeground (type mediaProjection) SEBELUM getMediaProjection() (Android 14+).
        createChannel()
        startForeground(NOTIF_ID, buildNotification(ip, port),
            ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)

        if (data == null || resultCode != Activity.RESULT_OK) {
            StreamState.status = "Error: izin MediaProjection tidak valid"
            shutdown(); return
        }
        val mp = try {
            getSystemService(MediaProjectionManager::class.java).getMediaProjection(resultCode, data)
        } catch (e: Exception) {
            StreamState.status = "Error: ${e.message}"; shutdown(); return
        }
        // Android 14+: callback wajib didaftarkan sebelum capture dimulai.
        mp.registerCallback(object : MediaProjection.Callback() {
            override fun onStop() { shutdown() }
        }, main)
        projection = mp

        try {
            wifiLock = applicationContext.getSystemService(WifiManager::class.java)
                .createWifiLock(WifiManager.WIFI_MODE_FULL_LOW_LATENCY, "wirelessdac:wifi")
                .apply { setReferenceCounted(false); acquire() }
        } catch (_: Exception) {}

        stopped = false
        active = true
        StreamState.apply {
            running = true; packetsSent = 0; sendErrors = 0; peakWindow = 0
            status = "Menghubungkan ke $ip:$port…"
        }
        worker = Thread({ runCapture(mp, ip, port) }, "udp-audio-sender").also { it.start() }
    }

    private fun runCapture(mp: MediaProjection, ip: String, port: Int) {
        var recorder: AudioRecord? = null
        var sender: UdpAudioSender? = null
        try {
            Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO)
            sender = UdpAudioSender(ip, port)

            val cfg = AudioPlaybackCaptureConfiguration.Builder(mp)
                .addMatchingUsage(AudioAttributes.USAGE_MEDIA)
                .addMatchingUsage(AudioAttributes.USAGE_GAME)
                .addMatchingUsage(AudioAttributes.USAGE_UNKNOWN)
                .build()
            val fmt = AudioFormat.Builder()
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setSampleRate(SAMPLE_RATE)
                .setChannelMask(AudioFormat.CHANNEL_IN_STEREO)
                .build()
            val minBuf = AudioRecord.getMinBufferSize(
                SAMPLE_RATE, AudioFormat.CHANNEL_IN_STEREO, AudioFormat.ENCODING_PCM_16BIT)
            recorder = AudioRecord.Builder()
                .setAudioFormat(fmt)
                .setBufferSizeInBytes(maxOf(minBuf, PAYLOAD * 8))
                .setAudioPlaybackCaptureConfig(cfg)
                .build()
            check(recorder.state == AudioRecord.STATE_INITIALIZED) { "AudioRecord gagal init" }
            recorder.startRecording()
            StreamState.status = "Streaming → $ip:$port"

            val pkt = ByteArray(HEADER + PAYLOAD)
            var seq = Random.nextInt()          // awal acak: restart sender tak bentrok dgn stream lama
            while (active) {
                var off = 0
                while (off < PAYLOAD && active) {
                    val n = recorder.read(pkt, HEADER + off, PAYLOAD - off, AudioRecord.READ_BLOCKING)
                    check(n >= 0) { "AudioRecord.read error $n" }
                    off += n
                }
                if (!active) break

                // Header: sequence number UInt32 Big-Endian
                pkt[0] = (seq ushr 24).toByte()
                pkt[1] = (seq ushr 16).toByte()
                pkt[2] = (seq ushr 8).toByte()
                pkt[3] = seq.toByte()
                seq++

                var peak = 0
                var i = HEADER
                while (i < pkt.size) {
                    val s = (pkt[i + 1].toInt() shl 8) or (pkt[i].toInt() and 0xFF)  // little-endian signed
                    val a = abs(s); if (a > peak) peak = a
                    i += 2
                }
                if (peak > StreamState.peakWindow) StreamState.peakWindow = peak

                if (sender.send(pkt, pkt.size)) StreamState.packetsSent++ else StreamState.sendErrors++
            }
        } catch (e: Exception) {
            StreamState.status = "Error: ${e.message}"
        } finally {
            try { recorder?.stop() } catch (_: Exception) {}
            recorder?.release()
            sender?.close()
            main.post { shutdown() }
        }
    }

    private fun shutdown() {
        if (stopped) return
        stopped = true
        active = false
        worker?.let { if (it !== Thread.currentThread()) try { it.join(1000) } catch (_: InterruptedException) {} }
        try { projection?.stop() } catch (_: Exception) {}
        projection = null
        try { wifiLock?.release() } catch (_: Exception) {}
        wifiLock = null
        StreamState.running = false
        if (!StreamState.status.startsWith("Error")) StreamState.status = "Berhenti"
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    override fun onDestroy() { shutdown(); super.onDestroy() }

    // ---------- helpers ----------
    @Suppress("DEPRECATION")
    private fun readData(intent: Intent): Intent? =
        if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(EXTRA_DATA, Intent::class.java)
        else intent.getParcelableExtra(EXTRA_DATA)

    private fun createChannel() {
        val ch = NotificationChannel(CHANNEL_ID, "Wireless DAC", NotificationManager.IMPORTANCE_LOW)
        getSystemService(NotificationManager::class.java).createNotificationChannel(ch)
    }

    private fun buildNotification(ip: String, port: Int): Notification {
        val flags = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), flags)
        val stop = PendingIntent.getService(this, 1,
            Intent(this, AudioStreamService::class.java).setAction(ACTION_STOP), flags)
        val stopAction = Notification.Action.Builder(
            Icon.createWithResource(this, android.R.drawable.ic_media_pause), "Stop", stop).build()
        return Notification.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.ic_media_play)
            .setContentTitle("Wireless DAC aktif")
            .setContentText("Mengirim audio ke $ip:$port")
            .setContentIntent(open)
            .setOngoing(true)
            .addAction(stopAction)
            .build()
    }
}
