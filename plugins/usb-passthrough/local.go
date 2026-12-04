// SPDX-License-Identifier: Apache-2.0

package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/Nwflower/reims-go/internal/qmp"
)

const (
	localSessionVersion = 1
	// The controller binds the driver, starts the exporter and lets the first
	// usbip import settle before it reports a phase, so allow a slow start.
	localStartTimeout = 55 * time.Second
	// Assistant 1.8 ejects the passed-through disk before the route drops. The
	// request and answer travel as files in the synced share, which lags seconds
	// each way, so each attempt uses its own file names and a long deadline.
	guestAssistantMinVersion = "1.8"
	assistantStateFile       = "Reims-USB-Assistant.txt"
	ejectNamePrefix          = "Reims-USB-Eject-"
	guestEjectTimeout        = 30 * time.Second
)

var (
	vendorPattern     = regexp.MustCompile(`(?i)VID_([0-9A-F]{4})&PID_([0-9A-F]{4})`)
	noncePattern      = regexp.MustCompile(`^[0-9a-f]{32}$`)
	localBusIDPattern = regexp.MustCompile(`^[1-9][0-9]?-[1-9][0-9]?$`)
	// The local picker only offers devices worth passing through. usbipd state
	// exposes no USB class, so skip keyboards, mice, cameras and Bluetooth by
	// their localized friendly names.
	peripheralPattern = regexp.MustCompile(`(?i)键盘|鼠标|输入设备|用户控制|摄像头|相机|视频设备|蓝牙|keyboard|mouse|pointing device|input device|consumer control|hid|camera|webcam|video device|bluetooth`)
	// Apple vendor ID; the iPhone reaches the VM through the assistant flow.
	appleVendor = "05ac"
)

type localDevice struct {
	BusID       string `json:"bus_id"`
	Vendor      string `json:"vendor"`
	Product     string `json:"product"`
	Description string `json:"description"`
	Shared      bool   `json:"shared"`
	Attached    bool   `json:"attached"`
}

type localSession struct {
	V              int      `json:"v"`
	Nonce          string   `json:"nonce"`
	Phase          string   `json:"phase"`
	Code           string   `json:"code"`
	Message        string   `json:"message"`
	BusID          string   `json:"busid"`
	Vendor         string   `json:"vendor"`
	Product        string   `json:"product"`
	Port           uint16   `json:"port"`
	PID            int      `json:"pid"`
	ExporterPID    int      `json:"exporter_pid"`
	BoundByUs      bool     `json:"bound_by_us"`
	StoppedService bool     `json:"stopped_service"`
	CleanupErrors  []string `json:"cleanup_errors"`
	TS             int64    `json:"ts"`
	// Running is filled in from the host broker when the panel asks for status.
	Running bool `json:"running,omitempty"`
}

type usbipdState struct {
	Devices []usbipdDevice `json:"Devices"`
}

type usbipdDevice struct {
	BusID           *string `json:"BusId"`
	ClientIPAddress *string `json:"ClientIPAddress"`
	Description     string  `json:"Description"`
	InstanceID      string  `json:"InstanceId"`
	PersistedGUID   *string `json:"PersistedGuid"`
	StubInstanceID  *string `json:"StubInstanceId"`
}

func (p *usbPlugin) localPaths(vm vmLocation) (state string, release string) {
	base := "local-" + strings.ToLower(vm.name)
	return filepath.Join(filepath.Dir(vm.preferencePath), base+".json"),
		filepath.Join(filepath.Dir(vm.preferencePath), base+".release")
}

func (p *usbPlugin) readLocalSession(vm vmLocation) (*localSession, error) {
	state, _ := p.localPaths(vm)
	raw, err := os.ReadFile(state)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var session localSession
	if err := json.Unmarshal(raw, &session); err != nil {
		return nil, fmt.Errorf("invalid local USB session: %w", err)
	}
	if session.V != localSessionVersion || !noncePattern.MatchString(session.Nonce) || session.Phase == "" {
		return nil, errors.New("invalid local USB session record")
	}
	return &session, nil
}

