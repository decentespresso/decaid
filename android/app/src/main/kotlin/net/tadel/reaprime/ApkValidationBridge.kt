package net.tadel.reaprime

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

internal class ApkValidationBridge(
    private val validator: (String) -> ApkValidator.ValidationResult,
    private val installer: (String) -> Unit,
    private val onRejected: (String) -> Unit = {},
) {
    internal data class ValidationResponse(
        val valid: Boolean,
        val code: String,
        val reason: String?,
    ) {
        fun toMap(): Map<String, Any?> = linkedMapOf(
            "valid" to valid,
            "code" to code,
            "reason" to reason,
        )
    }

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isValidApk" -> result.success(validate(pathFrom(call)).toMap())
            "installApk" -> handleInstall(pathFrom(call), result)
            else -> result.notImplemented()
        }
    }

    private fun pathFrom(call: MethodCall): String? =
        (call.arguments as? Map<*, *>)?.get("apkPath") as? String

    fun validate(path: String?): ValidationResponse {
        if (path == null) return rejected("invalid_argument", "APK path is required")
        return try {
            val native = validator(path)
            if (native.valid && native.reason == null) {
                accepted()
            } else if (!native.valid) {
                rejectedFor(native.reason)
            } else {
                rejected("unexpected_exception", "Native APK validation failed unexpectedly")
            }
        } catch (_: Exception) {
            rejected("unexpected_exception", "Native APK validation failed unexpectedly")
        }
    }

    private fun handleInstall(path: String?, result: MethodChannel.Result) {
        if (path == null) {
            result.error("INVALID_ARGUMENT", "APK path is required", null)
            return
        }
        val validation = validate(path)
        if (!validation.valid) {
            onRejected(validation.reason ?: "Native APK validation failed unexpectedly")
            result.error("INVALID_APK", "APK file is invalid", validation.toMap())
            return
        }
        try {
            installer(path)
            result.success(true)
        } catch (error: Exception) {
            result.error("INSTALL_FAILED", error.message, null)
        }
    }

    private fun accepted() = ValidationResponse(true, "valid", null)

    private fun rejected(code: String, reason: String) = ValidationResponse(false, code, reason)

    private fun rejectedFor(nativeReason: String?): ValidationResponse {
        val known = when {
            nativeReason == null -> null
            nativeReason.startsWith("file inspection failed") ->
                "file_inspection_failed" to "APK file inspection failed"
            nativeReason.startsWith("unexpected exception during archive metadata lookup") ->
                "archive_metadata_exception" to "APK archive metadata lookup failed unexpectedly"
            nativeReason.startsWith("unexpected exception during installed metadata lookup") ->
                "installed_metadata_exception" to
                    "Installed application metadata lookup failed unexpectedly"
            nativeReason.startsWith("unexpected exception during signer metadata comparison") ->
                "signer_comparison_exception" to
                    "APK signer metadata comparison failed unexpectedly"
            nativeReason == "APK file is missing or not a regular file" ->
                "missing_file" to "APK file is missing or not a regular file"
            nativeReason == "APK file is empty" -> "empty_file" to "APK file is empty"
            nativeReason == "APK archive parser returned no package metadata (malformed or unsupported APK)" ->
                "malformed_archive" to "APK archive metadata is missing or malformed"
            nativeReason == "APK package identity does not match the installed application" ->
                "wrong_package" to "APK package identity does not match the installed application"
            nativeReason == "APK does not contain signing certificate metadata" ->
                "missing_signing_metadata" to "APK does not contain signing certificate metadata"
            nativeReason == "installed application metadata is unavailable" ->
                "installed_metadata_unavailable" to "Installed application metadata is unavailable"
            nativeReason == "installed application has no signing certificate metadata" ->
                "installed_missing_signing_metadata" to
                    "Installed application signing certificate metadata is missing"
            nativeReason == "APK has no signing certificates" ->
                "empty_signers" to "APK has no signing certificates"
            nativeReason == "installed application has no signing certificates" ->
                "installed_empty_signers" to "Installed application has no signing certificates"
            nativeReason == "APK uses multiple signers; refusing an ambiguous update" ->
                "multiple_signers" to "APK uses multiple signers; refusing an ambiguous update"
            nativeReason == "installed signer metadata is ambiguous" ->
                "ambiguous_signers" to "Installed signer metadata is ambiguous"
            nativeReason == "APK signer does not match the installed application" ->
                "signer_mismatch" to "APK signer does not match the installed application"
            else -> null
        }
        return if (known == null) {
            rejected("unexpected_exception", "Native APK validation failed unexpectedly")
        } else {
            rejected(known.first, known.second)
        }
    }
}
