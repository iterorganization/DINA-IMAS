#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# 02_install_dina_imas.sh
#
# One-shot installer for DINA-IMAS 3.4.0 and its IMAS dependencies.
#   DD 3.42.2 / IMAS-Fortran 5.6.0 / IMAS-Core 5.7.3 / IMAS-Python 2.3.0
#   XMLlib 3.3.2 / iWrap 2.0.1 / MDSplus stable_release-7-132-0
#
# Target: Ubuntu 22.04 or 24.04, x86_64. 8 GB RAM recommended.
#
# Usage:
#   bash ./02_install_dina_imas.sh --check
#   bash ./02_install_dina_imas.sh --jobs 4
#
# Keep install_assets/ beside this script. See README.md for instructions.
# -----------------------------------------------------------------------------
set -Eeuo pipefail

DINA_TAG="3.4.0"
DD_VERSION="3.42.2"
IMAS_CORE_TAG="5.7.3"
IMAS_FORTRAN_TAG="5.6.0"
XMLLIB_TAG="3.3.2"
IMAS_PYTHON_VERSION="2.3.0"
IWrap_VERSION="2.0.1"
MDSPLUS_TAG="stable_release-7-132-0"
MDSPLUS_VERSION="7.132.0"
GCC_VERSION="13.2.0"
SCRIPT_REVISION="2026-12-07-fixed"

ENV_NAME="${DINA_ENV_NAME:-dina-imas-env-new}"
DINA_ROOT="${DINA_ROOT:-$HOME/DINA-IMAS}"
BUILD_ROOT="${DINA_BUILD_ROOT:-$HOME/dina-imas-build}"
JOBS="${DINA_JOBS:-$(nproc 2>/dev/null || echo 2)}"
USE_SYSTEM=0
SKIP_MDSPLUS=0
LOW_MEMORY=1
SKIP_SELF_TEST=0
CHECK_ONLY=0

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PATCH_DIR="${DINA_PATCH_DIR:-$SCRIPT_DIR/install_assets/patches}"
LOG_DIR="$BUILD_ROOT/logs"

c_reset=""; c_blue=""; c_green=""; c_yellow=""; c_red=""
if [ -t 1 ]; then
  c_reset=$'\033[0m'; c_blue=$'\033[1;34m'; c_green=$'\033[1;32m'
  c_yellow=$'\033[1;33m'; c_red=$'\033[1;31m'
fi
log()  { printf '%s[dina-install]%s %s\n' "$c_blue" "$c_reset" "$*"; }
ok()   { printf '%s[ ok ]%s %s\n' "$c_green" "$c_reset" "$*"; }
warn() { printf '%s[warn]%s %s\n' "$c_yellow" "$c_reset" "$*"; }
die()  { printf '%s[fail]%s %s\n' "$c_red" "$c_reset" "$*" >&2; exit 1; }

usage() {
  cat <<EOF
Install DINA-IMAS ${DINA_TAG} into a conda environment.
Script revision: ${SCRIPT_REVISION}

Options:
  --dina-root DIR       DINA-IMAS checkout (default: ${DINA_ROOT})
  --env-name NAME       conda environment (default: ${ENV_NAME})
  --jobs N              build jobs (default: ${JOBS})
  --build-root DIR      download/build directory (default: ${BUILD_ROOT})
  --use-system          use system gcc/gfortran 11-13 instead of conda toolchain
  --skip-mdsplus        reuse an existing MDSplus install in \$CONDA_PREFIX
  --no-low-memory       do not apply the 4 GB .bss workaround
  --skip-self-test      skip post-install checks
  --check               preflight only; do not create/install anything
  -h, --help            show this help

Environment variables:
  DINA_ENV_NAME, DINA_ROOT, DINA_BUILD_ROOT, DINA_JOBS, DINA_PATCH_DIR
  AL_BACKEND_UDA        ON/OFF (default OFF; uda-cpp is not on conda-forge)
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --dina-root) DINA_ROOT="$2"; shift 2 ;;
    --env-name) ENV_NAME="$2"; shift 2 ;;
    --jobs) JOBS="$2"; shift 2 ;;
    --build-root) BUILD_ROOT="$2"; shift 2 ;;
    --use-system) USE_SYSTEM=1; shift ;;
    --skip-mdsplus) SKIP_MDSPLUS=1; shift ;;
    --no-low-memory) LOW_MEMORY=0; shift ;;
    --skip-self-test) SKIP_SELF_TEST=1; shift ;;
    --check) CHECK_ONLY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option: $1 (try --help)" ;;
  esac
