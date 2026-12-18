package com.example.wirelessdac

import java.io.IOException
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress

/** Pengirim UDP sederhana. Buat & gunakan HANYA di thread non-UI (DNS/IO). */
class UdpAudioSender(host: String, private val port: Int) : AutoCloseable {
    private val socket = DatagramSocket()
    private val address: InetAddress = InetAddress.getByName(host)

    init {
        try { socket.trafficClass = 0xB8 } catch (_: Exception) {}   // DSCP EF (best effort)
        try { socket.sendBufferSize = 256 * 1024 } catch (_: Exception) {}
    }

    /** @return true jika paket berhasil diserahkan ke OS. */
    fun send(buf: ByteArray, len: Int): Boolean = try {
        socket.send(DatagramPacket(buf, len, address, port))
        true
    } catch (_: IOException) {
        false
    }

    override fun close() = socket.close()
}
