import { createClient } from '@supabase/supabase-js';

const supabaseUrl = import.meta.env.VITE_SUPABASE_URL;
const supabaseAnonKey = import.meta.env.VITE_SUPABASE_ANON_KEY;

function isValidSupabaseUrl(value: unknown): value is string {
  if (typeof value !== 'string' || !value.trim()) return false;

  try {
    const url = new URL(value);
    return url.protocol === 'https:' && url.username === '' && url.password === '' && !url.search && !url.hash;
  } catch {
    return false;
  }
}

if (!isValidSupabaseUrl(supabaseUrl)) {
  throw new Error(
    'Supabase is not configured. Set VITE_SUPABASE_URL to a valid https://<project-ref>.supabase.co URL.',
  );
}

if (typeof supabaseAnonKey !== 'string' || !supabaseAnonKey.trim()) {
  throw new Error(
    'Supabase is not configured. Set VITE_SUPABASE_ANON_KEY to the project anon/publishable key.',
  );
}

if (supabaseAnonKey.startsWith('eyJ')) {
  try {
    const payloadSegment = supabaseAnonKey.split('.')[1];
    const payload = JSON.parse(atob(payloadSegment.replace(/-/g, '+').replace(/_/g, '/')));
    if (payload.role === 'service_role') {
      throw new Error(
        'A Supabase service-role key was detected. Never expose the service-role key in frontend environment variables.',
      );
    }
  } catch (error) {
    if (error instanceof Error && error.message.includes('service-role')) throw error;
  }
}

export const supabase = createClient(supabaseUrl, supabaseAnonKey);
