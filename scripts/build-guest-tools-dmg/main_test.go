package main

import (
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"testing"
)

func TestBuildDoesNotReplaceOutputCreatedWhilePackaging(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("fake disk-image tool is a POSIX shell script")
	}

	for _, compete := range []bool{false, true} {
		name := "new-output"
		if compete {
			name = "concurrent-output"
		}
		t.Run(name, func(t *testing.T) {
			dir := t.TempDir()
			out := filepath.Join(dir, "guest.dmg")
			license := filepath.Join(dir, "LICENSE")
			tool := filepath.Join(dir, "fake-dmg")
			if err := os.WriteFile(license, []byte("test license"), 0o600); err != nil {
				t.Fatal(err)
			}
			const script = `#!/bin/sh
set -eu
cp "$2" "$3"
if [ "$1" = iso ] && [ -n "$COMPETING_DMG" ]; then
    printf '%s' 'existing image' > "$COMPETING_DMG"
fi
`
			if err := os.WriteFile(tool, []byte(script), 0o700); err != nil {
				t.Fatal(err)
			}
			t.Setenv("COMPETING_DMG", "")
			if compete {
				t.Setenv("COMPETING_DMG", out)
			}

			err := build(tool, out, license)
			if compete {
				if !errors.Is(err, os.ErrExist) {
					t.Fatalf("build error = %v, want output-exists error", err)
				}
				data, err := os.ReadFile(out)
				if err != nil || string(data) != "existing image" {
					t.Fatalf("competing file was overwritten: %q, %v", data, err)
				}
			} else {
				if err != nil {
					t.Fatal(err)
				}
				info, err := os.Stat(out)
				if err != nil || info.Size() == 0 {
					t.Fatalf("new DMG was not published: %v", err)
				}
			}
			left, err := filepath.Glob(filepath.Join(dir, ".reims-guest-dmg-*"))
			if err != nil || len(left) != 0 {
				t.Fatalf("staging directory not cleaned: %v, %v", left, err)
			}
		})
	}
}
