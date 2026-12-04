// SPDX-License-Identifier: Apache-2.0

package main

import (
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestGuestStandbyActive(t *testing.T) {
	vm := vmLocation{dataRoot: t.TempDir(), name: "macos-tahoe"}
	dir := filepath.Join(vm.dataRoot, "shared", vm.name)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(dir, "Reims-iPhone-USB-session.txt")
	nonce := "0123456789abcdef0123456789abcdef"
	write := func(phase string, offset time.Duration) {
		ts := time.Now().Add(offset).Unix()
		line := fmt.Sprintf("v1 %s %s %d\n", nonce, phase, ts)
		if err := os.WriteFile(path, []byte(line), 0o644); err != nil {
			t.Fatal(err)
		}
	}

	write("ready", 0)
	if !guestStandbyActive(vm) {
		t.Fatal("fresh standby was not detected")
	}
	for _, phase := range []string{"connecting", "connected", "waiting", "busy"} {
		write(phase, 0)
		if !guestStandbyActive(vm) {
			t.Fatalf("fresh %q standby was not detected", phase)
		}
	}
	write("ready", -90*time.Second)
	if guestStandbyActive(vm) {
		t.Fatal("stale session was treated as active")
	}
	// The controller finalizes with a phase the guest no longer parses; that is
	// not a live session.
	write("closed", 0)
	if guestStandbyActive(vm) {
		t.Fatal("closed session was treated as active")
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if guestStandbyActive(vm) {
		t.Fatal("missing session file was treated as active")
	}
}
