//go:build darwin

package main

import "os/exec"

func openBrowser(address string) error { return exec.Command("/usr/bin/open", address).Run() }
