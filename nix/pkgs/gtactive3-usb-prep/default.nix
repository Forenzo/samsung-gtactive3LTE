{ lib
, stdenv
, repoRoot
}:

let
  commonDir = repoRoot + "/pmos/aports/device/testing/samsung-gtactive3-common";
  src = lib.fileset.toSource {
    root = commonDir;
    fileset = lib.fileset.unions [
      (commonDir + "/gtactive3wifi-usb-prep.c")
    ];
  };
in
stdenv.mkDerivation {
  pname = "gtactive3-usb-prep";
  version = "0.1.0";
  inherit src;

  dontConfigure = true;

  buildPhase = ''
    runHook preBuild
    $CC -O2 -Wall -Wextra -o gtactive3wifi-usb-prep gtactive3wifi-usb-prep.c
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 gtactive3wifi-usb-prep "$out/bin/gtactive3wifi-usb-prep"
    runHook postInstall
  '';

  meta = {
    description = "Exynos 9810 USB clock gate and MAX77705 data-switch helper for Galaxy Tab Active3";
    license = lib.licenses.gpl2Only;
    platforms = [ "aarch64-linux" ];
  };
}
