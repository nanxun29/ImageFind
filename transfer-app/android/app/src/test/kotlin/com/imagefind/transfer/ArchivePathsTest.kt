package com.imagefind.transfer

import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class ArchivePathsTest {
    @Test fun rejectsPathTraversalBeforeExtraction() {
        for (path in listOf("../secret", "a/../../secret", "/root/file", "C:/file", "a\\file", "a\u0000file", "a//file", "./file")) {
            assertThrows(IllegalArgumentException::class.java) { ArchivePaths.checked(path) }
        }
    }
    @Test fun retainsUnicodeFoldersAndDoesNotTreatPicturesAsDirectories() {
        assertEquals("旅行/照片", ArchivePaths.checked("旅行/照片/"))
        assertEquals("image", FileKinds.kind("相片.HEIC"))
        assertEquals("archive", FileKinds.kind("旅行.7z"))
        assertEquals("file", FileKinds.kind("说明.txt"))
    }
}
