package net.tadel.reaprime

import java.util.Base64
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.File
import java.nio.ByteBuffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ApkValidationBridgeTest {
    private class ResultCapture : MethodChannel.Result {
        var value: Any? = null
        var errorCode: String? = null
        var errorMessage: String? = null
        var errorDetails: Any? = null
        var wasNotImplemented = false

        override fun success(result: Any?) {
            value = result
        }

        override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
            this.errorCode = errorCode
            this.errorMessage = errorMessage
            this.errorDetails = errorDetails
        }

        override fun notImplemented() {
            wasNotImplemented = true
        }
    }

    @Test
    fun `production response serializer matches shared StandardMethodCodec fixtures`() {
        val cases = fixtureCases()
        for (entry in cases) {
            val name = entry.name
            val expected = Base64.getDecoder().decode(entry.envelope)
            var observedPath: String? = null
            val bridge = ApkValidationBridge(
                validator = { path ->
                    observedPath = path
                    validationFor(name)
                },
                installer = {},
            )
            val capture = ResultCapture()

            bridge.handle(requestCall("isValidApk"), capture)

            assertEquals("/fixture.apk", observedPath)
            assertNotNull("missing response for $name", capture.value)
            val actual = encodeSuccessEnvelope(capture.value)
            assertEquals(expected.contentToString(), actual.contentToString())
        }
    }

    @Test
    fun `native install error envelope covers initial acceptance and final rejection`() {
        val entry = fixtureCases().single { it.name == "signer_mismatch" }
        val expected = Base64.getDecoder().decode(entry.installErrorEnvelope)
        var validations = 0
        var launches = 0
        val bridge = ApkValidationBridge(
            validator = { path ->
                assertEquals("/fixture.apk", path)
                validations++
                if (validations == 1) {
                    ApkValidator.ValidationResult(true, null)
                } else {
                    ApkValidator.ValidationResult(
                        false,
                        "APK signer does not match the installed application",
                    )
                }
            },
            installer = { launches++ },
        )
        val initial = ResultCapture()
        bridge.handle(requestCall("isValidApk"), initial)
        assertEquals(true, (initial.value as Map<*, *>) ["valid"])

        val final = ResultCapture()
        bridge.handle(requestCall("installApk"), final)

        val actual = encodeErrorEnvelope(final.errorCode!!, final.errorMessage, final.errorDetails)
        assertEquals(
            Base64.getEncoder().encodeToString(expected),
            Base64.getEncoder().encodeToString(actual),
        )
        assertEquals(0, launches)
    }

    @Test
    fun `missing metadata and incompatible signers have distinct safe responses`() {
        val missing = captureFor("APK does not contain signing certificate metadata")
        val mismatch = captureFor("APK signer does not match the installed application")

        assertEquals("missing_signing_metadata", (missing.value as Map<*, *>) ["code"])
        assertEquals("signer_mismatch", (mismatch.value as Map<*, *>) ["code"])
        assertFalse((missing.value as Map<*, *>) ["reason"].toString().contains("/"))
        assertFalse((mismatch.value as Map<*, *>) ["reason"].toString().contains("/"))
    }

    @Test
    fun `unexpected exception is sanitized and malformed success fails closed`() {
        val exceptionBridge = ApkValidationBridge(
            validator = { throw IllegalStateException("private path and payload") },
            installer = {},
        )
        val exceptionCapture = ResultCapture()
        exceptionBridge.handle(requestCall("isValidApk"), exceptionCapture)
        val exceptionResponse = exceptionCapture.value as Map<*, *>
        assertEquals("unexpected_exception", exceptionResponse["code"])
        assertEquals("Native APK validation failed unexpectedly", exceptionResponse["reason"])
        assertFalse(exceptionResponse["reason"].toString().contains("private"))

        val malformedBridge = ApkValidationBridge(
            validator = { ApkValidator.ValidationResult(true, "injected") },
            installer = {},
        )
        val malformedCapture = ResultCapture()
        malformedBridge.handle(requestCall("isValidApk"), malformedCapture)
        val malformedResponse = malformedCapture.value as Map<*, *>
        assertEquals(false, malformedResponse["valid"])
        assertEquals("unexpected_exception", malformedResponse["code"])
    }

    @Test
    fun `fatal validation errors are not converted to safe responses`() {
        val bridge = ApkValidationBridge(
            validator = { throw AssertionError("fatal") },
            installer = {},
        )
        try {
            bridge.validate("/fixture.apk")
            assertTrue("fatal error was swallowed", false)
        } catch (error: AssertionError) {
            assertEquals("fatal", error.message)
        }
    }

    @Test
    fun `unexpected exception suffixes use fixed safe diagnostics`() {
        val reasons = listOf(
            "unexpected exception during archive metadata lookup: java.lang.IllegalStateException /private",
            "unexpected exception during installed metadata lookup: java.lang.IllegalArgumentException /private",
            "unexpected exception during signer metadata comparison: java.lang.RuntimeException /private",
            "native exception type injection /private",
        )
        for (reason in reasons) {
            val response = captureFor(reason).value as Map<*, *>
            assertEquals(false, response["valid"])
            assertEquals(
                if (reason.startsWith("unexpected exception during archive")) {
                    "archive_metadata_exception"
                } else if (reason.startsWith("unexpected exception during installed")) {
                    "installed_metadata_exception"
                } else if (reason.startsWith("unexpected exception during signer")) {
                    "signer_comparison_exception"
                } else {
                    "unexpected_exception"
                },
                response["code"],
            )
            assertFalse(response.values.any { it?.toString()?.contains("private") == true })
        }
    }

    @Test
    fun `malformed method arguments never invoke validator or installer`() {
        var validations = 0
        var launches = 0
        val bridge = ApkValidationBridge(
            validator = { validations++; ApkValidator.ValidationResult(true, null) },
            installer = { launches++ },
        )
        val arguments = listOf<Any?>(null, emptyMap<String, Any?>(), mapOf("apkPath" to 7), listOf("/fixture.apk"))
        for (argument in arguments) {
            val validation = ResultCapture()
            bridge.handle(MethodCall("isValidApk", argument), validation)
            val response = validation.value as Map<*, *>
            assertEquals("invalid_argument", response["code"])

            val install = ResultCapture()
            bridge.handle(MethodCall("installApk", argument), install)
            assertEquals("INVALID_ARGUMENT", install.errorCode)
        }
        assertEquals(0, validations)
        assertEquals(0, launches)
    }

    @Test
    fun `final invalid validation returns details without launching installer`() {
        var launches = 0
        val bridge = ApkValidationBridge(
            validator = { ApkValidator.ValidationResult(false, "APK signer does not match the installed application") },
            installer = { launches++ },
        )
        val capture = ResultCapture()

        bridge.handle(requestCall("installApk"), capture)

        assertEquals("INVALID_APK", capture.errorCode)
        assertEquals("APK file is invalid", capture.errorMessage)
        assertEquals("signer_mismatch", (capture.errorDetails as Map<*, *>) ["code"])
        assertEquals(0, launches)
    }

    @Test
    fun `valid final validation launches exactly once`() {
        var launches = 0
        val bridge = ApkValidationBridge(
            validator = { ApkValidator.ValidationResult(true, null) },
            installer = { launches++ },
        )
        val capture = ResultCapture()

        bridge.handle(requestCall("installApk"), capture)

        assertEquals(true, capture.value)
        assertNull(capture.errorCode)
        assertEquals(1, launches)
    }

    private fun requestCall(method: String): MethodCall {
        val key = if (method == "isValidApk") {
            "isValidApkEnvelopeBase64"
        } else {
            "installApkEnvelopeBase64"
        }
        val encoded = fixtureText()
            .substringAfter("\"$key\": \"")
            .substringBefore("\"")
        check(encoded.isNotEmpty()) { "shared request fixture missing $method envelope" }
        val call = StandardMethodCodec.INSTANCE.decodeMethodCall(
            ByteBuffer.wrap(Base64.getDecoder().decode(encoded)),
        )
        assertEquals(method, call.method)
        assertEquals("/fixture.apk", (call.arguments as Map<*, *>) ["apkPath"])
        return call
    }

    private fun captureFor(reason: String): ResultCapture {
        val bridge = ApkValidationBridge(
            validator = { ApkValidator.ValidationResult(false, reason) },
            installer = {},
        )
        return ResultCapture().also {
            bridge.handle(requestCall("isValidApk"), it)
        }
    }

    private fun validationFor(name: String): ApkValidator.ValidationResult = when (name) {
        "success" -> ApkValidator.ValidationResult(true, null)
        "missing_signing_metadata" ->
            ApkValidator.ValidationResult(false, "APK does not contain signing certificate metadata")
        "signer_mismatch" ->
            ApkValidator.ValidationResult(false, "APK signer does not match the installed application")
        "unexpected_exception" ->
            ApkValidator.ValidationResult(false, "unrecognized native detail")
        else -> error("unknown fixture case: $name")
    }

    private fun encodeSuccessEnvelope(value: Any?): ByteArray {
        val buffer = StandardMethodCodec.INSTANCE.encodeSuccessEnvelope(value)
        buffer.rewind()
        val bytes = ByteArray(buffer.remaining())
        buffer.get(bytes)
        return bytes
    }

    private fun encodeErrorEnvelope(code: String, message: String?, details: Any?): ByteArray {
        val buffer = StandardMethodCodec.INSTANCE.encodeErrorEnvelope(code, message, details)
        buffer.rewind()
        val bytes = ByteArray(buffer.remaining())
        buffer.get(bytes)
        return bytes
    }

    private data class FixtureCase(
        val name: String,
        val envelope: String,
        val installErrorEnvelope: String,
    )

    private fun fixtureCases(): List<FixtureCase> {
        return fixtureText()
            .split("\"name\": \"")
            .drop(1)
            .map { entry ->
                val name = entry.substringBefore("\"")
                val envelope = entry
                    .substringAfter("\"encodedEnvelopeBase64\": \"")
                    .substringBefore("\"")
                val installErrorEnvelope = entry
                    .substringAfter("\"installErrorEnvelopeBase64\": \"", "")
                    .substringBefore("\"")
                FixtureCase(name, envelope, installErrorEnvelope)
            }
            .also { check(it.isNotEmpty()) { "shared bridge fixture has no cases" } }
    }

    private fun fixtureText(): String {
        val candidates = listOf(
            File("test/fixtures/apk_validation_bridge.json"),
            File("../test/fixtures/apk_validation_bridge.json"),
            File("../../test/fixtures/apk_validation_bridge.json"),
        )
        val file = candidates.firstOrNull { it.isFile }
            ?: error("shared bridge fixture not found from ${File(".").absolutePath}")
        return file.readText()
    }
}
