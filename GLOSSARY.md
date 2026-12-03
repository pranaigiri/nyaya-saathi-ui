# Nyaya Saathi

Legal Aid service application for the Sikkim State Legal Services Authority (SLSA), enabling citizens to apply for legal aid, attach required documents, and track their applications.

## Language

**Legal Aid Application**:
A citizen's formal request for free legal representation or advice submitted to SLSA under a **Legal Aid Category** and **Case Type**.
_Avoid_: Case, form, request

**Legal Aid Category**:
An eligibility classification (such as woman, child, SC/ST, or low income) that determines a citizen's entitlement to legal aid and associated **Required Documents**.
_Avoid_: Eligibility group, applicant type

**Case Type**:
The legal matter classification (such as civil, criminal, family, or revenue) of a **Legal Aid Application**, which may require specific **Required Documents**.
_Avoid_: Matter type, dispute category

**Required Document**:
A document type defined in the master catalog that is mandatory or recommended for a **Legal Aid Application** based on its **Legal Aid Category** and **Case Type**.
_Avoid_: Document slot, checklist item

**Supporting Document**:
An actual file (photo, gallery image, or PDF) provided by the applicant and attached to a **Legal Aid Application**, either fulfilling a **Required Document** or added as an *Other* attachment.
_Avoid_: File upload, attachment, media

**Application PDF**:
The generated A4 printable document summarizing a **Legal Aid Application** along with its attached **Supporting Documents** appended as formatted pages.
_Avoid_: Form PDF, receipt PDF, export

**Guest Applicant**:
A citizen who submits a **Legal Aid Application** without signing in; their **Supporting Documents** remain hidden in **Masked Tracking View** until they verify ownership by signing in.
_Avoid_: Anonymous user, unauthenticated user

**Masked Tracking View**:
The privacy-preserving status view of a **Legal Aid Application** shown when tracking without an authenticated owner session, where **Supporting Document** previews and downloads are omitted.
_Avoid_: Guest view, public view
