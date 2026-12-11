package net.tadel.reaprime

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import androidx.browser.customtabs.CustomTabsIntent
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

object DecentOAuthBrowser {
    const val CHANNEL = "com.decentespresso.decaid/oauth_browser"

    private const val RESULT_METHOD = "oauthResult"
    private const val REGISTERED_SCHEME = "com.decentespresso.decaid"
    private const val REGISTERED_PATH = "/oauth2redirect"
    private const val WEBSITE_SIGN_OUT_URL = "https://decentespresso.com/support/logout"

    private class Attempt(val id: Int, val state: String, val redirect: Uri)

    private var channel: MethodChannel? = null
    private var pending: Attempt? = null

    fun attach(messenger: BinaryMessenger, activity: Activity) {
        val browserChannel = MethodChannel(messenger, CHANNEL)
        browserChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> result.success(start(activity, call.arguments))
                "signOut" -> result.success(signOut(activity, call.arguments))
                "close" -> {
                    close(attemptId(call.arguments))
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        channel = browserChannel
    }

    fun deliver(intent: Intent?): Boolean {
        val uri = intent?.data ?: return false
        val attempt = pending ?: return false
        if (uri.fragment != null || uri.authority != null) return false
        if (uri.scheme?.lowercase() != attempt.redirect.scheme?.lowercase()) return false
        if (uri.path != attempt.redirect.path) return false
        pending = null
        val state = queryParameter(uri, "state")
        if (state == null || state != attempt.state) {
            send(attempt.id, "rejected", null)
        } else {
            send(attempt.id, "callback", uri.toString())
        }
        return true
    }

    fun hostResumed() {
        val attempt = pending ?: return
        pending = null
        send(attempt.id, "cancelled", null)
    }

    private fun start(activity: Activity, arguments: Any?): Boolean {
        val args = arguments as? Map<*, *> ?: return false
        val id = args["attempt"] as? Int ?: return false
        val authorization = (args["authorizationUri"] as? String)?.let(Uri::parse) ?: return false
        val redirect = (args["redirectUri"] as? String)?.let(Uri::parse) ?: return false
        val state = args["state"] as? String ?: return false
        if (id < 1 || state.isEmpty()) return false
        if (authorization.scheme != "https") return false
        if (!isRegisteredRedirect(redirect)) return false
        val tabs = CustomTabsIntent.Builder()
            .setShowTitle(true)
            .setShareState(CustomTabsIntent.SHARE_STATE_OFF)
            .build()
        pending = Attempt(id, state, redirect)
        return try {
            tabs.launchUrl(activity, authorization)
            true
        } catch (_: Exception) {
            pending = null
            false
        }
    }

    private fun signOut(activity: Activity, arguments: Any?): Boolean {
        val args = arguments as? Map<*, *> ?: return false
        val uri = (args["uri"] as? String)?.let(Uri::parse) ?: return false
        if (!isWebsiteSignOut(uri)) return false
        val tabs = CustomTabsIntent.Builder()
            .setShowTitle(true)
            .setShareState(CustomTabsIntent.SHARE_STATE_OFF)
            .build()
        return try {
            tabs.launchUrl(activity, uri)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun close(id: Int?) {
        val attempt = pending ?: return
        if (id != null && id != attempt.id) return
        pending = null
    }

    private fun send(id: Int, status: String, callback: String?) {
        channel?.invokeMethod(
            RESULT_METHOD,
            mapOf("attempt" to id, "status" to status, "callback" to callback),
        )
    }

    private fun attemptId(arguments: Any?): Int? =
        (arguments as? Map<*, *>)?.get("attempt") as? Int

    private fun queryParameter(uri: Uri, name: String): String? =
        try {
            uri.getQueryParameter(name)
        } catch (_: Exception) {
            null
        }

    private fun isRegisteredRedirect(uri: Uri): Boolean =
        uri.scheme?.lowercase() == REGISTERED_SCHEME &&
            uri.path == REGISTERED_PATH &&
            uri.authority == null &&
            uri.fragment == null

    private fun isWebsiteSignOut(uri: Uri): Boolean =
        uri.toString() == WEBSITE_SIGN_OUT_URL
}

class DecentOAuthCallbackActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        try {
            if (DecentOAuthBrowser.deliver(intent)) returnToHost()
        } finally {
            finish()
        }
    }

    private fun returnToHost() {
        val host = Intent(this, MainActivity::class.java)
        host.addFlags(
            Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_CLEAR_TOP or
                Intent.FLAG_ACTIVITY_SINGLE_TOP
        )
        startActivity(host)
    }
}

object DecentOAuthSecureStore {
    const val CHANNEL = "com.decentespresso.decaid/oauth_store"

    private const val NAMESPACE = "decaid_account_oauth"
    private const val KEY_PREFS_NAME = "FlutterSecureKeyStorage:decaid_account_oauth"
    private const val CONFIG_PREFS_NAME = "FlutterSecureStorageConfiguration:decaid_account_oauth"
    private const val STAMP_KEY = "decaid_account_oauth_durable_stamp"
    private const val LEGACY_DATA_PREFS_NAME = "FlutterSecureStorage"
    private const val LEGACY_KEY_PREFS_NAME = "FlutterSecureKeyStorage"
    private const val LEGACY_CONFIG_PREFS_NAME =
        "FlutterSecureStorageConfiguration:FlutterSecureStorage"
    private const val LEGACY_STAMP_KEY = "decaid_legacy_durable_stamp"

    private val worker = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "decaid-oauth-commit").apply { isDaemon = true }
    }
    private val main = Handler(Looper.getMainLooper())

    fun attach(messenger: BinaryMessenger, context: Context) {
        val applicationContext = context.applicationContext
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "commit" -> commit(applicationContext, result)
                "commitLegacy" -> commitLegacy(applicationContext, result)
                else -> result.notImplemented()
            }
        }
    }

    private fun commit(context: Context, result: MethodChannel.Result) {
        worker.execute {
            val committed = try {
                val data = context.getSharedPreferences(NAMESPACE, Context.MODE_PRIVATE)
                val keys = context.getSharedPreferences(KEY_PREFS_NAME, Context.MODE_PRIVATE)
                val config = context.getSharedPreferences(CONFIG_PREFS_NAME, Context.MODE_PRIVATE)
                var flushed = data.edit().commit()
                if (!keys.edit().commit()) flushed = false
                if (!config.edit().putLong(STAMP_KEY, System.currentTimeMillis()).commit()) {
                    flushed = false
                }
                flushed
            } catch (_: Exception) {
                false
            }
            main.post { result.success(committed) }
        }
    }

    private fun commitLegacy(context: Context, result: MethodChannel.Result) {
        worker.execute {
            val committed = try {
                val data = context.getSharedPreferences(
                    LEGACY_DATA_PREFS_NAME, Context.MODE_PRIVATE
                )
                val keys = context.getSharedPreferences(
                    LEGACY_KEY_PREFS_NAME, Context.MODE_PRIVATE
                )
                val config = context.getSharedPreferences(
                    LEGACY_CONFIG_PREFS_NAME, Context.MODE_PRIVATE
                )
                data.edit().commit() &&
                    keys.edit().commit() &&
                    config.edit()
                        .putLong(LEGACY_STAMP_KEY, System.currentTimeMillis())
                        .commit()
            } catch (_: Exception) {
                false
            }
            main.post { result.success(committed) }
        }
    }
}
