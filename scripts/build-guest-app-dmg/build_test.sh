#!/bin/sh
# Exercise the actual publication code with fake macOS tools and a Node.js
# stand-in for the Foundation link call. No signing or mounting is performed.
set -eu
here=$(CDPATH='' cd "$(dirname "$0")" && pwd -P)
work=$(mktemp -d "${TMPDIR:-/tmp}/reims-build-test.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
work=$(CDPATH='' cd "$work" && pwd -P)
cd "$work"
mkdir bin inputs
export FAKE_MAC_BIN="$work/bin"
sed 's|/usr/bin/|"$FAKE_MAC_BIN"/|g' "$here/build.sh" > build.sh
for name in guest-tools.sh Install-Reims-Tools.command LICENSE.txt; do
    printf 'fixture\n' > "inputs/$name"
done
for name in diagnose.sh iphone-session.sh check-update.sh; do : > "$name"; done

cat > bin/fake <<'FAKE'
#!/bin/sh
set -eu
case "${0##*/}" in
    uname) echo Darwin ;;
    osacompile) touch started; mkdir -p "$3/Contents/Resources" ;;
    iconutil) touch "$5" ;;
    plutil|codesign|sips) : ;;
    hdiutil)
        if [ "$1" = create ]; then
            printf 'verified image' > "$9"
        else
            [ "$1" = verify ] && [ -f "$2" ] || exit 1
            case "$scenario" in
                late-file) printf 'other image' > "$out" ;;
                late-link) ln -s missing "$out" ;;
                late-directory) mkdir "$out" ;;
                verify-failed) exit 1 ;;
            esac
        fi ;;
    osascript)
        if [ "$3" != -e ]; then touch "$5"; exit 0; fi
        touch attempted
        {
            cat <<'JS'
const ObjC = {import() {}};
const $ = {NSFileManager: {defaultManager: {
    linkItemAtPathToPathError(src, dst) {
        if (process.env.scenario === "unsupported") return false;
        try { require("node:fs").linkSync(src, dst); return true; }
        catch { return false; }
    }
}}};
JS
            printf '%s\n' "$4" 'run(process.argv.slice(2));'
        } | node - "$5" "$6" ;;
    *) exit 1 ;;
esac
FAKE
chmod +x bin/fake
for tool in uname osacompile iconutil plutil codesign sips hdiutil osascript; do
    ln -s fake "bin/$tool"
done
export PATH="$FAKE_MAC_BIN:$PATH"
for scenario in new existing dangling late-file late-link late-directory unsupported verify-failed; do
    mkdir "$scenario"
    (
        cd "$scenario"
        export scenario out="助手 build.dmg"
        case "$scenario" in
            existing) printf 'other image' > "$out" ;;
            dangling) ln -s missing "$out" ;;
        esac
        if sh ../build.sh ../inputs "$out" > log 2> err; then
            [ "$scenario" = new ] && [ "$(cat log)" = "$out" ] || exit 1
        else
            [ "$scenario" != new ] || { cat err >&2; exit 1; }
            [ ! -s log ]
        fi
        case "$scenario" in
            existing|dangling) [ ! -e started ] ;;
            verify-failed) [ -e started ] && [ ! -e attempted ] || exit 1 ;;
            *) [ -e attempted ] ;;
        esac
        case "$scenario" in
            new) [ "$(cat "$out")" = 'verified image' ] ;;
            existing|late-file) [ "$(cat "$out")" = 'other image' ] ;;
            dangling|late-link) [ "$(readlink "$out")" = missing ] && [ ! -e missing ] || exit 1 ;;
            late-directory) [ -d "$out" ] && [ -z "$(ls -A "$out")" ] || exit 1 ;;
            unsupported|verify-failed) [ ! -e "$out" ] && [ ! -L "$out" ] || exit 1 ;;
        esac
        set -- .reims-guest-app.*
        [ ! -e "$1" ]
        printf 'PASS: %s\n' "$scenario"
    )
done
