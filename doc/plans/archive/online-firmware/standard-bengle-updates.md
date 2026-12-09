# Published Bengle firmware in the standard app

The installed app checks the firmware repository at the user's request. Release
identity belongs to the selected package, not the app build. Pinning the app to a
particular tag and descriptor forces another build on every firmware release
without making the selected package or connected machine safer.

Machine Debug offers stable and explicit beta (`nightly`) checks separately.
Neither stream falls back to the other. Preparation checks that the selected
release still matches the source, then verifies its package and image. The
existing guarded uploader and progress dialog operate on the current Bengle
connection over either USB or Bluetooth. Staging and observed activation remain
separate. Native installation does not confer REST or skin install permission.

DE1's existing stable discovery and local-file install remain unchanged in this
slice. Reusing the published flow for DE1 requires an honest build-only readback
outcome for legacy firmware without a source SHA, not a requirement to rebuild
that firmware or an indefinite block on its next update.
