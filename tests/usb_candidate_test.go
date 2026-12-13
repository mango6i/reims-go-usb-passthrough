// Copied into the pinned launcher's internal/runtime package by the candidate workflow.
package runtime

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/Nwflower/reims-go/internal/config"
)

func TestUSBCommunityRuntimeImport(t *testing.T) {
	const candidate = "c3f4008-usb1"
	const previous = "2df30ff-usb2"
	cfg := &config.Config{DataRoot: t.TempDir(), ActiveRuntime: previous}
	prior := filepath.Join(cfg.RuntimesDir(), previous)
	if err := os.MkdirAll(prior, 0755); err != nil {
		t.Fatal(err)
	}
	sentinel := filepath.Join(prior, "keep.txt")
	if err := os.WriteFile(sentinel, []byte(previous), 0600); err != nil {
		t.Fatal(err)
	}
	r, err := InstallFromArchive(cfg, os.Getenv("USB_TEST_ZIP"))
	if err != nil {
		t.Fatal(err)
	}
	if r.Commit != candidate || r.Manifest.SuspendCompatID != candidate ||
		r.Manifest.Origin != "third-party" || r.Manifest.Channel != "community" ||
		r.Manifest.VendorQemuCommit != "e117172bfe0b1fd4366c1ab7cc0a6ae1ec259f81" ||
		r.Manifest.FullCommit != "c3f40085662c5d85682df33ac62afc6e7e33a96f" ||
		r.Manifest.MetalCommit != "50b6b515df14434eeaa2319cdca88b501dcbcce5" ||
		r.Manifest.HasCapability(wire2Capability) || sameRuntimeID(candidate, "c3f4008") {
		t.Fatal("wrong runtime identity, components or compatibility declaration")
	}
	if _, err := os.Stat(filepath.Join(r.Dir, "compat", "wire2")); !os.IsNotExist(err) {
		t.Fatal("a community runtime must not republish the official-only compatibility profile")
	}
	for _, name := range []string{"libqbridge.dll", "libusbredirparser-1.dll", "libfdt-1.dll", "qemu-system-x86_64.exe", "reims-vgpu-compile.exe"} {
		if r.Manifest.SHA256["qemu/bin/"+name] == "" {
			t.Errorf("%s is not covered by the import checks", name)
		}
	}
	if contents, err := os.ReadFile(sentinel); err != nil || string(contents) != previous {
		t.Fatal("import touched the prior runtime")
	}
}
