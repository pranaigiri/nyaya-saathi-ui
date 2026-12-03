// supabase/functions/_shared/document_masking.ts

export interface MaskedSupportingDocument {
  id: string;
  document_code: string;
  document_name: string;
  is_verified: boolean;
  uploaded_at: string | null;
  upload_status: "UPLOADED";
  is_masked: true;
}

/**
 * Strips storage paths, file names, sizes, and signed URLs from a supporting
 * document record so unauthenticated tracking responses only expose upload status.
 */
export function maskDocumentEntry(
  raw: Record<string, unknown>,
): MaskedSupportingDocument {
  const master =
    raw.document_master && typeof raw.document_master === "object"
      ? (raw.document_master as Record<string, unknown>)
      : null;

  const docCode =
    (typeof raw.document_code === "string" && raw.document_code.trim()) ||
    (master &&
      typeof master.document_code === "string" &&
      master.document_code.trim()) ||
    "OTHER";

  const docName =
    (typeof raw.document_name === "string" && raw.document_name.trim()) ||
    (master &&
      typeof master.document_name === "string" &&
      master.document_name.trim()) ||
    "Supporting Document";

  return {
    id: typeof raw.id === "string" ? raw.id : String(raw.id ?? ""),
    document_code: docCode,
    document_name: docName,
    is_verified: raw.is_verified === true,
    uploaded_at: typeof raw.uploaded_at === "string" ? raw.uploaded_at : null,
    upload_status: "UPLOADED",
    is_masked: true,
  };
}

/**
 * Ensures an unauthenticated tracking application payload contains only masked
 * supporting document metadata and zero signed URLs or storage paths.
 */
export function maskTrackingApplication(application: unknown): unknown {
  if (!application || typeof application !== "object" || Array.isArray(application)) {
    return application;
  }

  const record = { ...(application as Record<string, unknown>) };
  const rawDocs = Array.isArray(record.supporting_documents)
    ? record.supporting_documents
    : Array.isArray(record.application_document)
      ? record.application_document
      : [];

  record.supporting_documents = rawDocs
    .filter((item): item is Record<string, unknown> =>
      Boolean(item && typeof item === "object" && !Array.isArray(item)),
    )
    .map(maskDocumentEntry);

  delete record.application_document;
  record.documents_masked = true;

  return record;
}

/**
 * Masks supporting document fields across a list of tracked applications.
 */
export function maskTrackingApplicationsList(applications: unknown[]): unknown[] {
  return applications.map(maskTrackingApplication);
}
