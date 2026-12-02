# portdive CLI releases

This repository distributes the `pd` command-line client for portdive. The install commands pin `pd-v0.16.1-alpha.3`.

## Install

Use the command for your platform. GitHub serves the installer anonymously from a pinned commit. The command checks the installer’s SHA-256 before running it. The installer then checks the downloaded release asset against its published SHA-256.

<!-- install commands: begin -->

### macOS, Linux and WSL 2

```sh
(umask 077; pd_tmp=$(mktemp -d) || exit 1; trap 'rm -rf "$pd_tmp"' 0; unset GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN; curl --disable --fail --silent --show-error --location --proto '=https' --proto-redir '=https' --tlsv1.2 --output "$pd_tmp/install.sh" 'https://raw.githubusercontent.com/portdive/pd-releases/2817f7e140a0b17321464f67ff48b7d3d35896ae/install.sh' || exit 1; if command -v sha256sum >/dev/null 2>&1; then pd_sum=$(sha256sum < "$pd_tmp/install.sh") || exit 1; else pd_sum=$(shasum -a 256 < "$pd_tmp/install.sh") || exit 1; fi; test "${pd_sum%% *}" = 'ca64d8c1d728ce7fcf9bcbb9e757bd4a33cf16a284fe7c4dff4f9624d904aba8' || { printf '%s\n' 'portdive installer checksum mismatch.' >&2; exit 1; }; sh "$pd_tmp/install.sh" --public)
```

### Windows PowerShell

```powershell
& { $PSDefaultParameterValues = @{}; $pdInstaller = [IO.Path]::GetTempFileName(); try { Invoke-WebRequest -Uri 'https://raw.githubusercontent.com/portdive/pd-releases/2817f7e140a0b17321464f67ff48b7d3d35896ae/install.ps1' -Method Get -UseBasicParsing -MaximumRedirection 0 -OutFile $pdInstaller -ErrorAction Stop; if ((Get-FileHash -LiteralPath $pdInstaller -Algorithm SHA256 -ErrorAction Stop).Hash -ine 'bf41f7d6e05df42356388ca154b26739bdaed93b8c431ee7c18f581391088d56') { throw 'portdive installer checksum mismatch.' }; & ([ScriptBlock]::Create([IO.File]::ReadAllText($pdInstaller))) -Public } finally { Remove-Item -LiteralPath $pdInstaller -Force -ErrorAction SilentlyContinue } }
```

<!-- install commands: end -->

- **macOS** uses the universal Developer ID package. The installer checks the package signature and the signed executable. The default destination is `~/.local/bin`.
- **Linux** supports amd64 and arm64 with glibc 2.34 or later. The default destination is `~/.local/bin`. Use the Linux instructions inside WSL 2 for applications that run inside WSL.
- **Windows** supports x86-64. The installer places `pd.exe` under `%LOCALAPPDATA%\PortDive\bin` and updates your user PATH. Open a new terminal for shells that already had an older PATH.

## Sign in to portdive

Run these commands in the same operating environment as the application that will use `pd`. Complete browser sign-in when prompted.

```sh
pd --version
pd auth login
pd --json whoami
```

## Verify a download

The [release asset manifest](artifact-provenance.json) lists every asset name, byte count and SHA-256. The [release checksums](SHA256SUMS-pd-v0.16.1-alpha.3) use standard `sha256sum` format. To verify the binary download without installing it, run the pinned installer with `--public --verify-only` on macOS, Linux or WSL 2, or with `-Public -VerifyOnly` in Windows PowerShell.

[bootstrap.toml](bootstrap.toml) records the pinned commit, both installer digests and the exact installation commands.

## Maintain the release mirror

Review changes to the default branch and require passing installer checks. Restrict creation of `pd-v*` tags to release maintainers and protect those tags from updates and deletion. [GitHub branch and tag rulesets](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/creating-rulesets-for-a-repository)

Keep immutable releases enabled. Attach and verify all reviewed assets before publishing. GitHub locks the assets and associated tag after publication. [GitHub immutable releases](https://docs.github.com/en/code-security/concepts/supply-chain-security/immutable-releases)

For a new version, verify the assets and update the manifest, checksums and installer pins. Commit those changes before running `python3 tools/render_install_commands.py --pin FULL_INSTALLER_COMMIT` to update the bootstrap and this README.
