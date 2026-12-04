//go:build !windows

// SPDX-License-Identifier: Apache-2.0

package main

import (
	"context"
	"os/exec"
)

func hiddenCommand(ctx context.Context, name string, args ...string) *exec.Cmd {
	return exec.CommandContext(ctx, name, args...)
}

func startIdleService(context.Context) error { return nil }
