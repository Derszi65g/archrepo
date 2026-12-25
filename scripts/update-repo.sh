#!/usr/bin/env bash
set -euo pipefail

# Actualiza la base de datos de pacman, elimina versiones duplicadas viejas
# y genera un index.html estático para GitHub Pages / servidor HTTP.
#
# Uso:
#   scripts/update-repo.sh <repo_name> <arch> <staging_root> <new_pkgs_dir> [public_url]

REPO_NAME="${1:?Uso: $0 <repo_name> <arch> <staging_root> <new_pkgs_dir> [public_url]}"
ARCH="${2:?Falta arch}"
STAGING_ROOT="$(mkdir -p "${3:?Falta staging_root}" && realpath "$3")"
NEW_PKGS_DIR="$(realpath "${4:?Falta new_pkgs_dir}")"
PUBLIC_URL="${5:-https://<usuario>.github.io/<repo>}"

ARCH_DIR="${STAGING_ROOT}/${ARCH}"
mkdir -p "$ARCH_DIR"

# 1. Copiar paquetes nuevos (y sus firmas) a ARCH_DIR
#    Nota: GitHub Releases reemplaza ':' por '.' en nombres de assets (p.ej. epoch=1).
#    Normalizamos ':' -> '.' antes de repo-add para que la DB coincida con la URL real.
shopt -s nullglob
new_files=("${NEW_PKGS_DIR}"/*.pkg.tar.zst)
if [ ${#new_files[@]} -gt 0 ]; then
    echo "==> Integrando ${#new_files[@]} paquete(s) nuevo(s) en ${ARCH_DIR}"
    for f in "${new_files[@]}"; do
        base="$(basename "$f")"
        safe_base="${base//:/\.}"
        cp -f "$f" "${ARCH_DIR}/${safe_base}"
        [ -f "${f}.sig" ] && cp -f "${f}.sig" "${ARCH_DIR}/${safe_base}.sig"
    done
fi

# 2. Limpiar versiones antiguas del mismo pkgname (conservando siempre el más reciente)
echo "==> Limpiando versiones duplicadas/antiguas..."
python3 - "$ARCH_DIR" "$NEW_PKGS_DIR" <<'PYEOF'
import os, sys, subprocess, glob

arch_dir, new_dir = sys.argv[1], sys.argv[2]
new_basenames = {os.path.basename(p) for p in glob.glob(os.path.join(new_dir, "*.pkg.tar.zst"))}

def get_pkginfo(path):
    out = subprocess.check_output(["bsdtar", "-xOqf", path, ".PKGINFO"], text=True, errors="ignore")
    info = {}
    for line in out.splitlines():
        if " = " in line:
            k, v = line.split(" = ", 1)
            info.setdefault(k.strip(), v.strip())
    return info

by_name = {}
for path in glob.glob(os.path.join(arch_dir, "*.pkg.tar.zst")):
    try:
        info = get_pkginfo(path)
        pkgname = info.get("pkgname")
        builddate = int(info.get("builddate", "0"))
    except Exception:
        continue
    if not pkgname:
        continue
    is_new = 1 if os.path.basename(path) in new_basenames else 0
    by_name.setdefault(pkgname, []).append((is_new, builddate, os.path.getmtime(path), path))

for pkgname, entries in by_name.items():
    if len(entries) <= 1:
        continue
    entries.sort(reverse=True)
    keep = entries[0][3]
    for _, _, _, old_path in entries[1:]:
        print(f"  - Eliminando versión vieja de {pkgname}: {os.path.basename(old_path)}")
        os.remove(old_path)
        if os.path.exists(old_path + ".sig"):
            os.remove(old_path + ".sig")
    print(f"  + Conservando {pkgname}: {os.path.basename(keep)}")
PYEOF

# 3. Configurar GPG si está presente para firmar la base de datos
GPG_KEY_ID=""
if [ -n "${GPG_PRIVATE_KEY:-}" ]; then
    mkdir -p ~/.gnupg && chmod 700 ~/.gnupg
    cat >> ~/.gnupg/gpg.conf <<'EOF'
use-agent
pinentry-mode loopback
batch
yes
EOF
    echo "allow-loopback-pinentry" >> ~/.gnupg/gpg-agent.conf
    gpgconf --kill gpg-agent || true
    printf '%s\n' "$GPG_PRIVATE_KEY" | gpg --batch --import
    GPG_KEY_ID="$(gpg --list-secret-keys --with-colons | awk -F: '$1=="fpr"{print $10; exit}')"
    # Exportar clave pública al staging para descarga directa
    if [ -n "$GPG_KEY_ID" ]; then
        gpg --armor --export "$GPG_KEY_ID" > "${STAGING_ROOT}/${REPO_NAME}.gpg"
    fi
fi

# 4. Reconstruir la base de datos de pacman desde cero (limpia y consistente)
cd "$ARCH_DIR"
rm -f "${REPO_NAME}.db"* "${REPO_NAME}.files"*

all_pkgs=(*.pkg.tar.zst)
if [ ${#all_pkgs[@]} -eq 0 ]; then
    echo "Advertencia: no hay paquetes en ${ARCH_DIR}." >&2
    exit 0
fi

echo "==> Generando base de datos ${REPO_NAME}.db.tar.gz para ${#all_pkgs[@]} paquete(s)..."
repo-add "${REPO_NAME}.db.tar.gz" "${all_pkgs[@]}"

# Reemplazar symlinks por archivos reales para compatibilidad total (GitHub Pages, Releases, CDN)
rm -f "${REPO_NAME}.db" "${REPO_NAME}.files" "${REPO_NAME}.db.tar.gz.old" "${REPO_NAME}.files.tar.gz.old"
cp -f "${REPO_NAME}.db.tar.gz" "${REPO_NAME}.db"
cp -f "${REPO_NAME}.files.tar.gz" "${REPO_NAME}.files"

# Firmar archivos de base de datos si hay clave GPG
if [ -n "$GPG_KEY_ID" ]; then
    echo "==> Firmando base de datos con clave ${GPG_KEY_ID}..."
    for dbfile in "${REPO_NAME}.db.tar.gz" "${REPO_NAME}.files.tar.gz"; do
        if [ -n "${GPG_PASSPHRASE:-}" ]; then
            printf '%s' "$GPG_PASSPHRASE" | gpg --batch --yes --pinentry-mode loopback --passphrase-fd 0 \
                --local-user "$GPG_KEY_ID" --detach-sign --output "${dbfile}.sig" "$dbfile"
        else
            gpg --batch --yes --local-user "$GPG_KEY_ID" --detach-sign --output "${dbfile}.sig" "$dbfile"
        fi
    done
    cp -f "${REPO_NAME}.db.tar.gz.sig" "${REPO_NAME}.db.sig"
    cp -f "${REPO_NAME}.files.tar.gz.sig" "${REPO_NAME}.files.sig"
    SIG_LEVEL="Required DatabaseRequired"
else
    SIG_LEVEL="Optional TrustAll"
fi

# 5. Generar index.html estático para navegación y copy-paste rápido
echo "==> Generando index.html..."
python3 - "$STAGING_ROOT" "$REPO_NAME" "$ARCH" "$PUBLIC_URL" "$SIG_LEVEL" <<'PYEOF'
import os, sys, glob, html, subprocess, datetime

root, repo_name, arch, public_url, sig_level = sys.argv[1:6]
arch_dir = os.path.join(root, arch)

rows = []
for path in sorted(glob.glob(os.path.join(arch_dir, "*.pkg.tar.zst"))):
    fname = os.path.basename(path)
    size_kb = os.path.getsize(path) / 1024
    size_str = f"{size_kb/1024:.2f} MiB" if size_kb >= 1024 else f"{size_kb:.1f} KiB"
    info = {}
    try:
        out = subprocess.check_output(["bsdtar", "-xOqf", path, ".PKGINFO"], text=True, errors="ignore")
        for line in out.splitlines():
            if " = " in line:
                k, v = line.split(" = ", 1)
                info.setdefault(k.strip(), v.strip())
    except Exception:
        pass
    name = html.escape(info.get("pkgname", fname))
    ver = html.escape(info.get("pkgver", "-"))
    desc = html.escape(info.get("pkgdesc", ""))
    signed = "Sí" if os.path.exists(path + ".sig") else "No"
    rows.append(
        f"<tr><td><strong>{name}</strong></td><td><code>{ver}</code></td>"
        f"<td>{desc}</td><td>{size_str}</td><td>{signed}</td>"
        f"<td><a href=\"{arch}/{html.escape(fname)}\">Descargar</a></td></tr>"
    )

updated = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%d %H:%M UTC")
gpg_block = ""
if os.path.exists(os.path.join(root, f"{repo_name}.gpg")):
    gpg_block = f"""
  <h2>Clave GPG</h2>
  <pre><code>curl -sL {public_url}/{repo_name}.gpg | sudo pacman-key --add -
sudo pacman-key --lsign-key &lt;FINGERPRINT&gt;</code></pre>
"""

page = f"""<!DOCTYPE html>
<html lang="es">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>{html.escape(repo_name)} — Arch Linux Repository</title>
  <style>
    :root {{ color-scheme: dark light; }}
    body {{ font-family: system-ui, sans-serif; max-width: 980px; margin: 2rem auto; padding: 0 1rem; line-height: 1.5; }}
    pre {{ background: #1e1e2e; color: #cdd6f4; padding: 1rem; border-radius: 8px; overflow-x: auto; }}
    table {{ width: 100%; border-collapse: collapse; margin-top: 1rem; }}
    th, td {{ text-align: left; padding: 0.6rem; border-bottom: 1px solid #8884; }}
    code {{ font-family: ui-monospace, monospace; }}
    .meta {{ opacity: 0.75; font-size: 0.9rem; }}
  </style>
</head>
<body>
  <h1>{html.escape(repo_name)} <small>({html.escape(arch)})</small></h1>
  <p class="meta">Actualizado: {updated} · Total de paquetes: {len(rows)}</p>

  <h2>Configuración en <code>/etc/pacman.conf</code></h2>
  <pre><code>[{html.escape(repo_name)}]
SigLevel = {html.escape(sig_level)}
Server = {html.escape(public_url)}/$arch</code></pre>
  {gpg_block}

  <h2>Paquetes disponibles</h2>
  <table>
    <thead>
      <tr><th>Paquete</th><th>Versión</th><th>Descripción</th><th>Tamaño</th><th>Firmado</th><th>Archivo</th></tr>
    </thead>
    <tbody>
      {''.join(rows)}
    </tbody>
  </table>
</body>
</html>
"""
with open(os.path.join(root, "index.html"), "w", encoding="utf-8") as f:
    f.write(page)
PYEOF

echo "==> Repositorio ${REPO_NAME} (${ARCH}) actualizado correctamente."
ls -lh "$ARCH_DIR"