func (p *usbPlugin) deleteLocalSession(vm vmLocation) error {
	state, release := p.localPaths(vm)
	err := os.Remove(state)
	if errors.Is(err, os.ErrNotExist) {
		err = nil
	}
	releaseErr := os.Remove(release)
	if errors.Is(releaseErr, os.ErrNotExist) {
		releaseErr = nil
	}
	return errors.Join(err, releaseErr)
}

func (p *usbPlugin) localProfile(vm vmLocation) (*iphoneHostProfile, error) {
	profile, err := readIPhoneProfile(filepath.Dir(vm.preferencePath), vm.name)
	if err != nil {
		return nil, err
	}
	if profile == nil {
		return nil, p.localizedError("err.profile")
	}
	return profile, nil
}

func (p *usbPlugin) localDevices(ctx context.Context, vm vmLocation) ([]localDevice, error) {
	profile, err := p.localProfile(vm)
	if err != nil {
		return nil, err
	}
	if _, err := os.Stat(profile.Exporter); err != nil {
		return nil, fmt.Errorf("%s (%w)", p.server.T("err.profile", nil), err)
	}
	raw, err := runExporter(ctx, profile.Exporter, profile.DotNetRoot, "state")
	if err != nil {
		return nil, fmt.Errorf("%s (%w)", p.server.T("err.localExporter", nil), err)
	}
	devices, err := parseUSBIPDState(raw)
	if err != nil {
		return nil, err
	}
	return filterPeripherals(devices), nil
}

// filterPeripherals drops keyboards, mice, cameras and Bluetooth radios so the
// local picker lists only devices intended for passthrough. Apple devices are
// served by the macOS assistant's scoped capture, not this share flow, so they
// stay out of the picker and surface only in the exported list once attached.
func filterPeripherals(devices []localDevice) []localDevice {
	kept := make([]localDevice, 0, len(devices))
	for _, device := range devices {
		if peripheralPattern.MatchString(device.Description) || device.Vendor == appleVendor {
			continue
		}
		kept = append(kept, device)
	}
	return kept
}

func parseUSBIPDState(raw []byte) ([]localDevice, error) {
	raw = bytes.TrimPrefix(raw, []byte{0xEF, 0xBB, 0xBF})
	var state usbipdState
	if err := json.Unmarshal(raw, &state); err != nil {
		return nil, fmt.Errorf("invalid usbipd state: %w", err)
	}
	devices := make([]localDevice, 0, len(state.Devices))
	for _, device := range state.Devices {
		if device.BusID == nil || *device.BusID == "" {
			// Persisted devices that are disconnected until they have a bus ID.
			continue
		}
		vendor, product := "", ""
		if match := vendorPattern.FindStringSubmatch(device.InstanceID); match != nil {
			vendor, product = strings.ToLower(match[1]), strings.ToLower(match[2])
		}
		devices = append(devices, localDevice{
			BusID:       *device.BusID,
			Vendor:      vendor,
			Product:     product,
			Description: device.Description,
			Shared:      device.PersistedGUID != nil,
			Attached:    device.ClientIPAddress != nil,
		})
	}
	sort.Slice(devices, func(i, j int) bool {
		if devices[i].BusID == devices[j].BusID {
			return devices[i].Description < devices[j].Description
		}
		return devices[i].BusID < devices[j].BusID
	})
	return devices, nil
}

