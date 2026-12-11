package net.tadel.reaprime

import android.app.Activity
import android.os.Build
import android.view.View
import android.view.Window
import android.view.WindowInsets
import io.flutter.embedding.android.FlutterFragment
import io.flutter.embedding.engine.FlutterJNI
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.embedding.engine.systemchannels.PlatformChannel
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.JSONMethodCodec
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.platform.PlatformPlugin
import java.nio.ByteBuffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.Implements
import org.robolectric.shadows.ShadowLooper

@Implements(className = "android.view.InsetsController", minSdk = 30)
class UnshadowedInsetsController

private class CapturingDartExecutor(activity: Activity) :
    DartExecutor(FlutterJNI(), activity.assets) {
    val handlers = mutableMapOf<String, BinaryMessenger.BinaryMessageHandler?>()

    override fun send(channel: String, message: ByteBuffer?) = Unit

    override fun send(
        channel: String,
        message: ByteBuffer?,
        callback: BinaryMessenger.BinaryReply?,
    ) = Unit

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
}

@RunWith(RobolectricTestRunner::class)
@Suppress("DEPRECATION")
class OnboardingSystemUiBridgeTest {
    private lateinit var activity: Activity

    private val layoutFlags =
        View.SYSTEM_UI_FLAG_LAYOUT_STABLE or
            View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or
            View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION

    private val appBaseline = layoutFlags or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION

    private class Recorder {
        val calls = mutableListOf<String>()
        var imeVisible = false
    }

    @Before
    fun setUp() {
        activity = Robolectric.buildActivity(Activity::class.java).setup().get()
    }

    private fun window(): Window = activity.window

    private fun recordingBridge(recorder: Recorder): OnboardingSystemUiBridge =
        OnboardingSystemUiBridge(
            window = window(),
            hideBars = { recorder.calls += "hide" },
            showBars = { recorder.calls += "show" },
            restoreFlutterPolicy = { recorder.calls += "restore" },
            isImeVisible = { recorder.imeVisible },
        )

    private fun systemUiFlags(): Int = window().decorView.systemUiVisibility

    private fun seedAppBaseline() {
        window().decorView.systemUiVisibility = appBaseline
    }

    @Test
    @Config(sdk = [29])
    fun `begin hides only the navigation bar and preserves the status bar layout`() {
        seedAppBaseline()

        OnboardingSystemUiBridge(window = window()).begin(1)

        val flags = systemUiFlags()
        assertTrue(flags and View.SYSTEM_UI_FLAG_HIDE_NAVIGATION != 0)
        assertTrue(flags and View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY != 0)
        assertEquals(0, flags and View.SYSTEM_UI_FLAG_FULLSCREEN)
        assertEquals(layoutFlags, flags and layoutFlags)
    }

    @Test
    @Config(sdk = [29])
    fun `end replays the Flutter policy before showing the bar it leaves visible`() {
        val recorder = Recorder()
        val bridge = recordingBridge(recorder)

        bridge.begin(7)
        bridge.end(7)

        assertEquals(listOf("hide", "restore", "show"), recorder.calls)

        bridge.begin(8)
        bridge.end(8)
        assertEquals(
            listOf("hide", "restore", "show", "hide", "restore", "show"),
            recorder.calls,
        )
    }

    @Test
    @Config(sdk = [29])
    fun `end leaves the navigation bar alone when the replayed policy keeps it hidden`() {
        seedAppBaseline()
        val recorder = Recorder()
        val bridge =
            OnboardingSystemUiBridge(
                window = window(),
                hideBars = { recorder.calls += "hide" },
                showBars = { recorder.calls += "show" },
                restoreFlutterPolicy = {
                    recorder.calls += "restore"
                    window().decorView.systemUiVisibility = appBaseline
                },
            )

        bridge.begin(7)
        bridge.end(7)

        assertEquals(listOf("hide", "restore"), recorder.calls)
        assertTrue(systemUiFlags() and View.SYSTEM_UI_FLAG_HIDE_NAVIGATION != 0)
    }

