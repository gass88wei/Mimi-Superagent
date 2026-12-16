# Mimi native vision V2 local checks

The GUI change is based on PR #37, `6cafb73d1719cbeaf5a7190d52b5dcf114751cb9`. Candidate `7863af2` includes the runtime. `83b3832` adds the square synthetic fixture only. The pre-projection worktree used for packaging and Swift tests had identical app, build script and Swift runtime files. The final branch excludes earlier Python ASR changes.

Apple silicon M6, macOS 27.2, Swift 6.4.2 in Swift 5 mode, Python 3.12. Local results on 2026-12-17.

| Check | Status | Observation |
|---|---|---|
| mac/RealtimeTests/run.sh | PASS | Frame, Model including URLProtocol, Runtime, Voice, KeyLease, Ingress and offscreen Controls. No real inference in these tests. |
| KeyLeaseTests --keychain-test and --keychain-process-test | PASS | Isolated login Keychain entries with dummy data. Simulated clock for expiration, separate processes for reuse, expiry, replacement and removal. |
| mac/build.sh and codesign --verify --deep --strict | PASS | Locally signed WebP-enabled build and unpacked archive. No notarization or installation. |
| Python realtime tests plus test_p1b_computer.py and test_loop_and_http_seam.py | PASS | 64 passed with the compiled Swift fixture bridge. One unrelated VIP5 check skipped. |
| python tools/verify_sources.py | PASS | Source provenance check. |
| python -m unittest discover -s mac -p 'test_*.py' | FAIL | 48 tests, 3 failures and 5 errors. Same eight cases reproduced on an export of #37. Missing deploy paths, iOS project, toolbar assertion and app version mismatch. |
| Dedicated native input probe | FAIL | First run lost the target. Second stopped on takeover. Neither reached ten acknowledgments. No automatic restart after takeover. |
| Live provider, paired board trials, product interaction, service latency and accuracy | NOT_RUN | Dry-run plans only. No end-to-end speedup or production acceptance claimed. |

## Encoding measurements

[Square](square.csv) uses a synthetic 1280 × 1280 UI, ten timed samples per configuration, 130 configurations. [Wide](wide.csv) uses a second synthetic 1600 × 900 UI, twenty timed samples per configuration, 80 configurations. Each configuration begins with an untimed decode and dimension check. Timings cover client encoding including resize plus Base64, excluding capture, request construction, transfer and inference. Rounded values below are illustrative. Accuracy was not measured.

| Square resized to 640 × 640 | Median image bytes | Median ms | P95 ms |
|---|---:|---:|---:|
| PNG | 248690 | 6.97 | 7.95 |
| JPEG Q85 | 227666 | 4.10 | 4.51 |
| WebP Q85 | 91020 | 28.13 | 28.52 |
| GIF | 102570 | 6.23 | 6.82 |

See [configuration and rollback](../../architecture/realtime-vision-v2.md). For the two CSVs use the WebP build instructions at the top of mac/RealtimeTests/IngressTests.swift with optimization enabled. Run with `--bench --square` and `--bench` respectively. Results vary with load. No raw screen or session data is included.
