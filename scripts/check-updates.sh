#!/usr/bin/env bash
set -euo pipefail

# Compara las versiones locales en pkgbuilds/*/PKGBUILD contra AUR RPC v5.
# Uso:
#   scripts/check-updates.sh            # Salida legible en terminal
#   scripts/check-updates.sh --markdown # Tabla Markdown (ideal para GitHub Issues)

FORMAT="${1:-text}"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"

python3 - "$ROOT_DIR" "$FORMAT" <<'PYEOF'
import glob, json, os, subprocess, sys, urllib.parse, urllib.request

root_dir, fmt = sys.argv[1], sys.argv[2]
local_pkgs = {}

for pb in sorted(glob.glob(os.path.join(root_dir, "pkgbuilds", "*", "PKGBUILD"))):
    pkg = os.path.basename(os.path.dirname(pb))
    cmd = f"source {json.dumps(pb)} 2>/dev/null; printf '%s\\t%s\\t%s' \"${{epoch:-}}\" \"${{pkgver:-}}\" \"${{pkgrel:-}}\""
    out = subprocess.check_output(["bash", "-c", cmd], text=True)
    epoch, pkgver, pkgrel = (out.split("\t") + ["", "", ""])[:3]
    ver = f"{epoch}:{pkgver}-{pkgrel}" if epoch else f"{pkgver}-{pkgrel}"
    local_pkgs[pkg] = ver

if not local_pkgs:
    print("No se encontraron paquetes en pkgbuilds/.")
    sys.exit(0)

query = urllib.parse.urlencode([("arg[]", p) for p in local_pkgs])
url = f"https://aur.archlinux.org/rpc/v5/info?{query}"
with urllib.request.urlopen(url, timeout=30) as resp:
    data = json.load(resp)

aur_map = {item["Name"]: item for item in data.get("results", [])}

updates = []
not_in_aur = []
for pkg, local_ver in local_pkgs.items():
    if pkg not in aur_map:
        not_in_aur.append((pkg, local_ver))
        continue
    aur_ver = aur_map[pkg].get("Version", "")
    out_of_date = aur_map[pkg].get("OutOfDate")
    if aur_ver != local_ver:
        def _ver_key(v):
            import re
            epoch, rest = (v.split(":", 1) if ":" in v else ("0", v))
            parts = [int(x) if x.isdigit() else x for x in re.split(r"([0-9]+)", rest) if x]
            return (int(epoch) if epoch.isdigit() else 0, [(0, p) if isinstance(p, int) else (1, p) for p in parts])

        try:
            cmp_val = int(subprocess.check_output(["vercmp", aur_ver, local_ver], text=True).strip())
        except Exception:
            ka, kl = _ver_key(aur_ver), _ver_key(local_ver)
            cmp_val = (ka > kl) - (ka < kl)
        if cmp_val > 0:
            updates.append((pkg, local_ver, aur_ver, bool(out_of_date)))

if fmt == "--markdown":
    if not updates:
        sys.exit(0)
    print("## Actualizaciones disponibles en AUR\n")
    print("| Paquete | Local | AUR | Comando para importar y auditar |")
    print("| :--- | :--- | :--- | :--- |")
    for pkg, lv, av, ood in updates:
        flag = " (marcado desactualizado en AUR)" if ood else ""
        print(f"| `{pkg}` | `{lv}` | `{av}`{flag} | `./scripts/aur-import.sh {pkg}` |")
    print("\n> Revisa siempre `git diff pkgbuilds/` antes de hacer commit y push.")
else:
    print(f"Paquetes auditados en pkgbuilds/: {len(local_pkgs)}")
    if updates:
        print("\nActualizaciones detectadas en AUR:")
        for pkg, lv, av, ood in updates:
            extra = " [OUT-OF-DATE en AUR]" if ood else ""
            print(f"  * {pkg}: {lv} -> {av}{extra}")
    else:
        print("Todos los paquetes están al día respecto a AUR.")
    if not_in_aur:
        print("\nPaquetes propios (no presentes en AUR):")
        for pkg, lv in not_in_aur:
            print(f"  - {pkg} ({lv})")
PYEOF
