package com.imagefind.transfer

/** Paths are validated before touching a destination or creating a local file. */
object ArchivePaths {
    fun checked(raw: String): String {
        require(!raw.contains('\\') && !raw.contains('\u0000') && !raw.startsWith('/') &&
            !Regex("^[A-Za-z]:").containsMatchIn(raw)) { "压缩包包含不安全路径" }
        val name = raw.trimEnd('/')
        require(name.isNotEmpty() && name.split('/').all { it.isNotEmpty() && it != "." && it != ".." }) {
            "压缩包包含越界路径"
        }
        return name
    }
}