func (p *usbPlugin) startLocal(ctx context.Context, vm vmLocation, args commandArgs) (*localSession, error) {
	port, err := p.parsePort(args.Port)
	if err != nil {
		return nil, err
	}
	if !localBusIDPattern.MatchString(args.BusID) || len(args.Vendor) != 4 {
		return nil, p.localizedError("err.device")
	}
	if _, err := strconv.ParseUint(args.Vendor, 16, 16); err != nil {
		return nil, p.localizedError("err.device")
	}
	profile, err := p.localProfile(vm)
	if err != nil {
		return nil, err
	}
	controller := localControllerPath(profile)
	if info, err := os.Stat(controller); err != nil || !info.Mode().IsRegular() {
		return nil, p.localizedError("err.controller_file")
	}
	if existing, err := p.readLocalSession(vm); err != nil {
		return nil, err
	} else if existing != nil && !isLocalPhaseTerminal(existing.Phase) {
		return nil, p.localizedError("err.active")
	}

	if err := p.requireRouteFree(ctx, vm); err != nil {
		return nil, err
	}
	vmPID, err := p.runningVMPID(vm)
	if err != nil {
		return nil, err
	}
	powershell := profile.PowerShell
	if powershell == "" {
		powershell, err = exec.LookPath("pwsh.exe")
		if err != nil {
			return nil, errors.New("local USB: PowerShell 7 is required")
		}
	}
	logArgs := []string{"-NoLogo", "-NoProfile", "-NonInteractive", "-File", controller,
		"-DataRoot", vm.dataRoot, "-VMName", vm.name, "-ExpectedVmPid", strconv.Itoa(vmPID),
		"-Exporter", profile.Exporter, "-BusId", args.BusID, "-Vendor", args.Vendor,
		"-Port", strconv.Itoa(int(port)), "-ManagedPlugin"}
	if profile.DotNetRoot != "" {
		logArgs = append(logArgs, "-DotNetRoot", profile.DotNetRoot)
	}
	// Drop a terminal record from an earlier session so the wait loop cannot
	// mistake it for the controller that is about to start.
	statePath, _ := p.localPaths(vm)
	if err := os.Remove(statePath); err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	var response struct {
		PID int
	}
	err = p.server.CallHost(ctx, "host/vm.spawn", map[string]any{
		"vm_name": vm.name, "exe_path": powershell, "args": logArgs, "work_dir": filepath.Dir(controller),
	}, &response)
	if err != nil {
		return nil, fmt.Errorf("start the local USB controller: %w", err)
	}
	return p.waitLocalSession(ctx, vm, response.PID)
}

func localControllerPath(profile *iphoneHostProfile) string {
	if profile.LocalController != "" {
		return profile.LocalController
	}
	return filepath.Join(filepath.Dir(profile.Controller), "Start-ReimsLocalUsb.ps1")
}

func (p *usbPlugin) requireRouteFree(ctx context.Context, vm vmLocation) error {
	conn, err := qmp.Dial(ctx, "unix", vm.qmpPath)
	if err != nil {
		return fmt.Errorf("%s (%w)", p.server.T("err.qmp", nil), err)
	}
	defer conn.Close()
	supported, err := conn.USBIPSupported()
	if err != nil {
		return err
	}
	if !supported {
		return p.localizedError("err.runtime")
	}
	route, err := conn.USBIPRoute()
	if err != nil {
		return err
	}
	if route != nil {
		return p.localizedError("err.active")
	}
	return nil
}

func (p *usbPlugin) runningVMPID(vm vmLocation) (int, error) {
	pidBytes, err := os.ReadFile(filepath.Join(filepath.Dir(vm.qmpPath), "qemu.pid"))
	if err != nil {
		return 0, fmt.Errorf("%s (%w)", p.server.T("err.qmp", nil), err)
	}
	pid, err := strconv.Atoi(strings.TrimSpace(string(pidBytes)))
	if err != nil || pid <= 0 {
		return 0, p.localizedError("err.qmp")
	}
	return pid, nil
}

func (p *usbPlugin) waitLocalSession(ctx context.Context, vm vmLocation, controllerPID int) (*localSession, error) {
	deadline := time.Now().Add(localStartTimeout)
	for {
		session, err := p.readLocalSession(vm)
		if err != nil {
			return nil, err
		}
		if session != nil {
			switch session.Phase {
			case "connected", "waiting":
				return session, nil
			case "error":
				return nil, p.localSessionError(session)
			}
		}
		if time.Now().After(deadline) || ctx.Err() != nil {
			if controllerPID > 0 {
				running, checkErr := p.server.IsVMProcessRunning(ctx, controllerPID)
				if checkErr == nil && !running {
					return nil, p.localizedError("err.controller")
				}
			}
			return nil, p.localizedError("err.controller")
		}
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-time.After(250 * time.Millisecond):
		}
	}
}

