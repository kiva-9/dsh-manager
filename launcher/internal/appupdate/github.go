package appupdate

import (
	"context"
	"crypto/ed25519"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"slices"
	"time"

	"github.com/wailsapp/wails/v3/pkg/updater"
	"golang.org/x/mod/semver"
)

type githubProvider struct {
	key    ed25519.PublicKey
	client *http.Client
}

func newProvider(key ed25519.PublicKey) *githubProvider {
	return &githubProvider{key: slices.Clone(key), client: &http.Client{Timeout: 2 * time.Minute, CheckRedirect: releaseRedirect}}
}

func releaseRedirect(req *http.Request, via []*http.Request) error {
	u := req.URL
	if len(via) >= 5 || u.Scheme != "https" || u.User != nil || u.Host != u.Hostname() {
		return errTrust
	}
	switch u.Host {
	case "github.com", "api.github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com", "github-releases.githubusercontent.com":
		return nil
	default:
		return errTrust
	}
}

type githubRelease struct {
	Tag        string        `json:"tag_name"`
	Draft      bool          `json:"draft"`
	Prerelease bool          `json:"prerelease"`
	Assets     []githubAsset `json:"assets"`
}

type githubAsset struct {
	Name  string `json:"name"`
	Size  int64  `json:"size"`
	State string `json:"state"`
}

func (p *githubProvider) Name() string { return "GitHub Releases" }

func (p *githubProvider) Check(ctx context.Context, req updater.CheckRequest) (*updater.Release, error) {
	if !IsVersion(req.CurrentVersion) || len(p.key) != ed25519.PublicKeySize {
		return nil, errTrust
	}
	platform := req.Platform + "/" + req.Arch
	name := assetName(req.Platform, req.Arch)
	if name == "" {
		return nil, errors.New("当前平台没有受支持的启动器更新资产")
	}
	body, err := p.read(ctx, "https://api.github.com/repos/"+Repository+"/releases?per_page=30", "application/vnd.github+json", 2<<20)
	if err != nil {
		return nil, err
	}
	var list []githubRelease
	if json.Unmarshal(body, &list) != nil {
		return nil, errors.New("GitHub 返回的发行列表无效")
	}
	slices.SortFunc(list, func(a, b githubRelease) int { return semver.Compare(b.Tag, a.Tag) })
	isPreview := semver.Prerelease(req.CurrentVersion) != ""
	for _, release := range list {
		if release.Draft || !IsVersion(release.Tag) || semver.Compare(release.Tag, req.CurrentVersion) <= 0 {
			continue
		}
		if !isPreview && (release.Prerelease || semver.Prerelease(release.Tag) != "") {
			continue
		}
		item, count := findAsset(release.Assets, ManifestName)
		if count == 0 {
			continue
		} // older manual-only releases remain downloadable by hand
		if count != 1 || item.State != "uploaded" || item.Size <= 0 || item.Size > manifestLimit {
			return nil, errTrust
		}
		data, err := p.read(ctx, assetURL(release.Tag, ManifestName), "application/octet-stream", manifestLimit)
		if err != nil {
			return nil, err
		}
		if int64(len(data)) != item.Size {
			return nil, errTrust
		}
		m, err := openManifest(data, release.Tag, p.key)
		if err != nil {
			return nil, err
		}
		a := m.Artifacts[platform]
		listed, count := findAsset(release.Assets, name)
		if count != 1 || listed.State != "uploaded" || listed.Size != a.Size || a.Name != name {
			return nil, errTrust
		}
		return &updater.Release{
			Version: m.Version, Name: "DSH Manager " + m.Version,
			Artifact:     updater.Artifact{Filename: name, Size: a.Size, Platform: req.Platform, Arch: req.Arch},
			Verification: &updater.Verification{DigestAlgo: "sha256", Digest: a.SHA256, SignatureAlgo: "ed25519", Signature: a.Signature},
		}, nil
	}
	return nil, nil
}

func findAsset(items []githubAsset, name string) (githubAsset, int) {
	var found githubAsset
	var count int
	for _, a := range items {
		if a.Name == name {
			found = a
			count++
		}
	}
	return found, count
}

func assetURL(tag, name string) string {
	return ReleasesURL + "/download/" + url.PathEscape(tag) + "/" + url.PathEscape(name)
}

func (p *githubProvider) Download(ctx context.Context, release *updater.Release, dst io.Writer, progress func(int64, int64)) error {
	if release == nil || !IsVersion(release.Version) || len(p.key) != ed25519.PublicKeySize {
		return errTrust
	}
	a := release.Artifact
	name := assetName(a.Platform, a.Arch)
	v := release.Verification
	if name == "" || a.Filename != name || a.Size <= 0 || a.Size > artifactLimit || v == nil ||
		v.DigestAlgo != "sha256" || v.SignatureAlgo != "ed25519" || !ed25519.Verify(p.key, v.Digest, v.Signature) {
		return errTrust
	}
	res, err := p.get(ctx, assetURL(release.Version, name), "application/octet-stream")
	if err != nil {
		return err
	}
	defer res.Body.Close()
	if res.ContentLength >= 0 && res.ContentLength != a.Size {
		return errTrust
	}
	var done int64
	buf := make([]byte, 64<<10)
	r := io.LimitReader(res.Body, a.Size+1)
	for {
		n, e := r.Read(buf)
		if n > 0 {
			done += int64(n)
			if done > a.Size {
				return errTrust
			}
			if written, err := dst.Write(buf[:n]); err != nil {
				return err
			} else if written != n {
				return io.ErrShortWrite
			}
			if progress != nil {
				progress(done, a.Size)
			}
		}
		if e == io.EOF {
			break
		}
		if e != nil {
			return errors.New("下载 GitHub 更新包时连接中断")
		}
	}
	if done != a.Size {
		return errors.New("下载的 GitHub 更新包不完整")
	}
	return nil
}

func (p *githubProvider) read(ctx context.Context, address, accept string, limit int64) ([]byte, error) {
	res, err := p.get(ctx, address, accept)
	if err != nil {
		return nil, err
	}
	defer res.Body.Close()
	if res.ContentLength > limit {
		return nil, errTrust
	}
	body, err := io.ReadAll(io.LimitReader(res.Body, limit+1))
	if err != nil {
		return nil, errors.New("读取 GitHub 更新信息时连接中断")
	}
	if int64(len(body)) > limit {
		return nil, errTrust
	}
	return body, nil
}

func (p *githubProvider) get(ctx context.Context, address, accept string) (*http.Response, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
	if err != nil {
		return nil, errTrust
	}
	req.Header.Set("Accept", accept)
	req.Header.Set("User-Agent", "DSH-Manager-Updater")
	res, err := p.client.Do(req)
	if err != nil {
		if errors.Is(err, errTrust) {
			return nil, errTrust
		}
		return nil, errors.New("无法连接 GitHub Releases，请检查网络后重试")
	}
	if res.StatusCode != http.StatusOK {
		res.Body.Close()
		return nil, fmt.Errorf("GitHub Releases 返回 HTTP %d", res.StatusCode)
	}
	return res, nil
}
