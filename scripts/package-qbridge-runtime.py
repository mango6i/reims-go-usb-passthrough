#!/usr/bin/env python3
"""Package a local Reims QBridge runtime and the sources of its rebuilt components."""

import argparse
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import tarfile
import tempfile
import zipfile


USB_PATCHES = (
    ("qemu-xhci-segmented-transfer-ring.patch", "vendor/qemu"),
    ("qbridge-windows-transport.patch", "qbridge"),
)


def sha256(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def files_under(root):
    return sorted(path for path in root.rglob("*") if path.is_file())


def add_sources(bundle, args):
    if args.reims_release_source:
        bundle.add(args.reims_release_source, f"src/{args.reims_release_source.name}")
    else:
        qemu = args.qemu_source
        tracked = subprocess.check_output(["git", "-C", qemu, "ls-files", "-z"]).split(b"\0")
        entries = {Path(name.decode("utf-8")) for name in tracked if name}
        entries.add(Path("hw/usb/dev-usbip.c"))
        for relative in sorted(entries):
            source = qemu / relative
            if source.is_file() or source.is_symlink():
                bundle.add(source, "qemu/" + relative.as_posix(), recursive=False)
    for source in files_under(args.qbridge_source):
        relative = source.relative_to(args.qbridge_source)
        if ".git" not in relative.parts:
            bundle.add(source, "qbridge/" + relative.as_posix(), recursive=False)


def package(args):
    base_manifest = args.base / "manifest.json"
    manifest = json.loads(base_manifest.read_text(encoding="utf-8-sig"))
    base_id = manifest["commit"]
    if not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", args.release_id) or args.release_id == base_id:
        raise ValueError("Use a new runtime ID")
    input_dirs = [args.base, args.runtime, args.qemu_source, args.qbridge_source]
    if args.reims_release_source:
        input_dirs.append(args.reims_release_source)
    if any(args.output.resolve().is_relative_to(source.resolve()) for source in input_dirs):
        raise ValueError("Output must be outside the input trees")
    for name, expected in manifest["sha256"].items():
        if sha256(args.base / name) != expected.lower():
            raise ValueError(f"Base runtime file failed its SHA-256 check: {name}")
    # Never treat the official Wire 2 sub-runtime as a third-party USB build.
    # Reims-Go v0.3.0 verifies this bundle only for stock runtime identities.
    if base_id == "c3f4008":
        if (sha256(base_manifest) != "e2f810d010926d574fdf7392f2f2879543f43340ea25bf633a0c5cc8a247f1cd"
                or args.release_id != "c3f4008-usb1" or not args.reims_release_source):
            raise ValueError("Expected the pinned c3f4008 runtime and candidate ID")
    required_files = [
        args.runtime / "bin/qemu-system-x86_64.exe",
        args.runtime / "bin/libqbridge.dll",
        args.qemu_source / "hw/usb/dev-usbip.c",
        args.qbridge_source / "src/client.cpp",
    ]
    if args.reims_release_source:
        required_files.extend((
            args.reims_release_source / "README.md",
            args.runtime / "bin/reims-vgpu-compile.exe",
        ))
        if base_id == "c3f4008":
            required_files.extend((
                args.base / "qemu/bin/libfdt-1.dll",
                args.base / "qemu/bin/libusbredirparser-1.dll",
                args.base / "licenses/msys2/dtc/GPL",
            ))
        else:
            required_files.extend((
                args.runtime / "bin/libfdt-1.dll",
                args.runtime / "licenses/MSYS2-dtc-GPL.txt",
                args.runtime / "licenses/MSYS2-dtc-package.txt",
            ))
    else:
        required_files.append(args.runtime / "bin/share/kvmvapic.bin")
    for required in required_files:
        if not required.is_file():
            raise FileNotFoundError(required)

    output = args.output.absolute()
    if output.exists() or output.is_symlink():
        raise FileExistsError(output)
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent, prefix=f".{output.name}-") as workspace:
        work = Path(workspace) / "release"
        work.mkdir()
        archive_name = package_contents(args, work, manifest, base_manifest)
        work.rename(output)
    print(output / archive_name)


