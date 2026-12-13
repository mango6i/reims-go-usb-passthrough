// SPDX-License-Identifier: Apache-2.0

package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
)

type iphoneHostProfile struct {
	Controller   string
	Exporter     string
	SignedDriver string
	DotNetRoot   string
	PowerShell   string
}

func (p *usbPlugin) startGuestController(ctx context.Context, vm vmLocation, vmPID int) (int, error) {
	profile, err := readIPhoneProfile(filepath.Dir(vm.preferencePath), vm.name)
	if err != nil || profile == nil {
		return 0, err
	}

	if vmPID <= 0 {
		pidBytes, err := os.ReadFile(filepath.Join(vm.vmDir, "qemu.pid"))
		if err != nil {
			return 0, fmt.Errorf("iPhone USB: read the running VM PID: %w", err)
		}
		vmPID, err = strconv.Atoi(strings.TrimSpace(string(pidBytes)))
		if err != nil || vmPID <= 0 {
			return 0, errors.New("iPhone USB: invalid QEMU PID")
		}
	}

	if running := p.controllers[vm.name]; running.vmPID == vmPID {
		var status struct {
			Running bool
		}
		err := p.server.CallHost(ctx, "host/vm.isRunning", map[string]int{"pid": running.pid}, &status)
		if err != nil || status.Running {
			return running.pid, err
		}
	}

	powershell := profile.PowerShell
	if powershell == "" {
		powershell, err = exec.LookPath("pwsh.exe")
		if err != nil {
			return 0, fmt.Errorf("iPhone USB: PowerShell 7 is required: %w", err)
		}
	}

	// The package and profile are read by the Windows host. The guest can only
	// request a connect or release for the VM via its ReimsShare directory.
	info, err := os.Stat(profile.Controller)
	if err != nil || !info.Mode().IsRegular() {
		return 0, errors.New("iPhone USB: the configured local controller script is missing")
	}
	args := []string{"-NoLogo", "-NoProfile", "-NonInteractive", "-File", profile.Controller,
		"-DataRoot", vm.dataRoot, "-VMName", vm.name, "-ExpectedVmPid", strconv.Itoa(vmPID),
		"-Exporter", profile.Exporter, "-SignedDriverDirectory", profile.SignedDriver,
		"-GuestOnly", "-ManagedPlugin"}
	if filepath.Dir(vm.qmpPath) != vm.vmDir {
		// Only a generated filename, never an arbitrary monitor path from the guest.
		args = append(args, "-RuntimeSocketName", filepath.Base(vm.qmpPath))
	}
	if profile.DotNetRoot != "" {
		args = append(args, "-DotNetRoot", profile.DotNetRoot)
	}

	// Start through the Reims host broker so plugin idle timeout or shutdown
	// cannot kill a process in the middle of restoring the Windows USB stack.
	var response struct {
		PID int
	}
	err = p.server.CallHost(ctx, "host/vm.spawn", map[string]any{
		"vm_name": vm.name, "exe_path": powershell, "args": args, "work_dir": filepath.Dir(profile.Controller),
	}, &response)
	if err != nil {
		return 0, fmt.Errorf("start the iPhone USB controller: %w", err)
	}
	if response.PID <= 0 {
		return 0, errors.New("iPhone USB: Reims-Go did not return the controller PID")
	}
	if p.controllers == nil {
		p.controllers = make(map[string]hostController)
	}
	p.controllers[vm.name] = hostController{vmPID: vmPID, pid: response.PID}
	return response.PID, nil
}

type hostController struct {
	vmPID int
	pid   int
}

func readIPhoneProfile(dataDir, vmName string) (*iphoneHostProfile, error) {
	raw, err := os.ReadFile(filepath.Join(dataDir, "iphone-"+strings.ToLower(vmName)+".json"))
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var profile iphoneHostProfile
	if err := json.Unmarshal(raw, &profile); err != nil {
		return nil, fmt.Errorf("invalid iPhone USB profile: %w", err)
	}
	if !filepath.IsAbs(profile.Controller) || !strings.EqualFold(filepath.Ext(profile.Controller), ".ps1") ||
		!filepath.IsAbs(profile.Exporter) || !filepath.IsAbs(profile.SignedDriver) ||
		(profile.PowerShell != "" && !filepath.IsAbs(profile.PowerShell)) ||
		(profile.DotNetRoot != "" && !filepath.IsAbs(profile.DotNetRoot)) {
		return nil, errors.New("iPhone USB: use absolute Windows paths in the profile")
	}
	return &profile, nil
}
