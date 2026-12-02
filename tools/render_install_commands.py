"""Generate and verify public install commands from committed installer bytes."""

import argparse
from hashlib import sha256
import json
from pathlib import Path
import re
import subprocess
import tomllib

ROOT = Path(__file__).resolve().parents[1]
START = "<!-- install commands: begin -->"
END = "<!-- install commands: end -->"
REPOSITORY = "portdive/pd-releases"
ASSETS = {
    "portdive-pd-linux-amd64.sha256", "portdive-pd-linux-amd64.tar.gz",
    "portdive-pd-linux-arm64.sha256", "portdive-pd-linux-arm64.tar.gz",
    "portdive-pd-macos-universal.pkg", "portdive-pd-windows-x86_64.zip",
}
WINDOWS_MARKER = b"# PortDive pd Windows installer"


def committed_file(ref, path):
    return subprocess.check_output(["git", "show", f"{ref}:{path}"], cwd=ROOT)


def asset_manifest():
    data = json.loads((ROOT / "artifact-provenance.json").read_bytes())
    if (set(data) != {"schema", "distribution", "tag", "assets"}
            or data["schema"] != "portdive.release-assets/v1" or data["distribution"] != REPOSITORY
            or not re.fullmatch(r"pd-v[0-9]+\.[0-9]+\.[0-9]+(?:[-.][A-Za-z0-9.-]+)?", data["tag"])):
        raise ValueError("invalid public asset manifest")
    recorded = {}
    for asset in data["assets"]:
        if (set(asset) != {"name", "bytes", "sha256"} or asset["name"] in recorded
                or type(asset["bytes"]) is not int or asset["bytes"] <= 0
                or not re.fullmatch(r"[a-f0-9]{64}", asset["sha256"])):
            raise ValueError("invalid public asset record")
        recorded[asset["name"]] = asset["sha256"]
    if set(recorded) != ASSETS:
        raise ValueError("public asset list differs from the release inventory")
    sums = "".join(f"{digest}  {name}\n" for name, digest in sorted(recorded.items()))
    if (ROOT / f"SHA256SUMS-{data['tag']}").read_bytes() != sums.encode("ascii"):
        raise ValueError("official checksums differ from the asset manifest")
    return data["tag"], recorded


def public_commands(raw, hashes):
    posix = (
        "(umask 077; pd_tmp=$(mktemp -d) || exit 1; trap 'rm -rf \"$pd_tmp\"' 0; "
        "unset GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN; "
        "curl --disable --fail --silent --show-error --location --proto '=https' --proto-redir '=https' "
        f"--tlsv1.2 --output \"$pd_tmp/install.sh\" '{raw}/install.sh' || exit 1; "
        "if command -v sha256sum >/dev/null 2>&1; then pd_sum=$(sha256sum < \"$pd_tmp/install.sh\") || exit 1; "
        "else pd_sum=$(shasum -a 256 < \"$pd_tmp/install.sh\") || exit 1; fi; "
        f"test \"${{pd_sum%% *}}\" = '{hashes['posix']}' || "
        "{ printf '%s\\n' 'portdive installer checksum mismatch.' >&2; exit 1; }; "
        "sh \"$pd_tmp/install.sh\" --public)"
    )
    windows = (
        "& { $PSDefaultParameterValues = @{}; $pdInstaller = [IO.Path]::GetTempFileName(); try { "
        f"Invoke-WebRequest -Uri '{raw}/install.ps1' -Method Get -UseBasicParsing -MaximumRedirection 0 "
        "-OutFile $pdInstaller -ErrorAction Stop; "
        f"if ((Get-FileHash -LiteralPath $pdInstaller -Algorithm SHA256 -ErrorAction Stop).Hash -ine '{hashes['windows']}') "
        "{ throw 'portdive installer checksum mismatch.' }; "
        "& ([ScriptBlock]::Create([IO.File]::ReadAllText($pdInstaller))) -Public "
        "} finally { Remove-Item -LiteralPath $pdInstaller -Force -ErrorAction SilentlyContinue } }"
    )
    return {"posix": posix, "windows": windows}


def manifest_for(ref):
    if not re.fullmatch(r"[a-f0-9]{40}", ref):
        raise ValueError("installer_ref must be a full Git commit SHA")
    subprocess.run(["git", "merge-base", "--is-ancestor", ref, "HEAD"], cwd=ROOT, check=True)
    tag, assets = asset_manifest()
    posix = committed_file(ref, "install.sh")
    windows = committed_file(ref, "install.ps1")
    if not posix.startswith(b"#!/bin/sh\n") or windows.splitlines()[0:1] != [WINDOWS_MARKER]:
        raise ValueError("a pinned installer has an unexpected first line")
    for name, expected in assets.items():
        if name.endswith(".sha256"):
            continue
        installer = windows if name.endswith(".zip") else posix
        if not all(token.encode("ascii") in installer for token in (name, expected, tag)):
            raise ValueError(f"a pinned installer differs from the asset manifest for {name}")
    hashes = {"posix": sha256(posix).hexdigest(), "windows": sha256(windows).hexdigest()}
    return {"distribution": {"repo": REPOSITORY, "installer_ref": ref, "pd_tag": tag},
            "installer_sha256": hashes,
            "pd": public_commands(f"https://raw.githubusercontent.com/{REPOSITORY}/{ref}", hashes)}


def manifest_text(data):
    return "\n\n".join(f"[{section}]\n" + "\n".join(f"{key} = {json.dumps(value)}" for key, value in values.items())
                       for section, values in data.items()) + "\n"


def render(text, commands):
    if text.count(START) != 1 or text.count(END) != 1:
        raise ValueError("expected one install instructions block")
    before, rest = text.split(START)
    _, after = rest.split(END)
    posix_block = "\n\n### macOS, Linux and WSL 2\n\n```sh\n"
    windows_block = "\n\n### Windows PowerShell\n\n```powershell\n"
    fence = "\n```"
    return (before + START + posix_block + commands["posix"] + fence
            + windows_block + commands["windows"] + fence + "\n\n" + END + after)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument("--check", action="store_true")
    action.add_argument("--pin", metavar="COMMIT")
    options = parser.parse_args()
    manifest = ROOT / "bootstrap.toml"
    readme = ROOT / "README.md"
    original = readme.read_text(encoding="utf-8")
    if options.check:
        with manifest.open("rb") as source:
            existing = tomllib.load(source)
        expected = manifest_for(existing["distribution"]["installer_ref"])
        if existing != expected or original != render(original, expected["pd"]):
            raise SystemExit("Install commands or hashes differ from the pinned installers")
    else:
        expected = manifest_for(options.pin)
        manifest.write_text(manifest_text(expected), encoding="utf-8")
        readme.write_text(render(original, expected["pd"]), encoding="utf-8")


if __name__ == "__main__":
    main()
