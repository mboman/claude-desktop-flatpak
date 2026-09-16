#!/bin/bash
# Simple Flatpak build for Claude Desktop with bundled Electron

set -e

echo "🔨 Claude Desktop Flatpak Builder (with Electron)"
echo ""

APP_ID="com.anthropic.Claude"
RUNTIME_VERSION="24.08"
ELECTRON_VERSION="32.2.0"  # Latest stable as of Nov 2024
FLATPAK_SCOPE="--user"

# Claude app source.
# Priority: 1) $CLAUDE_DEB_FILE if set, 2) ../claude-desktop legacy paths,
# 3) auto-download latest aaddrick amd64 .deb.
CLAUDE_DEB_URL="${CLAUDE_DEB_URL:-}"
CLAUDE_DEB_FILE="${CLAUDE_DEB_FILE:-claude-desktop.deb}"
CLAUDE_WORK_DIR="tmp/claude-deb"
LEGACY_ASAR="../claude-desktop/build/electron-app/app.asar"
LEGACY_ICON="../claude-desktop/build/claude_6_256x256x32.png"

# Check prerequisites
if ! command -v flatpak &> /dev/null; then
    echo "❌ Error: flatpak is not installed"
    exit 1
fi

for _tool in wget ar tar unzip; do
    if ! command -v "$_tool" &> /dev/null; then
        echo "❌ Error: required tool '$_tool' is not installed"
        exit 1
    fi
done

# Install required runtimes if missing (--user scope avoids the
# "Remote 'flathub' found in multiple installations" prompt)
echo "📦 Checking runtimes..."
if ! flatpak list --user 2>/dev/null | grep -q "org.freedesktop.Platform/.*/${RUNTIME_VERSION}" \
    && ! flatpak list --system 2>/dev/null | grep -q "org.freedesktop.Platform/.*/${RUNTIME_VERSION}"; then
    echo "Installing Platform runtime ${RUNTIME_VERSION} (${FLATPAK_SCOPE#--})..."
    flatpak install ${FLATPAK_SCOPE} -y --noninteractive flathub org.freedesktop.Platform//${RUNTIME_VERSION}
fi

if ! flatpak list --user 2>/dev/null | grep -q "org.electronjs.Electron2.BaseApp/.*/${RUNTIME_VERSION}" \
    && ! flatpak list --system 2>/dev/null | grep -q "org.electronjs.Electron2.BaseApp/.*/${RUNTIME_VERSION}"; then
    echo "Installing Electron BaseApp ${RUNTIME_VERSION} (${FLATPAK_SCOPE#--})..."
    flatpak install ${FLATPAK_SCOPE} -y --noninteractive flathub org.electronjs.Electron2.BaseApp//${RUNTIME_VERSION}
fi

# Clean and create build directory
BUILD_DIR="simple-build"

# Resolve Claude app.asar + icon source BEFORE touching $BUILD_DIR
echo ""
echo "📦 Resolving Claude Desktop sources..."
CLAUDE_ASAR=""
CLAUDE_ICON=""

if [ -f "$LEGACY_ASAR" ]; then
    echo "✓ Using legacy source: $LEGACY_ASAR"
    CLAUDE_ASAR="$LEGACY_ASAR"
    if [ -f "$LEGACY_ICON" ]; then
        CLAUDE_ICON="$LEGACY_ICON"
    else
        echo "⚠️  Legacy icon not found: $LEGACY_ICON (will try .deb fallback)"
    fi
fi

if [ -z "$CLAUDE_ASAR" ] || [ -z "$CLAUDE_ICON" ]; then
    # Need the .deb: explicit URL wins, then cached/local file, then latest GitHub release
    if [ -n "$CLAUDE_DEB_URL" ]; then
        echo "⬇️  Downloading Claude .deb from CLAUDE_DEB_URL..."
        wget --show-progress -O "$CLAUDE_DEB_FILE" "$CLAUDE_DEB_URL"
    elif [ ! -f "$CLAUDE_DEB_FILE" ]; then
        if [ -n "${CLAUDE_DEB_FILE:-}" ] && [ "$CLAUDE_DEB_FILE" != "claude-desktop.deb" ] && [ ! -f "$CLAUDE_DEB_FILE" ]; then
            echo "❌ Error: CLAUDE_DEB_FILE='$CLAUDE_DEB_FILE' not found."
            echo "   Set CLAUDE_DEB_FILE to a local .deb, or leave it unset to auto-download."
            exit 1
        fi
        echo "⬇️  Finding latest Claude Desktop .deb (aaddrick/claude-desktop-debian)..."
        if ! command -v python3 &> /dev/null; then
            echo "❌ Error: python3 is required to resolve the latest release URL."
            echo "   Alternatively download a .deb manually and run:"
            echo "   CLAUDE_DEB_FILE=/path/to/claude.deb sh simple-build.sh"
            echo "   or: CLAUDE_DEB_URL=<direct .deb URL> sh simple-build.sh"
            exit 1
        fi
        DEB_URL="$(python3 -c "
