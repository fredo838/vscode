#!/usr/bin/env bash
set -eo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT"

# On Apple Silicon a shell running under Rosetta (an x86_64 terminal, or the
# integrated terminal of an earlier x86_64 build of this very app) makes
# `uname -m` report x86_64, so everything below -- Node, native modules,
# Electron -- would be installed as x86_64 and run emulated. Re-run natively.
if [[ "$(uname -s)" == "Darwin" && "$(sysctl -n sysctl.proc_translated 2>/dev/null)" == "1" ]]; then
	echo "Running under Rosetta; re-running install.sh natively as arm64..."
	exec arch -arm64 /bin/bash "${BASH_SOURCE[0]}" "$@"
fi

case "$(uname -s)" in
	Darwin) NODE_OS=darwin ;;
	Linux) NODE_OS=linux ;;
	*) echo "error: unsupported OS $(uname -s)" >&2; exit 1 ;;
esac
case "$(uname -m)" in
	arm64|aarch64) NODE_ARCH=arm64 ;;
	x86_64) NODE_ARCH=x64 ;;
	*) echo "error: unsupported architecture $(uname -m)" >&2; exit 1 ;;
esac

# Use a repo-local Node matching .nvmrc and the host architecture,
# (re)downloading it when either doesn't match.
NODE_VERSION="$(tr -d '[:space:]' < .nvmrc)"
NODE_DIR="$ROOT/.tools/node${NODE_VERSION%%.*}"
if [[ "$("$NODE_DIR/bin/node" -p 'process.version + "-" + process.arch' 2>/dev/null)" != "v$NODE_VERSION-$NODE_ARCH" ]]; then
	NODE_DIST="node-v$NODE_VERSION-$NODE_OS-$NODE_ARCH"
	echo "Downloading Node.js v$NODE_VERSION into $NODE_DIR..."
	rm -rf "$NODE_DIR"
	mkdir -p "$NODE_DIR"
	curl -fsSL "https://nodejs.org/dist/v$NODE_VERSION/$NODE_DIST.tar.gz" | tar -xz -C "$NODE_DIR" --strip-components=1
fi
export PATH="$NODE_DIR/bin:$PATH"

# Node doesn't trust the macOS keychain, so TLS-intercepting proxies (e.g. Zscaler)
# break postinstall downloads. Hand Node the keychain's certificates explicitly.
if [[ "$OSTYPE" == "darwin"* && -z "${NODE_EXTRA_CA_CERTS:-}" ]]; then
	CA_BUNDLE="$ROOT/.build/macos-ca-bundle.pem"
	mkdir -p "$(dirname "$CA_BUNDLE")"
	security find-certificate -a -p \
		/Library/Keychains/System.keychain \
		"$HOME/Library/Keychains/login.keychain-db" > "$CA_BUNDLE" 2>/dev/null || true
	if [[ -s "$CA_BUNDLE" ]]; then
		export NODE_EXTRA_CA_CERTS="$CA_BUNDLE"
	fi
fi

# The repository installs with pnpm (npm and yarn are refused); use the version package.json pins.
PNPM_VERSION="$(node -p 'require("./package.json").packageManager?.split("@")[1] ?? ""')"
if [[ -z "$PNPM_VERSION" ]]; then
	echo "error: package.json does not pin pnpm in its packageManager field" >&2
	exit 1
fi
if [[ "$(pnpm -v 2>/dev/null)" != "$PNPM_VERSION" ]]; then
	echo "Installing pnpm $PNPM_VERSION into $NODE_DIR..."
	npm install -g --prefix "$NODE_DIR" "pnpm@$PNPM_VERSION"
fi

node -v
pnpm -v

# Native modules and the downloaded Electron are built for one architecture,
# and neither pnpm nor `pnpm run electron` notices when that changes. Record
# the architecture each install was made for, and start clean on a mismatch
# (or when no record exists yet, since an unrecorded install may be wrong).
ARCH_MARKER="$ROOT/node_modules/.install-arch"
if [[ -d node_modules || -d .build/electron ]] && [[ "$(cat "$ARCH_MARKER" 2>/dev/null)" != "$NODE_OS-$NODE_ARCH" ]]; then
	echo "Existing install is not recorded as $NODE_OS-$NODE_ARCH; removing node_modules and .build/electron..."
	rm -rf node_modules .build/electron
fi
# A node_modules left by an earlier npm install is replaced without an interactive prompt.
pnpm install --config.confirmModulesPurge=false "$@"
pnpm run compile
pnpm run electron
echo "$NODE_OS-$NODE_ARCH" > "$ARCH_MARKER"

# Electron's setuid sandbox helper must be owned by root with mode 4755,
# but npm/electron always extracts it owned by the current user.
if [[ "$OSTYPE" != "darwin"* && -f ".build/electron/chrome-sandbox" ]]; then
	sudo chown root:root ".build/electron/chrome-sandbox"
	sudo chmod 4755 ".build/electron/chrome-sandbox"
fi

# Sign the app with a stable local identity so macOS Keychain doesn't
# re-prompt for safe storage access on every rebuild.
if [[ "$OSTYPE" == "darwin"* ]]; then
	bash "$ROOT/scripts/codesign-local.sh"
fi
