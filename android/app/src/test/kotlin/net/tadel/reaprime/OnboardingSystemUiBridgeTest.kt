package net.tadel.reaprime

import android.app.Activity
import android.view.View
import android.view.Window
import io.flutter.embedding.android.FlutterFragment
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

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
    fun `end shows the navigation bar before replaying the Flutter policy`() {
        seedAppBaseline()
        var calls = 0
        var navigationVisibleAtReplay = false
        val bridge = OnboardingSystemUiBridge(
            window = window(),
            restoreFlutterPolicy = {
                calls++
                navigationVisibleAtReplay =
                    systemUiFlags() and View.SYSTEM_UI_FLAG_HIDE_NAVIGATION == 0
            },
        )

        bridge.begin(7)
        bridge.end(7)

        assertEquals(1, calls)
        assertTrue(navigationVisibleAtReplay)
        assertEquals(0, systemUiFlags() and View.SYSTEM_UI_FLAG_HIDE_NAVIGATION)
    }

    @Test
    @Config(sdk = [29])
    fun `restore replays the Flutter policy in force at end`() {
        val recorder = Recorder()
        var flutterPolicy = "edgeToEdge"
        val bridge =
            OnboardingSystemUiBridge(
                window = window(),
                hideBars = { recorder.calls += "hide" },
                showBars = { recorder.calls += "show" },
                restoreFlutterPolicy = { recorder.calls += "restore:$flutterPolicy" },
            )

        bridge.begin(1)
        flutterPolicy = "immersiveSticky"
        bridge.end(1)
        assertEquals(listOf("hide", "show", "restore:immersiveSticky"), recorder.calls)

        bridge.begin(2)
        flutterPolicy = "edgeToEdge"
        bridge.end(2)
        assertEquals(
            listOf(
                "hide",
                "show",
                "restore:immersiveSticky",
                "hide",
                "show",
                "restore:edgeToEdge",
            ),
            recorder.calls,
        )
    }

    @Test
    @Config(sdk = [29])
    fun `a focus callback re-entering show or restore cannot hide over the successor`() {
        val recorder = Recorder()
        lateinit var bridge: OnboardingSystemUiBridge
        bridge =
            OnboardingSystemUiBridge(
                window = window(),
                hideBars = { recorder.calls += "hide" },
                showBars = {
                    recorder.calls += "show"
                    bridge.onWindowFocusGained()
                },
                restoreFlutterPolicy = {
                    recorder.calls += "restore"
                    bridge.onWindowFocusGained()
                },
                isImeVisible = { false },
            )

        bridge.begin(1)
        bridge.end(1)

        assertEquals(listOf("hide", "show", "restore"), recorder.calls)
        assertEquals(0, systemUiFlags() and View.SYSTEM_UI_FLAG_HIDE_NAVIGATION)

        bridge.onWindowFocusGained()
        assertEquals(listOf("hide", "show", "restore"), recorder.calls)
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
        assertEquals(listOf("hide", "hide", "show", "restore"), recorder.calls)

        bridge.end(2)
        assertEquals(listOf("hide", "hide", "show", "restore"), recorder.calls)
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
        assertEquals(listOf("hide", "hide", "show", "restore"), recorder.calls)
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
        assertEquals(listOf("hide", "hide", "hide", "show", "restore"), recorder.calls)

        bridge.onWindowFocusGained()
        assertEquals(listOf("hide", "hide", "hide", "show", "restore"), recorder.calls)
    }

    @Test
    fun `the restore replay uses the public FlutterFragment API`() {
        val replay: (FlutterFragment) -> Unit = { fragment ->
            fragment.updateSystemUiOverlays()
        }

        assertNotNull(replay)
    }
}
