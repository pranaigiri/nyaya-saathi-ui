# Phone OTP Auth Instead of Device-ID Document Access

Status: accepted

We use Supabase Phone Auth (`signInWithOtp` / `verifyOtp`) with a `Send SMS` Auth Hook (running in simulated mode for Indian `+91` numbers until an Indian DLT SMS provider such as MSG91 or 2Factor is wired in) as a secondary sign-in method alongside Email + Password, rather than using `DeviceIdService` to unlock **Supporting Documents** on the originating device. Signing in with a verified phone number automatically links matching **Guest Applicant** **Legal Aid Applications** via `link_guest_applications_on_profile()`, unlocking unmasked **Supporting Documents** and **Application PDF** downloads on any device while keeping **Masked Tracking View** free of PII on shared or kiosk devices.

## Considered Options

- **Server-hashed `device_id` (`submitted_device_id_hash`)**: Allows unauthenticated same-device viewing without OTP, but `SharedPreferences` is wiped on reinstall/clear-data and exposes sensitive legal aid documents to anyone with physical access to a shared family phone or legal aid kiosk.
- **Supabase Anonymous Auth (`signInAnonymously`)**: Provides a native `auth.uid()` and JWT per device, but creates ephemeral `auth.users` rows for every guest and breaks continuity if the user signs out.
- **Custom `send-phone-otp` / `verify-phone-otp` Edge Functions**: Gives full control over OTP storage, but duplicates rate-limiting, expiry, and session issuance that Supabase Phone Auth already handles natively.

## Consequences

- `DeviceIdService` remains strictly for rate-limiting and abuse prevention, never for document authorization.
- **Guest Applicants** see **Masked Tracking View** on any device until they sign in (with Phone + OTP or Email + Password).
- Existing Email + Password accounts that already have a matching `profiles.phone_number` must be resolved/linked cleanly during Phone + OTP sign-in so `handle_new_user_signup()` does not hit the `profiles_phone_number_key` unique constraint.
