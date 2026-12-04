//go:build windows

// SPDX-License-Identifier: Apache-2.0

package main

import (
	"context"
	"os/exec"
	"syscall"
)

const createNoWindow = 0x08000000

func hiddenCommand(ctx context.Context, name string, args ...string) *exec.Cmd {
	cmd := exec.CommandContext(ctx, name, args...)
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: createNoWindow}
	return cmd
}

func startIdleService(ctx context.Context) error {
	return hiddenCommand(ctx, "sc.exe", "start", "usbipd").Run()
}
