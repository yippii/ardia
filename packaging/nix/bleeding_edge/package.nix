{
  release,
  src,
  lib,
  stdenv,
  rustPlatform,
  fetchurl,
  autoPatchelfHook,
  wrapGAppsHook3,
  desktop-file-utils,
  pkg-config,
  python3,
  nodejs,
  unzip,
  util-linux,
  xz,
  gnutar,
  patchelf,
  cmake,
  perl,
  nasm,
  yasm,
  alsa-lib,
  at-spi2-core,
  cairo,
  coreutils,
  cups,
  dbus,
  expat,
  fontconfig,
  freetype,
  glib,
  gnugrep,
  gsettings-desktop-schemas,
  gtk3,
  gtk4,
  libdrm,
  libgbm,
  libglvnd,
  libpulseaudio,
  libsecret,
  libva,
  libx11,
  libxcb,
  libxcomposite,
  libxdamage,
  libxext,
  libxfixes,
  libxkbcommon,
  libxrandr,
  nspr,
  nss,
  openssl,
  pango,
  pipewire,
  sqlite,
  systemdLibs,
  vulkan-loader,
  wayland,
  wayland-protocols,
  xdg-utils,
  zlib,
  qt6,
}:
let
  sourceHashes = builtins.fromJSON (builtins.readFile ./source-hashes.json);
  cpu = if stdenv.hostPlatform.isAarch64 then "arm64" else "x64";
  engineArchiveKeyPrefix = lib.substring 0 12 sourceHashes.engine.archiveKey;
  engineArchive =
    lib.replaceStrings [ "{archiveKeyPrefix}" "{cpu}" ] [ engineArchiveKeyPrefix cpu ]
      sourceHashes.engine.archiveTemplate;
  engineUrl =
    lib.replaceStrings [ "{releaseTag}" "{archive}" ] [ sourceHashes.engine.releaseTag engineArchive ]
      sourceHashes.engine.urlTemplate;

  engine = fetchurl {
    url = engineUrl;
    sha256 = sourceHashes.engine.sha256.${cpu};
  };

  ublockZip = fetchurl {
    inherit (sourceHashes.ublock) url sha256;
  };

  app = rustPlatform.buildRustPackage {
    pname = "ardia-gpui";
    inherit (release) version;
    inherit src;
    AWS_LC_SYS_USE_SYSTEM = "0";

    cargoLock = {
      lockFile = "${src}/Cargo.lock";
      outputHashes = sourceHashes.cargo.outputHashes;
    };

    nativeBuildInputs = [
      pkg-config
      python3
      cmake
      perl
      nasm
      yasm
    ];

    buildInputs = [
      alsa-lib
      at-spi2-core
      cairo
      cups
      dbus
      expat
      fontconfig
      freetype
      glib
      gsettings-desktop-schemas
      gtk3
      gtk4
      libdrm
      libgbm
      libglvnd
      libpulseaudio
      libsecret
      libva
      libx11
      libxcb
      libxcomposite
      libxdamage
      libxext
      libxfixes
      libxkbcommon
      libxrandr
      nspr
      nss
      openssl
      pango
      pipewire
      sqlite
      systemdLibs
      vulkan-loader
      wayland
      wayland-protocols
      zlib
    ];

    cargoBuildFlags = [
      "-p"
      "ardia-app-host"
    ];

    cargoHash = lib.fakeHash;
    doCheck = false;
    preBuild = ''
      unset AWS_LC_SYS_USE_SYSTEM
      unset AWS_LC_SYS_SYSTEM_DIR
      export CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_RUSTFLAGS="-C link-arg=-Wl,--build-id=sha1"
      export CARGO_TARGET_AARCH64_UNKNOWN_LINUX_GNU_RUSTFLAGS="-C link-arg=-Wl,--build-id=sha1"
    '';

    postInstall = ''
      mkdir -p "$out/lib"
      appLib="$(find target -type f -name libardia_app_host.so -path '*/release/libardia_app_host.so' -print -quit)"
      test -n "$appLib"
      cp "$appLib" "$out/lib/libardia_app_host.so"
    '';
  };
