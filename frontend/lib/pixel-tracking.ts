// Pixel Tracking Library for Landing Pages
// Tracks pageviews, form events, CTA clicks, and custom events

import React from 'react';

export interface TrackingEvent {
  landing_page_id: string;
  event_type: 'pageview' | 'form_view' | 'form_submit' | 'cta_click' | 'button_click' | 'scroll' | 'custom';
  session_id: string;
  user_id?: string;
  event_data?: Record<string, any>;
  utm_params?: Record<string, string>;
}

export class PixelTracker {
  private landing_page_id: string;
  private session_id: string;
  private user_id?: string;
  private api_endpoint: string;

  constructor(landing_page_id: string, api_endpoint = '/api/engagement/tracking/pixel') {
    this.landing_page_id = landing_page_id;
    this.session_id = this.getOrCreateSessionId();
    this.api_endpoint = api_endpoint;
    this.user_id = this.getUserId();
  }

  private getOrCreateSessionId(): string {
    // Check localStorage for existing session
    if (typeof window !== 'undefined') {
      const stored = localStorage.getItem('lptracking_session');
      if (stored) return stored;

      // Create new session ID
      const session = 'sess_' + Date.now() + '_' + Math.random().toString(36).substr(2, 9);
      localStorage.setItem('lptracking_session', session);
      return session;
    }
    return 'sess_' + Date.now();
  }

  private getUserId(): string | undefined {
    if (typeof window !== 'undefined') {
      return localStorage.getItem('lptracking_user') || undefined;
    }
    return undefined;
  }

  setUserId(user_id: string): void {
    this.user_id = user_id;
    if (typeof window !== 'undefined') {
      localStorage.setItem('lptracking_user', user_id);
    }
  }

  private getUTMParams(): Record<string, string> {
    const params: Record<string, string> = {};
    if (typeof window !== 'undefined') {
      const search = window.location.search;
      const utm_keys = ['utm_source', 'utm_medium', 'utm_campaign', 'utm_content', 'utm_term'];

      utm_keys.forEach(key => {
        const value = new URLSearchParams(search).get(key);
        if (value) params[key] = value;
      });
    }
    return params;
  }

  async track(event_type: TrackingEvent['event_type'], event_data?: Record<string, any>): Promise<void> {
    try {
      const event: TrackingEvent = {
        landing_page_id: this.landing_page_id,
        event_type,
        session_id: this.session_id,
        user_id: this.user_id,
        event_data,
        utm_params: this.getUTMParams(),
      };

      await fetch(this.api_endpoint, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(event),
      });
    } catch (err) {
      console.error('Tracking error:', err);
      // Silently fail - don't interrupt user experience
    }
  }

  trackPageview(): void {
    this.track('pageview');
  }

  trackFormView(form_id: string): void {
    this.track('form_view', { form_id });
  }

  trackFormSubmit(form_id: string, fields_count?: number): void {
    this.track('form_submit', { form_id, fields_count });
  }

  trackCtaClick(cta_text: string, cta_url?: string): void {
    this.track('cta_click', { cta_text, cta_url });
  }

  trackButtonClick(button_text: string): void {
    this.track('button_click', { button_text });
  }

  trackScroll(scroll_percentage: number): void {
    this.track('scroll', { percentage: scroll_percentage });
  }

  trackCustomEvent(event_name: string, data?: Record<string, any>): void {
    this.track('custom', { event_name, ...data });
  }

  // Initialize tracking on page load
  initialize(): void {
    if (typeof window !== 'undefined') {
      // Track pageview
      this.trackPageview();

      // Track scroll depth
      let scrollTracked = false;
      window.addEventListener('scroll', () => {
        if (!scrollTracked) {
          const scrollPercentage = (window.scrollY / (document.documentElement.scrollHeight - window.innerHeight)) * 100;
          if (scrollPercentage > 50) {
            this.trackScroll(Math.round(scrollPercentage));
            scrollTracked = true;
          }
        }
      });

      // Track form interactions
      document.addEventListener('submit', (e: Event) => {
        const form = e.target as HTMLFormElement;
        const fields = form.querySelectorAll('input, textarea, select');
        this.trackFormSubmit('auto', fields.length);
      });
    }
  }
}

// Pixel image endpoint generator
export function generatePixelUrl(
  landing_page_id: string,
  event_type: string = 'pageview',
  session_id?: string
): string {
  const params = new URLSearchParams({
    lpid: landing_page_id,
    type: event_type,
    sid: session_id || 'auto',
  });

  // Add UTM params if present
  if (typeof window !== 'undefined') {
    const search = window.location.search;
    ['utm_source', 'utm_medium', 'utm_campaign', 'utm_content', 'utm_term'].forEach(key => {
      const value = new URLSearchParams(search).get(key);
      if (value) params.append(key, value);
    });
  }

  return `/api/engagement/tracking/pixel?${params.toString()}`;
}

// React hook for tracking
export function usePixelTracking(landing_page_id: string) {
  const [tracker] = React.useState(() => new PixelTracker(landing_page_id));

  React.useEffect(() => {
    tracker.initialize();
  }, [tracker]);

  return tracker;
}
