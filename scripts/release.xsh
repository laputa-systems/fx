##! Build the immutable fleet release artifact set for the three supported targets.

use release_assets
use release_packaging

type Target = {triple: Str, zig_target: Str, cpu: Str}
type Captured = {code: Int, out: Str, err: Str}

const PRODUCT = "fx"
const OPTIMIZE = "ReleaseSafe"
const UPSTREAM_REPOSITORY = "vercel-labs/fx"
const UPSTREAM_BASE = "ac9f0e85b6c0cfce9530242dcc0ffeb6e9332190"
# Advance only after the corresponding upstream range has been dispositioned and qualified.
const UPSTREAM_REVIEWED = UPSTREAM_BASE

const TARGETS = [
  Target(triple: "aarch64-apple-darwin", zig_target: "aarch64-macos.27.0", cpu: "apple_m1"),
  Target(triple: "aarch64-unknown-linux-musl", zig_target: "aarch64-linux-musl", cpu: "baseline+aes+sha2"),
  Target(triple: "x86_64-unknown-linux-musl", zig_target: "x86_64-linux-musl", cpu: "x86_64_v3+adx+aes+pclmul"),
]

proc capture(cwd: Path, argv: List[Str], overlay: Map[Str]) -> Result[Captured, Error] {
  let res = cd (cwd) { env (overlay) { run.capture --text @argv }? }?
  Ok(Captured(code: res.status.shell_code()?, out: res.stdout, err: res.stderr))
}

proc checked(cwd: Path, argv: List[Str], overlay: Map[Str]) -> Result[Str, Error] {
  let res = capture(cwd, argv, overlay)?
  if res.code != 0 {
    fail f"{argv[0]} exited {res.code}: {res.err.trim()}"
  }
  Ok(res.out)
}

proc git(root: Path, words: List[Str]) -> Result[Str, Error] {
  checked(root, ["git", "-C", root.display()] + words, {})
}

proc json_text(value: Any, keys: List[Any], what: Str) -> Result[Str, Error] {
  let found = json.get(value, keys)?
  match found.require(Str) {
    Ok(text) => Ok(text)
    Err(_) => fail f"{what} is not a string"
  }
}

proc run_ok(cwd: Path, argv: List[Str], overlay: Map[Str]) -> Result[Unit, Error] {
  let _ = checked(cwd, argv, overlay)?
  Ok()
}

proc digest(file: Path) -> Result[Str, Error] {
  Ok(hash.sha256(file)?.hex())
}

proc file_size(file: Path) -> Result[Int, Error] {
  let info = fs.stat(file)?
  Ok(info.size)
}

proc build_target(root: Path, out: Path, work: Path, target: Target, version: Str, source: Str, sources_lock: Str, compiler_path: Path, compiler: Map[Any], buildlib: Map[Any]) -> Result[Unit, Error] {
  let stem = f"{PRODUCT}-{version}-{target.triple}"
  let archive_name = f"{stem}.tar.xz"
  let manifest_name = f"{stem}.manifest.json"
  let tmp = fp"{work}/tmp-{target.triple}"
  let cache = fp"{work}/cache-{target.triple}"
  let global = fp"{work}/global-cache"
  let prefix = fp"{work}/prefix-{target.triple}"
  tmp.mkdir(parents: true)?
  let flags = [
    f"-Doptimize={OPTIMIZE}",
    f"-Dtarget={target.zig_target}",
    f"-Dcpu={target.cpu}",
  ]
  let argv = [compiler_path.display(), "build"] + flags + [
    "--prefix", prefix.display(),
    "--cache-dir", cache.display(),
  ]
  let overlay: Map[Str] = {TMPDIR: tmp.display(), FX_SOUND: "0", ZIG_GLOBAL_CACHE_DIR: global.display()}
  print f"building {target.triple} ({target.zig_target}, {target.cpu})"
  let built = capture(root, argv, overlay)?
  if built.code != 0 {
    fail f"zig build failed for {target.triple} (exit {built.code}): {built.err.trim()}\n{built.out.trim()}"
  }
  let binary = fp"{prefix}/bin/fx"
  if !binary.exists()? {
    fail f"build produced no {binary.display()}"
  }
  let binary_sha = digest(binary)?
  let binary_size = file_size(binary)?

  let stage_parent = fp"{work}/stage"
  let stage = fp"{stage_parent}/{stem}"
  let bin_dir = fp"{stage}/bin"
  bin_dir.mkdir(parents: true)?
  run_ok(stage_parent, ["cp", "-f", binary.display(), fp"{bin_dir}/fx".display()], {})?
  run_ok(stage_parent, ["cp", "-f", fp"{root}/LICENSE".display(), fp"{stage}/LICENSE".display()], {})?
  run_ok(stage_parent, ["cp", "-f", fp"{root}/THIRD_PARTY_NOTICES.md".display(), fp"{stage}/THIRD_PARTY_NOTICES.md".display()], {})?
  run_ok(stage_parent, ["chmod", "755", stage.display(), bin_dir.display(), fp"{bin_dir}/fx".display()], {})?
  run_ok(stage_parent, ["chmod", "644", fp"{stage}/LICENSE".display(), fp"{stage}/THIRD_PARTY_NOTICES.md".display()], {})?
  let archive_out = fp"{out}/{archive_name}"
  let _ = release_packaging.pack(stage, archive_out, target.triple, stem)?

  let archive_sha = digest(archive_out)?
  let archive_size = file_size(archive_out)?

  var build: Map[Any] = {}
  build["optimize"] = OPTIMIZE
  build["target"] = target.zig_target
  build["cpu"] = target.cpu
  build["flags"] = flags

  var archive_meta: Map[Any] = {}
  archive_meta["format"] = "tar.xz"
  archive_meta["tar_format"] = "ustar"
  archive_meta["prefix"] = stem
  archive_meta["members"] = ["LICENSE", "THIRD_PARTY_NOTICES.md", "bin/fx"]
  archive_meta["mtime_epoch"] = 0
  archive_meta["ordering"] = "sorted relative paths"
  archive_meta["ownership"] = "uid 0, gid 0, empty names"
  archive_meta["compression"] = "Buildlib native xz level 6"
  archive_meta["deterministic"] = true

  var upstream: Map[Any] = {}
  upstream["repository"] = UPSTREAM_REPOSITORY
  upstream["base_revision"] = UPSTREAM_BASE
  upstream["reviewed_revision"] = UPSTREAM_REVIEWED

  var source_map: Map[Any] = {}
  source_map["repository"] = "laputa-systems/fx"
  source_map["revision"] = source
  source_map["upstream_base"] = UPSTREAM_BASE
  source_map["dirty"] = false

  var manifest: Map[Any] = {}
  manifest["schema_version"] = 1
  manifest["product"] = PRODUCT
  manifest["version"] = version
  manifest["target"] = target.triple
  manifest["source_revision"] = source
  manifest["sources_lock_sha256"] = sources_lock
  manifest["sha256"] = archive_sha
  manifest["size"] = archive_size
  manifest["binary_sha256"] = binary_sha
  manifest["binary_size"] = binary_size
  manifest["build_dirty"] = false
  manifest["build"] = build
  manifest["compiler"] = compiler
  manifest["buildlib"] = buildlib
  manifest["source"] = source_map
  manifest["upstream"] = upstream
  manifest["archive"] = archive_meta
  let manifest_path = fp"{out}/{manifest_name}"
  manifest_path.write(json.encode(manifest, pretty: true)? + "\n")?
  print f"packed {archive_name} {archive_size} bytes {archive_sha}"
  Ok()
}

