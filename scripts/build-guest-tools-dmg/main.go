// Command build-guest-tools-dmg packages the stock Reims guest scripts for macOS.
package main

import (
	"bytes"
	"crypto/sha256"
	"flag"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"github.com/Nwflower/reims-go/internal/guesttools"
)

func fileDigest(path string) ([]byte, error) {
	file, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	digest := sha256.New()
	if _, err := io.Copy(digest, file); err != nil {
		return nil, err
	}
	return digest.Sum(nil), nil
}

func build(dmgTool, output, licensePath string) error {
	if !strings.EqualFold(filepath.Ext(output), ".dmg") {
		return fmt.Errorf("output must end in .dmg")
	}
	if _, err := os.Lstat(output); err == nil {
		return fmt.Errorf("output must be a new file: %s: %w", output, os.ErrExist)
	} else if !os.IsNotExist(err) {
		return fmt.Errorf("check output: %w", err)
	}
	license, err := os.ReadFile(licensePath)
	if err != nil {
		return err
	}
	if len(license) == 0 {
		return fmt.Errorf("license file is empty: %s", licensePath)
	}
	staging, err := os.MkdirTemp(filepath.Dir(output), ".reims-guest-dmg-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(staging)

	raw := filepath.Join(staging, "guest-tools.img")
	candidate := filepath.Join(staging, "guest-tools.dmg")
	extracted := filepath.Join(staging, "verified.img")
	if err := guesttools.BuildGuestInstallerImage(raw, license); err != nil {
		return err
	}
	for _, args := range [][]string{{"dmg", raw, candidate}, {"iso", candidate, extracted}} {
		cmd := exec.Command(dmgTool, args...)
		if log, err := cmd.CombinedOutput(); err != nil {
			return fmt.Errorf("dmg %s: %w\n%s", args[0], err, log)
		}
	}
	want, err := fileDigest(raw)
	if err != nil {
		return err
	}
	got, err := fileDigest(extracted)
	if err != nil {
		return err
	}
	if !bytes.Equal(want, got) {
		return fmt.Errorf("UDIF round trip changed the disk image")
	}
	// Staging is on the output volume. Linking atomically publishes a complete
	// file without replacing a DMG created after our initial check.
	if err := os.Link(candidate, output); err != nil {
		return fmt.Errorf("publish DMG without replacing an existing file: %w", err)
	}
	return nil
}

func main() {
	dmgTool := flag.String("dmg-tool", "dmg", "path to the libdmg-hfsplus dmg executable")
	output := flag.String("out", "Reims-Guest-Tools.dmg", "output DMG path")
	license := flag.String("license", "LICENSE", "path to the Reims-Go license")
	flag.Parse()
	if err := build(*dmgTool, *output, *license); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	fmt.Println(*output)
}
