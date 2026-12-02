# Pure-Dart Image Compression and PDF Rasterization

Status: accepted

To avoid paid SDKs and native platform plugin bloat, all document processing uses existing free Dart dependencies (`image`, `pdf`, and `printing`). Images are decoded in a background `Isolate` (stripping EXIF/GPS metadata), resized to at most 1600px on the longest edge, and encoded as JPEG targeting ≤ 1 MB, while user-uploaded PDFs are capped at 5 MB and rasterized via `Printing.raster` at 150 DPI (up to 5 pages per PDF) when appended to the **Application PDF**.

## Considered Options

- **Native PDF merging / compression libraries (e.g., Syncfusion, native Android/iOS bridges)**: Supports lossless PDF merging and re-compression, but introduces licensing costs or platform-specific native maintenance.
- **Listing attachments as text-only metadata in the Application PDF**: Avoids rasterization overhead, but fails the requirement to produce a single complete printable packet.

## Consequences

- Uploaded PDFs cannot be losslessly re-compressed on-device, so a strict 5 MB input cap is enforced on PDF files.
- Rasterizing more than 5 pages per PDF is truncated with a note in the **Application PDF** to prevent out-of-memory errors on low-end devices.
