#!/usr/bin/env bash
set -euo pipefail

# Compila un paquete Arch Linux dentro de un contenedor/entorno limpio.
# Uso:
#   scripts/build-pkg.sh <directorio_pkgbuild> <directorio_salida>
#
# Variables opcionales de entorno:
#   ENABLE_MULTILIB=true|false
#   CPU_MARCH=x86-64|x86-64-v3
#   PACKAGER="Nombre <email>"
#   GPG_PRIVATE_KEY="<clave privada ASCII-armored>"
#   GPG_PASSPHRASE="<passphrase opcional>"

PKG_DIR="$(realpath "${1:?Uso: $0 <pkg_dir> <out_dir>}")"
OUT_DIR="$(mkdir -p "${2:?Uso: $0 <pkg_dir> <out_dir>}" && realpath "$2")"
PKG_NAME="$(basename "$PKG_DIR")"

ENABLE_MULTILIB="${ENABLE_MULTILIB:-true}"
CPU_MARCH="${CPU_MARCH:-x86-64}"
PACKAGER="${PACKAGER:-ArchRepo CI <ci@localhost>}"

if [ ! -f "${PKG_DIR}/PKGBUILD" ]; then
    echo "Error: no se encontró ${PKG_DIR}/PKGBUILD" >&2
    exit 1
fi

echo "==> Preparando entorno para compilar: ${PKG_NAME}"

# 1. Habilitar [multilib] si está configurado
if [ "$ENABLE_MULTILIB" = "true" ] && ! grep -qE '^\[multilib\]' /etc/pacman.conf; then
    echo "==> Habilitando repositorio [multilib] en /etc/pacman.conf"
    printf '\n[multilib]\nInclude = /etc/pacman.d/mirrorlist\n' >> /etc/pacman.conf
fi

# 2. Sincronizar pacman y asegurar herramientas básicas
pacman-key --init >/dev/null 2>&1 || true
pacman -Syu --noconfirm --needed base-devel git gnupg sudo >/dev/null

# 3. Crear usuario no-root 'builder' para makepkg
if ! id -u builder >/dev/null 2>&1; then
    useradd -m -s /bin/bash builder
fi
echo "builder ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers.d/builder
chmod 0440 /etc/sudoers.d/builder

# 4. Configurar makepkg.conf.d de forma agnóstica
mkdir -p /etc/makepkg.conf.d
cat > /etc/makepkg.conf.d/99-archrepo.conf <<EOF
MAKEFLAGS="-j\$(nproc)"
PACKAGER="${PACKAGER}"
PKGEXT='.pkg.tar.zst'
COMPRESSZST=(zstd -c -T0 --ultra -19 -)
OPTIONS=(strip docs !libtool !staticlibs emptydirs zipman purge !debug lto)
EOF

# Aplicar optimización -march solo si no es x86-64 estándar y no es un paquete lib32-*
if [ "$CPU_MARCH" != "x86-64" ] && [[ "$PKG_NAME" != lib32-* ]]; then
    echo "==> Activando optimización CPU: -march=${CPU_MARCH}"
    cat >> /etc/makepkg.conf.d/99-archrepo.conf <<EOF
CFLAGS="-march=${CPU_MARCH} -mtune=generic -O2 -pipe -fno-plt -fexceptions -Wp,-D_FORTIFY_SOURCE=3 -Wformat -Werror=format-security -fstack-clash-protection -fcf-protection"
CXXFLAGS="\$CFLAGS -Wp,-D_GLIBCXX_ASSERTIONS"
EOF
fi

# 5. Copiar el PKGBUILD a un workspace temporal propiedad de builder
WORK_DIR="/tmp/build-${PKG_NAME}"
rm -rf "$WORK_DIR"
cp -r "$PKG_DIR" "$WORK_DIR"
chown -R builder:builder "$WORK_DIR"

# 6. Importar claves GPG de verificación del upstream (validpgpkeys)
su - builder -c "mkdir -p ~/.gnupg && chmod 700 ~/.gnupg"
if [ -d "${WORK_DIR}/keys/pgp" ]; then
    echo "==> Importando claves PGP locales del paquete"
    su - builder -c "gpg --import '${WORK_DIR}'/keys/pgp/*.asc" || true
fi