done

# ------------------------------- preflight ----------------------------------
[ "$(uname -s)" = "Linux" ] || die "Linux only"
[ "$(uname -m)" = "x86_64" ] || die "x86_64 Linux is required"

for cmd in curl tar sha256sum; do
  command -v "$cmd" >/dev/null 2>&1 || die "missing required command: $cmd"
done

[ -f "$PATCH_DIR/dina-imas-3.4.0-local.diff" ] || \
  die "missing patch: $PATCH_DIR/dina-imas-3.4.0-local.diff"
[ -f "$PATCH_DIR/imas_python_mdsplus_model.py" ] || \
  die "missing patch: $PATCH_DIR/imas_python_mdsplus_model.py"
SELF_TEST="$SCRIPT_DIR/install_assets/selftest/check_install.sh"
if [ "$SKIP_SELF_TEST" -eq 0 ]; then
  [ -r "$SELF_TEST" ] || die "missing self-test: $SELF_TEST"
fi
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || die "--jobs must be a positive integer"
[ -n "$ENV_NAME" ] && [ "$ENV_NAME" != base ] || die "select a dedicated Conda environment"

mem_gb=$(awk '/MemTotal/ {printf "%d", $2/1024/1024}' /proc/meminfo)
log "host: $(uname -a)"
log "CPUs: $(nproc 2>/dev/null || echo '?'), RAM: ${mem_gb} GB, jobs: ${JOBS}"
[ "$mem_gb" -ge 6 ] || warn "less than 6 GB RAM: the low-memory build is required"

if [ "$CHECK_ONLY" -eq 1 ]; then
  log "check mode: prerequisites and patch files look present"
  ok "preflight OK (nothing installed)"
  exit 0
fi

mkdir -p "$BUILD_ROOT" "$LOG_DIR"
BUILD_ROOT="$(cd "$BUILD_ROOT" && pwd)"
LOG_DIR="$BUILD_ROOT/logs"
trap 'die "command failed at line $LINENO: $BASH_COMMAND (logs: $LOG_DIR)"' ERR

# ----------------------------- conda bootstrap -------------------------------
find_conda() {
  if [ -x "${CONDA_EXE:-}" ]; then printf '%s\n' "$CONDA_EXE"; return; fi
  if type -P conda; then return; fi
  for c in "$HOME/miniconda3/bin/conda" "$HOME/anaconda3/bin/conda" "/opt/conda/bin/conda"; do
    [ -x "$c" ] && { echo "$c"; return 0; }
  done
  return 1
}

CONDA_BIN="$(find_conda || true)"
if [ -z "$CONDA_BIN" ]; then
  log "conda not found; installing Miniconda into $HOME/miniconda3"
  [ ! -e "$HOME/miniconda3" ] || die "existing Miniconda path has no executable conda"
  installer="$BUILD_ROOT/miniconda.sh"
  # Published archive and SHA-256: https://repo.anaconda.com/miniconda/
  curl -fL --retry 3 -o "$installer" \
    https://repo.anaconda.com/miniconda/Miniconda3-py311_23.5.2-0-Linux-x86_64.sh
  printf '%s  %s\n' 634d76df5e489c44ade4085552b97bebc786d49245ed1a830022b0b406de5817 "$installer" |
    sha256sum --check
  bash "$installer" -b -p "$HOME/miniconda3" >"$LOG_DIR/miniconda.log" 2>&1
  rm -f "$installer"
  CONDA_BIN="$HOME/miniconda3/bin/conda"
fi
CONDA_BASE="$("$CONDA_BIN" info --base)"
# shellcheck disable=SC1091
source "$CONDA_BASE/etc/profile.d/conda.sh"
ok "conda: $("$CONDA_BIN" --version) at $CONDA_BASE"

conda_run() { "$CONDA_BIN" "$@" --override-channels -c conda-forge --strict-channel-priority; }

# Conda's classic solver can take tens of minutes on conda-forge
# (or appear to hang) when several exact pins are requested.  Prefer libmamba.
if [ -z "${CONDA_SOLVER:-}" ] && "$CONDA_BIN" list -n base 2>/dev/null | grep conda-libmamba-solver >/dev/null; then
  export CONDA_SOLVER=libmamba
  log "using conda solver: libmamba"
fi

