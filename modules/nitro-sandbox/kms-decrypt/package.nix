{
  lib,
  rustPlatform,
  pkg-config,
  aws-lc,
  openssl,
}:
rustPlatform.buildRustPackage {
  pname = "nitro-sandbox-kms-decrypt";
  version = "0.1.0";

  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./Cargo.toml
      ./Cargo.lock
      ./src
    ];
  };

  cargoLock.lockFile = ./Cargo.lock;

  nativeBuildInputs = [ pkg-config ];
  buildInputs = [
    aws-lc
    openssl
  ];

  meta.mainProgram = "nitro-sandbox-kms-decrypt";
}
