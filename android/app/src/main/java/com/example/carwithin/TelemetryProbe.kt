package com.example.carwithin

import android.content.Context
import android.os.Environment
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * PlayCast 增量：BLE 寄存器读取探针（Android 版）。
 *
 * 九号读寄存器没有公开的原生帧格式——NinebotEnhance 是往九号出行 App 的
 * 命令配置表注入 "read" 条目，由 App 按车型动态组帧。本探针在已认证的
 * BLE 会话上遍历候选 (dst, cmd, index, payload) 组合，把解密后的回包
 * 落盘，用户在车上导出一次即可确定真实格式。
 *
 * 所有候选均为只读查询，不含 0x5C（写密钥）/0x5D（认证）/0x71（导航控制）。
 */
internal object TelemetryProbe {

    data class Register(val name: String, val address: Int, val width: Int = 2)

    // rSpeed=0.1km/h、rPower 有符号 16 位、rVrlaVoltage(177)=10mV 由 NinebotEnhance 源码确认
    val REGISTERS = listOf(
        Register("speed", 0x0001),
        Register("power", 0x0002),
        Register("gear", 0x0009),
        Register("voltage", 0x00B1),
        Register("battery", 0x0025),
        Register("range", 0x00AF),
        Register("odometer", 0x0035, 4),
    )

    data class Candidate(
        val name: String,
        val dst: Int,
        val cmd: Int,
        val index: Int,
        val payload: (Int) -> ByteArray,
    )

    val CANDIDATES: List<Candidate> = buildList {
        for (dst in listOf(0x04, 0x23)) {
            for (cmd in listOf(0x01, 0x03, 0x51)) {
                add(Candidate("A dst=${hex(dst)} cmd=${hex(cmd)} [01,hi,lo]", dst, cmd, 0) { addr ->
                    byteArrayOf(0x01, (addr shr 8).toByte(), addr.toByte())
                })
            }
        }
        for (dst in listOf(0x04, 0x23)) {
            for (cmd in listOf(0x01, 0x03, 0x51)) {
                add(Candidate("B dst=${hex(dst)} cmd=${hex(cmd)} [hi,lo]", dst, cmd, 0) { addr ->
                    byteArrayOf((addr shr 8).toByte(), addr.toByte())
                })
            }
        }
        for (dst in listOf(0x04, 0x23)) {
            for (cmd in listOf(0x01, 0x03, 0x51)) {
                add(Candidate("C dst=${hex(dst)} cmd=${hex(cmd)} index=addr", dst, cmd, 0) { byteArrayOf() })
            }
        }
    }

    val totalSteps: Int get() = REGISTERS.size * CANDIDATES.size

    fun step(index: Int): Step? {
        if (index < 0 || index >= totalSteps) return null
        val register = REGISTERS[index / CANDIDATES.size]
        val candidate = CANDIDATES[index % CANDIDATES.size]
        val effectiveIndex = if (candidate.name.startsWith("C ")) register.address and 0xFF else candidate.index
        return Step(candidate, register, effectiveIndex, candidate.payload(register.address))
    }

    data class Step(
        val candidate: Candidate,
        val register: Register,
        val index: Int,
        val payload: ByteArray,
    )

    private fun hex(v: Int) = String.format(Locale.US, "%02X", v and 0xFF)
    fun hex(data: ByteArray) = data.joinToString("") { String.format(Locale.US, "%02X", it.toInt() and 0xFF) }

    /** 落盘到公共 Download 目录，用户在文件管理器里能找到。 */
    fun outputFile(context: Context): File {
        val dir = File(
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
            "PlayCast"
        )
        dir.mkdirs()
        val stamp = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date())
        return File(dir, "probe_$stamp.txt")
    }

    fun header(): String = buildString {
        append("PlayCast BLE telemetry probe\n")
        append("time=${SimpleDateFormat("yyyy-MM-dd HH:mm:ss", Locale.US).format(Date())}\n")
        append("NOTE: record the dashboard's real speed/power/voltage at probe time.\n")
        append("format: PROBE <candidate> reg=<name> tx=<hex> rx=<hex> raw=<hex>\n\n")
    }

    fun line(step: Step, response: ByteArray?): String {
        val rx = response?.let { hex(it) } ?: "none"
        val raw = response?.let { payloadBytes(it) } ?: "none"
        return "PROBE ${step.candidate.name} reg=${step.register.name} " +
            "idx=${hex(step.index)} tx=${hex(step.payload)} rx=$rx raw=$raw"
    }

    /** 从回包里提取可能的数据区（去掉 7 字节帧头），供离线分析。 */
    private fun payloadBytes(frame: ByteArray): String {
        if (frame.size <= 7) return "none"
        return hex(frame.copyOfRange(7, frame.size))
    }
}
