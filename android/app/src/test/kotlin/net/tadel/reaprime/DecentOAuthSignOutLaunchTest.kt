package net.tadel.reaprime

import android.app.Activity
import android.content.Intent
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.StandardMethodCodec
import java.nio.ByteBuffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [29, 35])
class DecentOAuthSignOutLaunchTest {
    private lateinit var messenger: RecordingMessenger
    private lateinit var host: Activity

    @Before
    fun setUp() {
        DecentOAuthBrowser.hostResumed()
        messenger = RecordingMessenger()
        host = Robolectric.buildActivity(Activity::class.java).setup().get()
        DecentOAuthBrowser.attach(messenger, host)
    }

    @Test
    fun `sign out opens the approved page in the system browser`() {
        assertTrue(signOut("https://decentespresso.com/support/logout"))

        val started = shadowOf(host).nextStartedActivity

        assertEquals(Intent.ACTION_VIEW, started?.action)
        assertEquals(
            "https://decentespresso.com/support/logout",
            started?.data?.toString(),
        )
    }

    @Test
    fun `another host is refused and nothing is launched`() {
        assertTrue(!signOut("https://example.invalid/support/logout"))

        assertNull(shadowOf(host).nextStartedActivity)
    }

    @Test
    fun `a userinfo variant is refused and nothing is launched`() {
        assertTrue(!signOut("https://decentespresso.com@example.invalid/support/logout"))

        assertNull(shadowOf(host).nextStartedActivity)
    }

    @Test
    fun `a port variant is refused and nothing is launched`() {
        assertTrue(!signOut("https://decentespresso.com:8443/support/logout"))

        assertNull(shadowOf(host).nextStartedActivity)
    }

    @Test
    fun `a query variant is refused and nothing is launched`() {
        assertTrue(!signOut("https://decentespresso.com/support/logout?next=1"))

        assertNull(shadowOf(host).nextStartedActivity)
    }

    @Test
    fun `a fragment variant is refused and nothing is launched`() {
        assertTrue(!signOut("https://decentespresso.com/support/logout#done"))

        assertNull(shadowOf(host).nextStartedActivity)
    }

    @Test
    fun `a trailing slash variant is refused and nothing is launched`() {
        assertTrue(!signOut("https://decentespresso.com/support/logout/"))

        assertNull(shadowOf(host).nextStartedActivity)
    }

    @Test
    fun `another path is refused and nothing is launched`() {
        assertTrue(!signOut("https://decentespresso.com/support/oauth2/authorize"))

        assertNull(shadowOf(host).nextStartedActivity)
    }

    @Test
    fun `a cleartext page is refused and nothing is launched`() {
        assertTrue(!signOut("http://decentespresso.com/support/logout"))

        assertNull(shadowOf(host).nextStartedActivity)
    }

    @Test
    fun `a request without a page is refused`() {
        assertTrue(!signOut(null))

        assertNull(shadowOf(host).nextStartedActivity)
    }

    private fun signOut(uri: String?): Boolean =
        messenger.invoke(
            DecentOAuthBrowser.CHANNEL,
            MethodCall("signOut", mapOf("uri" to uri)),
        ) as Boolean

    private class RecordingMessenger : BinaryMessenger {
        private val handlers = mutableMapOf<String, BinaryMessenger.BinaryMessageHandler?>()

        override fun send(channel: String, message: ByteBuffer?) {}

        override fun send(
            channel: String,
            message: ByteBuffer?,
            callback: BinaryMessenger.BinaryReply?,
        ) {}

        override fun setMessageHandler(
            channel: String,
            handler: BinaryMessenger.BinaryMessageHandler?,
        ) {
            handlers[channel] = handler
        }

        override fun setMessageHandler(
            channel: String,
            handler: BinaryMessenger.BinaryMessageHandler?,
            taskQueue: BinaryMessenger.TaskQueue?,
        ) {
            handlers[channel] = handler
        }

        fun invoke(channel: String, call: MethodCall): Any? {
            val handler = handlers[channel] ?: throw AssertionError("no handler on $channel")
            var envelope: ByteBuffer? = null
            var replied = false
            handler.onMessage(readable(StandardMethodCodec.INSTANCE.encodeMethodCall(call))) {
                envelope = it
                replied = true
            }
            if (!replied) throw AssertionError("no reply for ${call.method}")
            return StandardMethodCodec.INSTANCE.decodeEnvelope(readable(envelope!!))
        }

        private fun readable(buffer: ByteBuffer): ByteBuffer {
            val copy = buffer.duplicate()
            copy.rewind()
            return copy
        }
    }
}
