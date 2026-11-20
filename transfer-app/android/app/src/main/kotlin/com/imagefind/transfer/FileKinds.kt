package com.imagefind.transfer

object FileKinds {
    private val images = setOf("jpg", "jpeg", "png", "webp", "gif", "bmp", "tif", "tiff", "heic", "heif")
    private val videos = setOf("3gp", "asf", "avi", "flv", "m2ts", "m4v", "mkv", "mov", "mp4", "mpeg", "mpg", "mts", "ogv", "ts", "vob", "webm", "wmv")
    fun kind(name: String) = when (name.substringAfterLast('.', "").lowercase()) {
        in images -> "image"
        in videos -> "video"
        "zip", "7z", "rar" -> "archive"
        else -> "file"
    }
    fun isMedia(name: String) = kind(name) in setOf("image", "video")
}
