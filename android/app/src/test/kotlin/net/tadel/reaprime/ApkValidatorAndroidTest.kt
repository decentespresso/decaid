package net.tadel.reaprime

import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.content.pm.Signature
import android.content.pm.SigningInfo
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
class ApkValidatorAndroidTest {
    private val packageName = "net.tadel.reaprime"

    private fun signature(value: Int) = Signature("certificate-$value".toByteArray())

    private fun packageInfo(
        name: String = packageName,
        current: List<Signature>,
        history: List<Signature> = current,
    ) = PackageInfo().apply {
        packageName = name
        signingInfo = SigningInfo().also { info ->
            shadowOf(info).setSignatures(current.toTypedArray())
            shadowOf(info).setPastSigningCertificates(history.toTypedArray())
        }
    }

    private fun legacyPackageInfo(
        name: String = packageName,
        signer: Signature,
    ) = PackageInfo().apply {
        packageName = name
        signatures = arrayOf(signer)
    }

    private fun validate(
        candidate: PackageInfo,
        installed: PackageInfo,
    ): ApkValidator.ValidationResult {
        val path = Files.createTempFile("apk-validator-robolectric-", ".apk").toFile()
        path.writeText("synthetic metadata fixture")
        path.deleteOnExit()

        val packageManager = RuntimeEnvironment.getApplication().packageManager
        val shadow = shadowOf(packageManager)
        shadow.setPackageArchiveInfo(path.path, candidate)
        shadow.addPackage(installed)

        return ApkValidator(packageManager, packageName).validate(path.path)
    }

    @Test
    @Config(sdk = [28])
    fun `API 28 adapter accepts equal signer metadata`() {
        val signer = signature(1)

        val result = validate(
            packageInfo(current = listOf(signer)),
            packageInfo(current = listOf(signer)),
        )

        assertTrue(result.valid)
    }

    @Test
    @Config(sdk = [35])
    fun `newer API adapter accepts equal signer metadata`() {
        val signer = signature(1)

        val result = validate(
            packageInfo(current = listOf(signer)),
            packageInfo(current = listOf(signer)),
        )

        assertTrue(result.valid)
    }

    @Test
    @Config(sdk = [28])
    fun `adapter rejects matching legacy candidate signatures without signing info`() {
        val signer = signature(1)

        val result = validate(
            legacyPackageInfo(signer = signer),
            packageInfo(current = listOf(signer)),
        )

        assertFalse(result.valid)
        assertEquals("APK does not contain signing certificate metadata", result.reason)
    }

    @Test
    @Config(sdk = [28])
    fun `adapter rejects matching legacy installed signatures without signing info`() {
        val signer = signature(1)

        val result = validate(
            packageInfo(current = listOf(signer)),
            legacyPackageInfo(signer = signer),
        )

        assertFalse(result.valid)
        assertEquals("installed application has no signing certificate metadata", result.reason)
    }

    @Test
    @Config(sdk = [28])
    fun `adapter accepts forward signer rotation`() {
        val oldSigner = signature(1)
        val newSigner = signature(2)

        val result = validate(
            packageInfo(current = listOf(newSigner), history = listOf(newSigner, oldSigner)),
            packageInfo(current = listOf(oldSigner)),
        )

        assertTrue(result.valid)
    }

    @Test
    @Config(sdk = [35])
    fun `adapter accepts equal multisigner metadata`() {
        val firstSigner = signature(1)
        val secondSigner = signature(2)

        val result = validate(
            packageInfo(current = listOf(firstSigner, secondSigner)),
            packageInfo(current = listOf(firstSigner, secondSigner)),
        )

        assertTrue(result.valid)
    }
}
