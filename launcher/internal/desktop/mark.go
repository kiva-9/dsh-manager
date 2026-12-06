package desktop

import (
	"bytes"
	"image"
	"image/color"
	"image/draw"
	"image/png"
)

// Reuse the launcher's blue D mark; macOS gets an unpainted template for the
// menu bar's native appearance adaptation.
func mark(template bool) []byte {
	img := image.NewNRGBA(image.Rect(0, 0, 32, 32))
	ink := image.NewUniform(color.Black)
	if !template {
		tile := image.NewUniform(color.NRGBA{R: 36, G: 87, B: 129, A: 255})
		draw.Draw(img, image.Rect(2, 5, 30, 27), tile, image.Point{}, draw.Src)
		draw.Draw(img, image.Rect(5, 2, 27, 30), tile, image.Point{}, draw.Src)
		ink = image.NewUniform(color.White)
	}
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