def package_contents(args, output, manifest, base_manifest):
    bundle_name = f"reims-runtime-win-x64-{args.release_id}"
    source_name = f"reims-runtime-src-{args.release_id}.tar.gz"
    stage = output / bundle_name
    candidate = manifest["commit"] == "c3f4008"
    if candidate:
        def omit_wire2(folder, names):
            return {"wire2"} if Path(folder) == args.base / "compat" else set()

        shutil.copytree(args.base, stage, ignore=omit_wire2)
        manifest["capabilities"].remove("bundled-wire2-rollback-v1")
        manifest["compatibility"].pop("wire2")
        if not manifest["compatibility"]:
            del manifest["compatibility"]
    else:
        shutil.copytree(args.base, stage)
    shutil.copytree(args.runtime / "bin", stage / "qemu/bin", dirs_exist_ok=True)
    if args.reims_release_source:
        if candidate:
            dtc_notice = "libfdt-1.dll and its license are unchanged from the official base.\n\n"
        else:
            shutil.copytree(args.runtime / "licenses", stage / "licenses", dirs_exist_ok=True)
            dtc_notice = ("The added libfdt-1.dll comes from the MSYS2 CLANG64 dtc package. "
                          "See licenses/MSYS2-dtc-package.txt and licenses/MSYS2-dtc-GPL.txt.\n\n")
        with (stage / "NOTICE.md").open("a", encoding="utf-8") as notice:
            notice.write(
                "\n## Local QBridge USB runtime\n\n"
                + dtc_notice
                + "This build is for local use. The QBridge adapter declares MIT. "
                "The license for redistribution of the whole QBridge library is unverified.\n"
            )
    else:
        shutil.copytree(args.runtime / "share", stage / "qemu/share", dirs_exist_ok=True)

    project = Path(__file__).resolve().parents[1]
    patches = [(project / "patches" / name, target) for name, target in USB_PATCHES]
    if args.reims_release_source:
        patches.append((
            args.qbridge_source / "qemu/patches/0001-hw-usb-build-usb-ip-when-qbridge-is-installed.patch",
            "vendor/qemu",
        ))
    (stage / "patches").mkdir(exist_ok=True)
    for source, target in patches:
        shutil.copy2(source, stage / "patches" / source.name)
        manifest.setdefault("patches", []).append({"name": source.name, "target": target, "sha256": sha256(source)})

    source_path = output / source_name
    with tarfile.open(source_path, "w:gz", compresslevel=3) as bundle:
        add_sources(bundle, args)
        for path in files_under(stage / "patches"):
            bundle.add(path, "patches/" + path.name, recursive=False)
        bundle.add(base_manifest, "base-runtime-manifest.json", recursive=False)
        if candidate:
            build_script = "build-usb-runtime.sh"
            for path in ("docs/usb-runtime.md", "scripts/unpack-usb-runtime.py"):
                bundle.add(project / path, path, recursive=False)
        elif args.reims_release_source:
            build_script = "build-usb-runtime-2df30ff.sh"
        else:
            build_script = "build-qbridge-runtime.sh"
        bundle.add(Path(__file__), "scripts/package-qbridge-runtime.py", recursive=False)
        bundle.add(project / "scripts" / build_script, f"scripts/{build_script}", recursive=False)
        for path in ("docs/build.md", "LICENSE", "NOTICE.md"):
            bundle.add(project / path, path, recursive=False)

    manifest.update(
        name=bundle_name,
        commit=args.release_id,
        channel="community",
        origin="third-party",
        license="See bundled and upstream component license notices",
        source_package=source_name,
        qbridge_commit=args.qbridge_commit,
        base_runtime=manifest["commit"],
        suspend_compat_id=args.release_id,
        built_at=datetime.now(timezone.utc).isoformat(),
    )
    manifest.pop("symbols_package", None)
    paths = [path for path in files_under(stage) if path != stage / "manifest.json"]
    manifest["file_count"] = len(paths) + 1
    manifest["dll_count"] = sum(path.suffix.lower() == ".dll" for path in paths)
    manifest["sha256"] = {
        path.relative_to(stage).as_posix(): sha256(path)
        for path in paths
        if path.suffix.lower() in {".exe", ".dll"}
    }
    content_bytes = sum(path.stat().st_size for path in paths)
    manifest["raw_bytes"] = content_bytes
    manifest_path = stage / "manifest.json"
    while True:
        raw = (json.dumps(manifest, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
        total_bytes = content_bytes + len(raw)
        if total_bytes == manifest["raw_bytes"]:
            break
        manifest["raw_bytes"] = total_bytes
    manifest_path.write_bytes(raw)

    archive = output / (bundle_name + ".zip")
    with zipfile.ZipFile(archive, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=3) as bundle:
        for path in files_under(stage):
            bundle.write(path, path.relative_to(output).as_posix())
    (output / "SHA256SUMS.txt").write_text(
        f"{sha256(archive)}  {archive.name}\n{sha256(source_path)}  {source_path.name}\n",
        encoding="utf-8",
    )
    return archive.name


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", type=Path, required=True, help="Unchanged base runtime directory")
    parser.add_argument("--runtime", type=Path, required=True, help="Tested QEMU runtime or its rebuilt overlay")
    parser.add_argument("--qemu-source", type=Path, required=True, help="Patched QEMU source checkout")
    parser.add_argument("--qbridge-source", type=Path, required=True, help="Patched QBridge source tree")
    parser.add_argument("--reims-release-source", type=Path, help="Patched complete Reims release source tree")
    parser.add_argument("--qbridge-commit", required=True, help="Upstream revision of the QBridge source tree")
    parser.add_argument("--release-id", required=True)
    parser.add_argument("--output", type=Path, required=True, help="New output directory under a Reims data root")
    package(parser.parse_args())


if __name__ == "__main__":
    main()
