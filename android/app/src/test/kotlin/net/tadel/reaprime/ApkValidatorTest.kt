package net.tadel.reaprime

import android.content.pm.PackageManager
import android.content.pm.Signature
import android.os.Build
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28])
class ApkValidatorTest {
    private val packageName = "net.tadel.reaprime"

    private class Metadata(
        var archive: ApkValidator.PackageMetadata? = null,
        var installed: ApkValidator.PackageMetadata? = null,
        var failure: Throwable? = null,
    ) : ApkValidator.MetadataReader {
        var archiveFlags = 0
        var installedFlags = 0

        override fun archive(path: String, flags: Int): ApkValidator.PackageMetadata? {
            archiveFlags = flags
            failure?.let { throw it }
            return archive
        }

        override fun installed(packageName: String, flags: Int): ApkValidator.PackageMetadata? {
            installedFlags = flags
            failure?.let { throw it }
            return installed
        }
    }

    private class ArchiveFlagSensitiveMetadata : ApkValidator.MetadataReader {
        var archiveFlags = 0
        var installedFlags = 0

        override fun archive(path: String, flags: Int): ApkValidator.PackageMetadata {
            archiveFlags = flags
            val signingInfoAvailable = if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
                flags == (PackageManager.GET_SIGNING_CERTIFICATES or PackageManager.GET_SIGNATURES)
            } else {
                flags == PackageManager.GET_SIGNING_CERTIFICATES
            }
            return ApkValidator.PackageMetadata(
                packageName = "net.tadel.reaprime",
                signers = if (signingInfoAvailable) {
                    ApkValidator.SignerSnapshot(
                        current = setOf(Signature("signer-1".toByteArray())),
                        multiple = false,
                    )
                } else {
                    null
                },
            )
        }

