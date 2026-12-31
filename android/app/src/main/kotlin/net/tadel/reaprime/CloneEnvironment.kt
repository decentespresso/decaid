package net.tadel.reaprime

import android.os.Build

private const val PER_USER_RANGE = 100000
private const val ADOPTED_STORAGE_MOUNT = "/mnt/expand/"
private val ADOPTED_STORAGE_VOLUME_UUID =
    Regex("[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")

private fun isWithinDataDir(filesDir: String, dataDir: String): Boolean =
    filesDir == dataDir || filesDir.startsWith("$dataDir/")

private fun isExpectedDataPath(filesDir: String, userId: Int, packageName: String): Boolean {
    if (isWithinDataDir(filesDir, "/data/user/$userId/$packageName")) {
        return true
    }
    if (!filesDir.startsWith(ADOPTED_STORAGE_MOUNT)) {
        return false
    }
    val volumeEnd = filesDir.indexOf('/', ADOPTED_STORAGE_MOUNT.length)
    if (volumeEnd == -1) {
        return false
    }
    val volumeUuid = filesDir.substring(ADOPTED_STORAGE_MOUNT.length, volumeEnd)
    if (!ADOPTED_STORAGE_VOLUME_UUID.matches(volumeUuid)) {
        return false
    }
    return isWithinDataDir(
        filesDir,
        "$ADOPTED_STORAGE_MOUNT$volumeUuid/user/$userId/$packageName",
    )
}

/**
 * Explains why the app looks like it is running in a cloned environment
 * (Parallel Space, Island, an OEM dual-app profile, etc.), or returns null.
 * Normal path: /data/user/<current user>/com.example.app/files
 * Adopted storage path: /mnt/expand/<volume-uuid>/user/<current user>/com.example.app/files
 * Cloned path: /data/data/com.ludashi.dualspace/virtual/data/user/0/com.example.app/files
 * OEM clone: /data/user/999/com.example.app/files (a profile, not a full user)
 *
 * The data path is compared with the user the app is actually running as.
 * Devices in headless system user mode (for example Amazon's Alexa Tablet)
 * keep user 0 for the system and run every person, including the owner, as
 * user 10 or higher, so user 0 cannot be assumed.
 */
internal fun cloneEnvironmentReason(
    uid: Int,
    filesDir: String,
    packageName: String,
    sdkInt: Int,
    isProfile: () -> Boolean,
): String? {
    val userId = uid / PER_USER_RANGE
    val normalPath = "/data/user/$userId/$packageName"
    if (!isExpectedDataPath(filesDir, userId, packageName)) {
        return "Clone detected - expected: $normalPath, actual: $filesDir"
    }
    if (userId == 0) {
        return null
    }
    if (sdkInt < Build.VERSION_CODES.TIRAMISU || isProfile()) {
        return "Clone detected - running in profile or non-primary user $userId"
    }
    return null
}
