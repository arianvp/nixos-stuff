# AWS's builder of Enclave Image Format files, which also prints the PCRs that
# the Nitro System measures for the image. Unreleased, as only the main branch
# builds images for Nitro Sandboxes, and without a lock file of its own.
{
  lib,
  rustPlatform,
  fetchFromGitHub,
  pkg-config,
  aws-lc,
  openssl,
}:
rustPlatform.buildRustPackage {
  pname = "eif_build";
  version = "0.4.0-unstable-2026-12-08";

  src = fetchFromGitHub {
    owner = "aws";
    repo = "aws-nitro-enclaves-image-format";
    rev = "c6ccc5c38488b31ecc9d27c43c0e7f97a08a3f70";
    hash = "sha256-lwG8TPeS2cFHcm5f5qlTw8NwWu5azmmi2yiGOUmhtt0=";
  };

  postPatch = ''
    cp ${./eif-build.Cargo.lock} Cargo.lock
  '';
  cargoLock.lockFile = ./eif-build.Cargo.lock;

  cargoBuildFlags = [
    "-p"
    "eif_build"
  ];
  cargoTestFlags = [
    "-p"
    "eif_build"
  ];

  nativeBuildInputs = [ pkg-config ];
  buildInputs = [
    aws-lc
    openssl
  ];

  meta = {
    description = "Build Enclave Image Format files and print their PCRs";
    homepage = "https://github.com/aws/aws-nitro-enclaves-image-format";
    license = lib.licenses.asl20;
    mainProgram = "eif_build";
  };
}
