#!/usr/bin/env python3
"""Export and verify YouTD2 release packages with Godot 4.3."""

import argparse
import configparser
import csv
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import stat
import subprocess
import sys
from tempfile import TemporaryDirectory
from zipfile import BadZipFile, ZIP_DEFLATED, ZipFile


EXPORTS = {
    "windows": "YouTD2.exe",
    "linux": "YouTD2.x86_64",
    "macos": "YouTD2.zip",
    "web": "index.html",
}
MACH_O = (b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf", b"\xcf\xfa\xed\xfe", b"\xfe\xed\xfa\xcf")
NATIVE_MAGIC = {"windows": (b"MZ",), "linux": (b"\x7fELF",), "macos": MACH_O}
WEB_MEDIA = ("loading_screen.png", "loading_screen.mp4")
WEB_REQUIRED = ("index.html", "index.js", "index.wasm", "index.side.wasm", "index.pck", "index.icon.png",
                "index.apple-touch-icon.png", "full-size.html", *WEB_MEDIA)
WEB_OPTIONAL = {"index.png", "index.audio.worklet.js", "index.audio.position.worklet.js",
                "index.worker.js"}
CLIENT_CONFIG = "assets/secrets/secrets.csv"
CLIENT_CONFIG_KEYS = {"socket.server_key", "ice.username", "ice.credential"}
INPUTS = (
    "project.godot",
    "export_presets.cfg",
    "assets/misc/icob_min.ico",
    "assets/misc/icob_min.png",
    "assets/misc/icob_ultra_wide.png",
    "assets/fonts/Friz Quadrata Std Medium.otf",
    CLIENT_CONFIG,
    "assets/secrets/badwords.csv",
    "assets/texts/texts.csv",
    "build/web/full-size.html",
    *(f"build/web/{name}" for name in WEB_MEDIA),
)


class PackageError(Exception):
    pass


def require_file(path, label, magic=()):
    if path.is_symlink() or not path.is_file() or path.stat().st_size == 0:
        raise PackageError(f"Missing or unsafe {label}")
    if magic:
        with path.open("rb") as stream:
            if not stream.read(4).startswith(magic):
                raise PackageError(f"Invalid file format for {label}")


def check_tree(root):
    if root.is_symlink() or not root.is_dir():
        raise PackageError(f"Missing or unsafe {root.name} directory")
    for path in root.rglob("*"):
        if path.is_symlink() or not (path.is_file() or path.is_dir()):
            raise PackageError(f"Unsafe entry in {root.name} directory")


def find_webrtc(project):
    descriptors = list((project / "webrtc").rglob("*.gdextension"))
    if len(descriptors) != 1:
        raise PackageError("Expected exactly one WebRTC GDExtension descriptor")
    config = configparser.ConfigParser(interpolation=None)
    config.read(descriptors[0], encoding="utf-8")
    if not config.has_section("libraries"):
        raise PackageError("WebRTC GDExtension descriptor has no libraries")
    libraries = {}
    for platform, magic in NATIVE_MAGIC.items():
        platform_tags = {"macos", "osx"} if platform == "macos" else {platform}
        candidates = set()
        for features, resource in config.items("libraries"):
            tags = set(features.split("."))
            if not tags & platform_tags or "release" not in tags:
                continue
            if platform != "macos" and tags & {"arm32", "arm64", "x86_32", "rv64"}:
                continue
            resource = resource.strip().strip('"')
            path = PurePosixPath(resource.removeprefix("res://"))
            if path.is_absolute() or ".." in path.parts or "\\" in resource or ":" in str(path):
                raise PackageError("Unsafe WebRTC library path in descriptor")
            root = project if resource.startswith("res://") else descriptors[0].parent
            source = root / path
            if not source.is_relative_to(project / "webrtc"):
                raise PackageError("Unsafe WebRTC library path in descriptor")
            packaged = PurePosixPath(source.name)
            if platform == "macos" and source.suffix == ".framework":
                require_file(source / "Resources/Info.plist", "macOS WebRTC framework metadata")
                source = source / (source.stem + ".dylib")
                packaged /= source.name
            require_file(source, f"{platform} WebRTC library", magic)
            candidates.add(packaged)
        if not candidates:
            raise PackageError(f"Missing {platform} release WebRTC library")
        libraries[platform] = candidates
    return libraries


def check_client_config(project):
    # This CSV ships inside the PCK, so allow only the game's three client settings.
    with (project / CLIENT_CONFIG).open(encoding="utf-8-sig", newline="") as stream:
        reader = csv.reader(stream, strict=True)
        # UtilsStatic.load_csv skips the first row. A headerless file loses
        # its first client setting when the game starts.
        header = next(reader, [])
        if [cell.strip().lower() for cell in header] != ["key", "value"]:
            raise PackageError("Invalid client configuration CSV header")
        rows = list(reader)
    if (len(rows) != len(CLIENT_CONFIG_KEYS)
            or any(len(row) != 2 or not row[1].strip() for row in rows)
            or {row[0] for row in rows} != CLIENT_CONFIG_KEYS):
        raise PackageError("Invalid client configuration CSV")


# Godot output can contain client configuration and private paths. Only report
# fixed diagnostic categories and locations in known Godot engine source files.
GODOT_ERROR = re.compile(rb"(?m)^\s*(?:SCRIPT )?ERROR:")
ERROR_CATEGORIES = {
    "windows-resource-editor": (b"rcedit", b"modify executable", b"modify resources", b"wine"),
    "export-template": (b"export template", b"export preset"),
    "invalid-version": (b"version number", b"version string"),
    "extension": (b"gdextension", b"native library", b"dynamic library", b"shared object"),
    "resource-load": (b"resource", b"texture", b"import"),
    "script": (b"parse error", b"script error", b"script"),
    "file-access": (b"cannot open", b"failed to open", b"can't open", b"not found",
                    b"does not exist", b"could not open", b"permission denied"),
    "packaging": (b"pck", b"zip", b"export", b"executable"),
}
ENGINE_SITES = (
    "editor/export/editor_export_platform.cpp", "editor/export/editor_export_platform.h",
    "editor/export/editor_export_platform_pc.cpp", "editor/export/editor_export_preset.cpp",
    "platform/windows/export/export_plugin.cpp", "platform/linuxbsd/export/export_plugin.cpp",
    "platform/macos/export/export_plugin.cpp", "platform/web/export/export_plugin.cpp",
    "drivers/unix/os_unix.cpp", "drivers/unix/file_access_unix.cpp",
    "drivers/unix/dir_access_unix.cpp", "platform/linuxbsd/os_linuxbsd.cpp",
    "core/io/resource_loader.cpp", "core/io/resource_format_binary.cpp",
    "core/io/resource.cpp", "core/io/file_access.cpp", "core/io/dir_access.cpp",
    "core/io/image.cpp", "core/extension/gdextension.cpp",
    "core/extension/gdextension_manager.cpp", "editor/editor_node.cpp",
    "editor/editor_file_system.cpp", "modules/gdscript/gdscript.cpp",
    "core/object/object.cpp", "core/variant/variant.cpp",
)
ENGINE_SITE = re.compile(
    rb"^\s*at:\s+[^\r\n]*\(("
    + b"|".join(re.escape(site.encode()) for site in ENGINE_SITES)
    + rb"):([0-9]{1,6})\)\s*$"
)


def tracked_diagnostic_paths(project):
    # Report only names already present in the checked-out repository. Never
    # report downloaded files, client settings, arbitrary log text or paths.
    try:
        raw = subprocess.check_output(["git", "ls-files", "-z"], cwd=project,
                                      stderr=subprocess.DEVNULL, timeout=10)
    except (OSError, subprocess.SubprocessError):
        return ()
    names = set()
    for path in raw.split(b"\0"):
        if not re.fullmatch(rb"[A-Za-z0-9_./ -]+", path) or b".." in path.split(b"/"):
            continue
        if (path.startswith((b"src/", b"tools/", b"addons/"))
                and path.endswith((b".gd", b".tscn", b".tres"))):
            names.add(path)
        elif (path.startswith(b"assets/") and path.endswith(b".import")
              and not path.startswith(b"assets/secrets/")):
            names.add(path.removesuffix(b".import"))
    return tuple(sorted(names))


def godot_error_summary(output, tracked_paths=()):
    counts = {}
    sites = set()
    resource_sites = set()
    error_types = set()
    # Match the longest checked-in name, with a boundary, then an optional
    # bounded source line number. The emitted path itself comes from git.
    resource_pattern = (re.compile(
        rb"res://(" + b"|".join(re.escape(path) for path in
                               sorted(tracked_paths, key=len, reverse=True))
        + rb")(?::([0-9]{1,6}))?(?=[\s\x22\x27(),;:]|$)"
    ) if tracked_paths else None)
    error_type_patterns = {
        "parse-error": b"parse error",
        "failed-script-load": b"failed to load script",
        "missing-resource": b"resource file not found",
        "failed-resource-load": b"failed loading resource",
        "unresolved-identifier": b"identifier",
        "missing-member": b"member",
        "no-loader": b"no loader found",
    }
    errors = 0
    after_error = False
    for line in output.splitlines():
        error_line = GODOT_ERROR.match(line)
        if (error_line or after_error) and resource_pattern:
            for match in resource_pattern.finditer(line):
                name = match[1].decode("ascii")
                resource_sites.add(name + (f":{int(match[2])}" if match[2] else ""))
        if error_line:
            errors += 1
            lower = line.lower()
            error_types.update(name for name, pattern in error_type_patterns.items()
                               if pattern in lower)
            category = next((name for name, patterns in ERROR_CATEGORIES.items()
                             if any(value in lower for value in patterns)), "unclassified")
            counts[category] = counts.get(category, 0) + 1
            after_error = True
        elif after_error:
            match = ENGINE_SITE.fullmatch(line)
            if match:
                sites.add(f"{match[1].decode()}:{int(match[2])}")
            after_error = False
    categories = ", ".join(f"{name}={count}" for name, count in sorted(counts.items())) or "none"
    locations = ", ".join(sorted(sites)[:8]) or "none"
    resources = ", ".join(sorted(resource_sites)[:12]) or "none"
    types = ", ".join(sorted(error_types)) or "none"
    return (f"errors={errors}; categories={categories}; engine sites={locations}; "
            f"error types={types}; tracked resource sites={resources}")


def run_godot(godot, project, stage, *arguments):
    env_keys = ("HOME", "USERPROFILE", "APPDATA", "LOCALAPPDATA", "XDG_DATA_HOME",
                "XDG_CONFIG_HOME", "XDG_CACHE_HOME", "PATH", "SYSTEMROOT", "TEMP", "TMPDIR",
                "LANG", "LC_ALL")
    env = {key: os.environ[key] for key in env_keys if key in os.environ}
    result = subprocess.run([str(godot), *arguments], cwd=project, env=env,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if result.returncode or GODOT_ERROR.search(result.stdout):
        diagnostic = godot_error_summary(result.stdout, tracked_diagnostic_paths(project))
        raise PackageError(f"Godot failed during {stage} (exit {result.returncode}; {diagnostic})")
    return result.stdout


def write_zip(destination, directory, paths):
    with ZipFile(destination, "w", ZIP_DEFLATED) as archive:
        for path in sorted(paths):
            archive.write(path, path.relative_to(directory).as_posix())


def verify_macos(archive_path, libraries):
    require_file(archive_path, "macOS export archive")
    with ZipFile(archive_path) as archive:
        entries = {}
        for entry in archive.infolist():
            name = entry.filename.rstrip("/")
            parts = PurePosixPath(name).parts
            mode = stat.S_IFMT(entry.external_attr >> 16)
            if (not parts or any(not part or part.startswith(".") for part in name.split("/"))
                    or "\\" in name or ":" in name or name.casefold() in entries
                    or mode not in (0, stat.S_IFREG, stat.S_IFDIR)):
                raise PackageError("Unsafe entry in macOS export archive")
            entries[name.casefold()] = entry
        apps = [
            PurePosixPath(entry.filename).parent.parent.parent
            for entry in entries.values()
            if re.fullmatch(r"[^/]+\.app/Contents/MacOS/[^/]+", entry.filename)
            and PurePosixPath(entry.filename).name
            == PurePosixPath(entry.filename).parts[0].removesuffix(".app")
        ]
        if len(apps) != 1:
            raise PackageError("Missing macOS game executable")
        app = apps[0]
        if any(not PurePosixPath(entry.filename).is_relative_to(app)
               and PurePosixPath(entry.filename) != app.with_suffix(".command")
               for entry in entries.values()):
            raise PackageError("Unexpected entry outside macOS app bundle")
        required = {
            app / "Contents/MacOS" / app.stem: MACH_O,
            app / "Contents/Resources" / (app.stem + ".pck"): (b"GDPC",),
            app / "Contents/Info.plist": (),
        }
        for library in libraries:
            required[app / "Contents/Frameworks" / library] = MACH_O
            if library.parent.suffix == ".framework":
                required[app / "Contents/Frameworks" / library.parent / "Resources/Info.plist"] = ()
        for path, magic in required.items():
            entry = entries.get(str(path).casefold())
            if entry is None or not entry.file_size:
                raise PackageError(f"Missing macOS package member {path.name}")
            with archive.open(entry) as stream:
                if magic and not stream.read(4).startswith(magic):
                    raise PackageError(f"Invalid macOS package member {path.name}")
        if archive.testzip():
            raise PackageError("Corrupt macOS export archive")


def package_desktop(platform, directory, destination, libraries):
    check_tree(directory)
    executable = directory / EXPORTS[platform]
    pack = directory / "YouTD2.pck"
    require_file(executable, f"{platform} game executable", NATIVE_MAGIC[platform])
    require_file(pack, f"{platform} game pack", (b"GDPC",))
    if platform == "linux" and not executable.stat().st_mode & stat.S_IXUSR:
        raise PackageError("Linux game executable is missing executable permission")
    paths = [executable, pack]
    for name in libraries:
        library = directory / name
        require_file(library, f"{platform} WebRTC export", NATIVE_MAGIC[platform])
        paths.append(library)
    write_zip(destination, directory, paths)


def package_web(project, directory, destination):
    check_tree(directory)
    for name in WEB_MEDIA:
        shutil.copyfile(project / "build" / "web" / name, directory / name)
    index = directory / "index.html"
    require_file(index, "Web index")
    require_file(directory / "index.wasm", "Web executable", (b"\0asm",))
    require_file(directory / "index.side.wasm", "Web extension runtime", (b"\0asm",))
    require_file(directory / "index.pck", "Web game pack", (b"GDPC",))
    html = index.read_text(encoding="utf-8")
    config_match = re.search(r"const GODOT_CONFIG = (\{[^\n]*\});", html)
    if not config_match or "loading_screen.mp4" not in html or "loading_screen.png" not in html:
        raise PackageError("Web export is missing the YouTD2 HTML shell")
    config = json.loads(config_match[1])
    config["fileSizes"] = {
        name: (directory / name).stat().st_size for name in ("index.pck", "index.wasm")
    }
    html = html[:config_match.start(1)] + json.dumps(config) + html[config_match.end(1):]
    index.write_text(html, encoding="utf-8")
    (directory / "full-size.html").write_text(html, encoding="utf-8")
    for name in WEB_REQUIRED:
        require_file(directory / name, f"Web export {name}")
    paths = [directory / name for name in WEB_REQUIRED]
    paths.extend(directory / name for name in WEB_OPTIONAL if (directory / name).is_file())
    write_zip(destination, directory, paths)


def export_preset(godot, project, platform, export):
    args = ("--headless", "--path", str(project))
    command = (*args, "--export-release", platform, str(export))
    if platform != "web":
        run_godot(godot, project, f"{platform} release export", *command)
        return

    # Godot 4.3 ignores GDExtension exclude_tags. Web has built-in WebRTC.
    ignore = project / "webrtc" / ".gdignore"
    with ignore.open("x", encoding="utf-8"):
        pass
    try:
        run_godot(godot, project, "Web asset import", *args, "--import")
        run_godot(godot, project, "Web release export", *command)
    finally:
        ignore.unlink()


def package_game(godot, project, output):
    if output.exists() or output.is_symlink():
        raise PackageError("Output path must be new")
    check_tree(project / "assets")
    check_tree(project / "webrtc")
    if (project / "webrtc" / ".gdignore").exists():
        raise PackageError("WebRTC directory must be visible to Godot")
    check_tree(project / "build" / "web")
    for name in INPUTS:
        require_file(project / name, name)
    check_client_config(project)
    libraries = find_webrtc(project)
    version = run_godot(godot, project, "version check", "--version")
    if not re.match(rb"^4\.3(?:\.\d+)?\.stable\b", version):
        raise PackageError("Godot 4.3 stable is required")
    try:
        run_godot(godot, project, "asset import", "--headless", "--path", str(project), "--import")
    except PackageError:
        # A fresh editor import can load scenes before their textures exist.
        run_godot(godot, project, "asset reimport", "--headless", "--path", str(project), "--import")

    output.parent.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory(prefix=".youtd2-package-", dir=output.parent) as staging:
        stage = Path(staging)
        archives = stage / "archives"
        archives.mkdir()
        for platform, filename in EXPORTS.items():
            directory = stage / platform
            directory.mkdir()
            export = directory / filename
            export_preset(godot, project, platform, export)
            destination = archives / f"{platform}.zip"
            if platform == "macos":
                verify_macos(export, libraries[platform])
                export.rename(destination)
            elif platform == "web":
                package_web(project, directory, destination)
            else:
                package_desktop(platform, directory, destination, libraries[platform])
        archives.rename(output)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    project = Path(__file__).resolve().parents[2]
    output = args.output.absolute()
    try:
        package_game(args.godot.resolve(), project, output)
    except (BadZipFile, PackageError, OSError, ValueError, configparser.Error, csv.Error) as error:
        message = str(error) if isinstance(error, PackageError) else type(error).__name__
        print(f"Packaging failed: {message}", file=sys.stderr)
        return 1
    print(f"Packaged Windows, Linux, macOS and Web into {output}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
