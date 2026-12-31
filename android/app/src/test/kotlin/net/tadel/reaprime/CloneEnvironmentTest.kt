package net.tadel.reaprime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

private const val ADOPTED_VOLUME_UUID = "8f3c2b1a-4d5e-4f6a-9b7c-1d2e3f4a5b6c"

class CloneEnvironmentTest {
    private val packageName = "net.tadel.reaprime"

    private fun uidFor(userId: Int) = userId * 100000 + 10123

    private fun filesDirFor(userId: Int) = "/data/user/$userId/$packageName/files"

    private fun adoptedFilesDirFor(userId: Int, volumeUuid: String = ADOPTED_VOLUME_UUID) =
        "/mnt/expand/$volumeUuid/user/$userId/$packageName/files"

    private class ProfileProbe(private val isProfile: Boolean) : () -> Boolean {
        var calls = 0

        override fun invoke(): Boolean {
            calls++
            return isProfile
        }
    }

    @Test
    fun `user 0 with its own data path is allowed without asking for the profile`() {
        val probe = ProfileProbe(isProfile = true)

        val reason = cloneEnvironmentReason(uidFor(0), filesDirFor(0), packageName, 36, probe)

        assertNull(reason)
        assertEquals(0, probe.calls)
    }

    @Test
    fun `a virtual space path is rejected for user 0`() {
        val probe = ProfileProbe(isProfile = false)
        val virtualPath =
            "/data/data/com.ludashi.dualspace/virtual/data/user/0/$packageName/files"

        val reason = cloneEnvironmentReason(uidFor(0), virtualPath, packageName, 36, probe)

        assertNotNull(reason)
        assertEquals(0, probe.calls)
    }

    @Test
    fun `a data path belonging to another user is rejected`() {
        val probe = ProfileProbe(isProfile = false)

        val reason = cloneEnvironmentReason(uidFor(10), filesDirFor(0), packageName, 36, probe)

        assertNotNull(reason)
        assertEquals(0, probe.calls)
    }

    @Test
    fun `a full secondary user is allowed from Android 13`() {
        for (sdk in listOf(33, 34, 35, 36)) {
            val probe = ProfileProbe(isProfile = false)

            val reason = cloneEnvironmentReason(uidFor(10), filesDirFor(10), packageName, sdk, probe)

            assertNull("API $sdk", reason)
            assertEquals("API $sdk", 1, probe.calls)
        }
    }

    @Test
    fun `a profile is rejected from Android 13`() {
        for (userId in listOf(10, 11, 999)) {
            val probe = ProfileProbe(isProfile = true)

            val reason =
                cloneEnvironmentReason(uidFor(userId), filesDirFor(userId), packageName, 33, probe)

            assertNotNull("user $userId", reason)
            assertEquals("user $userId", 1, probe.calls)
        }
    }

    @Test
    fun `a non-zero user is rejected before Android 13 without asking for the profile`() {
        for (sdk in 28..32) {
            val probe = ProfileProbe(isProfile = false)

            val reason = cloneEnvironmentReason(uidFor(10), filesDirFor(10), packageName, sdk, probe)

            assertNotNull("API $sdk", reason)
            assertEquals("API $sdk", 0, probe.calls)
        }
    }

    @Test
    fun `adopted storage for user 0 is allowed without asking for the profile`() {
        val probe = ProfileProbe(isProfile = true)

        val reason = cloneEnvironmentReason(uidFor(0), adoptedFilesDirFor(0), packageName, 30, probe)

        assertNull(reason)
        assertEquals(0, probe.calls)
    }

    @Test
    fun `adopted storage data directory is allowed for user 0`() {
        val probe = ProfileProbe(isProfile = false)
        val adoptedDataDir = "/mnt/expand/$ADOPTED_VOLUME_UUID/user/0/$packageName"

        val reason = cloneEnvironmentReason(uidFor(0), adoptedDataDir, packageName, 30, probe)

        assertNull(reason)
        assertEquals(0, probe.calls)
    }

    @Test
    fun `adopted storage path belonging to another user is rejected`() {
        val probe = ProfileProbe(isProfile = false)

        val reason = cloneEnvironmentReason(uidFor(10), adoptedFilesDirFor(0), packageName, 36, probe)

        assertNotNull(reason)
        assertEquals(0, probe.calls)
    }

    @Test
    fun `adopted storage for a full secondary user is allowed from Android 13`() {
        for (sdk in listOf(33, 34, 35, 36)) {
            val probe = ProfileProbe(isProfile = false)

            val reason =
                cloneEnvironmentReason(uidFor(10), adoptedFilesDirFor(10), packageName, sdk, probe)

            assertNull("API $sdk", reason)
            assertEquals("API $sdk", 1, probe.calls)
        }
    }

    @Test
    fun `adopted storage for a profile is rejected from Android 13`() {
        for (userId in listOf(10, 11, 999)) {
            val probe = ProfileProbe(isProfile = true)

            val reason =
                cloneEnvironmentReason(
                    uidFor(userId),
                    adoptedFilesDirFor(userId),
                    packageName,
                    33,
                    probe,
                )

            assertNotNull("user $userId", reason)
            assertEquals("user $userId", 1, probe.calls)
        }
    }

    @Test
    fun `adopted storage for a non-zero user is rejected before Android 13 without asking for the profile`() {
        for (sdk in 28..32) {
            val probe = ProfileProbe(isProfile = false)

            val reason =
                cloneEnvironmentReason(uidFor(10), adoptedFilesDirFor(10), packageName, sdk, probe)

            assertNotNull("API $sdk", reason)
            assertEquals("API $sdk", 0, probe.calls)
        }
    }

    @Test
    fun `malformed or mismatched adopted storage paths are rejected`() {
        val paths = listOf(
            "/mnt/expand/not-a-uuid/user/0/$packageName/files",
            "/mnt/expand/8f3c2b1a-4d5e-4f6a-9b7c/user/0/$packageName/files",
            "/mnt/expand/$ADOPTED_VOLUME_UUID-extra/user/0/$packageName/files",
            "/mnt/expand//user/0/$packageName/files",
            "/mnt/expand/$ADOPTED_VOLUME_UUID/user/10/$packageName/files",
            "/mnt/expand/$ADOPTED_VOLUME_UUID/user/0/other.package/files",
            "/mnt/expand/$ADOPTED_VOLUME_UUID/user/0/${packageName}suffix/files",
            "/mnt/expand/$ADOPTED_VOLUME_UUID/user/0/com.ludashi.dualspace/virtual/data/user/0/$packageName/files",
            "/data/user/0/${packageName}suffix/files",
        )
        for (path in paths) {
            val probe = ProfileProbe(isProfile = false)

            val reason = cloneEnvironmentReason(uidFor(0), path, packageName, 36, probe)

            assertNotNull(path, reason)
            assertEquals(path, 0, probe.calls)
        }
    }
}
