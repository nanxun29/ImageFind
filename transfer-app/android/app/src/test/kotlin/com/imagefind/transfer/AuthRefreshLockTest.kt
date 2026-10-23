package com.imagefind.transfer

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.nio.ByteBuffer
import org.junit.Assert.*
import org.junit.Test

class AuthRefreshLockTest {
    private class Messenger : BinaryMessenger {
        var handler: BinaryMessenger.BinaryMessageHandler? = null
        override fun send(channel: String, message: ByteBuffer?) {}
        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {}
        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) { this.handler = handler }
        fun call(method: String): MutableList<Any?> {
            val replies = mutableListOf<Any?>()
            val message = StandardMethodCodec.INSTANCE.encodeMethodCall(MethodCall(method, null))
            message.flip()
            handler!!.onMessage(message) { data ->
                data!!.flip()
                replies.add(StandardMethodCodec.INSTANCE.decodeEnvelope(data))
            }
            return replies
        }
    }

    @Test fun destroyingOwnerUnblocksBackgroundAndStaleReleaseCannotUnlockNewOwner() {
        val ui = Messenger(); val background = Messenger(); val other = Messenger()
        val uiChannel = MethodChannel(ui, "lock")
        val bgChannel = MethodChannel(background, "lock")
        val otherChannel = MethodChannel(other, "lock")
        listOf(uiChannel, bgChannel, otherChannel).forEach { AuthRefreshLock.attach(it) }
        try {
            assertEquals(1, ui.call("acquire").size)
            val backgroundAcquired = background.call("acquire")
            assertTrue(backgroundAcquired.isEmpty())
            // Simulate Activity / Flutter engine destruction during a network refresh.
            AuthRefreshLock.detach(uiChannel)
            assertEquals(1, backgroundAcquired.size)
            val otherAcquired = other.call("acquire")
            AuthRefreshLock.attach(uiChannel)
            ui.call("release")
            assertTrue(otherAcquired.isEmpty())
            background.call("release")
            assertEquals(1, otherAcquired.size)
        } finally {
            listOf(uiChannel, bgChannel, otherChannel).forEach { AuthRefreshLock.detach(it) }
        }
    }

    @Test fun destroyedWaiterIsRemovedWithoutBlockingTheNextEngine() {
        val owner = Messenger(); val dead = Messenger(); val next = Messenger()
        val channels = listOf(owner, dead, next).map { MethodChannel(it, "lock").also { channel -> AuthRefreshLock.attach(channel) } }
        try {
            owner.call("acquire")
            val deadReply = dead.call("acquire")
            val nextReply = next.call("acquire")
            AuthRefreshLock.detach(channels[1])
            owner.call("release")
            assertTrue(deadReply.isEmpty())
            assertEquals(1, nextReply.size)
        } finally { channels.forEach { AuthRefreshLock.detach(it) } }
    }
}
