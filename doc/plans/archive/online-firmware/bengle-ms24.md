# Compressed Bengle releases

Manual Bengle firmware updates already send the producer's `.dat` to the machine. Online delivery uses the same updater. Publish the original normal-application `.dat` byte-for-byte inside the ZIP; no host decompression, re-encryption or transport change is needed.

The online validator accepts only the exact raw and MS24 Bengle markers. The stored body size determines the file length and block checksums. The compressed header declares decoded CPU and BLE sizes, so those sizes must satisfy decoded-segment bounds, not fit inside the stored body. Decaid validates the stored bytes; the bootloader validates and inflates the payload.

The compressed marker requires MS24 support whether or not a manifest declares `bengle_ms24_bootloader`. The declaration describes the image, not the live target. For the maintainer-approved pilot, preparation verifies the package and surfaces the unverified-bootloader warning in the existing confirmation. Only an explicit install acknowledging that warning on the current session can start the transfer. No device serial, running app build, or expansion board's bootloader is treated as proof; only use the pilot with known-compatible units. Local-file behavior remains unchanged.
