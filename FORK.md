# Yandex Music fork

This branch, `feat/yandex`, is the fork at [mountgrabber/sonora](https://github.com/mountgrabber/sonora).
Its main change is a Yandex Music provider: the crate sits in
[mountgrabber/sonora-core](https://github.com/mountgrabber/sonora-core), also on `feat/yandex`, at
`crates/yandex` (its `README.md` covers the API, FckCensor overrides and credits). The desktop-side
changes are small: the dependency and provider registration, its icon and mark, the log target and
the CHANGELOG entry.

## Clone and build

Clone both forks side by side and check out `feat/yandex` in each:

```sh
git clone -b feat/yandex https://github.com/mountgrabber/sonora.git
git clone -b feat/yandex https://github.com/mountgrabber/sonora-core.git
```

`origin` is the fork; add the upstream as `upstream`
(`https://github.com/sonorahq/sonora.git` and `https://github.com/sonorahq/sonora-core.git`).
`main` stays a mirror of upstream and fork-only work stays on branches.

Build the app against the local core:

```sh
cd sonora
SONORA_CORE=../sonora-core scripts/with-core.sh build --release --package sonora --features runtime-shaders
```

`--features runtime-shaders` is required on macOS without the Metal toolchain; Linux and Windows
omit it. The flake in this branch (`nix build .#`) uses `nix/merge-core.py` to merge `sonora-core`
at `vendor/sonora-core` and builds the same tree; its `sonora-core` input points at the fork's
`feat/yandex` branch, override it with `--override-input sonora-core path:../sonora-core` when
working elsewhere.

## Checks

Provider tests and lint live in `sonora-core`:

```sh
cd ../sonora-core
cargo test -p yandex
cargo clippy -p yandex --all-targets
```

The desktop workspace still owes `cargo fmt`, `cargo check --workspace` and
`cargo clippy --workspace --all-targets` for changes in this repo. `AGENTS.md` of each upstream
repo describes the style rules; follow them.

## Windows build

`.github/workflows/yandex-windows.yml` builds `sonora.exe` on `windows-latest` from this branch and
`mountgrabber/sonora-core@feat/yandex`; the run uploads the `sonora-windows-x64` artifact (exe and
licences). It runs on every push to `feat/yandex` and can be triggered by hand with
`gh workflow run yandex-windows.yml --ref feat/yandex`.

## Updating from upstream

Rebase `feat/yandex` onto `upstream/main` in both repos. Conflicts usually land in `CHANGELOG.md`
and the `sonora-core` rev pins in `Cargo.toml` (take the upstream revs, then keep the local
`feat/yandex` of `sonora-core` at the same rev for `sonora`). Then regenerate the patch set in
[mountgrabber/sonora-yandex-patches](https://github.com/mountgrabber/sonora-yandex-patches):

```sh
git -C sonora format-patch upstream/main..feat/yandex --stdout > patches/sonora-yandex.patch
git -C sonora-core format-patch upstream/main..feat/yandex --stdout > patches/sonora-core-yandex.patch
```

## Layout of the fork

- `crates/yandex` (in `sonora-core`): provider crate — API and wire models, device-code auth,
  FckCensor metadata overrides, stations/radio including `user:onyourwave` and the
  `settingDiversity:favorite` "Любимое" wave.
- `crates/sonora/src/main.rs`: the only place that names the concrete provider.
- `crates/views/src/shared/{cards,hits,marks}.rs`, `chrome/sidebar_left.rs`: provider mark and
  station cards; pressing a station starts a fresh wave.
- `Cargo.toml` / `Cargo.lock`: dependency and pinned `sonora-core` rev.
- `flake.nix`, `nix/sonora-module.nix`, `nix/merge-core.py`: packaging of the fork with the local
  core via flake-parts and crane.
