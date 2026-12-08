#!/usr/bin/env bash
set -euo pipefail

echo "=========================================="
echo " NTFS Kit Pro: 安装 FUSE-T + ntfs-3g 后端"
echo "=========================================="
echo ""

export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

if ! command -v brew >/dev/null 2>&1; then
  echo "错误：未检测到 Homebrew，请先安装 Homebrew (https://brew.sh)"
  exit 1
fi

echo "[1/4] 安装 FUSE-T（无内核扩展，无需降低系统安全性）..."
sudo mkdir -p /usr/local/include /usr/local/lib /usr/local/bin
brew tap macos-fuse-t/homebrew-cask
brew install --cask fuse-t || brew upgrade --cask fuse-t || true

echo ""
echo "[2/4] 安装编译 ntfs-3g 所需的构建工具..."
brew install autoconf automake libtool pkg-config libgcrypt gettext

echo ""
echo "[3/4] 下载并编译链接到 libfuse-t 的 ntfs-3g..."
WORK_DIR="$(mktemp -d /tmp/ntfs3g-fuset.XXXXXX)"
trap 'rm -rf "$WORK_DIR"' EXIT

git clone --depth 1 https://github.com/macos-fuse-t/ntfs-3g "$WORK_DIR/ntfs-3g"
cd "$WORK_DIR/ntfs-3g"

BREW_PREFIX="$(brew --prefix)"
GETTEXT_PREFIX="$(brew --prefix gettext)"
LIBGCRYPT_PREFIX="$(brew --prefix libgcrypt)"

export CPPFLAGS="-I/usr/local/include/fuse -I${GETTEXT_PREFIX}/include -I${LIBGCRYPT_PREFIX}/include"
export LDFLAGS="-L/usr/local/lib -lfuse-t -Wl,-rpath,/usr/local/lib -L${GETTEXT_PREFIX}/lib -lintl -L${LIBGCRYPT_PREFIX}/lib"
export ACLOCAL_PATH="${BREW_PREFIX}/share/aclocal:${GETTEXT_PREFIX}/share/aclocal:${LIBGCRYPT_PREFIX}/share/aclocal"
export PATH="${GETTEXT_PREFIX}/bin:${LIBGCRYPT_PREFIX}/bin:${PATH}"

./autogen.sh
./configure \
  --prefix=/usr/local \
  --exec-prefix=/usr/local \
  --sbindir=/usr/local/bin \
  --bindir=/usr/local/bin \
  --with-fuse=external \
  --disable-ldconfig

make -j"$(sysctl -n hw.ncpu)"
sudo make install

echo ""
echo "[4/4] 校验 ntfs-3g 链接库..."
if otool -L /usr/local/bin/ntfs-3g | grep -q "libfuse-t"; then
  echo "校验成功：/usr/local/bin/ntfs-3g 已正确链接 libfuse-t！"
  otool -L /usr/local/bin/ntfs-3g | grep fuse
else
  echo "警告：ntfs-3g 未链接到 libfuse-t，请检查上述输出。"
  otool -L /usr/local/bin/ntfs-3g
  exit 1
fi

echo ""
echo "全部安装完成！"
echo "提示（可选）：在 macOS 26/27 上，你可以打开一次 /Applications/fuse-t.app，"
echo "并在「系统设置 -> 通用 -> 登录项与扩展 -> 文件系统扩展」中开启 fuse-t，即可使用 FSKit 后端。"
echo "不开启也可直接通过 SMB/NFS 后端正常读写 NTFS 硬盘。"
