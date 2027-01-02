{
  lib,
  rustPlatform,
  fetchFromGitHub,
  protobuf,
  pkg-config,
  aws-lc,
  makeBinaryWrapper,
  git,
  procps,
  sqlite,
}:
rustPlatform.buildRustPackage (finalAttrs: {
  pname = "jj-server";
  version = "0.1.0-unstable-2026-12-28";

  src = fetchFromGitHub {
    owner = "jj-vcs";
    repo = "jj-server";
    rev = "ce33daac6aa6bab76c9706d6bc55f4025cbb43e6";
    hash = "sha256-VIlMrnoyASmPBanmiD5recvDMctMV42HPcCSEMx5bQ8=";
  };

  cargoHash = "sha256-EqEoZMjZaqroPXlrO9sgxjUiOci87V1oeLTC1sinqTI=";

  # SPIRE signs JWT-SVIDs with ES384 by default.
  patches = [ ./accept-es384-jwts.patch ];

  cargoBuildFlags = [
    "--package=jj-server"
    "--package=jj-server-daemon"
    "--package=cli"
  ];

  nativeBuildInputs = [
    pkg-config
    makeBinaryWrapper
  ];
  buildInputs = [
    aws-lc
    sqlite
  ];

  # Otherwise common/build.rs falls back to protoc-bin-vendored's prebuilt binary.
  env = {
    PROTOC = lib.getExe protobuf;
    JJ_SERVER_BUILD_COMMIT = finalAttrs.src.rev;
  };

  # import-git and export-git run git, and jj runs ps to tell whether the
  # daemon it started is still alive. Suffixed so a git on PATH wins.
  postInstall = ''
    wrapProgram $out/bin/jj --suffix PATH : ${
      lib.makeBinPath [
        git
        procps
      ]
    }
  '';

  # The test suites start servers and daemons as subprocesses and race them
  # against each other; the NixOS test covers the packaged binaries instead.
  doCheck = false;

  meta = {
    description = "Shared commit storage service for jj, with a jj CLI and caching daemon that use it";
    homepage = "https://github.com/jj-vcs/jj-server";
    license = lib.licenses.asl20;
    mainProgram = "jj-server";
    platforms = lib.platforms.unix;
  };
})
