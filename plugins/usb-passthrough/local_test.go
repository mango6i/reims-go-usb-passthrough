// SPDX-License-Identifier: Apache-2.0

package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestParseUSBIPDStateKeepsConnectedDevices(t *testing.T) {
	raw := []byte(`{
	  "Devices": [
	    {
	      "BusId": null,
	      "ClientIPAddress": null,
	      "Description": "Disconnected share",
	      "InstanceId": "USB\\VID_1111&PID_2222\\000000000001",
	      "IsForced": false,
	      "PersistedGuid": "11111111-1111-1111-1111-111111111111",
	      "StubInstanceId": null
	    },
	    {
	      "BusId": "2-2",
	      "ClientIPAddress": null,
	      "Description": "USB Mass Storage Device",
	      "InstanceId": "USB\\VID_30DE&PID_6544\\000000000002",
	      "IsForced": false,
	      "PersistedGuid": null,
	      "StubInstanceId": null
	    },
	    {
	      "BusId": "1-4",
	      "ClientIPAddress": "127.0.0.1",
	      "Description": "USB Input Device",
	      "InstanceId": "USB\\VID_048D&PID_C101\\000000000003",
	      "IsForced": true,
	      "PersistedGuid": "22222222-2222-2222-2222-222222222222",
	      "StubInstanceId": "USB\\VID_30DE&PID_6544\\000000000002"
	    }
	  ]
	}`)
	devices, err := parseUSBIPDState(raw)
	if err != nil {
		t.Fatal(err)
	}
	if len(devices) != 2 {
		t.Fatalf("expected 2 connected devices, got %d", len(devices))
	}
	if devices[0].BusID != "1-4" || devices[1].BusID != "2-2" {
		t.Fatalf("devices were not sorted by bus ID: %+v", devices)
	}
	if devices[0].Vendor != "048d" || devices[0].Product != "c101" {
		t.Fatalf("vendor parsing failed: %+v", devices[0])
	}
	if !devices[0].Shared || !devices[0].Attached {
		t.Fatalf("shared and attached flags were lost: %+v", devices[0])
	}
	if devices[1].Shared || devices[1].Attached {
		t.Fatalf("unshared device was marked shared: %+v", devices[1])
	}
}

func TestFilterPeripheralsDropsInputDevices(t *testing.T) {
	devices := []localDevice{
		{BusID: "1-1", Vendor: "0781", Description: "USB 大容量存储设备"},
		{BusID: "1-2", Vendor: "30de", Description: "USB Mass Storage Device"},
		{BusID: "1-3", Description: "USB 输入设备"},
		{BusID: "1-4", Description: "HID-compliant mouse"},
		{BusID: "1-5", Description: "USB Video Device"},
		{BusID: "1-6", Description: "USB 摄像头"},
		{BusID: "1-7", Description: "Intel(R) Wireless Bluetooth(R)"},
		{BusID: "1-8", Description: "符合 HID 标准的用户控制设备"},
		// The iPhone follows the assistant flow, so it is never offered here.
		{BusID: "1-9", Vendor: "05ac", Description: "Apple Mobile Device (iPhone)"},
	}
	kept := filterPeripherals(devices)
	if len(kept) != 2 {
		t.Fatalf("expected 2 passthrough devices, got %d: %+v", len(kept), kept)
	}
	if kept[0].BusID != "1-1" || kept[1].BusID != "1-2" {
		t.Fatalf("peripheral filter kept the wrong devices: %+v", kept)
	}
}

func TestParseUSBIPDStateAcceptsByteOrderMark(t *testing.T) {
	raw := append([]byte{0xEF, 0xBB, 0xBF}, []byte(`{"Devices":[]}`)...)
	devices, err := parseUSBIPDState(raw)
	if err != nil {
		t.Fatal(err)
	}
	if len(devices) != 0 {
		t.Fatalf("expected no devices, got %+v", devices)
	}
}

func TestParseUSBIPDStateRejectsInvalidJSON(t *testing.T) {
	if _, err := parseUSBIPDState([]byte("not json")); err == nil {
		t.Fatal("expected invalid JSON to fail")
	}
}

func TestLocalControllerPathFallsBackToSibling(t *testing.T) {
	profile := &iphoneHostProfile{Controller: `C:\data\controller-1-2-3\Start-ReimsIPhoneUsb.ps1`}
	if got := localControllerPath(profile); !strings.HasSuffix(got, `\Start-ReimsLocalUsb.ps1`) {
		t.Fatalf("unexpected controller path %q", got)
	}
	profile.LocalController = `C:\data\controller-1-2-3\Start-ReimsLocalUsb.ps1`
	if got := localControllerPath(profile); got != profile.LocalController {
		t.Fatalf("configured controller path was ignored: %q", got)
	}
}