    @Test
    @Config(sdk = [29])
    fun `end shows the navigation bar when no Flutter policy replay is supplied`() {
        val recorder = Recorder()

        val bridge =
            OnboardingSystemUiBridge(
                window = window(),
                hideBars = { recorder.calls += "hide" },
                showBars = { recorder.calls += "show" },
            )

        bridge.begin(7)
        bridge.end(7)

        assertEquals(listOf("hide", "show"), recorder.calls)
    }

    @Test
    @Config(sdk = [29])
    fun `a focus callback re-entering restore cannot hide over the successor`() {
        val recorder = Recorder()
        lateinit var bridge: OnboardingSystemUiBridge
        bridge =
            OnboardingSystemUiBridge(
                window = window(),
                hideBars = { recorder.calls += "hide" },
                showBars = { recorder.calls += "show" },
                restoreFlutterPolicy = {
                    recorder.calls += "restore"
                    bridge.onWindowFocusGained()
                },
                isImeVisible = { false },
            )

        bridge.begin(1)
        bridge.end(1)

        assertEquals(listOf("hide", "restore", "show"), recorder.calls)
        assertEquals(0, systemUiFlags() and View.SYSTEM_UI_FLAG_HIDE_NAVIGATION)

        bridge.onWindowFocusGained()
        assertEquals(listOf("hide", "restore", "show"), recorder.calls)
    }

    @Test
    @Config(sdk = [29])
    fun `a stale end from a superseded lease restores nothing`() {
        val recorder = Recorder()
        val bridge = recordingBridge(recorder)

        bridge.begin(1)
        bridge.begin(2)
        bridge.end(1)
        assertEquals(listOf("hide", "hide"), recorder.calls)

        bridge.end(2)
        assertEquals(listOf("hide", "hide", "restore", "show"), recorder.calls)

        bridge.end(2)
        assertEquals(listOf("hide", "hide", "restore", "show"), recorder.calls)
    }

    @Test
    @Config(sdk = [29])
    fun `regaining window focus re-hides once only while a lease is active`() {
        val recorder = Recorder()
        val bridge = recordingBridge(recorder)

        bridge.onWindowFocusGained()
        assertEquals(emptyList<String>(), recorder.calls)

        bridge.begin(1)
        bridge.onWindowFocusGained()
        assertEquals(listOf("hide", "hide"), recorder.calls)

        bridge.end(1)
        bridge.onWindowFocusGained()
        assertEquals(listOf("hide", "hide", "restore", "show"), recorder.calls)
    }

    @Test
    @Config(sdk = [29])
    fun `focus and reapply never hide while the keyboard is visible`() {
        val recorder = Recorder()
        val bridge = recordingBridge(recorder)
        bridge.begin(1)
        recorder.calls.clear()

        recorder.imeVisible = true
        bridge.onWindowFocusGained()
        bridge.reapply(1)
        assertEquals(emptyList<String>(), recorder.calls)

        recorder.imeVisible = false
        bridge.reapply(1)
        bridge.onWindowFocusGained()
        assertEquals(listOf("hide", "hide"), recorder.calls)
    }

    @Test
    @Config(sdk = [29])
    fun `a reapply for a superseded or ended lease is ignored`() {
        val recorder = Recorder()
        val bridge = recordingBridge(recorder)
        bridge.begin(3)
        recorder.calls.clear()

        bridge.reapply(2)
        assertEquals(emptyList<String>(), recorder.calls)

        bridge.reapply(3)
        assertEquals(listOf("hide"), recorder.calls)

        bridge.end(3)
        recorder.calls.clear()
        bridge.reapply(3)
        bridge.onWindowFocusGained()
        assertEquals(emptyList<String>(), recorder.calls)
    }

    @Test
    @Config(sdk = [35])
    fun `the lease and focus policy holds on the modern SDK branch`() {
        val recorder = Recorder()
        val bridge = recordingBridge(recorder)

        bridge.begin(1)
        bridge.onWindowFocusGained()
        bridge.begin(2)
        bridge.end(1)
        assertEquals(listOf("hide", "hide", "hide"), recorder.calls)

        bridge.end(2)
        bridge.end(2)
        assertEquals(listOf("hide", "hide", "hide", "restore", "show"), recorder.calls)

        bridge.onWindowFocusGained()
        assertEquals(listOf("hide", "hide", "hide", "restore", "show"), recorder.calls)
    }

