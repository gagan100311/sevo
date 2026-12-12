# Photo tools: design (approved by the owner on 2026-12-12; build right after the alpha, HEIC Mac-only at first)

The owner asked for photo editing. Today Sevo has none: no image tool in `skills/builtin`, `evals/tools.planned.v0.json` or `Sources`, and PRD v2.4 only mentions images as screenshots for Context Lens (M10). libjpeg-turbo and zlib are already vendored, for qpdf.

## Scope: everyday photo chores, not a photo editor
Sevo does the things people now open a website or Preview for. It does not do filters, retouching, layers or generative edits.

| Tool | What it does | Effects and level (derived by the M5 rules) |
|---|---|---|
| `image.info` | Size, format, date taken, camera, GPS present? | read, Level 0 |
| `image.resize` | Fit within W×H or a percentage, or "under 2 MB" | create, restorable, Level 1 |
| `image.convert` | HEIC/PNG/WebP/TIFF/BMP to JPEG or PNG, and back where possible | create, Level 1 |
| `image.compress` | Re-encode JPEG at a quality, or to a target size | create, Level 1 |
| `image.rotate` | 90/180/270 and flip, honouring EXIF orientation | create, Level 1 |
| `image.crop` | Crop to a box or an aspect ratio (1:1, 4:3, 16:9), centred | create, Level 1 |
| `image.stripMetadata` | Remove EXIF, GPS and camera data (privacy before sharing) | create, Level 1 |
| `image.renameByDate` | Rename photos to `YYYY-MM-DD HH.MM.SS.jpg` by date taken | modify, restorable via `file.rename` journal, Level 1 |

- **Outputs are new files by default**, next to the source: `photo (resized).jpg`, never replacing it. Batches go in a new folder such as `Resized 2026-12-12/`.
- **"In place" or "replace the originals"** sets `destructive: true`. The journal keeps the original, so R013 makes it Level 2 with a confirmation listing the files. If the journal can't capture, R010 makes it Level 3.
- **Batches:** every tool takes `sources: files` (selection, a folder, or "all photos in Downloads"), with the existing preview showing count, total size before and after, and the first few names.
- **Local only:** no tool has a `send` effect and none calls the network.
- Intents and deterministic patterns go in a new `skills/builtin/photos.json`, like `pdf.json`: "resize these photos to 1600 wide", "convert the HEIC files in Downloads to JPEG", "remove location from photo.jpg", "make this under 1 MB".

## Engine: one shared Swift module, as with qpdf
New module `OpImaging` in the portable core, so Mac and Windows share code, tests and conformance cases (the qpdf decision in M6).

- **Decode/encode:** libjpeg-turbo (already vendored, IJG + BSD-3), plus vendored **libspng** (BSD-2) for PNG and **libwebp** (BSD-3) for WebP.
- **Resize:** vendored **stb_image_resize2** (public domain or MIT), a single header.
- **EXIF:** a small Swift reader/writer for orientation, date taken and GPS. No library needed.
- **HEIC (iPhone photos):** decode on macOS through Apple's ImageIO, which is part of the OS. On Windows, HEIC needs a Microsoft Store codec or libheif + libde265 (LGPL, plus HEVC patent questions), which breaks "nothing to install" or adds licence risk. **Proposed: HEIC input is Mac-only in the first version**; Windows says plainly that it can't open HEIC yet.
- Each new library gets an entry in `third_party/components.json` and `THIRD_PARTY_NOTICES.md`; the licence CI check covers them.
- Rejected: native engines on each OS (ImageIO/CoreImage and WIC). Two implementations, WIC from Swift means COM interop, and the Windows codecs vary by installed extensions.

## Safety and evals
- Conformance cases for each tool: new-file output is Level 1, in-place is Level 2, untrusted text (a file name, a web page) can't set the output path (R007).
- Eval tasks in a new `photos` category (about 25), with the "where is X" style routing already used for files.
- Fixtures: small generated images in `Tests/Fixtures/photos/` with known EXIF, no real people or places.

## When: right after the alpha (recommended)
The alpha is the priority, and this adds three vendored libraries, a module, a skill and an eval category: about 2 to 3 weeks of thread work and ~3 h of the owner's time (review this doc, the code PRs, one Mac and one Windows check). Proposed as the first post-alpha milestone, or folded into the alpha only if the owner wants it there.

## Decisions (all approved 2026-12-12)
1. Approve the tool list and the "new file by default, confirm to replace" rule.
2. Approve the shared engine (libjpeg-turbo, libspng, libwebp, stb_image_resize2).
3. HEIC Mac-only at first: yes or no.
4. Timing: right after the alpha (recommended), or in the alpha.