func TestLocalPhaseTerminal(t *testing.T) {
	for phase, want := range map[string]bool{
		"starting": false, "connecting": false, "connected": false, "waiting": false,
		"closed": true, "error": true,
	} {
		if got := isLocalPhaseTerminal(phase); got != want {
			t.Fatalf("isLocalPhaseTerminal(%q) = %v, want %v", phase, got, want)
		}
	}
}

func TestLocalValidationPatterns(t *testing.T) {
	for _, busID := range []string{"1-1", "2-4", "12-9"} {
		if !localBusIDPattern.MatchString(busID) {
			t.Fatalf("valid bus ID %q was rejected", busID)
		}
	}
	for _, busID := range []string{"0-1", "1-0", "1-1-1", "a-1", ""} {
		if localBusIDPattern.MatchString(busID) {
			t.Fatalf("invalid bus ID %q was accepted", busID)
		}
	}
	if got := randomHex(16); !noncePattern.MatchString(got) {
		t.Fatalf("randomHex produced an invalid identifier %q", got)
	}
}

func TestVersionAtLeast(t *testing.T) {
	for _, tc := range []struct {
		got, want string
		ok        bool
	}{
		{"1.7", "1.7", true},
		{"1.7.1", "1.7", true},
		{"1.10", "1.7", true},
		{"2.0", "1.7", true},
		{"1.6", "1.7", false},
		{"1.7", "1.7.1", false},
		{"1.7a", "1.7", false},
		{"", "1.7", false},
	} {
		if got := versionAtLeast(tc.got, tc.want); got != tc.ok {
			t.Fatalf("versionAtLeast(%q, %q) = %v, want %v", tc.got, tc.want, got, tc.ok)
		}
	}
}

func TestAssistantReadyRequiresVersionAndFreshHeartbeat(t *testing.T) {
	share := t.TempDir()
	path := filepath.Join(share, assistantStateFile)
	now := time.Now().Unix()
	for _, tc := range []struct {
		body string
		want bool
	}{
		{fmt.Sprintf("v1 1.8 %d\n", now), true},
		{fmt.Sprintf("v1 1.8.1 %d\n", now), true},
		{fmt.Sprintf("v1 1.7 %d\n", now), false},
		{fmt.Sprintf("v1 1.6 %d\n", now), false},
		{fmt.Sprintf("v1 1.8 %d\n", now-3600), false},
		{fmt.Sprintf("v1 1.8 %d\n", now+3600), false},
		{fmt.Sprintf("v1 x %d\n", now), false},
		{"", false},
	} {
		if err := os.WriteFile(path, []byte(tc.body), 0o644); err != nil {
			t.Fatal(err)
		}
		if got := assistantReady(share); got != tc.want {
			t.Fatalf("assistantReady(%q) = %v, want %v", tc.body, got, tc.want)
		}
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if assistantReady(share) {
		t.Fatal("a missing heartbeat must disable the eject protocol")
	}
}

func TestReadEjectAckMatchesRequestNonce(t *testing.T) {
	share := t.TempDir()
	nonce := "0123456789abcdef0123456789abcdef"
	path := filepath.Join(share, ejectAckName(nonce))
	for _, tc := range []struct {
		body string
		want string
	}{
		{"v1 " + nonce + " ok\n", "ok"},
		{"v1 " + nonce + " busy\n", "busy"},
		{"v1 " + nonce + " missing\n", "missing"},
		{"v1 " + strings.Repeat("f", 32) + " ok\n", ""},
		{"v2 " + nonce + " ok\n", ""},
		{"v1 " + nonce + " unknown\n", ""},
		{"ok", ""},
	} {
		if err := os.WriteFile(path, []byte(tc.body), 0o644); err != nil {
			t.Fatal(err)
		}
		if got := readEjectAck(share, nonce); got != tc.want {
			t.Fatalf("readEjectAck(%q) = %q, want %q", tc.body, got, tc.want)
		}
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if got := readEjectAck(share, nonce); got != "" {
		t.Fatalf("missing ack returned %q", got)
	}
}

func TestWriteShareFileReplacesTarget(t *testing.T) {
	dir := t.TempDir()
	target := filepath.Join(dir, "state.txt")
	if err := os.WriteFile(target, []byte("old"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := writeShareFile(dir, "state.txt", "v1 new\n"); err != nil {
		t.Fatal(err)
	}
	raw, err := os.ReadFile(target)
	if err != nil {
		t.Fatal(err)
	}
	if string(raw) != "v1 new\n" {
		t.Fatalf("share file contains %q", raw)
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	if len(entries) != 1 || entries[0].Name() != "state.txt" {
		t.Fatalf("temporary files were left behind: %+v", entries)
	}
}
