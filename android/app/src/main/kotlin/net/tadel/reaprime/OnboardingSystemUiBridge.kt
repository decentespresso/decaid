package net.tadel.reaprime

import android.view.View
import android.view.Window
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat

class OnboardingSystemUiBridge(
    private val window: Window,
    hideBars: (() -> Unit)? = null,
    showBars: (() -> Unit)? = null,
    private val restoreFlutterPolicy: (() -> Unit)? = null,
    isImeVisible: (() -> Boolean)? = null,
) {
    private val hideBars: () -> Unit = hideBars ?: { hideNavigationBars() }
    private val showBars: () -> Unit = showBars ?: { showNavigationBars() }
    private val imeVisible: () -> Boolean = isImeVisible ?: { isImeVisibleNow() }

    private var activeToken: Int? = null

    fun begin(token: Int) {
        activeToken = token
        hideBars()
    }

    fun end(token: Int) {
        if (activeToken != token) return
        activeToken = null
        val restore = restoreFlutterPolicy
        if (restore == null) {
            showBars()
            return
        }
        restore()
        if (navigationHiddenByReplayedPolicy()) return
        showBars()
    }

    fun reapply(token: Int) {
        if (activeToken != token) return
        if (imeVisible()) return
        hideBars()
    }

    fun onWindowFocusGained() {
        if (activeToken == null) return
        if (imeVisible()) return
        hideBars()
    }

    private fun hideNavigationBars() {
        val controller = WindowCompat.getInsetsController(window, window.decorView)
        controller.systemBarsBehavior =
            WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        controller.hide(WindowInsetsCompat.Type.navigationBars())
    }

    private fun showNavigationBars() {
        WindowCompat.getInsetsController(window, window.decorView)
            .show(WindowInsetsCompat.Type.navigationBars())
    }

    private fun navigationHiddenByReplayedPolicy(): Boolean =
        window.decorView.systemUiVisibility and View.SYSTEM_UI_FLAG_HIDE_NAVIGATION != 0

    private fun isImeVisibleNow(): Boolean {
        val insets = window.decorView.rootWindowInsets ?: return false
        return WindowInsetsCompat.toWindowInsetsCompat(insets, window.decorView)
            .isVisible(WindowInsetsCompat.Type.ime())
    }
}
