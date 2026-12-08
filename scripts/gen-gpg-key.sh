#!/usr/bin/env bash
set -euo pipefail

# Asistente para crear una clave GPG dedicada para firmar tu repositorio Arch Linux.
# Exporta la clave pública en keys/repo.asc y muestra las instrucciones para GitHub Secrets.

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
KEY_NAME="${1:-ArchRepo Packager}"
KEY_EMAIL="${2:-packager@localhost}"

echo "==> Generando clave GPG (Ed25519) para: ${KEY_NAME} <${KEY_EMAIL}>"
echo "    Nota: se generará sin passphrase para uso directo en GitHub Actions."
echo "    Si prefieres protegerla con passphrase, añade también el secreto GPG_PASSPHRASE."

gpg --batch --passphrase '' --quick-generate-key "${KEY_NAME} <${KEY_EMAIL}>" ed25519 sign 0

FPR="$(gpg --list-secret-keys --with-colons "${KEY_EMAIL}" | awk -F: '$1=="fpr"{print $10; exit}')"
if [ -z "$FPR" ]; then
    echo "Error: no se pudo obtener el fingerprint de la clave generada." >&2
    exit 1
fi

mkdir -p "${ROOT_DIR}/keys"
gpg --armor --export "$FPR" > "${ROOT_DIR}/keys/repo.asc"

echo
echo "==================================================================="
echo "Clave pública exportada en: keys/repo.asc (puedes subirla a Git)"
echo "Fingerprint: ${FPR}"
echo "==================================================================="
echo
echo "1) Copia la clave privada a GitHub -> Settings -> Secrets -> Actions"
echo "   con el nombre: GPG_PRIVATE_KEY"
echo "   Comando para mostrarla:"
echo "     gpg --armor --export-secret-keys ${FPR}"
echo
echo "2) En tu Arch Linux, confía en tu clave pública con:"
echo "     sudo pacman-key --add keys/repo.asc"
echo "     sudo pacman-key --lsign-key ${FPR}"
echo "==================================================================="
