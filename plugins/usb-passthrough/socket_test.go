// SPDX-License-Identifier: Apache-2.0

package main

import (
	"encoding/json"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"runtime"
	"testing"
	"time"
)

func TestRuntimeSocketName(t *testing.T) {
	for dir, want := range map[string]string{
		`\\?\D:\Reims\data\reims-ctl\vms\mac`: "0b9bc89672d9155d.qmp",
		`\\?\D:\苹果\数据\reims-ctl\vms\mac`:      "8fe36778edcf14fd.qmp",
	} {
		if got := runtimeSocketName(dir); got != want {
			t.Fatalf("runtimeSocketName(%q) = %s; want %s", dir, got, want)
		}
	}
}

func TestVMSocketSelection(t *testing.T) {
	t.Chdir(t.TempDir())
	root := "."
	dir := filepath.Join(root, "data", "reims-ctl", "vms", "macos")
	temp := filepath.Join(root, "tmp", "reims-ctl")
	for _, p := range []string{dir, temp} {
		if err := os.MkdirAll(p, 0700); err != nil {
			t.Fatal(err)
		}
	}
	write := func(name string) {
		t.Helper()
		if err := os.WriteFile(name, []byte("fixture"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	canonical := canonicalVMDirectory(dir)
	if canonical == "" {
		t.Fatal("no canonical directory")
	}
	own := filepath.Join(dir, "qmp.sock")
	fallback := filepath.Join(temp, runtimeSocketName(canonical))
	write(filepath.Join(temp, runtimeSocketName("macos")))
	if got := vmSocketPath(root, dir); got != own {
		t.Fatalf("unexpected name-based socket: %s", got)
	}
	write(fallback)
	if got := vmSocketPath(root, dir); got != own {
		t.Fatalf("regular file must not act as the monitor: %s", got)
	}
	if err := os.Remove(fallback); err != nil {
		t.Fatal(err)
	}
	if runtime.GOOS != "windows" {
		// The fallback is Windows-specific.
		return
	}
	listener, err := net.Listen("unix", fallback)
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	if got := vmSocketPath(root, dir); got != fallback {
		t.Fatalf("wrong alternate socket: %s", got)
	}
	// Drive the plugin status path against a fake monitor. Stock usb-redir
	// alone must not be mistaken for QBridge support.
	for driver, want := range map[string]string{"usb-redir": "unsupported", "usb-ip": "ready"} {
		ch := make(chan error, 1)
		go func() { ch <- replyToProbe(listener.(*net.UnixListener), driver) }()
		plugin := &usbPlugin{}
		state, err := plugin.status(t.Context(), vmLocation{qmpPath: vmSocketPath(root, dir), preferencePath: "absent.json"})
		if serverErr := <-ch; err != nil || serverErr != nil || state.Runtime != want || state.Route != nil {
			t.Fatalf("status for %s: %+v, client=%v, server=%v", driver, state, err, serverErr)
		}
	}
	write(own)
	if got := vmSocketPath(root, dir); got != own {
		t.Fatalf("local socket must keep precedence: %s", got)
	}
}

func replyToProbe(listener *net.UnixListener, driver string) error {
	deadline := time.Now().Add(5 * time.Second)
	if err := listener.SetDeadline(deadline); err != nil {
		return err
	}
	conn, err := listener.Accept()
	if err != nil {
		return err
	}
	defer conn.Close()
	if err := conn.SetDeadline(deadline); err != nil {
		return err
	}
	out, in := json.NewEncoder(conn), json.NewDecoder(conn)
	if err := out.Encode(map[string]any{"QMP": struct{}{}}); err != nil {
		return err
	}
	commands := []string{"qmp_capabilities", "qom-list-types"}
	if driver == "usb-ip" {
		commands = append(commands, "qom-list")
	}
	for _, want := range commands {
		var req struct{ Execute string }
		if err := in.Decode(&req); err != nil {
			return err
		}
		if req.Execute != want {
			return fmt.Errorf("unexpected QMP request: %s", req.Execute)
		}
		var reply any = struct{}{}
		switch want {
		case "qom-list-types":
			reply = []map[string]string{{"name": driver}}
		case "qom-list":
			reply = []any{}
		}
		if err := out.Encode(map[string]any{"return": reply}); err != nil {
			return err
		}
	}
	return nil
}
