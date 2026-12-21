#!/usr/bin/env bash
# Run in the installed Conda environment. The probe uses its own temporary IDS.
set -euo pipefail

: "${CONDA_PREFIX:?Activate the installed Conda environment first}"
: "${IMAS_VERSION:?Activate the DINA-IMAS Conda environment first}"
core_version="${1:-5.7.3}"
fortran_version="${2:-$IMAS_VERSION-5.6.0}"
xmllib_version="${3:-3.3.2}"
iwrap_version="${4:-2.0.1}"

check_pkg() {
  local version
  version="$(pkg-config --modversion "$1")"
  if [ "$version" != "$2" ]; then
    printf '%s: expected %s, got %s\n' "$1" "$2" "$version" >&2
    return 1
  fi
  printf '%s: %s\n' "$1" "$version"
}
check_pkg al-core "$core_version"
check_pkg al-fortran "$fortran_version"
check_pkg xmllib "$xmllib_version"
actual_iwrap="$(iwrap --version)"
case "$actual_iwrap" in
  "$iwrap_version"|*" $iwrap_version") printf 'iwrap: %s\n' "$actual_iwrap" ;;
  *) printf 'iwrap: expected %s, got %s\n' "$iwrap_version" "$actual_iwrap" >&2; exit 1 ;;
esac

tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
mkdir "$tmp/entry"
uri="imas:mdsplus?path=$tmp/entry"
python - "$uri" "$IMAS_VERSION" <<'PY'
import sys

import imas
import numpy as np
from dina_imas.actor import dina_imas
from dina_green.actor import dina_green
from kav_mag_contr.actor import kav_mag_contr

uri, dd_version = sys.argv[1:]
if imas.__version__ != "2.3.0":
    raise RuntimeError(f"Expected IMAS-Python 2.3.0, got {imas.__version__}")
print("iWrap actors import successfully")

with imas.DBEntry(uri, "w", dd_version=dd_version) as entry:
    magnetics = entry.factory.new("magnetics")
    magnetics.ids_properties.homogeneous_time = 1
    magnetics.time = [0.0]
    magnetics.flux_loop.resize(1)
    magnetics.flux_loop[0].flux.data = [1.25]
    entry.put(magnetics)

with imas.DBEntry(uri, "r", dd_version=dd_version) as entry:
    magnetics = entry.get("magnetics")
    np.testing.assert_array_equal(magnetics.time, [0.0])
    np.testing.assert_array_equal(magnetics.flux_loop[0].flux.data, [1.25])
print("Python MDSplus IDS write/read OK")
PY

cat >"$tmp/test_ids.f90" <<'F90'
program test_ids
  use ids_routines
  use, intrinsic :: ieee_arithmetic, only: ieee_is_finite
  implicit none
  character(len=4096) :: uri
  integer :: ctx, status
  type(ids_magnetics) :: magnetics

  call get_command_argument(1, uri, status=status)
  if (status /= 0) error stop 'Cannot read probe URI'
  call imas_open(trim(uri), OPEN_PULSE, ctx, status)
  if (status /= 0) error stop 'Fortran cannot open MDSplus entry'
  call ids_get(ctx, 'magnetics', magnetics, status)
  if (status /= 0) error stop 'Fortran cannot read magnetics IDS'
  if (size(magnetics%time) /= 1) error stop 'Unexpected time shape'
  if (size(magnetics%flux_loop) /= 1) error stop 'Unexpected flux-loop count'
  if (size(magnetics%flux_loop(1)%flux%data) /= 1) error stop 'Unexpected flux shape'
  if (.not. ieee_is_finite(magnetics%time(1))) error stop 'Non-finite time'
  if (.not. ieee_is_finite(magnetics%flux_loop(1)%flux%data(1))) error stop 'Non-finite flux'
  if (magnetics%time(1) /= 0.0_ids_real) error stop 'Unexpected time'
  if (magnetics%flux_loop(1)%flux%data(1) /= 1.25_ids_real) error stop 'Unexpected flux'
  call imas_close(ctx, status)
  if (status /= 0) error stop 'Fortran cannot close MDSplus entry'
  print *, 'Fortran MDSplus IDS read OK'
end program test_ids
F90
read -r -a compile_flags <<<"$(pkg-config --cflags al-fortran xmllib)"
read -r -a link_flags <<<"$(pkg-config --libs al-fortran xmllib)"
"${FC:-gfortran}" -fcheck=all "${compile_flags[@]}" "$tmp/test_ids.f90" \
  "${link_flags[@]}" -L"$MDSPLUS_DIR/lib" -Wl,-rpath,"$MDSPLUS_DIR/lib" -o "$tmp/test_ids"
"$tmp/test_ids" "$uri"

actor_so="$IWRAP_ACTORS_DIR/dina_imas/lib/libdina_imas.so"
test -f "$actor_so"
bss="$(size -A "$actor_so" | awk '$1 == ".bss" {print $2}')"
[[ "$bss" =~ ^[0-9]+$ ]]
printf 'libdina_imas.so .bss = %s bytes\n' "$bss"