VALID_KEYS="$(bash -c "source '${WORK_DIR}/PKGBUILD' 2>/dev/null || true; printf '%s\n' \"\${validpgpkeys[@]:-}\"")"
if [ -n "$VALID_KEYS" ]; then
    while IFS= read -r key; do
        [ -z "$key" ] && continue
        echo "==> Importando clave GPG upstream: ${key}"
        if ! su - builder -c "gpg --list-keys '${key}' >/dev/null 2>&1"; then
            su - builder -c "gpg --keyserver hkps://keyserver.ubuntu.com --recv-keys '${key}'" \
                || su - builder -c "gpg --keyserver hkps://keys.openpgp.org --recv-keys '${key}'" \
                || su - builder -c "gpg --keyserver hkps://pgp.mit.edu --recv-keys '${key}'" \
                || echo "Advertencia: no se pudo descargar la clave ${key}" >&2
        fi
    done <<< "$VALID_KEYS"
fi

# 7. Configurar firma GPG del repositorio si se proporcionó GPG_PRIVATE_KEY
SIGN_ARGS=""
if [ -n "${GPG_PRIVATE_KEY:-}" ]; then
    echo "==> Configurando clave GPG para firmar el paquete"
    su - builder -c "cat >> ~/.gnupg/gpg.conf <<'EOF'
use-agent
pinentry-mode loopback
batch
yes
EOF"
    printf '%s\n' "$GPG_PRIVATE_KEY" | su - builder -c "gpg --batch --import"
    GPG_KEY_ID="$(su - builder -c "gpg --list-secret-keys --with-colons | awk -F: '\$1==\"fpr\"{print \$10; exit}'")"
    if [ -n "$GPG_KEY_ID" ]; then
        echo "==> Clave de firma detectada: ${GPG_KEY_ID}"
        if [ -n "${GPG_PASSPHRASE:-}" ]; then
            # Pre-cargar passphrase o envolver gpg si es necesario
            echo "GPGKEY='${GPG_KEY_ID}'" >> /etc/makepkg.conf.d/99-archrepo.conf
            printf '%s\n' "allow-loopback-pinentry" | su - builder -c "tee -a ~/.gnupg/gpg-agent.conf >/dev/null"
            su - builder -c "gpgconf --kill gpg-agent || true"
            # Usamos firma manual tras makepkg para soportar passphrase en CI sin TTY
            SIGN_AFTER_BUILD="true"
        else
            echo "GPGKEY='${GPG_KEY_ID}'" >> /etc/makepkg.conf.d/99-archrepo.conf
            SIGN_ARGS="--sign --key ${GPG_KEY_ID}"
        fi
    fi
fi

# 8. Compilar el paquete
echo "==> Ejecutando makepkg para ${PKG_NAME}..."
su - builder -c "cd '${WORK_DIR}' && makepkg -s --noconfirm --clean ${SIGN_ARGS}"

# 9. Recoger artefactos y firmar si se usó passphrase
shopt -s nullglob
BUILT_PKGS=("${WORK_DIR}"/*.pkg.tar.zst)
if [ ${#BUILT_PKGS[@]} -eq 0 ]; then
    echo "Error: makepkg no generó ningún archivo .pkg.tar.zst" >&2
    exit 1
fi

for pkgfile in "${BUILT_PKGS[@]}"; do
    base="$(basename "$pkgfile")"
    cp -f "$pkgfile" "${OUT_DIR}/${base}"
    if [ -f "${pkgfile}.sig" ]; then
        cp -f "${pkgfile}.sig" "${OUT_DIR}/${base}.sig"
    elif [ "${SIGN_AFTER_BUILD:-false}" = "true" ] && [ -n "${GPG_KEY_ID:-}" ]; then
        echo "==> Firmando ${base} con GPG..."
        printf '%s' "$GPG_PASSPHRASE" | su - builder -c \
            "gpg --batch --yes --pinentry-mode loopback --passphrase-fd 0 --local-user '${GPG_KEY_ID}' --detach-sign --output '${WORK_DIR}/${base}.sig' '${pkgfile}'"
        cp -f "${WORK_DIR}/${base}.sig" "${OUT_DIR}/${base}.sig"
    fi
done

echo "==> Paquetes generados en ${OUT_DIR}:"
ls -lh "${OUT_DIR}"