in
stdenv.mkDerivation (finalAttrs: {
  pname = "ardia";
  inherit (release) version;
  inherit src;

  nativeBuildInputs = [
    autoPatchelfHook
    wrapGAppsHook3
    qt6.wrapQtAppsHook
    desktop-file-utils
    python3
    unzip
    util-linux
    nodejs
    xz
    gnutar
    patchelf
  ];

  buildInputs = [
    alsa-lib
    at-spi2-core
    cairo
    cups
    dbus
    expat
    glib
    gsettings-desktop-schemas
    gtk3
    gtk4
    libgbm
    libx11
    libxcb
    libxcomposite
    libxdamage
    libxext
    libxfixes
    libxkbcommon
    libxrandr
    libglvnd
    nspr
    nss
    pango
    pipewire
    qt6.qtbase
    sqlite
    vulkan-loader
    wayland
  ];

  runtimeDependencies = map lib.getLib [
    libglvnd
    qt6.qtbase
    qt6.qtwayland
  ];

  appendRunpaths = [
    "${lib.getLib libglvnd}/lib"
    "${lib.getLib qt6.qtbase}/lib"
    "${lib.getLib qt6.qtwayland}/lib"
  ];

  autoPatchelfSearchDirs = [
    "${lib.getLib qt6.qtbase}/lib"
    "${lib.getLib qt6.qtwayland}/lib"
  ];

  dontStrip = true;
  dontWrapGApps = true;
  dontWrapQtApps = true;

  buildPhase = ''
    runHook preBuild
    mkdir -p "$TMPDIR/vendor/ubo"
    cp ${ublockZip} "$TMPDIR/vendor/ubo/uBlock0_1.77.4-5.chromium.zip"
    UBO_LOCKED=1 UBO_VENDOR_DIR="$TMPDIR/vendor" bash crates/ardia-app/resources/ubo.sh
    cp -R "$TMPDIR/vendor/ubo/ext" "$TMPDIR/ublock"
    mkdir -p "$TMPDIR/engine"
    tar -xJf ${engine} -C "$TMPDIR/engine"
    mkdir -p "$out"
    python3 scripts/linux/package.py \
      --out "$TMPDIR/engine/ardiacore-linux-${cpu}" \
      --app-lib ${app}/lib/libardia_app_host.so \
      --content-blocker "$TMPDIR/ublock" \
      --no-ubo-seed \
      --allow-host-glibc \
      --version "${finalAttrs.version}" \
      --stage-only "$out"
    rm -f "$out/lib/ardia/libqt5_shim.so"
    cp crates/ardia-app/resources/AppIcon.appiconset/icon_256x256_1x.png \
      "$out/share/icons/hicolor/256x256/apps/ardia.png"
    echo nix > "$out/lib/ardia/package-manager"
    substituteInPlace "$out"/share/applications/*.desktop \
      --replace-fail "Exec=ardia " "Exec=$out/bin/ardia "
    runHook postBuild
  '';

  postFixup = ''
    qtRpath="${
      lib.makeLibraryPath [
        qt6.qtbase
        qt6.qtwayland
      ]
    }"
    if test -f "$out/lib/ardia/libqt6_shim.so"; then
      patchelf --set-rpath "\$ORIGIN:$qtRpath" "$out/lib/ardia/libqt6_shim.so"
    fi
    makeQtWrapper "$out/lib/ardia/ardia-launch" "$out/bin/ardia" \
      "''${gappsWrapperArgs[@]}" \
      --prefix PATH : "${
        lib.makeBinPath [
          coreutils
          gnugrep
          xdg-utils
          glib
        ]
      }"
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    test -s "$out/lib/ardia/libardia_app.so"
    test ! -e "$out/lib/ardia/libqt5_shim.so"
    test -x "$out/lib/ardia/ardia-launch"
    test -x "$out/bin/ardia"
    ! ldd "$out/lib/ardia/ardia" | grep -q "not found"
    case ":$(patchelf --print-rpath "$out/lib/ardia/ardia"):" in
      *":${lib.getLib libglvnd}/lib:"*) ;;
      *) exit 1 ;;
    esac
    test -s "$out/lib/ardia/Resources/Extensions/ublock/manifest.json"
    test -s "$out/share/icons/hicolor/256x256/apps/ardia.png"
    test "$(cat "$out/lib/ardia/VERSION")" = "${finalAttrs.version}"
    test "$(cat "$out/lib/ardia/package-manager")" = nix
    desktop-file-validate "$out"/share/applications/*.desktop
    runHook postInstallCheck
  '';

  meta = {
    description = "Chromium browser with a native GPUI sidebar";
    homepage = "https://ardia.dev";
    license = lib.licenses.gpl3Only;
    mainProgram = "ardia";
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
    ];
    sourceProvenance = [ lib.sourceTypes.fromSource ];
  };
})
