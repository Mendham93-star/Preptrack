// Copy this folder per dealership, or use the separate owner billing deployment.
// Never put a service-role key or email-provider secret in this file.
window.PREPTRACK_CONFIG = {
  mode: "demo", // "dealer" (authenticated Supabase) or "billing" (owner-only Supabase)
  dealership: "Demo dealership",
  supabaseUrl: "",
  publishableKey: "",
  timezone: "Europe/London",
  currency: "GBP"
};