# --------------------------- conda environment -------------------------------
cc=gcc cxx=g++ fc=gfortran
compiler_packages=("gcc=$GCC_VERSION" "gxx=$GCC_VERSION" "gfortran=$GCC_VERSION")
if [ "$USE_SYSTEM" -eq 1 ]; then
  cc="$(type -P gcc)" && cxx="$(type -P g++)" && fc="$(type -P gfortran)" ||
    die "--use-system needs gcc, g++ and gfortran"
  compiler_packages=()
fi
new_env=0
if ! "$CONDA_BIN" env list | awk -v name="$ENV_NAME" '$1 == name {found=1} END {exit !found}'; then
  log "creating conda environment $ENV_NAME"
  new_env=1
  conda_run create -y -n "$ENV_NAME" \
    python=3.11 \
    "${compiler_packages[@]}" \
    cmake make pkg-config git autoconf automake libtool bison flex m4 \
    libxml2 hdf5 blitz numpy scipy matplotlib lxml openjdk=11 \
    >"$LOG_DIR/conda-create.log" 2>&1
else
  log "reusing conda environment $ENV_NAME"
fi

conda activate "$ENV_NAME"
state_dir="$CONDA_PREFIX/share/dina-imas"
if [ "$new_env" -eq 1 ]; then
  mkdir -p "$state_dir"
  printf '%s\n' "$DINA_TAG" >"$state_dir/installer-managed"
else
  [ -f "$state_dir/installer-managed" ] ||
    die "existing environment $ENV_NAME was not created by this installer; choose a new name"
fi
export CC="$cc" CXX="$cxx" FC="$fc"
ok "environment prefix: $CONDA_PREFIX"

conda_run install -y -n "$ENV_NAME" libxml2-devel libboost-devel=1.90.0 \
  rsync gperf \
  >"$LOG_DIR/conda-devel.log" 2>&1
# MDSplus jar packaging needs rsync and its bootstrap needs gperf.
for cmd in rsync gperf bison flex ar size strings "$CC" "$CXX" "$FC"; do
  command -v "$cmd" >/dev/null 2>&1 || die "missing build tool in the env: $cmd"
done
[ "$(python -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")')" = 3.11 ] ||
  die "$ENV_NAME needs Python 3.11"
if [ "$USE_SYSTEM" -eq 0 ]; then
  for compiler in "$CC" "$CXX" "$FC"; do
    [ "$("$compiler" -dumpfullversion)" = "$GCC_VERSION" ] ||
      die "$compiler must be $GCC_VERSION in $ENV_NAME"
  done
fi

python -m pip install --no-cache-dir \
  "imas-data-dictionary==${DD_VERSION}" \
  "imas-data-dictionaries==4.1.1" \
  "imas-python==${IMAS_PYTHON_VERSION}" \
  "imas-core==${IMAS_CORE_TAG}" \
  "iwrap==${IWrap_VERSION}" \
  "saxonche==13.1.1" \
  >"$LOG_DIR/pip.log" 2>&1
ok "Python access layer installed"

# ------------------------------ MDSplus --------------------------------------
MDSPLUS_PREFIX="$CONDA_PREFIX/mdsplus-7.132"
export MDSPLUS_DIR="$MDSPLUS_PREFIX"
export PATH="$CONDA_PREFIX/bin:$PATH"
# Conda-forge OpenJDK lives in $CONDA_PREFIX/lib/jvm. Pointing
# JAVA_HOME at $CONDA_PREFIX hides <jni.h> and silently disables the Java part.
if [ -d "$CONDA_PREFIX/lib/jvm/include" ]; then
  export JAVA_HOME="$CONDA_PREFIX/lib/jvm"
else
  export JAVA_HOME="$CONDA_PREFIX"
fi
# Use the Conda runtime paths while building MDSplus
# (libMdsShr.so links against conda libxml2, and mdsdcl needs readline headers).
export PKG_CONFIG_PATH="$CONDA_PREFIX/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
export LD_LIBRARY_PATH="$CONDA_PREFIX/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export CMAKE_PREFIX_PATH="$CONDA_PREFIX${CMAKE_PREFIX_PATH:+:$CMAKE_PREFIX_PATH}"
export CLASSPATH="$CONDA_PREFIX/share/java/jTraverser.jar${CLASSPATH:+:$CLASSPATH}"

if [ "$SKIP_MDSPLUS" -eq 1 ]; then
  [ -f "$MDSPLUS_PREFIX/lib/libMdsShr.so" ] ||
    die "--skip-mdsplus requires MDSplus in $MDSPLUS_PREFIX"
