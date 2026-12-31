# Contributing to Tally Meeting

Run the checks in [README](README.md) and describe the affected platforms.

## License and contribution rights

Read [CLA v1](CLA.md) before submitting code. The public license is [AGPL-3.0-only](LICENSE). The rights holder also offers [commercial licensing](COMMERCIAL_LICENSE.md). Acceptance of the CLA is separate from use of the software. List every co-author and third-party source. Maintainers must verify their permissions, record consent and review any changes to the license inventory before merging. Do not copy AGPL-only contributions into commercial or private components without separate rights.

Run `python3 scripts/package_licenses.py --check` after reviewing any dependency changes. Preserve upstream notices, including Apache-2.0 grants on historical code.

After checking licenses for both distribution options, update NOTICE and the bundled texts. Compare `python3 scripts/package_licenses.py --inventory` with `scripts/license_review.json` and replace the inventory with that output only after reviewing the changes. This detects changes to reviewed inputs, not the legal compatibility of new dependencies.

When updating `shared.lock.json`, record the exact source revision, check the licenses and contributor grants at that revision and update NOTICE. Do not assume the original Apache-2.0 grant covers later changes. Check model and runtime sources separately, including converted archives and vocabularies.
