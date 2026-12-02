"""Render or verify the README install block from the release distribution manifest."""
import argparse
from pathlib import Path
import tomllib

ROOT = Path(__file__).resolve().parents[1]
START = "<!-- install commands: begin -->"
END = "<!-- install commands: end -->"


def render(text, commands):
    if text.count(START) != 1 or text.count(END) != 1:
        raise ValueError("expected one install instructions block")
    before, rest = text.split(START)
    _, after = rest.split(END)
    return (before + START + "\n\nmacOS, Linux and WSL 2\n\n```sh\n" + commands["posix"]
            + "\n```\n\nWindows PowerShell\n\n```powershell\n" + commands["windows"]
            + "\n```\n\n" + END + after)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    with (ROOT / "bootstrap.toml").open("rb") as source:
        manifest = tomllib.load(source)
    readme = ROOT / "README.md"
    original = readme.read_text(encoding="utf-8")
    rendered = render(original, manifest["pd"])
    if args.check:
        if original != rendered:
            raise SystemExit("Install commands differ from bootstrap.toml")
    elif original != rendered:
        readme.write_text(rendered, encoding="utf-8")
