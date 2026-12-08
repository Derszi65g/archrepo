# Arch Linux Custom Repository (GitHub Actions)

Repositorio personal, **agnóstico y escalable** de paquetes precompilados de Arch Linux compilados en workers limpios de GitHub Actions (`archlinux:multilib-devel`), sin depender de AUR helpers en tu sistema.

## Características

* **100 % agnóstico:** el nombre del repositorio, arquitectura, nivel de optimización (`x86-64` o `x86-64-v3`) y destino de publicación (`pages`, `releases` o `both`) se configuran en [`repo.conf`](repo.conf) o mediante *Repository Variables* de GitHub.
* **Escalable y paralelo:** añadir un paquete consiste únicamente en crear `pkgbuilds/<paquete>/PKGBUILD`. GitHub Actions descubre los cambios automáticamente y compila cada paquete en un worker paralelo independiente.
* **Actualizaciones incrementales:** al modificar un solo paquete, el pipeline conserva el resto de binarios ya publicados, elimina únicamente la versión vieja del paquete actualizado y regenera la base de datos de `pacman`.
* **Seguro y auditable:** los `PKGBUILD` viven versionados en este repositorio (nada entra de AUR sin tu revisión). Un workflow semanal (`check-updates.yml`) te avisa en un Issue cuando hay nuevas versiones en AUR.
* **Soporte GPG y `multilib`:** firma opcional con clave GPG propia (`GPG_PRIVATE_KEY`), soporte automático de `validpgpkeys` y soporte para paquetes `lib32-*`.
* **Historial Git siempre ligero:** si publicas en GitHub Pages, se usa una rama `gh-pages` huérfana (sin acumular binarios viejos).

---

## Estructura

```text
.
├── repo.conf                       # Configuración global agnóstica
├── pkgbuilds/                      # Un directorio por paquete (con su PKGBUILD)
├── keys/                           # Clave pública GPG opcional (repo.asc)
├── scripts/
│   ├── discover.sh                 # Descubre paquetes a compilar (all / changed / list / git-only)
│   ├── build-pkg.sh                # Compila un paquete en contenedor Arch limpio
│   ├── update-repo.sh              # Limpia versiones viejas, corre repo-add y genera index.html
│   ├── aur-import.sh               # Importa/actualiza un PKGBUILD desde AUR para auditarlo
│   ├── check-updates.sh            # Compara versiones locales contra AUR
│   └── gen-gpg-key.sh              # Genera clave GPG dedicada para el repo
└── .github/workflows/
    ├── build.yml                   # Pipeline paralelo: discover -> build -> publish
    └── check-updates.yml           # Aviso semanal de actualizaciones en AUR
```

---

## Puesta en marcha rápida

### 1. Configurar `repo.conf` (opcional)
Revisa [`repo.conf`](repo.conf):
* Por defecto `REPO_NAME=""` toma automáticamente el nombre de tu repositorio en GitHub.
* `PUBLISH_TARGET="pages"` publica en GitHub Pages (`https://<tu-usuario>.github.io/<tu-repo>/$arch`). Cámbialo a `"releases"` si prefieres GitHub Releases (ideal para paquetes pesados > 100 MiB) o `"both"`.
* `CPU_MARCH="x86-64"` (o `"x86-64-v3"` si solo lo usarás en CPUs modernas / CachyOS v3).

### 2. Subir a GitHub
```bash
git init -b main
git add .
git commit -m "Initial archrepo setup"
git remote add origin https://github.com/<TU_USUARIO>/<TU_REPO>.git
git push -u origin main
```

### 3. Activar GitHub Pages (si usas `PUBLISH_TARGET="pages"` o `"both"`)
Tras finalizar el primer run de **Actions -> Build & Publish Arch Repo**:
1. Ve a **Settings -> Pages**.
2. En **Source**, elige **Deploy from a branch**.
3. Selecciona la rama **`gh-pages`** y carpeta **`/ (root)`**, y guarda.

### 4. (Recomendado) Activar firma GPG
Para no usar `SigLevel = Optional TrustAll` y validar criptográficamente tus paquetes:
```bash
./scripts/gen-gpg-key.sh "Tu Nombre" "tu@email.com"
```
1. Copia la clave privada en **Settings -> Secrets and variables -> Actions -> New repository secret** con el nombre **`GPG_PRIVATE_KEY`**.
2. Sube `keys/repo.asc` al repo (o confía directamente en tu máquina):
   ```bash
   sudo pacman-key --add keys/repo.asc
   sudo pacman-key --lsign-key <FINGERPRINT>
   ```

### 5. Añadir tu repositorio en `/etc/pacman.conf`

**Si usas GitHub Pages (`PUBLISH_TARGET="pages"`):**
```ini
[<TU_REPO>]
# Usa "Required DatabaseRequired" si configuraste GPG_PRIVATE_KEY,
# o "Optional TrustAll" mientras pruebas sin GPG:
SigLevel = Required DatabaseRequired
Server = https://<TU_USUARIO>.github.io/<TU_REPO>/$arch
```

**Si usas GitHub Releases (`PUBLISH_TARGET="releases"`):**
```ini
[<TU_REPO>]
SigLevel = Required DatabaseRequired
Server = https://github.com/<TU_USUARIO>/<TU_REPO>/releases/download/$arch
```

Luego sincroniza:
```bash
sudo pacman -Syu
```

---

## Día a día: añadir o actualizar paquetes

```bash
# Importar un paquete nuevo o actualizar uno existente desde AUR
./scripts/aur-import.sh nombre-del-paquete

# Auditar SIEMPRE el PKGBUILD antes de subir
git diff pkgbuilds/

# Subir cambios (GitHub Actions compilará solo el paquete modificado)
git add pkgbuilds/
git commit -m "Add/update nombre-del-paquete"
git push
```

Para comprobar manualmente si hay actualizaciones en AUR:
```bash
./scripts/check-updates.sh
```
