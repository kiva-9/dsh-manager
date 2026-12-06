package main

import (
	"crypto/ed25519"
	"encoding/base64"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
)

func generateKeys(dir string) error {
	dir, err := prepareKeyDirectory(dir)
	if err != nil {
		return err
	}
	public, private, err := ed25519.GenerateKey(nil)
	if err != nil {
		return err
	}
	defer clear(private)
	seed := private.Seed()
	defer clear(seed)
	encodedSeed := base64.StdEncoding.AppendEncode(nil, seed)
	defer clear(encodedSeed)

	publicPath := filepath.Join(dir, publicKeyEnv+".txt")
	if err := writeKeyFile(publicPath, []byte(base64.StdEncoding.EncodeToString(public))); err != nil {
		return err
	}
	if err := writeKeyFile(filepath.Join(dir, privateKeyEnv+".txt"), encodedSeed); err != nil {
		return errors.Join(err, os.Remove(publicPath))
	}
	return nil
}

func prepareKeyDirectory(dir string) (string, error) {
	path, err := filepath.Abs(dir)
	if err != nil {
		return "", err
	}
	// Resolve symlinks through the nearest existing ancestor before checking for a Git checkout.
	ancestor := path
	for {
		_, err := os.Lstat(ancestor)
		if err == nil {
			break
		}
		parent := filepath.Dir(ancestor)
		if !errors.Is(err, fs.ErrNotExist) || parent == ancestor {
			return "", err
		}
		ancestor = parent
	}
	resolved, err := filepath.EvalSymlinks(ancestor)
	if err != nil {
		return "", err
	}
	for current := resolved; ; current = filepath.Dir(current) {
		_, err := os.Lstat(filepath.Join(current, ".git"))
		if err == nil {
			return "", errors.New("key directory must be outside Git checkouts")
		}
		if !errors.Is(err, fs.ErrNotExist) {
			return "", err
		}
		if filepath.Dir(current) == current {
			break
		}
	}

	relative, err := filepath.Rel(ancestor, path)
	if err != nil {
		return "", err
	}
	dir = filepath.Join(resolved, relative)
	if relative != "." {
		if err := os.MkdirAll(filepath.Dir(dir), 0o700); err != nil {
			return "", err
		}
		if err := os.Mkdir(dir, 0o700); err != nil {
			return "", err
		}
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		return "", err
	}
	if len(entries) != 0 {
		return "", fmt.Errorf("key directory must be empty: %s", dir)
	}
	return dir, nil
}

func writeKeyFile(path string, contents []byte) error {
	file, err := openPrivateFile(path)
	if err != nil {
		return err
	}
	_, writeErr := file.Write(contents)
	if err := errors.Join(writeErr, file.Close()); err != nil {
		return errors.Join(err, os.Remove(path))
	}
	return nil
}