    @Test
    fun `the restore replay uses the public FlutterFragment API`() {
        val replay: (FlutterFragment) -> Unit = { fragment ->
            fragment.updateSystemUiOverlays()
        }

        assertNotNull(replay)
    }
}

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], shadows = [UnshadowedInsetsController::class])
class OnboardingSystemUiHandoffTest {
    private lateinit var activity: Activity
    private lateinit var messenger: CapturingDartExecutor
    private lateinit var bridge: OnboardingSystemUiBridge

    private val navigationBars = WindowInsets.Type.navigationBars()

    @Before
    fun setUp() {
        assertEquals(34, Build.VERSION.SDK_INT)
        activity = Robolectric.buildActivity(Activity::class.java).setup().visible().get()
        messenger = CapturingDartExecutor(activity)
        val platformPlugin = PlatformPlugin(activity, PlatformChannel(messenger))
        bridge =
            OnboardingSystemUiBridge(
                window = activity.window,
                restoreFlutterPolicy = platformPlugin::updateSystemUiOverlays,
            )
    }

    private fun systemChrome(method: String, arguments: Any?) {
        val handler = requireNotNull(messenger.handlers["flutter/platform"])
        val message =
            JSONMethodCodec.INSTANCE
                .encodeMethodCall(MethodCall(method, arguments))
                .also { it.rewind() }
        handler.onMessage(message) { requireNotNull(it) }
    }

    private fun systemUiMode(mode: String) =
        systemChrome("SystemChrome.setEnabledSystemUIMode", mode)

    private fun systemUiOverlays(vararg overlays: String) =
        systemChrome("SystemChrome.setEnabledSystemUIOverlays", overlays.toList())

    private fun appBaseline() = systemUiOverlays("SystemUiOverlay.top")

    private fun systemUiFlags(): Int = activity.window.decorView.systemUiVisibility

    private fun navigationHiddenByLegacyFlags(): Boolean =
        systemUiFlags() and View.SYSTEM_UI_FLAG_HIDE_NAVIGATION != 0

    private fun requestedVisibleTypes(): Int {
        val controller = requireNotNull(activity.window.decorView.windowInsetsController)
        val field = controller.javaClass.getDeclaredField("mRequestedVisibleTypes")
        field.isAccessible = true
        return field.getInt(controller)
    }

    private fun assertNavigationRequestedHidden() {
        assertEquals(0, requestedVisibleTypes() and navigationBars)
        assertTrue(navigationHiddenByLegacyFlags())
    }

    private fun assertNavigationRequestedVisible() {
        assertTrue(requestedVisibleTypes() and navigationBars != 0)
        assertFalse(navigationHiddenByLegacyFlags())
    }

    @Test
    fun `completing onboarding before the skin asks for immersive sticky keeps navigation hidden`() {
        appBaseline()
        bridge.begin(1)
        ShadowLooper.idleMainLooper()

        bridge.end(1)
        systemUiMode("SystemUiMode.immersiveSticky")
        ShadowLooper.idleMainLooper()

        assertNavigationRequestedHidden()
    }

    @Test
    fun `completing onboarding over a skin that already asked for immersive sticky keeps it hidden`() {
        appBaseline()
        bridge.begin(1)
        ShadowLooper.idleMainLooper()
        systemUiMode("SystemUiMode.immersiveSticky")

        bridge.end(1)
        ShadowLooper.idleMainLooper()

        assertNavigationRequestedHidden()
    }

    @Test
    fun `an edge to edge destination that was already in force gets the navigation bar back`() {
        systemUiMode("SystemUiMode.edgeToEdge")
        bridge.begin(1)
        ShadowLooper.idleMainLooper()

        bridge.end(1)
        ShadowLooper.idleMainLooper()

        assertNavigationRequestedVisible()
    }

    @Test
    fun `a legacy policy that shows the navigation bar gets it back`() {
        appBaseline()
        bridge.begin(1)
        ShadowLooper.idleMainLooper()
        systemUiOverlays("SystemUiOverlay.top", "SystemUiOverlay.bottom")

        bridge.end(1)
        ShadowLooper.idleMainLooper()

        assertNavigationRequestedVisible()
    }
}
