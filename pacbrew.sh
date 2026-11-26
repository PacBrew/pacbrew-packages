#!/bin/bash

set -euo pipefail

PACBREW_SSH_HOST="${PACBREW_SSH_HOST:-mydedibox.fr}"
PACBREW_SSH_PATH="${PACBREW_SSH_PATH:-/home/pacman/pacbrew/packages/}"
PACBREW_SSH_USER="${PACBREW_SSH_USER:-}"
PACBREW_PACKAGES="${PACBREW_PACKAGES:-}"
PACBREW_BUILD_ALL=false
PACBREW_UPLOAD=false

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
usage: $0 [-f] [-p PATTERN] [-u SSH_USER] [-h SSH_HOST]
  -f          force rebuild of all packages
  -p PATTERN  only build packages whose cfg line contains PATTERN
  -u USER     upload packages to pacbrew repo with specified ssh user
  -h HOST     upload packages to pacbrew repo with specified ssh host (default: $PACBREW_SSH_HOST)
  --help      show this help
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

# build_package PKGDIR ARCH
function build_package() {
  (cd "$1" && rm -f ./*.pkg.tar.* && CARCH="$2" makepkg -C -f --clean) || die "build failed for $1 ($2)"
}

# upload_repo_db REPODIR
function upload_repo_db() {
  local files=()
  local f
  for f in "$1"/pacbrew.{db,files}{,.tar.gz}; do
    [ -e "$f" ] && files+=("$f")
  done
  scp "${files[@]}" "$PACBREW_SSH_USER@$PACBREW_SSH_HOST:$PACBREW_SSH_PATH"
}

function build_packages() {
  local remote_packages repo_dir="" line arch archs
  local pkginfo pkgname local_verrel remote_verrel
  local pkgfiles=()

  # parse args
  while [ $# -gt 0 ]; do
    case "$1" in
      -f)
        log "force rebuild all packages"
        PACBREW_BUILD_ALL=true
        ;;
      -p)
        [ $# -ge 2 ] || { usage; die "-p requires an argument"; }
        shift && PACBREW_PACKAGES="$1"
        log "building packages: $1"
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

  while IFS= read -r line || [ -n "$line" ]; do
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
          log "uploading $(hl "$pkgname") to pacbrew repo"
          scp "${pkgfiles[@]}" "$PACBREW_SSH_USER@$PACBREW_SSH_HOST:$PACBREW_SSH_PATH"
          repo-add "$repo_dir/pacbrew.db.tar.gz" "${pkgfiles[@]}"
          upload_repo_db "$repo_dir"
        fi
      else
        # always install deps for later packages build
        log "$(hl "$pkgname") is up to date, installing if needed..."
        sudo pacman --noconfirm --needed -S "$pkgname"
      fi
    done
  done < pacbrew-packages.cfg

  log "all done !"
}

build_packages "$@"
