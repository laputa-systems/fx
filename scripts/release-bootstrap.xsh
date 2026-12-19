##! Admit the pinned Buildlib module archive before loading release code.
##! Use make release XSH=/path/to/the/owned/runtime.
##! For offline use, set FX_RELEASE_BUILDLIB_ARCHIVE and FX_RELEASE_ZIG_ARCHIVE to the locked archives.
##! Both paths are optional and are verified exactly like downloads.

const BUILDLIB_REVISION = "650b363d7f552be7bf69be02bdcee3785b8a6bdf"
const BUILDLIB_SIZE = 228771
const BUILDLIB_SHA256 = "781064b98def0cd75ca85c17456fe8e70282a30723b327a32e9b759b0224bea2"

# Match the runtime pin shipped by the selected Buildlib producer.
const XSH_REVISION = "a9b1734fa817c90c79a9cfc93c350408751c9e1e"
type RuntimeAsset = {size: Int, sha256: Str}

proc admit_runtime(command: Str) -> Result[Path, Error] {
  let native = system.uname()?
  let asset = match f"{native.sysname}:{native.machine}" {
    "Linux:x86_64" => RuntimeAsset(size: 31692504, sha256: "81363e00226064c606fdf2102ee7f04b588f59b70668a6192ea6594cb75cabd0")
    "Linux:aarch64" => RuntimeAsset(size: 26198192, sha256: "9c78c658af7f64b10cbbb6e0c0f975bc47d44d7db6017fffb81a105eabf1e130")
    "Darwin:arm64" => RuntimeAsset(size: 22869792, sha256: "e0808e88ca9383eb6ea8c630cac423e16dda62294929f72209fd9260b1f535a7")
    else => { fail "unsupported release host" }
  }
  let executable = Path(command).resolve()?
  if fs.stat(executable)?.size != asset.size or hash.sha256(executable)?.hex() != asset.sha256 {
    fail f"release requires the owned Buildlib XSH runtime at {XSH_REVISION}; set XSH to its verified binary"
  }
  Ok(executable)
}

proc stage_buildlib(destination: Path) -> Result[Unit, Error] {
  let offline = env.get_or("FX_RELEASE_BUILDLIB_ARCHIVE", "")?
  if offline != "" {
    let source = Path(offline)
    if fs.stat(source)?.size != BUILDLIB_SIZE { fail "Buildlib module archive size mismatch" }
    let _ = fs.copy_file(source, destination)?
  } else {
    let url = f"https://github.com/laputa-systems/buildlib/releases/download/release-{BUILDLIB_REVISION}/buildlib-xsh.zip"
    let _ = net.download({url: url, dest: destination, max_body_bytes: BUILDLIB_SIZE,
                          fail_status: true, timeout: 120s,
                          headers: [{name: "User-Agent", value: "laputa-fx-release"}]})?
  }
  if fs.stat(destination)?.size != BUILDLIB_SIZE { fail "Buildlib module archive size mismatch" }
  if hash.sha256(destination)?.hex() != BUILDLIB_SHA256 { fail "Buildlib module archive SHA-256 mismatch" }
  Ok()
}

proc launch(root: Path, output: Path, xsh: Str) -> Result[Int, Error] {
  let runtime = admit_runtime(xsh)?
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let stage = scratch.host_path()?
  let archive_path = fp"{stage}/buildlib-xsh.zip"
  stage_buildlib(archive_path)?
  let modules = fp"{stage}/modules"
  modules.mkdir()?
  archive.extract(archive_path, modules, .Zip)?
  let command = [runtime.display(), fp"{root}/scripts/release.xsh".display(), "--", root.display(), output.display(),
                 BUILDLIB_REVISION, BUILDLIB_SHA256, XSH_REVISION]
  env ({XSH_MODULE_PATH: modules.display()}) { run @command }?
  Ok(0)
}

proc entry() -> Int {
  if args.len() != 3 {
    eprint "usage: release-bootstrap.xsh REPO_ROOT OUT_DIR XSH"
    return 2
  }
  let result = launch(Path(args[0]), Path(args[1]), args[2])
  match result {
    Ok(code) => code
    Err(failure) => {
      eprint f"release bootstrap: {failure.message}"
      1
    }
  }
}

exit entry()
