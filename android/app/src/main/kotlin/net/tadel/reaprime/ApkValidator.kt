package net.tadel.reaprime

import android.content.pm.PackageManager
import android.content.pm.Signature
import android.content.pm.SigningInfo
import android.os.Build
import java.io.File

class ApkValidator internal constructor(
    private val expectedPackageName: String,
    private val metadataReader: MetadataReader,
) {
    constructor(packageManager: PackageManager, expectedPackageName: String) : this(
        expectedPackageName,
        PackageManagerMetadataReader(packageManager),
    )

    internal interface MetadataReader {
        fun archive(path: String, flags: Int): PackageMetadata?

        fun installed(packageName: String, flags: Int): PackageMetadata?
    }

    internal data class PackageMetadata(
        val packageName: String,
        val signers: SignerSnapshot?,
    )

    internal class SignerSnapshot(
        val current: Set<Signature>,
        val multiple: Boolean,
        private val historyReader: () -> Set<Signature> = { emptySet() },
    ) {
        fun containsHistoricalSigner(signer: Signature): Boolean = historyReader().contains(signer)
    }

    data class ValidationResult(val valid: Boolean, val reason: String?)

    fun validate(path: String): ValidationResult {
        try {
            val file = File(path)
            if (!file.isFile) return rejected("APK file is missing or not a regular file")
            if (file.length() == 0L) return rejected("APK file is empty")
        } catch (error: Exception) {
            return rejected("file inspection failed (${errorType(error)})")
        }

        val archiveFlags = if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            PackageManager.GET_SIGNING_CERTIFICATES or PackageManager.GET_SIGNATURES
        } else {
            PackageManager.GET_SIGNING_CERTIFICATES
        }
        val installedFlags = PackageManager.GET_SIGNING_CERTIFICATES
        val archive = try {
            metadataReader.archive(path, archiveFlags)
        } catch (error: Exception) {
            return rejected("unexpected exception during archive metadata lookup (${errorType(error)})")
        }
            ?: return rejected(
                "APK archive parser returned no package metadata (malformed or unsupported APK)",
            )
        if (archive.packageName != expectedPackageName) {
            return rejected("APK package identity does not match the installed application")
        }
        val candidateSigners = archive.signers
            ?: return rejected("APK does not contain signing certificate metadata")

        val installed = try {
            metadataReader.installed(expectedPackageName, installedFlags)
        } catch (error: Exception) {
            return rejected("unexpected exception during installed metadata lookup (${errorType(error)})")
        }
            ?: return rejected("installed application metadata is unavailable")
        val installedSigners = installed.signers
            ?: return rejected("installed application has no signing certificate metadata")

        return try {
            validateSigners(candidateSigners, installedSigners)
        } catch (error: Exception) {
            rejected("unexpected exception during signer metadata comparison (${errorType(error)})")
        }
    }

    private fun validateSigners(
        candidate: SignerSnapshot,
        installed: SignerSnapshot,
    ): ValidationResult {
        if (candidate.current.isEmpty()) return rejected("APK has no signing certificates")
        if (installed.current.isEmpty()) {
            return rejected("installed application has no signing certificates")
        }
        if (candidate.current == installed.current) return accepted()
        if (candidate.multiple || installed.multiple) {
            return rejected("APK uses multiple signers; refusing an ambiguous update")
        }
        val installedSigner = installed.current.singleOrNull()
            ?: return rejected("installed signer metadata is ambiguous")
        if (candidate.containsHistoricalSigner(installedSigner)) return accepted()
        return rejected("APK signer does not match the installed application")
    }

    private fun accepted() = ValidationResult(valid = true, reason = null)

    private fun rejected(reason: String) = ValidationResult(valid = false, reason = reason)

    private fun errorType(error: Throwable): String = error::class.java.simpleName.ifEmpty {
        "UnknownError"
    }

    private class PackageManagerMetadataReader(
        private val packageManager: PackageManager,
    ) : MetadataReader {
        override fun archive(path: String, flags: Int): PackageMetadata? =
            packageManager.getPackageArchiveInfo(path, flags)?.toMetadata()

        override fun installed(packageName: String, flags: Int): PackageMetadata? =
            packageManager.getPackageInfo(packageName, flags).toMetadata()

        private fun android.content.pm.PackageInfo.toMetadata(): PackageMetadata {
            val info = signingInfo ?: return PackageMetadata(packageName, null)
            return PackageMetadata(packageName, info.toSnapshot())
        }

        private fun SigningInfo.toSnapshot() = SignerSnapshot(
            current = apkContentsSigners?.toSet().orEmpty(),
            multiple = hasMultipleSigners(),
            historyReader = {
                signingCertificateHistory?.toSet().orEmpty()
            },
        )
    }
}