func isLocalPhaseTerminal(phase string) bool {
	return phase == "closed" || phase == "error"
}

func (p *usbPlugin) localSessionError(session *localSession) error {
	keys := map[string]string{
		"permission": "err.permission",
		"vm":         "err.qmp",
		"runtime":    "err.runtime",
		"route":      "err.active",
		"driver":     "err.driver",
		"busy":       "err.busy",
		"service":    "err.service",
		"port":       "err.portBusy",
		"missing":    "err.device_changed",
		"device":     "err.device",
		"bind":       "err.bind",
		"export":     "err.export",
		"attach":     "err.attach",
	}
	values := map[string]any{"port": session.Port, "message": session.Message, "bus": session.BusID}
	if key, ok := keys[session.Code]; ok {
		return errors.New(p.server.T(key, values))
	}
	return errors.New(p.server.T("err.local", values))
}

// shareDir is the ReimsShare directory as Windows sees it. The guest assistant
// reads the eject protocol from the same directory.
func (p *usbPlugin) shareDir(vm vmLocation) string {
	return filepath.Join(vm.dataRoot, "shared", vm.name)
}

// assistantReady reports whether the guest assistant advertised the eject
// protocol recently. Assistants before 1.8 do not answer this handshake, so
// their sessions keep the immediate release behavior.
func assistantReady(share string) bool {
	raw, err := os.ReadFile(filepath.Join(share, assistantStateFile))
	if err != nil {
		return false
	}
	fields := strings.Fields(string(raw))
	if len(fields) != 3 || fields[0] != "v1" || !versionAtLeast(fields[1], guestAssistantMinVersion) {
		return false
	}
	ts, err := strconv.ParseInt(fields[2], 10, 64)
	if err != nil {
		return false
	}
	// The heartbeat refreshes every 20 s. Allowing ten minutes tolerates clock
	// drift while still ignoring an assistant that was closed long ago.
	now := time.Now().Unix()
	return ts >= now-600 && ts <= now+600
}

func versionAtLeast(got, want string) bool {
	parse := func(text string) [3]int {
		var parts [3]int
		for i, piece := range strings.SplitN(text, ".", 3) {
			value, err := strconv.Atoi(piece)
			if err != nil {
				return [3]int{-1, -1, -1}
			}
			parts[i] = value
		}
		return parts
	}
	g, w := parse(got), parse(want)
	for i := range g {
		if g[i] != w[i] {
			return g[i] > w[i]
		}
	}
	return true
}

// ejectGuestDisk asks the guest assistant to unmount the passed-through disk
// before QEMU drops the route; a mounted volume that disappears with the route
// looks like a sudden unplug in macOS. A nil result lets the release continue.
func (p *usbPlugin) ejectGuestDisk(ctx context.Context, vm vmLocation, session *localSession) error {
	if session.Vendor == "" || session.Product == "" {
		fmt.Fprintln(os.Stderr, "guest eject: skipped, the local session records no device IDs")
		return nil
	}
	share := p.shareDir(vm)
	if !assistantReady(share) {
		fmt.Fprintln(os.Stderr, "guest eject: skipped, no recent USB assistant heartbeat")
		return nil
	}
	nonce := randomHex(16)
	requestPath := filepath.Join(share, ejectRequestName(nonce))
	ackPath := filepath.Join(share, ejectAckName(nonce))
	cleanStaleEjectFiles(share)
	if err := writeShareFile(share, ejectRequestName(nonce), fmt.Sprintf("v1 %s %s:%s %d\n", nonce, session.Vendor, session.Product, time.Now().Unix())); err != nil {
		fmt.Fprintln(os.Stderr, "guest eject: skipped, cannot write the request:", err)
		return nil
	}
	fmt.Fprintf(os.Stderr, "guest eject: requested %s:%s\n", session.Vendor, session.Product)
	defer os.Remove(requestPath)
	defer os.Remove(ackPath)
	started := time.Now()
	deadline := started.Add(guestEjectTimeout)
	for {
		switch readEjectAck(share, nonce) {
		case "ok", "missing":
			fmt.Fprintf(os.Stderr, "guest eject: done after %s\n", time.Since(started).Round(100*time.Millisecond))
			return nil
		case "busy":
			fmt.Fprintf(os.Stderr, "guest eject: busy after %s\n", time.Since(started).Round(100*time.Millisecond))
			return p.localizedError("err.ejectBusy")
		}
		if time.Now().After(deadline) {
			fmt.Fprintf(os.Stderr, "guest eject: no answer within %s\n", guestEjectTimeout)
			return p.localizedError("err.ejectTimeout")
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(200 * time.Millisecond):
		}
	}
}

