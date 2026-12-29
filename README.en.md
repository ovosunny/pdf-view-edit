# Local PDF Editor

[简体中文](README.md) · English

Edit PDFs locally on your Mac. Organize pages and bookmarks, add text and signatures, redact sensitive details, then save a PDF copy or export individual pages as PNG images. The interface supports English and Simplified Chinese.

## Build and run

You need macOS 13 or later and Xcode or Command Line Tools with Swift 6.0 or later. Run these commands in Terminal.

```sh
git clone https://github.com/ovosunny/pdf-view-edit.git
cd pdf-view-edit
sh run-local.sh
```

If you already have the source, run only the last line from the project root. The script creates and opens `本地 PDF 编辑器.app` in that directory. To build without launching, run `sh run-local.sh --build-only`. The script signs the app locally with an ad hoc signature.

## Common tasks

- **Read and organize** — Switch between documents, select pages in the thumbnail sidebar, rotate or delete multiple pages, and edit bookmarks.
- **Add text and marks** — Place text, center or tile a watermark, or import a transparent PNG signature. An image signature provides no certificate verification or tamper detection.
- **Save and export** — Drafts save automatically as you work. To share your edits, save a PDF copy or select pages and right-click to export them as images.
- **Search and print** — Press ⌘F to search or ⌘P to print. Image-only pages may lack searchable text.

Download the [Chinese user manual](本地%20PDF%20编辑器使用手册.html) and open it in a browser for detailed instructions.

## Before sharing a redacted copy

The app processes PDFs on your Mac. Saving a PDF with redaction boxes rasterizes every page. The copy loses the original searchable text layer and interactive forms. Keep the original for future edits.

Reopen the exported copy in Preview. Zoom in to check the edges of each redaction and look for repeated sensitive details on other pages. Verify the filename before sending so you share the copy you reviewed.

## License

The [Source Available License 1.0](LICENSE) ([Chinese version](LICENSE.zh-CN.md)) permits free use, including internal business use. Free redistribution is subject to the license conditions. When distributing a modified version, document your changes, provide the complete corresponding source at no charge, and retain the same license. Sales, advertising revenue, and paid features require prior written authorization.

The app icon was generated with ChatGPT.
