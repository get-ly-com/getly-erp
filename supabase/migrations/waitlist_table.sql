-- Create waitlist table for Early Access signups
CREATE TABLE IF NOT EXISTS public.waitlist (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    email TEXT NOT NULL UNIQUE,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    status TEXT DEFAULT 'pending' CHECK (status IN ('pending', 'activated', 'inactive')),
    converted_to_user BOOLEAN DEFAULT FALSE,
    converted_at TIMESTAMP WITH TIME ZONE,
    referrer_email TEXT,
    source TEXT DEFAULT 'website',
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Create indexes for performance
CREATE INDEX IF NOT EXISTS idx_waitlist_email ON public.waitlist(email);
CREATE INDEX IF NOT EXISTS idx_waitlist_created ON public.waitlist(created_at DESC);
CREATE INDEX IF NOT EXISTS idx_waitlist_status ON public.waitlist(status);
CREATE INDEX IF NOT EXISTS idx_waitlist_converted ON public.waitlist(converted_to_user);

-- Enable Row Level Security
ALTER TABLE public.waitlist ENABLE ROW LEVEL SECURITY;

-- Create RLS policies
CREATE POLICY "Allow public inserts to waitlist"
    ON public.waitlist FOR INSERT
    WITH CHECK (TRUE);

CREATE POLICY "Allow read own waitlist entry"
    ON public.waitlist FOR SELECT
    USING (email = current_user_email() OR is_admin());

CREATE POLICY "Allow admin to update waitlist"
    ON public.waitlist FOR UPDATE
    USING (is_admin())
    WITH CHECK (is_admin());

-- Create trigger to update updated_at
CREATE OR REPLACE FUNCTION public.update_updated_at_column()
RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at = NOW();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER update_waitlist_updated_at BEFORE UPDATE ON public.waitlist
    FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();

-- Grant permissions
GRANT USAGE ON SCHEMA public TO anon, authenticated;
GRANT SELECT ON public.waitlist TO anon, authenticated;
GRANT INSERT ON public.waitlist TO anon;
GRANT UPDATE ON public.waitlist TO authenticated;

-- Add comment
COMMENT ON TABLE public.waitlist IS 'Early access waitlist for Get-ly AI';
COMMENT ON COLUMN public.waitlist.status IS 'Status of waitlist entry: pending, activated, or inactive';
COMMENT ON COLUMN public.waitlist.converted_to_user IS 'Whether the waitlist entry has signed up for a full account';
COMMENT ON COLUMN public.waitlist.source IS 'How the user discovered Get-ly (website, referral, social, etc)';