import json, urllib.request
with urllib.request.urlopen('https://api.github.com/repos/aaddrick/claude-desktop-debian/releases/latest') as r:
    data = json.load(r)
for a in data.get('assets', []):
    n = a.get('name', '')
    if n.endswith('_amd64.deb'):
        print(a.get('browser_download_url', ''))
        break
" 2>/dev/null || true)"
        if [ -z "$DEB_URL" ]; then
            echo "❌ Error: could not resolve latest .deb URL from GitHub API."
            echo "   Download one manually from https://github.com/aaddrick/claude-desktop-debian/releases"
            echo "   then run: CLAUDE_DEB_FILE=/path/to/claude.deb sh simple-build.sh"
            exit 1
        fi
        echo "⬇️  Downloading $DEB_URL..."
        wget --show-progress -O "$CLAUDE_DEB_FILE" "$DEB_URL"
    else
        echo "✓ Claude .deb already downloaded: $CLAUDE_DEB_FILE"
    fi

    # Extract with ar+tar (works on SteamOS where dpkg-deb is unavailable)
    echo "  → Extracting $CLAUDE_DEB_FILE..."
    rm -rf "$CLAUDE_WORK_DIR"
    mkdir -p "$CLAUDE_WORK_DIR"
    case "$CLAUDE_DEB_FILE" in
        /*) DEB_ABS="$CLAUDE_DEB_FILE" ;;
        *) DEB_ABS="$(pwd)/$CLAUDE_DEB_FILE" ;;
    esac
    (cd "$CLAUDE_WORK_DIR" && ar x "$DEB_ABS")
    DATA_TAR="$(ls "$CLAUDE_WORK_DIR"/data.tar.* 2>/dev/null | head -1)"
    if [ -z "$DATA_TAR" ]; then
        echo "❌ Error: no data.tar.* found in $CLAUDE_DEB_FILE"
        ls "$CLAUDE_WORK_DIR"
        exit 1
    fi
    tar -xf "$DATA_TAR" -C "$CLAUDE_WORK_DIR"

    if [ -z "$CLAUDE_ASAR" ]; then
        CLAUDE_ASAR="$(find "$CLAUDE_WORK_DIR" -name app.asar | head -1)"
    fi
    if [ -z "$CLAUDE_ICON" ]; then
        # Prefer a large hicolor icon, fall back to any claude png
        CLAUDE_ICON="$(find "$CLAUDE_WORK_DIR" -path "*hicolor*256*.png" -iname "*claude*.png" | head -1)"
        if [ -z "$CLAUDE_ICON" ]; then
            CLAUDE_ICON="$(find "$CLAUDE_WORK_DIR" -iname "*claude*.png" | head -1)"
        fi
    fi
fi

if [ -z "$CLAUDE_ASAR" ] || [ ! -f "$CLAUDE_ASAR" ]; then
    echo "❌ Error: app.asar not found."
    echo "   Checked: $LEGACY_ASAR and extracted .deb contents."
    exit 1
fi
if [ -z "$CLAUDE_ICON" ] || [ ! -f "$CLAUDE_ICON" ]; then
    echo "❌ Error: Claude icon (.png) not found."
    echo "   Checked: $LEGACY_ICON and extracted .deb contents."
    echo "   Contents with png:"
    find "$CLAUDE_WORK_DIR" -iname "*.png" 2>/dev/null | head -10 || true
    exit 1
fi
echo "✓ app.asar: $CLAUDE_ASAR"
echo "✓ icon: $CLAUDE_ICON"
CLAUDE_ASAR_UNPACKED="$(dirname "$CLAUDE_ASAR")/app.asar.unpacked"

# Sources are valid — now it is safe to reset the build directory
rm -rf "$BUILD_DIR"

# Download Electron if not already present
ELECTRON_FILE="electron-v${ELECTRON_VERSION}-linux-x64.zip"
if [ ! -f "$ELECTRON_FILE" ]; then
    echo ""
    echo "⬇️  Downloading Electron ${ELECTRON_VERSION}..."
    wget -q --show-progress "https://github.com/electron/electron/releases/download/v${ELECTRON_VERSION}/${ELECTRON_FILE}"
    if [ $? -ne 0 ]; then
        echo "❌ Failed to download Electron"
        exit 1
    fi
else
    echo "✓ Electron ${ELECTRON_VERSION} already downloaded"
fi

echo ""
echo "📦 Initializing flatpak..."

# Initialize the build directory
flatpak build-init "$BUILD_DIR" \
    ${APP_ID} \
    org.freedesktop.Sdk \
    org.freedesktop.Platform \
    ${RUNTIME_VERSION} \
    --base=org.electronjs.Electron2.BaseApp \
    --base-version=${RUNTIME_VERSION}

echo ""
echo "📁 Setting up application files..."

# Create directory structure
mkdir -p "$BUILD_DIR/files/lib/claude-desktop"
mkdir -p "$BUILD_DIR/files/bin"
mkdir -p "$BUILD_DIR/files/share/applications"
mkdir -p "$BUILD_DIR/files/share/icons/hicolor/256x256/apps"
mkdir -p "$BUILD_DIR/files/share/metainfo"

# Extract Electron
echo "  → Extracting Electron..."
unzip -q "$ELECTRON_FILE" -d "$BUILD_DIR/files/lib/claude-desktop/"

# Copy app.asar
echo "  → Copying app.asar..."
cp "$CLAUDE_ASAR" "$BUILD_DIR/files/lib/claude-desktop/resources/"
if [ -d "$CLAUDE_ASAR_UNPACKED" ]; then
    echo "  → Copying app.asar.unpacked/..."
    cp -a "$CLAUDE_ASAR_UNPACKED" "$BUILD_DIR/files/lib/claude-desktop/resources/"
fi

# Copy icon
echo "  → Copying icon..."
cp "$CLAUDE_ICON" \
   "$BUILD_DIR/files/share/icons/hicolor/256x256/apps/${APP_ID}.png"

# Create launcher script
echo "  → Creating launcher..."
cat > "$BUILD_DIR/files/bin/claude-desktop" << 'EOF'
#!/bin/sh
export TMPDIR="$XDG_RUNTIME_DIR/app/$FLATPAK_ID"
exec zypak-wrapper /app/lib/claude-desktop/electron /app/lib/claude-desktop/resources/app.asar "$@"
EOF
chmod +x "$BUILD_DIR/files/bin/claude-desktop"

# Copy desktop file
echo "  → Installing desktop file..."
cp ${APP_ID}.desktop "$BUILD_DIR/files/share/applications/"

# Copy metainfo
echo "  → Installing metainfo..."
cp ${APP_ID}.metainfo.xml "$BUILD_DIR/files/share/metainfo/"

echo ""
echo "🔧 Finishing build..."

# Finish the flatpak with all permissions
flatpak build-finish "$BUILD_DIR" \
    --share=network \
    --share=ipc \
    --socket=x11 \
    --socket=wayland \
    --socket=pulseaudio \
    --socket=session-bus \
    --device=dri \
    --filesystem=home \
    --filesystem=xdg-config/claude:create \
    --talk-name=org.freedesktop.Notifications \
    --talk-name=org.kde.StatusNotifierWatcher \
    --talk-name=org.freedesktop.portal.FileChooser \
    --command=claude-desktop

# Export to repository
echo "📤 Exporting to repository..."
rm -rf repo
mkdir -p repo
# Local throwaway repo on a nearly-full disk: disable OSTree's
# min-free-space guard (system/user flatpak repos are untouched).
ostree init --repo=repo --mode=archive-z2
ostree config --repo=repo set core.min-free-space-percent 0
flatpak build-export --disable-fsync repo "$BUILD_DIR"

# Create bundle
echo "🎁 Creating bundle..."
flatpak build-bundle repo claude-desktop.flatpak ${APP_ID}

echo ""
echo "✅ Build complete!"
echo ""
echo "📦 Created: claude-desktop.flatpak"
echo "   Size: $(du -h claude-desktop.flatpak | cut -f1)"
echo ""
echo "To update your installation, run:"
echo "  flatpak update --user ${APP_ID}"
echo "  # or reinstall:"
echo "  flatpak uninstall --user ${APP_ID}"
echo "  flatpak install --user claude-desktop.flatpak"
echo ""
echo "To run:"
echo "  flatpak run ${APP_ID}"
echo ""
