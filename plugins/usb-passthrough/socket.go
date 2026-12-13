// SPDX-License-Identifier: Apache-2.0

package main

import (
	"fmt"
	"hash/fnv"
	"os"
	"path/filepath"

	"github.com/Nwflower/reims-go/internal/qmp"
)

// On Windows, c3f4008's reims-ctl uses the FNV-1a hash of the canonical
// *directory*, not the VM name, when qmp.sock cannot live in that directory.
func runtimeSocketName(canonicalDir string) string {
	h := fnv.New64a()
	_, _ = h.Write([]byte(canonicalDir))
	return fmt.Sprintf("%016x.qmp", h.Sum64())
}

func vmSocketPath(root, vmDir string) string {
	own := qmp.SocketPath(vmDir)
	// Keep the original path on older runtimes and on all ordinary NTFS VMs.
	if _, err := os.Lstat(own); !os.IsNotExist(err) {
		return own
	}
	dir := canonicalVMDirectory(vmDir)
	if dir != "" {
		socket := filepath.Join(root, "tmp", "reims-ctl", runtimeSocketName(dir))
		if st, err := os.Lstat(socket); err == nil && st.Mode()&os.ModeSocket != 0 {
			return socket
		}
	}
	// Do not scan unrelated VMs, use the user's global temp dir or invent a route.
	return own
}
