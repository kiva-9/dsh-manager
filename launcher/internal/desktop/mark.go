package desktop

import (
	"bytes"
	_ "embed"
	"image"
	"image/color"
	"image/draw"
	"image/png"
)

//go:embed frontend/mark.png
var launcherMark []byte

// macOS gets an unpainted template for the menu bar's appearance adaptation.
func mark(template bool) []byte {
	if !template {
		return launcherMark
	}
	img := image.NewNRGBA(image.Rect(0, 0, 32, 32))
	ink := image.NewUniform(color.Black)
	for y, line := range [...]string{"#####...", "#######.", "##...###", "##....##", "##....##", "##....##", "##....##", "##...###", "#######.", "#####..."} {
		for x, pixel := range line {
			if pixel == '#' {
				draw.Draw(img, image.Rect(8+2*x, 6+2*y, 10+2*x, 8+2*y), ink, image.Point{}, draw.Src)
			}
		}
	}
	var buf bytes.Buffer
	_ = png.Encode(&buf, img)
	return buf.Bytes()
}
