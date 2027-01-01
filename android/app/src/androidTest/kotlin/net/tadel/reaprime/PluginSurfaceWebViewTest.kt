package net.tadel.reaprime

import android.webkit.ValueCallback
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.pichillilorenzo.flutter_inappwebview_android.webview.in_app_webview.InAppWebView
import com.pichillilorenzo.flutter_inappwebview_android.webview.in_app_webview.InAppWebViewClientCompat
import java.io.Closeable
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.regex.Pattern
import kotlin.concurrent.thread
import org.junit.After
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

// Mirrors pluginSurfaceContentSecurityPolicy in
// lib/src/services/webserver/plugins_handler.dart.
private const val PLUGIN_SURFACE_CSP =
    "default-src 'self'; " +
        "script-src 'self' 'unsafe-inline'; " +
        "style-src 'self' 'unsafe-inline'; " +
        "img-src 'self' data: blob:; " +
        "font-src 'self' data:; " +
        "media-src 'self' data: blob:; " +
        "connect-src 'self'; " +
        "frame-src 'self'; " +
        "form-action 'self'; " +
        "base-uri 'self'; " +
        "object-src 'none'; " +
        "worker-src 'none'"

private data class TestReply(
    val status: Int = 200,
    val headers: Map<String, String> = emptyMap(),
    val body: String = "",
)

private class TestServer(
    private val handler: (method: String, path: String) -> TestReply,
) : Closeable {
    private val socket = ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))
    private val running = java.util.concurrent.atomic.AtomicBoolean(true)
    val requests = CopyOnWriteArrayList<String>()
    val port: Int get() = socket.localPort
    val origin: String get() = "http://127.0.0.1:$port"

    init {
        thread(isDaemon = true, name = "plugin-surface-test-server") {
            while (running.get()) {
                val client = try {
                    socket.accept()
                } catch (_: Exception) {
                    break
                }
                thread(isDaemon = true) { serve(client) }
            }
        }
    }

    private fun serve(client: Socket) {
        client.use { connection ->
            val reader = connection.getInputStream().bufferedReader(Charsets.UTF_8)
            val requestLine = reader.readLine() ?: return
            val parts = requestLine.split(' ')
            if (parts.size < 2) return
            val method = parts[0]
            val path = parts[1].substringBefore('?')
            var contentLength = 0
            while (true) {
                val line = reader.readLine() ?: break
                if (line.isEmpty()) break
                if (line.lowercase().startsWith("content-length:")) {
                    contentLength = line.substringAfter(':').trim().toIntOrNull() ?: 0
                }
            }
            if (contentLength > 0) {
                val body = CharArray(contentLength)
                var read = 0
                while (read < contentLength) {
                    val count = reader.read(body, read, contentLength - read)
                    if (count < 0) break
                    read += count
                }
            }
            requests.add("$method $path")
            val reply = handler(method, path)
            val bytes = reply.body.toByteArray(Charsets.UTF_8)
            val headers = buildString {
                append("HTTP/1.1 ${reply.status} ${statusText(reply.status)}\r\n")
                for ((name, value) in reply.headers) {
                    append("$name: $value\r\n")
                }
                append("Content-Length: ${bytes.size}\r\n")
                append("Connection: close\r\n\r\n")
            }
            val output = connection.getOutputStream()
            output.write(headers.toByteArray(Charsets.UTF_8))
            output.write(bytes)
            output.flush()
        }
    }

    private fun statusText(status: Int): String = when (status) {
        200 -> "OK"
        302 -> "Found"
        403 -> "Forbidden"
        404 -> "Not Found"
        else -> "Status"
    }

    fun clearRequests() {
        requests.clear()
    }

    override fun close() {
        running.set(false)
        try {
            socket.close()
        } catch (_: Exception) {
        }
    }
}

