#!/bin/bash

set -euo pipefail

PACBREW_SSH_HOST="${PACBREW_SSH_HOST:-mydedibox.fr}"
PACBREW_SSH_PATH="${PACBREW_SSH_PATH:-/home/pacman/pacbrew/packages/}"
PACBREW_SSH_USER="${PACBREW_SSH_USER:-}"
PACBREW_PACKAGES="${PACBREW_PACKAGES:-}"
# extra makepkg build arguments (e.g. "-d" to skip dependency checks on non arch hosts)
PACBREW_MAKEPKG_ARGS="${PACBREW_MAKEPKG_ARGS:-}"
PACBREW_BUILD_ALL=false
PACBREW_UPLOAD=false
PACBREW_UPLOAD_ONLY=false

COL_GREEN='\033[0;32m'
COL_RED='\033[0;31m'
COL_NONE='\033[0m'

# always run from the script directory (pacbrew-packages.cfg and package paths are relative to it)
cd "$(dirname "$(readlink -f "$0")")"

function log() {
  echo -e "${COL_GREEN}pacbrew:${COL_NONE} $*"
}

function die() {
  echo -e "${COL_RED}pacbrew:${COL_NONE} $*" >&2
  exit 1
}

# hl TEXT: highlight text in log messages
function hl() {
  echo -n "${COL_GREEN}$1${COL_NONE}"
}

function usage() {
  cat << EOF
usage: $0 (-a | -p PATTERN) [-f] [-U] [-u SSH_USER [-h SSH_HOST]]

build (and optionally upload) packages listed in pacbrew-packages.cfg
whose version differs from the one available in the pacbrew repo.
packages are only uploaded if their version is newer than the one in the pacbrew repo.

required (one of):
  -a              build all packages
  -p PATTERN      only build packages whose cfg line contains PATTERN
                  (e.g. "dc-toolchain/", "ps4-portlibs/zlib")

options:
  -f              force rebuild of selected packages, even if up to date
  -U              upload only: upload already built packages (*.pkg.tar.*),
                  without building or installing them (requires -u)
  -u SSH_USER     upload built packages to pacbrew repo as SSH_USER
  -h SSH_HOST     pacbrew repo ssh host (default: $PACBREW_SSH_HOST)
  --help          show this help

environment:
  PACBREW_MAKEPKG_ARGS   extra makepkg build arguments (e.g. "-d" on non arch hosts)

examples:
  $0 -a                             build all outdated packages
  $0 -p dc-toolchain/ -f            force rebuild of dreamcast toolchain
  $0 -a -u pacbrew -h example.com   build and upload all outdated packages
  $0 -p dc-toolchain/ -U -u pacbrew  upload already built dreamcast toolchain packages
EOF
}

function check_pacman() {
  command -v pacman &> /dev/null || die "pacman not found, exiting..."
  log "synching repositories..."
  sudo -E pacman -Sy
}

# get_pkg_info PKGDIR ARCH
function get_pkg_info() {
  (cd "$1" && CARCH="$2" makepkg --printsrcinfo) || die "makepkg --printsrcinfo failed for $1 ($2)"
}

# get_pkg_var PKGINFO VAR
function get_pkg_var() {
  echo "$1" | awk -v key="$2" '$1 == key && $2 == "=" { sub(/^[^=]*= */, ""); printf "%s%s", sep, $0; sep = " " }'
}

# get_pkg_verrel PKGINFO: [epoch:]pkgver-pkgrel, as displayed by "pacman -Sl"
function get_pkg_verrel() {
  local epoch ver rel
  epoch=$(get_pkg_var "$1" "epoch")
  ver=$(get_pkg_var "$1" "pkgver")
  rel=$(get_pkg_var "$1" "pkgrel")
  echo "${epoch:+$epoch:}$ver-$rel"
}

# get_pkg_files PKGDIR ARCH: list package files produced by makepkg
function get_pkg_files() {
  (cd "$1" && CARCH="$2" makepkg --packagelist) || die "makepkg --packagelist failed for $1 ($2)"
}

