[![pacbrew.sh](https://github.com/PacBrew/pacbrew-packages/actions/workflows/pacbrew.yml/badge.svg)](https://github.com/PacBrew/pacbrew-packages/actions/workflows/pacbrew.yml)

# PacBrew packages

PacBrew is a pacman based package manager for building and managing toolchains and libraries, to ease homebrew development. It is highly inspired by [devkitPro pacman](https://github.com/devkitPro/pacman-packages).

| Platform | Toolchain | Packages | Status |
|---|---|---|---|
| PlayStation 4 | [OpenOrbis](https://github.com/OpenOrbis/OpenOrbis-PS4-Toolchain) | [ps4-toolchain](https://github.com/PacBrew/ps4-openorbis), [ps4-portlibs](https://github.com/PacBrew/ps4-openorbis-portlibs) | maintained |
| Sega Dreamcast | [KallistiOS](https://github.com/KallistiOS/KallistiOS) | [dc-toolchain](https://github.com/PacBrew/dc-toolchain), [dc-portlibs](https://github.com/PacBrew/dc-portlibs) | maintained |
| Android | NDK | [android-toolchain](https://github.com/PacBrew/android-toolchain), [android-portlibs](https://github.com/PacBrew/android-portlibs) | disabled (not maintained) |

Everything is installed in `/opt/pacbrew/<platform>`.

## Installation

### 1. Install pacman
<details>
  <summary>debian 13 / ubuntu 24.04</summary>

  ```
  sudo apt install -y pacman-package-manager makepkg libarchive-tools build-essential \
    autoconf libtool cmake nasm git curl python3 && pip install setuptools
  ```
</details>
<details>
  <summary>ubuntu 22.04 (manually install 24.04 debs)</summary>

  ```
  wget http://launchpadlibrarian.net/635298936/libalpm13_13.0.2-3_amd64.deb
  wget http://launchpadlibrarian.net/635298938/pacman-package-manager_6.0.2-3_amd64.deb
  wget http://launchpadlibrarian.net/635298937/makepkg_6.0.2-3_amd64.deb
  sudo dpkg -i libalpm13_13.0.2-3_amd64.deb pacman-package-manager_6.0.2-3_amd64.deb makepkg_6.0.2-3_amd64.deb
  sudo apt-get -y -f install
  ```
</details>
<details>
  <summary>arch linux</summary>

  pacman is already there, just add the repository below.
</details>

### 2. Add the PacBrew repository
Add this to `/etc/pacman.conf`:
```
[pacbrew]
SigLevel = Optional TrustAll
Server = https://pacman.mydedibox.fr/pacbrew/packages/
```
Then update the pacman databases:
```
sudo pacman -Sy
```

### 3. Install a toolchain
```
# ps4 openorbis toolchain and portlibs
sudo pacman -S ps4-openorbis ps4-openorbis-portlibs

# dreamcast kallistios toolchain and portlibs
sudo pacman -S dc-toolchain dc-portlibs
```
Update installed packages later with `sudo pacman -Syu`.

## Usage

### PS4 (OpenOrbis)
Have a look at the [PacBrew openorbis sample](https://github.com/PacBrew/ps4-openorbis-sample).

### Dreamcast (KallistiOS)
The toolchain follows upstream KallistiOS (gcc 15 sh4 with the `m4-single` ABI, gcc 8 arm for the AICA, kos 2.3). Have a look at the [dreamcast KallistiOS sample](https://github.com/PacBrew/dc-sample).

- **KOS Makefiles**: source the KOS environment, then build as usual (`examples` are in `/opt/pacbrew/dc/target/sh-elf/kos/examples`):
  ```
  source /opt/pacbrew/dc/environ.sh
  make
  ```
- **CMake**: source the PacBrew environment (it adds `dc-cmake` to your `PATH`), then use the `dc-cmake` wrapper. It uses the KOS cmake toolchain, and finds the portlibs installed in the PacBrew sysroot:
  ```
  source /opt/pacbrew/dc/dc-env
  dc-cmake -B build -DCMAKE_BUILD_TYPE=Release
  cmake --build build
  ```
  To use the KOS helpers (`kos_add_romdisk`, `kos_add_binary`...), add `include(kallistios)` after `project()` in your `CMakeLists.txt`.
- **Autotools / other build systems**: `source /opt/pacbrew/dc/dc-env` exports `CC`, `CFLAGS`, `LDFLAGS`, `PKG_CONFIG_*`... for the dreamcast, and adds `dc-configure` to your `PATH` (runs `./configure` with the right host and prefix).
- **IDEs (CLion...)**: the KOS cmake toolchain needs the whole KOS environment at configure time (`KOS_BASE`, `KOS_CC_BASE`, `KOS_ARCH`, `KOS_SUBARCH`, `KOS_PORTS`, `DC_TOOLS_BASE`...), and the KOS compiler wrappers need it at build time, so setting `KOS_BASE` alone fails with `KallistiOS environment variables not found`. Let the IDE source the PacBrew environment instead, e.g. in CLion:
  1. *Settings > Build, Execution, Deployment > Toolchains*: add a toolchain (e.g. "Dreamcast"), then *Add environment > From file*: `/opt/pacbrew/dc/dc-env` (leave the compilers on auto-detect, the KOS cmake toolchain sets them).
  2. *Settings > Build, Execution, Deployment > CMake*: select this toolchain in your dreamcast profile, and add `-DCMAKE_TOOLCHAIN_FILE=/opt/pacbrew/dc/target/sh-elf/usr/lib/cmake/dc-toolchain.cmake` to the CMake options (what `dc-cmake` does), unless your project sets the toolchain file itself.
  3. *Tools > CMake > Reset Cache and Reload Project* if a previous configure failed.

## Building packages

Packages are built from this repository with `pacbrew.sh`. It builds every package listed in [pacbrew-packages.cfg](pacbrew-packages.cfg) (in that order) whose version differs from the one in the PacBrew repository, and installs it so that the next packages can use it.

```
git clone --recursive https://github.com/PacBrew/pacbrew-packages.git
cd pacbrew-packages

./pacbrew.sh -a                       # build all outdated packages
./pacbrew.sh -p dc-toolchain/         # only build packages matching a pattern
./pacbrew.sh -p dc-toolchain/gcc-sh4 -f   # force a rebuild, even if up to date
./pacbrew.sh --help                   # show all options
```

Notes:
- the toolchains are big: building `dc-gcc-sh4` alone takes a while, use `MAKEFLAGS=-j$(nproc)`
- on non arch hosts, makepkg can't see the host libraries installed with apt (`libpng`, `libjpeg-turbo`, `libelf`...). Install them with apt, then skip makepkg dependency checks with `PACBREW_MAKEPKG_ARGS=-d ./pacbrew.sh ...`

### Adding or updating a package
- add or edit the `PKGBUILD` in the right submodule (`dc-portlibs`, `ps4-portlibs`...), bumping `pkgver` or `pkgrel`
- add new packages to `pacbrew-packages.cfg`, after their dependencies
- run `./pacbrew.sh -p <package path>` to check it builds

### Publishing
The [CI workflow](.github/workflows/pacbrew.yml) is started manually (GitHub Actions tab, "Run workflow"): it builds outdated packages and uploads them to the PacBrew repository (`./pacbrew.sh -a -u <ssh user> -h <ssh host>`).
Submodules are separate repositories: push them before pushing the submodule update here.

Packages can also be uploaded by hand, with ssh access to the repository server:
```
./pacbrew.sh -p dc-toolchain/gcc-sh4 -u <ssh user>      # build and upload
./pacbrew.sh -p dc-toolchain/gcc-sh4 -U -u <ssh user>   # upload the already built package, without rebuilding it
```
A package is only uploaded if its version is newer than the one in the PacBrew repository (bump `pkgrel` to publish a rebuild).
