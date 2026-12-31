# Ardia on NixOS

The user guide lives at [ardia.dev/docs/linux#nixos](https://ardia.dev/docs/linux#nixos). This page adds
runtime details and maintainer notes.

On x86_64 or ARM64 (`aarch64`) Linux with flakes enabled, try the latest packaged stable release:

```sh
nix run "github:ardia-browser/ardia?dir=packaging/nix"
nix build "github:ardia-browser/ardia?dir=packaging/nix#ardia"
./result/bin/ardia-cli --version
```

To try Nightly, quit Ardia first. Both channels use the same profile by default.

```sh
nix run "github:ardia-browser/ardia?dir=packaging/nix#nightly"
nix build "github:ardia-browser/ardia?dir=packaging/nix#nightly"
```

From the repository root, use `nix run ./packaging/nix` or `nix run ./packaging/nix#nightly`. Each package uses its official
Linux tarball, including the GPUI host, Chromium, uBlock Origin and CLI.
Building it does not compile Chromium or require a checkout of the engine.


From a checkout, use `nix run .` or `nix run .#nightly` for the upstream release
packages, which include `ardia-cli`. Use `nix run .#bleeding_edge` to source-build
the current checkout's GPUI host, fetch the pinned Linux ArdiaCore engine from
GitHub releases, patch uBlock Origin from the pinned Chromium extension release,
and stage the desktop launcher and icons. The bleeding-edge package does not
build Chromium locally or ship the standalone `ardia-cli`.
Cargo Git dependency hashes, the engine key and keyed download templates, and
the uBlock Origin release URL and hash are centrally pinned in
[source-hashes.json](./bleeding_edge/source-hashes.json).

On Apple Silicon macOS, `nix build ./packaging/nix#bleeding-edge` builds the
GPUI app and bundles `Ardia.app` under `result/Applications`. The framework
comes from the latest published row in `engine/prebuilt/macos-arm64.tsv`.
The build uses GPUI's runtime Metal shaders and includes the pinned uBlock,
WebKit content rules and HSTS data. The locked nixpkgs no longer supports
Intel macOS.

The app source follows the checkout or flake revision. When its Linux engine
key changes, run `python3 nix/bleeding_edge/update-engine.py` from the repository
root. The updater refreshes the engine key, release tag, archive key, and both
architecture hashes in `nix/bleeding_edge/source-hashes.json`. It searches the
current key and the five previous distinct Linux engine keys, choosing the
nearest key with matching published rows for both architectures. If the current
engine has not been published yet, it warns that it is pinning an older engine;
the checkout must still have clean engine inputs. It records the synced source
key as `upstreamKey`, separately from the selected `archiveKey`. Use
`python3 nix/bleeding_edge/update-engine.py --check` to check whether the JSON
needs an update.
The source-built package is exposed separately as `bleeding_edge`; `ardia` and
`nightly` continue to use upstream's release-tarball package definition.

## Install with a flake

Add this input alongside your existing nixpkgs input:

```nix
inputs.ardia = {
  url = "github:ardia-browser/ardia?dir=packaging/nix";
  inputs.nixpkgs.follows = "nixpkgs";
};
```

Bind `ardia` in your outputs function, e.g. `outputs = { nixpkgs, ardia, ... }: ...`.
Add one of these inline modules to the corresponding `modules` list there.

For NixOS:

```nix
({ pkgs, ... }: {
  environment.systemPackages = [ ardia.packages.${pkgs.stdenv.hostPlatform.system}.default ];
})
```

For Home Manager:

```nix
({ pkgs, ... }: {
  home.packages = [ ardia.packages.${pkgs.stdenv.hostPlatform.system}.default ];
})
```

For Nightly or bleeding edge, replace `.default` with `.nightly` or
`.bleeding_edge` in either example. Install only one channel at a time because
all provide the same `ardia` command and desktop files; the upstream release
packages also provide `ardia-cli`.
Rebuild your configuration. Ardia registers as a handler for HTML and HTTP(S).
It leaves your default browser unchanged.

## Runtime

- Run `ardia` to open the browser. The launcher selects Wayland in a Wayland
  session. Use `ardia --ozone-platform=x11` for X11 or XWayland after quitting Ardia.
- Chromium uses the unprivileged user namespace sandbox. The launcher refuses
  to start when it cannot set up a sandbox. No setuid helper is installed.
- GPUI requires a Vulkan driver. On NixOS enable `hardware.graphics.enable`
  and install the appropriate drivers for your GPU. VA-API support depends
  on the driver, codec and Chromium. Check the driver with `vainfo`.
- Run a Secret Service provider such as GNOME Keyring in your desktop session
  and unlock it before using the browser.
- Use `ardia-cli --help` or `ardia tabs`. Commands that control the browser
  require a running instance with CLI control enabled. Use `ardia plugins list`
  to inspect plugins. Plugins that ship their own native binaries may need
  separate Nix packaging.

## Updates and checks

Nix installs the browser together with its desktop launcher and uBlock Origin.
The default and `#ardia` outputs use the [stable pin](stable.json). The `#nightly`
output uses the [nightly pin](nightly.json). Both ships the CLI with it. 
`#bleeding_edge` builds the browser from the current checkout. Ardia may announce a
release before its pin advances.
The channel in Settings controls update notifications. To change the installed
channel, change the Nix output and restart Ardia after rebuilding.

- For NixOS or Home Manager, run `nix flake update ardia` in your configuration
  directory, using your input name if it differs. Rebuild your configuration.
  To roll back, revert the lock change and rebuild.
- If you use `nix run`, quit Ardia and run `nix run --refresh "github:ardia-browser/ardia?dir=packaging/nix"`
  for Stable or `nix run --refresh "github:ardia-browser/ardia?dir=packaging/nix#nightly"` for Nightly.

For maintainers, the post-publish command
`.agents/skills/release/scripts/site-version.mjs <version>` updates
the matching channel's pin from the SHA-256 of the published Linux x64 and ARM64
tarballs. A stable release also moves the nightly pin, unless that is on a newer nightly.
A release without the x64 tarball leaves the pins unchanged, and one without
the ARM64 tarball leaves ARM64 on the version it had. Commit the pins with
the site update. Run `nix flake check ./packaging/nix` to build both channels for the machine it runs on, then launch with
a fresh profile to check the native UI:

```sh
profile=$(mktemp -d)
ARDIA_DATA_DIR="$profile" nix run ./packaging/nix -- --user-data-dir="$profile/Chromium"
```
