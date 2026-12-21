package net.tadel.reaprime

import android.app.Activity
import android.content.Intent
import android.net.Uri
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.StandardMethodCodec
import java.nio.ByteBuffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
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
@Suppress("DEPRECATION")
class DecentOAuthCallbackReturnTest {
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
    fun `handled callback returns to the host activity`() {
        assertTrue(startAttempt(1))

        val started = shadowOf(callback("state-1")).nextStartedActivity

        assertNotNull("a handled callback must bring the host activity forward", started)
        assertEquals(MainActivity::class.java.name, started.component?.className)
        assertTrue(started.flags and Intent.FLAG_ACTIVITY_NEW_TASK != 0)
        assertTrue(started.flags and Intent.FLAG_ACTIVITY_CLEAR_TOP != 0)
        assertTrue(started.flags and Intent.FLAG_ACTIVITY_SINGLE_TOP != 0)
        assertEquals(listOf("callback"), messenger.statuses())
    }

    @Test
    fun `callback without a pending attempt stays in the browser`() {
        val activity = callback("state-1")

        assertNull(shadowOf(activity).nextStartedActivity)
        assertTrue(activity.isFinishing)
        assertEquals(listOf<String>(), messenger.statuses())
    }

    @Test
    fun `mismatched state is rejected and still returns to the host`() {
        assertTrue(startAttempt(1, state = "state-1"))

        val started = shadowOf(callback("state-2")).nextStartedActivity

        assertEquals(MainActivity::class.java.name, started?.component?.className)
        assertEquals(listOf("rejected"), messenger.statuses())
    }

    @Test
    fun `host resume still cancels a pending attempt that was never delivered`() {
        assertTrue(startAttempt(1))

        DecentOAuthBrowser.hostResumed()

        assertEquals(listOf("cancelled"), messenger.statuses())
    }

    @Test
    fun `host resume after delivery does not cancel the delivered attempt`() {
        assertTrue(startAttempt(1))
        callback("state-1")

        DecentOAuthBrowser.hostResumed()

        assertEquals(listOf("callback"), messenger.statuses())
    }

    @Test
    fun `closing the browser leaves nothing pending for a late callback`() {
        assertTrue(startAttempt(1))

        messenger.invoke(
            DecentOAuthBrowser.CHANNEL,
            MethodCall("close", mapOf("attempt" to 1)),
        )
        val activity = callback("state-1")

        assertNull(shadowOf(activity).nextStartedActivity)
        assertEquals(listOf<String>(), messenger.statuses())
    }

    @Test
    fun `duplicate callback neither delivers again nor returns twice`() {
        assertTrue(startAttempt(1))
        assertNotNull(shadowOf(callback("state-1")).nextStartedActivity)

        val duplicate = callback("state-1")

        assertNull(shadowOf(duplicate).nextStartedActivity)
        assertEquals(listOf("callback"), messenger.statuses())
    }

    private fun startAttempt(attempt: Int, state: String = "state-$attempt"): Boolean {
        val started = messenger.invoke(
            DecentOAuthBrowser.CHANNEL,
            MethodCall(
                "start",
                mapOf(
                    "attempt" to attempt,
                    "authorizationUri" to
                        "https://authorization.invalid/oauth2/authorize?state=$state",
                    "redirectUri" to "com.decentespresso.decaid:/oauth2redirect",
                    "state" to state,
                ),
            ),
        ) as Boolean
        drainStartedActivities()
        return started
    }

    private fun drainStartedActivities() {
        while (shadowOf(host).nextStartedActivity != null) {}
    }

    private fun callback(state: String): DecentOAuthCallbackActivity {
        val intent = Intent(
            Intent.ACTION_VIEW,
            Uri.parse(
                "com.decentespresso.decaid:/oauth2redirect" +
                    "?code=synthetic-fixture&state=$state",
            ),
        )
        return Robolectric.buildActivity(DecentOAuthCallbackActivity::class.java, intent)
            .create()
            .get()
    }

    private class RecordingMessenger : BinaryMessenger {
        private val handlers = mutableMapOf<String, BinaryMessenger.BinaryMessageHandler?>()
        private val sent = mutableListOf<Pair<String, ByteBuffer?>>()

        override fun send(channel: String, message: ByteBuffer?) {
            sent.add(channel to message)
        }

        override fun send(
            channel: String,
            message: ByteBuffer?,
            callback: BinaryMessenger.BinaryReply?,
        ) {
            sent.add(channel to message)
        }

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

        fun statuses(): List<String> = sent
            .filter { it.first == DecentOAuthBrowser.CHANNEL && it.second != null }
            .map { StandardMethodCodec.INSTANCE.decodeMethodCall(readable(it.second!!)) }
            .filter { it.method == "oauthResult" }
            .mapNotNull { (it.arguments as? Map<*, *>)?.get("status") as? String }

        private fun readable(buffer: ByteBuffer): ByteBuffer {
            val copy = buffer.duplicate()
            copy.rewind()
            return copy
        }
    }
}
