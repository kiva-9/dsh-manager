package launch

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
)

const maxStateBytes = 16 << 10

type FileStore struct{ Directory string }

func (s FileStore) Load() (Selection, error) {
	file, err := os.Open(filepath.Join(s.Directory, "selection.json"))
	if errors.Is(err, os.ErrNotExist) {
		return Selection{Channel: "latest", HistoryLimit: DefaultHistoryLimit}, nil
	}
	if err != nil {
		return Selection{}, fmt.Errorf("无法读取版本记录：%w", err)
	}
	defer file.Close()
	data, err := io.ReadAll(io.LimitReader(file, maxStateBytes+1))
	if err != nil || len(data) > maxStateBytes {
		return Selection{}, errors.New("版本记录无法读取或超出大小限制；原文件未变更")
	}
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.DisallowUnknownFields()
	var selected Selection
	if dec.Decode(&selected) != nil || dec.Decode(new(any)) != io.EOF || !validSelection(selected) {
		return Selection{}, errors.New("版本记录无效；原文件未变更，请检查启动器的 selection.json")
	}
	return selected, nil
}

func (s FileStore) Save(selection Selection) error {
	if !validSelection(selection) {
		return errors.New("拒绝写入无效的版本记录")
	}
	data, err := json.MarshalIndent(selection, "", "  ")
	if err != nil {
		return err
	}
	file, err := os.CreateTemp(s.Directory, ".selection-*")
	if err != nil {
		return fmt.Errorf("无法准备版本记录：%w", err)
	}
	defer os.Remove(file.Name())
	_, writeErr := file.Write(append(data, '\n'))
	if writeErr == nil {
		writeErr = file.Sync()
	}
	closeErr := file.Close()
	if err := errors.Join(writeErr, closeErr); err != nil {
		return fmt.Errorf("无法写入版本记录：%w", err)
	}
	if err := os.Rename(file.Name(), filepath.Join(s.Directory, "selection.json")); err != nil {
		return fmt.Errorf("无法发布版本记录：%w", err)
	}
	return nil
}

func validSelection(s Selection) bool {
	// Legacy records could contain up to three entries without a configured limit.
	// Raising the limit before the next switch can still make those entries available.
	storedLimit := s.HistoryLimit
	if storedLimit == 0 {
		storedLimit = 3
	}
	if storedLimit < DefaultHistoryLimit || storedLimit > MaxHistoryLimit ||
		!IsChannel(s.Channel) || s.Version != "" && !IsVersion(s.Version) ||
		len(s.History) > storedLimit || s.Version == "" && len(s.History) > 0 {
		return false
	}
	seen := map[string]bool{s.Version: true}
	for _, version := range s.History {
		if seen[version] || !IsVersion(version) {
			return false
		}
		seen[version] = true
	}
	return true
}

func withVersion(old Selection, next string) Selection {
	newState := Selection{Channel: old.Channel, Version: next, HistoryLimit: old.historyLimit()}
	seen := map[string]bool{"": true, next: true}
	for _, version := range append([]string{old.Version}, old.History...) {
		if !seen[version] && len(newState.History) < newState.HistoryLimit {
			newState.History = append(newState.History, version)
			seen[version] = true
		}
	}
	return newState
}
