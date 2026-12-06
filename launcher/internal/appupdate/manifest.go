// Package appupdate authenticates DSH Manager updates, independently of the
// official DSH program that the manager launches.
package appupdate

import (
	"archive/zip"
	"bytes"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"

	"golang.org/x/mod/semver"
)

const (
	Repository     = "kiva-9/dsh-manager"
	ReleasesURL    = "https://github.com/" + Repository + "/releases"
	ManifestName   = "dsh-manager-update.json"
	WindowsAsset   = "DSH-Manager-update-windows-x64.exe"
	MacAsset       = "DSH-Manager-macos-arm64.zip"
	bundleName     = "DSH Manager.app"
	manifestLimit  = 64 << 10
	artifactLimit  = 128 << 20
	manifestDomain = "DSH Manager update manifest v1\n"
)

// Set by the release build, not by environment variables in a running app.
var (
	BuildVersion   = "dev"
	BuildPublicKey string
)

var errTrust = errors.New("更新清单签名或发布信息无法验证")

type artifact struct {
	Name      string `json:"name"`
	Size      int64  `json:"size"`
	SHA256    []byte `json:"sha256"`
	Signature []byte `json:"signature"`
}

type manifest struct {
	Format     int                 `json:"format"`
	Repository string              `json:"repository"`
	Version    string              `json:"version"`
	Artifacts  map[string]artifact `json:"artifacts"`
}

type envelope struct {
	Manifest  []byte `json:"manifest"`
	Signature []byte `json:"signature"`
}

func IsVersion(s string) bool {
	return len(s) <= 80 && semver.IsValid(s) && semver.Canonical(s) == s
}

func ParsePublicKey(s string) (ed25519.PublicKey, error) {
	key, err := base64.StdEncoding.Strict().DecodeString(strings.TrimSpace(s))
	if err != nil || len(key) != ed25519.PublicKeySize {
		return nil, errors.New("需要 Base64 编码的 32 字节 Ed25519 公钥")
	}
	return ed25519.PublicKey(key), nil
}

func assetName(platform, arch string) string {
	switch platform + "/" + arch {
	case "windows/amd64":
		return WindowsAsset
	case "darwin/arm64":
		return MacAsset
	default:
		return ""
	}
}

// CreateManifest is used by the protected release job, never from the app.
// The manifest signs the relationship between the version and both payloads;
// per-file signatures let the Wails installer verify the bytes independently.
func CreateManifest(tag, directory string, private ed25519.PrivateKey) ([]byte, error) {
	if !IsVersion(tag) || len(private) != ed25519.PrivateKeySize {
		return nil, errors.New("无效的版本或 Ed25519 签名密钥")
	}
	m := manifest{Format: 1, Repository: Repository, Version: tag, Artifacts: make(map[string]artifact, 2)}
	for _, platform := range []string{"windows/amd64", "darwin/arm64"} {
		osName, arch, _ := strings.Cut(platform, "/")
		name := assetName(osName, arch)
		path := filepath.Join(directory, name)
		if name == MacAsset {
			if err := validateArchive(path); err != nil {
				return nil, fmt.Errorf("macOS 更新包：%w", err)
			}
		}
		f, err := os.Open(path)
		if err != nil {
			return nil, err
		}
		h := sha256.New()
		fi, statErr := f.Stat()
		if statErr != nil || !fi.Mode().IsRegular() || fi.Size() < 1 || fi.Size() > artifactLimit {
			f.Close()
			return nil, fmt.Errorf("更新资产 %s 不是有效的普通文件", name)
		}
		n, err := io.Copy(h, io.LimitReader(f, artifactLimit+1))
		f.Close()
		if err != nil || n != fi.Size() {
			return nil, fmt.Errorf("无法完整读取更新资产 %s", name)
		}
		digest := h.Sum(nil)
		m.Artifacts[platform] = artifact{Name: name, Size: n, SHA256: digest, Signature: ed25519.Sign(private, digest)}
	}
	data, err := json.Marshal(m)
	if err != nil {
		return nil, err
	}
	return json.Marshal(envelope{Manifest: data, Signature: ed25519.Sign(private, manifestMessage(data))})
}

func validateArchive(path string) error {
	archive, err := zip.OpenReader(path)
	if err != nil {
		return err
	}
	defer archive.Close()
	var plist, entry bool
	for _, file := range archive.File {
		if !strings.HasPrefix(file.Name, bundleName+"/") || strings.Contains(file.Name, "\\") {
			return errors.New("必须只包含 DSH Manager.app")
		}
		switch file.Name {
		case bundleName + "/Contents/Info.plist":
			plist = file.Mode().IsRegular() && file.UncompressedSize64 > 0
		case bundleName + "/Contents/MacOS/DSHManager":
			entry = file.Mode().IsRegular() && file.UncompressedSize64 > 0
		}
	}
	if !plist || !entry {
		return errors.New("应用 bundle 缺少程序或 Info.plist")
	}
	return nil
}

func openManifest(data []byte, tag string, key ed25519.PublicKey) (manifest, error) {
	var e envelope
	var m manifest
	if len(data) > manifestLimit || len(key) != ed25519.PublicKeySize || decode(data, &e) != nil ||
		!ed25519.Verify(key, manifestMessage(e.Manifest), e.Signature) || decode(e.Manifest, &m) != nil ||
		m.Format != 1 || m.Repository != Repository || m.Version != tag || !IsVersion(m.Version) || len(m.Artifacts) != 2 {
		return manifest{}, errTrust
	}
	for _, platform := range []string{"windows/amd64", "darwin/arm64"} {
		a, ok := m.Artifacts[platform]
		osName, arch, _ := strings.Cut(platform, "/")
		if !ok || a.Name != assetName(osName, arch) || a.Size <= 0 || a.Size > artifactLimit ||
			len(a.SHA256) != sha256.Size || !ed25519.Verify(key, a.SHA256, a.Signature) {
			return manifest{}, errTrust
		}
	}
	return m, nil
}

func manifestMessage(data []byte) []byte { return append([]byte(manifestDomain), data...) }

func decode(data []byte, into any) error {
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.DisallowUnknownFields()
	if err := dec.Decode(into); err != nil {
		return err
	}
	if dec.Decode(new(any)) != io.EOF {
		return errors.New("JSON 内容有多余数据")
	}
	return nil
}
