"""Unpack a digest-verified release stream into a fresh directory, without creating links."""
from pathlib import Path
import shutil
import sys
import tarfile


def unpack(root, stream):
    root = root.resolve()
    if any(root.iterdir()):
        raise ValueError("Expected an empty directory")
    links = []
    with tarfile.open(fileobj=stream, mode="r|") as archive:
        for entry in archive:
            # No Windows symlink privilege or MSYS symlink emulation needed.
            if entry.issym():
                dest = (root / entry.name).resolve()
                target = (dest.parent / entry.linkname).resolve()
                if not dest.is_relative_to(root) or not target.is_relative_to(root):
                    raise ValueError(f"Unsafe archive link: {entry.name}")
                if entry.name.endswith(("/vendor/qemu/.claude/skills", "/vendor/qemu/.gemini/skills")):
                    continue  # Dangling editor links in the upstream source archive.
                links.append((dest, target))
            elif entry.isfile() or entry.isdir():
                archive.extract(entry, root, filter="data")
            else:
                raise ValueError(f"Unexpected archive entry: {entry.name}")
    for dest, target in links:
        if dest.exists() or not target.exists() or dest.is_relative_to(target):
            raise ValueError(f"Invalid archive link: {dest}")
        dest.parent.mkdir(parents=True, exist_ok=True)
        if target.is_dir():
            shutil.copytree(target, dest)
        else:
            shutil.copy2(target, dest)


if __name__ == "__main__":
    unpack(Path(sys.argv[1]), sys.stdin.buffer)