# is_newer LOCAL_VERREL REMOTE_VERREL: true if local version is newer than remote one ("n/a": not in repo)
function is_newer() {
  [ "$2" = "n/a" ] || [ "$(vercmp "$1" "$2")" -gt 0 ]
}

# upload_packages PKGNAME LOCAL_VERREL REMOTE_VERREL REPODIR FILE...: upload packages
# and update repo database, only if local version is newer than the one in the repo
function upload_packages() {
  local pkgname="$1" local_verrel="$2" remote_verrel="$3" repo_dir="$4"
  shift 4
  if ! is_newer "$local_verrel" "$remote_verrel"; then
    log "$(hl "$pkgname") $local_verrel is not newer than repo version ($remote_verrel), not uploading"
    return 0
  fi
  log "uploading $(hl "$pkgname") ($remote_verrel => $local_verrel) to pacbrew repo"
  upload_files "$@"
  repo-add "$repo_dir/pacbrew.db.tar.gz" "$@"
  upload_repo_db "$repo_dir"
}

# build_package PKGDIR ARCH
function build_package() {
  # shellcheck disable=SC2086
  (cd "$1" && rm -f ./*.pkg.tar.* && CARCH="$2" makepkg -C -f --clean $PACBREW_MAKEPKG_ARGS) || die "build failed for $1 ($2)"
}

# upload_files FILE...: upload to a temporary name then rename it, so remote
# files are replaced atomically (and even if not writable, as long as the repo directory is)
function upload_files() {
  local f name
  for f in "$@"; do
    name=$(basename "$f")
    scp "$f" "$PACBREW_SSH_USER@$PACBREW_SSH_HOST:$PACBREW_SSH_PATH/.$name.tmp"
    ssh -n "$PACBREW_SSH_USER@$PACBREW_SSH_HOST" "mv -f '$PACBREW_SSH_PATH/.$name.tmp' '$PACBREW_SSH_PATH/$name'"
  done
}

# upload_repo_db REPODIR: upload repo database archives (pacbrew.db/pacbrew.files symlinks are kept on the server)
function upload_repo_db() {
  local f
  for f in "$1"/pacbrew.{db,files}.tar.gz; do
    [ -e "$f" ] || continue
    upload_files "$f"
    f=$(basename "$f")
    ssh -n "$PACBREW_SSH_USER@$PACBREW_SSH_HOST" "ln -sfn '$f' '$PACBREW_SSH_PATH/${f%.tar.gz}'"
  done
}

function build_packages() {
  local remote_packages repo_dir="" line arch archs
  local pkginfo pkgname local_verrel remote_verrel
  local pkgfiles=()
  local build_selected=false

  if [ $# -eq 0 ]; then
    usage
    exit 1
  fi

  # parse args
  while [ $# -gt 0 ]; do
    case "$1" in
      -a)
        build_selected=true
        ;;
      -f)
        log "force rebuild of selected packages"
        PACBREW_BUILD_ALL=true
        ;;
      -p)
        [ $# -ge 2 ] || { usage; die "-p requires an argument"; }
        shift && PACBREW_PACKAGES="$1"
        build_selected=true
        log "selected packages: $1"
        ;;
      -U)
        PACBREW_UPLOAD_ONLY=true
        ;;
      -u)
        [ $# -ge 2 ] || { usage; die "-u requires an argument"; }
        shift && PACBREW_SSH_USER="$1"
        PACBREW_UPLOAD=true
        ;;
      -h)
        [ $# -ge 2 ] || { usage; die "-h requires an argument"; }
        shift && PACBREW_SSH_HOST="$1"
        PACBREW_UPLOAD=true
        ;;
      --help)
        usage
        exit 0
        ;;
      *)
        usage
        die "unknown argument: $1"
        ;;
    esac
    shift
  done

  $build_selected || { usage; die "either -a or -p PATTERN is required"; }

  if $PACBREW_UPLOAD_ONLY && ! $PACBREW_UPLOAD; then
    usage; die "-U requires a ssh user (-u USER)"
  fi

  if $PACBREW_UPLOAD; then
    [ -n "$PACBREW_SSH_USER" ] || die "uploading requires a ssh user (-u USER)"
    log "uploading packages to pacbrew repo ($PACBREW_SSH_USER@$PACBREW_SSH_HOST)"
  fi

  check_pacman

  remote_packages=$(pacman -Sl pacbrew 2> /dev/null || true)

  # download repo files from server, if needed
  if $PACBREW_UPLOAD; then
    log "downloading pacbrew repo..."
    repo_dir=$(mktemp -d)
    # shellcheck disable=SC2064
    trap "rm -rf '$repo_dir'" EXIT
    scp "$PACBREW_SSH_USER@$PACBREW_SSH_HOST:$PACBREW_SSH_PATH/pacbrew.*" "$repo_dir"
  fi

  # read cfg from fd 3, so commands reading stdin (ssh, pacman...) do not consume it
  while IFS= read -r -u 3 line || [ -n "$line" ]; do
    # strip CR and surrounding whitespace
    line="${line//$'\r'/}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"

    # skip empty lines and comments
    if [ -z "$line" ] || [[ $line == \#* ]]; then
      continue
    fi

    if [ -n "$PACBREW_PACKAGES" ] && [[ $line != *"$PACBREW_PACKAGES"* ]]; then
      log "skipping $line"
      continue
    fi

    # set target arch (android portlibs are built for each android arch)
    archs="any"
    if [[ $line == android-portlibs/* ]]; then
      archs="aarch64 armv7a x86_64"
    fi

    for arch in $archs; do
      # get local package name and version
      pkginfo=$(get_pkg_info "$line" "$arch")
      pkgname=$(get_pkg_var "$pkginfo" "pkgname")
      local_verrel=$(get_pkg_verrel "$pkginfo")
      [ -n "$pkgname" ] || die "could not get package name for $line ($arch)"

      # get remote package version
      remote_verrel=$(echo "$remote_packages" | awk -v name="$pkgname" '$2 == name { print $3; exit }')
      remote_verrel="${remote_verrel:-n/a}"

      # upload only: upload already built packages, if newer than the repo ones
      if $PACBREW_UPLOAD_ONLY; then
        mapfile -t pkgfiles < <(get_pkg_files "$line" "$arch")
        local missing=false f
        for f in "${pkgfiles[@]}"; do
          [ -f "$f" ] || missing=true
        done
        if $missing; then
          log "$(hl "$pkgname") $local_verrel is not built, skipping"
        else
          upload_packages "$pkgname" "$local_verrel" "$remote_verrel" "$repo_dir" "${pkgfiles[@]}"
        fi
        continue
      fi

      # only build packages that are not available (version differ)
      if $PACBREW_BUILD_ALL || [ "$local_verrel" != "$remote_verrel" ]; then
        log "new package: $(hl "$pkgname") ($remote_verrel => $local_verrel)"
        log "building $(hl "$pkgname") ($local_verrel)"
        build_package "$line" "$arch"
        mapfile -t pkgfiles < <(get_pkg_files "$line" "$arch")

        # install built package
        log "installing $(hl "${pkgfiles[*]}")"
        sudo pacman --noconfirm -U "${pkgfiles[@]}"

        if $PACBREW_UPLOAD; then
          upload_packages "$pkgname" "$local_verrel" "$remote_verrel" "$repo_dir" "${pkgfiles[@]}"
        fi
      else
        # always install deps for later packages build
        log "$(hl "$pkgname") is up to date, installing if needed..."
        sudo pacman --noconfirm --needed -S "$pkgname"
      fi
    done
  done 3< pacbrew-packages.cfg

  log "all done !"
}

build_packages "$@"
