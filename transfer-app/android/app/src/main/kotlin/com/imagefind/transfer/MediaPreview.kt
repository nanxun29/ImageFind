package com.imagefind.transfer

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import android.net.Uri
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException

class MediaPreview(private val context: Context) {
    fun image(raw: String): ByteArray {
        fun input() = if (raw.startsWith("content://")) context.contentResolver.openInputStream(Uri.parse(raw))
            ?: throw IOException("请重新授权本机图片") else {
            val file = File(raw).canonicalFile
            require(file.path.startsWith(context.filesDir.canonicalPath + File.separator)) { "只允许预览应用内暂存图片" }
            file.inputStream()
        }
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        input().use { BitmapFactory.decodeStream(it, null, bounds) }
        require(bounds.outWidth > 0 && bounds.outHeight > 0 && bounds.outWidth.toLong() * bounds.outHeight <= 100000000) { "设备无法预览此格式或图片超过 1 亿像素；仍可传输原件" }
        var sample = 1
        while (bounds.outWidth / sample > 2048 || bounds.outHeight / sample > 2048) sample *= 2
        val bitmap = input().use { BitmapFactory.decodeStream(it, null, BitmapFactory.Options().apply { inSampleSize = sample }) }
            ?: throw IOException("图片解码失败，仍可传输原件")
        val orientation = runCatching { input().use { ExifInterface(it).getAttributeInt(ExifInterface.TAG_ORIENTATION, 1) } }.getOrDefault(1)
        val matrix = Matrix()
        when (orientation) {
            2 -> matrix.setScale(-1f, 1f)
            3 -> matrix.setRotate(180f)
            4 -> matrix.setScale(1f, -1f)
            5 -> { matrix.setRotate(90f); matrix.postScale(-1f, 1f) }
            6 -> matrix.setRotate(90f)
            7 -> { matrix.setRotate(270f); matrix.postScale(-1f, 1f) }
            8 -> matrix.setRotate(270f)
        }
        val rotated = Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
        return try { ByteArrayOutputStream().use { output -> rotated.compress(Bitmap.CompressFormat.PNG, 100, output); output.toByteArray() } }
        finally { if (rotated !== bitmap) rotated.recycle(); bitmap.recycle() }
    }
}
