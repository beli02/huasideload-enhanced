# Decisions

Short, dated architectural/product decisions. The full reasoning lives in
[`PLATFORM_PLAN.md`](PLATFORM_PLAN.md); this file is the durable decision log.

## 2026-12-16 — C1 baseline decisions

- **D-001 — Fork under the user's account, keep upstream remote.**
  Fork: `beli02/huawei-watch-sideload-ios`; `origin` is the fork, `upstream` is
  `Burak4Arslan/huawei-watch-sideload-ios`. Work branch: `platform`, started from
  upstream `main` commit `1912ec2a214d0985302c9600698b5af0108450df`.

- **D-002 — Keep the existing installed iPhone bundle ID.**
  The installed app on the paired iPhone is `com.example.huasideload` version
  `1.5.3` build `14`. We use the same bundle ID (`Config/local.env`, ignored by
  git) instead of inventing a new one. This is the best chance to preserve
  pairing Keychain items, UserDefaults and imported watch apps when installing
  over the existing app, and it avoids changing the phone address that future
  watch apps send to.

- **D-003 — Baseline before platform code.**
  Build and archive the untouched upstream commit first, package it as an
  unsigned baseline IPA, and retain it as the rollback artifact. Do not delete
  the user's existing app or current working IPA. Platform work starts only
  after this baseline is recorded.

- **D-004 — No source changes for C1.**
  Checkpoint 1 adds documentation and a local ignored config only. No upstream
  app file, project setting or signing file is modified. The generated Xcode
  project and build outputs stay ignored.

- **D-005 — Documentation is part of the artifact.**
  `docs/PLATFORM_PLAN.md`, this decision log and `docs/IMPLEMENTATION_NOTES.md`
  are committed so checkpoint context survives DCP compression and is available
  to future sessions.