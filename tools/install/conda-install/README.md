# DINA-IMAS 3.4.0 Installer

## Requirements

- Ubuntu 24.04 or 22.04 on x86-64. At least 8 GB of RAM is recommended.
- Internet access to GitHub, conda-forge, and PyPI. The installer downloads Miniconda from Anaconda when it cannot find an existing Conda installation.
- Bash, `curl`, `tar`, and `sha256sum` on the target host.

## Install

Extract the package and keep `install_assets/` next to the installer. Run from the extracted package directory.

```bash
bash ./install_dina_imas.sh --check
bash ./install_dina_imas.sh --jobs 4
```

The preflight checks host commands and package files. The installer builds DINA-IMAS and runs an installation self-test. The default Conda environment is `dina-imas-env-new`, the source checkout is `$HOME/DINA-IMAS`, and the build logs are in `$HOME/dina-imas-build/logs/`.

For a side-by-side installation, specify a new environment name and separate source and build directories with `--env-name`, `--dina-root`, and `--build-root`. Run `bash ./install_dina_imas.sh --help` for all options.

## Activate and verify

If the installer bootstrapped Miniconda, load it with `source "$HOME/miniconda3/etc/profile.d/conda.sh"`. For an existing Conda installation, use its usual activation setup.

```bash
conda activate dina-imas-env-new
bash ./install_assets/selftest/check_install.sh
```

Use the selected environment name if you changed it. The self-test checks dependency versions and actor imports, then uses a temporary database to check Python and Fortran access to MDSplus IDS data.

The installer and the self-test run without `ITER_MD.zip`. Running an ITER case requires separately prepared case inputs.
