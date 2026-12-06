package appupdate

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/ed25519"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/wailsapp/wails/v3/pkg/updater"
)

func fixtureFiles(t *testing.T) (string, []byte) {
	t.Helper()
	dir := t.TempDir()
	win := []byte("Windows launcher fixture")
	if err := os.WriteFile(filepath.Join(dir, WindowsAsset), win, 0o600); err != nil {
		t.Fatal(err)
	}
	file, err := os.Create(filepath.Join(dir, MacAsset))
	if err != nil {
		t.Fatal(err)
	}
	z := zip.NewWriter(file)
	for _, name := range []string{bundleName + "/Contents/Info.plist", bundleName + "/Contents/MacOS/DSHManager"} {
		w, err := z.Create(name)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := io.WriteString(w, "fixture"); err != nil {
			t.Fatal(err)
		}
	}
	if err := z.Close(); err != nil {
		t.Fatal(err)
	}
	if err := file.Close(); err != nil {
		t.Fatal(err)
	}
	return dir, win
}

func TestManifestAuthenticatesReleaseAndBothPlatformAssets(t *testing.T) {
	pub, priv, err := ed25519.GenerateKey(nil)
	if err != nil {
		t.Fatal(err)
	}
	dir, _ := fixtureFiles(t)
	bytes, err := CreateManifest("v1.2.3-rc.1", dir, priv)
	if err != nil {
		t.Fatal(err)
	}
	m, err := openManifest(bytes, "v1.2.3-rc.1", pub)
	if err != nil || m.Artifacts["darwin/arm64"].Name != MacAsset || m.Artifacts["windows/amd64"].Name != WindowsAsset {
		t.Fatalf("manifest=%+v err=%v", m, err)
	}
	if _, err := openManifest(bytes, "v1.2.3", pub); !errors.Is(err, errTrust) {
		t.Fatal("manifest was not bound to its release version")
	}
	wrong, _, _ := ed25519.GenerateKey(nil)
	if _, err := openManifest(bytes, "v1.2.3-rc.1", wrong); !errors.Is(err, errTrust) {
		t.Fatal("accepted unrelated key")
	}
	var e envelope
	if err := json.Unmarshal(bytes, &e); err != nil {
		t.Fatal(err)
	}
	e.Manifest[10] ^= 1
	changed, _ := json.Marshal(e)
	if _, err := openManifest(changed, "v1.2.3-rc.1", pub); !errors.Is(err, errTrust) {
		t.Fatal("accepted modified manifest")
	}
}

func TestVersionRequiresCanonicalTags(t *testing.T) {
	for _, version := range []string{"v0.1.0", "v0.1.0-rc.2"} {
		if !IsVersion(version) {
			t.Fatal(version)
		}
	}
	for _, version := range []string{"dev", "0.1.0", "v1", "v01.2.3", "v1.2.3+other", "v1.2.3-01"} {
		if IsVersion(version) {
			t.Fatal(version)
		}
	}
}

type transportFunc func(*http.Request) (*http.Response, error)

func (f transportFunc) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func reply(body []byte) *http.Response {
	return &http.Response{StatusCode: http.StatusOK, Header: make(http.Header), Body: io.NopCloser(bytes.NewReader(body)), ContentLength: int64(len(body))}
}

func TestProviderSelectsLatestTrustedVersionWithinChannel(t *testing.T) {
	pub, private, _ := ed25519.GenerateKey(nil)
	dir, win := fixtureFiles(t)
	manifestBytes := map[string][]byte{}
	releases := []githubRelease{{Tag: "v5.0.0", Assets: nil}, {Tag: "v6.0.0", Draft: true}}
	for _, version := range []string{"v1.1.0", "v2.0.0-rc.2", "v1.0.0", "v2.0.0-rc.10"} {
		data, err := CreateManifest(version, dir, private)
		if err != nil {
			t.Fatal(err)
		}
		manifestBytes[assetURL(version, ManifestName)] = data
		releases = append(releases, githubRelease{Tag: version, Prerelease: strings.Contains(version, "-"), Assets: []githubAsset{
			{Name: ManifestName, Size: int64(len(data)), State: "uploaded"}, {Name: WindowsAsset, Size: int64(len(win)), State: "uploaded"},
		}})
	}
	list, _ := json.Marshal(releases)
	p := newProvider(pub)
	p.client.Transport = transportFunc(func(r *http.Request) (*http.Response, error) {
		switch {
		case r.URL.Host == "api.github.com":
			return reply(list), nil
		case r.URL.String() == assetURL("v1.1.0", WindowsAsset):
			return reply(win), nil
		default:
			data, ok := manifestBytes[r.URL.String()]
			if !ok {
				t.Fatalf("unexpected URL: %s", r.URL)
			}
			return reply(data), nil
		}
	})
	for _, tc := range []struct{ current, want string }{{"v1.0.0", "v1.1.0"}, {"v1.1.0-rc.1", "v2.0.0-rc.10"}, {"v2.0.0", ""}} {
		rel, err := p.Check(t.Context(), updater.CheckRequest{CurrentVersion: tc.current, Platform: "windows", Arch: "amd64"})
		if err != nil {
			t.Fatal(err)
		}
		if tc.want == "" && rel == nil {
			continue
		}
		if rel == nil || rel.Version != tc.want {
			t.Fatalf("%s got %v; want %s", tc.current, rel, tc.want)
		}
		if tc.current == "v1.0.0" {
			var out bytes.Buffer
			if err := p.Download(t.Context(), rel, &out, nil); err != nil || !bytes.Equal(win, out.Bytes()) {
				t.Fatalf("download=%v", err)
			}
		}
	}
}

func TestProviderRejectsTruncatedSignedAsset(t *testing.T) {
	pub, private, _ := ed25519.GenerateKey(nil)
	dir, win := fixtureFiles(t)
	data, _ := CreateManifest("v1.2.3", dir, private)
	m, err := openManifest(data, "v1.2.3", pub)
	if err != nil {
		t.Fatal(err)
	}
	a := m.Artifacts["windows/amd64"]
	p := newProvider(pub)
	p.client.Transport = transportFunc(func(*http.Request) (*http.Response, error) {
		r := reply(win[:len(win)-1])
		r.ContentLength = -1
		return r, nil
	})
	r := &updater.Release{Version: "v1.2.3", Artifact: updater.Artifact{Filename: WindowsAsset, Size: a.Size, Platform: "windows", Arch: "amd64"},
		Verification: &updater.Verification{DigestAlgo: "sha256", Digest: a.SHA256, SignatureAlgo: "ed25519", Signature: a.Signature}}
	if err := p.Download(context.Background(), r, io.Discard, nil); err == nil {
		t.Fatal("accepted truncated asset")
	}
}

func TestRedirectsOnlyAllowGitHubHTTPSDeliveryHosts(t *testing.T) {
	for _, address := range []string{"https://release-assets.githubusercontent.com/a", "https://github.com/kiva-9/dsh-manager"} {
		r, _ := http.NewRequest(http.MethodGet, address, nil)
		if releaseRedirect(r, nil) != nil {
			t.Fatal(address)
		}
	}
	for _, address := range []string{"http://github.com/", "https://github.com.example.invalid/", "https://github.com:9000/", "https://user@github.com/"} {
		r, _ := http.NewRequest(http.MethodGet, address, nil)
		if !errors.Is(releaseRedirect(r, nil), errTrust) {
			t.Fatal(address)
		}
	}
}