        override fun installed(packageName: String, flags: Int): ApkValidator.PackageMetadata {
            installedFlags = flags
            return ApkValidator.PackageMetadata(
                packageName = packageName,
                signers = ApkValidator.SignerSnapshot(
                    current = setOf(Signature("signer-1".toByteArray())),
                    multiple = false,
                ),
            )
        }
    }

    private fun signature(value: Int) = Signature("signer-$value".toByteArray())

    private fun packageInfo(
        packageName: String = this.packageName,
        current: Array<Signature>,
        history: Array<Signature>? = current,
    ) = ApkValidator.PackageMetadata(
        packageName = packageName,
        signers = history?.let {
            ApkValidator.SignerSnapshot(
                current = current.toSet(),
                multiple = current.size > 1,
                historyReader = { it.toSet() },
            )
        },
    )

    private fun validator(metadata: ApkValidator.MetadataReader) = ApkValidator(packageName, metadata)

    private fun result(
        candidate: ApkValidator.PackageMetadata?,
        installed: ApkValidator.PackageMetadata? = packageInfo(current = arrayOf(signature(1))),
    ): ApkValidator.ValidationResult {
        val metadata = Metadata(candidate, installed)
        return validator(metadata).validate(tempApk("valid"))
    }

    private fun tempApk(contents: String): String {
        val path = Files.createTempFile("apk-validator-", ".apk").toFile()
        path.writeText(contents)
        path.deleteOnExit()
        return path.path
    }

    @Test
    fun `missing empty truncated and malformed files have actionable rejection reasons`() {
        val validator = validator(Metadata())

        val missing = validator.validate("/does/not/exist.apk")
        assertFalse(missing.valid)
        assertEquals("APK file is missing or not a regular file", missing.reason)

        val empty = Files.createTempFile("apk-validator-empty-", ".apk").toFile()
        empty.deleteOnExit()
        val emptyResult = validator.validate(empty.path)
        assertFalse(emptyResult.valid)
        assertEquals("APK file is empty", emptyResult.reason)

        for (contents in listOf("PK\u0003\u0004", "not an apk")) {
            val result = validator(Metadata(archive = null)).validate(tempApk(contents))
            assertFalse(result.valid)
            assertEquals(
                "APK archive parser returned no package metadata (malformed or unsupported APK)",
                result.reason,
            )
        }
    }

    @Test
    fun `missing signing metadata and empty signer sets are rejected`() {
        val missingCandidateMetadata = result(
            packageInfo(current = arrayOf(signature(1)), history = null),
        )
        assertFalse(missingCandidateMetadata.valid)
        assertEquals(
            "APK does not contain signing certificate metadata",
            missingCandidateMetadata.reason,
        )

        val missingInstalledMetadata = result(
            packageInfo(current = arrayOf(signature(1))),
            null,
        )
        assertFalse(missingInstalledMetadata.valid)
        assertEquals("installed application metadata is unavailable", missingInstalledMetadata.reason)

        val emptyCandidate = result(packageInfo(current = emptyArray()))
        assertFalse(emptyCandidate.valid)
        assertEquals("APK has no signing certificates", emptyCandidate.reason)

        val emptyInstalled = result(
            packageInfo(current = arrayOf(signature(1))),
            packageInfo(current = emptyArray()),
        )
        assertFalse(emptyInstalled.valid)
        assertEquals("installed application has no signing certificates", emptyInstalled.reason)
    }

    @Test
    fun `wrong package is rejected`() {
        val result = result(packageInfo("net.other.app", current = arrayOf(signature(1))))

        assertFalse(result.valid)
        assertEquals("APK package identity does not match the installed application", result.reason)
    }

    @Test
    fun `matching signer is accepted with signing certificate metadata`() {
        val candidate = packageInfo(current = arrayOf(signature(1)))
        val result = result(candidate)

        assertTrue(result.valid)
        assertEquals(null, result.reason)
    }

    @Test
    fun `forward signer rotation is accepted`() {
        val oldSigner = signature(1)
        val newSigner = signature(2)
        val candidate = packageInfo(current = arrayOf(newSigner), history = arrayOf(newSigner, oldSigner))
        val installed = packageInfo(current = arrayOf(oldSigner))

        val result = result(candidate, installed)

        assertTrue(result.valid)
    }

    @Test
    fun `reverse signer rotation is rejected`() {
        val oldSigner = signature(1)
        val newSigner = signature(2)
        val candidate = packageInfo(current = arrayOf(oldSigner), history = arrayOf(oldSigner))
        val installed = packageInfo(current = arrayOf(newSigner))

        val result = result(candidate, installed)

        assertFalse(result.valid)
        assertEquals("APK signer does not match the installed application", result.reason)
    }

    @Test
    fun `incompatible and multiple signers are rejected`() {
        val incompatible = result(
            packageInfo(current = arrayOf(signature(2))),
            packageInfo(current = arrayOf(signature(1))),
        )
        assertFalse(incompatible.valid)
        assertEquals("APK signer does not match the installed application", incompatible.reason)

        val multiple = result(
            packageInfo(current = arrayOf(signature(1), signature(2))),
            packageInfo(current = arrayOf(signature(1))),
        )
        assertFalse(multiple.valid)
        assertEquals("APK uses multiple signers; refusing an ambiguous update", multiple.reason)

        val changedMultiple = result(
            packageInfo(current = arrayOf(signature(2), signature(3))),
            packageInfo(current = arrayOf(signature(1), signature(2))),
        )
        assertFalse(changedMultiple.valid)
        assertEquals("APK uses multiple signers; refusing an ambiguous update", changedMultiple.reason)
    }

    @Test
    fun `unexpected archive metadata exceptions include stage and type but not details`() {
        val metadata = Metadata(failure = IllegalStateException("private path and payload"))
        val result = validator(metadata).validate(tempApk("valid"))

        assertFalse(result.valid)
        val reason = result.reason ?: error("expected a rejection reason")
        assertTrue(reason.contains("archive metadata lookup"))
        assertTrue(reason.contains("IllegalStateException"))
        assertFalse(reason.contains("private path"))
    }

    @Test
    fun `unexpected installed metadata exceptions include stage and type but not details`() {
        val metadata = Metadata(
            archive = packageInfo(current = arrayOf(signature(1))),
            installed = packageInfo(current = arrayOf(signature(1))),
            failure = null,
        )
        val throwingInstalled = object : ApkValidator.MetadataReader {
            override fun archive(path: String, flags: Int) = metadata.archive

            override fun installed(packageName: String, flags: Int): ApkValidator.PackageMetadata? {
                throw IllegalArgumentException("private installed details")
            }
        }
        val result = validator(throwingInstalled).validate(tempApk("valid"))

        assertFalse(result.valid)
        val reason = result.reason ?: error("expected a rejection reason")
        assertTrue(reason.contains("installed metadata lookup"))
        assertTrue(reason.contains("IllegalArgumentException"))
        assertFalse(reason.contains("private installed details"))
    }

    @Test
    fun `matching current signer does not read signing history`() {
        val signer = signature(1)
        val metadata = Metadata(
            archive = ApkValidator.PackageMetadata(
                packageName = packageName,
                signers = ApkValidator.SignerSnapshot(
                    current = setOf(signer),
                    multiple = false,
                    historyReader = { error("history must remain lazy") },
                ),
            ),
            installed = packageInfo(current = arrayOf(signer)),
        )

        assertTrue(validator(metadata).validate(tempApk("valid")).valid)
    }

    @Test
    fun `history accessor exceptions include comparison stage and type`() {
        val metadata = Metadata(
            archive = ApkValidator.PackageMetadata(
                packageName = packageName,
                signers = ApkValidator.SignerSnapshot(
                    current = setOf(signature(2)),
                    multiple = false,
                    historyReader = { throw IllegalStateException("private history details") },
                ),
            ),
            installed = packageInfo(current = arrayOf(signature(1))),
        )

        val result = validator(metadata).validate(tempApk("valid"))
        assertFalse(result.valid)
        val reason = result.reason ?: error("expected a rejection reason")
        assertTrue(reason.contains("signer metadata comparison"))
        assertTrue(reason.contains("IllegalStateException"))
        assertFalse(reason.contains("private history details"))
    }

    @Test
    fun `fatal errors are not converted into validation results`() {
        val metadata = Metadata(failure = AssertionError("must propagate"))

        assertThrows(AssertionError::class.java) {
            validator(metadata).validate(tempApk("valid"))
        }
    }

    @Test
    @Config(sdk = [28])
    fun `API 28 archive lookup requests legacy and modern signing flags`() {
        val metadata = ArchiveFlagSensitiveMetadata()

        val result = validator(metadata).validate(tempApk("valid"))

        assertTrue(result.valid)
        assertEquals(
            PackageManager.GET_SIGNING_CERTIFICATES or PackageManager.GET_SIGNATURES,
            metadata.archiveFlags,
        )
        assertEquals(PackageManager.GET_SIGNING_CERTIFICATES, metadata.installedFlags)
    }

    @Test
    @Config(sdk = [29])
    fun `API 29 archive lookup requests legacy and modern signing flags`() {
        val metadata = ArchiveFlagSensitiveMetadata()

        val result = validator(metadata).validate(tempApk("valid"))

        assertTrue(result.valid)
        assertEquals(
            PackageManager.GET_SIGNING_CERTIFICATES or PackageManager.GET_SIGNATURES,
            metadata.archiveFlags,
        )
        assertEquals(PackageManager.GET_SIGNING_CERTIFICATES, metadata.installedFlags)
    }

    @Test
    @Config(sdk = [30, 35])
    fun `API 30 and newer archive and installed lookups remain modern only`() {
        val metadata = ArchiveFlagSensitiveMetadata()

        val result = validator(metadata).validate(tempApk("valid"))

        assertTrue(result.valid)
        assertEquals(PackageManager.GET_SIGNING_CERTIFICATES, metadata.archiveFlags)
        assertEquals(PackageManager.GET_SIGNING_CERTIFICATES, metadata.installedFlags)
    }
}
