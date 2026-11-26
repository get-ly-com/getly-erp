/**
 * Social Platform Manager
 * Unified abstraction for multi-platform social media publishing
 * Handles Instagram, TikTok, LinkedIn, Twitter/X, Facebook, YouTube, etc.
 */

import axios, { AxiosInstance } from 'axios';

interface PlatformConfig {
  clientId: string;
  clientSecret: string;
  redirectUri: string;
}

interface Post {
  content: string;
  media?: string[];
  hashtags?: string[];
  mentions?: string[];
  cta?: string;
  metadata?: Record<string, any>;
}

interface PlatformResponse {
  success: boolean;
  platform_post_id?: string;
  url?: string;
  error?: string;
}

class InstagramManager {
  private apiClient: AxiosInstance;

  constructor(private accessToken: string) {
    this.apiClient = axios.create({
      baseURL: 'https://graph.instagram.com/v18.0'
    });
  }

  async publish(post: Post): Promise<PlatformResponse> {
    try {
      const caption = [
        post.content,
        post.hashtags?.join(' '),
        post.mentions?.join(' ')
      ]
        .filter(Boolean)
        .join('\n');

      // For Instagram, we'd create a container first, then publish
      // This is a simplified version
      const response = await this.apiClient.post('/me/media', {
        image_url: post.media?.[0],
        caption,
        access_token: this.accessToken
      });

      return {
        success: true,
        platform_post_id: response.data.id,
        url: `https://instagram.com/p/${response.data.id}`
      };
    } catch (error) {
      return {
        success: false,
        error: `Instagram publish failed: ${error}`
      };
    }
  }
}

class TikTokManager {
  private apiClient: AxiosInstance;

  constructor(private accessToken: string) {
    this.apiClient = axios.create({
      baseURL: 'https://open-api.tiktok.com/v1'
    });
  }

  async publish(post: Post): Promise<PlatformResponse> {
    try {
      const description = [
        post.content,
        post.hashtags?.join(' '),
        post.mentions?.join(' ')
      ]
        .filter(Boolean)
        .join('\n');

      const response = await this.apiClient.post('/video/publish/', {
        video_url: post.media?.[0],
        description,
        access_token: this.accessToken
      });

      return {
        success: true,
        platform_post_id: response.data.data?.video_id,
        url: `https://tiktok.com/@user/video/${response.data.data?.video_id}`
      };
    } catch (error) {
      return {
        success: false,
        error: `TikTok publish failed: ${error}`
      };
    }
  }
}

class LinkedInManager {
  private apiClient: AxiosInstance;

  constructor(private accessToken: string) {
    this.apiClient = axios.create({
      baseURL: 'https://api.linkedin.com/rest'
    });
  }

  async publish(post: Post): Promise<PlatformResponse> {
    try {
      const response = await this.apiClient.post('/posts', {
        content: {
          contentEntities: [
            {
              entity: post.media?.[0]
            }
          ],
          title: post.metadata?.title || post.content.substring(0, 100)
        },
        distribution: {
          feedDistribution: 'MAIN_FEED',
          targetEntities: [],
          thirdPartyDistributionChannels: []
        },
        commentary: post.content,
        lifecycleState: 'PUBLISHED',
        isReshareDisabledByAuthor: false
      });

      return {
        success: true,
        platform_post_id: response.data.id,
        url: `https://linkedin.com/feed/update/${response.data.id}`
      };
    } catch (error) {
      return {
        success: false,
        error: `LinkedIn publish failed: ${error}`
      };
    }
  }
}

class TwitterManager {
  private apiClient: AxiosInstance;

  constructor(private bearerToken: string) {
    this.apiClient = axios.create({
      baseURL: 'https://api.twitter.com/2',
      headers: {
        Authorization: `Bearer ${bearerToken}`
      }
    });
  }

  async publish(post: Post): Promise<PlatformResponse> {
    try {
      const text = [
        post.content,
        post.hashtags?.join(' '),
        post.mentions?.join(' ')
      ]
        .filter(Boolean)
        .slice(0, 280)
        .join('\n');

      const response = await this.apiClient.post('/tweets', {
        text,
        media: post.media?.length
          ? {
              media_ids: [post.media[0]]
            }
          : undefined
      });

      return {
        success: true,
        platform_post_id: response.data.data.id,
        url: `https://twitter.com/user/status/${response.data.data.id}`
      };
    } catch (error) {
      return {
        success: false,
        error: `Twitter publish failed: ${error}`
      };
    }
  }
}

class FacebookManager {
  private apiClient: AxiosInstance;

  constructor(private accessToken: string) {
    this.apiClient = axios.create({
      baseURL: 'https://graph.facebook.com/v18.0'
    });
  }

  async publish(post: Post): Promise<PlatformResponse> {
    try {
      const response = await this.apiClient.post('/me/feed', {
        message: [
          post.content,
          post.hashtags?.join(' '),
          post.mentions?.join(' ')
        ]
          .filter(Boolean)
          .join('\n'),
        link: post.metadata?.link,
        picture: post.media?.[0],
        access_token: this.accessToken
      });

      return {
        success: true,
        platform_post_id: response.data.id,
        url: `https://facebook.com/${response.data.id}`
      };
    } catch (error) {
      return {
        success: false,
        error: `Facebook publish failed: ${error}`
      };
    }
  }
}

export class SocialPlatformManager {
  private managers: Map<string, any> = new Map();

  registerInstagram(accessToken: string) {
    this.managers.set('instagram', new InstagramManager(accessToken));
  }

  registerTikTok(accessToken: string) {
    this.managers.set('tiktok', new TikTokManager(accessToken));
  }

  registerLinkedIn(accessToken: string) {
    this.managers.set('linkedin', new LinkedInManager(accessToken));
  }

  registerTwitter(bearerToken: string) {
    this.managers.set('twitter', new TwitterManager(bearerToken));
  }

  registerFacebook(accessToken: string) {
    this.managers.set('facebook', new FacebookManager(accessToken));
  }

  async publishToAll(platforms: string[], post: Post): Promise<Map<string, PlatformResponse>> {
    const results = new Map<string, PlatformResponse>();

    for (const platform of platforms) {
      const manager = this.managers.get(platform);
      if (!manager) {
        results.set(platform, {
          success: false,
          error: `No manager registered for ${platform}`
        });
        continue;
      }

      try {
        const result = await manager.publish(post);
        results.set(platform, result);
      } catch (error) {
        results.set(platform, {
          success: false,
          error: `Failed to publish to ${platform}: ${error}`
        });
      }
    }

    return results;
  }

  async publishToPlatform(platform: string, post: Post): Promise<PlatformResponse> {
    const manager = this.managers.get(platform);
    if (!manager) {
      return {
        success: false,
        error: `No manager registered for ${platform}`
      };
    }

    return manager.publish(post);
  }
}

export default SocialPlatformManager;
