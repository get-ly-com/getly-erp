/**
 * Mailchimp Integration Service
 * Handles audience management, campaign syncing, and recipient uploads
 */

interface MailchimpConfig {
  apiKey: string;
  apiServer: string; // e.g., 'us1', 'us2'
  dataCenter: string;
}

interface MailchimpAudience {
  id: string;
  name: string;
  email_address: string;
  subscribe_url_short: string;
  stats: {
    member_count: number;
    unsubscribe_count: number;
    cleaned_count: number;
  };
}

interface MailchimpCampaign {
  id: string;
  name: string;
  status: string;
  emails_sent: number;
  recipients: {
    list_id: string;
    list_name: string;
  };
}

interface MailchimpRecipient {
  email_address: string;
  status: 'subscribed' | 'unsubscribed' | 'cleaned' | 'pending';
  merge_fields?: {
    FNAME?: string;
    LNAME?: string;
    COMPANY?: string;
  };
  tags?: string[];
}

class MailchimpService {
  private baseUrl: string;
  private headers: Record<string, string>;

  constructor(config: MailchimpConfig) {
    this.baseUrl = `https://${config.apiServer}.api.mailchimp.com/3.0`;
    this.headers = {
      'Authorization': `Bearer ${config.apiKey}`,
      'Content-Type': 'application/json',
    };
  }

  async getAudiences(): Promise<MailchimpAudience[]> {
    try {
      const response = await fetch(`${this.baseUrl}/lists`, {
        method: 'GET',
        headers: this.headers,
      });

      if (!response.ok) throw new Error(`Failed to fetch audiences: ${response.statusText}`);
      const data = await response.json();
      return data.lists;
    } catch (error) {
      console.error('Mailchimp error fetching audiences:', error);
      throw error;
    }
  }

  async createAudience(name: string, email: string): Promise<MailchimpAudience> {
    try {
      const response = await fetch(`${this.baseUrl}/lists`, {
        method: 'POST',
        headers: this.headers,
        body: JSON.stringify({
          name,
          contact: { email },
          permission_reminder: 'You signed up for cold email campaigns',
          campaign_defaults: {
            from_name: 'Get-ly',
            from_email: email,
            subject: 'Trade-Specific Email Sequence',
            language: 'en',
          },
          marketing_permissions: [
            {
              marketing_permission_id: '0',
              text: 'Email',
              enabled: true,
            },
          ],
        }),
      });

      if (!response.ok) throw new Error(`Failed to create audience: ${response.statusText}`);
      return await response.json();
    } catch (error) {
      console.error('Mailchimp error creating audience:', error);
      throw error;
    }
  }

  async addRecipients(
    listId: string,
    recipients: MailchimpRecipient[],
    updateExisting: boolean = true
  ): Promise<{ success: number; errors: number }> {
    try {
      const response = await fetch(`${this.baseUrl}/lists/${listId}/members`, {
        method: 'POST',
        headers: this.headers,
        body: JSON.stringify({
          members: recipients.map(r => ({
            email_address: r.email_address,
            status: r.status || 'pending',
            merge_fields: r.merge_fields,
            tags: r.tags || [],
          })),
          update_existing: updateExisting,
        }),
      });

      if (!response.ok) throw new Error(`Failed to add recipients: ${response.statusText}`);
      const data = await response.json();
      return {
        success: data.success_count,
        errors: data.error_count,
      };
    } catch (error) {
      console.error('Mailchimp error adding recipients:', error);
      throw error;
    }
  }

  async createCampaign(
    listId: string,
    campaignName: string,
    subject: string,
    previewText: string,
    htmlContent: string
  ): Promise<MailchimpCampaign> {
    try {
      const response = await fetch(`${this.baseUrl}/campaigns`, {
        method: 'POST',
        headers: this.headers,
        body: JSON.stringify({
          type: 'regular',
          recipients: { list_id: listId },
          settings: {
            subject_line: subject,
            preview_text: previewText,
            title: campaignName,
            from_name: 'Get-ly',
            reply_to: 'noreply@get-ly.com',
          },
        }),
      });

      if (!response.ok) throw new Error(`Failed to create campaign: ${response.statusText}`);
      const campaign = await response.json();

      // Set campaign content
      await fetch(`${this.baseUrl}/campaigns/${campaign.id}/content`, {
        method: 'PUT',
        headers: this.headers,
        body: JSON.stringify({
          html: htmlContent,
        }),
      });

      return campaign;
    } catch (error) {
      console.error('Mailchimp error creating campaign:', error);
      throw error;
    }
  }

  async scheduleCampaign(
    campaignId: string,
    scheduleTime: string
  ): Promise<{ status: string; scheduled_time: string }> {
    try {
      const response = await fetch(`${this.baseUrl}/campaigns/${campaignId}/actions/schedule`, {
        method: 'POST',
        headers: this.headers,
        body: JSON.stringify({
          schedule_time: scheduleTime,
        }),
      });

      if (!response.ok) throw new Error(`Failed to schedule campaign: ${response.statusText}`);
      return await response.json();
    } catch (error) {
      console.error('Mailchimp error scheduling campaign:', error);
      throw error;
    }
  }

  async sendCampaign(campaignId: string): Promise<{ status: string }> {
    try {
      const response = await fetch(`${this.baseUrl}/campaigns/${campaignId}/actions/send`, {
        method: 'POST',
        headers: this.headers,
      });

      if (!response.ok) throw new Error(`Failed to send campaign: ${response.statusText}`);
      return await response.json();
    } catch (error) {
      console.error('Mailchimp error sending campaign:', error);
      throw error;
    }
  }

  async getCampaignStats(campaignId: string) {
    try {
      const response = await fetch(`${this.baseUrl}/campaigns/${campaignId}`, {
        method: 'GET',
        headers: this.headers,
      });

      if (!response.ok) throw new Error(`Failed to get campaign stats: ${response.statusText}`);
      const data = await response.json();
      return {
        opens: data.report_summary?.opens || 0,
        clicks: data.report_summary?.clicks || 0,
        bounce: data.report_summary?.bounces || 0,
        complaints: data.report_summary?.complaints || 0,
      };
    } catch (error) {
      console.error('Mailchimp error getting stats:', error);
      throw error;
    }
  }

  async syncAudienceTag(
    listId: string,
    tagName: string,
    emailAddresses: string[]
  ): Promise<{ updated: number }> {
    try {
      const batch: any[] = [];
      for (const email of emailAddresses) {
        batch.push({
          email_address: email,
          tags: [{ name: tagName, status: 'active' }],
        });
      }

      const response = await fetch(`${this.baseUrl}/lists/${listId}`, {
        method: 'PATCH',
        headers: this.headers,
        body: JSON.stringify({
          members: batch,
          update_existing: true,
        }),
      });

      if (!response.ok) throw new Error(`Failed to sync tags: ${response.statusText}`);
      const data = await response.json();
      return { updated: data.success_count };
    } catch (error) {
      console.error('Mailchimp error syncing tags:', error);
      throw error;
    }
  }
}

export { MailchimpService, MailchimpConfig, MailchimpAudience, MailchimpCampaign, MailchimpRecipient };
