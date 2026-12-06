package main

import (
	"bytes"
	"crypto/ed25519"
	"encoding/base64"
	"errors"
	"flag"
	"fmt"
	"os"
	"path/filepath"

	"github.com/kiva-9/dsh-manager/launcher/internal/appupdate"
)

const (
	buildVersionEnv = "DSH_UPDATE_BUILD_VERSION"
	publicKeyEnv    = "DSH_UPDATE_PUBLIC_KEY"
	privateKeyEnv   = "DSH_UPDATE_PRIVATE_KEY"
)

func main() {
	if err := run(os.Args[1:]); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

func run(args []string) error {
	if len(args) == 0 {
		return errors.New("usage: dsh-update keygen -dir <key directory> | sign -tag <version> -dir <asset directory>")
	}

	command := flag.NewFlagSet("dsh-update "+args[0], flag.ContinueOnError)
	switch args[0] {
	case "keygen":
		dir := command.String("dir", "", "new or empty directory outside a Git checkout")
		if err := command.Parse(args[1:]); err != nil {
			return err
		}
		if *dir == "" || command.NArg() != 0 {
			return errors.New("usage: dsh-update keygen -dir <key directory>")
		}
		return generateKeys(*dir)
	case "sign":
		tag := command.String("tag", "", "release version (v-prefixed semver)")
		dir := command.String("dir", "", "directory containing the release assets")
		if err := command.Parse(args[1:]); err != nil {
			return err
		}
		if *dir == "" || command.NArg() != 0 {
			return errors.New("usage: dsh-update sign -tag <version> -dir <asset directory>")
		}
		return sign(*tag, *dir)
	case "validate-build":
		if len(args) != 1 {
			return errors.New("usage: dsh-update validate-build")
		}
		if !appupdate.IsVersion(os.Getenv(buildVersionEnv)) {
			return fmt.Errorf("%s must be a canonical v-prefixed semver", buildVersionEnv)
		}
		_, err := loadPublicKey()
		return err
	default:
		return errors.New("unknown dsh-update command (expected keygen, sign, or validate-build)")
	}
}

func loadPublicKey() (ed25519.PublicKey, error) {
	encoded := os.Getenv(publicKeyEnv)
	if encoded == "" {
		return nil, fmt.Errorf("%s is required", publicKeyEnv)
	}
	key, err := appupdate.ParsePublicKey(encoded)
	if err != nil || base64.StdEncoding.EncodeToString(key) != encoded {
		return nil, fmt.Errorf("%s must be a standard base64 Ed25519 public key", publicKeyEnv)
	}
	return key, nil
}

func sign(tag, dir string) error {
	if !appupdate.IsVersion(tag) {
		return errors.New("-tag must be a canonical v-prefixed semver")
	}
	public, err := loadPublicKey()
	if err != nil {
		return err
	}
	encoded := os.Getenv(privateKeyEnv)
	if encoded == "" {
		return fmt.Errorf("%s is required", privateKeyEnv)
	}
	seed, err := base64.StdEncoding.Strict().DecodeString(encoded)
	defer clear(seed)
	if err != nil || len(seed) != ed25519.SeedSize || len(encoded) != base64.StdEncoding.EncodedLen(ed25519.SeedSize) {
		return fmt.Errorf("%s must be a standard base64 Ed25519 seed (32 bytes)", privateKeyEnv)
	}
	private := ed25519.NewKeyFromSeed(seed)
	defer clear(private)
	if !bytes.Equal(public, private.Public().(ed25519.PublicKey)) {
		return fmt.Errorf("%s does not match %s", privateKeyEnv, publicKeyEnv)
	}

	manifest, err := appupdate.CreateManifest(tag, dir, private)
	if err != nil {
		return fmt.Errorf("create update manifest: %w", err)
	}
	return writeManifest(dir, manifest)
}

func writeManifest(dir string, manifest []byte) error {
	file, err := os.CreateTemp(dir, ".dsh-update-manifest-*")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	_, writeErr := file.Write(manifest)
	if err := errors.Join(writeErr, file.Close()); err != nil {
		return err
	}
	// A hard link publishes the complete file atomically without replacing an existing manifest.
	return os.Link(file.Name(), filepath.Join(dir, appupdate.ManifestName))
}