else
  if [ ! -x "$MDSPLUS_PREFIX/lib/libMdsShr.so" ]; then
    log "building MDSplus ${MDSPLUS_TAG} into $MDSPLUS_PREFIX"
    src="$BUILD_ROOT/mdsplus-${MDSPLUS_TAG}"
    if [ ! -d "$src" ]; then
      tarball="$BUILD_ROOT/mdsplus-${MDSPLUS_TAG}.tar.gz"
      curl -fL --retry 3 -o "$tarball" \
        "https://github.com/MDSplus/mdsplus/archive/refs/tags/${MDSPLUS_TAG}.tar.gz"
      tar -xzf "$tarball" -C "$BUILD_ROOT"
      src="$BUILD_ROOT/mdsplus-${MDSPLUS_TAG}"
      [ -d "$src" ] || src="$BUILD_ROOT/mdsplus-stable_release-7-132-0"
    fi
    [ -d "$src" ] || die "MDSplus source directory not found after download"
    (
      cd "$src"
      export PATH="$CONDA_PREFIX/bin:$PATH"
      export LD_LIBRARY_PATH="$CONDA_PREFIX/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
      export CPPFLAGS="-I$CONDA_PREFIX/include${CPPFLAGS:+ $CPPFLAGS}"
      export LDFLAGS="-L$CONDA_PREFIX/lib -Wl,-rpath,$CONDA_PREFIX/lib${LDFLAGS:+ $LDFLAGS}"

      # The GitHub source archive has configure.ac but no
      # ./configure (a release tarball would ship it).
      if [ ! -x ./configure ]; then
        ./bootstrap >"$LOG_DIR/mdsplus-bootstrap.log" 2>&1 || true
      fi
      [ -x ./configure ] || die "MDSplus ./configure was not generated by bootstrap"

      # The archive also omits the bison/flex/gperf products
      # (mdsdcl/cmdParse*.c, tdishr/TdiYacc.c, tdishr/TdiHash.c,
      #  treeshr/TreeFindNodeWild.c, ...).  The .l/.y files hard-code their
      # output paths, so they must be run from the source root.
      for lexer in */yylex/*.l; do
        [ -f "$lexer" ] || continue
        log "  flex  $lexer"
        flex "$lexer" || die "flex failed on $lexer"
      done
      for parser in */yylex/*.y; do
        [ -f "$parser" ] || continue
        log "  bison $parser"
        bison "$parser" || die "bison failed on $parser"
      done
      for generator in */yylex/*.gen; do
        [ -f "$generator" ] || continue
        log "  gperf $generator"
        bash "$generator" || die "generator failed on $generator"
      done

      ./configure --prefix="$MDSPLUS_PREFIX" \
        --with-jdk="$JAVA_HOME" --enable-java
      # Parallel MDSplus builds can race on library ordering
      # (cannot find -lTdiShr / undefined WildParse).  Build serially.
      make -j1
      make install
    ) >"$LOG_DIR/mdsplus-build.log" 2>&1
  else
    log "reusing MDSplus at $MDSPLUS_PREFIX"
  fi

  mkdir -p "$CONDA_PREFIX/share/java"
  for jar in jTraverser.jar mdsobjects.jar jScope.jar; do
    found="$(find "$MDSPLUS_PREFIX" "$BUILD_ROOT" -name "$jar" -print -quit 2>/dev/null || true)"
    [ -n "$found" ] || die "MDSplus Java component not found: $jar (see $LOG_DIR/mdsplus-build.log)"
    cp -f "$found" "$CONDA_PREFIX/share/java/$jar"
  done
  if [ ! -f "$MDSPLUS_PREFIX/lib/libJavaMds.so" ]; then
    found="$(find "$MDSPLUS_PREFIX" "$BUILD_ROOT" -name libJavaMds.so -print -quit 2>/dev/null || true)"
    [ -n "$found" ] && cp -f "$found" "$MDSPLUS_PREFIX/lib/libJavaMds.so" || \
      warn "libJavaMds.so not found; MDSplus Java may not work"
  fi
  ok "MDSplus ${MDSPLUS_VERSION} installed"
fi

export PKG_CONFIG_PATH="$CONDA_PREFIX/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
export LD_LIBRARY_PATH="$CONDA_PREFIX/lib:$MDSPLUS_PREFIX/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export CMAKE_PREFIX_PATH="$MDSPLUS_PREFIX:$CONDA_PREFIX${CMAKE_PREFIX_PATH:+:$CMAKE_PREFIX_PATH}"
export CLASSPATH="$CONDA_PREFIX/share/java/jTraverser.jar${CLASSPATH:+:$CLASSPATH}"

pkg_matches() {
  local pcdir
  [ "$(pkg-config --modversion "$1" 2>/dev/null)" = "$2" ] || return 1
  pcdir="$(pkg-config --variable=pcfiledir "$1" 2>/dev/null)" || return 1
  [ "$pcdir" -ef "$CONDA_PREFIX/lib/pkgconfig" ] ||
    [ "$pcdir" -ef "$CONDA_PREFIX/share/pkgconfig" ]
}

# --------------------------------- XMLlib ------------------------------------
if ! pkg_matches xmllib "$XMLLIB_TAG"; then
  log "building XMLlib ${XMLLIB_TAG}"
  src="$BUILD_ROOT/XMLlib-$XMLLIB_TAG"
  rm -rf "$src"
  git clone --depth 1 --branch "$XMLLIB_TAG" \
    https://github.com/iterorganization/XMLlib.git "$src" \
    >"$LOG_DIR/xmllib-clone.log" 2>&1
  ( cd "$src" && autoreconf -i && ./configure --prefix="$CONDA_PREFIX" && make -j"$JOBS" && make install ) \
    >"$LOG_DIR/xmllib-build.log" 2>&1
  ok "XMLlib installed"
else
  ok "XMLlib already available: $(pkg-config --modversion xmllib)"
fi

# -------------------------------- IMAS-Core ----------------------------------
if ! strings "$CONDA_PREFIX/lib/libal.so.$IMAS_CORE_TAG" 2>/dev/null | grep MDSplusBackend >/dev/null; then
  log "building IMAS-Core ${IMAS_CORE_TAG} with MDSplus + HDF5 backends"
  src="$BUILD_ROOT/IMAS-Core-$IMAS_CORE_TAG"
  rm -rf "$src"
  git clone --depth 1 --branch "$IMAS_CORE_TAG" \
    https://github.com/iterorganization/IMAS-Core.git "$src" \
    >"$LOG_DIR/imas-core-clone.log" 2>&1
  # UDA requires a separately installed uda-cpp. Default to HDF5 and MDSplus.
  cmake -S "$src" -B "$src/build" \
    -D CMAKE_INSTALL_PREFIX="$CONDA_PREFIX" \
    -D AL_BACKEND_HDF5=ON \
    -D AL_BACKEND_MDSPLUS=ON \
    -D AL_BUILD_MDSPLUS_MODELS=OFF \
    -D "AL_BACKEND_UDA=${AL_BACKEND_UDA:-OFF}" \
    -D AL_PYTHON_BINDINGS=OFF \
    -D AL_PLUGINS=OFF \
    -D CMAKE_BUILD_TYPE=Release \
    >"$LOG_DIR/imas-core-cmake.log" 2>&1
  cmake --build "$src/build" --parallel "$JOBS" --target al imas_print_version \
    >"$LOG_DIR/imas-core-build.log" 2>&1
  cmake --install "$src/build" >"$LOG_DIR/imas-core-install.log" 2>&1
  [ -f "$CONDA_PREFIX/lib/libal.so.$IMAS_CORE_TAG" ] || die "libal was not installed"
  ok "IMAS-Core installed"
else
  ok "libal with MDSplus backend already installed"
fi

# Replace the bundled library as part of installation, even if tests are skipped.
for library in "$CONDA_PREFIX"/lib/python3.11/site-packages/imas_core.libs/libal.so* \
               "$CONDA_PREFIX"/lib/python3.11/site-packages/imas_core.libs/libal-*.so*; do
  [ -f "$library" ] && [[ "$library" != *.orig ]] || continue
  if ! cmp -s "$library" "$CONDA_PREFIX/lib/libal.so.$IMAS_CORE_TAG"; then
    [ -f "$library.orig" ] || cp -p "$library" "$library.orig"
    cp -f "$CONDA_PREFIX/lib/libal.so.$IMAS_CORE_TAG" "$library"
    ok "replaced bundled libal: $library"
  fi
done

# ------------------------------- IMAS-Fortran --------------------------------
if ! pkg_matches al-fortran "$DD_VERSION-$IMAS_FORTRAN_TAG" ||
   ! pkg_matches "al-fortran-$DD_VERSION" "$IMAS_FORTRAN_TAG" ||
   [ ! -s "$CONDA_PREFIX/include/IDSDef.xml" ]; then
  log "building IMAS-Fortran ${IMAS_FORTRAN_TAG} for DD ${DD_VERSION}"
  src="$BUILD_ROOT/IMAS-Fortran-$IMAS_FORTRAN_TAG"
  rm -rf "$src"
  git clone --depth 1 --branch "$IMAS_FORTRAN_TAG" \
    https://github.com/iterorganization/IMAS-Fortran.git "$src" \
    >"$LOG_DIR/imas-fortran-clone.log" 2>&1
  cmake -S "$src" -B "$src/build" \
    -D CMAKE_INSTALL_PREFIX="$CONDA_PREFIX" \
    -D AL_DOWNLOAD_DEPENDENCIES=OFF \
    -D DD_VERSION="$DD_VERSION" \
    -D CMAKE_BUILD_TYPE=Release \
    -D AL_EXAMPLES=OFF \
    -D AL_TESTS=OFF \
    >"$LOG_DIR/imas-fortran-cmake.log" 2>&1
  make -C "$src/build" -j"$JOBS" >"$LOG_DIR/imas-fortran-build.log" 2>&1
  make -C "$src/build" install >"$LOG_DIR/imas-fortran-install.log" 2>&1
  cp "$src/build/dd_build_env/dd_${DD_VERSION}/include/IDSDef.xml" "$CONDA_PREFIX/include/IDSDef.xml"
  ok "IMAS-Fortran installed"
else
  ok "IMAS-Fortran already available: $(pkg-config --modversion al-fortran)"
fi

# ------------------------------- DINA-IMAS -----------------------------------
if [ ! -d "$DINA_ROOT/.git" ]; then
  log "cloning DINA-IMAS into $DINA_ROOT"
  git clone https://github.com/iterorganization/DINA-IMAS.git "$DINA_ROOT" \
    >"$LOG_DIR/dina-clone.log" 2>&1
fi
DINA_ROOT="$(cd "$DINA_ROOT" && pwd)"
git -C "$DINA_ROOT" fetch --tags >"$LOG_DIR/dina-fetch.log" 2>&1 || true
git -C "$DINA_ROOT" checkout "$DINA_TAG" >"$LOG_DIR/dina-checkout.log" 2>&1

if git -C "$DINA_ROOT" apply --check "$PATCH_DIR/dina-imas-3.4.0-local.diff" 2>/dev/null; then
  git -C "$DINA_ROOT" apply "$PATCH_DIR/dina-imas-3.4.0-local.diff"
  ok "DINA local patch applied"
elif git -C "$DINA_ROOT" apply --reverse --check "$PATCH_DIR/dina-imas-3.4.0-local.diff" 2>/dev/null; then
  ok "DINA local patch already applied"
else
  die "DINA local patch conflicts with $DINA_ROOT"
fi
# Verify the two critical patches are present.
grep -q "size(psch%pf_active%coil(i)%current%reference) > 0" \
  "$DINA_ROOT/imas/iwrap/dina_imas/dina_params_imas.f90" || \
  die "dina_params_imas.f90 patch is missing"
grep -Eq "^[[:space:]]*self\.IMAS_Output\.put\(idslist\['wall'\]\)" \
  "$DINA_ROOT/imas/iwrap/wf_iter/dina_wf.py" && \
  die "dina_wf.py wall patch is missing (wall put is still active)"

cp -f "$PATCH_DIR/imas_python_mdsplus_model.py" \
  "$CONDA_PREFIX/lib/python3.11/site-packages/imas/backends/imas_core/mdsplus_model.py"
ok "IMAS-Python MDSplus model patch installed"

export DINA_ROOT
export IWRAP_ACTORS_DIR="$state_dir/actors"
export IMAS_VERSION="$DD_VERSION"
export IMAS_PREFIX="$CONDA_PREFIX"
export PYTHONPATH="$IWRAP_ACTORS_DIR:$DINA_ROOT/tools/pyutil${PYTHONPATH:+:$PYTHONPATH}"
export FCFLAGS="-fPIC -w -ffixed-line-length-none -fd-lines-as-comments -fno-automatic -freal-4-real-8 -g -O0"
export F90FLAGS="-fPIC -w -cpp -freal-4-real-8 -fno-second-underscore -ffree-line-length-none -mcmodel=medium -Wl,--no-relax -g -O0"
export CFLAGS="-fPIC -w -g -O0"
export GIT_URL="$(git -C "$DINA_ROOT" remote get-url origin 2>/dev/null || echo https://github.com/iterorganization/DINA-IMAS.git)"
export GIT_COMMIT_ID="$(git -C "$DINA_ROOT" rev-parse --verify HEAD 2>/dev/null || echo unknown)"
export GIT_VERSION="$(git -C "$DINA_ROOT" describe --tags --abbrev=0 2>/dev/null || echo "$DINA_TAG")"
# The Fortran sources use GIT_URL/GIT_COMMIT_ID/GIT_VERSION as preprocessor
# macros.  The escaped quotes are required: make otherwise strips them.
export F90FLAGS="$F90FLAGS -DGIT_URL='\"${GIT_URL}\"' -DGIT_COMMIT_ID='\"${GIT_COMMIT_ID}\"' -DGIT_VERSION='\"${GIT_VERSION}\"'"
mkdir -p "$IWRAP_ACTORS_DIR"

log "building DINA-IMAS ${DINA_TAG} (make -j1; parallel iwrap has a race)"
make -C "$DINA_ROOT" -j1 >"$LOG_DIR/dina-build.log" 2>&1
ok "DINA-IMAS built"

if [ "$LOW_MEMORY" -eq 1 ]; then
  ACTOR="$IWRAP_ACTORS_DIR/dina_imas"
  ARCHIVE="$ACTOR/wrapper/extra-libs/dina_imas.a"
  if [ -f "$ARCHIVE" ]; then
    log "applying low-memory .bss workaround"
    for obj in $(ar t "$ARCHIVE" 2>/dev/null | grep -iE 'sh_astra.*beam' || true); do
      ar d "$ARCHIVE" "$obj" 2>/dev/null || true
    done
    cat > "$BUILD_ROOT/stub_prof_astra.c" <<'EOF'
void prof_astra_(void) {}
void prof_astra_bs_(void) {}
EOF
    "$CC" -fPIC -c "$BUILD_ROOT/stub_prof_astra.c" -o "$BUILD_ROOT/stub_prof_astra.o"
    ar r "$ARCHIVE" "$BUILD_ROOT/stub_prof_astra.o"
    (
      cd "$ACTOR/wrapper"
      make clean >/dev/null 2>&1 || true
      # libal pulls in the MDSplus C++ shared objects, but the
      # generated actor Makefile only emits -L for $CONDA_PREFIX/lib. Without
      # these two paths the relink dies with a screenful of
      # "undefined reference to `MDSplus::Data::...'".
      make FFLAGS="-g -fPIC -Wl,--gc-sections -Wl,--exclude-libs,ALL" \
           LDFLAGS="-L$MDSPLUS_PREFIX/lib -Wl,-rpath,$MDSPLUS_PREFIX/lib"
    ) >"$LOG_DIR/dina-actor-relink.log" 2>&1
    if [ -f "$ACTOR/lib/libdina_imas.so" ]; then
      bss=$(size -A "$ACTOR/lib/libdina_imas.so" 2>/dev/null | awk '$1==".bss"{print $2; exit}')
      log "libdina_imas.so .bss = ${bss:-unknown} bytes"
      [[ "$bss" =~ ^[0-9]+$ ]] && [ "$bss" -le 3000000000 ] ||
        die "low-memory relink needs a .bss no larger than 3000000000 bytes"
    else
      die "low-memory relink did not produce libdina_imas.so"
    fi
  else
    die "actor archive not found: $ARCHIVE"
  fi
fi

# --------------------------- activation scripts ------------------------------
ACT_DIR="$CONDA_PREFIX/etc/conda/activate.d"
DEACT_DIR="$CONDA_PREFIX/etc/conda/deactivate.d"
mkdir -p "$ACT_DIR" "$DEACT_DIR"

cat >"$ACT_DIR/dina-imas-env.sh" <<EOF
#!/bin/bash
# DINA-IMAS ${DINA_TAG}, generated by 02_install_dina_imas.sh
export DINA_ENV_NAME=$(printf '%q' "$ENV_NAME")
export DINA_ROOT=$(printf '%q' "$DINA_ROOT")
export IMAS_VERSION="$DD_VERSION"
export IMAS_AL_DISABLE_VALIDATE="1"
export IMAS_PREFIX="\$CONDA_PREFIX"
export MDSPLUS_DIR="\$CONDA_PREFIX/mdsplus-7.132"
export IMAS_HOME="\${IMAS_HOME:-\$HOME}"
export IMASDB="\${IMASDB:-\$IMAS_HOME/shared/imasdb}"
export FC=$(printf '%q' "$FC")
export CC=$(printf '%q' "$CC")
export CXX=$(printf '%q' "$CXX")
export FCFLAGS=$(printf '%q' "$FCFLAGS")
export F90FLAGS=$(printf '%q' "$F90FLAGS")
export CFLAGS=$(printf '%q' "$CFLAGS")
export DINA_OLD_PKG_CONFIG_PATH="\${PKG_CONFIG_PATH:-}"
export DINA_OLD_LD_LIBRARY_PATH="\${LD_LIBRARY_PATH:-}"
export DINA_OLD_PYTHONPATH="\${PYTHONPATH:-}"
if [ "\${CLASSPATH+x}" ]; then
  export DINA_OLD_CLASSPATH="\$CLASSPATH"
else
  unset DINA_OLD_CLASSPATH
fi
export PKG_CONFIG_PATH="\$CONDA_PREFIX/lib/pkgconfig\${PKG_CONFIG_PATH:+:\$PKG_CONFIG_PATH}"
export LD_LIBRARY_PATH="\$CONDA_PREFIX/lib:\$CONDA_PREFIX/mdsplus-7.132/lib\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}"
export IWRAP_ACTORS_DIR=$(printf '%q' "$IWRAP_ACTORS_DIR")
export PYTHONPATH="\$IWRAP_ACTORS_DIR:\$DINA_ROOT/tools/pyutil\${PYTHONPATH:+:\$PYTHONPATH}"
export CLASSPATH="\$CONDA_PREFIX/share/java/jTraverser.jar\${CLASSPATH:+:\$CLASSPATH}"
export GIT_URL=$(printf '%q' "$GIT_URL")
export GIT_COMMIT_ID=$(printf '%q' "$GIT_COMMIT_ID")
export GIT_VERSION=$(printf '%q' "$GIT_VERSION")
alias dina-wf='python "\$DINA_ROOT/imas/iwrap/wf_iter/dina_wf.py"'
EOF

cat >"$DEACT_DIR/dina-imas-env.sh" <<'EOF'
#!/bin/bash
if [ -n "${DINA_OLD_PKG_CONFIG_PATH+x}" ]; then export PKG_CONFIG_PATH="$DINA_OLD_PKG_CONFIG_PATH"; unset DINA_OLD_PKG_CONFIG_PATH; fi
if [ -n "${DINA_OLD_LD_LIBRARY_PATH+x}" ]; then export LD_LIBRARY_PATH="$DINA_OLD_LD_LIBRARY_PATH"; unset DINA_OLD_LD_LIBRARY_PATH; fi
if [ -n "${DINA_OLD_PYTHONPATH+x}" ]; then export PYTHONPATH="$DINA_OLD_PYTHONPATH"; unset DINA_OLD_PYTHONPATH; fi
if [ -n "${DINA_OLD_CLASSPATH+x}" ]; then
  export CLASSPATH="$DINA_OLD_CLASSPATH"
  unset DINA_OLD_CLASSPATH
else
  unset CLASSPATH
fi
unset DINA_ENV_NAME DINA_ROOT IMAS_VERSION IMAS_AL_DISABLE_VALIDATE IMAS_PREFIX MDSPLUS_DIR IMASDB IMAS_HOME
unset FC CC CXX FCFLAGS F90FLAGS CFLAGS IWRAP_ACTORS_DIR GIT_URL GIT_COMMIT_ID GIT_VERSION
unalias dina-wf 2>/dev/null || true
EOF
ok "activation scripts written"

# ------------------------------- self test -----------------------------------
if [ "$SKIP_SELF_TEST" -eq 0 ]; then
  log "running installation checks in a fresh Conda shell"
  if ! env -i HOME="$HOME" PATH=/usr/bin:/bin bash --noprofile --norc -c '
    set -e
    source "$1"
    conda activate "$2"
    exec bash "$3" "$4" "$5" "$6" "$7"
  ' bash "$CONDA_BASE/etc/profile.d/conda.sh" "$CONDA_PREFIX" "$SELF_TEST" \
    "$IMAS_CORE_TAG" "$DD_VERSION-$IMAS_FORTRAN_TAG" "$XMLLIB_TAG" "$IWrap_VERSION" \
    >"$LOG_DIR/self-test.log" 2>&1; then
    cat "$LOG_DIR/self-test.log" >&2
    die "installation checks failed"
  fi
  cat "$LOG_DIR/self-test.log"
  ok "installation checks passed"
else
  warn "installation checks skipped"
fi

cat <<EOF

DINA-IMAS ${DINA_TAG} installation completed.
Script revision: ${SCRIPT_REVISION}
Conda environment: ${ENV_NAME}
Build logs:      ${LOG_DIR}

Run conda activate ${ENV_NAME}. See README.md for details.
EOF
