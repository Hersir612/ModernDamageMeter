"""Reproducible release files, built exclusively from the tracked addon tree."""
import hashlib
import re
import sys
import zipfile
from pathlib import Path
from xml.etree import ElementTree as ET

RUS = "Scripts/Locales/rus.lua"
DESC = "AddonDesc.(UIAddon).xdb"


def formats(version):
    return [
        (f"ModernDamageMeter-{version}.zip", "ModernDamageMeter/", "cp1251"),
        (f"ModernDamageMeter-{version}-utf8.zip", "ModernDamageMeter/", "utf8"),
        ("ModernDamageMeter.pak", "Mods/Addons/ModernDamageMeter/", "cp1251"),
    ]


def build(root, out, tag):
    if not re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", tag):
        raise ValueError("Invalid version")
    version = tag[1:]
    files = {p.relative_to(root).as_posix(): p.read_bytes()
             for folder in ("Scripts", "Widgets") for p in (root / folder).rglob("*") if p.is_file()}
    files[DESC] = (root / DESC).read_bytes()
    core = "Scripts/classes/Core.lua"
    for path, marker in ((DESC, b"<Version>0.1.0-dev</Version>"),
                         (DESC, b"<version>0.1.0-dev</version>"),
                         (core, b'MDM.VERSION = "0.1.0-dev"')):
        if files[path].count(marker) != 1:
            raise ValueError("Unexpected version marker")
        files[path] = files[path].replace(marker, marker.replace(b"0.1.0-dev", version.encode()))
    for item in ET.fromstring(files[DESC]).findall("ScriptFileRefs/Item"):
        if item.attrib["href"] not in files:
            raise ValueError("Missing script " + item.attrib["href"])
    desc = ET.fromstring(files[DESC])
    if not (desc.findtext("Version") == desc.findtext("userAddonInfo/version") == version
            and f'MDM.VERSION = "{version}"'.encode() in files[core]):
        raise ValueError("Source version does not match tag")
    out.mkdir(parents=True, exist_ok=True)
    sums = {}
    for filename, prefix, encoding in formats(version):
        archive = out / filename
        data = dict(files)
        data[RUS] = files[RUS].decode("utf8").encode(encoding)
        data["addon-manifest.json"] = (root / "addon-manifest.json").read_bytes()
        with zipfile.ZipFile(archive, "w") as z:
            for path, content in sorted(data.items()):
                z.writestr(zipfile.ZipInfo(prefix + path), content)
        with zipfile.ZipFile(archive) as z:
            if z.namelist() != [prefix + k for k in sorted(data)] or any(
                z.read(prefix + k) != v for k, v in data.items()
            ):
                raise ValueError("Archive mismatch")
        sums[filename] = hashlib.sha256(archive.read_bytes()).hexdigest()
    (out / "SHA256SUMS").write_text("".join(f"{h}  {n}\n" for n,h in sums.items()))
    return sums


if __name__ == "__main__":
    build(Path.cwd(), Path("dist"), sys.argv[1])
