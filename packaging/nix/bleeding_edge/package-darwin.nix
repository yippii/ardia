{
  release,
  src,
  lib,
  stdenvNoCC,
  rustPlatform,
  fetchurl,
  writeShellScriptBin,
  apple-sdk_27,
  swift,
  sqlite,
  rcodesign,
  pkg-config,
  python3,
  perl,
  unzip,
  xz,
  gnumake,
  cmake,
}:
let
  sourceHashes = builtins.fromJSON (builtins.readFile ./source-hashes.json);
  cpu = if stdenvNoCC.hostPlatform.isAarch64 then "arm64" else "x64";
  table =
    if cpu == "arm64" then
      ../../../engine/prebuilt/macos-arm64.tsv
    else
      ../../../engine/prebuilt/macos-x64.tsv;
  rows = builtins.filter (line: line != "" && !(lib.hasPrefix "#" line)) (
    lib.splitString "\n" (builtins.readFile table)
  );
  row = lib.splitString "\t" (lib.last rows);
  archiveKey = if builtins.length row == 4 then builtins.elemAt row 3 else builtins.elemAt row 0;
  tag = builtins.elemAt row 1;
  engineArchive = fetchurl {
    url = "https://github.com/ardia-browser/ardia/releases/download/${
      if lib.hasPrefix "engine-" tag then tag else "v${tag}"
    }/ArdiaCore-${lib.substring 0 12 archiveKey}${lib.optionalString (cpu == "x64") "-mac-x64"}.tar.xz";
    sha256 = builtins.elemAt row 2;
  };
  framework = stdenvNoCC.mkDerivation {
    pname = "ardiacore-framework";
    version = lib.substring 0 12 archiveKey;
    dontUnpack = true;
    nativeBuildInputs = [ xz ];
    installPhase = ''
      mkdir -p "$out"
      tar -xJf ${engineArchive} -C "$out"
      test -x "$out/Chromium Framework.framework/Chromium Framework"
    '';
    dontFixup = true;
  };
  xcrun = writeShellScriptBin "xcrun" ''
    if [ "$1" != swiftc ]; then exit 1; fi
    shift
    exec ${swift}/bin/swiftc -sdk ${apple-sdk_27.sdkroot} -module-cache-path "$TMPDIR/ardia-swift-module-cache" -Xfrontend -enable-cross-import-overlays "$@"
  '';
  app = rustPlatform.buildRustPackage {
    pname = "ardia";
    inherit (release) version;
    inherit src;
    AWS_LC_SYS_USE_SYSTEM = "0";
    ARDIA_LINK_CHROMIUM_FRAMEWORK = "${framework}/Chromium Framework.framework/Chromium Framework";
    SDKROOT = apple-sdk_27.sdkroot;
    cargoLock = {
      lockFile = "${src}/Cargo.lock";
      outputHashes = sourceHashes.cargo.outputHashes;
    };
    nativeBuildInputs = [
      xcrun
      apple-sdk_27
      pkg-config
      python3
      cmake
      perl
      gnumake
    ];
    buildInputs = [ (lib.getLib sqlite) ];
    cargoBuildFlags = [
      "-p"
      "app"
      "--bin"
      "ardia"
      "--features"
      "bin,gpui_platform/runtime_shaders"
    ];
    doCheck = false;
    preBuild = ''
      unset AWS_LC_SYS_USE_SYSTEM AWS_LC_SYS_SYSTEM_DIR
      export PATH="${xcrun}/bin:$PATH"
      export DEVELOPER_DIR="${apple-sdk_27}"
      export DEVELOPER_DIR_arm64_apple_darwin="${apple-sdk_27}"
      export DEVELOPER_DIR_aarch64_apple_darwin="${apple-sdk_27}"
      export DEVELOPER_DIR_x86_64_apple_darwin="${apple-sdk_27}"
      export SDKROOT="${apple-sdk_27.sdkroot}"
      export NIX_LDFLAGS_arm64_apple_darwin="''${NIX_LDFLAGS_arm64_apple_darwin:-} -L${lib.getLib sqlite}/lib"
      export NIX_LDFLAGS_aarch64_apple_darwin="''${NIX_LDFLAGS_aarch64_apple_darwin:-} -L${lib.getLib sqlite}/lib"
      export NIX_LDFLAGS_x86_64_apple_darwin="''${NIX_LDFLAGS_x86_64_apple_darwin:-} -L${lib.getLib sqlite}/lib"
      export MACOSX_DEPLOYMENT_TARGET=14.0
    '';
    postInstall = ''
      mkdir -p "$out/lib"
      for name in libardia_translate.dylib libardia_popovers.dylib; do
        library="$(find target -type f -name "$name" -print -quit)"
        test -n "$library"
        cp "$library" "$out/lib/$name"
      done
    '';
  };
  resourceDir = ../../../crates/app/resources;
  pin =
    file: name:
    let
      prefix = "${name}=\"";
      line = lib.findFirst (lib.hasPrefix prefix) (throw "Missing ${name} in ${toString file}") (
        lib.splitString "\n" (builtins.readFile file)
      );
    in
    lib.removeSuffix "\"" (lib.removePrefix prefix line);
  ubolVersion = pin (resourceDir + "/ubol-webkit.sh") "UBOL_VERSION";
  ubol =
    format: hash:
    fetchurl {
      url = "https://github.com/uBlockOrigin/uBOL-home/releases/download/${ubolVersion}/uBOLite_${ubolVersion}.${format}.zip";
      sha256 = hash;
    };
  ubolSafari = ubol "safari" (pin (resourceDir + "/ubol-webkit.sh") "UBOL_SHA256");
  ubolChromium = ubol "chromium" (pin (resourceDir + "/ubol-webkit.sh") "UBOL_CHROMIUM_SHA256");
  hstsTag = pin (resourceDir + "/hsts-preload.sh") "CHROMIUM_TAG";
  hsts = fetchurl {
    url = "https://raw.githubusercontent.com/chromium/chromium/${hstsTag}/net/http/transport_security_state_static.json";
    sha256 = pin (resourceDir + "/hsts-preload.sh") "HSTS_SHA256";
  };
  ublockZip = fetchurl {
    inherit (sourceHashes.ublock) url sha256;
  };
