# The Linux kernel that Nitro Sandbox parents and guests run: a stable release
# with AWS's Nitro Enclaves extension on top. Parents need the extension's
# sandbox support in the Nitro Enclaves driver to launch sandboxes. Guests need
# its virtio device memory buffers (DMB) and paravirtual clock to run in
# confidential mode.
#
# AWS doesn't publish the extension as a patch series; it ships in Amazon
# Linux 2023's kernel6.18 package. Its source RPM carries it as a patch, and a
# later fix to it, on top of a stable release. Later stable releases break the
# patch, so the release is the RPM's rather than nixpkgs' 6.18.
{
  runCommand,
  fetchurl,
  buildPackages,
}:
let
  version = "6.18.65";
  srpm = fetchurl {
    url = "https://cdn.amazonlinux.com/al2023/blobstore/19eb158edf543536a18bc92ec736268d79a849c8dea5273554e21678dbefcb4b/kernel6.18-${version}-133.195.amzn2023.src.rpm";
    hash = "sha256-GesVjt9UNTahi8kuxzYmjXmoScjepSc1VOIWeNvvy0s=";
  };
  extract =
    name: file:
    runCommand "${name}.patch" { nativeBuildInputs = [ buildPackages.libarchive ]; } ''
      bsdtar -xOf ${srpm} ${file} > $out
    '';
in
{
  inherit version;
  src = fetchurl {
    url = "mirror://kernel/linux/kernel/v6.x/linux-${version}.tar.xz";
    hash = "sha256-ySYG+VbwncULWg4q+ehnY/zietoWR96X+NGsjPyVgB0=";
  };
  kernelPatches = [
    {
      name = "nitro-enclaves-extension";
      patch = extract "nitro-enclaves-extension" "0143-nitro_enclaves-Amazon-Nitro-Enclaves-extension-port-.patch";
    }
    {
      name = "nitro-enclaves-reserve-pool-for-enclaves-only";
      patch = extract "nitro-enclaves-reserve-pool-for-enclaves-only" "0193-Revert-nitro_enclaves-Reserve-the-CMA-pool-without-t.patch";
    }
  ];
}
