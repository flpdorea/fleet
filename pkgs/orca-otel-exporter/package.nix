# orca-otel-exporter, fleet's Orca plugin that exports workspace and agent lifecycle
# events to the monitoring stack over OTLP
# (https://github.com/flpdorea/orca-otel-exporter). Orca knows it as otel-exporter:
# it reserves plugin ids that start with orca- for its official catalog.
# Orca installs a plugin from a folder, so the package is the plugin's files
# as tagged, which fleet installs from the store path; Orca asks the
# context's user to approve each version.
{
  lib,
  stdenvNoCC,
  fetchFromGitHub,
}:

let
  source = lib.importJSON ./source.json;
in
stdenvNoCC.mkDerivation {
  pname = "orca-otel-exporter";
  inherit (source) version;

  src = fetchFromGitHub {
    owner = "flpdorea";
    repo = "orca-otel-exporter";
    tag = "v${source.version}";
    inherit (source) hash;
  };

  # Only what Orca loads: the manifest, the worker's and panel's sources
  # (Orca transpiles the TypeScript itself) without the tests, and the
  # icon, cover and screenshots the manifest names.
  installPhase = ''
    runHook preInstall
    mkdir -p $out/src $out/media
    cp orca-plugin.json README.md LICENSE $out/
    find src -maxdepth 1 \( -name '*.ts' -o -name '*.tsx' \) ! -name '*.test.ts' -exec cp {} $out/src/ \;
    find media -maxdepth 1 -type f -exec cp {} $out/media/ \;
    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    version=$(sed -n 's/^ *"version": *"\(.*\)",$/\1/p' $out/orca-plugin.json | head -1)
    if [ "$version" != "${source.version}" ]; then
      echo "orca-plugin.json says $version, source.json ${source.version}" >&2
      exit 1
    fi
    runHook postInstallCheck
  '';

  meta = {
    description = "Orca plugin that exports workspace and agent lifecycle events over OTLP";
    homepage = "https://github.com/flpdorea/orca-otel-exporter";
    license = lib.licenses.mit;
    platforms = lib.platforms.all;
  };
}