func ejectRequestName(nonce string) string {
	return ejectNamePrefix + "request-" + nonce + ".txt"
}

func ejectAckName(nonce string) string {
	return ejectNamePrefix + "ack-" + nonce + ".txt"
}

// cleanStaleEjectFiles keeps the shared folder tidy. The guest assistant may
// re-upload copies of older names, so old records can reappear.
func cleanStaleEjectFiles(share string) {
	entries, err := os.ReadDir(share)
	if err != nil {
		return
	}
	cutoff := time.Now().Add(-time.Hour)
	for _, entry := range entries {
		if entry.IsDir() || !strings.HasPrefix(entry.Name(), ejectNamePrefix) {
			continue
		}
		info, err := entry.Info()
		if err != nil || info.ModTime().After(cutoff) {
			continue
		}
		_ = os.Remove(filepath.Join(share, entry.Name()))
	}
}

func readEjectAck(share, nonce string) string {
	raw, err := os.ReadFile(filepath.Join(share, ejectAckName(nonce)))
	if err != nil {
		return ""
	}
	fields := strings.Fields(string(raw))
	if len(fields) != 3 || fields[0] != "v1" || fields[1] != nonce {
		return ""
	}
	switch fields[2] {
	case "ok", "busy", "missing":
		return fields[2]
	}
	return ""
}

func writeShareFile(dir, name, content string) error {
	tmp, err := os.CreateTemp(dir, ".reims-usb-*.tmp")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	_, writeErr := tmp.WriteString(content)
	if err := errors.Join(writeErr, tmp.Close()); err != nil {
		return err
	}
	return os.Rename(tmp.Name(), filepath.Join(dir, name))
}

func (p *usbPlugin) releaseLocal(ctx context.Context, vm vmLocation) error {
	session, err := p.readLocalSession(vm)
	if err != nil || session == nil {
		return err
	}
	_, releasePath := p.localPaths(vm)
	request := fmt.Sprintf("v1 %s %s release\n", session.Nonce, randomHex(16))
	if err := os.WriteFile(releasePath, []byte(request), 0o644); err != nil {
		return err
	}
	if !session.BoundByUs || session.PID <= 0 {
		return nil
	}
	running, err := p.server.IsVMProcessRunning(ctx, session.PID)
	if err != nil || running || portListening(session.Port) {
		// A live controller owns the cleanup and can still read the request.
		return nil
	}
	// The controller died without its cleanup block. Restore what it recorded.
	profile, err := p.localProfile(vm)
	if err != nil {
		fmt.Fprintln(os.Stderr, "local USB cleanup:", err)
		return nil
	}
	_, unbindErr := runExporter(ctx, profile.Exporter, profile.DotNetRoot, "unbind", "--busid", session.BusID)
	if session.StoppedService {
		if err := startIdleService(ctx); err != nil {
			fmt.Fprintln(os.Stderr, "restore the usbipd service:", err)
		}
	}
	return unbindErr
}

func portListening(port uint16) bool {
	conn, err := net.DialTimeout("tcp4", net.JoinHostPort("127.0.0.1", strconv.Itoa(int(port))), 300*time.Millisecond)
	if err != nil {
		return false
	}
	_ = conn.Close()
	return true
}

func randomHex(n int) string {
	buf := make([]byte, n)
	if _, err := rand.Read(buf); err != nil {
		fmt.Fprintln(os.Stderr, "generate a request identifier:", err)
		for i := range buf {
			buf[i] = byte(time.Now().UnixNano() >> (8 * uint(i%8)))
		}
	}
	return hex.EncodeToString(buf)
}
