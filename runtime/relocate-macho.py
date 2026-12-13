"""Relocate and validate the native binaries in the Open Window runtime."""
import argparse
from pathlib import Path
import subprocess

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("runtime", type=Path)
parser.add_argument("--rewrite", action="store_true")
args = parser.parse_args()
root = args.runtime.resolve(strict=True)


# MH_MAGIC_64 and MH_MAGIC (little-endian), FAT_MAGIC and FAT_MAGIC_64 (big-endian).
MACHO_MAGICS = (b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf")
FORBIDDEN_FRAGMENTS = ("/opt/homebrew", "/usr/local", "/.build/")


def is_macho(path):
    with path.open("rb") as handle:
        return handle.read(4) in MACHO_MAGICS


def output(tool, *arguments):
    return subprocess.check_output((f"/usr/bin/{tool}", *arguments), text=True)


def libraries(binary):
    return [line.strip().split(" (", 1)[0]
            for line in output("otool", "-L", binary).splitlines()[1:]]


def run_paths(binary):
    lines = output("otool", "-l", binary).splitlines()
    return [lines[i + 2].strip().removeprefix("path ").split(" (offset ", 1)[0]
            for i, line in enumerate(lines) if line.strip() == "cmd LC_RPATH"]


def local_path(binary, path):
    return Path(path.replace("@loader_path", str(binary.parent))
                    .replace("@executable_path", str(root / "bin"))).resolve()


def has_forbidden(value):
    return any(fragment in value for fragment in FORBIDDEN_FRAGMENTS) or str(root) in value


files = list(root.rglob("*"))
for path in files:
    if path.is_symlink() and (path.readlink().is_absolute() or
                              not path.resolve(strict=True).is_relative_to(root)):
        parser.error(f"{path} links outside the runtime")

wine_unix = root / "lib/wine/x86_64-unix"
binaries = sorted(path for path in files if path.is_file() and not path.is_symlink() and is_macho(path))
for binary in binaries:
    if output("lipo", "-archs", binary).strip() != "x86_64":
        parser.error(f"Expected a thin x86_64 Mach-O: {binary}")
    identity = output("otool", "-D", binary).splitlines()[1:]
    paths = run_paths(binary)
    if args.rewrite:
        edits = []
        if identity and binary.parent == root / "lib":
            edits.extend(("-id", f"@rpath/{binary.name}"))
        for dependency in libraries(binary):
            if dependency.startswith(("/System/Library/", "/usr/lib/", "@")) or dependency in identity:
                continue
            name = Path(dependency).name
            if (root / "lib" / name).is_file():
                edits.extend(("-change", dependency, f"@rpath/{name}"))
        if binary.parent == root / "lib" and "@loader_path" not in paths:
            edits.extend(("-add_rpath", "@loader_path"))
        if binary.parent == wine_unix and "@loader_path/../.." not in paths:
            edits.extend(("-add_rpath", "@loader_path/../.."))
        if binary.name == "winemetal.so" and "@loader_path/../../../wine/x86_64-unix" not in paths:
            edits.extend(("-add_rpath", "@loader_path/../../../wine/x86_64-unix"))
        if edits:
            output("install_name_tool", *edits, binary)
        # Drop the debug map, which names build-tree object files and sources.
        output("strip", "-S", binary)
        output("codesign", "--force", "--sign", "-", binary)
        identity = output("otool", "-D", binary).splitlines()[1:]
        paths = run_paths(binary)
    for item in identity:
        if has_forbidden(item):
            parser.error(f"{binary} has a forbidden install name: {item}")
    for path in paths:
        if has_forbidden(path) or not path.startswith(("@loader_path", "@executable_path")) or not local_path(binary, path).is_relative_to(root):
            parser.error(f"{binary} has an external run path: {path}")
    for dependency in libraries(binary):
        if has_forbidden(dependency):
            parser.error(f"{binary} links to a forbidden path: {dependency}")
        if dependency in identity or dependency.startswith(("/System/Library/", "/usr/lib/")):
            continue
        if dependency.startswith("@rpath/"):
            name = dependency.removeprefix("@rpath/")
            resolved = any((local_path(binary, path) / name).is_file() for path in paths)
        elif dependency.startswith(("@loader_path/", "@executable_path/")):
            resolved = local_path(binary, dependency).is_file()
        else:
            resolved = False
        if not resolved:
            parser.error(f"{binary} has an unresolved or external link: {dependency}")

regular = [path for path in files if path.is_file() and not path.is_symlink()]
for path in regular:
    data = path.read_bytes()
    if b"/.build/" in data or str(root).encode() in data:
        parser.error(f"{path} embeds a build-tree path")

print(f"Verified architecture and load paths for {len(binaries)} Mach-O files "
      f"and build-path freedom for {len(regular)} files")
