# The Live Activity's pictures

One picture per pose, on a clear ground, 408 pixels square (136 points at 3x, the largest the Live
Activity draws). They are Ishoki's own character, drawn by `scripts/make-ishoki-art.swift`, which
writes every file here under the name the code expects. `scripts/make-assets.sh` puts them into the
app's and the widget extension's asset catalogues. Where the face sits in each picture is in
`ActivityBear` (ActivityFace.swift).

## License

The pictures in this folder are this fork's own artwork. None of them is the Poki bear, and none is
made from it (see [BRAND.md](../../../../BRAND.md)).

Compact Live Activity presentations use generated copies: `Compact` is 81 pixels at 3x
(27 points); `Small` is 66 pixels at 3x (22 points), for narrow and minimal views.
`make-assets.sh` creates these in both asset catalogues without changing the source artwork.
The 408-pixel images remain in use for the larger presentations.
