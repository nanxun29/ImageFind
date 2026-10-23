package com.imagefind.transfer

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import javax.crypto.Cipher
import javax.crypto.spec.SecretKeySpec

/** rclone standard names: AES-256 EME, PKCS#7, unpadded base32hex.
 * EME algebra follows Halevi/Rogaway and rfjakob/eme (MIT; see THIRD_PARTY_NOTICES).
 * File contents continue to use random XSalsa20-Poly1305 nonces in Dart.
 */
object CryptNames {
    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, "imagefind/crypt_names").setMethodCallHandler { call, result ->
            val key = call.argument<ByteArray>("key")
            val tweak = call.argument<ByteArray>("tweak")
            if (key == null || tweak == null) { result.error("bad-key", "缺少文件名密钥", null); return@setMethodCallHandler }
            try {
                val names = call.argument<List<String>>("names") ?: emptyList()
                require(names.size <= 1000)
                result.success(names.map { name ->
                    if (call.method == "encode") CryptNames.encode(name, key, tweak)
                    else if (call.method == "decode") runCatching { CryptNames.decode(name, key, tweak) }.getOrNull()
                    else throw IllegalArgumentException("不支持的文件名操作")
                })
            } catch (error: Exception) { result.error("crypt-name", error.message, null) }
            finally { key.fill(0); tweak.fill(0) }
        }
    }
    private const val ALPHABET = "0123456789abcdefghijklmnopqrstuv"
    private fun xor(a: ByteArray, b: ByteArray) = ByteArray(16) { (a[it].toInt() xor b[it].toInt()).toByte() }
    private fun twice(a: ByteArray): ByteArray {
        val out = ByteArray(16)
        for (i in 0..15) out[i] = (((a[i].toInt() and 255) shl 1) or (if (i == 0) 0 else ((a[i-1].toInt() and 255) ushr 7))).toByte()
        if ((a[15].toInt() and 128) != 0) out[0] = (out[0].toInt() xor 135).toByte()
        return out
    }
    private fun transform(data: ByteArray, key: ByteArray, tweak: ByteArray, encrypt: Boolean): ByteArray {
        require(key.size == 32 && tweak.size == 16 && data.isNotEmpty() && data.size % 16 == 0 && data.size <= 2048)
        val enc = Cipher.getInstance("AES/ECB/NoPadding").apply { init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES")) }
        val cipher = Cipher.getInstance("AES/ECB/NoPadding").apply { init(if (encrypt) Cipher.ENCRYPT_MODE else Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES")) }
        var l = enc.doFinal(ByteArray(16))
        val masks = Array(data.size / 16) { l = twice(l); l.copyOf() }
        val blocks = Array(masks.size) { i -> cipher.doFinal(xor(data.copyOfRange(i*16, (i+1)*16), masks[i])) }
        var mp = tweak.copyOf()
        blocks.forEach { mp = xor(mp, it) }
        val mc = cipher.doFinal(mp)
        var m = xor(mp, mc)
        for (i in 1 until blocks.size) { m = twice(m); blocks[i] = xor(blocks[i], m) }
        var first = xor(mc, tweak)
        for (i in 1 until blocks.size) first = xor(first, blocks[i])
        blocks[0] = first
        return ByteArray(data.size).also { output ->
            for (i in blocks.indices) xor(cipher.doFinal(blocks[i]), masks[i]).copyInto(output, i*16)
        }
    }
    private fun base32(data: ByteArray): String {
        var buffer = 0; var bits = 0
        val result = StringBuilder()
        for (byte in data) {
            buffer = (buffer shl 8) or (byte.toInt() and 255); bits += 8
            while (bits >= 5) { bits -= 5; result.append(ALPHABET[(buffer ushr bits) and 31]) }
        }
        if (bits > 0) result.append(ALPHABET[(buffer shl (5-bits)) and 31])
        return result.toString()
    }
    private fun unbase32(text: String): ByteArray {
        require(text.isNotEmpty() && text.length <= 3277)
        var buffer = 0; var bits = 0; val result = ArrayList<Byte>()
        for (c in text.lowercase()) {
            val n = ALPHABET.indexOf(c); require(n >= 0)
            buffer = (buffer shl 5) or n; bits += 5
            if (bits >= 8) { bits -= 8; result.add(((buffer ushr bits) and 255).toByte()) }
        }
        require(bits == 0 || (buffer and ((1 shl bits)-1)) == 0)
        return result.toByteArray()
    }
    fun encode(name: String, key: ByteArray, tweak: ByteArray): String {
        require(name.isNotEmpty() && name != "." && name != ".." && !name.contains('/') && !name.contains('\\') && !name.contains('\u0000'))
        val bytes = name.toByteArray(Charsets.UTF_8); require(bytes.size <= 143) { "目录或文件名过长，无法加密" }
        val pad = 16 - bytes.size % 16
        return base32(transform(bytes + ByteArray(pad) { pad.toByte() }, key, tweak, true))
    }
    fun decode(name: String, key: ByteArray, tweak: ByteArray): String {
        val padded = transform(unbase32(name), key, tweak, false)
        val pad = padded.last().toInt() and 255
        require(pad in 1..16 && padded.takeLast(pad).all { (it.toInt() and 255) == pad })
        val text = Charsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(padded.copyOf(padded.size-pad))).toString()
        require(text.isNotEmpty() && text != "." && text != ".." && text.none { it.code < 32 || it == '/' || it == '\\' })
        return text
    }
}
