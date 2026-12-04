package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/Nwflower/reims-go/internal/qmp"
	"github.com/Nwflower/reims-go/pkg/pluginsdk"
)

const (
	pluginID       = "reimscommunity.usb-passthrough"
	macOSDriver    = "builtin.driver.reims-macos"
	authorHomepage = "https://github.com/mango6i/reims-go-usb-passthrough"
)

var vmNamePattern = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$`)

type commandArgs struct {
	VM     string `json:"vm"`
	Port   string `json:"port"`
	BusID  string `json:"bus_id"`
	Vendor string `json:"vendor"`
}

type connectionStatus struct {
	Runtime string               `json:"runtime"`
	Route   *qmp.USBIPRouteState `json:"route,omitempty"`
	Saved   *qmp.USBIPOptions    `json:"saved,omitempty"`
	Local   *localSession        `json:"local,omitempty"`
}

type usbPlugin struct {
	server      *pluginsdk.Server
	controllers map[string]hostController
	// QEMU's QMP socket admits one client at a time. A start hook and a panel
	// command can otherwise race when changing the same route.
	mu sync.Mutex
}

func main() {
	server := pluginsdk.New()
	p := &usbPlugin{server: server}
	server.Handle("command/invoke", p.runCommand)
	server.Handle("hook/vm.afterStart", p.afterStart)
	server.Handle("hook/vm.afterStop", p.afterStop)
	server.Handle("hook/vm.deleted", p.afterDelete)
	if err := server.Serve(context.Background()); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

func (p *usbPlugin) runCommand(ctx context.Context, raw json.RawMessage) (any, error) {
	var req struct {
		Command string      `json:"command"`
		Args    commandArgs `json:"args"`
	}
	if err := json.Unmarshal(raw, &req); err != nil {
		return nil, err
	}
	if req.Command == "open-author-homepage" {
		return nil, openAuthorHomepage()
	}
	// local-start waits for the controller's first phase, which can include a
	// slow first usbip import; keep the ceiling above the controller deadline.
	ctx, cancel := context.WithTimeout(ctx, 70*time.Second)
	defer cancel()

	if req.Command == "devices" {
		port, err := p.parsePort(req.Args.Port)
		if err != nil {
			return nil, err
		}
		return p.listDevices(ctx, port)
	}

	vm, err := p.resolveVM(req.Args.VM)
	if err != nil {
		return nil, err
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	switch req.Command {
	case "guest-start":
		return p.startGuestController(ctx, vm, 0, true)
	case "status":
		return p.status(ctx, vm)
	case "local-devices":
		return p.localDevices(ctx, vm)
	case "local-start":
		return p.startLocal(ctx, vm, req.Args)
	case "attach", "save":
		opts, err := p.validateSelection(ctx, req.Args)
		if err != nil {
			return nil, err
		}
		if req.Command == "save" {
			return opts, writePreference(vm.preferencePath, opts)
		}
		return p.attach(ctx, vm, opts, false)
	case "detach":
		return p.detach(ctx, vm)
	case "forget":
		return nil, clearPreference(vm.preferencePath)
	default:
		return nil, fmt.Errorf("unknown USB plugin command %q", req.Command)
	}
}

type vmLocation struct {
	dataRoot       string
	name           string
	qmpPath        string
	preferencePath string
}

// The v1 Sidecar API provides the plugin data directory but no QMP broker.
// Use the existing local AF_UNIX socket layout for stock v0.2.10. The plugin
// never reads VM configuration, the guest disk, or machine identifiers.
func (p *usbPlugin) resolveVM(name string) (vmLocation, error) {
	if !vmNamePattern.MatchString(name) {
		return vmLocation{}, p.localizedError("err.vm")
	}
	info := p.server.InitInfo()
	dataDir := filepath.Clean(info.DataDir)
	pluginData := filepath.Dir(dataDir)
	pluginsDir := filepath.Dir(pluginData)
	if info.PluginID != pluginID || !filepath.IsAbs(dataDir) ||
		filepath.Base(dataDir) != pluginID || filepath.Base(pluginData) != "data" || filepath.Base(pluginsDir) != "plugins" {
		return vmLocation{}, p.localizedError("err.layout")
	}
	vmDir := filepath.Join(filepath.Dir(pluginsDir), "data", "reims-ctl", "vms", name)
	return vmLocation{
		dataRoot:       filepath.Dir(pluginsDir),
		name:           name,
		qmpPath:        qmp.SocketPath(vmDir),
		preferencePath: filepath.Join(dataDir, "usb-"+strings.ToLower(name)+".json"),
	}, nil
}

func (p *usbPlugin) parsePort(portText string) (uint16, error) {
	if portText == "" {
		return defaultUSBIPPort, nil
	}
	port, err := strconv.ParseUint(portText, 10, 16)
	if err != nil || port == 0 {
		return 0, p.localizedError("err.port")
	}
	return uint16(port), nil
}

func (p *usbPlugin) listDevices(ctx context.Context, port uint16) ([]exportedDevice, error) {
	devices, err := exportedDevices(ctx, port)
	if err != nil {
		return nil, fmt.Errorf("%s (%w)", p.server.T("err.exporter", map[string]any{"port": port}), err)
	}
	return devices, nil
}

func (p *usbPlugin) validateSelection(ctx context.Context, args commandArgs) (qmp.USBIPOptions, error) {
	port, err := p.parsePort(args.Port)
	if err != nil {
		return qmp.USBIPOptions{}, err
	}
	vendor, err := strconv.ParseUint(args.Vendor, 16, 16)
	opts := qmp.USBIPOptions{BusID: args.BusID, TCPPort: port, VendorID: uint16(vendor)}
	if err != nil || len(args.Vendor) != 4 || opts.Validate() != nil {
		return qmp.USBIPOptions{}, p.localizedError("err.device")
	}
	return opts, p.checkExport(ctx, opts)
}

func (p *usbPlugin) checkExport(ctx context.Context, opts qmp.USBIPOptions) error {
	devices, err := p.listDevices(ctx, opts.TCPPort)
	if err != nil {
		return err
	}
	vendor := fmt.Sprintf("%04x", opts.VendorID)
	for _, device := range devices {
		if device.BusID == opts.BusID && device.Vendor == vendor && device.Configurations > 0 {
			return nil
		}
	}
	return p.localizedError("err.device_changed")
}

func (p *usbPlugin) status(ctx context.Context, vm vmLocation) (connectionStatus, error) {
	result := connectionStatus{Runtime: "offline"}
	var err error
	result.Saved, err = readPreference(vm.preferencePath)
	if err != nil {
		return result, err
	}
	result.Local, err = p.readLocalSession(vm)
	if err != nil {
		return result, err
	}
	if result.Local != nil && !isLocalPhaseTerminal(result.Local.Phase) {
		if running, checkErr := p.server.IsVMProcessRunning(ctx, result.Local.PID); checkErr == nil {
			result.Local.Running = running
		}
	}
	conn, err := qmp.Dial(ctx, "unix", vm.qmpPath)
	if err != nil {
		return result, nil
	}
	defer conn.Close()
	supported, err := conn.USBIPSupported()
	if err != nil {
		return result, err
	}
	result.Runtime = "unsupported"
	if supported {
		result.Runtime = "ready"
		result.Route, err = conn.USBIPRoute()
	}
	return result, err
}

func (p *usbPlugin) attach(ctx context.Context, vm vmLocation, opts qmp.USBIPOptions, automatic bool) (any, error) {
	conn, err := qmp.Dial(ctx, "unix", vm.qmpPath)
	if err != nil {
		return nil, fmt.Errorf("%s (%w)", p.server.T("err.qmp", nil), err)
	}
	defer conn.Close()
	supported, err := conn.USBIPSupported()
	if err != nil {
		return nil, err
	}
	if !supported {
		return nil, p.localizedError("err.runtime")
	}
	current, err := conn.USBIPRoute()
	if err != nil {
		return nil, err
	}
	if current != nil {
		if automatic {
			return current, nil
		}
		return nil, p.localizedError("err.active")
	}
	if err := conn.AttachUSBIP(opts); err != nil {
		return nil, err
	}
	fmt.Fprintf(os.Stderr, "USB/IP route requested on 127.0.0.1:%d bus %s vendor %04x\n", opts.TCPPort, opts.BusID, opts.VendorID)
	return conn.USBIPRoute()
}

func (p *usbPlugin) detach(ctx context.Context, vm vmLocation) (*qmp.USBIPRouteState, error) {
	session, err := p.readLocalSession(vm)
	if err != nil {
		return nil, err
	}
	if session != nil && !isLocalPhaseTerminal(session.Phase) {
		// Let macOS unmount the disk before QEMU drops the route. A failed
		// unmount aborts the release so a mounted volume is never yanked.
		if err := p.ejectGuestDisk(ctx, vm, session); err != nil {
			return nil, err
		}
	}
	conn, err := qmp.Dial(ctx, "unix", vm.qmpPath)
	if err != nil {
		return nil, fmt.Errorf("%s (%w)", p.server.T("err.qmp", nil), err)
	}
	defer conn.Close()
	current, err := conn.USBIPRoute()
	if err != nil {
		return nil, err
	}
	if current == nil {
		return nil, p.releaseLocal(ctx, vm)
	}
	if err := conn.DetachUSBIP(); err != nil {
		return nil, err
	}
	fmt.Fprintln(os.Stderr, "USB/IP route release requested")
	state, err := conn.USBIPRoute()
	return state, errors.Join(err, p.releaseLocal(ctx, vm))
}

func (p *usbPlugin) afterStart(ctx context.Context, raw json.RawMessage) (any, error) {
	var event struct {
		VMName   string `json:"vm_name"`
		DriverID string `json:"driver_id"`
		PID      int    `json:"pid"`
	}
	if err := json.Unmarshal(raw, &event); err != nil {
		return nil, err
	}
	if event.DriverID != macOSDriver {
		return nil, nil
	}
	vm, err := p.resolveVM(event.VMName)
	if err != nil {
		return nil, err
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	_, controllerErr := p.startGuestController(ctx, vm, event.PID, false)
	opts, err := readPreference(vm.preferencePath)
	if err != nil || opts == nil {
		return nil, errors.Join(err, controllerErr)
	}
	if err := p.checkExport(ctx, *opts); err != nil {
		return nil, errors.Join(err, controllerErr)
	}
	result, err := p.attach(ctx, vm, *opts, true)
	return result, errors.Join(err, controllerErr)
}

// afterStop lets a pending local session restore the Windows USB stack even if
// the controller missed the QEMU shutdown.
func (p *usbPlugin) afterStop(ctx context.Context, raw json.RawMessage) (any, error) {
	var event struct {
		VMName string `json:"vm_name"`
	}
	if err := json.Unmarshal(raw, &event); err != nil {
		return nil, err
	}
	vm, err := p.resolveVM(event.VMName)
	if err != nil {
		return nil, err
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	return nil, p.releaseLocal(ctx, vm)
}

func (p *usbPlugin) afterDelete(_ context.Context, raw json.RawMessage) (any, error) {
	var event struct {
		VMName string `json:"vm_name"`
	}
	if err := json.Unmarshal(raw, &event); err != nil {
		return nil, err
	}
	vm, err := p.resolveVM(event.VMName)
	if err != nil {
		return nil, err
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	delete(p.controllers, vm.name)
	return nil, errors.Join(clearPreference(vm.preferencePath), p.deleteLocalSession(vm))
}

func (p *usbPlugin) localizedError(key string) error {
	return errors.New(p.server.T(key, nil))
}

func readPreference(path string) (*qmp.USBIPOptions, error) {
	raw, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var opts qmp.USBIPOptions
	if err := json.Unmarshal(raw, &opts); err != nil {
		return nil, err
	}
	if err := opts.Validate(); err != nil {
		return nil, err
	}
	return &opts, nil
}

func writePreference(path string, opts qmp.USBIPOptions) error {
	f, err := os.CreateTemp(filepath.Dir(path), "usb-route-*.json")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	writeErr := json.NewEncoder(f).Encode(opts)
	if err := errors.Join(writeErr, f.Close()); err != nil {
		return err
	}
	return os.Rename(f.Name(), path)
}

func clearPreference(path string) error {
	if err := os.Remove(path); err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	return nil
}
