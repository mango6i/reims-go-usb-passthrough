//go:build !windows

// SPDX-License-Identifier: Apache-2.0

package main

import "path/filepath"

func canonicalVMDirectory(dir string) string {
	path, _ := filepath.EvalSymlinks(dir)
	return path
}
