package desktop

import (
	"errors"

	"github.com/kiva-9/dsh-manager/launcher/internal/diagnostics"
)

func (b *Bridge) ReadLog(source string) (diagnostics.Tail, error) {
	if b.logs == nil {
		return diagnostics.Tail{}, errors.New("日志尚未初始化")
	}
	switch source {
	case "dsh":
		return b.logs.DSH.Recent(), nil
	case "manager":
		return b.logs.Manager.Recent(), nil
	default:
		return diagnostics.Tail{}, errors.New("未知的日志来源")
	}
}

func (b *Bridge) CopyLog(text string) error {
	if len(text) == 0 || len(text) > diagnostics.TailBytes {
		return errors.New("没有可复制的日志")
	}
	if b.copyText == nil || !b.copyText(text) {
		return errors.New("无法复制日志，请手动选择文本")
	}
	return nil
}
