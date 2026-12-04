// SPDX-License-Identifier: Apache-2.0

package main

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// runExporter invokes the configured usbipd CLI. The exporter binary is the
// patched build from the profile; the installed usbipd-win registry and drivers
// remain the source of truth for local device state.
func runExporter(ctx context.Context, exe, dotnetRoot string, args ...string) ([]byte, error) {
	if exe == "" {
		return nil, errors.New("the local USB profile has no exporter")
	}
	runCtx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	cmd := hiddenCommand(runCtx, exe, args...)
	cmd.Dir = filepath.Dir(exe)
	if dotnetRoot != "" {
		cmd.Env = append(os.Environ(), "DOTNET_ROOT_X64="+dotnetRoot)
	}
	var stdout, stderr bytes.Buffer
	cmd.Stdout, cmd.Stderr = &stdout, &stderr
	if err := cmd.Run(); err != nil {
		message := strings.TrimSpace(stderr.String())
		if message == "" {
			message = strings.TrimSpace(stdout.String())
		}
		if message == "" {
			message = err.Error()
		}
		return nil, fmt.Errorf("%s: %w", message, err)
	}
	return stdout.Bytes(), nil
}