proc release(root: Path, out: Path, buildlib_revision: Str, buildlib_digest: Str, xsh_revision: Str) -> Result[Unit, Error] {
  let dirty = git(root, ["status", "--porcelain", "--untracked-files=no"])?
  if dirty.trim() != "" {
    fail "release requires a clean tracked worktree; commit changes first"
  }
  let source = git(root, ["rev-parse", "HEAD"])?.trim()
  if source.byte_len() != 40 {
    fail f"source revision is not a full commit SHA: {source}"
  }
  if out.exists()? {
    fail f"output directory already exists: {out.display()}"
  }
  let version_text = fp"{root}/src/version.zig".read_text()?
  var version = ""
  for line in version_text.lines() {
    let trimmed = line.trim()
    if trimmed.starts_with("pub const version") {
      let first = trimmed.find("\"") ?? -1
      if first >= 0 {
        let rest = trimmed[first + 1..]
        let last = rest.find("\"") ?? -1
        if last >= 0 { version = rest[0..last] }
      }
    }
  }
  if version == "" {
    fail "cannot read version from src/version.zig"
  }
  let work_parent = fp"{root}/.work/tmp"
  work_parent.mkdir(parents: true)?
  let scratch = fs.tempdir_in(work_parent)?
  defer { let _ = scratch.close() }
  let work = scratch.host_path()?
  let lock_path = fp"{root}/.github/tools.lock.json"
  let lock = json.read(lock_path)?
  let lock_version = json_text(lock, ["tools", "zig", "version"], "tools.lock zig version")?
  let lock_repository = json_text(lock, ["tools", "zig", "repository"], "tools.lock zig repository")?
  let lock_tag = json_text(lock, ["tools", "zig", "tag"], "tools.lock zig tag")?
  let selected = release_packaging.install_compiler(lock_path, fp"{work}/tools")?
  let zig_version_file = fp"{root}/.zig-version".read_text()?.trim()
  let zig_version = checked(root, [selected.path.display(), "version"], {})?.trim()
  if zig_version != lock_version or zig_version != zig_version_file {
    fail f"zig version mismatch: binary {zig_version}, lock {lock_version}, .zig-version {zig_version_file}"
  }
  let sources_lock = digest(fp"{root}/sources.lock.json")?
  var compiler: Map[Any] = {}
  compiler["product"] = "zig"
  compiler["version"] = lock_version
  compiler["repository"] = lock_repository
  compiler["release_tag"] = lock_tag
  compiler["host_target"] = selected.host
  compiler["asset_name"] = selected.asset_name
  compiler["asset_sha256"] = selected.asset_sha256
  compiler["binary_sha256"] = selected.binary_sha256
  let buildlib: Map[Any] = {revision: buildlib_revision, archive_sha256: buildlib_digest, xsh_revision: xsh_revision}

  print f"source {source} version {version} zig {zig_version} {selected.binary_sha256}"
  out.mkdir(parents: true)?
  for target in TARGETS {
    build_target(root, out, work, target, version, source, sources_lock, selected.path, compiler, buildlib)?
  }

  let sums_path = release_assets.write_sha256sums(out)?
  release_assets.verify_sha256sums(out)?
  print f"wrote {sums_path.display()}"
  Ok()
}

proc entry() -> Int {
  if args.len() != 5 {
    eprint "internal release entry; run make release to verify the Buildlib inputs"
    return 2
  }
  let root = match Path(args[0]).resolve() {
    Ok(value) => value
    Err(problem) => {
      eprint (problem.message)
      return 2
    }
  }
  let out = Path(args[1])
  match release(root, out, args[2], args[3], args[4]) {
    Ok(_) => 0
    Err(problem) => {
      eprint ("release: " + problem.message)
      1
    }
  }
}

exit entry()
