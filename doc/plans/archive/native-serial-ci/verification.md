# Native serial CI evidence

The serial library and companion pull requests use non-main targets, but the existing PR workflow filters target only main. Ordinary Flutter CI can pass while the native serial tests skip without their loopback environment.

Keep production serial code, dependency pins, and physical devices outside this change. Reuse `tool/serial_test/run_pty.py` and its matching bundled native library; allocate a fresh loopback per test file. A dedicated named CI job must provision the documented Linux build environment and reject skipped, empty, failed or incomplete machine-event evidence. The ordinary speed gate remains separate from native integration timing.

The library gets focused Flutter-based reader CI on all PR targets, including its existing timeout-boundary tests and a bounded native shim for started-worker shutdown and unsigned timeout conversion. Keep the obsolete general workflow and its pre-existing analyzer failures visible rather than weakening its checks or refactoring unrelated Android code.

Local tests establish the executable checks and falsifying controls. Hosted check runs on the final published PR head remain required before claiming the CI gap closed. Publication and merges require explicit authorization.
