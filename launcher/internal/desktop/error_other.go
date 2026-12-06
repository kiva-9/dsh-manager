//go:build !windows && !darwin

package desktop

// main reports the same diagnostic on stderr.
func ShowStartupError(string) {}
