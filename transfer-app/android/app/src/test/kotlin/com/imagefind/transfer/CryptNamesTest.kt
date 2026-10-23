package com.imagefind.transfer
import org.junit.Test
import org.junit.Assert.*
class CryptNamesTest {
    private fun hex(s: String) = s.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
    private val key = hex("725d43008726d2a7e20fd6677002bd21dd12f9dd3e957468093eb3b6db390af9")
    private val tweak = hex("e4b116db38ab3cb2ada205f6dfc707fc")
    private fun check(name: String, encoded: String) {
        assertEquals(encoded, CryptNames.encode(name, key, tweak))
        assertEquals(name, CryptNames.decode(encoded, key, tweak))
    }
    @Test fun matchesRclone1703Vectors() {
        check("video.mp4", "s89a36f6h2pncutj5fk34tnnms")
        check("视频.mp4", "i9u3vq6ln6547brhlgtn6sesc8")
        check("旅行 2026", "g51ti76pkurv4l2k1blh1tt8ug")
        check("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "5ihjia7fnsdqkotaj0hqfsbqn42kblf8nfvh420dkj911l8o1ealnnhqvg4tdvsmk62ta1onik3d5njr7445f09n4bapu0rv8ah6442bquqdinafmroh6t7rsnentbqlqn06vbmanttp832hl83oubj124g8hnhdt02f6q5jbsr68a2goba3bgfg6dk6j8jrravelnfqd1qjqt7gskb96sfl7rqcnc9onf50eho")
        check("é😀", "ks1bv7d61nnljc9l5t8f36b84g")
    }
    @Test fun rejectsUnsafeNamesAndInvalidCiphertext() {
        for (name in listOf("..", "a/b", "a\\b")) {
            assertThrows(IllegalArgumentException::class.java) { CryptNames.encode(name, key, tweak) }
        }
        assertThrows(IllegalArgumentException::class.java) { CryptNames.decode("invalid-name", key, tweak) }
    }
}
