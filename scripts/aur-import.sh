#!/usr/bin/env bash
set -euo pipefail

# Importa o actualiza uno o más paquetes desde AUR hacia pkgbuilds/<pkg>/
# para que puedas auditar los cambios con `git diff` antes de hacer commit.
#
# Uso:
#   scripts/aur-import.sh <pkg1> [pkg2 ...]

if [ "$#" -lt 1 ]; then
    echo "Uso: $0 <paquete1> [paquete2 ...]" >&2
    exit 1
fi

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "${ROOT_DIR}/pkgbuilds"

for pkg in "$@"; do
    echo "==> Descargando snapshot de AUR para: ${pkg}"
    tmp_dir="$(mktemp -d)"
    trap 'rm -rf "$tmp_dir"' EXIT

    url="https://aur.archlinux.org/cgit/aur.git/snapshot/${pkg}.tar.gz"
    if ! curl -fsSL "$url" | tar -xz -C "$tmp_dir"; then
        echo "Error: no se pudo descargar '${pkg}' desde AUR (${url})" >&2
        rm -rf "$tmp_dir"
        exit 1
    fi

    src_dir="${tmp_dir}/${pkg}"
    if [ ! -f "${src_dir}/PKGBUILD" ]; then
        echo "Error: el snapshot de '${pkg}' no contiene PKGBUILD" >&2
        rm -rf "$tmp_dir"
        exit 1
    fi

    # Limpiar archivos innecesarios de AUR
    rm -f "${src_dir}/.SRCINFO" "${src_dir}/.gitignore"

    dest_dir="${ROOT_DIR}/pkgbuilds/${pkg}"
    rm -rf "$dest_dir"
    mv "$src_dir" "$dest_dir"
    rm -rf "$tmp_dir"
    trap - EXIT

    echo "    OK -> pkgbuilds/${pkg}/"
done

echo
echo "==> Revisa los cambios antes de hacer commit:"
echo "    git status"
echo "    git diff pkgbuilds/"
