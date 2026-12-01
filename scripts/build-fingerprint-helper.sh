#!/bin/zsh
# Builds FingerprintHelper/build/olaz-fingerprint-helper as a universal (arm64 + amd64) binary.
# make-app.sh copies it into the app bundle; without it Olaz falls back to URLSession.
set -euo pipefail
cd "$(dirname "$0")/.."

# Never leave an older binary behind for make-app.sh to ship.
rm -f FingerprintHelper/build/olaz-fingerprint-helper FingerprintHelper/build/THIRD_PARTY_NOTICES.txt

command -v go >/dev/null || { echo "warning: Go toolchain not found — the fingerprint helper is not built; Olaz will use URLSession" >&2; exit 0; }

cd FingerprintHelper
export CGO_ENABLED=0
mkdir -p build
# What Go downloads and caches (1.4 GB) stays in the project, writable, so that deleting build/ deletes it. CI has its own places.
if [[ -z "${CI:-}" ]]; then
    export GOPATH="$PWD/build/go" GOMODCACHE="$PWD/build/go/pkg/mod" GOCACHE="$PWD/build/go/cache" GOFLAGS="${GOFLAGS:-} -modcacherw"
fi
go build -trimpath -ldflags="-s -w" -o build/helper-arm64 .
GOARCH=amd64 go build -trimpath -ldflags="-s -w" -o build/helper-amd64 .
lipo -create -output build/olaz-fingerprint-helper build/helper-arm64 build/helper-amd64
rm build/helper-arm64 build/helper-amd64

# Licences of everything linked into the helper. Homebrew keeps Go's own one level above GOROOT.
go_license="$(go env GOROOT)/LICENSE"
[[ -f "$go_license" ]] || go_license="$(go env GOROOT)/../LICENSE"
{
    echo "Go standard library"; echo; cat "$go_license"
    go list -deps -f '{{with .Module}}{{if not .Main}}{{.Path}} {{.Version}}{{"\t"}}{{.Dir}}{{end}}{{end}}' . | sort -u | while IFS=$'\t' read -r module dir; do
        [[ -n "$module" ]] || continue
        printf '\n\n==== %s ====\n\n' "$module"
        files=("$dir"/(LICENSE|LICENCE|COPYING|NOTICE)*(N))
        if (( ${#files} )); then cat $files; else
            echo "(no licence file in this module)"
            echo "warning: $module ships no licence file" >&2
        fi
    done
} > build/THIRD_PARTY_NOTICES.txt

echo "Built FingerprintHelper/build/olaz-fingerprint-helper ($(du -h build/olaz-fingerprint-helper | cut -f1))"
