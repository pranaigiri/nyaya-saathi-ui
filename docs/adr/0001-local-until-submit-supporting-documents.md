# Local-until-Submit Supporting Documents

Status: accepted

Citizens often abandon or pause legal aid application drafts, or fill them out in areas with unreliable connectivity. Instead of uploading **Supporting Documents** immediately during Step 4, the app compresses and caches them locally in the draft directory and uploads them atomically only when the user taps Submit (with per-file retry on failure).

## Considered Options

- **Immediate upload on file pick (previous behavior)**: Simplifies Step 5 submission, but leaves orphaned files in cloud storage when drafts are abandoned and breaks offline draft editing.
- **Background sync daemon**: Automatically retries offline submissions in the background, but adds significant platform complexity for minimal benefit over manual retry from a persisted local draft.

## Consequences

- `DraftApplicationModel` stores local file metadata and paths rather than remote storage paths.
- Cancelled or expired drafts must clean up their local cached document files, and Step 5 handles upload progress and inline retry before finalizing `application_document` links.