@RunWith(AndroidJUnit4::class)
class PluginSurfaceWebViewTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context = instrumentation.targetContext
    private val cleanup = mutableListOf<() -> Unit>()

    @After
    fun tearDown() {
        for (action in cleanup.reversed()) {
            try {
                action()
            } catch (_: Exception) {
            }
        }
        cleanup.clear()
    }

    private fun serve(handler: (String, String) -> TestReply): TestServer {
        val server = TestServer(handler)
        cleanup += { server.close() }
        return server
    }

    private fun newWebView(
        onFinished: CountDownLatch,
        cancelSubframes: Boolean = false,
    ): InAppWebView {
        lateinit var view: InAppWebView
        instrumentation.runOnMainSync {
            view = InAppWebView(context)
            view.settings.javaScriptEnabled = true
            view.settings.domStorageEnabled = true
            view.settings.cacheMode = WebSettings.LOAD_NO_CACHE
            view.settings.allowFileAccess = false
            view.settings.allowContentAccess = false
            view.customSettings.useShouldOverrideUrlLoading = true
            view.customSettings.regexToCancelSubFramesLoading = if (cancelSubframes) {
                Pattern.compile("^(?!http://127\\.0\\.0\\.1:8080(?:[/?#]|$))[\\s\\S]*$")
            } else {
                null
            }
            view.layout(0, 0, 800, 600)
        }
        cleanup += {
            instrumentation.runOnMainSync { view.destroy() }
        }
        instrumentation.runOnMainSync {
            view.webViewClient = object : InAppWebViewClientCompat(null) {
                override fun onShouldOverrideUrlLoading(
                    webView: InAppWebView,
                    url: String,
                    method: String,
                    headers: MutableMap<String, String>?,
                    isForMainFrame: Boolean,
                    hasGesture: Boolean,
                    isRedirect: Boolean,
                ) {
                    // Dart's asynchronous callback cannot change the Java return
                    // value; the native regex decides subframe loads when set.
                }

                override fun onPageFinished(webView: WebView, url: String) {
                    super.onPageFinished(webView, url)
                    onFinished.countDown()
                }
            }
        }
        return view
    }

    private fun load(view: WebView, url: String) {
        instrumentation.runOnMainSync { view.loadUrl(url) }
    }

    private fun evaluate(view: WebView, script: String): String {
        val latch = CountDownLatch(1)
        var value = ""
        instrumentation.runOnMainSync {
            view.evaluateJavascript(script, ValueCallback { result ->
                value = result ?: ""
                latch.countDown()
            })
        }
        assertTrue("evaluateJavascript timed out", latch.await(5, TimeUnit.SECONDS))
        return value
    }

    private fun waitFor(timeoutMs: Long = 5000, condition: () -> Boolean) {
        val deadline = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < deadline) {
            if (condition()) return
            Thread.sleep(50)
        }
        assertTrue("condition not reached in ${timeoutMs}ms", condition())
    }

    private class FakeWebResourceRequest(
        private val url: String,
        private val mainFrame: Boolean,
    ) : WebResourceRequest {
        override fun getUrl() = android.net.Uri.parse(url)
        override fun isForMainFrame() = mainFrame
        override fun isRedirect() = false
        override fun hasGesture() = false
        override fun getMethod() = "GET"
        override fun getRequestHeaders(): MutableMap<String, String> = mutableMapOf()
    }

    @Test
    fun nativeRegexCancelsCrossOriginSubframeNavigation() {
        val finished = CountDownLatch(1)
        val view = newWebView(finished, cancelSubframes = true)
        instrumentation.runOnMainSync {
            val client = view.webViewClient as InAppWebViewClientCompat
            assertTrue(
                "cross-origin subframe must be cancelled natively",
                client.shouldOverrideUrlLoading(
                    view,
                    FakeWebResourceRequest("https://evil.example/frame", mainFrame = false),
                ),
            )
            assertFalse(
                "same-origin subframe must still be allowed",
                client.shouldOverrideUrlLoading(
                    view,
                    FakeWebResourceRequest("http://127.0.0.1:8080/frame", mainFrame = false),
                ),
            )
        }
    }

    @Test
    fun hostCspBlocksCrossOriginIframeInActualWebView() {
        val external = serve { _, _ -> TestReply(body = "<html><body>external</body></html>") }
        val surface = serve { _, path ->
            when (path) {
                "/unprotected" -> TestReply(
                    headers = mapOf("Content-Type" to "text/html; charset=utf-8"),
                    body = """
                        <html><body>
                        <iframe src="${external.origin}/frame"></iframe>
                        </body></html>
                    """.trimIndent(),
                )
                "/protected" -> TestReply(
                    headers = mapOf(
                        "Content-Type" to "text/html; charset=utf-8",
                        "Content-Security-Policy" to PLUGIN_SURFACE_CSP,
                    ),
                    body = """
                        <html><body>
                        <iframe src="${external.origin}/csp-frame"></iframe>
                        <iframe src="/local-frame"></iframe>
                        </body></html>
                    """.trimIndent(),
                )
                "/local-frame" -> TestReply(
                    headers = mapOf("Content-Type" to "text/html"),
                    body = "<html><body>local</body></html>",
                )
                else -> TestReply(status = 404)
            }
        }

        // Native subframe cancellation is disabled for both views so this
        // isolates the host CSP boundary itself.
        val unprotectedFinished = CountDownLatch(1)
        val unprotectedView = newWebView(unprotectedFinished)
        load(unprotectedView, "${surface.origin}/unprotected")
        assertTrue(unprotectedFinished.await(10, TimeUnit.SECONDS))
        waitFor { external.requests.any { it == "GET /frame" } }

        external.clearRequests()
        val protectedFinished = CountDownLatch(1)
        val protectedView = newWebView(protectedFinished)
        load(protectedView, "${surface.origin}/protected")
        assertTrue(protectedFinished.await(10, TimeUnit.SECONDS))
        waitFor { surface.requests.contains("GET /local-frame") }
        Thread.sleep(300)
        assertFalse(
            "cross-origin iframe reached the other origin under CSP",
            external.requests.any { it == "GET /csp-frame" },
        )
    }

    @Test
    fun hostCspBlocksCrossOriginScriptRedirectInActualWebView() {
        val external = serve { _, path ->
            when (path) {
                "/attacker.js" -> TestReply(
                    headers = mapOf("Content-Type" to "application/javascript"),
                    body = "window.__surfaceMarker = 'script-executed';",
                )
                else -> TestReply(status = 404)
            }
        }
        val surface = serve { _, path ->
            when (path) {
                "/redirect.js" -> TestReply(
                    status = 302,
                    headers = mapOf("Location" to "${external.origin}/attacker.js"),
                )
                "/page" -> TestReply(
                    headers = mapOf(
                        "Content-Type" to "text/html; charset=utf-8",
                        "Content-Security-Policy" to PLUGIN_SURFACE_CSP,
                    ),
                    body = """
                        <html><head>
                        <script src="/redirect.js"></script>
                        </head><body>surface</body></html>
                    """.trimIndent(),
                )
                "/control" -> TestReply(
                    headers = mapOf("Content-Type" to "text/html; charset=utf-8"),
                    body = """
                        <html><head>
                        <script src="/redirect.js"></script>
                        </head><body>control</body></html>
                    """.trimIndent(),
                )
                else -> TestReply(status = 404)
            }
        }

        val protectedFinished = CountDownLatch(1)
        val protectedView = newWebView(protectedFinished)
        load(protectedView, "${surface.origin}/page")
        assertTrue(protectedFinished.await(10, TimeUnit.SECONDS))
        Thread.sleep(300)
        val protectedMarker = evaluate(protectedView, "String(window.__surfaceMarker || '')")
        assertFalse(
            "redirected script executed under host CSP: $protectedMarker",
            protectedMarker.contains("script-executed"),
        )

        val controlFinished = CountDownLatch(1)
        val controlView = newWebView(controlFinished)
        load(controlView, "${surface.origin}/control")
        assertTrue(controlFinished.await(10, TimeUnit.SECONDS))
        waitFor {
            evaluate(controlView, "String(window.__surfaceMarker || '')")
                .contains("script-executed")
        }
    }

    @Test
    fun hostCspBlocksCrossOriginFormPostInActualWebView() {
        var postCount = 0
        val external = serve { method, path ->
            if (method == "POST" && path == "/post") {
                postCount++
            }
            TestReply(
                headers = mapOf("Content-Type" to "text/html; charset=utf-8"),
                body = "<html><body>external $method $path</body></html>",
            )
        }
        val surface = serve { _, path ->
            when (path) {
                "/unprotected-post" -> TestReply(
                    headers = mapOf("Content-Type" to "text/html; charset=utf-8"),
                    body = """
                        <html><body>
                        <form id="f" method="POST" action="${external.origin}/post">
                          <input name="x" value="1">
                        </form>
                        <script>document.getElementById('f').submit();</script>
                        </body></html>
                    """.trimIndent(),
                )
                "/protected-post" -> TestReply(
                    headers = mapOf(
                        "Content-Type" to "text/html; charset=utf-8",
                        "Content-Security-Policy" to PLUGIN_SURFACE_CSP,
                    ),
                    body = """
                        <html><body>
                        <form id="f" method="POST" action="${external.origin}/post">
                          <input name="x" value="1">
                        </form>
                        <script>document.getElementById('f').submit();</script>
                        </body></html>
                    """.trimIndent(),
                )
                else -> TestReply(status = 404)
            }
        }

        // POST navigations skip both Android callbacks; only the host CSP
        // blocks the submission before the request leaves the surface.
        val unprotectedFinished = CountDownLatch(1)
        val unprotectedView = newWebView(unprotectedFinished)
        load(unprotectedView, "${surface.origin}/unprotected-post")
        assertTrue(unprotectedFinished.await(10, TimeUnit.SECONDS))
        waitFor { postCount > 0 }
        external.clearRequests()
        postCount = 0

        val protectedFinished = CountDownLatch(1)
        val protectedView = newWebView(protectedFinished)
        load(protectedView, "${surface.origin}/protected-post")
        assertTrue(protectedFinished.await(10, TimeUnit.SECONDS))
        Thread.sleep(500)
        assertFalse(
            "cross-origin form POST reached the other origin under CSP",
            external.requests.any { it == "POST /post" },
        )
        assertTrue(postCount == 0)
    }

}
