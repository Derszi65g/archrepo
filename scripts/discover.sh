#!/usr/bin/env bash
set -euo pipefail

# Descubre los paquetes a compilar bajo pkgbuilds/ y emite un array JSON en stdout.
# Uso:
#   scripts/discover.sh all
#   scripts/discover.sh list "jmtpfs,xbps"
#   scripts/discover.sh changed <before_sha> <after_sha>
#   scripts/discover.sh git-only

MODE="${1:-all}"
ARG1="${2:-}"
ARG2="${3:-}"

list_all_pkgs() {
    local dir
    for dir in pkgbuilds/*/; do
        [ -f "${dir}PKGBUILD" ] || continue
        basename "$dir"
    done | sort -u
}

pkgs=()

case "$MODE" in
    all)
        mapfile -t pkgs < <(list_all_pkgs)
        ;;
    git-only)
        mapfile -t pkgs < <(list_all_pkgs | grep -E -- '-(git|svn|hg|bzr)$' || true)
        ;;
    list)
        IFS=',' read -ra raw <<< "$ARG1"
        for p in "${raw[@]}"; do
            p="$(echo "$p" | xargs)"
            [ -z "$p" ] && continue
            if [ ! -f "pkgbuilds/${p}/PKGBUILD" ]; then
                echo "Error: no existe pkgbuilds/${p}/PKGBUILD" >&2
                exit 1
            fi
            pkgs+=("$p")
        done
        ;;
    changed)
        BEFORE="$ARG1"
        AFTER="${ARG2:-HEAD}"
        # Primer push o push forzado sin ancestro: compilar todo
        if [ -z "$BEFORE" ] || [[ "$BEFORE" =~ ^0+$ ]] || ! git cat-file -e "${BEFORE}^{commit}" 2>/dev/null; then
            mapfile -t pkgs < <(list_all_pkgs)
        else
            changed_files="$(git diff --name-only "$BEFORE" "$AFTER" || true)"
            # Si cambió la configuración global o scripts de build, reconstruir todo
            if echo "$changed_files" | grep -qE '^(repo\.conf|scripts/build-pkg\.sh|\.github/workflows/build\.yml)$'; then
                mapfile -t pkgs < <(list_all_pkgs)
            else
                mapfile -t pkgs < <(
                    echo "$changed_files" \
                    | awk -F/ '$1 == "pkgbuilds" && NF >= 3 { print $2 }' \
                    | sort -u \
                    | while read -r p; do
                        [ -f "pkgbuilds/${p}/PKGBUILD" ] && echo "$p"
                    done
                )
            fi
        fi
        ;;
    *)
        echo "Modo desconocido: $MODE (usa: all | list | changed | git-only)" >&2
        exit 1
        ;;
esac

# Emitir JSON seguro usando python3 (o fallback puro bash)
if command -v python3 >/dev/null 2>&1; then
    printf '%s\n' "${pkgs[@]}" | python3 -c 'import sys, json; items=[l.strip() for l in sys.stdin if l.strip()]; print(json.dumps(items))'
else
    printf '['
    first=1
    for p in "${pkgs[@]}"; do
        [ -z "$p" ] && continue
        [ $first -eq 0 ] && printf ','
        printf '"%s"' "$p"
        first=0
    done
    printf ']\n'
fi
