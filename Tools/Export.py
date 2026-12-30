"""Build a local, reproducible source archive from explicitly reviewed paths."""
from hashlib import sha256
from pathlib import Path
import posixpath
import re
import tempfile
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo

ROOT = Path(__file__).resolve().parents[1]
NAME = "Agent Corner Source"
MANIFEST = ROOT / "Tools/SourceFiles.txt"


def check_links(files):
    for name, data in files.items():
        if not name.endswith(".md"):
            continue
        for link in re.findall(r"\]\(([^)]+)\)", data.decode()):
            if link.startswith(("https://", "http://")):
                continue
            path, _, anchor = link.partition("#")
            target = posixpath.normpath(posixpath.join(posixpath.dirname(name), path)) if path else name
            if target not in files:
                raise SystemExit(f"Missing source export link in {name}: {link}")
            if anchor:
                headings = re.findall(r"^#+ (.+)$", files[target].decode(), re.MULTILINE)
                if anchor not in [re.sub(r"[^\w -]", "", h.lower()).replace(" ", "-") for h in headings]:
                    raise SystemExit(f"Missing source export heading in {name}: {link}")


def main():
    files = {}
    for name in MANIFEST.read_text().splitlines():
        path = ROOT / name
        if (not name or name in files or path.resolve() != path or
                ROOT not in path.parents or path.relative_to(ROOT).as_posix() != name or not path.is_file()):
            raise SystemExit(f"Invalid, duplicate, linked or missing source file: {name}")
        files[name] = path.read_bytes()
        if str(Path.home()).encode() + b"/" in files[name]:
            raise SystemExit(f"Local home path in {name}")
    check_links(files)
    destination = ROOT / "Build" / (NAME + ".zip")
    destination.parent.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=destination.parent) as tmp:
        archive = Path(tmp) / destination.name
        with ZipFile(archive, "w") as output:
            for path, data in sorted(files.items()):
                # Fresh headers omit local timestamps, extended attributes and paths.
                output.writestr(ZipInfo(f"{NAME}/{path}"), data, compress_type=ZIP_DEFLATED)
        with ZipFile(archive) as source:
            if source.testzip() or len(source.namelist()) != len(files):
                raise SystemExit("Source archive failed verification")
        archive.replace(destination)
    print(f"Verified {len(files)} files and local documentation links in Build/{destination.name}")
    print(f"Source SHA-256 {sha256(destination.read_bytes()).hexdigest()}")


if __name__ == "__main__":
    main()
