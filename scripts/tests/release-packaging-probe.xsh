##! Offline packaging probe for a previously built, independently verified native FX binary.
##! Run with the admitted Buildlib modules and this repository's scripts on XSH_MODULE_PATH.

use release_packaging
use targets

proc stage(root: Path, binary: Path) -> Result[Unit, Error] {
  fp"{root}/bin".mkdir(parents: true)?
  let _ = fs.copy_file(binary, fp"{root}/bin/fx")?
  fp"{root}/bin/fx".chmod(0o755)?
  fp"{root}/LICENSE".write("fixture license")?
  fp"{root}/THIRD_PARTY_NOTICES.md".write("fixture notice")?
  Ok()
}

proc proof(binary: Path) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let work = scratch.host_path()?
  let host = targets.native_target()?.triple
  let wrong = if host == "aarch64-unknown-linux-musl" { "x86_64-unknown-linux-musl" } else { "aarch64-unknown-linux-musl" }
  let left = fp"{work}/left"
  let right = fp"{work}/right"
  stage(left, binary)?
  stage(right, binary)?
  let stem = f"fx-fixture-{host}"
  let a = release_packaging.pack(left, fp"{work}/a.tar.xz", host, stem)?
  let b = release_packaging.pack(right, fp"{work}/b.tar.xz", host, stem)?
  let digest = hash.sha256(a)?.hex()
  if digest != hash.sha256(b)?.hex() { fail "repeated archive bytes differ" }
  let members = [entry.path.display() for entry in archive.list(a, .Tar)? |> collect()]
  if members != [f"{stem}/", f"{stem}/LICENSE", f"{stem}/THIRD_PARTY_NOTICES.md", f"{stem}/bin/", f"{stem}/bin/fx"] {
    fail f"unexpected consumer archive inventory: {members.join(separator: ", ")}"
  }
  let unpacked = fp"{work}/unpacked"
  archive.extract(a, unpacked, .Tar)?
  let restored = fp"{unpacked}/{stem}/bin/fx"
  if hash.sha256(restored)?.hex() != hash.sha256(binary)?.hex() { fail "restored binary differs" }
  let wrong_archive = fp"{work}/wrong.tar.xz"
  match release_packaging.pack(left, wrong_archive, wrong, stem) {
    Ok(_) => { fail "wrong target was admitted" }
    Err(_) => {}
  }
  if wrong_archive.exists()? { fail "wrong target created an archive" }
  print f"native {host}: identical archives {digest}, exact member and binary round trip; wrong target refused"
  Ok()
}

proc compiler(lock: Path) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let selected = release_packaging.install_compiler(lock, scratch.host_path()?)?
  print f"compiler {selected.host} {selected.asset_name} {selected.asset_sha256} {selected.binary_sha256}"
  Ok()
}

if args.len() != 2 { eprint "usage: release-packaging-probe.xsh pack|compiler FILE"; exit 2 }
let result = match args[0] {
  "pack" => proof(Path(args[1]))
  "compiler" => compiler(Path(args[1]))
  else => { eprint "expected pack or compiler"; exit 2 }
}
match result {
  Ok(_) => exit 0
  Err(failure) => { eprint $failure.message; exit 1 }
}
