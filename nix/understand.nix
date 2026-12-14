# SciTools Understand (Educational 8.1) — proprietary, license-gated static
# analysis tool. It is NOT in nixpkgs and CANNOT be fetched automatically (the
# download sits behind a SciTools account). We therefore package the Linux
# tarball you download yourself, using `requireFile`.
#
# One-time setup:
#   1. Log in at https://licensing.scitools.com / https://scitools.com and
#      download the Linux 64-bit build, e.g.
#        Understand-8.1.1261-Linux-64bit.tgz   (GUI + CLI)
#      or the CLI-only kit:
#        Understand-CLI-8.1.1261-Linux-64bit.tgz
#   2. Add it to the Nix store (the exact command is printed if it's missing):
#        nix-store --add-fixed sha256 Understand-8.1.1261-Linux-64bit.tgz
#   3. Make sure `version`/`sha256` below match your download.
#   4. Place your Understand license (educational .lic) at ~/.config/Understand
#      or point STI_LICENSE / set it via `und license` at runtime.
#
# NOTE: I could not run Understand here (no license/tarball), so the archive's
# internal directory layout is based on SciTools' documented structure. If the
# `und` binary lands somewhere other than `*/bin/linux64`, adjust the `find`
# in installPhase — it's the only version-sensitive line.

{ lib
, stdenv
, requireFile
, autoPatchelfHook
, makeWrapper
, zlib
, glib
, dbus
, fontconfig
, freetype
, libGL
, libxkbcommon
, xorg
}:

let
  version = "8.1.1261"; # <-- set to your downloaded build number
  filename = "Understand-${version}-Linux-64bit.tgz";
in
stdenv.mkDerivation {
  pname = "understand";
  inherit version;

  src = requireFile {
    name = filename;
    # Replace with the sha256 of YOUR download:
    #   nix hash file Understand-${version}-Linux-64bit.tgz
    sha256 = lib.fakeSha256;
    url = "https://scitools.com/download/";
    message = ''
      SciTools Understand is proprietary and cannot be downloaded by Nix.

      Download ${filename} (Linux 64-bit) from your SciTools account at
      https://scitools.com/download/ and add it to the store:

        nix-store --add-fixed sha256 ${filename}

      Then set the matching sha256 in nix/understand.nix (nix hash file ${filename}).
    '';
  };

  nativeBuildInputs = [ autoPatchelfHook makeWrapper ];

  buildInputs = [
    stdenv.cc.cc.lib # libstdc++
    zlib
    glib
    dbus
    fontconfig
    freetype
    libGL
    libxkbcommon
    xorg.libX11
    xorg.libxcb
    xorg.xcbutil
    xorg.xcbutilwm
    xorg.xcbutilimage
    xorg.xcbutilkeysyms
    xorg.xcbutilrenderutil
  ];

  # The GUI binary pulls in many optional Qt/X plugins; don't fail the build if
  # a few GUI-only libraries can't be resolved — the CLI (`und`) is what we use.
  autoPatchelfIgnoreMissingDeps = true;

  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    runHook preInstall

    mkdir -p "$out/opt" "$out/bin"
    cp -a . "$out/opt/understand"

    # Find the Linux binary dir that contains `und` (version-independent).
    bindir="$(dirname "$(find "$out/opt/understand" -type f -name und | head -1)")"
    if [ -z "$bindir" ]; then
      echo "ERROR: could not locate the 'und' binary in the tarball" >&2
      exit 1
    fi
    echo "Understand bin dir: $bindir"

    # STIHOME is the dir that contains the per-arch tree; Understand expects it.
    stihome="$(dirname "$(dirname "$bindir")")"

    # Wrap the CLI tools so STIHOME is set and the bundled libs/plugins resolve.
    for tool in und understand upython uperl; do
      if [ -x "$bindir/$tool" ]; then
        makeWrapper "$bindir/$tool" "$out/bin/$tool" \
          --set-default STIHOME "$stihome" \
          --prefix PATH : "$bindir"
      fi
    done

    runHook postInstall
  '';

  meta = with lib; {
    description = "SciTools Understand — static analysis & code metrics (proprietary)";
    homepage = "https://scitools.com";
    license = licenses.unfree;
    platforms = [ "x86_64-linux" ];
    sourceProvenance = with sourceTypes; [ binaryNativeCode ];
  };
}