in
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "ardia";
  inherit (release) version;
  inherit src;
  nativeBuildInputs = [
    python3
    perl
    unzip
    xz
    rcodesign
  ];
  dontFixup = true;
  buildPhase = ''
    export UBO_VENDOR_DIR="$TMPDIR/vendor"
    export UBO_LOCKED=1
    mkdir -p "$UBO_VENDOR_DIR/ubo"
    cp ${ublockZip} "$UBO_VENDOR_DIR/ubo/$(basename ${sourceHashes.ublock.url})"
    bash crates/app/resources/ubo.sh
    export UBOL_VENDOR_DIR="$TMPDIR/ubol"
    export UBOL_LOCKED=1
    mkdir -p "$UBOL_VENDOR_DIR"
    cp ${ubolSafari} "$UBOL_VENDOR_DIR/uBOLite_${ubolVersion}.safari.zip"
    cp ${ubolChromium} "$UBOL_VENDOR_DIR/uBOLite_${ubolVersion}.chromium.zip"
    bash crates/app/resources/ubol-webkit.sh
    export HSTS_VENDOR_DIR="$TMPDIR/hsts"
    export HSTS_LOCKED=1
    mkdir -p "$HSTS_VENDOR_DIR"
    cp ${hsts} "$HSTS_VENDOR_DIR/transport_security_state_static.${hstsTag}.json"
    bash crates/app/resources/hsts-preload.sh
  '';
  installPhase = ''
    app="$out/Applications/Ardia.app/Contents"
    mkdir -p "$app/MacOS" "$app/Frameworks" "$app/Resources/Extensions" "$out/bin"
    cp ${app}/bin/ardia "$app/MacOS/ardia"
    cp ${app}/lib/libardia_translate.dylib ${app}/lib/libardia_popovers.dylib "$app/Frameworks/"
    cp -R "${framework}/Chromium Framework.framework" "$app/Frameworks/"
    cp -R "$UBO_VENDOR_DIR/ubo/ext" "$app/Resources/Extensions/ublock"
    cp -R crates/app/resources/extensions/ublock-lite-settings "$app/Resources/Extensions/"
    cp -R "$UBOL_VENDOR_DIR/rules" "$app/Resources/ContentRules"
    cp -R "$HSTS_VENDOR_DIR/hosts" "$app/Resources/HSTS"
    cp crates/app/resources/Ardia.sdef "$app/Resources/"
    chmod -R u+w "$out/Applications/Ardia.app"
    sed -e 's/@VERSION@/${finalAttrs.version}/g' -e 's/@BUILD@/1/g' crates/app/resources/Info.plist > "$app/Info.plist"
    printf 'APPL????' > "$app/PkgInfo"
    python3 - "$app/Resources/AppIcon.icns" <<'PY'
    import pathlib, struct, sys
    root = pathlib.Path("crates/app/resources/AppIcon.appiconset")
    entries = [(b"ic07", "icon_128x128_1x.png"), (b"ic08", "icon_256x256_1x.png"), (b"ic09", "icon_512x512_1x.png"), (b"ic10", "icon_512x512_2x.png")]
    data = b""
    for kind, name in entries:
        png = (root / name).read_bytes()
        data += kind + struct.pack(">I", len(png) + 8) + png
    pathlib.Path(sys.argv[1]).write_bytes(b"icns" + struct.pack(">I", len(data) + 8) + data)
    PY
    (cd "$app/Resources/Extensions/ublock" && find . -type f ! -path './_metadata/*' -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256 | shasum -a 256 | cut -d' ' -f1) > "$app/Resources/Extensions/ublock.fingerprint"
    ${lib.getExe rcodesign} sign --entitlements-xml-file crates/app/resources/Ardia.entitlements "$out/Applications/Ardia.app"
    printf '#!/bin/sh\nexec "%s/Applications/Ardia.app/Contents/MacOS/ardia" "$@"\n' "$out" > "$out/bin/ardia"
    chmod +x "$out/bin/ardia"
  '';
  doInstallCheck = true;
  installCheckPhase = ''
    app="$out/Applications/Ardia.app/Contents"
    test -x "$app/MacOS/ardia"
    test -x "$out/bin/ardia"
    test ! -L "$out/bin/ardia"
    grep -F "$app/MacOS/ardia" "$out/bin/ardia"
    test -x "$app/Frameworks/Chromium Framework.framework/Chromium Framework"
    test -s "$app/Resources/Extensions/ublock/manifest.json"
    test -s "$app/Resources/ContentRules/rulesets.json"
    test -s "$app/Resources/HSTS/subdomains.hosts"
  '';
  meta = {
    description = "Chromium browser with a native GPUI sidebar";
    homepage = "https://ardia.dev";
    license = lib.licenses.gpl3Only;
    mainProgram = "ardia";
    platforms = [
      "aarch64-darwin"
      "x86_64-darwin"
    ];
    sourceProvenance = [ lib.sourceTypes.fromSource ];
  };
})
