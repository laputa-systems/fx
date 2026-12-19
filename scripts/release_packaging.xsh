##! Artifact validation and assembly for the FX immutable release.

use elf_file
use macho_file
use release_assets
use targets
use tool_cache
use tool_install

## The verified compiler and the immutable host archive that supplied it.
export type Compiler = {path: Path, host: Str, asset_name: Str, asset_sha256: Str, binary_sha256: Str}

proc fetch_zig(url: Str, size: Int, dest: Path) -> Result[Unit, Error] {
  let offline = env.get_or("FX_RELEASE_ZIG_ARCHIVE", "")?
  if offline == "" { return tool_install.fetch_release(url, size, dest) }
  let source = Path(offline)
  if fs.stat(source)?.size != size { fail "Zig archive size differs from the locked host asset" }
  let _ = fs.copy_file(source, dest)?
  Ok()
}

## Build only with a freshly installed archive whose host target, size and digest Buildlib checked.
## Neither PATH nor a same-version pre-existing binary is authority for release provenance.
export proc install_compiler(lock: Path, cache: Path) -> Result[Compiler, Error] {
  let host = targets.native_target()?.triple
  let asset = tool_cache.installation_asset(lock, "zig", host)?
  let bin = tool_install.install(lock, "zig", cache, host, fetch_zig)?
  let executable = fp"{bin}/zig"
  Ok(Compiler(path: executable, host:, asset_name: asset.name, asset_sha256: asset.sha256,
              binary_sha256: hash.sha256(executable)?.hex()))
}

## Reject a target label that cannot be supported by the binary format and actual linkage.
export proc verify_target(binary: Path, triple: Str) -> Result[Unit, Error] {
  let target = targets.target_for_triple(triple)?
  match target.platform {
    targets.LinuxMusl(details) => {
      let header = elf_file.read_header(binary)?
      let info = elf_file.inspect(binary)?
      if header.machine != details.elf_machine or !(info.kind in ["executable", "pie-executable"]) or info.interpreter != null or info.dependencies.len() != 0 {
        fail f"{binary}: expected static Linux ELF for {triple}"
      }
    }
    targets.MacOS => {
      let info = macho_file.inspect(binary)?
      if !info.is_64 or info.arch != "arm64" or info.kind != "execute" or info.platform != "macos" {
        fail f"{binary}: expected arm64 macOS executable for {triple}"
      }
    }
  }
  Ok()
}

## Verify the staged executable before creating the normalized Buildlib archive.
export proc pack(stage: Path, archive_path: Path, triple: Str, stem: Str) -> Result[Path, Error] {
  verify_target(fp"{stage}/bin/fx", triple)?
  release_assets.create_archive(stage, archive_path, 0, stem)
}
