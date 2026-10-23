package com.imagefind.mobile

import java.io.ByteArrayInputStream
import java.io.InputStream
import org.junit.Assert.*
import org.junit.Test

class UploadHashSessionsTest {
    private class Zeros(private var remaining: Long) : InputStream() {
        override fun read(): Int = if (remaining-- > 0) 0 else -1
        override fun read(b: ByteArray, off: Int, len: Int): Int {
            if (remaining <= 0) return -1
            val n = minOf(len.toLong(), remaining).toInt()
            b.fill(0, off, off + n); remaining -= n.toLong(); return n
        }
    }

    @Test fun largeStreamsMatchIndependentPythonSha256AcrossIntegerBoundaries() {
        val cases = mapOf(
            1073741823L to "202e4e51d4369050dd84d6a54cdc31b2e049d3c1487712488297e3d7a4a17241",
            1073741824L to "49bc20df15e412a64472421e13fe86ff1c5165e18b2afccf160d4dc19fe68a14",
            1073741825L to "6d9bfe50425f2dfe4e2ac07efee1f0bc9d567348ad4aed62704ffe6f5884e9a8",
            1805050367L to "920ec762f4f6d13d5a209b9c91a0e1c88f37a8e53fae8fc182bb39b5585e92b5",
            2147483647L to "25ba9187e4e7b89d2a7f1a49f0155c233ea8fe0b19c881bc53d23fd7b93deda0",
            2147483648L to "a7c744c13cc101ed66c29f672f92455547889cc586ce6d44fe76ae824958ea51",
            2147483649L to "b8030a8ab89280935633d8d991da3d9907c0f12e8b6fc3bfc515f4d440872b6e",
            4294967297L to "fbb82f7b353676bb562eb82157fcf0ea42c36492ca13ee56dbf82c08b6802c5c"
        )
        for ((size, expected) in cases) {
            val session = UploadHashSessions.Session(size, Zeros(size))
            session.run()
            assertEquals(size, session.status()["read"])
            assertEquals(expected, session.status()["digest"])
            assertNull(session.status()["error"])
        }
    }

    @Test fun incompleteStreamNeverProducesDigest() {
        val session = UploadHashSessions.Session(12L, ByteArrayInputStream(byteArrayOf(1, 2, 3)))
        session.run()
        assertEquals(3L, session.status()["read"])
        assertNull(session.status()["digest"])
        assertEquals("read", session.status()["errorKind"])
    }

    @Test fun pauseResumeKeepsOwnedStreamAndDigest() {
        val session = UploadHashSessions.Session(3L, ByteArrayInputStream(byteArrayOf(1, 2, 3)))
        session.pause()
        val worker = Thread { session.run() }; worker.start()
        assertEquals(0L, session.status()["read"])
        session.resume(); worker.join(2000)
        assertFalse(worker.isAlive)
        assertNotNull(session.status()["digest"])
        session.close()
    }
}
