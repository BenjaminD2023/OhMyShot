# Fork maintenance

This checkout maintains BenjaminD2023/OhMyShot. `origin` is the maintained fork; `upstream` is fzlzjerry/OhMyShot.

Keep upstream changes integrated while preserving the user features and saved preferences in [Docs/FORK_FEATURES.md](Docs/FORK_FEATURES.md). Resolve conflicts by combining behavior; do not reset the fork to upstream or remove a feature to get a clean merge.

Perform code review and relevant checks before making direct Conventional Commits to the fork's main branch. The user does not want PRs within this fork. Preserve unrelated work.

Use [Docs/releasing.md](Docs/releasing.md) for versioned app, update ZIP, signed appcast and DMG releases. Keep signing keys and local signing configuration private, preserve Hardened Runtime and library validation, and publish matching source and checksums. Do not claim Apple notarization unless actually verified.

The user grants standing authorization to publish and install a new version whenever a reviewed, validated new feature or bug fix is judged important to everyday workflows, reliability, capture/OCR accuracy, compatibility, security or prevention of data loss. Consider accumulated unreleased changes too and explain the concrete user impact. Daily runs, trivial changes, documentation, dependencies and synchronization without important user impact do not alone justify a release or version/build bump. Complete relevant regression and native acceptance checks before releasing; report and resolve release blockers rather than publishing an unverified build. After publication, install the verified public release locally, preserve preferences and confirm the replacement works before removing obsolete local versions. Follow Docs/releasing.md for installation and cleanup. Preserve previous GitHub releases and tags.
